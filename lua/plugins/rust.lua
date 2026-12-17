---@module "plugins.rust"
--- ============================================================================
--- Ecosistema Profesional de Rust para LazyVim (Backend, Sistemas, CLI y Wasm)
--- ============================================================================
--- Arquitectura calibrada para `Neovim 0.12+`, `rust-analyzer 1.96+`, `rustaceanvim`,
--- `crates.nvim`, `blink.cmp`, `Snacks.terminal`, `auto-save.nvim` y `neotest`:
---
---   1. Gobernanza de CPU, Paralelismo y Arranque 0 ms:
---      - Cero llamadas a `tempname()` o carga de módulos en el startup global de Neovim.
---      - `numThreads = "physical"` en el loop principal de `rust-analyzer 1.96+`,
---        `cachePriming.enable = false`, `procMacro.processes = 2` y `CARGO_BUILD_JOBS`
---        escalado al ~67 % de hilos lógicos (ej. 8 de 12), acelerando 2x `cargo check`
---        sin saturar la UI ni el sistema operativo.
---      - `lru.capacity = 256` e `imports` agrupados por `crate`/`self`.
---   2. Diagnósticos Fluidos sin Tormenta de Escrituras a Disco:
---      - Mientras editas: diagnósticos instantáneos Salsa en RAM (< 30 ms, 0 disco,
---        0 procesos `rustc`, sin `update_in_insert` intrusivo).
---      - Al guardar (`:w`) o cambiar de ventana/búfer (`auto-save.nvim`): ejecución de
---        `flyCheck` (`cargo check -p <crate> --all-targets`), conmutable a `clippy`
---        (`<leader>Rk`) o a modo Live Borrow-Check opcional (`<leader>Ru`).
---      - `cargo.targetDir = true` y `buildScripts.rebuildOnSave = false` para aislar
---        `target/rust-analyzer` sin bloquear `Cargo.lock` ni watchers externos.
---   3. Capacidades LSP Perezosas + Watcher Nativo en Servidor:
---      - Inyecta capacidades completas de `rustaceanvim` + `blink.cmp` + `debugSingle`
---        sin despertar `blink.cmp` antes de `InsertEnter`.
---      - Desactiva `didChangeWatchedFiles.dynamicRegistration` (evitando que Neovim
---        vigile `target/` en Lua) y delega a `files.watcher = "server"` + `files.exclude`.
---   4. Consistencia `.env` / `SQLX_OFFLINE` en los 4 Canales + Indicador O(1):
---      - Sincroniza `.env` y `.env.local` (con detección real de `[workspace]` y caché
---        por `mtime`) hacia `rust-analyzer`, `Snacks.terminal`, `neotest` y la fase de
---        compilación previa + ejecución `codelldb` de `nvim-dap`.
---      - Indicador `🦀 Cargo` en Lualine guiado por eventos `TermClose` en O(1).
--- ============================================================================

local uv = vim.uv or vim.loop

--- `true` en Windows nativo para ajustar extensiones y rutas del sistema
local is_windows = uv.os_uname().sysname:find("Windows") ~= nil

--- Paralelismo calibrado: núcleos físicos en RA + ~67 % de hilos lógicos para Cargo (ej. 8 de 12)
local LOGICAL_CPUS = (type(uv.available_parallelism) == "function" and uv.available_parallelism()) or 8
local CARGO_JOBS = math.max(4, math.min(8, math.floor(LOGICAL_CPUS * 0.67)))
local CACHE_PRIMING_THREADS = math.max(2, math.min(4, math.floor(LOGICAL_CPUS / 3)))
local PROC_MACRO_PROCESSES = LOGICAL_CPUS >= 8 and 2 or 1

--- Identificador dedicado en `Snacks.terminal` (1 = AGY, 2 = Kiro, 3 = Spring, 4 = Cargo)
local CARGO_TERM_COUNT = 4

---@type string|nil
local ra_logfile_cached = nil

--- Resuelve de forma 100 % perezosa la ruta del log de `rust-analyzer` (0 ms en startup global)
---@return string
local function get_ra_logfile()
  if ra_logfile_cached then
    return ra_logfile_cached
  end
  local ok_dir, log_dir = pcall(vim.fn.stdpath, "log")
  if ok_dir and type(log_dir) == "string" and log_dir ~= "" then
    pcall(vim.fn.mkdir, log_dir, "p")
    local stat = uv.fs_stat(log_dir)
    if stat and stat.type == "directory" then
      ra_logfile_cached = vim.fs.joinpath(log_dir, "rust-analyzer.log")
      return ra_logfile_cached
    end
  end
  ra_logfile_cached = vim.fn.tempname() .. "-rust-analyzer.log"
  return ra_logfile_cached
end

--- Patrones de claves sensibles para enmascarar en el inspector `.env` (<leader>Rv)
local SENSITIVE_KEY_PATTERNS = {
  "SECRET",
  "PASSWORD",
  "PASSWD",
  "PASS",
  "TOKEN",
  "API_KEY",
  "PRIVATE_KEY",
  "CREDENTIAL",
  "AUTH",
  "PWD",
}

---@type table<string, boolean>
local notified_messages = {}

--- Estado en caliente de `SQLX_OFFLINE` (`nil` = respetar `.env`/entorno, `true` = forzar offline)
---@type boolean|nil
local sqlx_offline_forced = nil

--- Emite una notificación única por sesión para evitar ruido visual
---@param msg string
---@param level integer
local function notify_once(msg, level)
  if notified_messages[msg] then
    return
  end
  notified_messages[msg] = true
  vim.schedule(function()
    vim.notify(msg, level, { title = "🦀 Rust (LazyVim)" })
  end)
end

--- ============================================================================
--- 1. Blindaje `rustup` + Resolución 0.01 ms + Diagnóstico Asíncrono de Toolchain
--- ============================================================================

--- Capa 3 de Blindaje: Detecta si existe un binario sombra de rust-analyzer en Mason
--- que pueda interferir en el PATH con el toolchain activo de rustup.
local function check_mason_shadow_binary()
  local base = vim.fn.stdpath("data") .. "/mason/bin/rust-analyzer"
  local candidates = is_windows and { base .. ".cmd", base .. ".exe", base .. ".ps1", base } or { base }
  for _, path in ipairs(candidates) do
    if uv.fs_stat(path) then
      notify_once(
        string.format(
          "Se detectó 'rust-analyzer' instalado en Mason (%s).\n"
            .. "Ejecuta :MasonUninstall rust-analyzer para evitar conflictos de ABI con rustup.",
          path
        ),
        vim.log.levels.WARN
      )
      return
    end
  end
end

---@type table<string, string>
local ra_bin_cache = {}

--- Resuelve la ruta del ejecutable `rust-analyzer` priorizando el shim nativo de `rustup`
---@return string
local function resolve_rust_analyzer_binary()
  local exe_suffix = is_windows and ".exe" or ""
  local home = uv.os_homedir() or vim.env.HOME or vim.env.USERPROFILE or ""
  local cargo_home = vim.env.CARGO_HOME or (home ~= "" and (home .. "/.cargo") or "")

  -- 1. Vía rápida (0 subprocesos): shims compilados nativos de rustup
  local rustup_shims = {}
  if cargo_home ~= "" then
    table.insert(rustup_shims, cargo_home .. "/bin/rust-analyzer" .. exe_suffix)
  end
  if not is_windows then
    table.insert(rustup_shims, "/usr/lib/rustup/bin/rust-analyzer")
  end

  for _, shim in ipairs(rustup_shims) do
    if uv.fs_stat(shim) then
      return shim
    end
  end

  -- 2. Respaldo cacheado por directorio de trabajo si rustup vive en una ruta no estándar
  local cwd = uv.cwd() or ""
  if ra_bin_cache[cwd] then
    return ra_bin_cache[cwd]
  end

  if vim.fn.executable("rustup") == 1 then
    local ok, proc = pcall(vim.system, { "rustup", "which", "rust-analyzer" }, { text = true, cwd = cwd })
    if ok and proc then
      local res = proc:wait(1200)
      if res and res.code == 0 and res.stdout then
        local bin = vim.trim(res.stdout)
        if bin ~= "" and uv.fs_stat(bin) then
          ra_bin_cache[cwd] = bin
          return bin
        end
      else
        notify_once(
          "El componente 'rust-analyzer' no está instalado en el toolchain activo de rustup.\n"
            .. "Ejecuta en tu terminal: rustup component add rust-analyzer rust-src",
          vim.log.levels.ERROR
        )
      end
    end
  end

  -- 3. Último respaldo en PATH evitando explícitamente el directorio de shims de Mason
  local mason_bin = vim.fs.normalize(vim.fn.stdpath("data") .. "/mason/bin")
  local fallback = vim.fn.exepath("rust-analyzer")
  if fallback ~= "" and not vim.startswith(vim.fs.normalize(fallback), mason_bin) then
    ra_bin_cache[cwd] = fallback
    return fallback
  end

  return "rust-analyzer"
end

--- Capa 4 de Blindaje: Comando completo de `rust-analyzer` incluyendo `--log-file` perezoso
---@return string[]
local function resolve_rust_analyzer_cmd()
  return { resolve_rust_analyzer_binary(), "--log-file", get_ra_logfile() }
end

--- Verifica de forma asíncrona si un cierre inesperado de `rust-analyzer` se debe a un
--- `rust-toolchain.toml` al que le falta el componente `rust-analyzer`.
---@param code integer
---@param signal integer
local function audit_ra_unexpected_exit(code, signal)
  if code == 0 or signal ~= 0 then
    return
  end
  vim.schedule(function()
    if vim.fn.executable("rustup") ~= 1 then
      return
    end
    local cwd = uv.cwd() or vim.fn.getcwd()
    vim.system({ "rustup", "which", "rust-analyzer" }, { text = true, cwd = cwd }, function(res)
      if res.code ~= 0 then
        notify_once(
          "rust-analyzer finalizó con error porque el toolchain activo del proyecto no incluye el componente.\n"
            .. "Ejecuta: rustup component add rust-analyzer rust-src",
          vim.log.levels.ERROR
        )
      end
    end)
  end)
end

--- ============================================================================
--- 2. Motor `.env` Automático (RA, `sqlx`, `Snacks`, `neotest` y `nvim-dap`)
--- ============================================================================

---@type table<string, { mtime_key: string, is_workspace: boolean }>
local manifest_workspace_cache = {}

---@type table<string, { mtime_key: string, entries: { key: string, raw_val: string }[] }>
local env_file_cache = {}

--- Comprueba con caché por `mtime` si un `Cargo.toml` define una sección `[workspace]`
---@param manifest_path string
---@return boolean
local function manifest_has_workspace(manifest_path)
  local stat = uv.fs_stat(manifest_path)
  if not stat or stat.type ~= "file" then
    return false
  end

  local mtime_key = string.format("%d:%d:%d", stat.mtime.sec, stat.mtime.nsec, stat.size)
  local cached = manifest_workspace_cache[manifest_path]
  if cached and cached.mtime_key == mtime_key then
    return cached.is_workspace
  end

  local ok, lines = pcall(vim.fn.readfile, manifest_path)
  local is_ws = false
  if ok and type(lines) == "table" then
    for _, raw in ipairs(lines) do
      if raw:match("^%s*%[%s*workspace%s*%]") or raw:match("^%s*%[%s*workspace%.") then
        is_ws = true
        break
      end
    end
  end

  manifest_workspace_cache[manifest_path] = {
    mtime_key = mtime_key,
    is_workspace = is_ws,
  }
  return is_ws
end

--- Descubre la raíz del crate más cercano y la raíz real del `[workspace]` Cargo
---@param start_path? string
---@return string|nil crate_root
---@return string|nil workspace_root
local function resolve_cargo_roots(start_path)
  local search_from = start_path
  if not search_from or search_from == "" then
    local buf_name = vim.api.nvim_buf_get_name(0)
    if buf_name ~= "" and vim.bo.buftype == "" then
      search_from = vim.fn.fnamemodify(buf_name, ":p:h")
    else
      search_from = uv.cwd() or vim.fn.getcwd()
    end
  end

  local manifests = vim.fs.find("Cargo.toml", { path = search_from, upward = true, limit = 6 })
  if #manifests == 0 then
    if uv.fs_stat(search_from .. "/Cargo.toml") then
      return search_from, search_from
    end
    return nil, nil
  end

  local crate_root = vim.fn.fnamemodify(manifests[1], ":p:h")
  local workspace_root = crate_root
  for i = #manifests, 2, -1 do
    if manifest_has_workspace(manifests[i]) then
      workspace_root = vim.fn.fnamemodify(manifests[i], ":p:h")
      break
    end
  end
  return crate_root, workspace_root
end

--- Limpia comillas, secuencias de escape, comentarios inline e interpolaciones `${VAR}`
---@param raw_val string
---@param current_vars table<string, string>
---@return string
local function parse_dotenv_value(raw_val, current_vars)
  local val = vim.trim(raw_val)
  if val == "" then
    return ""
  end

  local first = val:sub(1, 1)
  if first == "'" then
    local close_idx = val:find("'", 2, true)
    if close_idx then
      return val:sub(2, close_idx - 1)
    end
    return val:sub(2)
  elseif first == '"' then
    local inner = val:match('^"(.*)"%s*#?.*$') or val:match('^"(.*)"$') or val:sub(2)
    inner = inner:gsub('\\"', '"'):gsub("\\n", "\n"):gsub("\\r", "\r"):gsub("\\t", "\t")
    inner = inner:gsub("%${([%w_]+)}", function(k)
      return current_vars[k] or vim.env[k] or ""
    end)
    return inner
  end

  local comment_pos = val:find("%s+#")
  if comment_pos then
    val = vim.trim(val:sub(1, comment_pos - 1))
  end

  val = val:gsub("%${([%w_]+)}", function(k)
    return current_vars[k] or vim.env[k] or ""
  end)

  return val
end

--- Parsea un archivo `.env` individual (cacheado en RAM por `mtime`) y acumula sus variables
---@param filepath string
---@param target_vars table<string, string>
---@param ordered_keys string[]
---@return integer added_count
local function parse_env_file(filepath, target_vars, ordered_keys)
  local stat = uv.fs_stat(filepath)
  if not stat or stat.type ~= "file" then
    env_file_cache[filepath] = nil
    return 0
  end

  local mtime_key = string.format("%d:%d:%d", stat.mtime.sec, stat.mtime.nsec, stat.size)
  local cached = env_file_cache[filepath]
  local entries = cached and cached.mtime_key == mtime_key and cached.entries or nil

  if not entries then
    local ok, lines = pcall(vim.fn.readfile, filepath)
    if not ok or type(lines) ~= "table" then
      return 0
    end

    entries = {}
    for _, raw_line in ipairs(lines) do
      local line = vim.trim(raw_line)
      if line ~= "" and not vim.startswith(line, "#") then
        if line:match("^export%s+") then
          line = vim.trim(line:gsub("^export%s+", "", 1))
        end

        local key, raw_val = line:match("^([%a_][%w_%.%-]*)%s*=%s*(.*)$")
        if key and raw_val then
          table.insert(entries, { key = key, raw_val = raw_val })
        end
      end
    end

    env_file_cache[filepath] = {
      mtime_key = mtime_key,
      entries = entries,
    }
  end

  for _, entry in ipairs(entries) do
    local parsed_val = parse_dotenv_value(entry.raw_val, target_vars)
    if target_vars[entry.key] == nil then
      table.insert(ordered_keys, entry.key)
    end
    target_vars[entry.key] = parsed_val
  end

  return #entries
end

--- Carga `.env` y `.env.local` desde la raíz del workspace Cargo y el subdirectorio del crate
---@param start_path? string
---@return { vars: table<string, string>, keys: string[], files: string[], root: string|nil }
local function load_rust_dotenv(start_path)
  local crate_root, workspace_root = resolve_cargo_roots(start_path)
  if not workspace_root then
    return { vars = {}, keys = {}, files = {}, root = nil }
  end

  local dirs = { workspace_root }
  if crate_root and crate_root ~= workspace_root then
    table.insert(dirs, crate_root)
  end

  local vars = {}
  local ordered_keys = {}
  local loaded_files = {}

  for _, dir in ipairs(dirs) do
    for _, fname in ipairs({ ".env", ".env.local" }) do
      local fpath = dir .. "/" .. fname
      if parse_env_file(fpath, vars, ordered_keys) > 0 then
        table.insert(loaded_files, fpath)
      end
    end
  end

  if sqlx_offline_forced == true then
    if vars.SQLX_OFFLINE == nil then
      table.insert(ordered_keys, "SQLX_OFFLINE")
    end
    vars.SQLX_OFFLINE = "true"
  end

  return {
    vars = vars,
    keys = ordered_keys,
    files = loaded_files,
    root = workspace_root,
  }
end

--- Enmascara valores sensibles y contraseñas embebidas en URIs (`postgres://user:****@host/db`)
---@param key string
---@param val string
---@return string
local function mask_env_value(key, val)
  if val:match("^[%w%+%-%.]+://[^/:@]+:[^@]+@") then
    return (val:gsub("^([%w%+%-%.]+://[^/:@]+:)([^@]+)(@.*)$", "%1****%3"))
  end

  local upper = key:upper()
  for _, pat in ipairs(SENSITIVE_KEY_PATTERNS) do
    if upper:find(pat, 1, true) then
      return "********"
    end
  end
  return val
end

--- Muestra un resumen seguro de las variables `.env` y estado `SQLX_OFFLINE` del proyecto Rust
local function inspect_rust_dotenv()
  local dotenv = load_rust_dotenv()
  if not dotenv.root then
    vim.notify("No se detectó ningún Cargo.toml en la jerarquía actual.", vim.log.levels.WARN, {
      title = "🦀 Rust (.env)",
    })
    return
  end

  if #dotenv.keys == 0 then
    vim.notify(
      string.format("No hay variables en .env / .env.local (%s).", vim.fn.fnamemodify(dotenv.root, ":~")),
      vim.log.levels.INFO,
      { title = "🦀 Rust (.env)" }
    )
    return
  end

  local lines = {}
  for _, key in ipairs(dotenv.keys) do
    table.insert(lines, string.format("• %s = %s", key, mask_env_value(key, dotenv.vars[key] or "")))
  end

  local rel_files = {}
  for _, f in ipairs(dotenv.files) do
    table.insert(rel_files, vim.fn.fnamemodify(f, ":."))
  end
  local source_label = #rel_files > 0 and table.concat(rel_files, ", ") or "sesión en memoria"

  vim.notify(
    string.format("Variables activas (%s):\n%s", source_label, table.concat(lines, "\n")),
    vim.log.levels.INFO,
    { title = "🦀 Rust (.env & SQLx)" }
  )
end

--- ============================================================================
--- 3. Capacidades LSP (`rustaceanvim` + `blink.cmp` + `debugSingle`)
--- ============================================================================

--- Capacidades estáticas equivalentes a `blink.cmp.get_lsp_capabilities(nil, false)`
--- para evitar despertar `blink.cmp` en modo Normal antes de `InsertEnter`.
local BLINK_STATIC_LSP_CAPS = {
  textDocument = {
    completion = {
      completionItem = {
        snippetSupport = true,
        commitCharactersSupport = false,
        documentationFormat = { "markdown", "plaintext" },
        deprecatedSupport = true,
        preselectSupport = false,
        tagSupport = { valueSet = { 1 } },
        insertReplaceSupport = true,
        resolveSupport = {
          properties = {
            "documentation",
            "detail",
            "additionalTextEdits",
            "command",
            "data",
          },
        },
        insertTextModeSupport = { valueSet = { 1 } },
        labelDetailsSupport = true,
      },
      completionList = {
        itemDefaults = {
          "commitCharacters",
          "editRange",
          "insertTextFormat",
          "insertTextMode",
          "data",
        },
      },
      contextSupport = true,
      insertTextMode = 1,
    },
  },
}

--- Construye las capacidades LSP preservando TODAS las extensiones experimentales de
--- `rustaceanvim`, añadiendo `rust-analyzer.debugSingle`, fusionando `blink.cmp` sin
--- forzar su carga anticipada y desactivando el watcher `inotify` del cliente Lua.
---@return lsp.ClientCapabilities
local function build_rust_capabilities()
  local ok_srv, server_cfg = pcall(require, "rustaceanvim.config.server")
  local capabilities = (ok_srv and type(server_cfg.create_client_capabilities) == "function")
      and server_cfg.create_client_capabilities()
    or vim.lsp.protocol.make_client_capabilities()

  if capabilities.experimental and type(capabilities.experimental.commands) == "table" then
    local cmds = capabilities.experimental.commands.commands or {}
    if not vim.tbl_contains(cmds, "rust-analyzer.debugSingle") then
      table.insert(cmds, "rust-analyzer.debugSingle")
    end
    capabilities.experimental.commands.commands = cmds
  end

  if package.loaded["blink.cmp"] then
    local ok_blink, blink = pcall(require, "blink.cmp")
    if ok_blink and type(blink.get_lsp_capabilities) == "function" then
      capabilities = vim.tbl_deep_extend("force", capabilities, blink.get_lsp_capabilities(nil, false))
    end
  elseif not (_G.LazyVim and LazyVim.has) or LazyVim.has("blink.cmp") then
    capabilities = vim.tbl_deep_extend("force", capabilities, BLINK_STATIC_LSP_CAPS)
  end

  capabilities.workspace = capabilities.workspace or {}
  capabilities.workspace.fileOperations = vim.tbl_deep_extend("keep", capabilities.workspace.fileOperations or {}, {
    didRename = true,
    willRename = true,
  })
  capabilities.workspace.didChangeWatchedFiles = capabilities.workspace.didChangeWatchedFiles or {}
  capabilities.workspace.didChangeWatchedFiles.dynamicRegistration = false
  return capabilities
end

--- ============================================================================
--- 4. Depuración (`codelldb`, Filtro Anti-EOF y Hook `.env` en `nvim-dap`)
--- ============================================================================

--- Envuelve los argumentos de `codelldb terminal-agent` en sesiones DAP de Unix para silenciar
--- el falso aviso `EOF while parsing a value` al finalizar el binario depurado.
---@param args any
---@return any
local function wrap_codelldb_terminal_args(args)
  if type(args) == "table" and args[2] == "terminal-agent" then
    local wrapped = { "sh", "-c", '"$@" 2>/dev/null; exit 0', "codelldb-terminal" }
    vim.list_extend(wrapped, args)
    return wrapped
  end
  return args
end

local codelldb_eof_fix_installed = false

--- Instala de forma limpia y exclusiva sobre `dap.session` el filtro para `runInTerminal`
local function install_codelldb_eof_fix()
  if is_windows or codelldb_eof_fix_installed then
    return
  end

  local ok_session, Session = pcall(require, "dap.session")
  if not (ok_session and type(Session) == "table" and type(Session.handle_body) == "function") then
    return
  end

  codelldb_eof_fix_installed = true
  local orig_handle_body = Session.handle_body
  Session.handle_body = function(self, body)
    if type(body) == "table" and body.type == "request" and body.command == "runInTerminal" then
      if type(body.arguments) == "table" then
        body.arguments.args = wrap_codelldb_terminal_args(body.arguments.args)
      end
    end
    return orig_handle_body(self, body)
  end
end

local dap_rust_dotenv_installed = false

--- Inyecta automáticamente variables `.env` y `SQLX_OFFLINE` en sesiones DAP de Rust (`codelldb`/`lldb`)
local function install_dap_rust_dotenv_hook()
  if dap_rust_dotenv_installed then
    return
  end

  local ok_dap, dap = pcall(require, "dap")
  if not ok_dap or type(dap) ~= "table" then
    return
  end

  dap_rust_dotenv_installed = true
  dap.listeners.on_config["rust_cargo_dotenv"] = function(config)
    if type(config) ~= "table" or (config.type ~= "codelldb" and config.type ~= "lldb") then
      return config
    end

    local start_dir = type(config.cwd) == "string" and config.cwd or nil
    local dotenv = load_rust_dotenv(start_dir)
    if not dotenv.root or #dotenv.keys == 0 then
      return config
    end

    local cfg_copy = vim.deepcopy(config)
    if config.type == "codelldb" then
      cfg_copy.env = vim.tbl_extend("keep", cfg_copy.env or {}, dotenv.vars)
    else
      local env_list = type(cfg_copy.env) == "table" and vim.deepcopy(cfg_copy.env) or {}
      local existing_keys = {}
      for _, entry in ipairs(env_list) do
        local k = type(entry) == "string" and entry:match("^([^=]+)=") or nil
        if k then
          existing_keys[k] = true
        end
      end
      for _, k in ipairs(dotenv.keys) do
        if not existing_keys[k] then
          table.insert(env_list, string.format("%s=%s", k, dotenv.vars[k]))
        end
      end
      cfg_copy.env = env_list
    end

  return cfg_copy
  end
end

local rustacean_dap_build_dotenv_installed = false

--- Inyecta variables `.env` y `SQLX_OFFLINE` durante el `cargo build --message-format=json`
--- previo que ejecuta `rustaceanvim.dap.start` (evitando fallos de compilación en `sqlx::query!`)
local function install_rustacean_dap_build_dotenv_hook()
  if rustacean_dap_build_dotenv_installed then
    return
  end

  local ok_rdap, rdap = pcall(require, "rustaceanvim.dap")
  if not (ok_rdap and type(rdap) == "table" and type(rdap.start) == "function") then
    return
  end

  rustacean_dap_build_dotenv_installed = true
  local orig_start = rdap.start
  rdap.start = function(args, verbose, callback, on_error)
    local workdir = type(args) == "table" and (args.cwd or args.workspaceRoot) or nil
    local dotenv = load_rust_dotenv(workdir)
    local injected_keys = {}

    if dotenv.root and #dotenv.keys > 0 then
      for _, k in ipairs(dotenv.keys) do
        if vim.env[k] == nil and dotenv.vars[k] ~= nil then
          vim.env[k] = dotenv.vars[k]
          table.insert(injected_keys, k)
        end
      end
    end

    local ok_call, res = pcall(orig_start, args, verbose, callback, on_error)

    -- `vim.system` clona el entorno en `uv.spawn` de forma síncrona antes de retornar
    for _, k in ipairs(injected_keys) do
      vim.env[k] = nil
    end

    if not ok_call then
      error(res)
    end
    return res
  end
end

--- Instala todos los hooks de depuración Rust (anti-EOF + `.env` en compilación y ejecución DAP)
local function ensure_rust_dap_hooks()
  install_codelldb_eof_fix()
  install_dap_rust_dotenv_hook()
  install_rustacean_dap_build_dotenv_hook()
end

--- Envuelve `rustaceanvim.neotest` para propagar `.env` y `SQLX_OFFLINE` a tests de Neotest
---@param adapter table
---@return table
local function wrap_rustacean_neotest_adapter(adapter)
  if type(adapter) ~= "table" or adapter._rust_dotenv_wrapped then
    return adapter
  end

  local orig_build_spec = adapter.build_spec
  if type(orig_build_spec) == "function" then
    adapter._rust_dotenv_wrapped = true
    adapter.build_spec = function(run_args)
      if type(run_args) == "table" and run_args.strategy == "dap" then
        ensure_rust_dap_hooks()
      end

      local spec = orig_build_spec(run_args)
      if type(spec) == "table" then
        local workdir = spec.cwd or (spec.context and spec.context.workspace_root) or nil
        local dotenv = load_rust_dotenv(workdir)
        if dotenv.root and #dotenv.keys > 0 then
          spec.env = vim.tbl_extend("keep", spec.env or {}, dotenv.vars)
        end
      end
      return spec
    end
  end

  return adapter
end

--- Resuelve defensivamente las rutas de CodeLLDB (`codelldb` y `liblldb`) instaladas en Mason
---@return string|nil codelldb_path
---@return string|nil liblldb_path
local function resolve_codelldb_paths()
  local ext_path = vim.fn.stdpath("data") .. "/mason/packages/codelldb/extension/"
  local codelldb_path = ext_path .. "adapter/codelldb" .. (is_windows and ".exe" or "")
  if not uv.fs_stat(codelldb_path) then
    return nil, nil
  end

  local sysname = uv.os_uname().sysname
  local liblldb_path
  if sysname == "Darwin" then
    liblldb_path = ext_path .. "lldb/lib/liblldb.dylib"
  elseif sysname:find("Windows") then
    liblldb_path = ext_path .. "lldb/bin/liblldb.dll"
  else
    liblldb_path = ext_path .. "lldb/lib/liblldb.so"
  end

  if not uv.fs_stat(liblldb_path) then
    return nil, nil
  end
  return codelldb_path, liblldb_path
end

--- ============================================================================
--- 5. Runner Cargo en `Snacks.terminal` (`count = 4`) + Indicador O(1) Lualine
--- ============================================================================

local CARGO_STATUS_TTL_NS = 500 * 1e6

---@type { buf: integer|nil, job: integer|nil, active: boolean, last_check_ns: number }
local cargo_runner_state = {
  buf = nil,
  job = nil,
  active = false,
  last_check_ns = 0,
}

--- Solicita un refresco no bloqueante de Lualine cuando cambia el estado del proceso Cargo
local function refresh_lualine_async()
  vim.schedule(function()
    if package.loaded["lualine"] then
      local ok, lualine = pcall(require, "lualine")
      if ok and type(lualine.refresh) == "function" then
        pcall(lualine.refresh)
      end
    end
  end)
end

--- Registra en O(1) el búfer/job del Cargo Runner y engancha `TermClose` / `BufWipeout`
---@param term? snacks.win
local function track_cargo_terminal(term)
  local buf = type(term) == "table" and term.buf or nil
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end

  local job = vim.b[buf].terminal_job_id
  local running = job ~= nil and vim.fn.jobwait({ job }, 0)[1] == -1

  cargo_runner_state.buf = buf
  cargo_runner_state.job = job
  cargo_runner_state.active = running
  cargo_runner_state.last_check_ns = uv.hrtime()

  if not vim.b[buf]._rust_cargo_tracked then
    vim.b[buf]._rust_cargo_tracked = true
    vim.api.nvim_create_autocmd({ "TermClose", "BufWipeout" }, {
      buffer = buf,
      callback = function()
        if cargo_runner_state.buf == buf then
          cargo_runner_state.active = false
          cargo_runner_state.job = nil
          cargo_runner_state.last_check_ns = uv.hrtime()
          refresh_lualine_async()
        end
      end,
    })
  end

  refresh_lualine_async()
end

--- Busca la instancia activa de la terminal de Cargo (`count = 4`) en `Snacks.terminal`
---@return snacks.win|nil
local function find_cargo_terminal()
  if not (_G.Snacks and Snacks.terminal and type(Snacks.terminal.list) == "function") then
    return nil
  end
  local ok, terms = pcall(Snacks.terminal.list)
  if not ok or type(terms) ~= "table" then
    return nil
  end
  for _, term in ipairs(terms) do
    local buf = term.buf
    if buf and vim.api.nvim_buf_is_valid(buf) then
      if term.opts and term.opts.count == CARGO_TERM_COUNT then
        return term
      end
      local meta = vim.b[buf].snacks_terminal
      if meta and meta.id == CARGO_TERM_COUNT then
        return term
      end
    end
  end
  return nil
end

--- Determina en O(1) si el runner de Cargo tiene un proceso vivo en segundo plano (para Lualine)
---@return boolean
local function cargo_runner_is_active()
  local now = uv.hrtime()
  if cargo_runner_state.last_check_ns ~= 0 and (now - cargo_runner_state.last_check_ns) < CARGO_STATUS_TTL_NS then
    if not cargo_runner_state.active then
      return false
    end
    local buf = cargo_runner_state.buf
    if buf and vim.api.nvim_buf_is_valid(buf) then
      return true
    end
    cargo_runner_state.active = false
    cargo_runner_state.buf = nil
    cargo_runner_state.job = nil
    return false
  end

  cargo_runner_state.last_check_ns = now

  local buf = cargo_runner_state.buf
  if buf and vim.api.nvim_buf_is_valid(buf) then
    local job = cargo_runner_state.job or vim.b[buf].terminal_job_id
    cargo_runner_state.job = job
    cargo_runner_state.active = job ~= nil and vim.fn.jobwait({ job }, 0)[1] == -1
    return cargo_runner_state.active
  end

  cargo_runner_state.buf = nil
  cargo_runner_state.job = nil

  local term = find_cargo_terminal()
  if term then
    track_cargo_terminal(term)
    return cargo_runner_state.active
  end

  cargo_runner_state.active = false
  return false
end

--- Detiene y destruye cualquier sesión previa del Cargo Runner
---@param notify_user? boolean
local function stop_cargo_runner(notify_user)
  local term = find_cargo_terminal()
  if not term then
    cargo_runner_state.buf = nil
    cargo_runner_state.job = nil
    cargo_runner_state.active = false
    cargo_runner_state.last_check_ns = uv.hrtime()
    if notify_user then
      vim.notify("No hay ninguna terminal de Cargo Runner abierta.", vim.log.levels.INFO, {
        title = "🦀 Cargo Runner",
      })
    end
    return
  end

  local was_running = false
  if term.buf and vim.api.nvim_buf_is_valid(term.buf) then
    local job = vim.b[term.buf].terminal_job_id
    was_running = job ~= nil and vim.fn.jobwait({ job }, 0)[1] == -1
    if job and was_running then
      pcall(vim.fn.jobstop, job)
    end
    pcall(vim.api.nvim_buf_delete, term.buf, { force = true })
  else
    pcall(function()
      term:destroy()
    end)
  end

  cargo_runner_state.buf = nil
  cargo_runner_state.job = nil
  cargo_runner_state.active = false
  cargo_runner_state.last_check_ns = uv.hrtime()
  refresh_lualine_async()

  if notify_user then
    local msg = was_running and "Proceso Cargo detenido y terminal cerrada." or "Terminal de Cargo Runner cerrada."
    vim.notify(msg, vim.log.levels.INFO, { title = "🦀 Cargo Runner" })
  end
end

--- Muestra u oculta la ventana del Cargo Runner actual (o abre una shell Cargo en la raíz)
local function toggle_cargo_runner()
  local existing = find_cargo_terminal()
  if existing then
    existing:toggle()
    track_cargo_terminal(existing)
    return
  end

  if not (_G.Snacks and Snacks.terminal) then
    vim.notify("Snacks.terminal no está disponible.", vim.log.levels.WARN, { title = "🦀 Cargo Runner" })
    return
  end

  local _, workspace_root = resolve_cargo_roots()
  local workdir = workspace_root or uv.cwd() or vim.fn.getcwd()
  local dotenv = load_rust_dotenv(workdir)

  local term = Snacks.terminal.toggle(nil, {
    count = CARGO_TERM_COUNT,
    cwd = workdir,
    env = #dotenv.keys > 0 and dotenv.vars or nil,
    interactive = true,
    win = {
      position = "bottom",
      height = 0.35,
      title = " 🦀 Cargo Shell ",
      title_pos = "center",
    },
  })
  track_cargo_terminal(term)
end

--- Executor personalizado de `rustaceanvim` integrado con `Snacks.terminal` y `.env`
---@type rustaceanvim.Executor
local snacks_cargo_executor = {
  execute_command = function(command, args, cwd, opts)
    opts = opts or {}
    local workdir = cwd or uv.cwd() or vim.fn.getcwd()
    local dotenv = load_rust_dotenv(workdir)
    local merged_env = vim.tbl_extend("force", {}, dotenv.vars, opts.env or {})

    local cmd_list = { command }
    vim.list_extend(cmd_list, args or {})

    if not (_G.Snacks and Snacks.terminal and type(Snacks.terminal.open) == "function") then
      require("rustaceanvim.executors.termopen").execute_command(command, args, workdir, { env = merged_env })
      return
    end

    stop_cargo_runner(false)

    local short_label = table.concat(vim.list_slice(cmd_list, 1, math.min(#cmd_list, 4)), " ")
    local term = Snacks.terminal.open(cmd_list, {
      count = CARGO_TERM_COUNT,
      cwd = workdir,
      env = next(merged_env) ~= nil and merged_env or nil,
      interactive = false,
      auto_close = false,
      start_insert = false,
      auto_insert = false,
      win = {
        position = "bottom",
        height = 0.35,
        title = string.format(" 🦀 Cargo Runner (%s) ", short_label),
        title_pos = "center",
      },
    })
    track_cargo_terminal(term)
  end,
}

--- Executor inteligente de tests: usa `neotest` cuando está instalado (evitando el fallo por
--- lazy-loading de `package.loaded['rustaceanvim.neotest']`) y cae a `Snacks.terminal` si no.
---@type rustaceanvim.Executor
local smart_test_executor = {
  execute_command = function(command, args, cwd, opts)
    local has_neotest = (_G.LazyVim and LazyVim.has and LazyVim.has("neotest"))
      or package.loaded["neotest"] ~= nil
    if has_neotest and type(opts) == "table" and type(opts.runnable) == "table" then
      local ok_nt, neotest_exec = pcall(require, "rustaceanvim.executors.neotest")
      if ok_nt and neotest_exec and type(neotest_exec.execute_command) == "function" then
        neotest_exec.execute_command(command, args, cwd, opts)
        return
      end
    end
    snacks_cargo_executor.execute_command(command, args, cwd, opts)
  end,
}

--- ============================================================================
--- 6. Mutación en Caliente de `rust-analyzer`, Targets `rustup` y Puente AutoSave
--- ============================================================================

--- Obtiene el cliente activo de `rust-analyzer` asociado al búfer dado (o a la sesión si bufnr=nil)
---@param bufnr? integer
---@return vim.lsp.Client|nil
local function get_ra_client(bufnr)
  local filter = bufnr and { bufnr = bufnr } or nil
  local clients = vim.lsp.get_clients(filter)
  for _, client in ipairs(clients) do
    if client.name == "rust-analyzer" or client.name == "rust_analyzer" then
      return client
    end
  end
  return nil
end

--- Modifica en caliente una opción de `rust-analyzer`, sincroniza `default_settings` y
--- difiere `flyCheck` 120 ms tras `didChangeConfiguration` para evitar condiciones de carrera.
---@param bufnr integer
---@param mutator fun(ra_settings: table): string|nil
---@param run_flycheck? boolean
local function mutate_ra_settings(bufnr, mutator, run_flycheck)
  local client = get_ra_client(bufnr)
  if not client then
    vim.notify("rust-analyzer aún no está adjunto a este búfer.", vim.log.levels.WARN, {
      title = "🦀 Rust (LazyVim)",
    })
    return
  end

  local settings = vim.deepcopy(client.settings or client.config.settings or {})
  settings["rust-analyzer"] = settings["rust-analyzer"] or {}
  local summary = mutator(settings["rust-analyzer"])

  client.settings = settings
  client.config.settings = settings

  local ok_internal, internal_cfg = pcall(require, "rustaceanvim.config.internal")
  if ok_internal and type(internal_cfg) == "table" and type(internal_cfg.server) == "table" then
    internal_cfg.server.default_settings = internal_cfg.server.default_settings or {}
    internal_cfg.server.default_settings["rust-analyzer"] = vim.deepcopy(settings["rust-analyzer"])
  end

  client:notify("workspace/didChangeConfiguration", { settings = settings })

  if run_flycheck then
    vim.defer_fn(function()
      if vim.api.nvim_buf_is_valid(bufnr) then
        vim.api.nvim_buf_call(bufnr, function()
          pcall(vim.cmd.RustLsp, { "flyCheck", "run" })
        end)
      end
    end, 120)
  end

  if summary then
    vim.notify(summary, vim.log.levels.INFO, { title = "🦀 Rust Analyzer" })
  end
end

--- Abre un selector interactivo con los targets instalados en `rustup` (Linux, Windows MSVC, Wasm...)
---@param bufnr integer
local function pick_rustup_target(bufnr)
  local client = get_ra_client(bufnr)
  if not client then
    vim.notify("rust-analyzer aún no está adjunto a este búfer.", vim.log.levels.WARN, {
      title = "🦀 Rust Target",
    })
    return
  end

  if vim.fn.executable("rustup") ~= 1 then
    vim.notify("No se encontró 'rustup' en el PATH para listar targets instalados.", vim.log.levels.WARN, {
      title = "🦀 Rust Target",
    })
    return
  end

  local cwd = client.config.root_dir or uv.cwd() or vim.fn.getcwd()
  vim.system({ "rustup", "target", "list", "--installed" }, { text = true, cwd = cwd }, function(res)
    vim.schedule(function()
      if res.code ~= 0 or not res.stdout then
        vim.notify("Error al consultar `rustup target list --installed`.", vim.log.levels.ERROR, {
          title = "🦀 Rust Target",
        })
        return
      end

      local current_settings = client.settings or client.config.settings or {}
      local current_target = vim.tbl_get(current_settings, "rust-analyzer", "cargo", "target")

      ---@type { target: string|nil, label: string }[]
      local items = {
        {
          target = nil,
          label = string.format(
            "🖥️  Host nativo por defecto%s",
            current_target == nil and "  [activo]" or ""
          ),
        },
      }

      for triple in res.stdout:gmatch("[^\r\n]+") do
        local clean = vim.trim(triple)
        if clean ~= "" then
          local badge = (current_target == clean) and "  [activo]" or ""
          local icon = clean:find("windows") and "🪟 "
            or (clean:find("wasm") and "🕸️ " or (clean:find("apple") and "🍎 " or "🐧 "))
          table.insert(items, {
            target = clean,
            label = string.format("%s %s%s", icon, clean, badge),
          })
        end
      end

      vim.ui.select(items, {
        prompt = "🎯 Seleccionar Target Cargo / rust-analyzer:",
        format_item = function(item)
          return item.label
        end,
      }, function(choice)
        if not choice then
          return
        end
        mutate_ra_settings(bufnr, function(ra)
          ra.cargo = ra.cargo or {}
          ra.cargo.target = choice.target
          return string.format("Target activo: %s (recargando workspace y proc-macros)", choice.target or "host nativo")
        end, false)

        vim.defer_fn(function()
          local ok_refresh, reload_ws = pcall(require, "rustaceanvim.commands.workspace_refresh")
          if ok_refresh and type(reload_ws) == "function" then
            pcall(reload_ws, { silent = true })
          elseif vim.api.nvim_buf_is_valid(bufnr) then
            vim.api.nvim_buf_call(bufnr, function()
              pcall(vim.cmd.RustLsp, "reloadWorkspace")
            end)
          end
          if vim.api.nvim_buf_is_valid(bufnr) then
            vim.api.nvim_buf_call(bufnr, function()
              pcall(vim.cmd.RustLsp, { "flyCheck", "run" })
            end)
          end
        end, 120)
      end)
    end)
  end)
end

--- Alterna `SQLX_OFFLINE=true` en caliente para `rust-analyzer`, Cargo Runner y `nvim-dap`
---@param bufnr integer
local function toggle_sqlx_offline(bufnr)
  sqlx_offline_forced = not sqlx_offline_forced and true or nil
  mutate_ra_settings(bufnr, function(ra)
    ra.cargo = ra.cargo or {}
    ra.cargo.extraEnv = ra.cargo.extraEnv or {}
    ra.check = ra.check or {}
    ra.check.extraEnv = ra.check.extraEnv or {}

    if sqlx_offline_forced then
      ra.cargo.extraEnv.SQLX_OFFLINE = "true"
      ra.check.extraEnv.SQLX_OFFLINE = "true"
      return "SQLX_OFFLINE = true (macros sqlx usarán caché .sqlx/ sin conexión a BD)"
    end

    local dotenv = load_rust_dotenv()
    local fallback = dotenv.vars.SQLX_OFFLINE
    ra.cargo.extraEnv.SQLX_OFFLINE = fallback
    ra.check.extraEnv.SQLX_OFFLINE = fallback
    return "SQLX_OFFLINE desactivado (usando DATABASE_URL del archivo .env)"
  end, true)
end

local autosave_bridge_installed = false
local live_flycheck_enabled = false
local cargo_toml_reload_scheduled = false
---@type table<integer, uv.uv_timer_t>
local live_flycheck_timers = {}

--- Cancela y libera cualquier temporizador pendiente de Flycheck para un búfer
---@param buf integer
local function cancel_live_flycheck_timer(buf)
  local prev = live_flycheck_timers[buf]
  if prev then
    prev:stop()
    if not prev:is_closing() then
      prev:close()
    end
    live_flycheck_timers[buf] = nil
  end
end

--- Comprueba si el menú de autocompletado está abierto para no escribir en disco a mitad de selección
---@return boolean
local function is_completion_menu_open()
  if vim.fn.pumvisible() == 1 then
    return true
  end
  if package.loaded["blink.cmp"] then
    local ok, blink = pcall(require, "blink.cmp")
    if ok and type(blink.is_visible) == "function" and blink.is_visible() then
      return true
    end
  end
  return false
end

--- Comprueba si `auto-save.nvim` fue desactivado manualmente por el usuario (`<leader>ua`)
---@return boolean
local function is_autosave_enabled()
  if package.loaded["auto-save"] then
    local ok, autosave = pcall(require, "auto-save")
    if ok and type(autosave.enabled) == "function" then
      return autosave.enabled() ~= false
    end
  end
  return true
end

--- Programa `flyCheck` (y escritura silenciosa solo si el usuario activó el modo Live `<leader>Ru`)
---@param buf integer
---@param delay_ms integer
---@param write_if_modified boolean
local function schedule_live_flycheck(buf, delay_ms, write_if_modified)
  if not buf or not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].filetype ~= "rust" then
    return
  end

  local client = get_ra_client(buf)
  if not client then
    return
  end

  local ra_cfg = vim.tbl_get(client.settings or client.config.settings or {}, "rust-analyzer")
  if type(ra_cfg) == "table" and ra_cfg.checkOnSave == false then
    return
  end

  cancel_live_flycheck_timer(buf)

  local timer = uv.new_timer()
  if not timer then
    return
  end
  live_flycheck_timers[buf] = timer

  timer:start(
    delay_ms,
    0,
    vim.schedule_wrap(function()
      if live_flycheck_timers[buf] == timer then
        live_flycheck_timers[buf] = nil
      end
      if not timer:is_closing() then
        timer:close()
      end

      if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_buf_is_loaded(buf) then
        return
      end
      if vim.bo[buf].buftype ~= "" or not vim.bo[buf].modifiable or vim.bo[buf].readonly then
        return
      end
      if not get_ra_client(buf) then
        return
      end

      local mode = vim.api.nvim_get_mode().mode
      if mode:sub(1, 1) == "i" and is_completion_menu_open() then
        schedule_live_flycheck(buf, 600, write_if_modified)
        return
      end

      local wrote_to_disk = false
      if write_if_modified then
        if not live_flycheck_enabled or not vim.bo[buf].modified or not is_autosave_enabled() then
          return
        end
        local bufname = vim.api.nvim_buf_get_name(buf)
        local stat = bufname ~= "" and uv.fs_stat(bufname) or nil
        if not stat or stat.type ~= "file" then
          return
        end
        vim.api.nvim_buf_call(buf, function()
          vim.cmd("noautocmd lockmarks silent! write")
        end)
        wrote_to_disk = true
      else
        wrote_to_disk = true
      end

      if wrote_to_disk then
        local active_client = get_ra_client(buf)
        if active_client then
          active_client:notify("rust-analyzer/runFlycheck", {
            textDocument = { uri = vim.uri_from_bufnr(buf) },
          })
        end
      end
    end)
  )
end

--- Ajusta `update_in_insert` en los namespaces push/pull de `rust-analyzer`
---@param client vim.lsp.Client|nil
---@param enable_in_insert boolean
local function configure_ra_diagnostic_namespaces(client, enable_in_insert)
  if client and client.id and vim.lsp and vim.lsp.diagnostic then
    local push_ns = vim.lsp.diagnostic.get_namespace(client.id, false)
    vim.diagnostic.config({ update_in_insert = enable_in_insert }, push_ns)

    local diag_cap = client.server_capabilities and client.server_capabilities.diagnosticProvider
    local pull_id = type(diag_cap) == "table" and diag_cap.identifier or nil
    local pull_ns = vim.lsp.diagnostic.get_namespace(client.id, true, pull_id)
    vim.diagnostic.config({ update_in_insert = enable_in_insert }, pull_ns)
  end
end

--- Configura los autocmds de diagnóstico de un búfer `.rs` según el estado de `live_flycheck_enabled`
---@param client vim.lsp.Client|nil
---@param bufnr integer
local function setup_live_rust_diagnostics(client, bufnr)
  configure_ra_diagnostic_namespaces(client, live_flycheck_enabled)
  cancel_live_flycheck_timer(bufnr)

  local group = vim.api.nvim_create_augroup("RustLiveFlycheckBuf_" .. bufnr, { clear = true })

  if live_flycheck_enabled then
    vim.api.nvim_create_autocmd({ "InsertLeave", "TextChanged" }, {
      group = group,
      buffer = bufnr,
      callback = function()
        if vim.bo[bufnr].modified then
          schedule_live_flycheck(bufnr, 350, true)
        end
      end,
    })

    vim.api.nvim_create_autocmd("TextChangedI", {
      group = group,
      buffer = bufnr,
      callback = function()
        if vim.bo[bufnr].modified then
          schedule_live_flycheck(bufnr, 1000, true)
        end
      end,
    })
  end

  vim.api.nvim_create_autocmd({ "BufWritePost", "BufWipeout" }, {
    group = group,
    buffer = bufnr,
    callback = function()
      cancel_live_flycheck_timer(bufnr)
    end,
  })
end

--- Alterna en caliente el modo Live Borrow-Check (auto-write + `cargo check` al pausar escritura)
---@param bufnr integer
local function toggle_live_flycheck(bufnr)
  live_flycheck_enabled = not live_flycheck_enabled
  local client = get_ra_client(bufnr) or get_ra_client(nil)
  configure_ra_diagnostic_namespaces(client, live_flycheck_enabled)

  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) and vim.bo[b].filetype == "rust" then
      setup_live_rust_diagnostics(client, b)
    end
  end

  local msg = live_flycheck_enabled
      and "Live Borrow-Check ACTIVADO (auto-write + cargo check al pausar escritura)"
    or "Live Borrow-Check DESACTIVADO (Salsa en RAM al escribir; rustc al guardar o cambiar ventana)"
  vim.notify(msg, vim.log.levels.INFO, { title = "🦀 Rust Diagnostics" })
end

--- Dispara recarga deduplicada de workspace cuando `Cargo.toml` se guarda con `:w` o `auto-save`
local function trigger_cargo_workspace_reload()
  if cargo_toml_reload_scheduled or not get_ra_client(nil) then
    return
  end
  cargo_toml_reload_scheduled = true
  vim.defer_fn(function()
    cargo_toml_reload_scheduled = false
    if get_ra_client(nil) then
      local ok_refresh, reload_ws = pcall(require, "rustaceanvim.commands.workspace_refresh")
      if ok_refresh and type(reload_ws) == "function" then
        pcall(reload_ws, { silent = true })
      end
    end
  end, 150)
end

--- Sincroniza `.env` / `.env.local` hacia `rust-analyzer` activo cuando el archivo se guarda
---@param saved_filepath string
local function sync_saved_dotenv_to_ra(saved_filepath)
  local client = get_ra_client(nil)
  if not client or saved_filepath == "" then
    return
  end

  local saved_dir = vim.fn.fnamemodify(saved_filepath, ":p:h")
  local root_dir = client.config and client.config.root_dir or nil
  if root_dir and saved_dir ~= root_dir and not vim.startswith(saved_dir, root_dir .. "/") then
    return
  end

  local dotenv = load_rust_dotenv(saved_dir)
  if not dotenv.root then
    return
  end

  local settings = vim.deepcopy(client.settings or client.config.settings or {})
  settings["rust-analyzer"] = settings["rust-analyzer"] or {}
  local ra = settings["rust-analyzer"]
  ra.cargo = ra.cargo or {}

  local next_extra_env = vim.tbl_extend("force", {}, dotenv.vars, {
    CARGO_BUILD_JOBS = tostring(CARGO_JOBS),
  })
  if sqlx_offline_forced then
    next_extra_env.SQLX_OFFLINE = "true"
  end

  ra.cargo.extraEnv = next_extra_env
  client.settings = settings
  client.config.settings = settings
  client:notify("workspace/didChangeConfiguration", { settings = settings })
end

--- Conecta `auto-save.nvim` (`noautocmd = true`) y guardados manuales de `Cargo.toml` / `.env`
--- con `flyCheck` y `rust-analyzer` sin ejecutar formateadores (`rustfmt`) ni saltar el cursor.
local function setup_rust_autosave_bridge()
  if autosave_bridge_installed then
    return
  end
  autosave_bridge_installed = true

  local group = vim.api.nvim_create_augroup("RustAutoSaveBridge", { clear = true })

  local function handle_aux_file_write(bufname)
    local basename = vim.fn.fnamemodify(bufname, ":t")
    if basename == "Cargo.toml" then
      trigger_cargo_workspace_reload()
      return true
    end
    if basename == ".env" or basename == ".env.local" then
      sync_saved_dotenv_to_ra(bufname)
      return true
    end
    return false
  end

  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "AutoSaveWritePost",
    desc = "Refresca diagnósticos Rust (Flycheck), Cargo.toml y .env tras guardado automático",
    callback = function(ev)
      local buf = type(ev.data) == "table" and ev.data.saved_buffer or nil
      if not buf or not vim.api.nvim_buf_is_valid(buf) then
        return
      end

      local bufname = vim.api.nvim_buf_get_name(buf)
      if handle_aux_file_write(bufname) then
        return
      end

      if vim.bo[buf].filetype == "rust" then
        schedule_live_flycheck(buf, 180, false)
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    pattern = { "Cargo.toml", ".env", ".env.local" },
    desc = "Sincroniza Cargo.toml y .env con rust-analyzer al guardar manualmente (:w)",
    callback = function(ev)
      local bufname = vim.api.nvim_buf_get_name(ev.buf)
      handle_aux_file_write(bufname)
    end,
  })
end

--- ============================================================================
--- 7. Mapa de Atajos Contextuales (`.rs` y `Cargo.toml`) sin Colisiones LazyVim
--- ============================================================================

local rust_hover_guard_installed = false

--- Asigna `K` contextual de `RustLsp` (acciones interactivas en Normal, tipo de rango en Visual)
---@param bufnr integer
local function bind_rust_hover(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  vim.keymap.set("n", "K", function()
    vim.cmd.RustLsp({ "hover", "actions" })
  end, { silent = true, buffer = bufnr, desc = "Hover con acciones interactivas (Rust)" })

  vim.keymap.set("x", "K", function()
    vim.cmd.RustLsp({ "hover", "range" })
  end, { silent = true, buffer = bufnr, desc = "Hover de tipo del rango seleccionado (Rust)" })
end

--- Garantiza prioridad determinista de `K` en `.rs` tras `Snacks.util.lsp.on` de LazyVim
local function ensure_rust_hover_guard()
  if rust_hover_guard_installed then
    return
  end
  rust_hover_guard_installed = true

  local group = vim.api.nvim_create_augroup("RustSmartHoverGuard", { clear = true })
  vim.api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(ev)
      local client = vim.lsp.get_client_by_id(ev.data and ev.data.client_id)
      if client and (client.name == "rust-analyzer" or client.name == "rust_analyzer") then
        local buf = ev.buf
        vim.schedule(function()
          bind_rust_hover(buf)
        end)
      end
    end,
  })
end

--- Registra atajos contextuales de `RustLsp` exclusivos para búfers `.rs`
--- (Preserva `<leader>cR` = Rename File y `<leader>dr` = DAP Toggle REPL)
---@param bufnr integer
local function register_rust_keymaps(bufnr)
  local map = function(mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, { silent = true, buffer = bufnr, desc = desc })
  end

  ensure_rust_hover_guard()
  bind_rust_hover(bufnr)

  -- Acciones de código, AST, búsqueda estructural y navegación semántica
  map({ "n", "x" }, "<leader>Ra", function()
    vim.cmd.RustLsp("codeAction")
  end, "Acciones de código agrupadas (Rust)")

  map("n", "<leader>Re", function()
    vim.cmd.RustLsp("expandMacro")
  end, "Expandir macro recursivamente (Rust)")

  map("n", "<leader>RE", function()
    vim.cmd.RustLsp({ "explainError", "current" })
  end, "Explicar código de error actual (rustc)")

  map("n", "<leader>Rd", function()
    vim.cmd.RustLsp({ "renderDiagnostic", "current" })
  end, "Renderizar diagnóstico completo (Cargo)")

  map("n", "<leader>Rg", function()
    vim.cmd.RustLsp("relatedDiagnostics")
  end, "Saltar a diagnósticos relacionados (Rust)")

  map("n", "<leader>RG", function()
    vim.cmd.RustLsp("relatedTests")
  end, "Saltar / ejecutar tests relacionados (Rust)")

  map("n", "<leader>Rc", function()
    vim.cmd.RustLsp("openCargo")
  end, "Abrir Cargo.toml del crate")

  map("n", "<leader>RD", function()
    vim.cmd.RustLsp("externalDocs")
  end, "Abrir documentación externa / local (docs.rs)")

  map("n", "<leader>Rp", function()
    vim.cmd.RustLsp("parentModule")
  end, "Ir al módulo padre (Rust)")

  map("n", "<leader>Rm", function()
    vim.cmd.RustLsp("rebuildProcMacros")
  end, "Reconstruir proc-macros (Rust)")

  map("n", "<leader>Rw", function()
    vim.cmd.RustLsp("reloadWorkspace")
  end, "Recargar workspace Cargo (Rust)")

  map({ "n", "x" }, "<leader>RJ", function()
    vim.cmd.RustLsp("joinLines")
  end, "Unir líneas inteligentemente (Rust)")

  map({ "n", "x" }, "<leader>Rs", function()
    vim.cmd.RustLsp("ssr")
  end, "Búsqueda y reemplazo estructural SSR (Rust)")

  map("n", "<leader>R[", function()
    vim.cmd.RustLsp({ "moveItem", "up" })
  end, "Mover ítem AST hacia arriba (Rust)")

  map("n", "<leader>R]", function()
    vim.cmd.RustLsp({ "moveItem", "down" })
  end, "Mover ítem AST hacia abajo (Rust)")

  -- Ejecución rápida bajo el cursor, selectores Cargo, Tests y Depuración (CodeLLDB)
  map("n", "<leader>RR", function()
    vim.cmd.RustLsp("run")
  end, "Ejecutar objetivo bajo el cursor (Rust Run)")

  map("n", "<leader>Rr", function()
    vim.cmd.RustLsp("runnables")
  end, "Selector de ejecutables (Cargo Runnables)")

  map("n", "<leader>Rl", function()
    vim.cmd.RustLsp({ "runnables", bang = true })
  end, "Repetir último ejecutable de Cargo (Rust)")

  map("n", "<leader>Rn", function()
    vim.cmd.RustLsp("testables")
  end, "Selector de tests / doctests (Cargo Testables)")

  map("n", "<leader>RN", function()
    vim.cmd.RustLsp({ "testables", bang = true })
  end, "Repetir último test / doctest (Cargo)")

  map("n", "<leader>RB", function()
    ensure_rust_dap_hooks()
    vim.cmd.RustLsp("debug")
  end, "Depurar objetivo bajo el cursor (Rust Debug)")

  map("n", "<leader>Rb", function()
    ensure_rust_dap_hooks()
    vim.cmd.RustLsp("debuggables")
  end, "Selector de objetivos depurables (Rust Debuggables)")

  map("n", "<leader>RL", function()
    ensure_rust_dap_hooks()
    vim.cmd.RustLsp({ "debuggables", bang = true })
  end, "Repetir última sesión de depuración (Rust)")

  map("n", "<leader>RT", toggle_cargo_runner, "Alternar terminal Cargo Runner")

  map("n", "<leader>RS", function()
    stop_cargo_runner(true)
  end, "Detener proceso en Cargo Runner")

  -- Cross-compilation (rustup targets), entorno (.env / SQLx) y logs
  map("n", "<leader>Rt", function()
    pick_rustup_target(bufnr)
  end, "Cambiar target de compilación (rustup)")

  map("n", "<leader>Rq", function()
    toggle_sqlx_offline(bufnr)
  end, "Alternar modo SQLX_OFFLINE (Rust)")

  map("n", "<leader>Rv", inspect_rust_dotenv, "Inspeccionar variables .env activas (Rust)")

  map("n", "<leader>RO", function()
    vim.cmd.RustLsp("logFile")
  end, "Abrir log de rust-analyzer")

  -- Controles manuales de Flycheck y perfiles de CPU / Features / Live Mode en caliente
  map("n", "<leader>Rf", function()
    vim.cmd.RustLsp({ "flyCheck", "run" })
  end, "Ejecutar chequeo Cargo/Clippy ahora (Flycheck)")

  map("n", "<leader>Rx", function()
    vim.cmd.RustLsp({ "flyCheck", "cancel" })
    vim.notify("Chequeo en segundo plano cancelado.", vim.log.levels.INFO, { title = "🦀 Rust Analyzer" })
  end, "Cancelar chequeo en segundo plano (Flycheck)")

  map("n", "<leader>Ru", function()
    toggle_live_flycheck(bufnr)
  end, "Alternar Live Borrow-Check al escribir")

  map("n", "<leader>Rk", function()
    mutate_ra_settings(bufnr, function(ra)
      ra.check = ra.check or {}
      local next_cmd = (ra.check.command == "clippy") and "check" or "clippy"
      ra.check.command = next_cmd
      if next_cmd == "clippy" then
        ra.check.extraArgs = { "--no-deps" }
        return "Modo Auditoría activado: cargo clippy (-p crate --all-targets --no-deps)"
      end
      ra.check.extraArgs = {}
      return "Modo Ultraligero activado: cargo check (-p crate --all-targets)"
    end, true)
  end, "Alternar modo Check ligero / Auditoría Clippy")

  map("n", "<leader>RF", function()
    mutate_ra_settings(bufnr, function(ra)
      ra.cargo = ra.cargo or {}
      ra.check = ra.check or {}
      local enable_all = ra.cargo.features ~= "all"
      ra.cargo.allFeatures = nil
      ra.cargo.features = enable_all and "all" or {}
      ra.check.features = enable_all and "all" or nil
      return string.format(
        "cargo.features = %s (re-analizando crate)",
        enable_all and '"all" (--all-features)' or "{} (default features)"
      )
    end, true)
  end, "Alternar análisis de todas las features (cargo.features)")
end

--- Despachador inteligente de `K` para `Cargo.toml`: abre/enfoca `crates.nvim` en dependencias
--- y delega a `taplo` (`vim.lsp.buf.hover`) en `[package]`, `[lints]`, `[profile]`, etc.
local function smart_cargo_toml_hover()
  local ok_crates, crates = pcall(require, "crates")
  if ok_crates and crates.popup_available() then
    crates.show_popup()
    return
  end
  vim.lsp.buf.hover()
end

local cargo_toml_hover_guard_installed = false

--- Garantiza que cuando `taplo` se adjunte de forma asíncrona a `Cargo.toml` no sobrescriba `K`
local function ensure_cargo_toml_hover_guard()
  if cargo_toml_hover_guard_installed then
    return
  end
  cargo_toml_hover_guard_installed = true

  local group = vim.api.nvim_create_augroup("RustCratesSmartHover", { clear = true })
  vim.api.nvim_create_autocmd("LspAttach", {
    group = group,
    pattern = "Cargo.toml",
    callback = function(ev)
      local buf = ev.buf
      vim.schedule(function()
        if vim.api.nvim_buf_is_valid(buf) then
          vim.keymap.set("n", "K", smart_cargo_toml_hover, {
            silent = true,
            buffer = buf,
            desc = "Detalles del crate (crates.nvim) o esquema TOML (Taplo)",
          })
        end
      end)
    end,
  })
end

--- Registra atajos contextuales de `crates.nvim` exclusivos para archivos `Cargo.toml`
---@param bufnr integer
local function register_crates_keymaps(bufnr)
  local crates = require("crates")
  local map = function(mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, { silent = true, buffer = bufnr, desc = desc })
  end

  ensure_cargo_toml_hover_guard()
  map("n", "K", smart_cargo_toml_hover, "Detalles del crate (crates.nvim) o esquema TOML (Taplo)")

  map("n", "<leader>Rt", crates.toggle, "Alternar información virtual de crates")
  map("n", "<leader>Rr", crates.reload, "Recargar metadatos de crates.io")
  map("n", "<leader>Rp", crates.show_crate_popup, "Ver ficha resumen del crate")
  map("n", "<leader>Rv", crates.show_versions_popup, "Ver versiones disponibles del crate")
  map("n", "<leader>Rf", crates.show_features_popup, "Ver y activar features del crate")
  map("n", "<leader>Rd", crates.show_dependencies_popup, "Ver dependencias del crate")
  map("n", "<leader>Ri", crates.expand_plain_crate_to_inline_table, "Expandir crate a inline table")
  map("n", "<leader>Rx", crates.extract_crate_into_table, "Extraer crate a sección de tabla")
  map("n", "<leader>Ru", crates.update_crate, "Actualizar crate en rango compatible")
  map("v", "<leader>Ru", crates.update_crates, "Actualizar crates seleccionados")
  map("n", "<leader>RU", crates.update_all_crates, "Actualizar todos los crates (compatible)")
  map("n", "<leader>Ra", crates.upgrade_crate, "Subir crate a última versión mayor (upgrade)")
  map("v", "<leader>Ra", crates.upgrade_crates, "Subir crates seleccionados a última versión")
  map("n", "<leader>RA", crates.upgrade_all_crates, "Subir todos los crates a última versión")
  map("n", "<leader>RH", crates.open_homepage, "Abrir página principal del crate")
  map("n", "<leader>RR", crates.open_repository, "Abrir repositorio Git del crate")
  map("n", "<leader>RD", crates.open_documentation, "Abrir documentación en docs.rs")
  map("n", "<leader>RC", crates.open_crates_io, "Abrir ficha en crates.io")
  map("n", "<leader>RL", crates.open_lib_rs, "Abrir ficha en lib.rs")
  map("n", "<leader>RT", toggle_cargo_runner, "Alternar terminal Cargo Runner")
end

return {
  -- ==========================================================================
  -- Capa 1 de Blindaje: Deshabilitar explícitamente plugins obsoletos/redundantes
  -- ==========================================================================
  { "simrat39/rust-tools.nvim", enabled = false },
  { "rouge8/neotest-rust", enabled = false },
  { "rust-lang/rust.vim", enabled = false },

  -- ==========================================================================
  -- Capa 2 de Blindaje: Cortocircuito total de rust_analyzer en lspconfig y Mason
  -- Garantiza que SOLO rustaceanvim inicie y administre una única instancia LSP.
  -- ==========================================================================
  {
    "neovim/nvim-lspconfig",
    opts = function(_, opts)
      opts.servers = opts.servers or {}
      opts.servers.rust_analyzer = { enabled = false }

      opts.setup = opts.setup or {}
      opts.setup.rust_analyzer = function()
        return true
      end

      pcall(function()
        if vim.lsp and type(vim.lsp.enable) == "function" then
          vim.lsp.enable("rust_analyzer", false)
        end
      end)
    end,
  },

  {
    "mason-org/mason-lspconfig.nvim",
    optional = true,
    opts = function(_, opts)
      if type(opts.ensure_installed) == "table" then
        opts.ensure_installed = vim.tbl_filter(function(srv)
          return srv ~= "rust_analyzer" and srv ~= "rust-analyzer"
        end, opts.ensure_installed)
      end

      if type(opts.automatic_enable) == "table" then
        if type(opts.automatic_enable.exclude) == "table" then
          if not vim.tbl_contains(opts.automatic_enable.exclude, "rust_analyzer") then
            table.insert(opts.automatic_enable.exclude, "rust_analyzer")
          end
        end
      elseif opts.automatic_enable == nil or opts.automatic_enable == true then
        opts.automatic_enable = { exclude = { "rust_analyzer" } }
      end
    end,
  },

  -- ==========================================================================
  -- Herramientas en Mason: asegurar codelldb + taplo y excluir rust-analyzer
  -- ==========================================================================
  {
    "mason-org/mason.nvim",
    opts = function(_, opts)
      opts.ensure_installed = opts.ensure_installed or {}
      for _, pkg in ipairs({ "codelldb", "taplo" }) do
        if not vim.tbl_contains(opts.ensure_installed, pkg) then
          table.insert(opts.ensure_installed, pkg)
        end
      end

      opts.ensure_installed = vim.tbl_filter(function(pkg)
        return pkg ~= "rust-analyzer" and pkg ~= "rust_analyzer"
      end, opts.ensure_installed)
    end,
  },

  -- ==========================================================================
  -- Blindaje de CodeLLDB frente a mason-nvim-dap: evita que sobrescriba el
  -- adaptador de rustaceanvim sin `liblldb` ni inyecte configs C++ genéricas.
  -- ==========================================================================
  {
    "jay-babu/mason-nvim-dap.nvim",
    optional = true,
    opts = function(_, opts)
      opts.handlers = opts.handlers or {}
      opts.handlers.codelldb = function() end
    end,
  },

  -- ==========================================================================
  -- Gramáticas Treesitter para código Rust, archivos RON y manifiestos TOML
  -- ==========================================================================
  {
    "nvim-treesitter/nvim-treesitter",
    opts = {
      ensure_installed = {
        "ron",
        "rust",
        "toml",
      },
    },
  },

  -- ==========================================================================
  -- Registro de grupo <leader>R en Which-Key
  -- ==========================================================================
  {
    "folke/which-key.nvim",
    optional = true,
    opts = {
      spec = {
        { "<leader>R", group = "Rust / Cargo", icon = "🦀", mode = { "n", "x" } },
      },
    },
  },

  -- ==========================================================================
  -- Hooks perezosos en nvim-dap: filtro anti-EOF de CodeLLDB + inyección .env
  -- ==========================================================================
  {
    "mfussenegger/nvim-dap",
    optional = true,
    opts = function()
      ensure_rust_dap_hooks()
      local ok_dap, dap = pcall(require, "dap")
      if ok_dap and dap.listeners and dap.listeners.before then
        dap.listeners.before.attach["rust_codelldb_eof"] = function()
          ensure_rust_dap_hooks()
        end
        dap.listeners.before.launch["rust_codelldb_eof"] = function()
          ensure_rust_dap_hooks()
        end
      end
    end,
  },

  -- ==========================================================================
  -- Indicador dinámico `🦀 Cargo` en Lualine cuando hay un binario corriendo
  -- ==========================================================================
  {
    "nvim-lualine/lualine.nvim",
    optional = true,
    opts = function(_, opts)
      opts.sections = opts.sections or {}
      opts.sections.lualine_x = opts.sections.lualine_x or {}

      table.insert(opts.sections.lualine_x, 1, {
        function()
          return "🦀 Cargo"
        end,
        cond = cargo_runner_is_active,
        color = { fg = "#dc322f", gui = "bold" },
      })
    end,
  },

  -- ==========================================================================
  -- Núcleo Rust: mrcjkb/rustaceanvim calibrado para rust-analyzer 1.96+
  -- ==========================================================================
  {
    "mrcjkb/rustaceanvim",
    ft = { "rust" },
    opts = function(_, opts)
      setup_rust_autosave_bridge()

      opts = opts or {}
      opts.tools = vim.tbl_deep_extend("force", opts.tools or {}, {
        executor = snacks_cargo_executor,
        test_executor = smart_test_executor,
        crate_test_executor = snacks_cargo_executor,
        enable_nextest = vim.fn.executable("cargo-nextest") == 1,
        rustc = {
          default_edition = "2024",
        },
        float_win_config = {
          border = "rounded",
        },
      })

      opts.server = opts.server or {}
      opts.server.cmd = resolve_rust_analyzer_cmd
      opts.server.logfile = get_ra_logfile()
      opts.server.capabilities = build_rust_capabilities()

      -- Reemplaza el `on_attach` del extra base de LazyVim para NO sobrescribir
      -- `<leader>cR` (Rename File) ni `<leader>dr` (DAP Toggle REPL).
      opts.server.on_attach = function(client, bufnr)
        check_mason_shadow_binary()
        if package.loaded["dap"] then
          ensure_rust_dap_hooks()
        end
        setup_live_rust_diagnostics(client, bufnr)
        register_rust_keymaps(bufnr)
      end

      local prev_on_exit = opts.server.on_exit
      opts.server.on_exit = function(code, signal, client_id)
        if type(prev_on_exit) == "function" then
          prev_on_exit(code, signal, client_id)
        end
        audit_ra_unexpected_exit(code, signal)
      end

      opts.server.default_settings = opts.server.default_settings or {}
      local ra = vim.tbl_deep_extend("force", opts.server.default_settings["rust-analyzer"] or {}, {
        -- 1. Núcleos físicos en el loop principal de RA 1.96+ y desactivación de cachePriming
        numThreads = "physical",
        cachePriming = {
          enable = false,
          numThreads = CACHE_PRIMING_THREADS,
        },
        lru = {
          capacity = 256,
        },

        -- 2. Auto-imports limpios y agrupados al completar con blink.cmp
        imports = {
          granularity = {
            group = "crate",
          },
          prefix = "self",
        },

        -- 3. Configuración de Cargo aislada, compatible con esquema RA 1.96+ y tests activos
        cargo = {
          features = {},
          allTargets = true,
          targetDir = true,
          buildScripts = {
            enable = true,
            rebuildOnSave = false,
          },
          extraEnv = {
            CARGO_BUILD_JOBS = tostring(CARGO_JOBS),
          },
        },

        -- 4. Flycheck rápido sobre el paquete actual (`cargo check -p <crate> --all-targets`)
        --    Alternable en caliente a `cargo clippy --no-deps` con <leader>Rk
        checkOnSave = true,
        check = {
          command = "check",
          workspace = false,
          allTargets = true,
          extraArgs = {},
          extraEnv = {
            CARGO_BUILD_JOBS = tostring(CARGO_JOBS),
          },
        },

        -- 5. Diagnósticos instantáneos en memoria (incluye E0425 / tipos antes de guardar en disco)
        diagnostics = {
          enable = true,
          experimental = {
            enable = true,
          },
        },

        -- 6. Soporte paralelo de macros procedurales (`serde`, `tokio`, `sqlx`, `axum`, `clap`)
        procMacro = {
          enable = true,
          attributes = {
            enable = true,
          },
          processes = PROC_MACRO_PROCESSES,
        },

        -- 6. Watcher nativo en servidor Rust usando la clave canónica `files.exclude`
        files = {
          watcher = "server",
          exclude = {
            ".cargo",
            ".direnv",
            ".git",
            ".github",
            ".gitlab",
            ".gradle",
            ".idea",
            ".jj",
            ".rustup",
            ".venv",
            ".vscode",
            "bin",
            "build",
            "dist",
            "node_modules",
            "target",
            "venv",
          },
        },

        -- 7. Inlay Hints equilibrados sin claves deprecadas en RA 1.96+
        inlayHints = {
          bindingModeHints = { enable = false },
          chainingHints = { enable = true },
          closingBraceHints = { enable = true, minLines = 25 },
          closureReturnTypeHints = { enable = "with_block" },
          expressionAdjustmentHints = { enable = "never" },
          lifetimeElisionHints = { enable = "never", useParameterNames = true },
          maxLength = 25,
          parameterHints = { enable = true },
          renderColons = true,
          typeHints = {
            enable = true,
            hideClosureInitialization = false,
            hideNamedConstructor = false,
          },
        },
      })

      -- Eliminar claves obsoletas heredadas del extra base de LazyVim o versiones previas
      -- (`vim.empty_dict()` garantiza serialización JSON `{}` en vez de `[]` para `procMacro.ignored`)
      ra.cargo.allFeatures = nil
      ra.cargo.loadOutDirsFromCheck = nil
      ra.files.excludeDirs = nil
      ra.inlayHints.reborrowHints = nil
      ra.procMacro.ignored = vim.empty_dict()
      opts.server.default_settings["rust-analyzer"] = ra

      -- Inyectar variables `.env` del workspace y del sub-crate activo (ej. DATABASE_URL para sqlx::query!)
      opts.server.settings = function(project_root, default_settings)
        local merged = vim.deepcopy(default_settings or opts.server.default_settings)
        merged["rust-analyzer"] = merged["rust-analyzer"] or {}
        merged["rust-analyzer"].cargo = merged["rust-analyzer"].cargo or {}

        local dotenv_lookup = project_root
        local active_buf = vim.api.nvim_buf_get_name(0)
        if project_root and active_buf ~= "" then
          local buf_dir = vim.fn.fnamemodify(active_buf, ":p:h")
          if buf_dir == project_root or vim.startswith(buf_dir, project_root .. "/") then
            dotenv_lookup = buf_dir
          end
        end

        local dotenv = load_rust_dotenv(dotenv_lookup)
        if #dotenv.keys > 0 then
          merged["rust-analyzer"].cargo.extraEnv = vim.tbl_extend(
            "keep",
            merged["rust-analyzer"].cargo.extraEnv or {},
            dotenv.vars
          )
        end

        local ok_srv, server_cfg = pcall(require, "rustaceanvim.config.server")
        if ok_srv and type(server_cfg.load_rust_analyzer_settings) == "function" then
          return server_cfg.load_rust_analyzer_settings(project_root, { default_settings = merged })
        end
        return merged
      end

      local codelldb_path, liblldb_path = resolve_codelldb_paths()
      if codelldb_path and liblldb_path then
        local ok_cfg, rustacean_cfg = pcall(require, "rustaceanvim.config")
        if ok_cfg then
          opts.dap = {
            adapter = rustacean_cfg.get_codelldb_adapter(codelldb_path, liblldb_path),
          }
        end
      end

      return opts
    end,
    config = function(_, opts)
      vim.g.rustaceanvim = vim.tbl_deep_extend("force", vim.g.rustaceanvim or {}, opts or {})
    end,
  },

  -- ==========================================================================
  -- Gestión inteligente de dependencias en Cargo.toml: Saecki/crates.nvim
  -- ==========================================================================
  {
    "Saecki/crates.nvim",
    event = { "BufRead Cargo.toml", "BufNewFile Cargo.toml" },
    opts = {
      completion = {
        blink = {
          use_custom_kind = true,
        },
        crates = {
          enabled = true,
          max_results = 12,
          min_chars = 3,
        },
      },
      lsp = {
        enabled = true,
        on_attach = function(_, bufnr)
          register_crates_keymaps(bufnr)
        end,
        actions = true,
        completion = true,
        -- Desactivado para evitar doble ventana con Taplo; `K` usa `smart_cargo_toml_hover`
        hover = false,
      },
      popup = {
        autofocus = true,
        hide_on_select = true,
        show_version_date = true,
        border = "rounded",
      },
    },
    config = function(_, opts)
      local crates = require("crates")
      crates.setup(opts)

      -- `crates.nvim` solo registra `BufRead Cargo.toml` internamente; extender a `BufNewFile`
      local group = vim.api.nvim_create_augroup("RustCratesBufNewFile", { clear = true })
      local function attach_new_cargo_toml(buf)
        if not buf or not vim.api.nvim_buf_is_valid(buf) then
          return
        end
        if opts.lsp and opts.lsp.enabled then
          local ok_lsp, crates_lsp = pcall(require, "crates.lsp")
          if ok_lsp and type(crates_lsp.start_server) == "function" then
            crates_lsp.start_server()
          end
        else
          register_crates_keymaps(buf)
        end
        crates.update(buf)
      end

      if vim.fn.expand("%:t") == "Cargo.toml" and vim.bo.buftype == "" then
        local cur = vim.api.nvim_get_current_buf()
        if uv.fs_stat(vim.api.nvim_buf_get_name(cur)) == nil then
          attach_new_cargo_toml(cur)
        end
      end

      vim.api.nvim_create_autocmd("BufNewFile", {
        group = group,
        pattern = "Cargo.toml",
        callback = function(ev)
          attach_new_cargo_toml(ev.buf)
        end,
      })
    end,
  },

  -- ==========================================================================
  -- Formateo de código Rust (LSP preferente + rustfmt 2024) y TOML (Taplo)
  -- ==========================================================================
  {
    "stevearc/conform.nvim",
    optional = true,
    opts = {
      formatters_by_ft = {
        rust = { "rustfmt", lsp_format = "prefer" },
        toml = { "taplo" },
      },
      formatters = {
        rustfmt = {
          options = {
            default_edition = "2024",
          },
        },
      },
    },
  },

  -- ==========================================================================
  -- Testing con Neotest: orden seguro de carga + puente .env + filtro de dirs
  -- ==========================================================================
  {
    "nvim-neotest/neotest",
    optional = true,
    opts = function(_, opts)
      if vim.g.rustaceanvim == nil then
        pcall(function()
          require("lazy").load({ plugins = { "rustaceanvim" } })
        end)
      end

      local ok_adapter, rust_adapter = pcall(require, "rustaceanvim.neotest")
      if ok_adapter and type(rust_adapter) == "table" then
        wrap_rustacean_neotest_adapter(rust_adapter)
      end

      opts.adapters = opts.adapters or {}
      opts.adapters["rustaceanvim.neotest"] = opts.adapters["rustaceanvim.neotest"] or {}
      opts.adapters["neotest-rust"] = nil

      local ignored_dirs = {
        [".cargo"] = true,
        [".direnv"] = true,
        [".git"] = true,
        [".gradle"] = true,
        [".idea"] = true,
        [".jj"] = true,
        [".mypy_cache"] = true,
        [".pytest_cache"] = true,
        [".ruff_cache"] = true,
        [".venv"] = true,
        ["__pycache__"] = true,
        ["build"] = true,
        ["dist"] = true,
        ["node_modules"] = true,
        ["target"] = true,
        ["venv"] = true,
      }

      opts.discovery = vim.tbl_deep_extend("force", opts.discovery or {}, {
        enabled = false,
        concurrent = 1,
        filter_dir = function(name)
          return not ignored_dirs[name]
        end,
      })
    end,
  },

  -- ==========================================================================
  -- Generación de comentarios de documentación en formato rustdoc (`///`)
  -- ==========================================================================
  {
    "danymat/neogen",
    optional = true,
    opts = {
      languages = {
        rust = {
          template = {
            annotation_convention = "rustdoc",
          },
        },
      },
    },
  },
}
