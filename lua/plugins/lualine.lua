---@module "plugins.lualine"
--- ============================================================================
--- Barra de Estado Moderna Estilo "Píldora" (Pill / Bubble Lualine)
--- ============================================================================
--- Características:
---   1. Separadores redondeados tipo cápsula (`` / ``) y divisores sutiles (`│`).
---   2. Cápsula de modo con icono de Neovim (``) y reloj estilizado a la derecha.
---   3. Indicador asíncrono no bloqueante de Antigravity (`/tmp/ag_status.json`).
---   4. Indicador automático de consola Spring Boot activa (`🍃 Spring`, `count = 3`).
---   (Los indicadores `🤖 Kiro` [`count = 2`] y `🦀 Cargo` [`count = 4`] se inyectan
---    desde `lua/plugins/kiro.lua` y `lua/plugins/rust.lua`, respectivamente).
--- ============================================================================

local uv = vim.uv or vim.loop
local STATUS_FILE = "/tmp/ag_status.json"
local CHECK_INTERVAL_NS = 500 * 1e6 -- Limita verificaciones fs_stat a 1 cada 500ms
local STATUS_TTL_SEC = 180 -- Expira estados huérfanos si agy cerró inesperadamente
local MAX_READ_BYTES = 4096

local cached_status = ""
local last_mtime_key = nil
local last_check_ns = 0
local in_flight = false

--- Verifica en O(1) si existe una sesión interactiva de AGY abierta en Neovim
---@return boolean
local function agy_term_is_active()
  local fn = _G._agy_is_active
  if type(fn) == "function" then
    return fn()
  end
  return false
end

--- Parsea el contenido JSON del archivo de estado de Antigravity
---@param content string|nil
---@return string
local function parse_status(content)
  if not content or content == "" then
    return ""
  end
  local ok, data = pcall(vim.json.decode, content)
  if ok and type(data) == "table" and type(data.state) == "string" and data.state ~= "" then
    if data.state == "idle" then
      return ""
    end
    return "🚀 " .. data.state
  end
  return ""
end

--- Actualiza la caché y solicita refresco de Lualine solo si el texto cambió
---@param new_status string
local function update_cache(new_status)
  if new_status ~= cached_status then
    cached_status = new_status
    local ok_lualine, lualine = pcall(require, "lualine")
    if ok_lualine then
      pcall(function()
        lualine.refresh()
      end)
    end
  end
end

--- Lee el estado de Antigravity de forma asíncrona y con throttling por mtime
local function refresh_status()
  if in_flight then
    return
  end

  local now = uv.hrtime()
  if last_check_ns ~= 0 and (now - last_check_ns) < CHECK_INTERVAL_NS then
    return
  end

  last_check_ns = now
  in_flight = true

  uv.fs_stat(STATUS_FILE, function(stat_err, stat)
    if stat_err or not stat then
      last_mtime_key = nil
      in_flight = false
      if cached_status ~= "" then
        vim.schedule(function()
          update_cache("")
        end)
      end
      return
    end

    -- Ignorar archivos obsoletos si el proceso anterior terminó sin disparar hook Stop
    local age_sec = os.time() - (stat.mtime and stat.mtime.sec or 0)
    if age_sec > STATUS_TTL_SEC then
      last_mtime_key = nil
      in_flight = false
      if cached_status ~= "" then
        vim.schedule(function()
          update_cache("")
        end)
      end
      return
    end

    local mtime_key = string.format("%d:%d:%d", stat.mtime.sec, stat.mtime.nsec, stat.size)
    if mtime_key == last_mtime_key then
      in_flight = false
      return
    end

    if stat.size == 0 then
      last_mtime_key = mtime_key
      in_flight = false
      vim.schedule(function()
        update_cache("")
      end)
      return
    end

    uv.fs_open(STATUS_FILE, "r", 438, function(open_err, fd)
      if open_err or not fd then
        in_flight = false
        return
      end

      uv.fs_read(fd, math.min(stat.size, MAX_READ_BYTES), 0, function(read_err, content)
        uv.fs_close(fd, function() end)
        in_flight = false
        if read_err then
          return
        end

        last_mtime_key = mtime_key
        vim.schedule(function()
          update_cache(parse_status(content))
        end)
      end)
    end)
  end)
end

--- Verifica en O(1) si el runner de Spring Boot (`lua/plugins/java.lua`) tiene un proceso activo
---@return boolean
local function spring_boot_is_active()
  local fn = _G._spring_runner_is_active
  if type(fn) == "function" then
    return fn()
  end
  return false
end

local capslock_led_paths = nil

--- Verifica si Caps Lock está activado leyendo los LEDs del kernel en Linux/Wayland
---@return boolean
local function is_capslock_on()
  if not capslock_led_paths then
    capslock_led_paths = vim.fn.glob("/sys/class/leds/input*::capslock/brightness", false, true)
  end
  for _, path in ipairs(capslock_led_paths) do
    local f = io.open(path, "r")
    if f then
      local val = f:read("*l")
      f:close()
      if val == "1" then
        return true
      end
    end
  end
  return false
end

return {
  "nvim-lualine/lualine.nvim",
  opts = function(_, opts)
    opts.options = vim.tbl_deep_extend("force", opts.options or {}, {
      theme = "auto",
      section_separators = { left = "", right = "" },
      component_separators = { left = "│", right = "│" },
    })

    opts.sections = opts.sections or {}

    -- Cápsula izquierda (Modo actual con icono de Neovim)
    opts.sections.lualine_a = {
      {
        "mode",
        icon = "",
        separator = { left = "", right = "" },
        padding = { left = 1, right = 1 },
      },
    }

    -- Cápsula derecha (Hora con bordes redondeados)
    opts.sections.lualine_z = {
      {
        function()
          return " " .. os.date("%R")
        end,
        separator = { left = "", right = "" },
        padding = { left = 1, right = 1 },
      },
    }

    opts.sections.lualine_x = opts.sections.lualine_x or {}

    refresh_status()

    local function agent_status()
      refresh_status()
      if cached_status ~= "" then
        return cached_status
      end
      if agy_term_is_active() then
        return "🚀 AGY"
      end
      return ""
    end

    -- 1. Indicador de runner de Spring Boot activo (tono green Solarized Osaka)
    table.insert(opts.sections.lualine_x, 1, {
      function()
        return "🍃 Spring"
      end,
      cond = spring_boot_is_active,
      color = { fg = "#859900", gui = "bold" },
    })

    -- 2. Indicador asíncrono de estado de Antigravity (AGY - tono orange Solarized Osaka)
    table.insert(opts.sections.lualine_x, 1, {
      agent_status,
      color = { fg = "#cb4b16", gui = "bold" },
    })

    -- 3. Indicador de Caps Lock activado (Wayland/Linux sysfs - tono yellow Solarized Osaka)
    table.insert(opts.sections.lualine_x, 1, {
      function()
        return "󰪛 CAPS"
      end,
      cond = is_capslock_on,
      color = { fg = "#b58900", gui = "bold" },
    })
  end,
}
