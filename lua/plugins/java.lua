---@module "plugins.java"
--- ============================================================================
--- Ecosistema Profesional de Java 21+ y Spring Boot para LazyVim (Neovim 0.12+)
--- ============================================================================
--- Arquitectura optimizada según documentación oficial de Eclipse JDTLS,
--- Spring Tools 4 (STS4), LazyVim (`extras.lang.java` / `test.core`) y Neotest:
---
---   1. LSP Avanzado (`mfussenegger/nvim-jdtls`):
---      - Resolución dinámica de `JAVA_HOME` y descubrimiento multi-JDK en SDKMAN
---        priorizando siempre el JDK activo (`default = true`).
---      - Workspace `-data` aislado por hash (`<proyecto>-<hash8>`) para evitar
---        corrupción de caché entre microservicios con el mismo nombre (`backend/`).
---      - Preservación global de nombres de parámetros (`-parameters` vía
---        `jdtls/org.eclipse.jdt.core.prefs`) requerida por Spring Boot 3.2+ / 4.x.
---      - Desactivación del watcher `inotify` de Lua sobre `target/` y `build/`
---        (`didChangeWatchedFiles.dynamicRegistration = false`) y carga perezosa
---        de capacidades `blink.cmp`.
---   2. Spring Tools 4 (`JavaHello/spring-boot.nvim`):
---      - Descubrimiento nativo del JAR ejecutable STS4 desde Mason (`auto_enable`),
---        activación selectiva (`has_spring_boot_dependency`) solo en proyectos
---        Spring Boot reales y aislamiento de `application*.yml` frente a `yamlls`.
---      - Navegación instantánea de Endpoints (`@/`), Beans (`@+`) y Anotaciones (`@`),
---        más *Live Application Information* vía JMX (`-Dspring.jmx.enabled=true`).
---   3. Puente `AutoSaveWritePost` + Motor `.env` con Caché `mtime` en 4 Canales:
---      - Conecta `auto-save.nvim` (`noautocmd = true`) con `textDocument/didSave`
---        hacia `jdtls` y `spring-boot` para compilación incremental y *Hot Code
---        Replace* en vivo durante sesiones DAP, sin disparar formateadores.
---      - Inyecta `.env`, `.env.local` y `.env.<profile>` automáticamente en:
---        (a) Runner Spring Boot (`Snacks.terminal`), (b) Tareas Maven/Gradle,
---        (c) Sesiones `nvim-dap` (`<leader>jd` / `<leader>dc`) y (d) `neotest-java`
---        tanto en ejecución normal (`<leader>tr`/`<leader>tt`) como en DAP (`<leader>td`).
--- ============================================================================

local uv = vim.uv or vim.loop

--- Nivel 1: marcadores de raíz de repositorio / workspace multi-módulo
local WORKSPACE_ROOT_MARKERS = {
  "mvnw",
  "gradlew",
  "settings.gradle",
  "settings.gradle.kts",
  ".git",
}

--- Nivel 2: marcadores de módulo individual Maven / Gradle / Eclipse
local MODULE_BUILD_MARKERS = {
  "pom.xml",
  "build.gradle",
  "build.gradle.kts",
  ".project",
}

--- Jerarquía de dos niveles compatible con `vim.fs.root` (Neovim 0.11.3+ / 0.12+)
local JDTLS_ROOT_HIERARCHY = {
  WORKSPACE_ROOT_MARKERS,
  MODULE_BUILD_MARKERS,
}

--- Patrones de nombres de variables sensibles para enmascarar en el inspector `.env`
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

--- Capacidades estáticas equivalentes a `blink.cmp.get_lsp_capabilities(nil, false)`
--- para no forzar la carga temprana de `blink.cmp` antes de `InsertEnter`.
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

--- ============================================================================
--- 1. Descubrimiento Unificado Multi-JDK (SDKMAN + /usr/lib/jvm + Sistema)
--- ============================================================================
--- Separa limpiamente los dos roles recomendados por Eclipse JDTLS:
---   A. Runtime del Servidor LSP (`resolve_server_java_home(25)`):
---      JDTLS v1.58+/v1.63+ exige `JavaSE-25` para iniciar Equinox OSGi (evita
---      `exit code 13`). Selecciona automáticamente un JDK >= 25 aunque el shell
---      o SDKMAN `current` apunten a Java 17 o Java 21.
---   B. Runtimes de Compilación/Ejecución del Proyecto (`resolve_project_java_home`):
---      Lee `<java.version>` / `sourceCompatibility` del `pom.xml` o `build.gradle*`
---      y selecciona el JDK exacto (17, 21, 25...) para Maven, Gradle y Neotest.

local MIN_JDTLS_SERVER_JAVA_MAJOR = 25

--- Extrae el número major entero de Java desde el archivo `release` o nombre de directorio
---@param jdk_dir string
---@param folder_hint? string
---@return integer|nil
local function detect_jdk_major_num(jdk_dir, folder_hint)
  local release_file = jdk_dir .. "/release"
  local stat = uv.fs_stat(release_file)
  if stat and stat.type == "file" then
    local ok, lines = pcall(vim.fn.readfile, release_file, "", 25)
    if ok and type(lines) == "table" then
      for _, line in ipairs(lines) do
        local ver = line:match('^JAVA_VERSION="([^"]+)"')
        if ver then
          local m = ver:match("^1%.(8)") or ver:match("^(%d+)")
          if m then
            return tonumber(m)
          end
        end
      end
    end
  end

  for _, hint in ipairs({ folder_hint or "", vim.fs.basename(jdk_dir) }) do
    if hint ~= "" then
      local m = hint:match("^java%-(%d+)%-")
        or hint:match("^jdk%-(%d+)")
        or hint:match("^1%.(8)")
        or hint:match("^(%d+)%.")
        or hint:match("^(%d+)$")
      if m then
        return tonumber(m)
      end
    end
  end

  return nil
end

--- Convierte una versión major (`8`, `17`, `21`, `25`) al Execution Environment de JDTLS
---@param major integer|string
---@return string
local function to_javase_name(major)
  local s = tostring(major)
  return s == "8" and "JavaSE-1.8" or ("JavaSE-" .. s)
end

--- Resuelve el `JAVA_HOME` preferido del entorno de usuario (`$JAVA_HOME` -> SDKMAN `current` -> `PATH`)
---@return string|nil
local function resolve_active_env_java_home()
  local candidates = {}

  if vim.env.JAVA_HOME and vim.env.JAVA_HOME ~= "" then
    table.insert(candidates, vim.env.JAVA_HOME)
  end

  local sdkman_dir = vim.env.SDKMAN_DIR or ((vim.env.HOME or "") .. "/.sdkman")
  if sdkman_dir ~= "" then
    table.insert(candidates, sdkman_dir .. "/candidates/java/current")
  end

  local java_in_path = vim.fn.exepath("java")
  if java_in_path ~= "" then
    local real_java = uv.fs_realpath(java_in_path) or java_in_path
    table.insert(candidates, vim.fn.fnamemodify(real_java, ":h:h"))
  end

  for _, home in ipairs(candidates) do
    local real_home = uv.fs_realpath(home) or home
    if uv.fs_stat(real_home .. "/bin/java") then
      return real_home
    end
  end

  return nil
end

---@class DiscoveredJdk
---@field major integer
---@field path string
---@field has_javac boolean
---@field is_env_active boolean
---@field label string

--- Escanea y deduplica todos los JDKs instalados en SDKMAN, `/usr/lib/jvm` y entorno activo
---@return DiscoveredJdk[]
local function scan_installed_jdks()
  local active_env = resolve_active_env_java_home()
  ---@type table<string, DiscoveredJdk>
  local by_realpath = {}
  ---@type DiscoveredJdk[]
  local list = {}

  local function register_candidate(raw_path, folder_hint)
    if not raw_path or raw_path == "" then
      return
    end
    local real_path = uv.fs_realpath(raw_path) or vim.fs.normalize(raw_path)
    if by_realpath[real_path] then
      return
    end
    if not uv.fs_stat(real_path .. "/bin/java") then
      return
    end
    local major = detect_jdk_major_num(real_path, folder_hint)
    if not major then
      return
    end
    local item = {
      major = major,
      path = real_path,
      has_javac = uv.fs_stat(real_path .. "/bin/javac") ~= nil,
      is_env_active = (active_env ~= nil and real_path == active_env) or false,
      label = folder_hint or vim.fs.basename(real_path),
    }
    by_realpath[real_path] = item
    table.insert(list, item)
  end

  if active_env then
    register_candidate(active_env, vim.fs.basename(active_env))
  end

  local sdkman_java_dir = (vim.env.SDKMAN_DIR or ((vim.env.HOME or "") .. "/.sdkman")) .. "/candidates/java"
  local roots_to_scan = {
    sdkman_java_dir,
    "/usr/lib/jvm",
  }

  for _, parent_dir in ipairs(roots_to_scan) do
    local handle = uv.fs_scandir(parent_dir)
    if handle then
      local entries = {}
      while true do
        local name, ftype = uv.fs_scandir_next(handle)
        if not name then
          break
        end
        if name ~= "current" and name ~= "default" and name ~= "default-runtime" and (ftype == "directory" or ftype == "link") then
          table.insert(entries, name)
        end
      end
      table.sort(entries, function(a, b)
        return a > b
      end)
      for _, name in ipairs(entries) do
        register_candidate(parent_dir .. "/" .. name, name)
      end
    end
  end

  -- Ordenar: versión major descendente; dentro del mismo major priorizar JDK completo (`javac`) y el activo en env
  table.sort(list, function(a, b)
    if a.major ~= b.major then
      return a.major > b.major
    end
    if a.is_env_active ~= b.is_env_active then
      return a.is_env_active
    end
    if a.has_javac ~= b.has_javac then
      return a.has_javac
    end
    return a.label > b.label
  end)

  return list
end

--- Selecciona un `JAVA_HOME` que cumpla la versión mínima exigida por JDTLS v1.63+ (`JavaSE-25`)
---@param min_major? integer
---@return string|nil
local function resolve_server_java_home(min_major)
  min_major = min_major or MIN_JDTLS_SERVER_JAVA_MAJOR
  local jdks = scan_installed_jdks()

  -- Si el JDK activo del usuario ya cumple >= min_major, respetarlo
  for _, jdk in ipairs(jdks) do
    if jdk.is_env_active and jdk.major >= min_major and jdk.has_javac then
      return jdk.path
    end
  end

  -- Si no, elegir el JDK completo (`has_javac`) de mayor versión >= min_major (ej. java-25-openjdk)
  for _, jdk in ipairs(jdks) do
    if jdk.major >= min_major and jdk.has_javac then
      return jdk.path
    end
  end

  for _, jdk in ipairs(jdks) do
    if jdk.major >= min_major then
      return jdk.path
    end
  end

  -- Último respaldo si no hubiera Java 25 instalado
  return jdks[1] and jdks[1].path or resolve_active_env_java_home()
end

--- Detecta la versión major de Java declarada en `pom.xml` o `build.gradle*` del proyecto
---@param search_dir? string
---@return integer|nil
local function detect_project_target_java_major(search_dir)
  if not search_dir or search_dir == "" then
    return nil
  end

  local pom = vim.fs.find("pom.xml", { path = search_dir, upward = true })[1]
  if pom then
    local ok, lines = pcall(vim.fn.readfile, pom, "", 220)
    if ok and type(lines) == "table" then
      for _, line in ipairs(lines) do
        local ver = line:match("<java%.version>%s*(%d+)%s*</java%.version>")
          or line:match("<maven%.compiler%.release>%s*(%d+)%s*</maven%.compiler%.release>")
          or line:match("<maven%.compiler%.source>%s*1?%.?(%d+)%s*</maven%.compiler%.source>")
        if ver then
          return tonumber(ver)
        end
      end
    end
  end

  local gradle = vim.fs.find({ "build.gradle", "build.gradle.kts" }, { path = search_dir, upward = true })[1]
  if gradle then
    local ok, lines = pcall(vim.fn.readfile, gradle, "", 220)
    if ok and type(lines) == "table" then
      for _, line in ipairs(lines) do
        local ver = line:match("JavaLanguageVersion%.of%(%s*(%d+)%s*%)")
          or line:match("VERSION_1_(8)")
          or line:match("VERSION_(%d+)")
          or line:match("sourceCompatibility%s*=%s*['\"]?1?%.?(%d+)['\"]?")
        if ver then
          return tonumber(ver)
        end
      end
    end
  end

  return nil
end

--- Resuelve el `JAVA_HOME` óptimo para compilar/ejecutar un proyecto concreto (Maven/Gradle/Neotest):
--- coincide con `<java.version>` del proyecto si está instalado; si no, usa el entorno activo.
---@param project_dir? string
---@return string|nil
local function resolve_java_home(project_dir)
  local jdks = scan_installed_jdks()
  local target_major = detect_project_target_java_major(project_dir)

  if target_major then
    for _, jdk in ipairs(jdks) do
      if jdk.major == target_major and jdk.has_javac then
        return jdk.path
      end
    end
    for _, jdk in ipairs(jdks) do
      if jdk.major >= target_major and jdk.has_javac then
        return jdk.path
      end
    end
  end

  return resolve_active_env_java_home() or (jdks[1] and jdks[1].path) or nil
end

--- Construye `java.configuration.runtimes` para JDTLS registrando todos los majors instalados
--- (Java 17, Java 21, Java 25...) tanto en SDKMAN como en `/usr/lib/jvm`.
---@param default_java_home string|nil
---@return table[]
local function discover_java_runtimes(default_java_home)
  local jdks = scan_installed_jdks()
  local active_env = default_java_home or resolve_active_env_java_home()
  ---@type table<string, { name: string, path: string, default: boolean }>
  local by_name = {}
  local ordered_names = {}

  for _, jdk in ipairs(jdks) do
    local rname = to_javase_name(jdk.major)
    local is_default = (active_env ~= nil and jdk.path == active_env) or false
    if not by_name[rname] then
      table.insert(ordered_names, rname)
      by_name[rname] = {
        name = rname,
        path = jdk.path,
        default = is_default,
      }
    elseif is_default then
      by_name[rname].path = jdk.path
      by_name[rname].default = true
    end
  end

  local runtimes = {}
  local has_default = false
  for _, rname in ipairs(ordered_names) do
    local rt = by_name[rname]
    if rt.default then
      has_default = true
    end
    table.insert(runtimes, rt)
  end

  if not has_default and #runtimes > 0 then
    runtimes[1].default = true
  end

  return runtimes
end

--- Añade un argumento a `cmd` solo si ningún elemento existente comienza con el prefijo dado
---@param cmd string[]
---@param prefix string
---@param value string
local function append_flag_once(cmd, prefix, value)
  for _, arg in ipairs(cmd) do
    if vim.startswith(arg, prefix) then
      return
    end
  end
  table.insert(cmd, prefix .. value)
end

--- ============================================================================
--- 2. Detección Jerárquica Multi-Módulo y Motor `.env` con Caché `mtime`
--- ============================================================================

---@type table<string, { mtime_key: string, entries: { key: string, raw_val: string }[] }>
local env_file_cache = {}

--- Obtiene un directorio de búsqueda inicial válido a partir del búfer actual o `cwd`
---@param start_path? string
---@return string
local function normalize_search_path(start_path)
  if start_path and start_path ~= "" then
    local stat = uv.fs_stat(start_path)
    if stat and stat.type == "file" then
      return vim.fn.fnamemodify(start_path, ":p:h")
    end
    return start_path
  end

  local buf_name = vim.api.nvim_buf_get_name(0)
  if buf_name ~= "" and vim.bo.buftype == "" then
    return vim.fn.fnamemodify(buf_name, ":p:h")
  end

  return uv.cwd() or vim.fn.getcwd()
end

--- Resuelve la raíz del workspace/repositorio (priorizando `mvnw`, `gradlew`, `settings.gradle*`, `.git`
--- sobre `pom.xml`/`build.gradle*` individuales para no fragmentar proyectos multi-módulo).
---@param start_path? string
---@return string
local function resolve_project_root(start_path)
  local search_from = normalize_search_path(start_path)
  local root = vim.fs.root(search_from, JDTLS_ROOT_HIERARCHY)
  if root then
    return root
  end

  if _G.LazyVim and LazyVim.root then
    return LazyVim.root()
  end
  return uv.cwd() or vim.fn.getcwd()
end

--- Resuelve el módulo de construcción más cercano al archivo actual (para monorepos o multi-módulo)
---@param start_path? string
---@return string|nil
local function resolve_nearest_module_dir(start_path)
  local search_from = normalize_search_path(start_path)
  local found = vim.fs.find({ "pom.xml", "build.gradle", "build.gradle.kts" }, {
    path = search_from,
    upward = true,
  })[1]
  return found and vim.fn.fnamemodify(found, ":p:h") or nil
end

--- Comprueba si un `pom.xml` actúa como agregador multi-módulo (`<modules>`)
---@param pom_path string
---@return boolean
local function is_maven_aggregator_pom(pom_path)
  local stat = uv.fs_stat(pom_path)
  if not stat or stat.type ~= "file" then
    return false
  end
  local ok, lines = pcall(vim.fn.readfile, pom_path, "", 250)
  if not ok or type(lines) ~= "table" then
    return false
  end
  for _, line in ipairs(lines) do
    if line:find("<modules>", 1, true) then
      return true
    end
  end
  return false
end

--- Resuelve el directorio de ejecución (`workdir`) y, si estamos en un submódulo de un
--- proyecto multi-módulo, el nombre relativo del submódulo para `-pl` / `:submodulo:bootRun`.
---@param root? string
---@param start_path? string
---@return string workdir, string|nil submodule_rel
local function resolve_spring_workdir(root, start_path)
  root = root or resolve_project_root(start_path)
  local nearest_mod = resolve_nearest_module_dir(start_path)
  local root_markers = { "pom.xml", "mvnw", "build.gradle", "build.gradle.kts", "gradlew", "settings.gradle", "settings.gradle.kts" }

  local root_has_build = false
  for _, m in ipairs(root_markers) do
    if uv.fs_stat(root .. "/" .. m) then
      root_has_build = true
      break
    end
  end

  if root_has_build then
    if nearest_mod and nearest_mod ~= root and vim.startswith(nearest_mod, root .. "/") then
      local rel = nearest_mod:sub(#root + 2)
      if rel ~= "" then
        return root, rel
      end
    end
    return root, nil
  end

  -- Monorepo full-stack donde la raíz solo tiene `.git` / `.env` y el backend vive en un subdirectorio
  if nearest_mod and vim.startswith(nearest_mod, root .. "/") then
    return nearest_mod, nil
  end

  for _, m in ipairs(root_markers) do
    if uv.fs_stat(root .. "/backend/" .. m) then
      return root .. "/backend", nil
    end
  end

  return root, nil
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

--- Parsea un archivo `.env` individual usando caché en RAM por `mtime:size`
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

--- Carga automáticamente `.env`, `.env.local` y `.env.<profile>` desde la raíz del workspace,
--- el `workdir` de construcción y el submódulo activo (en orden de especificidad creciente).
---@param root_dir? string
---@param profile? string|nil
---@param start_path? string
---@return { vars: table<string, string>, keys: string[], files: string[], root: string }
local function load_project_dotenv(root_dir, profile, start_path)
  local root = root_dir or resolve_project_root(start_path)
  local workdir, submodule_rel = resolve_spring_workdir(root, start_path)

  local candidate_dirs = { root }
  if workdir ~= root then
    table.insert(candidate_dirs, workdir)
  end
  if submodule_rel then
    local mod_dir = root .. "/" .. submodule_rel
    if mod_dir ~= root and mod_dir ~= workdir then
      table.insert(candidate_dirs, mod_dir)
    end
  end

  local active_profile = profile
  local vars = {}
  local ordered_keys = {}
  local loaded_files = {}

  local base_filenames = { ".env", ".env.local" }
  for _, dir in ipairs(candidate_dirs) do
    for _, fname in ipairs(base_filenames) do
      local fpath = dir .. "/" .. fname
      if parse_env_file(fpath, vars, ordered_keys) > 0 then
        table.insert(loaded_files, fpath)
      end
    end
  end

  if (not active_profile or active_profile == "") and vars.SPRING_PROFILES_ACTIVE then
    active_profile = vars.SPRING_PROFILES_ACTIVE
  end

  if active_profile and active_profile ~= "" then
    -- Soportar perfiles compuestos separados por coma (ej. "dev,postgres")
    for single_prof in active_profile:gmatch("[^,%s]+") do
      for _, dir in ipairs(candidate_dirs) do
        for _, fname in ipairs({ ".env." .. single_prof, ".env." .. single_prof .. ".local" }) do
          local fpath = dir .. "/" .. fname
          if parse_env_file(fpath, vars, ordered_keys) > 0 then
            table.insert(loaded_files, fpath)
          end
        end
      end
    end
  end

  return {
    vars = vars,
    keys = ordered_keys,
    files = loaded_files,
    root = root,
  }
end

--- Enmascara valores sensibles y contraseñas embebidas en URIs JDBC / Redis / AMQP
---@param key string
---@param val string
---@return string
local function mask_env_value(key, val)
  if val == "" then
    return ""
  end

  -- Enmascarar URIs con credenciales (`jdbc:postgresql://user:pass@host/db` o `redis://:pass@host`)
  if val:match("^[%w%+%-%.%:]+://[^/@]*:[^@]+@") then
    return (val:gsub("^([%w%+%-%.%:]+://[^/:@]*:)([^@]+)(@.*)$", "%1****%3"))
  end

  local upper = key:upper()
  for _, pat in ipairs(SENSITIVE_KEY_PATTERNS) do
    if upper:find(pat, 1, true) then
      return "******** (oculto)"
    end
  end

  if #val > 52 then
    return val:sub(1, 49) .. "..."
  end
  return val
end

local dap_dotenv_hook_installed = false

--- Instala el interceptor en `nvim-dap` para inyectar automáticamente variables `.env`
--- y habilitar JMX (`-Dspring.jmx.enabled=true`) para *Live Application Information* de STS4.
local function install_dap_dotenv_hook()
  if dap_dotenv_hook_installed then
    return
  end

  local ok_dap, dap = pcall(require, "dap")
  if not ok_dap or type(dap) ~= "table" then
    return
  end

  dap_dotenv_hook_installed = true
  dap.listeners.on_config["java_spring_dotenv"] = function(config)
    if type(config) ~= "table" or config.type ~= "java" then
      return config
    end

    local cfg_copy = vim.deepcopy(config)
    local start_dir = type(cfg_copy.cwd) == "string" and cfg_copy.cwd or nil
    local dotenv = load_project_dotenv(nil, nil, start_dir)

    cfg_copy.env = cfg_copy.env or {}
    if #dotenv.keys > 0 then
      cfg_copy.env = vim.tbl_extend("keep", cfg_copy.env, dotenv.vars)
    end

    -- Habilitar JMX en sesiones `launch` para que Spring Boot Tools 4 lea beans/endpoints vivos
    if cfg_copy.request == "launch" then
      if cfg_copy.env.SPRING_JMX_ENABLED == nil then
        cfg_copy.env.SPRING_JMX_ENABLED = "true"
      end
      local vm_args = cfg_copy.vmArgs or ""
      if not vm_args:find("spring%.jmx%.enabled", 1) then
        cfg_copy.vmArgs = vim.trim(vm_args .. " -Dspring.jmx.enabled=true")
      end
    end

    if #dotenv.keys > 0 then
      local rel_files = {}
      for _, f in ipairs(dotenv.files) do
        table.insert(rel_files, vim.fn.fnamemodify(f, ":."))
      end
      vim.schedule(function()
        vim.notify(
          string.format(
            "🌱 .env inyectado en Debugger (%d variables desde %s)",
            #dotenv.keys,
            table.concat(rel_files, ", ")
          ),
          vim.log.levels.INFO,
          { title = "Spring Boot DAP (.env)" }
        )
      end)
    end

    return cfg_copy
  end
end

--- ============================================================================
--- 3. Runner Interactivo Spring Boot (`Snacks.terminal`) + Tracker O(1) Lualine
--- ============================================================================

local SPRING_TERM_COUNT = 3
local SPRING_STATUS_TTL_NS = 500 * 1e6
local active_spring_cmd = nil

---@type { buf: integer|nil, job: integer|nil, active: boolean, last_check_ns: number }
local spring_runner_state = {
  buf = nil,
  job = nil,
  active = false,
  last_check_ns = 0,
}

--- Solicita un refresco asíncrono de Lualine cuando cambia el estado del proceso Spring Boot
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

--- Busca la instancia activa de la terminal de Spring Boot (`count = 3`) en `Snacks.terminal`
---@return snacks.win|nil
local function find_spring_terminal()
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
      if term.opts and term.opts.count == SPRING_TERM_COUNT then
        return term
      end
      local meta = vim.b[buf].snacks_terminal
      if meta and meta.id == SPRING_TERM_COUNT then
        return term
      end
    end
  end
  return nil
end

--- Registra en O(1) el búfer/job del Spring Boot Runner y engancha `TermClose` / `BufWipeout`
---@param term? snacks.win
local function track_spring_terminal(term)
  local buf = type(term) == "table" and term.buf or nil
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end

  local job = vim.b[buf].terminal_job_id
  local running = job ~= nil and vim.fn.jobwait({ job }, 0)[1] == -1

  spring_runner_state.buf = buf
  spring_runner_state.job = job
  spring_runner_state.active = running
  spring_runner_state.last_check_ns = uv.hrtime()

  if not vim.b[buf]._spring_boot_tracked then
    vim.b[buf]._spring_boot_tracked = true
    vim.api.nvim_create_autocmd({ "TermClose", "BufWipeout" }, {
      buffer = buf,
      callback = function()
        if spring_runner_state.buf == buf then
          spring_runner_state.active = false
          spring_runner_state.job = nil
          spring_runner_state.last_check_ns = uv.hrtime()
          refresh_lualine_async()
        end
      end,
    })
  end

  refresh_lualine_async()
end

--- Consulta en O(1) si el proceso de Spring Boot sigue activo (exportado para `lualine.lua`)
---@return boolean
local function spring_runner_is_active()
  local now = uv.hrtime()
  if spring_runner_state.last_check_ns ~= 0 and (now - spring_runner_state.last_check_ns) < SPRING_STATUS_TTL_NS then
    if not spring_runner_state.active then
      return false
    end
    local buf = spring_runner_state.buf
    if buf and vim.api.nvim_buf_is_valid(buf) then
      return true
    end
    spring_runner_state.active = false
    spring_runner_state.buf = nil
    spring_runner_state.job = nil
    return false
  end

  spring_runner_state.last_check_ns = now

  local buf = spring_runner_state.buf
  if buf and vim.api.nvim_buf_is_valid(buf) then
    local job = spring_runner_state.job or vim.b[buf].terminal_job_id
    spring_runner_state.job = job
    spring_runner_state.active = job ~= nil and vim.fn.jobwait({ job }, 0)[1] == -1
    return spring_runner_state.active
  end

  return false
end

_G._spring_runner_is_active = spring_runner_is_active

--- Detecta la herramienta de construcción (Maven o Gradle) y el comando para Spring Boot
---@param workdir string
---@param action "boot"|"task"
---@param extra_args? string[]
---@param submodule_rel? string|nil
---@return string[]|nil cmd, string tool_label
local function build_spring_command(workdir, action, extra_args, submodule_rel)
  extra_args = extra_args or {}
  local cmd = {}
  local tool_label = ""

  if uv.fs_stat(workdir .. "/mvnw") then
    cmd = { "./mvnw" }
    tool_label = "Maven Wrapper (./mvnw)"
  elseif uv.fs_stat(workdir .. "/pom.xml") then
    if vim.fn.executable("mvn") == 0 then
      vim.notify(
        "Se detectó pom.xml pero no existe './mvnw' ni 'mvn' en el PATH.",
        vim.log.levels.ERROR,
        { title = "Spring Boot" }
      )
      return nil, ""
    end
    cmd = { "mvn" }
    tool_label = "Maven (mvn)"
  elseif uv.fs_stat(workdir .. "/gradlew") then
    cmd = { "./gradlew" }
    tool_label = "Gradle Wrapper (./gradlew)"
  elseif
    uv.fs_stat(workdir .. "/build.gradle")
    or uv.fs_stat(workdir .. "/build.gradle.kts")
    or uv.fs_stat(workdir .. "/settings.gradle")
    or uv.fs_stat(workdir .. "/settings.gradle.kts")
  then
    if vim.fn.executable("gradle") == 0 then
      vim.notify(
        "Se detectó proyecto Gradle pero no existe './gradlew' ni 'gradle' en el PATH.",
        vim.log.levels.ERROR,
        { title = "Spring Boot" }
      )
      return nil, ""
    end
    cmd = { "gradle" }
    tool_label = "Gradle (gradle)"
  else
    vim.notify(
      "No se encontró pom.xml ni build.gradle en el proyecto actual (" .. workdir .. ").",
      vim.log.levels.WARN,
      { title = "Spring Boot" }
    )
    return nil, ""
  end

  local is_maven = cmd[1]:find("mvn") ~= nil
  if action == "boot" then
    if is_maven then
      if submodule_rel and is_maven_aggregator_pom(workdir .. "/pom.xml") then
        vim.list_extend(cmd, { "-pl", submodule_rel })
        tool_label = tool_label .. " [" .. submodule_rel .. "]"
      end
      table.insert(cmd, "spring-boot:run")
      table.insert(cmd, "-Dspring-boot.run.jvmArguments=-Dspring.jmx.enabled=true")
    else
      if submodule_rel then
        local gradle_proj = ":" .. submodule_rel:gsub("/", ":")
        table.insert(cmd, gradle_proj .. ":bootRun")
        tool_label = tool_label .. " [" .. gradle_proj .. "]"
      else
        table.insert(cmd, "bootRun")
      end
    end
  end

  vim.list_extend(cmd, extra_args)
  return cmd, tool_label
end

--- Construye las opciones de ventana y entorno para la terminal de Spring Boot
---@param workdir string
---@param env_vars table<string, string>
---@param title_suffix? string
---@return snacks.terminal.Opts
local function spring_term_opts(workdir, env_vars, title_suffix)
  local suffix = title_suffix and (" [" .. title_suffix .. "]") or ""
  return {
    count = SPRING_TERM_COUNT,
    cwd = workdir,
    env = env_vars,
    interactive = true,
    win = {
      position = "bottom",
      height = 0.38,
      title = " 🍃 Spring Boot" .. suffix .. " ",
      title_pos = "center",
    },
  }
end

--- Detiene limpiamente cualquier instancia previa de la terminal de Spring Boot
local function stop_existing_spring_terminal()
  local term = find_spring_terminal()
  local stopped = false

  if term then
    if term.buf and vim.api.nvim_buf_is_valid(term.buf) then
      local job = vim.b[term.buf].terminal_job_id
      if job and vim.fn.jobwait({ job }, 0)[1] == -1 then
        pcall(vim.fn.jobstop, job)
      end
    end
    pcall(function()
      term:destroy()
    end)
    stopped = true
  end

  active_spring_cmd = nil
  spring_runner_state.buf = nil
  spring_runner_state.job = nil
  spring_runner_state.active = false
  spring_runner_state.last_check_ns = uv.hrtime()
  refresh_lualine_async()
  return stopped
end

--- Arranca el proyecto Spring Boot cargando automáticamente `.env` y Live JMX
---@param profile? string|nil Perfil opcional para `SPRING_PROFILES_ACTIVE`
---@param custom_args? string[] Argumentos adicionales de Maven/Gradle
local function run_spring_boot_with_dotenv(profile, custom_args)
  if not _G.Snacks or not Snacks.terminal then
    vim.notify("Snacks.terminal no está disponible", vim.log.levels.ERROR, { title = "Spring Boot" })
    return
  end

  vim.cmd("silent! wall")

  local root = resolve_project_root()
  local workdir, submodule_rel = resolve_spring_workdir(root)
  local dotenv = load_project_dotenv(root, profile)

  local cmd, tool_label = build_spring_command(workdir, custom_args and "task" or "boot", custom_args, submodule_rel)
  if not cmd then
    return
  end

  local env_to_inject = vim.deepcopy(dotenv.vars)
  local java_home = resolve_java_home(workdir)
  if java_home and not env_to_inject.JAVA_HOME then
    env_to_inject.JAVA_HOME = java_home
  end

  -- Activar JMX mediante Relaxed Binding de Spring Boot para Live Application Info en STS4
  if not custom_args and env_to_inject.SPRING_JMX_ENABLED == nil then
    env_to_inject.SPRING_JMX_ENABLED = "true"
  end

  if profile and profile ~= "" then
    env_to_inject.SPRING_PROFILES_ACTIVE = profile
  end

  stop_existing_spring_terminal()

  local active_prof = env_to_inject.SPRING_PROFILES_ACTIVE
  local badge_parts = {}
  if #dotenv.keys > 0 then
    table.insert(badge_parts, string.format(".env: %d vars", #dotenv.keys))
  else
    table.insert(badge_parts, "sin .env")
  end
  if active_prof and active_prof ~= "" then
    table.insert(badge_parts, "profile=" .. active_prof)
  end

  local opts = spring_term_opts(workdir, env_to_inject, table.concat(badge_parts, " | "))
  active_spring_cmd = cmd
  local term = Snacks.terminal.open(cmd, opts)
  track_spring_terminal(term)

  local env_summary
  if #dotenv.files > 0 then
    local rels = {}
    for _, f in ipairs(dotenv.files) do
      table.insert(rels, vim.fn.fnamemodify(f, ":."))
    end
    env_summary = string.format("🌱 %d variables cargadas desde %s", #dotenv.keys, table.concat(rels, ", "))
  else
    env_summary = "ℹ️ Sin archivo .env en la raíz (usando entorno del sistema + JMX activo)"
  end

  vim.notify(
    string.format("Iniciando con %s\n%s", tool_label, env_summary),
    vim.log.levels.INFO,
    { title = "🍃 Spring Boot Runner" }
  )
end

--- Selector interactivo de perfil (`SPRING_PROFILES_ACTIVE`) para arrancar Spring Boot con `.env`
local function select_profile_and_run()
  local presets = {
    { id = "dev", label = "🛠️  dev     — Entorno de desarrollo (.env + .env.dev)" },
    { id = "local", label = "💻 local   — Entorno local (.env + .env.local)" },
    { id = "test", label = "🧪 test    — Entorno de pruebas (.env + .env.test)" },
    { id = "staging", label = "🚀 staging — Entorno de pre-producción (.env + .env.staging)" },
    { id = "prod", label = "🔒 prod    — Entorno de producción (.env + .env.prod)" },
    { id = "__custom__", label = "✏️  Escribir nombre de perfil personalizado..." },
  }

  vim.ui.select(presets, {
    prompt = "🌱 Seleccionar SPRING_PROFILES_ACTIVE (con carga automática de .env):",
    format_item = function(item)
      return item.label
    end,
  }, function(choice)
    if not choice then
      return
    end
    if choice.id == "__custom__" then
      vim.ui.input({ prompt = "🌱 Nombre del perfil (ej. dev,postgres): " }, function(input)
        if input and vim.trim(input) ~= "" then
          run_spring_boot_with_dotenv(vim.trim(input))
        end
      end)
    else
      run_spring_boot_with_dotenv(choice.id)
    end
  end)
end

--- Selector de tareas Maven / Gradle ejecutadas con las variables del `.env`
local function run_maven_gradle_task()
  local root = resolve_project_root()
  local workdir = resolve_spring_workdir(root)
  local is_maven = uv.fs_stat(workdir .. "/mvnw") ~= nil or uv.fs_stat(workdir .. "/pom.xml") ~= nil

  local tasks
  if is_maven then
    tasks = {
      { args = { "clean", "compile" }, label = "🔨 clean compile              — Limpiar y compilar código fuente" },
      { args = { "test" }, label = "🧪 test                       — Ejecutar suite de tests con .env" },
      {
        args = { "clean", "package", "-DskipTests" },
        label = "📦 clean package -DskipTests  — Empaquetar JAR omitiendo tests",
      },
      { args = { "clean", "verify" }, label = "✅ clean verify               — Compilar, ejecutar tests y verificar" },
      { args = { "dependency:tree" }, label = "🌳 dependency:tree            — Mostrar árbol de dependencias" },
      { args = { "spring-boot:build-image" }, label = "🐳 spring-boot:build-image    — Construir imagen OCI/Docker" },
      { args = "__custom__", label = "✏️  Comando Maven personalizado..." },
    }
  else
    tasks = {
      { args = { "clean", "classes" }, label = "🔨 clean classes              — Limpiar y compilar clases" },
      { args = { "test" }, label = "🧪 test                       — Ejecutar suite de tests con .env" },
      { args = { "bootJar", "-x", "test" }, label = "📦 bootJar -x test            — Construir JAR ejecutable sin tests" },
      { args = { "check" }, label = "✅ check                      — Ejecutar todas las verificaciones" },
      { args = { "dependencies" }, label = "🌳 dependencies               — Mostrar árbol de dependencias" },
      { args = "__custom__", label = "✏️  Tarea Gradle personalizada..." },
    }
  end

  vim.ui.select(tasks, {
    prompt = "🔨 Ejecutar tarea con variables .env inyectadas:",
    format_item = function(item)
      return item.label
    end,
  }, function(choice)
    if not choice then
      return
    end
    if choice.args == "__custom__" then
      vim.ui.input({ prompt = "🔨 Argumentos (ej. clean test -Dtest=MiTest): " }, function(input)
        if input and vim.trim(input) ~= "" then
          local parts = vim.split(vim.trim(input), "%s+")
          run_spring_boot_with_dotenv(nil, parts)
        end
      end)
    else
      run_spring_boot_with_dotenv(nil, choice.args)
    end
  end)
end

--- Comprueba si `dap.configurations.java` ya tiene al menos una configuración `request == "launch"`
---@param cfgs table[]|nil
---@return boolean
local function has_java_launch_config(cfgs)
  for _, cfg in ipairs(cfgs or {}) do
    if type(cfg) == "table" and cfg.request == "launch" then
      return true
    end
  end
  return false
end

--- Inicia la depuración DAP de Spring Boot garantizando descubrimiento asíncrono (`on_ready`)
--- de clases `@SpringBootApplication` (ignorando la config estática `attach` del puerto 5005).
local function debug_spring_boot_with_dotenv()
  install_dap_dotenv_hook()

  local ok_dap, dap = pcall(require, "dap")
  if not ok_dap then
    vim.notify("nvim-dap no está disponible", vim.log.levels.ERROR, { title = "Spring Boot DAP" })
    return
  end

  -- Si ya hay una sesión DAP activa, continuar normalmente
  if dap.session() then
    dap.continue()
    return
  end

  if has_java_launch_config(dap.configurations.java) then
    dap.continue()
    return
  end

  local jdtls_clients = vim.lsp.get_clients({ name = "jdtls" })
  if #jdtls_clients == 0 then
    vim.notify(
      "JDTLS aún no está activo. Abre primero una clase .java del proyecto para inicializar el classpath.",
      vim.log.levels.WARN,
      { title = "Spring Boot DAP" }
    )
    return
  end

  local ok_jdtls_dap, jdtls_dap = pcall(require, "jdtls.dap")
  if ok_jdtls_dap and type(jdtls_dap.setup_dap_main_class_configs) == "function" then
    vim.notify("🔍 Descubriendo clase principal (@SpringBootApplication)...", vim.log.levels.INFO, {
      title = "Spring Boot DAP",
    })
    jdtls_dap.setup_dap_main_class_configs({
      on_ready = function()
        vim.schedule(function()
          if has_java_launch_config(dap.configurations.java) then
            dap.continue()
          else
            vim.notify(
              "No se detectó ninguna clase main() ejecutable. Verifica errores de compilación en el proyecto.",
              vim.log.levels.WARN,
              { title = "Spring Boot DAP" }
            )
          end
        end)
      end,
    })
    return
  end

  dap.continue()
end

--- Inspecciona y muestra las variables `.env` detectadas en el proyecto actual (enmascarando secretos)
local function inspect_project_dotenv()
  local dotenv = load_project_dotenv()
  if #dotenv.files == 0 or #dotenv.keys == 0 then
    vim.notify(
      "No se encontraron variables en archivos .env dentro de:\n"
        .. dotenv.root
        .. "\n\nUsa <leader>jo para crear o abrir el archivo .env.",
      vim.log.levels.WARN,
      { title = "🌱 Inspector .env (Spring Boot)" }
    )
    return
  end

  local lines = { "Archivos cargados:" }
  for _, f in ipairs(dotenv.files) do
    table.insert(lines, "  • " .. vim.fn.fnamemodify(f, ":."))
  end
  table.insert(lines, "")
  table.insert(lines, string.format("Variables detectadas (%d):", #dotenv.keys))

  for _, key in ipairs(dotenv.keys) do
    local val = dotenv.vars[key] or ""
    table.insert(lines, string.format("  • %s = %s", key, mask_env_value(key, val)))
  end

  vim.notify(table.concat(lines, "\n"), vim.log.levels.INFO, {
    title = "🌱 Variables .env Activas (Spring Boot)",
    timeout = 6000,
  })
end

--- Abre (o crea si no existe) el archivo `.env` en la raíz del proyecto
local function open_project_dotenv()
  local root = resolve_project_root()
  local workdir = resolve_spring_workdir(root)
  local target_env = root .. "/.env"
  if not uv.fs_stat(target_env) and uv.fs_stat(workdir .. "/.env") then
    target_env = workdir .. "/.env"
  end
  vim.cmd("edit " .. vim.fn.fnameescape(target_env))
end

--- Alterna la visibilidad de la consola de Spring Boot
local function toggle_spring_console()
  if not _G.Snacks or not Snacks.terminal then
    return
  end
  local existing = find_spring_terminal()
  if existing then
    existing:toggle()
    track_spring_terminal(existing)
    return
  end
  if not active_spring_cmd then
    vim.notify(
      "No hay una consola de Spring Boot activa. Usa <leader>jr para iniciar el proyecto.",
      vim.log.levels.INFO,
      { title = "Spring Boot" }
    )
    return
  end
  local root = resolve_project_root()
  local workdir = resolve_spring_workdir(root)
  local dotenv = load_project_dotenv(root)
  local term = Snacks.terminal.toggle(active_spring_cmd, spring_term_opts(workdir, dotenv.vars))
  track_spring_terminal(term)
end

--- Ejecuta consultas de símbolos semánticos de Spring Tools 4 (`Beans`, `RequestMappings`, `Annotations`)
---@param query_kind "Beans"|"RequestMappings"|"Annotations"|"Prototype"
local function query_spring_symbols(query_kind)
  local clients = vim.lsp.get_clients({ name = "spring-boot" })
  if #clients == 0 then
    vim.notify(
      "El servidor Spring Boot Tools 4 aún no está activo. Abre una clase .java o application.yml de un proyecto Spring Boot.",
      vim.log.levels.WARN,
      { title = "🍃 Spring Tools 4" }
    )
    return
  end

  local prefix_map = {
    Annotations = "@",
    Beans = "@+",
    RequestMappings = "@/",
    Prototype = "@>",
  }
  local query = prefix_map[query_kind] or "@+"
  vim.lsp.buf.workspace_symbol(query)
end

--- ============================================================================
--- 4. Bundles OSGi Limpios, Puente AutoSave (`didSave`) y Aislamiento YAML
--- ============================================================================

--- Construye y deduplica por `fs_realpath` los bundles OSGi válidos para JDTLS:
---   1. Bundles ya resueltos por LazyVim (`java-debug-adapter`).
---   2. OSGi bundles de `java-test` (excluyendo runners standalone / jacocoagent).
---   3. Los 5 bundles oficiales de STS4 devueltos por `spring_boot.java_extensions()`
---      (excluyendo `xml-ls-extension.jar` para evitar `BundleException`).
---@param base_bundles string[]|nil
---@param mason_path string
---@return string[]
local function build_clean_jdtls_bundles(base_bundles, mason_path)
  local merged = {}
  local seen_realpaths = {}

  local function add_jar(jar)
    if not jar or jar == "" then
      return
    end
    -- Filtrar JARs que no son bundles OSGi de Eclipse JDTLS
    if
      jar:match("com%.microsoft%.java%.test%.runner%-jar%-with%-dependencies%.jar$")
      or jar:match("jacocoagent%.jar$")
      or jar:match("xml%-ls%-extension%.jar$")
    then
      return
    end
    local stat = uv.fs_stat(jar)
    if not stat or stat.type ~= "file" then
      return
    end
    local real = uv.fs_realpath(jar) or vim.fs.normalize(jar)
    if not seen_realpaths[real] then
      seen_realpaths[real] = true
      table.insert(merged, real)
    end
  end

  for _, jar in ipairs(base_bundles or {}) do
    add_jar(jar)
  end

  -- Añadir bundles OSGi de java-test (para mantener operativos <leader>jt y <leader>jT)
  for _, jar in ipairs(vim.fn.glob(mason_path .. "/share/java-test/*.jar", true, true)) do
    add_jar(jar)
  end

  -- Asegurar que `spring-boot.nvim` haya ejecutado su `setup()` y registrado `vscode-spring-boot.ls.start`
  if not package.loaded["spring_boot"] then
    pcall(function()
      require("lazy").load({ plugins = { "spring-boot.nvim" } })
    end)
  end

  -- Añadir exactamente los 5 bundles OSGi oficiales de Spring Boot Tools 4
  local ok_sb, spring_boot = pcall(require, "spring_boot")
  if ok_sb and type(spring_boot.java_extensions) == "function" then
    local ok_ext, sb_jars = pcall(spring_boot.java_extensions)
    if ok_ext and type(sb_jars) == "table" then
      for _, jar in ipairs(sb_jars) do
        add_jar(jar)
      end
    end
  end

  return merged
end

local java_autosave_bridge_installed = false
local build_file_update_scheduled = false

--- Envía `textDocument/didSave` explícito a `jdtls` y `spring-boot` cuando `auto-save.nvim`
--- guarda con `noautocmd = true`, habilitando compilación incremental y *Hot Code Replace*
--- sin ejecutar formateadores ni mover el cursor.
---@param bufnr integer
local function notify_java_spring_did_save(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) or not vim.api.nvim_buf_is_loaded(bufnr) then
    return
  end

  local targets = {}
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = bufnr })) do
    if client.name == "jdtls" or client.name == "spring-boot" then
      table.insert(targets, client)
    end
  end
  if #targets == 0 then
    return
  end

  local ok_ct, ct = pcall(require, "vim.lsp._changetracking")
  local uri = vim.uri_from_bufnr(bufnr)
  local cached_text = nil

  for _, client in ipairs(targets) do
    if ok_ct and type(ct.flush) == "function" then
      pcall(ct.flush, client, bufnr)
    end
    local save_cap = vim.tbl_get(client.server_capabilities or {}, "textDocumentSync", "save")
    if save_cap then
      local included_text = nil
      if type(save_cap) == "table" and save_cap.includeText then
        if cached_text == nil then
          local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, true)
          cached_text = table.concat(lines, "\n") .. (vim.bo[bufnr].eol and "\n" or "")
        end
        included_text = cached_text
      end
      client:notify("textDocument/didSave", {
        textDocument = { uri = uri },
        text = included_text,
      }, bufnr)
    end
  end
end

--- Sincroniza cambios en `pom.xml` / `build.gradle*` hacia JDTLS con debounce
---@param filepath string
local function schedule_jdtls_build_config_sync(filepath)
  if build_file_update_scheduled or filepath == "" then
    return
  end
  local clients = vim.lsp.get_clients({ name = "jdtls" })
  if #clients == 0 then
    return
  end

  local dir_uri = vim.uri_from_fname(vim.fn.fnamemodify(filepath, ":p:h"))
  build_file_update_scheduled = true
  vim.defer_fn(function()
    build_file_update_scheduled = false
    for _, client in ipairs(vim.lsp.get_clients({ name = "jdtls" })) do
      client:notify("java/projectConfigurationsUpdate", {
        identifiers = { { uri = dir_uri } },
      })
    end
  end, 300)
end

--- Instala el puente entre `auto-save.nvim` (`noautocmd = true`) y JDTLS / Spring Boot LS,
--- además del aislamiento de `application*.yml` frente a `yamlls`.
local function setup_java_spring_bridges()
  if java_autosave_bridge_installed then
    return
  end
  java_autosave_bridge_installed = true

  local group = vim.api.nvim_create_augroup("JavaSpringAutoSaveAndYamlGuard", { clear = true })

  local build_filenames = {
    ["pom.xml"] = true,
    ["build.gradle"] = true,
    ["build.gradle.kts"] = true,
    ["settings.gradle"] = true,
    ["settings.gradle.kts"] = true,
  }

  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "AutoSaveWritePost",
    desc = "Notifica didSave a JDTLS y Spring Boot LS tras guardado automático silencioso",
    callback = function(ev)
      local buf = type(ev.data) == "table" and ev.data.saved_buffer or nil
      if not buf or not vim.api.nvim_buf_is_valid(buf) then
        return
      end

      local bufname = vim.api.nvim_buf_get_name(buf)
      local basename = vim.fn.fnamemodify(bufname, ":t")
      if build_filenames[basename] then
        schedule_jdtls_build_config_sync(bufname)
        return
      end

      local ft = vim.bo[buf].filetype
      if ft == "java" or ft == "yaml" or ft == "jproperties" then
        notify_java_spring_did_save(buf)
      end
    end,
  })

  -- En archivos `application*.yml` y `bootstrap*.yml` de proyectos Spring Boot, delegar
  -- la validación semántica exclusivamente a `spring-boot` LS evitando falsos errores de `yamlls`.
  vim.api.nvim_create_autocmd("LspAttach", {
    group = group,
    desc = "Evita colisión de yamlls sobre archivos application*.yml controlados por Spring Tools 4",
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data and args.data.client_id)
      if not client or client.name ~= "yamlls" then
        return
      end

      local buf = args.buf
      local fname = vim.api.nvim_buf_get_name(buf)
      local ok_util, sb_util = pcall(require, "spring_boot.util")
      if not ok_util or not sb_util.is_application_yml_file(fname) then
        return
      end

      local root = resolve_project_root(fname)
      if sb_util.has_spring_boot_dependency(root) then
        vim.schedule(function()
          if vim.api.nvim_buf_is_valid(buf) then
            pcall(vim.lsp.buf_detach_client, buf, client.id)
          end
        end)
      end
    end,
  })
end

--- Registra atajos contextuales para búfers Java al conectar JDTLS
local jdtls_keymaps_registered = false
local function register_java_buffer_keymaps()
  if jdtls_keymaps_registered then
    return
  end
  jdtls_keymaps_registered = true

  vim.api.nvim_create_autocmd("LspAttach", {
    group = vim.api.nvim_create_augroup("JavaSpringLspKeymaps", { clear = true }),
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data and args.data.client_id)
      if not client or client.name ~= "jdtls" then
        return
      end

      install_dap_dotenv_hook()
      local bufnr = args.buf
      local map = function(lhs, rhs, desc)
        vim.keymap.set("n", lhs, rhs, { silent = true, buffer = bufnr, desc = desc })
      end

      map("<leader>jO", function()
        require("jdtls").organize_imports()
      end, "Organizar Imports (JDTLS)")

      map("<leader>ju", function()
        require("jdtls").update_projects_config({ select_mode = "all" })
      end, "Actualizar configuración Maven/Gradle (Todos los módulos)")

      map("<leader>jb", function()
        require("jdtls").build_projects({ select_mode = "all", full_build = true })
      end, "Recompilar Workspace Completo (Lombok / MapStruct)")

      map("<leader>jt", function()
        install_dap_dotenv_hook()
        require("jdtls.dap").test_nearest_method()
      end, "Depurar método de test con JDTLS DAP (.env)")

      map("<leader>jT", function()
        install_dap_dotenv_hook()
        require("jdtls.dap").test_class()
      end, "Depurar clase de test con JDTLS DAP (.env)")
    end,
  })
end

--- ============================================================================
--- 5. Adaptador `neotest-java` Envuelto con Inyección `.env` (Normal + DAP)
--- ============================================================================

local neotest_launcher_patched = false

--- Parchea el `launcher` interno de `neotest-java` para que la JVM de JUnit lanzada
--- antes del `attach` de `nvim-dap` (`<leader>td`) herede también todas las variables `.env`.
local function ensure_neotest_java_dap_dotenv_launcher()
  if neotest_launcher_patched then
    return
  end

  local ok_launcher, launcher = pcall(require, "neotest-java.build_tool.launcher")
  if not ok_launcher or type(launcher) ~= "table" or type(launcher.new) ~= "function" then
    return
  end

  neotest_launcher_patched = true
  local dotenv_job_runner = {
    new = function(_, job_opts)
      return {
        start = function()
          local dotenv = load_project_dotenv(nil, nil, job_opts.cwd)
          local env_vars = vim.deepcopy(dotenv.vars)
          local jh = resolve_java_home(job_opts.cwd)
          if jh and not env_vars.JAVA_HOME then
            env_vars.JAVA_HOME = jh
          end

          vim.system(vim.list_extend({ job_opts.command }, job_opts.args), {
            cwd = job_opts.cwd,
            env = next(env_vars) ~= nil and env_vars or nil,
            stdout = job_opts.on_stdout,
            stderr = job_opts.on_stderr,
          }, function(obj)
            if job_opts.on_exit then
              job_opts.on_exit(nil, obj.code)
            end
          end)
        end,
      }
    end,
  }

  local custom_instance = launcher.new({ job_runner = dotenv_job_runner })
  launcher.launch_debug_test = custom_instance.launch_debug_test
end

--- Construye y envuelve el adaptador `neotest-java` inyectando `.env` y validando el JAR de JUnit
---@return table|nil
local function build_wrapped_neotest_java_adapter()
  ensure_neotest_java_dap_dotenv_launcher()

  local ok_nj, neotest_java = pcall(require, "neotest-java")
  if not ok_nj then
    return nil
  end

  local adapter = neotest_java({
    incremental_build = true,
  })

  if type(adapter) == "table" and type(adapter.build_spec) == "function" and not adapter._spring_dotenv_wrapped then
    local orig_build_spec = adapter.build_spec
    adapter._spring_dotenv_wrapped = true
    adapter.build_spec = function(run_args)
      if type(run_args) == "table" and run_args.strategy == "dap" then
        install_dap_dotenv_hook()
      end

      local ok_spec, spec_or_err = pcall(orig_build_spec, run_args)
      if not ok_spec then
        local msg = tostring(spec_or_err)
        if msg:find("Junit Platform Console Standalone jar not found", 1, true) then
          vim.notify(
            "Falta descargar el runner JUnit de neotest-java.\nEjecuta una sola vez: :NeotestJava setup",
            vim.log.levels.WARN,
            { title = "🧪 Neotest Java" }
          )
          return nil
        end
        error(spec_or_err)
      end

      if type(spec_or_err) == "table" then
        local workdir = spec_or_err.cwd or nil
        local dotenv = load_project_dotenv(nil, nil, workdir)
        local env_vars = vim.deepcopy(dotenv.vars)
        local jh = resolve_java_home(workdir)
        if jh and not env_vars.JAVA_HOME then
          env_vars.JAVA_HOME = jh
        end
        if next(env_vars) ~= nil then
          spec_or_err.env = vim.tbl_extend("keep", spec_or_err.env or {}, env_vars)
        end
      end

      return spec_or_err
    end
  end

  return adapter
end

return {
  -- ==========================================================================
  -- 1. Garantizar herramientas Java & Spring Boot en Mason (sin binarios huérfanos)
  -- ==========================================================================
  {
    "mason-org/mason.nvim",
    opts = function(_, opts)
      opts.ensure_installed = opts.ensure_installed or {}
      local pkgs = {
        "jdtls",
        "java-debug-adapter",
        "java-test",
        "vscode-spring-boot-tools",
      }
      for _, pkg in ipairs(pkgs) do
        if not vim.tbl_contains(opts.ensure_installed, pkg) then
          table.insert(opts.ensure_installed, pkg)
        end
      end
    end,
  },

  -- ==========================================================================
  -- 2. Gramáticas Treesitter para proyectos Java y Spring Boot
  -- ==========================================================================
  {
    "nvim-treesitter/nvim-treesitter",
    opts = {
      ensure_installed = {
        "java",
        "javadoc",
        "properties",
        "xml",
        "yaml",
      },
    },
  },

  -- ==========================================================================
  -- 3. Menú e Iconos en Which-Key para Java / Spring Boot (<leader>j)
  -- ==========================================================================
  {
    "folke/which-key.nvim",
    optional = true,
    opts = {
      spec = {
        { "<leader>j", group = "Java / Spring Boot", icon = "☕", mode = "n" },
        { "<leader>jr", desc = "Ejecutar Spring Boot (con .env)", icon = "▶️", mode = "n" },
        { "<leader>jp", desc = "Ejecutar Spring Boot con Perfil (.env)", icon = "🌱", mode = "n" },
        { "<leader>jd", desc = "Depurar Spring Boot (DAP + .env)", icon = "🐞", mode = "n" },
        { "<leader>js", desc = "Toggle Consola Spring Boot", icon = "🖥️", mode = "n" },
        { "<leader>jS", desc = "Detener Spring Boot", icon = "⏹️", mode = "n" },
        { "<leader>je", desc = "Inspeccionar variables .env activas", icon = "🔐", mode = "n" },
        { "<leader>jo", desc = "Abrir archivo .env del proyecto", icon = "📄", mode = "n" },
        { "<leader>jm", desc = "Tareas Maven / Gradle (con .env)", icon = "🔨", mode = "n" },
        { "<leader>jM", desc = "Buscar Endpoints REST (@/ STS4)", icon = "🌐", mode = "n" },
        { "<leader>jB", desc = "Buscar Spring Beans (@+ STS4)", icon = "🫘", mode = "n" },
        { "<leader>jA", desc = "Buscar Anotaciones Spring (@ STS4)", icon = "🏷️", mode = "n" },
        { "<leader>jI", desc = "Spring Initializr (Configurar Proyecto)", icon = "🌱", mode = "n" },
        { "<leader>jG", desc = "Spring Initializr (Generar Proyecto)", icon = "🏗️", mode = "n" },
        { "<leader>jn", desc = "Menú Nuevo Artefacto Java", icon = "✨", mode = "n" },
        { "<leader>jc", desc = "Nueva Clase Java", icon = "📄", mode = "n" },
        { "<leader>ji", desc = "Nueva Interfaz Java", icon = "🔌", mode = "n" },
        { "<leader>jR", desc = "Nuevo Record Java", icon = "📋", mode = "n" },
        { "<leader>jE", desc = "Nuevo Enum Java", icon = "🔢", mode = "n" },
      },
    },
  },

  -- ==========================================================================
  -- 4. Atajos Globales del Runner Spring Boot, Símbolos STS4 y Motor .env
  -- ==========================================================================
  {
    "folke/snacks.nvim",
    keys = {
      {
        "<leader>jr",
        function()
          run_spring_boot_with_dotenv()
        end,
        mode = "n",
        desc = "Ejecutar Spring Boot (con .env)",
      },
      {
        "<leader>jp",
        function()
          select_profile_and_run()
        end,
        mode = "n",
        desc = "Ejecutar Spring Boot con Perfil (.env)",
      },
      {
        "<leader>jd",
        function()
          debug_spring_boot_with_dotenv()
        end,
        mode = "n",
        desc = "Depurar Spring Boot (DAP + .env)",
      },
      {
        "<leader>js",
        function()
          toggle_spring_console()
        end,
        mode = { "n", "t" },
        desc = "Toggle Consola Spring Boot",
      },
      {
        "<leader>jS",
        function()
          if stop_existing_spring_terminal() then
            vim.notify("⏹️ Proceso de Spring Boot detenido", vim.log.levels.INFO, { title = "Spring Boot" })
          else
            vim.notify("No hay ningún proceso de Spring Boot en ejecución", vim.log.levels.INFO, {
              title = "Spring Boot",
            })
          end
        end,
        mode = "n",
        desc = "Detener Spring Boot",
      },
      {
        "<leader>je",
        function()
          inspect_project_dotenv()
        end,
        mode = "n",
        desc = "Inspeccionar variables .env activas",
      },
      {
        "<leader>jo",
        function()
          open_project_dotenv()
        end,
        mode = "n",
        desc = "Abrir archivo .env del proyecto",
      },
      {
        "<leader>jm",
        function()
          run_maven_gradle_task()
        end,
        mode = "n",
        desc = "Tareas Maven / Gradle (con .env)",
      },
      {
        "<leader>jM",
        function()
          query_spring_symbols("RequestMappings")
        end,
        mode = "n",
        desc = "Buscar Endpoints REST (@/ STS4)",
      },
      {
        "<leader>jB",
        function()
          query_spring_symbols("Beans")
        end,
        mode = "n",
        desc = "Buscar Spring Beans (@+ STS4)",
      },
      {
        "<leader>jA",
        function()
          query_spring_symbols("Annotations")
        end,
        mode = "n",
        desc = "Buscar Anotaciones Spring (@ STS4)",
      },
    },
  },

  -- ==========================================================================
  -- 5. Soporte Oficial Spring Boot Tools 4 (JavaHello/spring-boot.nvim)
  -- ==========================================================================
  {
    "JavaHello/spring-boot.nvim",
    ft = { "java", "yaml", "jproperties" },
    opts = function()
      setup_java_spring_bridges()
      local server_jh = resolve_server_java_home()

      ---@type bootls.Config
      return {
        -- Dejar `ls_path = nil` permite que `spring_boot.get_boot_ls()` resuelva limpiamente
        -- `$MASON/share/vscode-spring-boot-tools/language-server.jar` (evitando pasar un directorio a `java -jar`).
        ls_path = nil,
        java_cmd = server_jh and (server_jh .. "/bin/java") or nil,
        auto_enable = true,
        -- Iniciar STS4 únicamente en workspaces que declaren dependencias Spring Boot
        project_filter = function(root_dir)
          return require("spring_boot.util").has_spring_boot_dependency(root_dir)
        end,
      }
    end,
  },

  -- ==========================================================================
  -- 6. Configuración Avanzada del Language Server (mfussenegger/nvim-jdtls)
  -- ==========================================================================
  {
    "mfussenegger/nvim-jdtls",
    optional = true,
    opts = function(_, opts)
      install_dap_dotenv_hook()
      setup_java_spring_bridges()
      register_java_buffer_keymaps()

      local mason_path = vim.fn.stdpath("data") .. "/mason"
      local jdtls_bin = vim.fn.exepath("jdtls")
      if jdtls_bin == "" then
        jdtls_bin = mason_path .. "/bin/jdtls"
      end

      opts.cmd = opts.cmd or {}
      if #opts.cmd == 0 or opts.cmd[1] == "" then
        opts.cmd[1] = jdtls_bin
      end

      -- Raíz multi-módulo determinista y nombre de workspace `-data` sin colisiones entre carpetas `backend/`
      opts.root_dir = function(path)
        return vim.fs.root(path, JDTLS_ROOT_HIERARCHY)
      end
      opts.project_name = function(root_dir)
        if not root_dir or root_dir == "" then
          return nil
        end
        local norm = vim.fs.normalize(root_dir)
        return vim.fs.basename(norm) .. "-" .. vim.fn.sha256(norm):sub(1, 8)
      end

      -- Unificar `<leader>t*` en `neotest-java` evitando que `extras.lang.java` sobrescriba `<leader>tr`/`<leader>tt`
      opts.test = false
      opts.dap = { hotcodereplace = "auto", config_overrides = {} }

      local server_java_home = resolve_server_java_home()
      if server_java_home then
        append_flag_once(opts.cmd, "--java-executable=", server_java_home .. "/bin/java")
      end

      -- Optimización de memoria y GC para proyectos Spring Boot con Lombok / MapStruct
      append_flag_once(opts.cmd, "--jvm-arg=-Xmx", "4G")
      append_flag_once(opts.cmd, "--jvm-arg=-XX:+", "UseG1GC")
      append_flag_once(opts.cmd, "--jvm-arg=-Dsun.zip.disableMemoryMapping=", "true")

      local lombok_candidates = {
        mason_path .. "/share/jdtls/lombok.jar",
        mason_path .. "/packages/jdtls/lombok.jar",
      }
      for _, lombok_jar in ipairs(lombok_candidates) do
        if uv.fs_stat(lombok_jar) then
          append_flag_once(opts.cmd, "--jvm-arg=-javaagent:", lombok_jar)
          break
        end
      end

      local runtimes = discover_java_runtimes(resolve_active_env_java_home())
      local prefs_path = vim.fn.stdpath("config") .. "/jdtls/org.eclipse.jdt.core.prefs"
      local prefs_url = uv.fs_stat(prefs_path) and vim.uri_from_fname(prefs_path) or nil

      opts.settings = vim.tbl_deep_extend("force", opts.settings or {}, {
        java = {
          home = server_java_home,
          settings = {
            url = prefs_url,
          },
          autobuild = {
            enabled = true,
          },
          maxConcurrentBuilds = 4,
          eclipse = {
            downloadSources = true,
          },
          maven = {
            downloadSources = true,
          },
          configuration = {
            updateBuildConfiguration = "interactive",
            runtimes = #runtimes > 0 and runtimes or nil,
          },
          format = {
            enabled = true,
          },
          implementationsCodeLens = {
            enabled = true,
          },
          referencesCodeLens = {
            enabled = true,
          },
          references = {
            includeDecompiledSources = true,
          },
          signatureHelp = {
            enabled = true,
            description = {
              enabled = true,
            },
          },
          contentProvider = {
            preferred = "fernflower",
          },
          inlayHints = {
            parameterNames = {
              enabled = "all",
            },
          },
          compile = {
            nullAnalysis = {
              mode = "automatic",
            },
          },
          sources = {
            organizeImports = {
              starThreshold = 9999,
              staticStarThreshold = 9999,
            },
          },
          codeGeneration = {
            toString = {
              template = "${object.className}{${member.name()}=${member.value}, ${otherMembers}}",
            },
            hashCodeEquals = {
              useJava7Objects = true,
            },
            useBlocks = true,
          },
          completion = {
            guessMethodArguments = "insertBestGuessedArguments",
            favoriteStaticMembers = {
              "org.assertj.core.api.Assertions.*",
              "org.junit.jupiter.api.Assertions.*",
              "org.junit.jupiter.api.Assumptions.*",
              "org.mockito.Mockito.*",
              "org.mockito.ArgumentMatchers.*",
              "org.mockito.Answers.*",
              "org.springframework.test.web.servlet.request.MockMvcRequestBuilders.*",
              "org.springframework.test.web.servlet.result.MockMvcResultMatchers.*",
              "java.util.Objects.requireNonNull",
              "java.util.Objects.requireNonNullElse",
            },
            filteredTypes = {
              "com.sun.*",
              "io.micrometer.shaded.*",
              "java.awt.*",
              "jdk.*",
              "sun.*",
            },
            importOrder = {
              "java",
              "javax",
              "jakarta",
              "org",
              "com",
              "",
            },
          },
        },
      })

      local prev_jdtls_fn = opts.jdtls
      opts.jdtls = function(jdtls_config)
        if type(prev_jdtls_fn) == "function" then
          jdtls_config = prev_jdtls_fn(jdtls_config) or jdtls_config
        elseif type(prev_jdtls_fn) == "table" then
          jdtls_config = vim.tbl_deep_extend("force", jdtls_config, prev_jdtls_fn)
        end

        jdtls_config.init_options = jdtls_config.init_options or {}
        jdtls_config.init_options.bundles = build_clean_jdtls_bundles(jdtls_config.init_options.bundles, mason_path)

        local ok_jdtls, jdtls_mod = pcall(require, "jdtls")
        if ok_jdtls and jdtls_mod.extendedClientCapabilities then
          local ext_caps = vim.deepcopy(jdtls_mod.extendedClientCapabilities)
          ext_caps.resolveAdditionalTextEditsSupport = true
          jdtls_config.init_options.extendedClientCapabilities = ext_caps
        end

        -- Capacidades LSP optimizadas: soporte de refactor al renombrar archivos y sin watcher Lua sobre `target/`
        local caps = jdtls_config.capabilities or vim.lsp.protocol.make_client_capabilities()
        if not package.loaded["blink.cmp"] then
          caps = vim.tbl_deep_extend("force", caps, BLINK_STATIC_LSP_CAPS)
        end
        caps.workspace = caps.workspace or {}
        caps.workspace.fileOperations = vim.tbl_deep_extend("force", caps.workspace.fileOperations or {}, {
          didRename = true,
          willRename = true,
        })
        caps.workspace.didChangeWatchedFiles = caps.workspace.didChangeWatchedFiles or {}
        caps.workspace.didChangeWatchedFiles.dynamicRegistration = false
        jdtls_config.capabilities = caps

        return jdtls_config
      end

      return opts
    end,
  },

  -- ==========================================================================
  -- 7. Hook automático de .env + JMX en nvim-dap (para <leader>dc y sesiones directas)
  -- ==========================================================================
  {
    "mfussenegger/nvim-dap",
    optional = true,
    opts = function()
      install_dap_dotenv_hook()
    end,
  },

  -- ==========================================================================
  -- 8. Testing JUnit 5/6 & Spring Boot Test con Neotest + Inyección `.env`
  -- ==========================================================================
  {
    "nvim-neotest/neotest",
    optional = true,
    dependencies = {
      "rcasia/neotest-java",
    },
    opts = function(_, opts)
      opts.adapters = opts.adapters or {}
      opts.adapters["neotest-java"] = nil
      local wrapped = build_wrapped_neotest_java_adapter()
      if wrapped then
        table.insert(opts.adapters, wrapped)
      end
    end,
  },

  -- ==========================================================================
  -- 9. Scaffolding de Clases, Interfaces, Records y Enums (java-creator-nvim)
  -- ==========================================================================
  {
    "alessio-vivaldelli/java-creator-nvim",
    ft = "java",
    cmd = {
      "JavaNew",
      "JavaClass",
      "JavaInterface",
      "JavaEnum",
      "JavaRecord",
      "JavaAbstractClass",
    },
    keys = {
      { "<leader>jn", "<cmd>JavaNew<cr>", desc = "Menú Nuevo Artefacto Java" },
      { "<leader>jc", "<cmd>JavaClass<cr>", desc = "Nueva Clase Java" },
      { "<leader>ji", "<cmd>JavaInterface<cr>", desc = "Nueva Interfaz Java" },
      { "<leader>jR", "<cmd>JavaRecord<cr>", desc = "Nuevo Record Java" },
      { "<leader>jE", "<cmd>JavaEnum<cr>", desc = "Nuevo Enum Java" },
    },
    opts = function()
      local root = resolve_project_root()
      local has_backend_src = uv.fs_stat(root .. "/backend/src/main/java") ~= nil

      return {
        options = {
          java_version = 21,
          auto_open = true,
          use_notify = true,
          custom_src_path = has_backend_src and "backend/src/main/java" or nil,
          src_patterns = { "src/main/java", "src/test/java", "src" },
          project_markers = {
            "pom.xml",
            "build.gradle",
            "build.gradle.kts",
            "settings.gradle",
            "settings.gradle.kts",
            ".project",
          },
          notification_timeout = 3000,
        },
        keymaps = {
          java_new = "<leader>jn",
          java_class = "<leader>jc",
          java_interface = "<leader>ji",
          java_record = "<leader>jR",
          java_enum = "<leader>jE",
        },
        default_imports = {
          record = { "java.util.*" },
        },
      }
    end,
  },

  -- ==========================================================================
  -- 10. Cliente TUI de Spring Initializr (jkeresman01/spring-initializr.nvim)
  -- ==========================================================================
  {
    "jkeresman01/spring-initializr.nvim",
    cmd = {
      "SpringInitializr",
      "SpringGenerateProject",
      "SpringInitializrConfig",
      "SpringInitializrLog",
    },
    dependencies = {
      "nvim-lua/plenary.nvim",
      "MunifTanjim/nui.nvim",
      "nvim-telescope/telescope.nvim",
    },
    keys = {
      {
        "<leader>jI",
        "<cmd>SpringInitializr<cr>",
        mode = "n",
        desc = "Spring Initializr (Configurar Proyecto)",
      },
      {
        "<leader>jG",
        "<cmd>SpringGenerateProject<cr>",
        mode = "n",
        desc = "Spring Initializr (Generar Proyecto)",
      },
    },
    opts = {
      persist_state = true,
    },
  },

  -- ==========================================================================
  -- 11. Generación de Documentación Javadoc (<leader>cn) con Neogen
  -- ==========================================================================
  {
    "danymat/neogen",
    optional = true,
    opts = {
      languages = {
        java = {
          template = {
            annotation_convention = "javadoc",
          },
        },
      },
    },
  },
}
