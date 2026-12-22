---@module "plugins.ui"
--- ============================================================================
--- Unificación Estética de la Interfaz (Bordes Flotantes, Menús, Tabs y Winbar)
--- ============================================================================
--- Incluye:
---   1. `blink.cmp`: bordes redondeados en autocompletado, documentación y firma.
---   2. `noice.nvim`: bordes redondeados en hover LSP (`K`) y paleta de comandos.
---   3. `which-key.nvim`: panel flotante compacto en esquina derecha (`helix`).
---   4. `bufferline.nvim`: pestañas estilizadas sin ruido visual + offset de explorador.
---   5. `Bekaboo/dropbar.nvim`: barra superior (breadcrumbs) con jerarquía de código.
--- ============================================================================

return {
  -- 1. Autocompletado con bordes redondeados armónicos con Solarized Osaka
  {
    "saghen/blink.cmp",
    optional = true,
    opts = {
      completion = {
        menu = {
          border = "rounded",
          winhighlight = "Normal:BlinkCmpMenu,FloatBorder:BlinkCmpMenuBorder,CursorLine:PmenuSel,Search:None",
          scrollbar = false,
        },
        documentation = {
          auto_show = true,
          auto_show_delay_ms = 180,
          window = {
            border = "rounded",
            winhighlight = "Normal:BlinkCmpDoc,FloatBorder:BlinkCmpDocBorder",
            scrollbar = false,
          },
        },
      },
      signature = {
        enabled = true,
        window = {
          border = "rounded",
          winhighlight = "Normal:NormalFloat,FloatBorder:BlinkCmpSignatureHelpBorder",
        },
      },
    },
  },

  -- 2. Mensajes, línea de comandos flotante y documentación LSP con borde redondeado
  {
    "folke/noice.nvim",
    optional = true,
    opts = {
      presets = {
        bottom_search = true,
        command_palette = true,
        long_message_to_split = true,
        inc_rename = true,
        lsp_doc_border = true,
      },
      views = {
        hover = {
          border = {
            style = "rounded",
            padding = { 0, 1 },
          },
        },
        cmdline_popup = {
          border = {
            style = "rounded",
            padding = { 0, 1 },
          },
        },
      },
    },
  },

  -- 3. Which-Key: panel flotante compacto en la esquina inferior derecha (`helix`)
  {
    "folke/which-key.nvim",
    optional = true,
    opts = {
      preset = "helix",
      win = {
        border = "rounded",
        padding = { 1, 2 },
        title = true,
        title_pos = "center",
      },
      spec = {
        { "<leader>o", group = "Octo (GitHub)", icon = "🐙", mode = "n" },
        { "<leader>l", group = "Live Server", icon = "🌐", mode = "n" },
      },
    },
  },

  -- 4. Bufferline: pestañas limpias con indicadores LSP y encabezado para el explorador
  {
    "akinsho/bufferline.nvim",
    optional = true,
    opts = {
      options = {
        separator_style = "thin",
        show_buffer_close_icons = false,
        show_close_icon = false,
        always_show_bufferline = false,
        indicator = {
          style = "icon",
          icon = "▎",
        },
        modified_icon = "●",
        offsets = {
          {
            filetype = "neo-tree",
            text = "󰙅  Explorador de Proyecto",
            highlight = "Directory",
            text_align = "left",
          },
          {
            filetype = "snacks_layout_box",
            text = "󰙅  Explorador",
            highlight = "Directory",
            text_align = "left",
          },
          {
            filetype = "dapui_scopes",
            text = "  Depurador (DAP)",
            highlight = "DapUIWinBar",
            text_align = "left",
          },
        },
      },
    },
  },

  -- 5. Breadcrumbs interactivos en la parte superior de la ventana (Fase 6)
  {
    "Bekaboo/dropbar.nvim",
    event = { "BufReadPost", "BufNewFile" },
    keys = {
      {
        "<leader>ub",
        function()
          local ok, api = pcall(require, "dropbar.api")
          if ok then
            api.pick()
          end
        end,
        desc = "Navegar Breadcrumbs (Dropbar)",
      },
    },
    opts = {
      bar = {
        hover = true,
        truncate = true,
        enable = function(buf, win, _)
          buf = vim._resolve_bufnr(buf)
          if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_win_is_valid(win) then
            return false
          end
          if vim.fn.win_gettype(win) ~= "" or vim.wo[win].winbar ~= "" then
            return false
          end

          local ft = vim.bo[buf].ft
          local name = vim.api.nvim_buf_get_name(buf)
          -- Excluir paneles internos de `nvim-dap-ui` / `nvim-dap` y `nvim-dbee` para preservar sus winbars propios
          if
            ft == "help"
            or ft == "dap-repl"
            or ft:match("^dapui_")
            or ft:match("^dbee")
            or name:find("DAP Console", 1, true)
          then
            return false
          end

          local uv = vim.uv or vim.loop
          local stat = name ~= "" and uv.fs_stat(name) or nil
          if stat and stat.size > 1024 * 1024 then
            return false
          end

          return vim.bo[buf].bt == "terminal"
            or ft == "markdown"
            or (function()
              local ok, parser = pcall(vim.treesitter.get_parser, buf)
              return ok and parser ~= nil
            end)()
            or not vim.tbl_isempty(vim.lsp.get_clients({
              bufnr = buf,
              method = "textDocument/documentSymbol",
            }))
        end,
        sources = function(buf, _)
          local sources = require("dropbar.sources")
          local utils = require("dropbar.utils")
          if vim.bo[buf].ft == "markdown" then
            return { sources.path, sources.markdown }
          end
          if vim.bo[buf].buftype == "terminal" then
            return { sources.terminal }
          end
          -- En Rust y Java, usar Treesitter nativo evita encolar/cancelar peticiones RPC `documentSymbol`
          -- continuas hacia `rust-analyzer`, `jdtls` y `spring-boot` en cada refresco o movimiento del cursor.
          local ft = vim.bo[buf].ft
          if ft == "rust" or ft == "java" then
            return { sources.path, sources.treesitter }
          end
          return {
            sources.path,
            utils.source.fallback({
              sources.lsp,
              sources.treesitter,
            }),
          }
        end,
      },
      menu = {
        win_configs = {
          border = "rounded",
        },
      },
    },
  },
}
