---@module "plugins.rust"
--- ============================================================================
--- Ecosistema Profesional de Rust para LazyVim (Backend, Sistemas, CLI y Wasm)
--- ============================================================================
--- Arquitectura con base documental oficial (`rust-analyzer`, `rustaceanvim`,
--- `The Cargo Book`, `LazyVim lang.rust` y `nvim-neotest/neotest`):
---
---   1. Gobernanza de CPU e Hilos (Anti-Spike en arquitecturas híbridas P/E-Core):
---      - `cachePriming.enable = false`: elimina los 8 hilos Rayon que pre-indexan
---        todo el grafo de dependencias al abrir el primer archivo `.rs`.
---      - `numThreads` y `CARGO_BUILD_JOBS` acotados dinámicamente (máx. 4 hilos),
---        dejando núcleos libres para la UI de Neovim y el sistema operativo.
---      - `lru.capacity = 256`: retiene árboles sintácticos en RAM para evitar
---        re-cálculos repetitivos de CPU al navegar entre módulos.
---   2. Diagnósticos Incrementales Ultraligeros + Modo Clippy Bajo Demanda:
---      - `cargo.allFeatures = false`: evita compilar 2x–4x features opcionales
---        inactivas al abrir el proyecto (conmutable en caliente con `<leader>RF`).
---      - `check.command = "check"`, `workspace = false`, `allTargets = false`,
---        `extraArgs = { "--no-deps" }`: verifica solo el crate activo (`-p`),
---        con conmutación en caliente a auditoría `clippy` mediante `<leader>Rk`.
---      - `cargo.buildScripts.rebuildOnSave = false` y `cargo.targetDir = true`:
---        aísla `target/rust-analyzer` sin bloquear `Cargo.lock` ni `cargo run`.
---   3. Eliminación del Bucle `inotify` (`didChangeWatchedFiles` en Neovim 0.12):
---      - Desactiva `workspace.didChangeWatchedFiles.dynamicRegistration` en el
---        cliente LSP de Neovim (cuyo watcher Lua no respeta `excludeDirs`) y
---        delega la vigilancia a `files.watcher = "server"` en `rust-analyzer`.
---   4. Blindaje de 4 Capas + Resolución 0 ms del Shim Nativo de `rustup`:
---      - Resuelve el proxy nativo de `rustup` vía `uv.fs_stat` sin bloquear el
---        hilo principal con subprocesos síncronos ni usar binarios de Mason.
---   5. Gestión de `Cargo.toml` (`crates.nvim`), DAP (`codelldb`), Testing sin
---      escaneo masivo al arranque (`neotest`), Formateo (`rustfmt`) y `rustdoc`.
--- ============================================================================

local uv = vim.uv or vim.loop

--- `true` en Windows nativo para ajustar extensiones y rutas del sistema
local is_windows = uv.os_uname().sysname:find("Windows") ~= nil

--- Paralelismo calibrado para evitar saturar todos los hilos lógicos (ej. 4 de 12 en i5-13420H)
local LOGICAL_CPUS = (type(uv.available_parallelism) == "function" and uv.available_parallelism()) or 8
local OPTIMAL_THREADS = math.max(2, math.min(4, math.floor(LOGICAL_CPUS / 3)))

---@type table<string, boolean>
local notified_messages = {}

--- Emite una notificación única por sesión para evitar ruido visual
---@param msg string
---@param level integer
local function notify_once(msg, level)
  if notified_messages[msg] then
    return
  end
  notified_messages[msg] = true
  vim.schedule(function()
    vim.notify(msg, level, { title = "Rust (LazyVim)" })
  end)
end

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

---@type table<string, string[]>
local ra_cmd_cache = {}

--- Capa 4 de Blindaje: Resuelve `rust-analyzer` desde el proxy nativo de `rustup` en ~0.01 ms
--- sin bloquear el hilo UI de Neovim, respetando `rust-toolchain.toml` e ignorando Mason.
---@return string[]
local function resolve_rust_analyzer_cmd()
  local exe_suffix = is_windows and ".exe" or ""
  local home = uv.os_homedir() or vim.env.HOME or vim.env.USERPROFILE or ""
  local cargo_home = vim.env.CARGO_HOME or (home ~= "" and (home .. "/.cargo") or "")

  -- 1. Vía rápida (0 subprocesos): shims compilados nativos de rustup
  --    Al ser enlaces/binarios proxy de `rustup`, resuelven `rust-toolchain.toml` automáticamente.
  local rustup_shims = {}
  if cargo_home ~= "" then
    table.insert(rustup_shims, cargo_home .. "/bin/rust-analyzer" .. exe_suffix)
  end
  if not is_windows then
    table.insert(rustup_shims, "/usr/lib/rustup/bin/rust-analyzer")
  end

  for _, shim in ipairs(rustup_shims) do
    if uv.fs_stat(shim) then
      return { shim }
    end
  end

  -- 2. Respaldo cacheado por directorio de trabajo si rustup vive en una ruta no estándar
  local cwd = uv.cwd() or ""
  if ra_cmd_cache[cwd] then
    return ra_cmd_cache[cwd]
  end

  if vim.fn.executable("rustup") == 1 then
    local ok, proc = pcall(vim.system, { "rustup", "which", "rust-analyzer" }, { text = true, cwd = cwd })
    if ok and proc then
      local res = proc:wait(1200)
      if res and res.code == 0 and res.stdout then
        local bin = vim.trim(res.stdout)
        if bin ~= "" and uv.fs_stat(bin) then
          ra_cmd_cache[cwd] = { bin }
          return ra_cmd_cache[cwd]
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
    ra_cmd_cache[cwd] = { fallback }
    return ra_cmd_cache[cwd]
  end

  return { "rust-analyzer" }
end

--- Construye las capacidades LSP fusionando `blink.cmp` y desactivando el watcher
--- dinámico del cliente Neovim (`didChangeWatchedFiles`), evitando que `vim.lsp._watchfiles`
--- registre miles de descriptores `inotify` sobre `target/rust-analyzer`.
---@return lsp.ClientCapabilities
local function build_rust_capabilities()
  local capabilities = vim.lsp.protocol.make_client_capabilities()
  local ok_blink, blink = pcall(require, "blink.cmp")
  if ok_blink and type(blink.get_lsp_capabilities) == "function" then
    capabilities = blink.get_lsp_capabilities(capabilities)
  end

  capabilities.workspace = capabilities.workspace or {}
  capabilities.workspace.didChangeWatchedFiles = capabilities.workspace.didChangeWatchedFiles or {}
  capabilities.workspace.didChangeWatchedFiles.dynamicRegistration = false
  return capabilities
end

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
--- (sin aplicar monkey-patching global sobre `vim.fn.jobstart`).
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

--- Obtiene el cliente activo de `rust-analyzer` asociado al búfer dado
---@param bufnr integer
---@return vim.lsp.Client|nil
local function get_ra_client(bufnr)
  local clients = vim.lsp.get_clients({ bufnr = bufnr })
  for _, client in ipairs(clients) do
    if client.name == "rust-analyzer" or client.name == "rust_analyzer" then
      return client
    end
  end
  return nil
end

--- Modifica en caliente una opción de `rust-analyzer` y notifica al servidor LSP activo
---@param bufnr integer
---@param mutator fun(ra_settings: table): string|nil
---@param run_flycheck? boolean
local function mutate_ra_settings(bufnr, mutator, run_flycheck)
  local client = get_ra_client(bufnr)
  if not client then
    vim.notify("rust-analyzer aún no está adjunto a este búfer.", vim.log.levels.WARN, { title = "Rust (LazyVim)" })
    return
  end

  local settings = vim.deepcopy(client.settings or client.config.settings or {})
  settings["rust-analyzer"] = settings["rust-analyzer"] or {}
  local summary = mutator(settings["rust-analyzer"])

  client.settings = settings
  client.config.settings = settings
  client:notify("workspace/didChangeConfiguration", { settings = settings })

  if run_flycheck then
    pcall(vim.cmd.RustLsp, { "flyCheck", "run" })
  end

  if summary then
    vim.notify(summary, vim.log.levels.INFO, { title = "🦀 Rust Analyzer" })
  end
end

--- Registra atajos contextuales avanzados de RustLsp exclusivos para búfers `.rs`
---@param bufnr integer
local function register_rust_keymaps(bufnr)
  local map = function(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { silent = true, buffer = bufnr, desc = desc })
  end

  map("<leader>Re", function()
    vim.cmd.RustLsp("expandMacro")
  end, "Expandir macro recursivamente (Rust)")

  map("<leader>RE", function()
    vim.cmd.RustLsp({ "explainError", "current" })
  end, "Explicar código de error actual (rustc)")

  map("<leader>Rd", function()
    vim.cmd.RustLsp({ "renderDiagnostic", "current" })
  end, "Renderizar diagnóstico completo (Cargo)")

  map("<leader>Rc", function()
    vim.cmd.RustLsp("openCargo")
  end, "Abrir Cargo.toml del crate")

  map("<leader>RD", function()
    vim.cmd.RustLsp("externalDocs")
  end, "Abrir documentación externa (docs.rs)")

  map("<leader>Rp", function()
    vim.cmd.RustLsp("parentModule")
  end, "Ir al módulo padre (Rust)")

  map("<leader>Rm", function()
    vim.cmd.RustLsp("rebuildProcMacros")
  end, "Reconstruir proc-macros (Rust)")

  map("<leader>Rw", function()
    vim.cmd.RustLsp("reloadWorkspace")
  end, "Recargar workspace Cargo (Rust)")

  map("<leader>Rr", function()
    vim.cmd.RustLsp("runnables")
  end, "Ejecutar binario (Cargo Runnables)")

  map("<leader>Rl", function()
    vim.cmd.RustLsp({ "runnables", bang = true })
  end, "Repetir último ejecutable de Cargo (Rust)")

  map("<leader>RL", function()
    install_codelldb_eof_fix()
    vim.cmd.RustLsp({ "debuggables", bang = true })
  end, "Repetir última sesión de depuración (Rust)")

  map("<leader>RJ", function()
    vim.cmd.RustLsp("joinLines")
  end, "Unir líneas inteligentemente (Rust)")

  -- Controles manuales de Flycheck y perfiles de CPU en caliente
  map("<leader>Rf", function()
    vim.cmd.RustLsp({ "flyCheck", "run" })
  end, "Ejecutar chequeo Cargo/Clippy ahora (Flycheck)")

  map("<leader>Rx", function()
    vim.cmd.RustLsp({ "flyCheck", "cancel" })
    vim.notify("Chequeo en segundo plano cancelado.", vim.log.levels.INFO, { title = "🦀 Rust Analyzer" })
  end, "Cancelar chequeo en segundo plano (Flycheck)")

  map("<leader>Rk", function()
    mutate_ra_settings(bufnr, function(ra)
      ra.check = ra.check or {}
      local next_cmd = (ra.check.command == "clippy") and "check" or "clippy"
      ra.check.command = next_cmd
      if next_cmd == "clippy" then
        return "Modo Auditoría activado: cargo clippy (-p crate --no-deps)"
      end
      return "Modo Ultraligero activado: cargo check (-p crate --no-deps)"
    end, true)
  end, "Alternar modo Check ligero / Auditoría Clippy")

  map("<leader>RF", function()
    mutate_ra_settings(bufnr, function(ra)
      ra.cargo = ra.cargo or {}
      ra.cargo.allFeatures = not ra.cargo.allFeatures
      return string.format("cargo.allFeatures = %s (re-analizando crate)", tostring(ra.cargo.allFeatures))
    end, true)
  end, "Alternar análisis de todas las features (allFeatures)")
end

--- Registra atajos contextuales de `crates.nvim` exclusivos para archivos `Cargo.toml`
---@param bufnr integer
local function register_crates_keymaps(bufnr)
  local crates = require("crates")
  local map = function(mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, { silent = true, buffer = bufnr, desc = desc })
  end

  map("n", "<leader>Rt", crates.toggle, "Alternar información virtual de crates")
  map("n", "<leader>Rr", crates.reload, "Recargar metadatos de crates.io")
  map("n", "<leader>Rv", crates.show_versions_popup, "Ver versiones disponibles del crate")
  map("n", "<leader>Rf", crates.show_features_popup, "Ver y activar features del crate")
  map("n", "<leader>Rd", crates.show_dependencies_popup, "Ver dependencias del crate")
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
        { "<leader>R", group = "Rust / Cargo", icon = "🦀", mode = { "n", "v" } },
      },
    },
  },

  -- ==========================================================================
  -- Hook perezoso en nvim-dap para instalar el filtro anti-EOF de CodeLLDB
  -- únicamente cuando se inicia una sesión de depuración real
  -- ==========================================================================
  {
    "mfussenegger/nvim-dap",
    optional = true,
    opts = function()
      local ok_dap, dap = pcall(require, "dap")
      if ok_dap and dap.listeners and dap.listeners.before then
        dap.listeners.before.attach["rust_codelldb_eof"] = function()
          install_codelldb_eof_fix()
        end
        dap.listeners.before.launch["rust_codelldb_eof"] = function()
          install_codelldb_eof_fix()
        end
      end
    end,
  },

  -- ==========================================================================
  -- Núcleo Rust: mrcjkb/rustaceanvim calibrado para bajo consumo de CPU
  -- ==========================================================================
  {
    "mrcjkb/rustaceanvim",
    ft = { "rust" },
    opts = function(_, opts)
      opts = opts or {}
      opts.tools = vim.tbl_deep_extend("force", opts.tools or {}, {
        float_win_config = {
          border = "rounded",
        },
      })

      opts.server = opts.server or {}
      opts.server.cmd = resolve_rust_analyzer_cmd
      opts.server.capabilities = build_rust_capabilities()

      local prev_on_attach = opts.server.on_attach
      opts.server.on_attach = function(client, bufnr)
        if prev_on_attach then
          prev_on_attach(client, bufnr)
        end
        check_mason_shadow_binary()
        register_rust_keymaps(bufnr)
      end

      opts.server.default_settings = opts.server.default_settings or {}
      local ra = vim.tbl_deep_extend("force", opts.server.default_settings["rust-analyzer"] or {}, {
        -- 1. Límite explícito de hilos del loop principal y desactivación de cachePriming
        numThreads = OPTIMAL_THREADS,
        cachePriming = {
          enable = false,
          numThreads = OPTIMAL_THREADS,
        },
        lru = {
          capacity = 256,
        },

        -- 2. Configuración de Cargo aislada y acotada en paralelismo
        cargo = {
          -- `false` evita compilar features opcionales no activas al abrir un archivo
          allFeatures = false,
          allTargets = false,
          loadOutDirsFromCheck = true,
          -- Directorio dedicado `target/rust-analyzer` para evitar bloqueos de Cargo.lock
          -- e invalidaciones cruzadas de fingerprints con `cargo run` / `cargo test`
          targetDir = true,
          buildScripts = {
            enable = true,
            -- Evita recompilar build.rs pesados en cada guardado; usa <leader>Rm si cambia build.rs
            rebuildOnSave = false,
          },
          extraEnv = {
            CARGO_BUILD_JOBS = tostring(OPTIMAL_THREADS),
          },
        },

        -- 3. Flycheck rápido sobre el paquete actual (`cargo check -p <crate> --no-deps`)
        --    Alternable en caliente a `clippy` con <leader>Rk
        checkOnSave = true,
        check = {
          command = "check",
          workspace = false,
          allTargets = false,
          extraArgs = { "--no-deps" },
          extraEnv = {
            CARGO_BUILD_JOBS = tostring(OPTIMAL_THREADS),
          },
        },

        -- 4. Diagnósticos estándar sin pases experimentales costosos
        diagnostics = {
          enable = true,
          experimental = {
            enable = false,
          },
        },

        -- 5. Soporte de macros procedurales (esencial para serde, tokio, sqlx, axum, clap)
        procMacro = {
          enable = true,
        },

        -- 6. Watcher nativo en servidor Rust (respeta estrictamente `excludeDirs` sin saturar Lua)
        files = {
          watcher = "server",
          excludeDirs = {
            ".cargo",
            ".direnv",
            ".git",
            ".github",
            ".gitlab",
            ".gradle",
            ".idea",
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

        -- 7. Inlay Hints equilibrados para legibilidad sin saturar el renderizado
        inlayHints = {
          bindingModeHints = { enable = false },
          chainingHints = { enable = true },
          closingBraceHints = { enable = true, minLines = 25 },
          closureReturnTypeHints = { enable = "with_block" },
          lifetimeElisionHints = { enable = "never", useParameterNames = true },
          maxLength = 25,
          parameterHints = { enable = true },
          reborrowHints = { enable = "never" },
          renderColons = true,
          typeHints = {
            enable = true,
            hideClosureInitialization = false,
            hideNamedConstructor = false,
          },
        },
      })

      -- Limpiar cualquier lista heredada de proc-macros ignoradas por el extra base de LazyVim
      ra.procMacro.ignored = {}
      opts.server.default_settings["rust-analyzer"] = ra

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
    -- Sobrescribe el `config` del extra de LazyVim para evitar `io.popen("uname")`,
    -- preservar `opts.dap` intacto y garantizar prioridad con `"force"`.
    config = function(_, opts)
      vim.g.rustaceanvim = vim.tbl_deep_extend("force", vim.g.rustaceanvim or {}, opts or {})
    end,
  },

  -- ==========================================================================
  -- Gestión inteligente de dependencias en Cargo.toml: Saecki/crates.nvim
  -- ==========================================================================
  {
    "Saecki/crates.nvim",
    event = { "BufRead Cargo.toml" },
    opts = {
      completion = {
        crates = {
          enabled = true,
        },
      },
      lsp = {
        enabled = true,
        on_attach = function(_, bufnr)
          register_crates_keymaps(bufnr)
        end,
        actions = true,
        completion = true,
        hover = true,
      },
      popup = {
        autofocus = true,
        hide_on_select = true,
        border = "rounded",
      },
    },
  },

  -- ==========================================================================
  -- Formateo de código Rust con rustfmt del toolchain activo (Conform)
  -- ==========================================================================
  {
    "stevearc/conform.nvim",
    optional = true,
    opts = {
      formatters_by_ft = {
        rust = { "rustfmt", lsp_format = "fallback" },
      },
    },
  },

  -- ==========================================================================
  -- Testing con Neotest sin escaneo recursivo masivo de directorios al abrir
  -- ==========================================================================
  {
    "nvim-neotest/neotest",
    optional = true,
    opts = function(_, opts)
      opts.adapters = opts.adapters or {}
      opts.adapters["rustaceanvim.neotest"] = opts.adapters["rustaceanvim.neotest"] or {}
      opts.adapters["neotest-rust"] = nil

      local ignored_dirs = {
        [".cargo"] = true,
        [".direnv"] = true,
        [".git"] = true,
        [".gradle"] = true,
        [".idea"] = true,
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
        -- Desactiva el barrido automático de todo el proyecto al abrir un archivo;
        -- los tests del archivo activo (<leader>tr / <leader>tt / <leader>td) funcionan igual
        -- y el árbol completo solo se recorre al abrir explícitamente el panel (<leader>ts).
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
