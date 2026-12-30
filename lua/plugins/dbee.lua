---@module "plugins.dbee"
--- Configuración modular y lazy-loaded de `nvim-dbee` (PostgreSQL y Oracle).
--- Lógica auxiliar dividida en:
---   • `lua/dbee_custom/dotenv.lua` — raíz de proyecto, `.env` con caché `mtime`, normalizador PG/Oracle
---   • `lua/dbee_custom/ui.lua`     — caché O(1) de conexión, fuentes, ejecución, exportación, inspector y guía

local SQL_FILETYPES = { "sql", "mysql", "plsql" }

--- Verifica si el proyecto define configuración explícita de `sqlfluff`
---@param start_dir? string
---@return boolean
local function has_sqlfluff_config(start_dir)
  if not start_dir or start_dir == "" then
    return false
  end

  if vim.fs.find({ ".sqlfluff" }, { path = start_dir, upward = true })[1] then
    return true
  end

  local pyproject = vim.fs.find({ "pyproject.toml" }, { path = start_dir, upward = true })[1]
  if pyproject then
    local ok, lines = pcall(vim.fn.readfile, pyproject)
    if ok and type(lines) == "table" then
      for _, line in ipairs(lines) do
        if line:match("^%s*%[tool%.sqlfluff") then
          return true
        end
      end
    end
  end

  return false
end

return {
  -- 1. Núcleo `kndndrj/nvim-dbee` (Backend Go + UI sobre `nui.nvim`)
  {
    "kndndrj/nvim-dbee",
    dependencies = {
      "MunifTanjim/nui.nvim",
    },
    cmd = {
      "Dbee",
      "DbeeCheatsheet",
      "DbeeInstallGo",
      "DbeeInstallCgo",
      "DbeeReloadSources",
    },
    build = function()
      require("dbee").install()
    end,
    keys = {
      {
        "<leader>DD",
        function()
          require("dbee").toggle()
        end,
        desc = "Toggle DBee UI",
      },
      {
        "<leader>Do",
        function()
          require("dbee").open()
        end,
        desc = "Open DBee UI",
      },
      {
        "<leader>Dc",
        function()
          require("dbee").close()
        end,
        desc = "Close DBee UI",
      },
      {
        "<leader>De",
        function()
          require("dbee_custom.ui").execute_sql_context()
        end,
        mode = { "n", "x" },
        desc = "Execute SQL (Selection or Buffer) in DBee",
      },
      {
        "<leader>Ds",
        function()
          require("dbee_custom.ui").export_results()
        end,
        desc = "Export Results (JSON / CSV / Table)",
      },
      {
        "<leader>Di",
        function()
          require("dbee_custom.ui").inspect_connections()
        end,
        desc = "Inspect Connections (.env / .dbee.json)",
      },
      {
        "<leader>Dn",
        function()
          require("dbee_custom.ui").open_or_create_dbee_json()
        end,
        desc = "Open/Create Project .dbee.json",
      },
      {
        "<leader>Dr",
        function()
          require("dbee_custom.ui").reload_sources()
        end,
        desc = "Reload Sources (.env / .dbee.json)",
      },
      {
        "<leader>Dh",
        function()
          require("dbee_custom.ui").show_cheatsheet()
        end,
        desc = "DBee Keymap Cheatsheet",
      },
    },
    config = function()
      local ui = require("dbee_custom.ui")
      local dotenv = require("dbee_custom.dotenv")
      local dbee = require("dbee")

      -- Parche acotado a `dbee.utils.create_singleton_autocmd` para Neovim 0.11+ donde `BufModifiedSet`
      -- fue eliminado: se descarta ese evento en lugar de emularlo para evitar refrescos del Drawer
      -- (que disparan `GetStructure`/`ListDatabases` y acumulan conexiones `idle` en PostgreSQL).
      if vim.fn.exists("##BufModifiedSet") == 0 then
        local ok_utils, dbee_utils = pcall(require, "dbee.utils")
        if ok_utils and type(dbee_utils.create_singleton_autocmd) == "function" then
          local orig_singleton = dbee_utils.create_singleton_autocmd
          dbee_utils.create_singleton_autocmd = function(events, opts)
            if events == "BufModifiedSet" then
              return
            elseif type(events) == "table" then
              local out = {}
              for _, ev in ipairs(events) do
                if ev ~= "BufModifiedSet" then
                  out[#out + 1] = ev
                end
              end
              if #out == 0 then
                return
              end
              events = out
            end
            return orig_singleton(events, opts)
          end
        end
      end

      dbee.setup({
        sources = ui.build_sources(),
        float_options = {
          border = "rounded",
        },
      })

      vim.api.nvim_create_user_command("DbeeCheatsheet", ui.show_cheatsheet, {
        desc = "Show floating cheatsheet of nvim-dbee keymaps and templates",
      })
      vim.api.nvim_create_user_command("DbeeReloadSources", ui.reload_sources, {
        desc = "Reload dynamic connections (.env and .dbee.json) in nvim-dbee",
      })
      vim.api.nvim_create_user_command("DbeeInstallGo", function()
        require("dbee").install("go")
      end, {
        desc = "Build nvim-dbee backend binary using local Go",
      })
      vim.api.nvim_create_user_command("DbeeInstallCgo", function()
        require("dbee").install("cgo")
      end, {
        desc = "Build nvim-dbee backend binary with CGO enabled",
      })

      -- Puente con `auto-save.nvim` (`noautocmd = true`)
      -- No invocamos `drawer_refresh()` al autoguardar notas porque `nvim-dbee`
      -- vuelve a ejecutar `GetStructure`/`ListDatabases` y acumula conexiones `idle` en PostgreSQL.
      local group = vim.api.nvim_create_augroup("CustomDbeeAutoSaveSync", { clear = true })
      vim.api.nvim_create_autocmd("User", {
        group = group,
        pattern = "AutoSaveWritePost",
        callback = function(ev)
          local saved_buf = ev.data and ev.data.saved_buffer
          if not saved_buf or not vim.api.nvim_buf_is_valid(saved_buf) then
            return
          end
          local bufname = vim.api.nvim_buf_get_name(saved_buf):gsub("\\", "/")
          if bufname:match("/%.env[^/]*$") or bufname:match("/%.?dbee%.json$") then
            dotenv.clear_cache()
          end
        end,
      })
    end,
  },

  -- 2. Autocompletado SQL consciente del esquema activo (`cmp-dbee` + `blink.compat`)
  {
    "saghen/blink.cmp",
    optional = true,
    dependencies = {
      {
        "saghen/blink.compat",
        lazy = true,
        opts = {},
      },
      {
        "MattiasMTS/cmp-dbee",
        dependencies = { "kndndrj/nvim-dbee" },
        ft = SQL_FILETYPES,
        opts = {},
      },
    },
    opts = function(_, opts)
      opts.sources = opts.sources or {}
      opts.sources.providers = opts.sources.providers or {}
      opts.sources.providers["cmp-dbee"] = vim.tbl_deep_extend("force", {
        name = "cmp-dbee",
        module = "blink.compat.source",
        score_offset = 15,
        enabled = function()
          return vim.tbl_contains(SQL_FILETYPES, vim.bo.filetype)
        end,
      }, opts.sources.providers["cmp-dbee"] or {})

      opts.sources.per_filetype = opts.sources.per_filetype or {}
      for _, ft in ipairs(SQL_FILETYPES) do
        local current = opts.sources.per_filetype[ft]
        if type(current) == "table" then
          if not vim.tbl_contains(current, "cmp-dbee") then
            table.insert(current, 1, "cmp-dbee")
          end
          if current.inherit_defaults == nil then
            current.inherit_defaults = true
          end
        else
          opts.sources.per_filetype[ft] = {
            inherit_defaults = true,
            "cmp-dbee",
          }
        end
      end
    end,
  },

  -- 3. Gramática Treesitter SQL
  {
    "nvim-treesitter/nvim-treesitter",
    optional = true,
    opts = function(_, opts)
      opts.ensure_installed = opts.ensure_installed or {}
      if type(opts.ensure_installed) == "table" and not vim.tbl_contains(opts.ensure_installed, "sql") then
        table.insert(opts.ensure_installed, "sql")
      end
    end,
  },

  -- 4. Mason: `sqlfluff` para formateo y linting SQL
  {
    "mason-org/mason.nvim",
    optional = true,
    opts = function(_, opts)
      opts.ensure_installed = opts.ensure_installed or {}
      if not vim.tbl_contains(opts.ensure_installed, "sqlfluff") then
        table.insert(opts.ensure_installed, "sqlfluff")
      end
    end,
  },

  -- 5. Formateo SQL con `sqlfluff` en Conform
  {
    "stevearc/conform.nvim",
    optional = true,
    opts = function(_, opts)
      opts.formatters_by_ft = opts.formatters_by_ft or {}
      for _, ft in ipairs(SQL_FILETYPES) do
        opts.formatters_by_ft[ft] = opts.formatters_by_ft[ft] or { "sqlfluff" }
      end
    end,
  },

  -- 6. Linting SQL condicional (solo si existe `.sqlfluff` o `[tool.sqlfluff]`)
  {
    "mfussenegger/nvim-lint",
    optional = true,
    opts = function(_, opts)
      opts.linters_by_ft = opts.linters_by_ft or {}
      for _, ft in ipairs(SQL_FILETYPES) do
        opts.linters_by_ft[ft] = opts.linters_by_ft[ft] or { "sqlfluff" }
      end

      opts.linters = opts.linters or {}
      local base_sqlfluff = opts.linters.sqlfluff or {}
      opts.linters.sqlfluff = vim.tbl_deep_extend("force", base_sqlfluff, {
        condition = function(ctx)
          return has_sqlfluff_config(ctx and ctx.dirname)
        end,
      })
    end,
  },

  -- 7. Grupo `<leader>D` en Which-Key
  {
    "folke/which-key.nvim",
    optional = true,
    opts = {
      spec = {
        { "<leader>D", group = "Databases (DBee)", icon = "🗄️", mode = { "n", "x" } },
      },
    },
  },

  -- 8. Encabezado lateral en Bufferline cuando el Drawer está abierto
  {
    "akinsho/bufferline.nvim",
    optional = true,
    opts = function(_, opts)
      opts.options = opts.options or {}
      opts.options.offsets = opts.options.offsets or {}
      table.insert(opts.options.offsets, {
        filetype = "dbee",
        text = "🗄️  Databases (DBee)",
        highlight = "Directory",
        text_align = "left",
      })
    end,
  },

  -- 9. Indicador O(1) en Lualine (sin RPCs por redibujado)
  {
    "nvim-lualine/lualine.nvim",
    optional = true,
    opts = function(_, opts)
      opts.sections = opts.sections or {}
      opts.sections.lualine_x = opts.sections.lualine_x or {}

      table.insert(opts.sections.lualine_x, 1, {
        function()
          local conn = require("dbee_custom.ui").get_active_connection()
          if conn and conn.name then
            local short = conn.name:gsub("^%[[^%]]+%]%s*", "")
            if #short > 26 then
              short = short:sub(1, 23) .. "..."
            end
            return "🗄️ " .. short
          end
          return "🗄️ DBee"
        end,
        cond = function()
          if not package.loaded["dbee"] then
            return false
          end
          local ui = require("dbee_custom.ui")
          if ui.is_open() then
            return true
          end
          return vim.tbl_contains(SQL_FILETYPES, vim.bo.filetype) and ui.get_active_connection() ~= nil
        end,
        color = { fg = "#2aa198", gui = "bold" },
      })
    end,
  },
}
