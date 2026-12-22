---@module "plugins.snacks"
--- Configuración centralizada de snacks.nvim (Dashboard, Indentación, Notifier y Picker)
return {
  "folke/snacks.nvim",
  opts = {
    -- Guías de indentación minimalistas con resaltado del bloque activo (scope)
    indent = {
      enabled = true,
      indent = {
        char = "▏",
      },
      scope = {
        enabled = true,
        char = "▏",
        underline = false,
        only_current = true,
      },
    },

    -- Notificaciones flotantes estilizadas con bordes redondeados
    notifier = {
      enabled = true,
      style = "fancy",
      top_down = true,
    },

    -- Dashboard de inicio con banner personalizado y accesos rápidos a AGY y Kiro
    dashboard = {
      preset = {
        header = [[
   ▄▄▄▄███▄▄▄▄      ▄████████  ▄████████    ▄█    █▄     ▄█  ███▄▄▄▄      ▄████████ 
 ▄██▀▀▀███▀▀▀██▄   ███    ███ ███    ███   ███    ███   ███  ███▀▀▀██▄   ███    ███ 
 ███   ███   ███   ███    ███ ███    █▀    ███    ███   ███▌ ███   ███   ███    █▀  
 ███   ███   ███   ███    ███ ███         ▄███▄▄▄▄███▄▄ ███▌ ███   ███  ▄███▄▄▄     
 ███   ███   ███ ▀███████████ ███        ▀▀███▀▀▀▀███▀  ███▌ ███   ███ ▀▀███▀▀▀     
 ███   ███   ███   ███    ███ ███    █▄    ███    ███   ███  ███   ███   ███    █▄  
 ███   ███   ███   ███    ███ ███    ███   ███    ███   ███  ███   ███   ███    ███ 
  ▀█   ███   █▀    ███    █▀  ████████▀    ███    █▀    █▀    ▀█   █▀    ██████████ 
        ]],
        -- stylua: ignore
        ---@type snacks.dashboard.Item[]
        keys = {
          { icon = " ", key = "f", desc = "Buscar Archivo", action = ":lua Snacks.dashboard.pick('files')" },
          { icon = " ", key = "n", desc = "Nuevo Archivo", action = ":ene | startinsert" },
          { icon = " ", key = "g", desc = "Buscar Texto (Grep)", action = ":lua Snacks.dashboard.pick('live_grep')" },
          { icon = " ", key = "r", desc = "Archivos Recientes", action = ":lua Snacks.dashboard.pick('oldfiles')" },
          { icon = "🚀 ", key = "a", desc = "Antigravity CLI (AGY)", action = function() vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<leader>ag", true, false, true), "m", false) end },
          { icon = "🤖 ", key = "k", desc = "Kiro CLI", action = function() vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<leader>kk", true, false, true), "m", false) end },
          { icon = "🗄️ ", key = "d", desc = "Bases de Datos (DBee)", action = ":Dbee toggle" },
          { icon = " ", key = "c", desc = "Configuración Neovim", action = ":lua Snacks.dashboard.pick('files', {cwd = vim.fn.stdpath('config')})" },
          { icon = " ", key = "s", desc = "Restaurar Sesión", section = "session" },
          { icon = " ", key = "x", desc = "Lazy Extras", action = ":LazyExtras" },
          { icon = "󰒲 ", key = "l", desc = "Lazy Plugins", action = ":Lazy" },
          { icon = " ", key = "q", desc = "Salir", action = ":qa" },
        },
      },
    },

    picker = {
      sources = {
        -- Explorador lateral (<Space>e): oculta los dotfiles e ignorados por defecto,
        -- pero muestra SIEMPRE los archivos ocultos de la lista blanca (include)
        explorer = {
          hidden = false,
          ignored = false,
          include = {
            ".cargo",
            ".env*",
            ".dbee.json",
            ".gitignore",
            ".dockerignore",
            ".github",
            ".gitlab-ci.yml",
            ".editorconfig",
            ".prettierrc*",
            ".eslintrc*",
          },
          exclude = {
            ".git",
            ".DS_Store",
            "__pycache__",
            ".pytest_cache",
            ".mypy_cache",
            ".ruff_cache",
            ".gradle",
            ".settings",
            ".classpath",
            ".project",
            ".factorypath",
          },
        },
        -- Buscador de archivos (<Space><Space>):
        files = {
          hidden = true, -- Muestra archivos ocultos (dotfiles)
          ignored = false, -- Cambia a true si también quieres ver los ignorados por .gitignore
          exclude = {
            ".git",
            ".DS_Store",
            "__pycache__",
            ".pytest_cache",
            ".mypy_cache",
            ".ruff_cache",
            ".venv",
            "node_modules",
            "target",
            "build",
            ".gradle",
            ".settings",
            ".classpath",
            ".project",
            ".factorypath",
          },
        },
      },
    },
  },
}
