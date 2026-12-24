---@module "plugins.snacks"
--- Centralized configuration for snacks.nvim (Dashboard, Indent, Notifier, and Picker)
return {
  "folke/snacks.nvim",
  opts = {
    -- Minimalist indentation guides with active block highlighting (scope)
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

    -- Styled floating notifications with rounded borders
    notifier = {
      enabled = true,
      style = "fancy",
      top_down = true,
    },

    -- Startup dashboard with custom banner and quick shortcuts to AGY and Kiro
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
          { icon = " ", key = "f", desc = "Find File", action = ":lua Snacks.dashboard.pick('files')" },
          { icon = " ", key = "n", desc = "New File", action = ":ene | startinsert" },
          { icon = " ", key = "g", desc = "Find Text (Grep)", action = ":lua Snacks.dashboard.pick('live_grep')" },
          { icon = " ", key = "r", desc = "Recent Files", action = ":lua Snacks.dashboard.pick('oldfiles')" },
          { icon = "🚀 ", key = "a", desc = "Antigravity CLI (AGY)", action = function() vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<leader>ag", true, false, true), "m", false) end },
          { icon = "🤖 ", key = "k", desc = "Kiro CLI", action = function() vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<leader>kk", true, false, true), "m", false) end },
          { icon = "🗄️ ", key = "d", desc = "Databases (DBee)", action = ":Dbee toggle" },
          { icon = " ", key = "c", desc = "Neovim Config", action = ":lua Snacks.dashboard.pick('files', {cwd = vim.fn.stdpath('config')})" },
          { icon = " ", key = "s", desc = "Restore Session", section = "session" },
          { icon = " ", key = "x", desc = "Lazy Extras", action = ":LazyExtras" },
          { icon = "󰒲 ", key = "l", desc = "Lazy Plugins", action = ":Lazy" },
          { icon = " ", key = "q", desc = "Quit", action = ":qa" },
        },
      },
    },

    picker = {
      sources = {
        -- Side explorer (<Space>e): hides dotfiles and ignored files by default,
        -- but ALWAYS shows hidden files in the whitelist (include)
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
        -- File finder (<Space><Space>):
        files = {
          hidden = true, -- Show hidden files (dotfiles)
          ignored = false, -- Set to true if you also want to see files ignored by .gitignore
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
