---@module "plugins.dap"
--- ============================================================================
--- Suite Profesional de Depuración (DAP UI, Virtual Text, Flotantes y Flujo IDE)
--- ============================================================================
--- Extiende `lazyvim.plugins.extras.dap.core` para Java/Spring, Python, Rust y Go:
---   1. Layout ergonómico de 2 zonas sin micro-paneles:
---      • Sidebar izquierda (44 cols): Scopes (55%), Call Stack (25%), Watches (20%).
---      • Bandeja inferior (12 líneas): Console (72% para logs/stdout) + REPL (28%).
---   2. Persistencia post-ejecución: mantiene `console` y `repl` abiertos cuando el
---      proceso termina o falla para no perder stacktraces ni logs finales.
---   3. Paneles flotantes centrados bajo demanda (`<leader>df`, `<leader>dL`, `<leader>dW`)
---      con bordes redondeados armónicos con Solarized Osaka.
---   4. Encabezados `winbar` contextuales por panel en modo split y barra interactiva
---      de controles DAP sobre el REPL.
---   5. Texto virtual limpio al final de línea (`eol`) con truncamiento inteligente
---      para evitar saltos horizontales de código y desbordes por estructuras grandes.
--- ============================================================================

local MAX_VIRT_TEXT_LEN = 80

--- Metadatos visuales de cada elemento de `nvim-dap-ui` para encabezados y selector flotante
---@type table<string, { icon: string, label: string, hint: string, desc: string }>
local ELEMENT_META = {
  scopes = {
    icon = "󰂥",
    label = "Scopes",
    hint = "Variables & Args",
    desc = "Variables locales, argumentos y estado del frame actual",
  },
  stacks = {
    icon = "󰓩",
    label = "Call Stack",
    hint = "Threads & Frames",
    desc = "Pila de llamadas e hilos activos (<CR>: saltar al frame)",
  },
  watches = {
    icon = "󰈈",
    label = "Watches",
    hint = "i: nueva expr │ e: editar │ d: borrar",
    desc = "Expresiones personalizadas vigiladas en tiempo real",
  },
  breakpoints = {
    icon = "󰃤",
    label = "Breakpoints",
    hint = "o: ir │ t: activar/desactivar │ d: borrar",
    desc = "Todos los puntos de interrupción y condiciones activas",
  },
  console = {
    icon = "󰆍",
    label = "Console",
    hint = "stdout / stderr",
    desc = "Salida estándar y logs del proceso depurado",
  },
  repl = {
    icon = "󰞷",
    label = "REPL",
    hint = "Evaluación interactiva",
    desc = "Consola interactiva del protocolo DAP",
  },
}

--- Mapa `filetype -> clave de ELEMENT_META` para asignar `winbar` en splits fijos
local FILETYPE_TO_ELEMENT = {
  dapui_scopes = "scopes",
  dapui_stacks = "stacks",
  dapui_watches = "watches",
  dapui_breakpoints = "breakpoints",
  dapui_console = "console",
}

--- Orden determinista para el selector interactivo `<leader>df`
local FLOAT_MENU_ORDER = { "scopes", "breakpoints", "watches", "stacks", "console", "repl" }

--- Abre un elemento de `nvim-dap-ui` en una ventana flotante centrada y enfocada
---@param element string Identificador del elemento (`scopes`, `breakpoints`, etc.)
local function open_centered_float(element)
  local ok, dapui = pcall(require, "dapui")
  if not ok then
    return
  end

  local meta = ELEMENT_META[element]
  local title = meta and string.format(" %s %s ", meta.icon, meta.label) or (" " .. element .. " ")
  local width = math.max(50, math.floor(vim.o.columns * 0.72))
  local height = math.max(14, math.floor((vim.o.lines - vim.o.cmdheight) * 0.65))

  dapui.float_element(element, {
    width = width,
    height = height,
    enter = true,
    position = "center",
    title = title,
  })
end

--- Muestra un selector interactivo (`vim.ui.select` / Snacks Picker) para abrir cualquier panel DAP flotante
local function pick_dap_float()
  local ok_dap, dap = pcall(require, "dap")
  local has_session = ok_dap and dap.session() ~= nil

  ---@type { id: string, text: string }[]
  local items = {}
  for _, id in ipairs(FLOAT_MENU_ORDER) do
    local meta = ELEMENT_META[id]
    local requires_session = (id == "scopes" or id == "stacks")
    local badge = (requires_session and not has_session) and " [requiere sesión activa]" or ""
    items[#items + 1] = {
      id = id,
      text = string.format("%s  %-12s │ %s%s", meta.icon, meta.label, meta.desc, badge),
    }
  end

  vim.ui.select(items, {
    prompt = "  Abrir Panel DAP Flotante:",
    format_item = function(item)
      return item.text
    end,
  }, function(choice)
    if choice then
      open_centered_float(choice.id)
    end
  end)
end

--- Termina cualquier sesión activa, limpia texto virtual y cierra todos los paneles de `nvim-dap-ui`
local function terminate_and_close_ui()
  local ok_dap, dap = pcall(require, "dap")
  if ok_dap and dap.session() then
    pcall(dap.terminate)
  end

  local ok_vt, vt = pcall(require, "nvim-dap-virtual-text")
  if ok_vt and type(vt.refresh) == "function" then
    pcall(vt.refresh)
  end

  local ok_dapui, dapui = pcall(require, "dapui")
  if ok_dapui then
    dapui.close({})
  end
end

--- Configura encabezados `winbar` limpios para los paneles split de `nvim-dap-ui`
--- (Omite ventanas flotantes, que ya cuentan con `FloatTitle` centrado en el borde)
local function setup_dapui_winbars()
  local group = vim.api.nvim_create_augroup("CustomDapUIWinbar", { clear = true })

  local function apply_winbar(buf)
    if not buf or not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    local elem_key = FILETYPE_TO_ELEMENT[vim.bo[buf].filetype]
    if not elem_key then
      return
    end

    local meta = ELEMENT_META[elem_key]
    local header = string.format("%%#DapUIWinBar# %s %s %%#Comment#│ %s%%*", meta.icon, meta.label, meta.hint)

    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
      if vim.api.nvim_win_is_valid(win) then
        local win_cfg = vim.api.nvim_win_get_config(win)
        local is_float = win_cfg.relative ~= nil and win_cfg.relative ~= ""
        vim.wo[win].winbar = is_float and "" or header
      end
    end
  end

  vim.api.nvim_create_autocmd({ "FileType", "BufWinEnter" }, {
    group = group,
    callback = function(ev)
      if FILETYPE_TO_ELEMENT[vim.bo[ev.buf].filetype] then
        vim.schedule(function()
          apply_winbar(ev.buf)
        end)
      end
    end,
  })
end

return {
  -- 1. Iconos semánticos de alta visibilidad en el gutter para Breakpoints, LogPoints y Ejecución
  {
    "LazyVim/LazyVim",
    opts = {
      icons = {
        dap = {
          Stopped = { "󰁕 ", "DapStoppedIcon", "DapStoppedLine" },
          Breakpoint = { " ", "DapBreakpointIcon" },
          BreakpointCondition = { " ", "DapBreakpointConditionIcon" },
          BreakpointRejected = { " ", "DiagnosticError" },
          LogPoint = { "󰛿 ", "DapLogPointIcon" },
        },
      },
    },
  },

  -- 2. Atajos complementarios de flujo de depuración sobre `nvim-dap`
  {
    "mfussenegger/nvim-dap",
    optional = true,
    keys = {
      {
        "<leader>dM",
        function()
          local msg = vim.fn.input("Mensaje de LogPoint ({expr} para interpolar): ")
          if msg ~= "" then
            require("dap").set_breakpoint(nil, nil, msg)
          end
        end,
        desc = "LogPoint (Breakpoint sin pausa)",
      },
      {
        "<leader>dX",
        function()
          require("dap").clear_breakpoints()
          vim.notify("Todos los breakpoints han sido eliminados", vim.log.levels.INFO, { title = "DAP" })
        end,
        desc = "Limpiar todos los Breakpoints",
      },
      {
        "<leader>dq",
        terminate_and_close_ui,
        desc = "Terminar sesión y cerrar DAP UI",
      },
    },
  },

  -- 3. Texto virtual en línea sin desplazamientos de código (`eol`) y con truncamiento limpio
  {
    "theHamsta/nvim-dap-virtual-text",
    optional = true,
    keys = {
      {
        "<leader>dv",
        function()
          require("nvim-dap-virtual-text").toggle()
        end,
        desc = "Alternar Virtual Text (DAP)",
      },
    },
    opts = {
      enabled = true,
      enable_commands = true,
      highlight_changed_variables = true,
      highlight_new_as_changed = false,
      show_stop_reason = true,
      commented = true,
      only_first_definition = true,
      all_references = false,
      clear_on_continue = false,
      -- `eol` evita que `inline` (default en Neovim 0.10+) desplace el código horizontalmente al hacer step
      virt_text_pos = "eol",
      display_callback = function(variable, _, _, _, options)
        local clean_val = (variable.value or ""):gsub("%s+", " ")
        if vim.fn.strchars(clean_val) > MAX_VIRT_TEXT_LEN then
          clean_val = vim.fn.strcharpart(clean_val, 0, MAX_VIRT_TEXT_LEN) .. "…"
        end
        if options.virt_text_pos == "inline" then
          return " = " .. clean_val
        end
        return string.format("%s = %s", variable.name, clean_val)
      end,
    },
  },

  -- 4. Interfaz principal `nvim-dap-ui`: layouts optimizados, flotantes redondeados y consola persistente
  {
    "rcarriga/nvim-dap-ui",
    optional = true,
    keys = {
      {
        "<leader>du",
        function()
          require("dapui").toggle({ reset = true })
        end,
        desc = "Alternar DAP UI Completa",
      },
      {
        "<leader>dU",
        function()
          require("dapui").open({ reset = true })
        end,
        desc = "Restaurar proporciones de DAP UI",
      },
      {
        "<leader>dS",
        function()
          require("dapui").toggle({ layout = 1, reset = true })
        end,
        desc = "Alternar Sidebar DAP (Variables/Stack)",
      },
      {
        "<leader>dK",
        function()
          require("dapui").toggle({ layout = 2, reset = true })
        end,
        desc = "Alternar Bandeja Inferior DAP (Console/REPL)",
      },
      {
        "<leader>df",
        pick_dap_float,
        desc = "Selector de Paneles Flotantes DAP",
      },
      {
        "<leader>dL",
        function()
          open_centered_float("breakpoints")
        end,
        desc = "Breakpoints en Ventana Flotante",
      },
      {
        "<leader>dW",
        function()
          open_centered_float("watches")
        end,
        desc = "Watches en Ventana Flotante",
      },
      {
        "<leader>de",
        function()
          require("dapui").eval()
        end,
        desc = "Evaluar expresión (1x ver, 2x enfocar)",
        mode = { "n", "x" },
      },
    },
    opts = {
      icons = {
        expanded = "",
        collapsed = "",
        current_frame = "",
      },
      mappings = {
        expand = { "<CR>", "<2-LeftMouse>" },
        open = "o",
        remove = "d",
        edit = "e",
        repl = "r",
        toggle = "t",
        watch = "w",
      },
      expand_lines = true,
      force_buffers = true,
      layouts = {
        -- Layout 1: Sidebar izquierda enfocada en inspección de estado en tiempo real
        -- (`breakpoints` pasa a ventana flotante con `<leader>dL` para dar 55% de altura a `scopes`)
        {
          elements = {
            { id = "scopes", size = 0.55 },
            { id = "stacks", size = 0.25 },
            { id = "watches", size = 0.20 },
          },
          size = 44,
          position = "left",
        },
        -- Layout 2: Bandeja inferior enfocada en logs de aplicación (`console` 72%) + `repl` (28%)
        {
          elements = {
            { id = "console", size = 0.72 },
            { id = "repl", size = 0.28 },
          },
          size = 12,
          position = "bottom",
        },
      },
      floating = {
        max_height = 0.75,
        max_width = 0.78,
        border = "rounded",
        mappings = {
          close = { "q", "<Esc>" },
        },
      },
      controls = {
        enabled = true,
        element = "repl",
        icons = {
          pause = "",
          play = "",
          step_into = "",
          step_over = "",
          step_out = "",
          step_back = "",
          run_last = "",
          terminate = "",
          disconnect = "",
        },
      },
      render = {
        indent = 2,
        -- Evita que firmas genéricas extensas en Java/Spring o Rust oculten el valor real
        max_type_length = 28,
        max_value_lines = 60,
      },
    },
    config = function(_, opts)
      local dap = require("dap")
      local dapui = require("dapui")

      dapui.setup(opts)
      setup_dapui_winbars()

      -- Permitir abrir `console` y `repl` en ventana flotante incluso tras finalizar la sesión
      if dapui.elements and dapui.elements.console then
        dapui.elements.console.allow_without_session = true
      end
      if dapui.elements and dapui.elements.repl then
        dapui.elements.repl.allow_without_session = true
      end

      -- Abrir automáticamente la UI al iniciar una sesión con proporciones limpias.
      -- Deliberadamente NO registramos autocierre en `event_terminated` / `event_exited`
      -- para conservar visibles los logs finales y stacktraces en `console`
      -- (usa `<leader>du` para ocultar o `<leader>dq` para terminar y cerrar todo).
      dap.listeners.after.event_initialized["dapui_config"] = function()
        dapui.open({ reset = true })
      end
      dap.listeners.before.event_terminated["dapui_config"] = nil
      dap.listeners.before.event_exited["dapui_config"] = nil
    end,
  },
}
