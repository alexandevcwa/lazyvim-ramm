---@module "plugins.dbee"
--- ============================================================================
--- Suite Profesional de Administración de Bases de Datos (nvim-dbee + SQL IDE)
--- ============================================================================
--- Arquitectura diseñada conforme a la documentación oficial de:
---   • `kndndrj/nvim-dbee` (Backend Go + Frontend Lua sobre `nui.nvim`)
---   • `MattiasMTS/cmp-dbee` + `saghen/blink.compat` (Autocompletado de esquemas)
---   • `nvim-treesitter`, `conform.nvim` y `nvim-lint` (`sqlfluff`)
---
--- Pilares de diseño y mejores prácticas aplicadas:
---   1. Arranque 0 ms (100 % Lazy-Loaded):
---      - Cero carga de módulos o lecturas de disco durante el inicio de Neovim.
---      - Solo se inicializa al invocar `:Dbee`, cualquier atajo `<leader>D*`
---        o al editar un archivo SQL con autocompletado activo.
---   2. Gestión de Credenciales sin Secretos en Texto Plano (4 Fuentes):
---      - `FileSource` Global en `stdpath("state")/dbee/persistence.json` (XDG State,
---        preservando tus conexiones guardadas desde la UI frente a limpiezas de caché).
---      - `EnvSource` Oficial (`DBEE_CONNECTIONS`) con soporte de plantillas Go
---        nativas (`{{ env "VAR" }}` y `{{ exec "cmd" }}`).
---      - `FileSource` por Proyecto (`.dbee.json` o `.nvim/dbee.json`) para conexiones
---        declarativas del repositorio parametrizadas con `{{ env "..." }}`.
---      - `ProjectDotenvSource` (`ISource` dinámica con caché `mtime`): autodetecta
---        conexiones desde `.env` / `.env.local` para Rust (`sqlx`), Python
---        (`SQLAlchemy`/`FastAPI`), Node y Java/Spring Boot (`SPRING_DATASOURCE_URL`
---        `jdbc:*`), traduciendo automáticamente URIs y JDBC al formato DSN exacto
---        del driver Go subyacente (incluyendo `user:pass@tcp(host:port)/db` en MySQL
---        y `tds://...` sobre **TDS 5.0** para **SAP Sybase ASE 16**).
---   5. Soporte Nativo Compilado para **SAP Sybase ASE 16** (`sybase` / `ase` / `tds`):
---      - Inyecta los adaptadores Go `dbee_adapters/sybase.go` y `sybase_driver.go`
---        (`github.com/thda/tds v0.1.7`, Pure Go TDS 5.0 + RSA password encryption)
---        en un clon *staging* aislado (`stdpath("cache")/dbee/sybase-staging-*`),
---        preservando el hash `HEAD` (`:checkhealth dbee` en verde) y manteniendo
---        100 % limpio el repositorio de `lazy/nvim-dbee` para `:Lazy update`.
---   3. Espacio de Atajos `<leader>D` Libre de Colisiones:
---      - Respeta `<leader>d` (reservado para depuración `nvim-dap` en `dap.lua`).
---      - Evita `lazyvim.plugins.extras.lang.sql` para no instalar `vim-dadbod`
---        duplicado, integrando directamente Treesitter SQL, `cmp-dbee` y `sqlfluff`.
---   4. Integración con `auto-save.nvim`, `Lualine`, `Bufferline` y `Solarized Osaka`:
---      - Puente `AutoSaveWritePost` para refrescar el Drawer al autoguardar notas
---        ya persistidas en `*/dbee/notes/*`.
---      - Cápsula `O(1)` en Lualine (`🗄️ <Conexión>`) sin bloqueos ni subprocesos.
---
--- Atajos nativos internos de `nvim-dbee` (recordatorio rápido / `<leader>Dh`):
---   • Drawer : `<CR>` activar conexión / abrir nota │ `o` expandir/colapsar
---              `a` nueva conexión o nota │ `cw` editar/renombrar │ `dd` eliminar
---              `r` refrescar árbol │ `?` ayuda contextual del panel
---   • Editor : `BB` (Visual) ejecutar selección │ `BB` (Normal) ejecutar todo el scratchpad
---              `:w` persistir scratchpad temporal en disco
---   • Result : `L` / `H` página siguiente/anterior │ `yaj` / `yaJ` copiar fila/todo JSON
---              `yac` / `yaC` copiar fila/todo CSV │ `?` ayuda contextual
--- ============================================================================

local uv = vim.uv or vim.loop
local TITLE = "DBee"

--- Directorio local donde residen `sybase.go` y `sybase_driver.go` (0 I/O en startup)
local THIS_PLUGIN_DIR = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local SYBASE_ADAPTER_DIR = THIS_PLUGIN_DIR .. "/dbee_adapters"
local SYBASE_TDS_MOD_SPEC = "github.com/thda/tds@v0.1.7"

--- Filetypes SQL donde se habilitan autocompletado de esquemas, formateo y linting
local SQL_FILETYPES = { "sql", "mysql", "plsql" }

--- Nivel 1: marcadores de raíz de workspace / monorepo
local WORKSPACE_MARKERS = {
  ".dbee.json",
  "mvnw",
  "gradlew",
  "settings.gradle",
  "settings.gradle.kts",
  ".git",
}

--- Nivel 2: marcadores de módulo o proyecto individual
local PROJECT_MARKERS = {
  "Cargo.toml",
  "pyproject.toml",
  "package.json",
  "pom.xml",
  "build.gradle",
  "build.gradle.kts",
  "go.mod",
}

---Variables `.env` inspeccionadas en orden de prioridad para autodescubrir bases de datos
local DOTENV_DB_KEYS = {
  "DATABASE_URL",
  "SPRING_DATASOURCE_URL",
  "POSTGRES_URL",
  "POSTGRESQL_URL",
  "MYSQL_URL",
  "MARIADB_URL",
  "SQLITE_URL",
  "REDIS_URL",
  "MONGODB_URI",
  "MONGO_URL",
  "MSSQL_URL",
  "SYBASE_URL",
  "ASE_URL",
  "TDS_URL",
  "ORACLE_URL",
  "DUCKDB_URL",
  "REDSHIFT_URL",
  "READ_DATABASE_URL",
  "TEST_DATABASE_URL",
}

--- Caché en memoria por directorio y firma `mtime` para lecturas `.env` en O(1)
---@type table<string, { sig: string, vars: table<string, string>, files: string[] }>
local dotenv_cache = {}

--- Registro de archivos `.dbee.json` de proyecto ya montados en la sesión activa
---@type table<string, boolean>
local mounted_workspace_files = {}

-- ============================================================================
-- 1. Utilidades de Seguridad, Codificación RFC 3986 y Enmascaramiento
-- ============================================================================

--- Codifica caracteres especiales en credenciales para insertarlas de forma segura en URIs
---@param str string
---@return string
local function percent_encode(str)
  return (
    str:gsub("([^%w%-%.%_%~])", function(c)
      return string.format("%%%02X", string.byte(c))
    end)
  )
end

--- Decodifica secuencias `%XX` (útil al convertir URIs `mysql://` al DSN literal de Go)
---@param str string
---@return string
local function percent_decode(str)
  return (
    str:gsub("%%(%x%x)", function(hex)
      return string.char(tonumber(hex, 16))
    end)
  )
end

--- Enmascara contraseñas, tokens y secretos dentro de un DSN o URL antes de mostrarlo en UI
---@param url string
---@return string
local function mask_connection_url(url)
  if type(url) ~= "string" or url == "" then
    return ""
  end

  local masked = url
  -- 1. Esquema URI estándar: scheme://user:SECRET@host o scheme://:SECRET@host (Redis)
  masked = masked:gsub("([%w%+%-%.]+://[^:/@]*):(.+)@([^/@]+)", "%1:********@%3")
  -- 2. DSN Go MySQL: user:SECRET@tcp(host:port)/db (soporta `@` literales dentro de SECRET)
  masked = masked:gsub("^([^:/@]+):(.+)(@tcp%b())", "%1:********%3")
  -- 3. Databricks / Token DSN: token:SECRET@host
  masked = masked:gsub("^(token):(.+)@([^/@]+)", "%1:********@%3")
  -- 4. Parámetros de query o conexión (;password=..., ?password=..., &pwd=..., &token=...)
  masked = masked:gsub("([%?;&][pP][aA][sS][sS][wW]?[oO]?[rR]?[dD]?=)[^;&%s]+", "%1********")
  masked = masked:gsub("([%?;&][tT][oO][kK][eE][nN]=)[^;&%s]+", "%1********")
  masked = masked:gsub("([%?;&][aA][pP][iI]_?[kK][eE][yY]=)[^;&%s]+", "%1********")

  return masked
end

--- Abre una ventana flotante centrada en Markdown con bordes redondeados Solarized Osaka
---@param title string
---@param lines string[]
local function open_markdown_float(title, lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "markdown"

  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local max_line = 48
  for _, line in ipairs(lines) do
    max_line = math.max(max_line, vim.fn.strdisplaywidth(line) + 6)
  end

  local width = math.min(math.max(56, max_line), math.floor(vim.o.columns * 0.84))
  local height = math.min(math.max(10, #lines + 2), math.floor((vim.o.lines - vim.o.cmdheight) * 0.80))
  local row = math.max(1, math.floor((vim.o.lines - height) / 2) - 1)
  local col = math.max(0, math.floor((vim.o.columns - width) / 2))

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = row,
    col = col,
    style = "minimal",
    border = "rounded",
    title = " " .. title .. " ",
    title_pos = "center",
  })

  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].cursorline = true

  local close_float = function()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end

  vim.keymap.set("n", "q", close_float, { buffer = buf, silent = true, nowait = true })
  vim.keymap.set("n", "<Esc>", close_float, { buffer = buf, silent = true, nowait = true })
end

-- ============================================================================
-- 2. Descubrimiento de Raíz de Proyecto, Parser `.env` (Caché mtime) y Normalizador
-- ============================================================================

--- Resuelve el directorio raíz del proyecto activo o cae de forma segura a `cwd`
---@param start_path? string
---@return string
local function resolve_project_root(start_path)
  local candidate = start_path
  if not candidate or candidate == "" then
    local buf = vim.api.nvim_get_current_buf()
    if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buftype == "" then
      local bufname = vim.api.nvim_buf_get_name(buf)
      if bufname ~= "" then
        candidate = vim.fn.fnamemodify(bufname, ":p:h")
      end
    end
  end

  candidate = (candidate and candidate ~= "") and candidate or (uv.cwd() or vim.fn.getcwd())

  if type(vim.fs.root) == "function" then
    local root = vim.fs.root(candidate, { WORKSPACE_MARKERS, PROJECT_MARKERS })
    if root and root ~= "" then
      return root
    end
  end

  return uv.cwd() or candidate
end

--- Limpia comillas, escapes e interpolaciones `${VAR}` en un valor de archivo `.env`
---@param raw_val string
---@param current_vars table<string, string>
---@return string
local function parse_dotenv_value(raw_val, current_vars)
  local val = vim.trim(raw_val)
  if val == "" then
    return ""
  end

  local first = val:sub(1, 1)
  local last = val:sub(-1)

  if first == "'" and last == "'" and #val >= 2 then
    -- Comillas simples: valor literal sin expansión
    return val:sub(2, -2)
  elseif first == '"' and last == '"' and #val >= 2 then
    val = val:sub(2, -2)
    val = val:gsub('\\"', '"'):gsub("\\n", "\n"):gsub("\\t", "\t"):gsub("\\\\", "\\")
  else
    -- Sin comillas: recortar comentarios inline precedidos por espacio (` # ...`)
    val = val:gsub("%s+#.*$", "")
    val = vim.trim(val)
  end

  -- Interpolación básica `${VAR}` contra variables ya leídas del `.env` o entorno del proceso
  val = val:gsub("%${([%w_]+)}", function(var_name)
    return current_vars[var_name] or vim.env[var_name] or ""
  end)

  return val
end

--- Carga y cachea `.env` y `.env.local` del directorio indicado usando validación `mtime`
---@param root_dir? string
---@return { root: string, vars: table<string, string>, files: string[] }
local function load_project_dotenv(root_dir)
  local root = root_dir or resolve_project_root()
  local candidates = {
    vim.fs.joinpath(root, ".env"),
    vim.fs.joinpath(root, ".env.local"),
  }

  local sig_parts = {}
  local existing_files = {}
  for _, filepath in ipairs(candidates) do
    local stat = uv.fs_stat(filepath)
    if stat and stat.type == "file" then
      existing_files[#existing_files + 1] = filepath
      sig_parts[#sig_parts + 1] = string.format("%s:%d:%d:%d", filepath, stat.mtime.sec, stat.mtime.nsec or 0, stat.size)
    end
  end

  local sig = table.concat(sig_parts, "|")
  local cached = dotenv_cache[root]
  if cached and cached.sig == sig then
    return { root = root, vars = cached.vars, files = cached.files }
  end

  local vars = {}
  for _, filepath in ipairs(existing_files) do
    local ok, lines = pcall(vim.fn.readfile, filepath)
    if ok and type(lines) == "table" then
      for _, line in ipairs(lines) do
        local trimmed = vim.trim(line)
        if trimmed ~= "" and not trimmed:match("^#") then
          trimmed = trimmed:gsub("^export%s+", "")
          local key, raw_val = trimmed:match("^([%a_][%w_]*)%s*=%s*(.*)$")
          if key and raw_val then
            vars[key] = parse_dotenv_value(raw_val, vars)
          end
        end
      end
    end
  end

  dotenv_cache[root] = {
    sig = sig,
    vars = vars,
    files = existing_files,
  }

  return { root = root, vars = vars, files = existing_files }
end

--- Inyecta credenciales `user` / `pass` en una URL con esquema `scheme://host...` si no las incluye
---@param uri string
---@param user? string
---@param pass? string
---@return string
local function inject_uri_credentials(uri, user, pass)
  if not user or user == "" then
    return uri
  end
  local scheme, rest = uri:match("^([%w%+%-%.]+://)(.+)$")
  if not scheme or not rest then
    return uri
  end

  local authority = rest:match("^([^/%?]+)") or rest
  if authority:find("@", 1, true) then
    return uri
  end

  local userinfo = percent_encode(user)
  if pass and pass ~= "" then
    userinfo = userinfo .. ":" .. percent_encode(pass)
  end
  return scheme .. userinfo .. "@" .. rest
end

--- Convierte una URI `mysql://` o `mariadb://` al formato DSN `go-sql-driver/mysql` (`user:pass@tcp(host:port)/db`)
---@param uri string
---@param fallback_user? string
---@param fallback_pass? string
---@return string
local function convert_mysql_uri_to_go_dsn(uri, fallback_user, fallback_pass)
  local rest = uri:gsub("^mysql%+[%w_]+://", ""):gsub("^mariadb%+[%w_]+://", ""):gsub("^mysql://", ""):gsub("^mariadb://", "")

  local authority, path_and_query = rest:match("^([^/%?]+)(.*)$")
  if not authority then
    return rest
  end

  path_and_query = (path_and_query and path_and_query ~= "") and path_and_query or "/"
  if path_and_query:sub(1, 1) == "?" then
    path_and_query = "/" .. path_and_query
  end

  local userinfo_part, hostport = authority:match("^(.+)@([^@]+)$")
  if not hostport then
    hostport = authority
  end

  local user = fallback_user or ""
  local pass = fallback_pass or ""
  if userinfo_part and userinfo_part ~= "" then
    local u, p = userinfo_part:match("^([^:]*):(.*)$")
    if u then
      user = percent_decode(u)
      pass = percent_decode(p)
    else
      user = percent_decode(userinfo_part)
      pass = ""
    end
  end

  -- Añadir puerto por defecto 3306 si no se especificó (respetando IPv6 `[::1]:3306`)
  if not hostport:match(":%d+$") then
    hostport = hostport .. ":3306"
  end

  local auth_prefix = ""
  if user ~= "" then
    auth_prefix = (pass ~= "") and (user .. ":" .. pass .. "@") or (user .. "@")
  end

  return string.format("%stcp(%s)%s", auth_prefix, hostport, path_and_query)
end

--- Normaliza una URI `tds://`, `sybase://`, `ase://` o `sybase+pyodbc://` para SAP Sybase ASE 16
---@param raw_uri string
---@param fallback_user? string
---@param fallback_pass? string
---@return string
local function convert_sybase_uri_to_tds(raw_uri, fallback_user, fallback_pass)
  local rest = raw_uri
    :gsub("^[sS][yY][bB][aA][sS][eE]%+?[%w_]*://", "")
    :gsub("^[aA][sS][eE]%+?[%w_]*://", "")
    :gsub("^[tT][dD][sS]://", "")

  local authority, path_and_query = rest:match("^([^/%?]+)(.*)$")
  if not authority then
    return inject_uri_credentials("tds://" .. rest, fallback_user, fallback_pass)
  end

  local userinfo, hostport = authority:match("^(.+)@([^@]+)$")
  if not hostport then
    hostport = authority
  end
  if not hostport:match(":%d+$") then
    hostport = hostport .. ":5000"
  end

  local rebuilt_auth = userinfo and (userinfo .. "@" .. hostport) or hostport
  local path_part, query_part = (path_and_query or ""):match("^([^%?]*)%??(.*)$")
  path_part = path_part or ""
  if path_part == "" then
    path_part = "/"
  end

  local qmap = {}
  local qkeys = {}
  for pair in (query_part or ""):gmatch("[^&]+") do
    local k, v = pair:match("^([^=]+)=(.*)$")
    if k and v then
      qmap[k] = v
      qkeys[#qkeys + 1] = k
    end
  end

  local function ensure_param(k, default_v)
    if qmap[k] == nil then
      qmap[k] = default_v
      qkeys[#qkeys + 1] = k
    end
  end

  ensure_param("charset", "utf8")
  ensure_param("encryptPassword", "try")
  ensure_param("applicationName", "nvim-dbee")

  local qlist = {}
  for _, k in ipairs(qkeys) do
    qlist[#qlist + 1] = k .. "=" .. qmap[k]
  end

  local full = string.format("tds://%s%s?%s", rebuilt_auth, path_part, table.concat(qlist, "&"))
  return inject_uri_credentials(full, fallback_user, fallback_pass)
end

--- Convierte URLs JDBC de Sybase ASE 16 (`jdbc:sybase:Tds:...` jConnect y `jdbc:jtds:sybase://...`) a `tds://`
---@param jdbc_inner string Cadena sin el prefijo `jdbc:`
---@param fallback_user? string
---@param fallback_pass? string
---@return string|nil
local function convert_sybase_jdbc_to_tds(jdbc_inner, fallback_user, fallback_pass)
  local lower = jdbc_inner:lower()
  local rest
  local is_jtds = false

  if lower:match("^sybase:tds:") then
    rest = jdbc_inner:gsub("^[sS][yY][bB][aA][sS][eE]:[tT][dD][sS]:/?/?", "")
  elseif lower:match("^jtds:sybase://") then
    rest = jdbc_inner:gsub("^[jJ][tT][dD][sS]:[sS][yY][bB][aA][sS][eE]://", "")
    is_jtds = true
  else
    return nil
  end

  local sep_pattern = is_jtds and "^([^;]+);?(.*)$" or "^([^%?]+)%??(.*)$"
  local main_part, raw_params = rest:match(sep_pattern)
  if not main_part then
    return nil
  end

  local hostport, db_path = main_part:match("^([^/]+)(/.*)$")
  if not hostport then
    hostport = main_part
    db_path = ""
  end
  if not hostport:match(":%d+$") then
    hostport = hostport .. ":5000"
  end

  local dbname = db_path:gsub("^/", "")
  local user = fallback_user
  local pass = fallback_pass
  local charset = "utf8"
  local encrypt_pw = "try"
  local app_name = "nvim-dbee"
  local ssl_val = nil

  local param_iter = is_jtds and (raw_params or ""):gmatch("[^;]+") or (raw_params or ""):gmatch("[^&]+")
  for token in param_iter do
    local k, v = token:match("^([^=]+)=(.*)$")
    if k and v and v ~= "" then
      local kl = k:lower()
      if (kl == "servicename" or kl == "database_name" or kl == "databasename" or kl == "database") and dbname == "" then
        dbname = v
      elseif kl == "charset" then
        charset = v
      elseif kl == "encrypt_password" or kl == "encryptpassword" then
        local vl = v:lower()
        encrypt_pw = (vl == "true" or vl == "yes" or vl == "1") and "yes"
          or ((vl == "false" or vl == "no" or vl == "0") and "no" or "try")
      elseif kl == "enable_ssl" or kl == "ssl" then
        local vl = v:lower()
        if vl == "true" or vl == "on" or vl == "1" or vl == "require" then
          ssl_val = "on"
        end
      elseif kl == "applicationname" or kl == "appname" then
        app_name = v
      elseif (kl == "user" or kl == "username") and (not user or user == "") then
        user = v
      elseif kl == "password" and (not pass or pass == "") then
        pass = v
      end
    end
  end

  local qparts = {
    "applicationName=" .. app_name,
    "charset=" .. charset,
    "encryptPassword=" .. encrypt_pw,
  }
  if ssl_val then
    qparts[#qparts + 1] = "ssl=" .. ssl_val
  end

  local path_segment = (dbname ~= "") and ("/" .. dbname) or "/"
  local uri = string.format("tds://%s%s?%s", hostport, path_segment, table.concat(qparts, "&"))
  return inject_uri_credentials(uri, user, pass)
end

--- Resuelve rutas SQLite / DuckDB relativas respecto a la raíz del proyecto
---@param raw_path string
---@param base_dir string
---@return string
local function resolve_db_filepath(raw_path, base_dir)
  local clean = vim.trim(raw_path):gsub("%?.*$", "")
  if clean == "" or clean == ":memory:" or clean:match("^file::memory:") then
    return clean == "" and ":memory:" or clean
  end
  if clean:sub(1, 1) == "~" then
    return vim.fn.expand(clean)
  end
  if clean:sub(1, 1) == "/" or clean:match("^%a:[/\\]") then
    return clean
  end
  clean = clean:gsub("^%./", "")
  return vim.fs.joinpath(base_dir, clean)
end

--- Normaliza URLs de `.env` (estándar, SQLAlchemy, sqlx o JDBC Spring Boot) al tipo y DSN de `nvim-dbee`
---@param raw_url string
---@param fallback_user? string
---@param fallback_pass? string
---@param base_dir? string
---@return string|nil db_type, string|nil normalized_url
local function normalize_connection_url(raw_url, fallback_user, fallback_pass, base_dir)
  if type(raw_url) ~= "string" then
    return nil, nil
  end
  local url = vim.trim(raw_url)
  if url == "" then
    return nil, nil
  end
  local root = base_dir or resolve_project_root()

  -- 1. Formato Go MySQL DSN directo (`user:pass@tcp(127.0.0.1:3306)/dbname`)
  if url:match("^[^/]*@?tcp%([^%)]+%)/") then
    return "mysql", url
  end

  -- 2. URLs JDBC de Java / Spring Boot (`jdbc:...`)
  if url:lower():sub(1, 5) == "jdbc:" then
    local inner = url:sub(6)
    local lower_inner = inner:lower()

    if lower_inner:match("^postgresql://") or lower_inner:match("^postgres://") then
      local pg_uri = inner:gsub("^[pP][oO][sS][tT][gG][rR][eE][sS][qQ]?[lL]?://", "postgres://")
      return "postgres", inject_uri_credentials(pg_uri, fallback_user, fallback_pass)
    elseif lower_inner:match("^mysql://") or lower_inner:match("^mariadb://") then
      return "mysql", convert_mysql_uri_to_go_dsn(inner, fallback_user, fallback_pass)
    elseif lower_inner:match("^sqlite:") then
      local sqlite_path = inner:gsub("^[sS][qQ][lL][iI][tT][eE]:", "")
      return "sqlite", resolve_db_filepath(sqlite_path, root)
    elseif lower_inner:match("^sqlserver://") then
      -- JDBC MSSQL usa `;databaseName=foo;encrypt=false`: convertir `;` a query `?database=foo&...`
      local host_part, semi_params = inner:match("^([sS][qQ][lL][sS][eE][rR][vV][eE][rR]://[^;]+);?(.*)$")
      if host_part then
        local qparts = {}
        for token in (semi_params or ""):gmatch("[^;]+") do
          local k, v = token:match("^([^=]+)=(.*)$")
          if k and v then
            if k:lower() == "databasename" then
              k = "database"
            end
            qparts[#qparts + 1] = k .. "=" .. v
          end
        end
        local mssql_uri = host_part:gsub("^[sS][qQ][lL][sS][eE][rR][vV][eE][rR]://", "sqlserver://")
        if #qparts > 0 then
          mssql_uri = mssql_uri .. "?" .. table.concat(qparts, "&")
        end
        return "mssql", inject_uri_credentials(mssql_uri, fallback_user, fallback_pass)
      end
    elseif lower_inner:match("^oracle:thin:@") then
      local ora_target = inner:gsub("^[oO][rR][aA][cC][lL][eE]:[tT][hH][iI][nN]:@//?", "")
      ora_target = ora_target:gsub(":([%w_%.]+)$", "/%1") -- host:1521:SID -> host:1521/SID
      return "oracle", inject_uri_credentials("oracle://" .. ora_target, fallback_user, fallback_pass)
    elseif lower_inner:match("^sybase:tds:") or lower_inner:match("^jtds:sybase://") then
      local tds_uri = convert_sybase_jdbc_to_tds(inner, fallback_user, fallback_pass)
      if tds_uri then
        return "sybase", tds_uri
      end
    end
  end

  local lower = url:lower()

  -- 3. PostgreSQL (incluyendo dialectos Python SQLAlchemy `postgresql+asyncpg://`, `postgresql+psycopg://`)
  if lower:match("^postgres://") or lower:match("^postgresql://") or lower:match("^postgresql%+[%w_]+://") then
    local pg_uri = url:gsub("^[pP][oO][sS][tT][gG][rR][eE][sS][qQ]?[lL]?%+?[%w_]*://", "postgres://")
    return "postgres", inject_uri_credentials(pg_uri, fallback_user, fallback_pass)
  end

  -- 4. MySQL / MariaDB (incluyendo `mysql+pymysql://`, `mysql+aiomysql://`)
  if
    lower:match("^mysql://")
    or lower:match("^mariadb://")
    or lower:match("^mysql%+[%w_]+://")
    or lower:match("^mariadb%+[%w_]+://")
  then
    return "mysql", convert_mysql_uri_to_go_dsn(url, fallback_user, fallback_pass)
  end

  -- 5. SQLite (`sqlite:///abs/path`, `sqlite://rel/path`, `sqlite+aiosqlite:///...` o ruta `.db`/`.sqlite*`)
  if lower:match("^sqlite%+?[%w_]*:") then
    local after = url:gsub("^[sS][qQ][lL][iI][tT][eE]%+?[%w_]*:", "")
    if after:sub(1, 3) == "///" then
      -- `sqlite:////abs/path` (4 barras = absoluto en Unix) vs `sqlite:///rel/path` o `sqlite:///./rel`
      local tail = after:sub(4)
      if after:sub(1, 4) == "////" then
        return "sqlite", "/" .. after:sub(5):gsub("%?.*$", "")
      elseif tail:sub(1, 2) == "./" or not uv.fs_stat("/" .. tail:gsub("%?.*$", "")) then
        return "sqlite", resolve_db_filepath(tail, root)
      else
        return "sqlite", "/" .. tail:gsub("%?.*$", "")
      end
    elseif after:sub(1, 2) == "//" then
      return "sqlite", resolve_db_filepath(after:sub(3), root)
    end
    return "sqlite", resolve_db_filepath(after, root)
  elseif lower:match("%.sqlite3?$") or lower:match("%.db$") then
    return "sqlite", resolve_db_filepath(url, root)
  end

  -- 6. DuckDB
  if lower:match("^duckdb:") or lower:match("%.duckdb$") then
    local dpath = url:gsub("^[dD][uU][cC][kK][dD][bB]:/?/?", "")
    return "duck", (dpath == "" or dpath == ":memory:") and "" or resolve_db_filepath(dpath, root)
  end

  -- 7. Redis / Valkey, MongoDB, SQL Server, Oracle y Redshift
  if lower:match("^rediss?://") then
    return "redis", url
  elseif lower:match("^mongodb%+?s?r?v?://") then
    return "mongodb", url
  elseif lower:match("^sqlserver://") or lower:match("^mssql%+?[%w_]*://") then
    local mssql_uri = url:gsub("^[mM][sS][sS][qQ][lL]%+?[%w_]*://", "sqlserver://")
    return "mssql", inject_uri_credentials(mssql_uri, fallback_user, fallback_pass)
  elseif lower:match("^oracle%+?[%w_]*://") then
    local ora_uri = url:gsub("^[oO][rR][aA][cC][lL][eE]%+?[%w_]*://", "oracle://")
    return "oracle", inject_uri_credentials(ora_uri, fallback_user, fallback_pass)
  elseif lower:match("^redshift://") then
    return "redshift", inject_uri_credentials(url, fallback_user, fallback_pass)
  elseif
    lower:match("^tds://")
    or lower:match("^sybase%+?[%w_]*://")
    or lower:match("^ase%+?[%w_]*://")
  then
    return "sybase", convert_sybase_uri_to_tds(url, fallback_user, fallback_pass)
  end

  return nil, nil
end

--- Descubre todas las conexiones válidas declaradas en `.env` / `.env.local` del proyecto activo
---@param root_dir? string
---@return { id: string, name: string, type: string, url: string, source_var: string }[]
local function discover_dotenv_connections(root_dir)
  local dotenv = load_project_dotenv(root_dir)
  local vars = dotenv.vars
  if vim.tbl_isempty(vars) then
    return {}
  end

  local project_name = vim.fn.fnamemodify(dotenv.root, ":t")
  local root_hash = vim.fn.sha256(dotenv.root):sub(1, 8)

  local spring_user = vars.SPRING_DATASOURCE_USERNAME or vars.DB_USERNAME or vars.DB_USER or vars.POSTGRES_USER
  local spring_pass = vars.SPRING_DATASOURCE_PASSWORD or vars.DB_PASSWORD or vars.DB_PASS or vars.POSTGRES_PASSWORD

  local seen = {}
  local results = {}

  for _, key in ipairs(DOTENV_DB_KEYS) do
    local raw = vars[key]
    if raw and raw ~= "" then
      local fb_user = (key == "SPRING_DATASOURCE_URL") and spring_user
        or (vars.SYBASE_USER or vars.DB_USER or vars.DB_USERNAME)
      local fb_pass = (key == "SPRING_DATASOURCE_URL") and spring_pass
        or (vars.SYBASE_PASSWORD or vars.SYBASE_PASS or vars.DB_PASS or vars.DB_PASSWORD)
      local db_type, norm_url = normalize_connection_url(raw, fb_user, fb_pass, dotenv.root)

      if db_type and norm_url then
        local dedup_key = db_type .. "::" .. norm_url
        if not seen[dedup_key] then
          seen[dedup_key] = true
          local tag = (key == "SPRING_DATASOURCE_URL") and "Spring .env" or ".env"
          results[#results + 1] = {
            id = string.format("dotenv_%s_%s", root_hash, key:lower()),
            name = string.format("[%s] %s (%s • %s)", tag, project_name, db_type, key),
            type = db_type,
            url = norm_url,
            source_var = key,
          }
        end
      end
    end
  end

  -- Fallback: si el `.env` define DB_HOST + DB_NAME (patrón Docker Compose / Laravel / Django / Sybase) sin *_URL
  if #results == 0 then
    local host = vars.DB_HOST or vars.SYBASE_HOST or vars.POSTGRES_HOST or vars.MYSQL_HOST
    local dbname = vars.DB_DATABASE or vars.DB_NAME or vars.SYBASE_DB or vars.POSTGRES_DB or vars.MYSQL_DATABASE
    if host and dbname and host ~= "" and dbname ~= "" then
      local raw_engine = (
        vars.DB_CONNECTION
        or (vars.SYBASE_DB and "sybase")
        or (vars.SYBASE_HOST and "sybase")
        or (vars.POSTGRES_DB and "postgres")
        or (vars.MYSQL_DATABASE and "mysql")
        or "postgres"
      ):lower()
      local user = vars.DB_USERNAME or vars.DB_USER or vars.SYBASE_USER or vars.POSTGRES_USER or vars.MYSQL_USER or ""
      local pass = vars.DB_PASSWORD
        or vars.DB_PASS
        or vars.SYBASE_PASSWORD
        or vars.SYBASE_PASS
        or vars.POSTGRES_PASSWORD
        or vars.MYSQL_PASSWORD
        or ""

      if raw_engine:find("sybase", 1, true) or raw_engine == "ase" or raw_engine == "tds" then
        local port = vars.DB_PORT or vars.SYBASE_PORT or "5000"
        local tds_uri = convert_sybase_uri_to_tds(string.format("tds://%s:%s/%s", host, port, dbname), user, pass)
        results[#results + 1] = {
          id = string.format("dotenv_%s_composed_sybase", root_hash),
          name = string.format("[.env] %s (sybase • %s)", project_name, dbname),
          type = "sybase",
          url = tds_uri,
          source_var = "SYBASE_HOST/DB_NAME",
        }
      elseif raw_engine:find("mysql", 1, true) or raw_engine:find("maria", 1, true) then
        local port = vars.DB_PORT or vars.MYSQL_PORT or "3306"
        local dsn = convert_mysql_uri_to_go_dsn(string.format("mysql://%s:%s/%s", host, port, dbname), user, pass)
        results[#results + 1] = {
          id = string.format("dotenv_%s_composed_mysql", root_hash),
          name = string.format("[.env] %s (mysql • %s)", project_name, dbname),
          type = "mysql",
          url = dsn,
          source_var = "DB_HOST/DB_NAME",
        }
      else
        local port = vars.DB_PORT or vars.POSTGRES_PORT or "5432"
        local ssl = vars.DB_SSLMODE or "disable"
        local uri = inject_uri_credentials(
          string.format("postgres://%s:%s/%s?sslmode=%s", host, port, dbname, ssl),
          user,
          pass
        )
        results[#results + 1] = {
          id = string.format("dotenv_%s_composed_pg", root_hash),
          name = string.format("[.env] %s (postgres • %s)", project_name, dbname),
          type = "postgres",
          url = uri,
          source_var = "DB_HOST/DB_NAME",
        }
      end
    end
  end

  return results
end

-- ============================================================================
-- 3. Construcción de Fuentes Oficiales + Fuente Personalizada `ISource`
-- ============================================================================

--- Fuente personalizada de solo lectura conforme a la interfaz `ISource` de `dbee.sources`
local ProjectDotenvSource = {}
ProjectDotenvSource.__index = ProjectDotenvSource

---@return table
function ProjectDotenvSource:new()
  return setmetatable({}, self)
end

---@return string
function ProjectDotenvSource:name()
  return "Proyecto (.env)"
end

---@return { id: string, name: string, type: string, url: string }[]
function ProjectDotenvSource:load()
  local discovered = discover_dotenv_connections()
  local conns = {}
  for _, item in ipairs(discovered) do
    conns[#conns + 1] = {
      id = item.id,
      name = item.name,
      type = item.type,
      url = item.url,
    }
  end
  return conns
end

--- Garantiza que el archivo global `persistence.json` exista en `stdpath("state")` (XDG State)
---@return string
local function ensure_global_persistence_file()
  local state_dir = vim.fs.joinpath(vim.fn.stdpath("state"), "dbee")
  pcall(vim.fn.mkdir, state_dir, "p")
  local filepath = vim.fs.joinpath(state_dir, "persistence.json")
  if not uv.fs_stat(filepath) then
    pcall(vim.fn.writefile, { "[]" }, filepath)
  end
  return filepath
end

--- Localiza archivos `.dbee.json` o `.nvim/dbee.json` existentes en el proyecto actual
---@param root_dir? string
---@return string[]
local function find_workspace_dbee_files(root_dir)
  local root = root_dir or resolve_project_root()
  local candidates = {
    vim.fs.joinpath(root, ".dbee.json"),
    vim.fs.joinpath(root, ".nvim", "dbee.json"),
  }
  local found = {}
  for _, path in ipairs(candidates) do
    local stat = uv.fs_stat(path)
    if stat and stat.type == "file" then
      found[#found + 1] = path
    end
  end
  return found
end

--- Construye la lista ordenada de fuentes de conexión para `require("dbee").setup()`
---@return table[]
local function build_dbee_sources()
  local sources_mod = require("dbee.sources")
  local persistence_file = ensure_global_persistence_file()

  local list = {
    -- 1. Persistencia editable desde la UI (`a`, `cw`, `dd` en el Drawer) en XDG State
    sources_mod.FileSource:new(persistence_file),
    -- 2. Variable de entorno JSON oficial (`export DBEE_CONNECTIONS='[...]'`)
    sources_mod.EnvSource:new("DBEE_CONNECTIONS"),
    -- 3. Autodescubrimiento sin secretos hardcodeados desde `.env` / `.env.local` del proyecto
    ProjectDotenvSource:new(),
  }

  -- 4. Archivos declarativos del repositorio (`.dbee.json` / `.nvim/dbee.json` con `{{ env "..." }}`)
  for _, ws_file in ipairs(find_workspace_dbee_files()) do
    mounted_workspace_files[ws_file] = true
    list[#list + 1] = sources_mod.FileSource:new(ws_file)
  end

  return list
end

-- ============================================================================
-- 4. Acciones Interactivas, Ejecución Contextual, Exportación e Inspector
-- ============================================================================

--- Comprueba de forma segura y en O(1) si `nvim-dbee` ya fue cargado y tiene su UI abierta
---@return boolean
local function is_dbee_open()
  if not package.loaded["dbee"] then
    return false
  end
  local ok, dbee = pcall(require, "dbee")
  if ok and type(dbee.is_open) == "function" then
    local ok_open, open_state = pcall(dbee.is_open)
    return ok_open and open_state == true
  end
  return false
end

--- Obtiene la conexión activa actual si `nvim-dbee` y su core ya están inicializados
---@return { id?: string, name?: string, type?: string }|nil
local function get_active_connection_fast()
  if not package.loaded["dbee"] then
    return nil
  end
  local ok, dbee = pcall(require, "dbee")
  if not ok or not dbee.api or not dbee.api.core then
    return nil
  end
  local core = dbee.api.core
  if type(core.is_loaded) == "function" then
    local ok_loaded, loaded = pcall(core.is_loaded)
    if not ok_loaded or not loaded then
      return nil
    end
  end
  local fn = core.get_current_connection
  if type(fn) ~= "function" then
    return nil
  end
  local ok_conn, conn = pcall(fn)
  if ok_conn and type(conn) == "table" and conn.name and conn.name ~= "" then
    return conn
  end
  return nil
end

-- ============================================================================
-- 4b. Compilador Staging en Go para SAP Sybase ASE 16 (`thda/tds` TDS 5.0)
-- ============================================================================

--- Verifica si el binario instalado de `dbee` incluye el driver `github.com/thda/tds`
---@return boolean supported, string detail
local function check_sybase_binary_support()
  local ok_inst, dbee_install = pcall(require, "dbee.install")
  if not ok_inst or type(dbee_install.bin) ~= "function" then
    return false, "Módulo dbee.install aún no disponible (ejecuta :Lazy sync)"
  end
  local bin_path = dbee_install.bin()
  if vim.fn.executable(bin_path) ~= 1 then
    return false, "Binario no instalado aún en " .. bin_path
  end
  if vim.fn.executable("go") ~= 1 then
    return false, "Binario presente (Go no disponible en PATH para inspeccionar módulos)"
  end

  local res = vim.system({ "go", "version", "-m", bin_path }, { text = true }):wait()
  if res.code == 0 and type(res.stdout) == "string" and res.stdout:find("github.com/thda/tds", 1, true) then
    local ver = res.stdout:match("github%.com/thda/tds%s+([^\n%s]+)") or "integrado"
    return true, string.format("Activo (`github.com/thda/tds %s` • TDS 5.0 Pure Go)", ver)
  end
  return false, "Binario upstream sin adaptador Sybase (ejecuta `:DbeeInstallSybase`)"
end

--- Compila `nvim-dbee` en un clon Git *staging* temporal inyectando `sybase.go` y `sybase_driver.go`.
--- Preserva `vcs.revision` para `:checkhealth dbee` y deja intacto `lazy/nvim-dbee` para `:Lazy update`.
---@param opts? { sync?: boolean, cgo?: boolean }
local function install_dbee_with_sybase(opts)
  opts = opts or {}
  local sybase_go = vim.fs.joinpath(SYBASE_ADAPTER_DIR, "sybase.go")
  local sybase_drv_go = vim.fs.joinpath(SYBASE_ADAPTER_DIR, "sybase_driver.go")

  if vim.fn.executable("go") ~= 1 or vim.fn.executable("git") ~= 1 or not uv.fs_stat(sybase_go) then
    vim.notify(
      "Go o Git no detectados; usando instalador precompilado estándar de nvim-dbee (sin Sybase ASE 16)",
      vim.log.levels.WARN,
      { title = TITLE }
    )
    require("dbee").install()
    return
  end

  local dbee_install = require("dbee.install")
  local go_src = dbee_install.source_path()
  local plugin_repo = vim.fn.fnamemodify(go_src, ":h")
  local install_dir = dbee_install.dir()
  local install_bin = dbee_install.bin()
  local tmp_bin = install_bin .. ".sybase.tmp"

  vim.fn.mkdir(install_dir, "p")
  local cache_base = vim.fs.joinpath(vim.fn.stdpath("cache"), "dbee")
  vim.fn.mkdir(cache_base, "p")
  local staging_repo = vim.fs.joinpath(
    cache_base,
    string.format("sybase-staging-%d-%d", vim.fn.getpid(), uv.hrtime())
  )
  local staging_dbee = vim.fs.joinpath(staging_repo, "dbee")

  local function cleanup()
    pcall(vim.fn.delete, staging_repo, "rf")
    pcall(vim.fn.delete, tmp_bin)
  end

  local build_env = nil
  if opts.cgo then
    build_env = { CGO_ENABLED = "1" }
  end

  local function finalize_binary()
    pcall(uv.fs_chmod, tmp_bin, 493) -- 0755 octal
    local ok_ren, ren_err = uv.fs_rename(tmp_bin, install_bin)
    if not ok_ren then
      cleanup()
      error("No se pudo mover el binario compilado a " .. install_bin .. ": " .. tostring(ren_err))
    end
    cleanup()
  end

  local function inject_adapter_sources()
    local dst_adapters = vim.fs.joinpath(staging_dbee, "adapters")
    assert(uv.fs_copyfile(sybase_go, vim.fs.joinpath(dst_adapters, "sybase.go")))
    assert(uv.fs_copyfile(sybase_drv_go, vim.fs.joinpath(dst_adapters, "sybase_driver.go")))

    -- Declarar `github.com/thda/tds v0.1.7` + hashes verificados en go.mod / go.sum de staging
    -- para permitir compilación 100 % offline desde la caché local de Go sin consultar proxy.golang.org
    local gomod_path = vim.fs.joinpath(staging_dbee, "go.mod")
    local gosum_path = vim.fs.joinpath(staging_dbee, "go.sum")
    vim.fn.writefile({ "", "require github.com/thda/tds v0.1.7" }, gomod_path, "a")
    vim.fn.writefile({
      "github.com/mattn/go-runewidth v0.0.4/go.mod h1:LwmH8dsx7+W8Uxz3IHJYH5QSwggIsqBzpuz5H//U1FU=",
      "github.com/thda/tds v0.1.7 h1:s29kbnJK0agL3ps85A/sb9XS2uxgKF5UJ6AZjbyqXX4=",
      "github.com/thda/tds v0.1.7/go.mod h1:isLIF1oZdXfkqVMJM8RyNrsjlHPlTKnPlnsBs7ngZcM=",
      "github.com/xo/tblfmt v0.0.0-20190609041254-28c54ec42ce8/go.mod h1:3U5kKQdIhwACye7ml3acccHmjGExY9WmUGU7rnDWgv0=",
      "golang.org/x/crypto v0.0.0-20190701094942-4def268fd1a4/go.mod h1:yigFU9vqHzYiE8UmvKecakEJjdnWj3jj499lnFckfCI=",
      "golang.org/x/sys v0.0.0-20190801041406-cbf593c0f2f3/go.mod h1:h1NjWce9XRLGQEsW7wpKNCjG9DtNlClVuFLEZdDNbEs=",
      "golang.org/x/tools v0.0.0-20190802003818-e9bb7d36c060/go.mod h1:jcCCGcm9btYwXyDqrUWc6MKQKKGJCWEQ3AfLSRIbEuI=",
    }, gosum_path, "a")
  end

  -- Modo síncrono: usado por el hook `build` de `lazy.nvim` para que `:Lazy sync` espere el resultado real
  if opts.sync then
    local r1 = vim.system({ "git", "clone", "--quiet", "--no-hardlinks", plugin_repo, staging_repo }, { text = true }):wait()
    if r1.code ~= 0 then
      cleanup()
      error("[dbee-sybase] Error al clonar staging repo: " .. (r1.stderr or ""))
    end

    local ok_cp, cp_err = pcall(inject_adapter_sources)
    if not ok_cp then
      cleanup()
      error("[dbee-sybase] Error al inyectar sybase.go: " .. tostring(cp_err))
    end

    -- Intentar compilación rápida desde caché local primero; si faltan módulos, ejecutar `go get` y reintentar
    local r_build = vim.system({ "go", "build", "-C", staging_dbee, "-o", tmp_bin }, { text = true, env = build_env }):wait()
    if r_build.code ~= 0 then
      local r_get = vim.system({ "go", "get", "-C", staging_dbee, SYBASE_TDS_MOD_SPEC }, { text = true }):wait()
      if r_get.code ~= 0 then
        cleanup()
        error("[dbee-sybase] Error en go get thda/tds: " .. (r_get.stderr or r_build.stderr or ""))
      end
      r_build = vim.system({ "go", "build", "-C", staging_dbee, "-o", tmp_bin }, { text = true, env = build_env }):wait()
      if r_build.code ~= 0 then
        cleanup()
        error("[dbee-sybase] Error en go build: " .. (r_build.stderr or ""))
      end
    end

    finalize_binary()
    return
  end

  -- Modo asíncrono no bloqueante: usado desde comandos interactivos `:DbeeInstallSybase`, `:DbeeInstallGo`, `:DbeeInstallCgo`
  vim.notify(
    "Compilando backend Go de nvim-dbee con soporte nativo SAP Sybase ASE 16 (TDS 5.0)...",
    vim.log.levels.INFO,
    { title = TITLE }
  )

  vim.system({ "git", "clone", "--quiet", "--no-hardlinks", plugin_repo, staging_repo }, { text = true }, function(r1)
    if r1.code ~= 0 then
      vim.schedule(function()
        cleanup()
        vim.notify("Falló git clone de staging: " .. (r1.stderr or ""), vim.log.levels.ERROR, { title = TITLE })
      end)
      return
    end

    local ok_cp, cp_err = pcall(inject_adapter_sources)
    if not ok_cp then
      vim.schedule(function()
        cleanup()
        vim.notify("Falló copia de adaptador Sybase: " .. tostring(cp_err), vim.log.levels.ERROR, { title = TITLE })
      end)
      return
    end

    local function finish_async_build(res_build)
      vim.schedule(function()
        if res_build.code ~= 0 then
          cleanup()
          vim.notify("Falló go build de dbee: " .. (res_build.stderr or ""), vim.log.levels.ERROR, { title = TITLE })
          return
        end
        local ok_fin, fin_err = pcall(finalize_binary)
        if not ok_fin then
          vim.notify(tostring(fin_err), vim.log.levels.ERROR, { title = TITLE })
          return
        end
        vim.notify(
          "✅ Binario nvim-dbee compilado con soporte SAP Sybase ASE 16 (`sybase` / `ase` / `tds`)",
          vim.log.levels.INFO,
          { title = TITLE }
        )
      end)
    end

    vim.system({ "go", "build", "-C", staging_dbee, "-o", tmp_bin }, { text = true, env = build_env }, function(r_fast)
      if r_fast.code == 0 then
        finish_async_build(r_fast)
        return
      end
      vim.system({ "go", "get", "-C", staging_dbee, SYBASE_TDS_MOD_SPEC }, { text = true }, function(r_get)
        if r_get.code ~= 0 then
          vim.schedule(function()
            cleanup()
            vim.notify("Falló go get thda/tds: " .. (r_get.stderr or r_fast.stderr or ""), vim.log.levels.ERROR, { title = TITLE })
          end)
          return
        end
        vim.system({ "go", "build", "-C", staging_dbee, "-o", tmp_bin }, { text = true, env = build_env }, finish_async_build)
      end)
    end)
  end)
end

--- Ejecuta la selección visual activa o el búfer SQL actual contra la conexión activa de DBee
local function execute_sql_context()
  local mode = vim.fn.mode()
  local is_visual = mode:find("[vV\22]") ~= nil
  local query = ""

  if is_visual then
    local pos_v = vim.fn.getpos("v")
    local pos_cur = vim.fn.getpos(".")
    local lines = vim.fn.getregion(pos_v, pos_cur, { type = mode })
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
    query = table.concat(lines, "\n")
  else
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    query = table.concat(lines, "\n")
  end

  query = vim.trim(query)
  if query == "" then
    vim.notify("No hay ninguna sentencia SQL para ejecutar en la selección o búfer actual", vim.log.levels.WARN, {
      title = TITLE,
    })
    return
  end

  local dbee = require("dbee")
  if not is_dbee_open() then
    dbee.open()
  end

  local active = get_active_connection_fast()
  if not active then
    vim.notify(
      "Selecciona primero una conexión activa en el Drawer de DBee pulsando <Enter>",
      vim.log.levels.WARN,
      { title = TITLE }
    )
    return
  end

  local ok_exec, err = pcall(dbee.execute, query)
  if not ok_exec then
    vim.notify("Error al ejecutar consulta en DBee: " .. tostring(err), vim.log.levels.ERROR, { title = TITLE })
  end
end

--- Menú interactivo (`vim.ui.select`) para exportar el último resultado de `nvim-dbee`
local function export_results_interactive()
  local dbee = require("dbee")

  ---@type { label: string, format: string, output: string, ext?: string }[]
  local choices = {
    { label = "📋  Portapapeles │ Copiar resultado como JSON", format = "json", output = "yank" },
    { label = "📋  Portapapeles │ Copiar resultado como CSV", format = "csv", output = "yank" },
    { label = "📋  Portapapeles │ Copiar resultado como Tabla ASCII", format = "table", output = "yank" },
    { label = "📄  Nuevo Búfer  │ Abrir resultado como JSON", format = "json", output = "buffer" },
    { label = "📄  Nuevo Búfer  │ Abrir resultado como CSV", format = "csv", output = "buffer" },
    { label = "📄  Nuevo Búfer  │ Abrir resultado como Tabla ASCII", format = "table", output = "buffer" },
    { label = "💾  Archivo      │ Guardar resultado en archivo .json...", format = "json", output = "file", ext = "json" },
    { label = "💾  Archivo      │ Guardar resultado en archivo .csv...", format = "csv", output = "file", ext = "csv" },
    { label = "💾  Archivo      │ Guardar resultado en archivo .txt (Tabla)...", format = "table", output = "file", ext = "txt" },
  }

  vim.ui.select(choices, {
    prompt = "🗄️  Exportar Resultados de DBee:",
    format_item = function(item)
      return item.label
    end,
  }, function(choice)
    if not choice then
      return
    end

    local store_opts = {}
    if choice.output == "file" then
      local default_path = vim.fs.joinpath(
        resolve_project_root(),
        string.format("dbee_export_%s.%s", os.date("%Y%m%d_%H%M%S"), choice.ext)
      )
      local target_path = vim.fn.input("Guardar exportación en: ", default_path, "file")
      if vim.trim(target_path) == "" then
        return
      end
      store_opts.extra_arg = target_path
    elseif choice.output == "yank" then
      store_opts.extra_arg = "+"
    end

    local ok, err = pcall(dbee.store, choice.format, choice.output, store_opts)
    if not ok then
      vim.notify(
        "No fue posible exportar (verifica que exista un resultado activo): " .. tostring(err),
        vim.log.levels.WARN,
        { title = TITLE }
      )
      return
    end

    if choice.output == "yank" then
      vim.notify(
        string.format("Resultado copiado al portapapeles en formato %s", choice.format:upper()),
        vim.log.levels.INFO,
        { title = TITLE }
      )
    elseif choice.output == "file" then
      vim.notify("Resultado guardado en: " .. store_opts.extra_arg, vim.log.levels.INFO, { title = TITLE })
    end
  end)
end

--- Recarga las fuentes dinámicas (`.env` y `.dbee.json` nuevos) y refresca el Drawer de DBee
local function reload_dbee_sources()
  -- Invalidar caché mtime de `.env` para forzar relectura inmediata
  dotenv_cache = {}

  local dbee = require("dbee")
  local sources_mod = require("dbee.sources")
  local core = dbee.api and dbee.api.core
  local ui = dbee.api and dbee.api.ui

  -- Si se creó un `.dbee.json` nuevo durante la sesión, montarlo en caliente
  for _, ws_file in ipairs(find_workspace_dbee_files()) do
    if not mounted_workspace_files[ws_file] then
      mounted_workspace_files[ws_file] = true
      if core and type(core.add_source) == "function" then
        pcall(core.add_source, sources_mod.FileSource:new(ws_file))
      end
    end
  end

  local reload_fn = core and (core.source_reload or core.reload_source)
  if core and type(reload_fn) == "function" then
    if type(core.is_loaded) ~= "function" or core.is_loaded() then
      pcall(reload_fn, "Proyecto (.env)")
      pcall(reload_fn, "DBEE_CONNECTIONS")
      for ws_file, _ in pairs(mounted_workspace_files) do
        pcall(reload_fn, ws_file)
      end
    end
  end

  if ui and type(ui.drawer_refresh) == "function" then
    if type(ui.is_loaded) ~= "function" or ui.is_loaded() then
      pcall(ui.drawer_refresh)
    end
  end

  local count = #discover_dotenv_connections()
  vim.notify(
    string.format("Fuentes DBee recargadas (%d conexión(es) detectada(s) en .env)", count),
    vim.log.levels.INFO,
    { title = TITLE }
  )
end

--- Abre o crea un archivo `.dbee.json` en la raíz del proyecto con plantillas Go `{{ env "..." }}`
local function open_or_create_workspace_dbee_json()
  local root = resolve_project_root()
  local target = vim.fs.joinpath(root, ".dbee.json")
  local exists = uv.fs_stat(target) ~= nil

  vim.cmd("edit " .. vim.fn.fnameescape(target))

  if not exists and vim.api.nvim_buf_line_count(0) <= 1 and vim.api.nvim_get_current_line() == "" then
    local template = {
      "[",
      "  {",
      '    "id": "local_postgres",',
      '    "name": "PostgreSQL Local (Template Seguro)",',
      '    "type": "postgres",',
      '    "url": "postgres://{{ env \\"DB_USER\\" }}:{{ env \\"DB_PASSWORD\\" }}@localhost:5432/{{ env \\"DB_NAME\\" }}?sslmode=disable"',
      "  },",
      "  {",
      '    "id": "local_mysql",',
      '    "name": "MySQL Local (DSN Go TCP)",',
      '    "type": "mysql",',
      '    "url": "{{ env \\"DB_USER\\" }}:{{ env \\"DB_PASSWORD\\" }}@tcp(127.0.0.1:3306)/{{ env \\"DB_NAME\\" }}?parseTime=true"',
      "  },",
      "  {",
      '    "id": "local_sybase_ase16",',
      '    "name": "SAP Sybase ASE 16 (TDS 5.0 Nativo)",',
      '    "type": "sybase",',
      '    "url": "tds://{{ env \\"SYBASE_USER\\" }}:{{ env \\"SYBASE_PASSWORD\\" }}@localhost:5000/{{ env \\"SYBASE_DB\\" }}?charset=utf8&encryptPassword=try"',
      "  },",
      "  {",
      '    "id": "local_sqlite",',
      '    "name": "SQLite Proyecto",',
      '    "type": "sqlite",',
      '    "url": "' .. vim.fs.joinpath(root, "dev.sqlite3"):gsub("\\", "/") .. '"',
      "  }",
      "]",
    }
    vim.api.nvim_buf_set_lines(0, 0, -1, false, template)
    vim.bo[0].filetype = "json"
    vim.notify(
      "Plantilla .dbee.json generada con helpers seguros {{ env \"...\" }}. Guárdala (:w) y pulsa <leader>Dr.",
      vim.log.levels.INFO,
      { title = TITLE }
    )
  end
end

--- Abre una ventana flotante inspeccionando todas las fuentes y conexiones (con secretos ocultos)
local function inspect_dbee_connections()
  local root = resolve_project_root()
  local dotenv = load_project_dotenv(root)
  local discovered = discover_dotenv_connections(root)
  local ws_files = find_workspace_dbee_files(root)
  local persistence_file = vim.fs.joinpath(vim.fn.stdpath("state"), "dbee", "persistence.json")
  local active = get_active_connection_fast()

  local sybase_ok, sybase_detail = check_sybase_binary_support()

  local lines = {
    "# 🗄️ Estado de Fuentes y Conexiones (`nvim-dbee`)",
    "",
    string.format("- **Raíz del proyecto**: `%s`", root),
    string.format(
      "- **Conexión activa en sesión**: %s",
      active and string.format("`%s` (`%s`)", active.name, active.type or "db") or "_Ninguna seleccionada (abre `<leader>DD` y pulsa `<CR>`)_"
    ),
    string.format(
      "- **Adaptador SAP Sybase ASE 16**: %s %s",
      sybase_ok and "✅" or "⚠️",
      sybase_detail
    ),
    string.format("- **Persistencia global (XDG State)**: `%s`", persistence_file),
    string.format(
      "- **Variable `DBEE_CONNECTIONS`**: %s",
      (vim.env.DBEE_CONNECTIONS and vim.env.DBEE_CONNECTIONS ~= "") and "Definida en entorno" or "_No definida_"
    ),
    "",
    "---",
    "",
    string.format("## 🔐 Conexiones Autodetectadas desde `.env` (%d)", #discovered),
  }

  if #dotenv.files > 0 then
    local rels = {}
    for _, f in ipairs(dotenv.files) do
      rels[#rels + 1] = "`" .. vim.fn.fnamemodify(f, ":t") .. "`"
    end
    lines[#lines + 1] = "Archivos leídos: " .. table.concat(rels, ", ")
    lines[#lines + 1] = ""
  end

  if #discovered == 0 then
    lines[#lines + 1] = "_No se encontraron variables `DATABASE_URL`, `SPRING_DATASOURCE_URL`, `REDIS_URL`, etc._"
  else
    for _, conn in ipairs(discovered) do
      lines[#lines + 1] = string.format("- **%s** (`%s`)", conn.name, conn.type)
      lines[#lines + 1] = string.format("  - DSN normalizado: `%s`", mask_connection_url(conn.url))
    end
  end

  lines[#lines + 1] = ""
  lines[#lines + 1] = "## 📁 Archivos `.dbee.json` del Proyecto"
  if #ws_files == 0 then
    lines[#lines + 1] = "_Ninguno en este directorio (usa `<leader>Dn` para generar una plantilla segura con `{{ env }}`)._"
  else
    for _, wf in ipairs(ws_files) do
      lines[#lines + 1] = "- `" .. wf .. "`"
    end
  end

  lines[#lines + 1] = ""
  lines[#lines + 1] = "> Pulsa `q` o `<Esc>` para cerrar este inspector."

  open_markdown_float("🗄️ Inspector DBee (Credenciales Enmascaradas)", lines)
end

--- Muestra una guía rápida flotante con los atajos globales `<leader>D` y nativos de cada panel
local function show_dbee_cheatsheet()
  local lines = {
    "# 🗄️ Guía Rápida de `nvim-dbee`",
    "",
    "## Atajos Globales (`<leader>D`)",
    "- `<leader>DD` / `<leader>Dt` : Alternar interfaz completa de DBee",
    "- `<leader>Do` / `<leader>Dc` : Abrir / Cerrar interfaz de DBee",
    "- `<leader>De` (Normal/Visual): Ejecutar selección SQL o archivo `.sql` actual",
    "- `<leader>Ds`                : Exportar resultados (JSON / CSV / Tabla -> Portapapeles, Búfer o Archivo)",
    "- `<leader>Di`                : Inspeccionar conexiones detectadas (`.env` / `.dbee.json` con secretos ocultos)",
    "- `<leader>Dn`                : Crear/abrir `.dbee.json` en el proyecto con plantillas seguras `{{ env }}`",
    "- `<leader>Dr`                : Recargar fuentes dinámicas (`.env` / `.dbee.json`) y refrescar Drawer",
    "- `<leader>Dh`                : Mostrar esta guía rápida",
    "",
    "## Panel Izquierdo (`Drawer` — Árbol de Conexiones, Esquemas y Notas)",
    "- `<CR>` (Enter) : Activar conexión / Abrir scratchpad / Ejecutar helper de tabla / Expandir nodo",
    "- `o`            : Expandir o colapsar nodo del árbol",
    "- `a`            : Añadir nueva conexión manual o crear nuevo scratchpad",
    "- `cw`           : Editar conexión existente o renombrar scratchpad",
    "- `dd`           : Eliminar conexión o scratchpad",
    "- `r`            : Refrescar manualmente el árbol",
    "- `?`            : Ver popup de atajos nativos del panel activo",
    "",
    "## Panel Superior Derecho (`Editor` — Scratchpads SQL con `blink.cmp`)",
    "- `BB` (Visual)  : Ejecutar **únicamente** el bloque SQL seleccionado (práctica recomendada)",
    "- `BB` (Normal)  : Ejecutar **todo** el contenido del scratchpad actual",
    "- `:w`           : Persistir en disco un scratchpad temporal (una vez guardado, `auto-save` lo mantiene al día)",
    "",
    "## Panel Inferior Derecho (`Result` — Tabla Paginada de Resultados)",
    "- `L` / `H`      : Ir a la página siguiente / página anterior de resultados",
    "- `yaj` / `yaJ`  : Copiar fila actual / todas las filas seleccionadas como **JSON**",
    "- `yac` / `yaC`  : Copiar fila actual / todas las filas seleccionadas como **CSV**",
    "",
    "## Plantillas Seguras Go y Soporte SAP Sybase ASE 16 (TDS 5.0)",
    '- PostgreSQL          : `"postgres://{{ env \\"DB_USER\\" }}:{{ env \\"DB_PASS\\" }}@localhost:5432/app"`',
    '- SAP Sybase ASE 16   : `"tds://{{ env \\"SYBASE_USER\\" }}:{{ env \\"SYBASE_PASS\\" }}@host:5000/dbname?charset=utf8&encryptPassword=try"` (`type = "sybase"`)',
    '- Spring Boot Sybase  : Autodetecta `SPRING_DATASOURCE_URL=jdbc:sybase:Tds:host:5000/dbname` en `.env`',
    '- Gestores de secretos: `"postgres://admin:{{ exec \\"pass show prod/db\\" }}@db.internal:5432/app"`',
    "- Recompilar binario  : `:DbeeInstallSybase` (compila en staging preservando `:checkhealth dbee`)",
    "",
    "> Pulsa `q` o `<Esc>` para cerrar esta guía.",
  }

  open_markdown_float("🗄️ Guía de Atajos y Mejores Prácticas DBee", lines)
end

-- ============================================================================
-- 5. Detección Condicional de `.sqlfluff` para Linting Sin Ruido
-- ============================================================================

--- Verifica si el proyecto define configuración explícita de `sqlfluff`
---@param start_dir? string
---@return boolean
local function has_sqlfluff_config(start_dir)
  if not start_dir or start_dir == "" then
    return false
  end

  if
    vim.fs.find({ ".sqlfluff", "setup.cfg", "tox.ini", "pep8.ini" }, {
      path = start_dir,
      upward = true,
    })[1]
  then
    -- Si es `.sqlfluff` directo, activar inmediatamente
    if vim.fs.find({ ".sqlfluff" }, { path = start_dir, upward = true })[1] then
      return true
    end
  end

  local pyproject = vim.fs.find({ "pyproject.toml" }, { path = start_dir, upward = true })[1]
  if pyproject then
    local ok, lines = pcall(vim.fn.readfile, pyproject)
    if ok and type(lines) == "table" then
      for _, line in ipairs(lines) do
        if line:match("^%s*%[tool%.sqlfluff") then
          return true
        end
      end
    end
  end

  return false
end

-- ============================================================================
-- 6. Especificaciones Lazy.nvim del Ecosistema de Bases de Datos
-- ============================================================================

return {
  -- 1. Núcleo `kndndrj/nvim-dbee` (Backend Go + UI interactiva sobre `nui.nvim`)
  {
    "kndndrj/nvim-dbee",
    dependencies = {
      "MunifTanjim/nui.nvim",
    },
    cmd = {
      "Dbee",
      "DbeeCheatsheet",
      "DbeeInstallSybase",
      "DbeeInstallGo",
      "DbeeInstallCgo",
      "DbeeReloadSources",
    },
    build = function()
      -- Compila el backend Go en staging aislado inyectando soporte nativo SAP Sybase ASE 16 (TDS 5.0)
      install_dbee_with_sybase({ sync = true })
    end,
    keys = {
      {
        "<leader>DD",
        function()
          require("dbee").toggle()
        end,
        desc = "Alternar Interfaz DBee",
      },
      {
        "<leader>Dt",
        function()
          require("dbee").toggle()
        end,
        desc = "Alternar Interfaz DBee",
      },
      {
        "<leader>Do",
        function()
          require("dbee").open()
        end,
        desc = "Abrir Interfaz DBee",
      },
      {
        "<leader>Dc",
        function()
          require("dbee").close()
        end,
        desc = "Cerrar Interfaz DBee",
      },
      {
        "<leader>De",
        execute_sql_context,
        mode = { "n", "x" },
        desc = "Ejecutar SQL (Selección o Búfer) en DBee",
      },
      {
        "<leader>Ds",
        export_results_interactive,
        desc = "Exportar Resultados (JSON / CSV / Tabla)",
      },
      {
        "<leader>Di",
        inspect_dbee_connections,
        desc = "Inspeccionar Conexiones (.env / .dbee.json)",
      },
      {
        "<leader>Dn",
        open_or_create_workspace_dbee_json,
        desc = "Abrir/Crear .dbee.json Seguro del Proyecto",
      },
      {
        "<leader>Dr",
        reload_dbee_sources,
        desc = "Recargar Fuentes (.env / .dbee.json)",
      },
      {
        "<leader>Dh",
        show_dbee_cheatsheet,
        desc = "Guía Rápida de Atajos DBee",
      },
    },
    config = function()
      local dbee = require("dbee")
      dbee.setup({
        sources = build_dbee_sources(),
        float_options = {
          border = "rounded",
        },
      })

      -- Comandos administrativos de utilidad y compilación con adaptador SAP Sybase ASE 16
      vim.api.nvim_create_user_command("DbeeCheatsheet", show_dbee_cheatsheet, {
        desc = "Mostrar guía flotante de atajos y plantillas seguras de nvim-dbee",
      })
      vim.api.nvim_create_user_command("DbeeReloadSources", reload_dbee_sources, {
        desc = "Recargar conexiones dinámicas (.env y .dbee.json) en nvim-dbee",
      })
      vim.api.nvim_create_user_command("DbeeInstallSybase", function()
        install_dbee_with_sybase({ sync = false })
      end, {
        desc = "Compilar el binario de nvim-dbee con soporte nativo SAP Sybase ASE 16 (thda/tds TDS 5.0)",
      })
      vim.api.nvim_create_user_command("DbeeInstallGo", function()
        install_dbee_with_sybase({ sync = false })
      end, {
        desc = "Compilar el binario backend de nvim-dbee (+ Sybase ASE 16) usando Go local",
      })
      vim.api.nvim_create_user_command("DbeeInstallCgo", function()
        install_dbee_with_sybase({ sync = false, cgo = true })
      end, {
        desc = "Compilar el binario backend de nvim-dbee (+ Sybase ASE 16 y CGO habilitado)",
      })

      -- Puente con `auto-save.nvim` (`noautocmd = true`): si se autoguarda una nota ya
      -- persistida en `*/dbee/notes/*` o un `.env`/`.dbee.json`, mantener sincronizado DBee.
      local group = vim.api.nvim_create_augroup("CustomDbeeAutoSaveSync", { clear = true })
      vim.api.nvim_create_autocmd("User", {
        group = group,
        pattern = "AutoSaveWritePost",
        callback = function(ev)
          local saved_buf = ev.data and ev.data.saved_buffer
          if not saved_buf or not vim.api.nvim_buf_is_valid(saved_buf) then
            return
          end
          local bufname = vim.api.nvim_buf_get_name(saved_buf):gsub("\\", "/")
          if bufname:find("/dbee/notes/", 1, true) then
            local ui = dbee.api and dbee.api.ui
            if ui and type(ui.drawer_refresh) == "function" and (type(ui.is_loaded) ~= "function" or ui.is_loaded()) then
              vim.schedule(function()
                pcall(ui.drawer_refresh)
              end)
            end
          elseif bufname:match("/%.env[^/]*$") or bufname:match("/%.?dbee%.json$") then
            dotenv_cache = {}
          end
        end,
      })
    end,
  },

  -- 2. Autocompletado SQL consciente del esquema activo (`cmp-dbee` + `blink.compat` -> `blink.cmp`)
  {
    "saghen/blink.cmp",
    optional = true,
    dependencies = {
      {
        "saghen/blink.compat",
        lazy = true,
        opts = {},
      },
      {
        "MattiasMTS/cmp-dbee",
        dependencies = { "kndndrj/nvim-dbee" },
        ft = SQL_FILETYPES,
        opts = {},
      },
    },
    opts = function(_, opts)
      opts.sources = opts.sources or {}
      opts.sources.providers = opts.sources.providers or {}
      opts.sources.providers["cmp-dbee"] = vim.tbl_deep_extend("force", {
        name = "cmp-dbee",
        module = "blink.compat.source",
        score_offset = 15,
        enabled = function()
          return vim.tbl_contains(SQL_FILETYPES, vim.bo.filetype)
        end,
      }, opts.sources.providers["cmp-dbee"] or {})

      opts.sources.per_filetype = opts.sources.per_filetype or {}
      for _, ft in ipairs(SQL_FILETYPES) do
        local current = opts.sources.per_filetype[ft]
        if type(current) == "table" then
          if not vim.tbl_contains(current, "cmp-dbee") then
            table.insert(current, 1, "cmp-dbee")
          end
          if current.inherit_defaults == nil then
            current.inherit_defaults = true
          end
        else
          opts.sources.per_filetype[ft] = {
            inherit_defaults = true,
            "cmp-dbee",
          }
        end
      end
    end,
  },

  -- 3. Gramática Treesitter SQL para resaltado semántico en `.sql` y scratchpads de DBee
  {
    "nvim-treesitter/nvim-treesitter",
    optional = true,
    opts = function(_, opts)
      opts.ensure_installed = opts.ensure_installed or {}
      if type(opts.ensure_installed) == "table" and not vim.tbl_contains(opts.ensure_installed, "sql") then
        table.insert(opts.ensure_installed, "sql")
      end
    end,
  },

  -- 4. Instalación automática de `sqlfluff` vía Mason para formateo y linting SQL
  {
    "mason-org/mason.nvim",
    optional = true,
    opts = function(_, opts)
      opts.ensure_installed = opts.ensure_installed or {}
      if not vim.tbl_contains(opts.ensure_installed, "sqlfluff") then
        table.insert(opts.ensure_installed, "sqlfluff")
      end
    end,
  },

  -- 5. Formateo SQL bajo demanda (`<leader>cf`) con `sqlfluff` en Conform
  {
    "stevearc/conform.nvim",
    optional = true,
    opts = function(_, opts)
      opts.formatters_by_ft = opts.formatters_by_ft or {}
      for _, ft in ipairs(SQL_FILETYPES) do
        opts.formatters_by_ft[ft] = opts.formatters_by_ft[ft] or { "sqlfluff" }
      end
    end,
  },

  -- 6. Linting SQL condicional (solo cuando el proyecto declara `.sqlfluff` o `[tool.sqlfluff]`)
  {
    "mfussenegger/nvim-lint",
    optional = true,
    opts = function(_, opts)
      opts.linters_by_ft = opts.linters_by_ft or {}
      for _, ft in ipairs(SQL_FILETYPES) do
        opts.linters_by_ft[ft] = opts.linters_by_ft[ft] or { "sqlfluff" }
      end

      opts.linters = opts.linters or {}
      local base_sqlfluff = opts.linters.sqlfluff or {}
      opts.linters.sqlfluff = vim.tbl_deep_extend("force", base_sqlfluff, {
        condition = function(ctx)
          return has_sqlfluff_config(ctx and ctx.dirname)
        end,
      })
    end,
  },

  -- 7. Grupo `<leader>D` en Which-Key (sin colisionar con `<leader>d` de DAP)
  {
    "folke/which-key.nvim",
    optional = true,
    opts = {
      spec = {
        { "<leader>D", group = "Bases de Datos (DBee)", icon = "🗄️", mode = { "n", "x" } },
      },
    },
  },

  -- 8. Encabezado lateral en Bufferline cuando el Drawer de DBee está abierto
  {
    "akinsho/bufferline.nvim",
    optional = true,
    opts = function(_, opts)
      opts.options = opts.options or {}
      opts.options.offsets = opts.options.offsets or {}
      table.insert(opts.options.offsets, {
        filetype = "dbee",
        text = "🗄️  Bases de Datos (DBee)",
        highlight = "Directory",
        text_align = "left",
      })
    end,
  },

  -- 9. Indicador O(1) no bloqueante en Lualine cuando la UI de DBee está abierta o hay conexión SQL activa
  {
    "nvim-lualine/lualine.nvim",
    optional = true,
    opts = function(_, opts)
      opts.sections = opts.sections or {}
      opts.sections.lualine_x = opts.sections.lualine_x or {}

      table.insert(opts.sections.lualine_x, 1, {
        function()
          local conn = get_active_connection_fast()
          if conn and conn.name then
            -- Compactar etiqueta para no ensanchar excesivamente la barra de estado
            local short = conn.name:gsub("^%[[^%]]+%]%s*", "")
            if #short > 26 then
              short = short:sub(1, 23) .. "..."
            end
            return "🗄️ " .. short
          end
          return "🗄️ DBee"
        end,
        cond = function()
          if not package.loaded["dbee"] then
            return false
          end
          if is_dbee_open() then
            return true
          end
          return vim.tbl_contains(SQL_FILETYPES, vim.bo.filetype) and get_active_connection_fast() ~= nil
        end,
        color = { fg = "#2aa198", gui = "bold" }, -- Tono cyan Solarized Osaka
      })
    end,
  },
}
