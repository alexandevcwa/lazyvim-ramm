---@module "dbee_custom.dotenv"
--- Descubrimiento de raíz de proyecto, parser `.env` con caché `mtime` y
--- normalización de URLs para PostgreSQL y Oracle (incluyendo JDBC Spring Boot).

local uv = vim.uv or vim.loop

local M = {}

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

--- Variables `.env` inspeccionadas en orden de prioridad
local DOTENV_DB_KEYS = {
  "DATABASE_URL",
  "SPRING_DATASOURCE_URL",
  "POSTGRES_URL",
  "POSTGRESQL_URL",
  "ORACLE_URL",
  "READ_DATABASE_URL",
  "TEST_DATABASE_URL",
}

--- Caché en memoria por directorio y firma `mtime`
---@type table<string, { sig: string, vars: table<string, string>, files: string[] }>
local dotenv_cache = {}

--- Invalida la caché de lectura de archivos `.env`
function M.clear_cache()
  dotenv_cache = {}
end

--- Codifica caracteres especiales en credenciales para insertarlas en URIs (RFC 3986)
---@param str string
---@return string
local function percent_encode(str)
  return (
    str:gsub("([^%w%-%.%_%~])", function(c)
      return string.format("%%%02X", string.byte(c))
    end)
  )
end

--- Enmascara contraseñas, tokens y secretos dentro de una URL antes de mostrarla en UI
---@param url string
---@return string
function M.mask_url(url)
  if type(url) ~= "string" or url == "" then
    return ""
  end

  local masked = url
  masked = masked:gsub("([%w%+%-%.]+://[^:/@]*):(.+)@([^/@]+)", "%1:********@%3")
  masked = masked:gsub("([%?;&][pP][aA][sS][sS][wW]?[oO]?[rR]?[dD]?=)[^;&%s]+", "%1********")
  masked = masked:gsub("([%?;&][tT][oO][kK][eE][nN]=)[^;&%s]+", "%1********")
  masked = masked:gsub("([%?;&][aA][pP][iI]_?[kK][eE][yY]=)[^;&%s]+", "%1********")
  return masked
end

--- Resuelve el directorio raíz del proyecto activo o cae de forma segura a `cwd`
---@param start_path? string
---@return string
function M.resolve_project_root(start_path)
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

--- Limpia comillas, escapes e interpolaciones `${VAR}` en un valor `.env`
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
    return val:sub(2, -2)
  elseif first == '"' and last == '"' and #val >= 2 then
    val = val:sub(2, -2)
    val = val:gsub('\\"', '"'):gsub("\\n", "\n"):gsub("\\t", "\t"):gsub("\\\\", "\\")
  else
    val = vim.trim(val:gsub("%s+#.*$", ""))
  end

  return (val:gsub("%${([%w_]+)}", function(var_name)
    return current_vars[var_name] or vim.env[var_name] or ""
  end))
end

--- Carga y cachea `.env` y `.env.local` del directorio indicado usando firma `mtime`
---@param root_dir? string
---@return { root: string, vars: table<string, string>, files: string[] }
function M.load_dotenv(root_dir)
  local root = root_dir or M.resolve_project_root()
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

--- Inyecta credenciales `user` / `pass` en una URI `scheme://host...` si no las incluye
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

--- Normaliza URLs de `.env` para PostgreSQL y Oracle (estándar, SQLAlchemy o JDBC Spring Boot)
---@param raw_url string
---@param fallback_user? string
---@param fallback_pass? string
---@return string|nil db_type, string|nil normalized_url
function M.normalize_url(raw_url, fallback_user, fallback_pass)
  if type(raw_url) ~= "string" then
    return nil, nil
  end
  local url = vim.trim(raw_url)
  if url == "" then
    return nil, nil
  end

  -- 1. URLs JDBC de Java / Spring Boot (`jdbc:postgresql://` o `jdbc:oracle:thin:@`)
  if url:lower():sub(1, 5) == "jdbc:" then
    local inner = url:sub(6)
    local lower_inner = inner:lower()

    if lower_inner:match("^postgresql://") or lower_inner:match("^postgres://") then
      local pg_uri = inner:gsub("^[pP][oO][sS][tT][gG][rR][eE][sS][qQ]?[lL]?://", "postgres://")
      return "postgres", inject_uri_credentials(pg_uri, fallback_user, fallback_pass)
    elseif lower_inner:match("^oracle:thin:@") then
      local ora_target = inner:gsub("^[oO][rR][aA][cC][lL][eE]:[tT][hH][iI][nN]:@/?/?", "")
      ora_target = ora_target:gsub(":([%w_%.]+)$", "/%1") -- host:1521:SID -> host:1521/SID
      return "oracle", inject_uri_credentials("oracle://" .. ora_target, fallback_user, fallback_pass)
    end
  end

  local lower = url:lower()

  -- 2. PostgreSQL (incluyendo dialectos SQLAlchemy `postgresql+asyncpg://`, `postgresql+psycopg://`)
  if lower:match("^postgres://") or lower:match("^postgresql://") or lower:match("^postgresql%+[%w_]+://") then
    local pg_uri = url:gsub("^[pP][oO][sS][tT][gG][rR][eE][sS][qQ]?[lL]?%+?[%w_]*://", "postgres://")
    return "postgres", inject_uri_credentials(pg_uri, fallback_user, fallback_pass)
  end

  -- 3. Oracle (incluyendo dialectos SQLAlchemy `oracle+oracledb://`, `oracle+cx_oracle://`)
  if lower:match("^oracle%+?[%w_]*://") then
    local ora_uri = url:gsub("^[oO][rR][aA][cC][lL][eE]%+?[%w_]*://", "oracle://")
    return "oracle", inject_uri_credentials(ora_uri, fallback_user, fallback_pass)
  end

  return nil, nil
end

--- Descubre conexiones PostgreSQL y Oracle declaradas en `.env` / `.env.local`
---@param root_dir? string
---@return { id: string, name: string, type: string, url: string, source_var: string }[]
function M.discover_connections(root_dir)
  local dotenv = M.load_dotenv(root_dir)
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
      local fb_user = (key == "SPRING_DATASOURCE_URL") and spring_user or (vars.DB_USER or vars.DB_USERNAME or vars.POSTGRES_USER)
      local fb_pass = (key == "SPRING_DATASOURCE_URL") and spring_pass
        or (vars.DB_PASS or vars.DB_PASSWORD or vars.POSTGRES_PASSWORD)
      local db_type, norm_url = M.normalize_url(raw, fb_user, fb_pass)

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

  -- Fallback: si el `.env` define host + dbname sin *_URL (PostgreSQL)
  if #results == 0 then
    local host = vars.DB_HOST or vars.POSTGRES_HOST
    local dbname = vars.DB_DATABASE or vars.DB_NAME or vars.POSTGRES_DB
    local engine = (vars.DB_CONNECTION or "postgres"):lower()
    if host and dbname and host ~= "" and dbname ~= "" and (engine == "postgres" or engine == "postgresql" or engine == "pgsql") then
      local port = vars.DB_PORT or vars.POSTGRES_PORT or "5432"
      local ssl = vars.DB_SSLMODE or "disable"
      local user = vars.DB_USERNAME or vars.DB_USER or vars.POSTGRES_USER or ""
      local pass = vars.DB_PASSWORD or vars.DB_PASS or vars.POSTGRES_PASSWORD or ""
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

  return results
end

--- Localiza archivos `.dbee.json` o `.nvim/dbee.json` existentes en el proyecto actual
---@param root_dir? string
---@return string[]
function M.find_workspace_files(root_dir)
  local root = root_dir or M.resolve_project_root()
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

--- Fuente personalizada de solo lectura conforme a la interfaz `ISource` de `dbee.sources`
local ProjectDotenvSource = {}
ProjectDotenvSource.__index = ProjectDotenvSource

function ProjectDotenvSource:new()
  return setmetatable({}, self)
end

function ProjectDotenvSource:name()
  return "Proyecto (.env)"
end

function ProjectDotenvSource:load()
  local conns = {}
  for _, item in ipairs(M.discover_connections()) do
    conns[#conns + 1] = {
      id = item.id,
      name = item.name,
      type = item.type,
      url = item.url,
    }
  end
  return conns
end

M.ProjectDotenvSource = ProjectDotenvSource

return M
