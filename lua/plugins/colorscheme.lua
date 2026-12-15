---@module "plugins.colorscheme"
--- Configuración del esquema de color principal (Solarized Osaka) con transparencia
--- estilo craftzdog (Kitty blur) y bordes flotantes unificados en tonos Solarized.
return {
  {
    "craftzdog/solarized-osaka.nvim",
    lazy = false,
    priority = 1000, -- Cargar antes que los demás plugins para evitar parpadeos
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
      },

      -- Cohesión visual con la paleta nativa de Solarized Osaka (bordes cyan y títulos yellow)
      on_highlights = function(hl, c)
        local float_bg = c.bg_float -- Evalúa a c.none cuando floats = "transparent"
        local accent = c.cyan500 or c.cyan
        local title = c.yellow500 or c.yellow
        local warn = c.orange500 or c.orange
        local err = c.red500 or c.red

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
      end,
    },
    config = function(_, opts)
      require("solarized-osaka").setup(opts)
      vim.cmd.colorscheme("solarized-osaka")
    end,
  },
}
