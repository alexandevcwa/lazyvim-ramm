---@module "plugins.colorscheme"
--- Configuración del esquema de color principal (OneDark).
return {
  {
    "navarasu/onedark.nvim",
    lazy = false,
    priority = 1000, -- Cargar antes que los demás plugins para evitar parpadeos
    opts = {
      style = "deep", -- dark, darker, cool, deep, warm, warmer
    },
    config = function(_, opts)
      require("onedark").setup(opts)
      require("onedark").load()
    end,
  },
  {
    "xero/miasma.nvim",
    enabled = false,
    lazy = false,
    priority = 1000,
    config = function()
      vim.cmd.colorscheme("miasma")
    end,
  },
  {
    "craftzdog/solarized-osaka.nvim",
    enabled = false,
    lazy = false,
    priority = 1000,
    opts = {
      -- Estilo clásico de craftzdog: transparencia activa para aprovechar el blur de Kitty.
      -- (Si algún día prefieres fondo oscuro sólido, cambia `transparent = false`
      -- y en `styles` pon `sidebars = "dark"` y `floats = "dark"`).
      transparent = true,
      terminal_colors = true,
      dim_inactive = false, -- Desactivado para mantener uniforme la transparencia entre splits
      lualine_bold = true,
      hide_inactive_statusline = false,

      styles = {
        comments = { italic = true },
        keywords = { italic = true },
        functions = { bold = true },
        variables = {},
        sidebars = "transparent",
        floats = "transparent",
      },

      sidebars = {
        "qf",
        "help",
        "terminal",
        "snacks_layout_box",
        "neo-tree",
        "dapui_scopes",
        "dapui_breakpoints",
        "dapui_stacks",
        "dapui_watches",
        "dapui_console",
        "dap-repl",
        "dbee",
      },

      -- Cohesión visual con la paleta nativa de Solarized Osaka (bordes cyan y títulos yellow)
      on_highlights = function(hl, c)
        local float_bg = c.bg_float -- Evalúa a c.none cuando floats = "transparent"
        local accent = c.cyan500 or c.cyan
        local title = c.yellow500 or c.yellow
        local warn = c.orange500 or c.orange
        local err = c.red500 or c.red
        local green = c.green500 or c.green
        local violet = c.violet500 or c.violet

        -- Tipografía enriquecida adicional en Treesitter
        hl["@keyword.conditional"] = { fg = c.green500 or c.green, italic = true }
        hl["@variable.parameter"] = { fg = c.orange500 or c.orange, italic = true }
        hl["@module"] = { fg = c.blue500 or c.blue, italic = true }

        -- Ventanas flotantes generales, línea activa y separadores de splits
        hl.NormalFloat = { fg = c.fg, bg = float_bg }
        hl.FloatBorder = { fg = accent, bg = float_bg }
        hl.FloatTitle = { fg = title, bg = float_bg, bold = true }
        hl.CursorLineNr = { fg = title, bold = true }
        hl.WinSeparator = { fg = c.base02 }

        -- Which-Key (preset Helix)
        hl.WhichKeyNormal = { fg = c.fg, bg = float_bg }
        hl.WhichKeyBorder = { fg = accent, bg = float_bg }
        hl.WhichKeyTitle = { fg = title, bg = float_bg, bold = true }

        -- Snacks Picker & Notifier
        hl.SnacksPickerBorder = { fg = accent, bg = float_bg }
        hl.SnacksPickerTitle = { fg = title, bg = float_bg, bold = true }
        hl.SnacksNotifierBorderInfo = { fg = accent, bg = float_bg }
        hl.SnacksNotifierBorderWarn = { fg = warn, bg = float_bg }
        hl.SnacksNotifierBorderError = { fg = err, bg = float_bg }

        -- Blink.cmp (menú de autocompletado, documentación y firma)
        hl.BlinkCmpMenu = { fg = c.fg, bg = float_bg }
        hl.BlinkCmpMenuBorder = { fg = accent, bg = float_bg }
        hl.BlinkCmpDoc = { fg = c.fg, bg = float_bg }
        hl.BlinkCmpDocBorder = { fg = accent, bg = float_bg }
        hl.BlinkCmpSignatureHelpBorder = { fg = accent, bg = float_bg }
        hl.BlinkCmpKindVersion = { fg = green, bg = c.none }
        hl.BlinkCmpKindFeature = { fg = accent, bg = c.none }

        -- Crates.nvim (Cargo.toml virtual text y popups con píldoras Solarized)
        hl.CratesNvimVersion = { fg = green, italic = true }
        hl.CratesNvimUpgrade = { fg = title, bold = true }
        hl.CratesNvimPreRelease = { fg = warn, italic = true }
        hl.CratesNvimYanked = { fg = err, bold = true }
        hl.CratesNvimNoMatch = { fg = warn }
        hl.CratesNvimError = { fg = err }
        hl.CratesNvimPopupTitle = { fg = title, bg = float_bg, bold = true }
        hl.CratesNvimPopupPillText = { fg = c.base03 or "#002b36", bg = accent, bold = true }
        hl.CratesNvimPopupPillBorder = { fg = accent, bg = float_bg }
        hl.CratesNvimPopupLabel = { fg = accent, bold = true }
        hl.CratesNvimPopupUrl = { fg = violet, underline = true }

        -- Depuración (nvim-dap & nvim-dap-ui)
        hl.DapStoppedLine = { bg = c.yellow900 or c.base02 }
        hl.DapStoppedIcon = { fg = title, bold = true }
        hl.DapBreakpointIcon = { fg = err }
        hl.DapBreakpointConditionIcon = { fg = warn }
        hl.DapLogPointIcon = { fg = accent }
        hl.DapUIFloatNormal = { fg = c.fg, bg = float_bg }
        hl.DapUIFloatBorder = { fg = accent, bg = float_bg }
        hl.DapUIWinBar = { fg = title, bold = true }
        hl.DapUIScope = { fg = title, bold = true }
        hl.DapUIDecoration = { fg = accent }
        hl.DapUIType = { fg = violet, italic = true }
        hl.DapUIModifiedValue = { fg = warn, bold = true }
        hl.DapUICurrentFrameName = { fg = green, bold = true }
        hl.DapUIStoppedThread = { fg = title, bold = true }
        hl.DapUIPlayPause = { fg = green, bold = true }
        hl.DapUIRestart = { fg = green, bold = true }
        hl.DapUIStop = { fg = err, bold = true }
        hl.DapUIStepOver = { fg = accent }
        hl.DapUIStepInto = { fg = accent }
        hl.DapUIStepOut = { fg = accent }
        hl.DapUIStepBack = { fg = accent }
      end,
    },
    config = function(_, opts)
      require("solarized-osaka").setup(opts)
      vim.cmd.colorscheme("solarized-osaka")
    end,
  },
}
