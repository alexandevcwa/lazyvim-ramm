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
        sources = function(buf, _)
          local sources = require("dropbar.sources")
          local utils = require("dropbar.utils")
          if vim.bo[buf].ft == "markdown" then
            return { sources.path, sources.markdown }
          end
          if vim.bo[buf].buftype == "terminal" then
            return { sources.terminal }
          end
          -- En Rust, usar Treesitter nativo evita encolar peticiones RPC `documentSymbol`
          -- hacia `rust-analyzer` al abrir el archivo o en cada movimiento del cursor.
          if vim.bo[buf].ft == "rust" then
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
