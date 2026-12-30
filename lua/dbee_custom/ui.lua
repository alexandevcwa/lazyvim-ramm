---@module "dbee_custom.ui"
--- Estado de conexión en memoria (O(1) sin RPCs repetidos), fuentes y acciones
--- interactivas (ejecución, exportación, inspector, plantilla `.dbee.json` y guía).

local dotenv = require("dbee_custom.dotenv")
local uv = vim.uv or vim.loop

local M = {}

local TITLE = "DBee"

--- Registro de archivos `.dbee.json` ya montados en la sesión activa
---@type table<string, boolean>
local mounted_workspace_files = {}

--- Caché O(1) en memoria Lua de la conexión activa (evita RPCs `DbeeGetCurrentConnection` en Lualine)
---@type { id?: string, name?: string, type?: string }|nil
local cached_active_conn = nil

--- Bandera para registrar el listener `current_connection_changed` una sola vez
local conn_listener_registered = false

--- Abre una ventana flotante centrada en Markdown con bordes redondeados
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

--- Garantiza que `persistence.json` exista en `stdpath("state")` (XDG State)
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

--- Construye la lista ordenada de fuentes de conexión para `require("dbee").setup()`
---@return table[]
function M.build_sources()
  local sources_mod = require("dbee.sources")
  local persistence_file = ensure_global_persistence_file()

  local list = {
    sources_mod.FileSource:new(persistence_file),
    sources_mod.EnvSource:new("DBEE_CONNECTIONS"),
    dotenv.ProjectDotenvSource:new(),
  }

  for _, ws_file in ipairs(dotenv.find_workspace_files()) do
    mounted_workspace_files[ws_file] = true
    list[#list + 1] = sources_mod.FileSource:new(ws_file)
  end

  return list
end

--- Comprueba en O(1) si `nvim-dbee` ya fue cargado y tiene su UI abierta
---@return boolean
function M.is_open()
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

--- Actualiza la caché de conexión activa mediante una única llamada RPC
---@param core table
---@param conn_id? string
local function refresh_active_connection_cache(core, conn_id)
  if conn_id == "" then
    cached_active_conn = nil
    return
  end
  if conn_id and cached_active_conn and cached_active_conn.id == conn_id then
    return
  end
  local fn = core.get_current_connection
  if type(fn) ~= "function" then
    cached_active_conn = nil
    return
  end
  local ok_conn, conn = pcall(fn)
  if ok_conn and type(conn) == "table" and conn.name and conn.name ~= "" then
    cached_active_conn = conn
  else
    cached_active_conn = nil
  end
end

--- Registra el listener `current_connection_changed` una vez que el core está cargado
---@param core table
local function ensure_active_connection_listener(core)
  if conn_listener_registered or type(core.register_event_listener) ~= "function" then
    return
  end
  conn_listener_registered = true
  refresh_active_connection_cache(core)
  pcall(core.register_event_listener, "current_connection_changed", function(data)
    local conn_id = type(data) == "table" and data.conn_id or nil
    refresh_active_connection_cache(core, conn_id)
    if package.loaded["lualine"] then
      pcall(require("lualine").refresh)
    end
  end)
end

--- Devuelve la conexión activa desde caché en memoria Lua (O(1), sin RPC por render)
---@return { id?: string, name?: string, type?: string }|nil
function M.get_active_connection()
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
  ensure_active_connection_listener(core)
  return cached_active_conn
end

--- Ejecuta la selección visual o el búfer SQL actual contra la conexión activa
function M.execute_sql_context()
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
    query = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  end

  query = vim.trim(query)
  if query == "" then
    vim.notify("No SQL statement to execute in the current selection or buffer", vim.log.levels.WARN, { title = TITLE })
    return
  end

  local dbee = require("dbee")
  if not M.is_open() then
    dbee.open()
  end

  if not M.get_active_connection() then
    vim.notify("Select an active connection in the DBee Drawer first by pressing <Enter>", vim.log.levels.WARN, {
      title = TITLE,
    })
    return
  end

  local ok_exec, err = pcall(dbee.execute, query)
  if not ok_exec then
    vim.notify("Error executing query in DBee: " .. tostring(err), vim.log.levels.ERROR, { title = TITLE })
  end
end

--- Menú interactivo para exportar el último resultado de `nvim-dbee`
function M.export_results()
  local dbee = require("dbee")
  local choices = {
    { label = "📋  Clipboard  │ Copy result as JSON", format = "json", output = "yank" },
    { label = "📋  Clipboard  │ Copy result as CSV", format = "csv", output = "yank" },
    { label = "📋  Clipboard  │ Copy result as ASCII Table", format = "table", output = "yank" },
    { label = "📄  New Buffer │ Open result as JSON", format = "json", output = "buffer" },
    { label = "📄  New Buffer │ Open result as CSV", format = "csv", output = "buffer" },
    { label = "📄  New Buffer │ Open result as ASCII Table", format = "table", output = "buffer" },
    { label = "💾  File       │ Save result to .json file...", format = "json", output = "file", ext = "json" },
    { label = "💾  File       │ Save result to .csv file...", format = "csv", output = "file", ext = "csv" },
    { label = "💾  File       │ Save result to .txt file (Table)...", format = "table", output = "file", ext = "txt" },
  }

  vim.ui.select(choices, {
    prompt = "🗄️  Export DBee Results:",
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
        dotenv.resolve_project_root(),
        string.format("dbee_export_%s.%s", os.date("%Y%m%d_%H%M%S"), choice.ext)
      )
      local target_path = vim.fn.input("Save export to: ", default_path, "file")
      if vim.trim(target_path) == "" then
        return
      end
      store_opts.extra_arg = target_path
    elseif choice.output == "yank" then
      store_opts.extra_arg = "+"
    end

    local ok, err = pcall(dbee.store, choice.format, choice.output, store_opts)
    if not ok then
      vim.notify("Unable to export (make sure there is an active result): " .. tostring(err), vim.log.levels.WARN, {
        title = TITLE,
      })
      return
    end

    if choice.output == "yank" then
      vim.notify(string.format("Result copied to clipboard as %s", choice.format:upper()), vim.log.levels.INFO, {
        title = TITLE,
      })
    elseif choice.output == "file" then
      vim.notify("Result saved to: " .. store_opts.extra_arg, vim.log.levels.INFO, { title = TITLE })
    end
  end)
end

--- Recarga las fuentes dinámicas (`.env` y `.dbee.json` nuevos) y refresca el Drawer
function M.reload_sources()
  dotenv.clear_cache()

  local dbee = require("dbee")
  local sources_mod = require("dbee.sources")
  local core = dbee.api and dbee.api.core
  local ui = dbee.api and dbee.api.ui

  for _, ws_file in ipairs(dotenv.find_workspace_files()) do
    if not mounted_workspace_files[ws_file] then
      mounted_workspace_files[ws_file] = true
      if core and type(core.add_source) == "function" then
        pcall(core.add_source, sources_mod.FileSource:new(ws_file))
      end
    end
  end

  local reload_fn = core and (core.source_reload or core.reload_source)
  if core and type(reload_fn) == "function" and (type(core.is_loaded) ~= "function" or core.is_loaded()) then
    pcall(reload_fn, "Proyecto (.env)")
    pcall(reload_fn, "DBEE_CONNECTIONS")
    for ws_file, _ in pairs(mounted_workspace_files) do
      pcall(reload_fn, ws_file)
    end
  end

  if ui and type(ui.drawer_refresh) == "function" and (type(ui.is_loaded) ~= "function" or ui.is_loaded()) then
    pcall(ui.drawer_refresh)
  end

  local count = #dotenv.discover_connections()
  vim.notify(string.format("DBee sources reloaded (%d connection(s) detected in .env)", count), vim.log.levels.INFO, {
    title = TITLE,
  })
end

--- Abre o crea un `.dbee.json` en la raíz del proyecto con plantillas para PostgreSQL y Oracle
function M.open_or_create_dbee_json()
  local root = dotenv.resolve_project_root()
  local target = vim.fs.joinpath(root, ".dbee.json")
  local exists = uv.fs_stat(target) ~= nil

  vim.cmd("edit " .. vim.fn.fnameescape(target))

  if not exists and vim.api.nvim_buf_line_count(0) <= 1 and vim.api.nvim_get_current_line() == "" then
    local template = {
      "[",
      "  {",
      '    "id": "local_postgres",',
      '    "name": "Local PostgreSQL",',
      '    "type": "postgres",',
      '    "url": "postgres://{{ env \\"DB_USER\\" }}:{{ env \\"DB_PASSWORD\\" }}@localhost:5432/{{ env \\"DB_NAME\\" }}?sslmode=disable"',
      "  },",
      "  {",
      '    "id": "local_oracle",',
      '    "name": "Oracle Database",',
      '    "type": "oracle",',
      '    "url": "oracle://{{ env \\"DB_USER\\" }}:{{ env \\"DB_PASSWORD\\" }}@localhost:1521/{{ env \\"DB_SERVICE\\" }}"',
      "  }",
      "]",
    }
    vim.api.nvim_buf_set_lines(0, 0, -1, false, template)
    vim.bo[0].filetype = "json"
    vim.notify('Generated .dbee.json template with {{ env "..." }}. Save (:w) and press <leader>Dr.', vim.log.levels.INFO, {
      title = TITLE,
    })
  end
end

--- Inspector flotante de fuentes y conexiones (con credenciales enmascaradas)
function M.inspect_connections()
  local root = dotenv.resolve_project_root()
  local env_data = dotenv.load_dotenv(root)
  local discovered = dotenv.discover_connections(root)
  local ws_files = dotenv.find_workspace_files(root)
  local persistence_file = vim.fs.joinpath(vim.fn.stdpath("state"), "dbee", "persistence.json")
  local active = M.get_active_connection()

  local lines = {
    "# 🗄️ Sources and Connections Status (`nvim-dbee`)",
    "",
    string.format("- **Project root**: `%s`", root),
    string.format(
      "- **Active session connection**: %s",
      active and string.format("`%s` (`%s`)", active.name, active.type or "db") or "_None selected (open `<leader>DD` and press `<CR>`)_"
    ),
    string.format("- **Global persistence (XDG State)**: `%s`", persistence_file),
    string.format(
      "- **`DBEE_CONNECTIONS` variable**: %s",
      (vim.env.DBEE_CONNECTIONS and vim.env.DBEE_CONNECTIONS ~= "") and "Set in environment" or "_Not set_"
    ),
    "",
    "---",
    "",
    string.format("## 🔐 Auto-detected Connections from `.env` (%d)", #discovered),
  }

  if #env_data.files > 0 then
    local rels = {}
    for _, f in ipairs(env_data.files) do
      rels[#rels + 1] = "`" .. vim.fn.fnamemodify(f, ":t") .. "`"
    end
    lines[#lines + 1] = "Files read: " .. table.concat(rels, ", ")
    lines[#lines + 1] = ""
  end

  if #discovered == 0 then
    lines[#lines + 1] = "_No PostgreSQL/Oracle variables found in `.env`._"
  else
    for _, conn in ipairs(discovered) do
      lines[#lines + 1] = string.format("- **%s** (`%s`)", conn.name, conn.type)
      lines[#lines + 1] = string.format("  - Normalized DSN: `%s`", dotenv.mask_url(conn.url))
    end
  end

  lines[#lines + 1] = ""
  lines[#lines + 1] = "## 📁 Project `.dbee.json` Files"
  if #ws_files == 0 then
    lines[#lines + 1] = "_None in this directory (use `<leader>Dn` to generate a template)._"
  else
    for _, wf in ipairs(ws_files) do
      lines[#lines + 1] = "- `" .. wf .. "`"
    end
  end

  lines[#lines + 1] = ""
  lines[#lines + 1] = "> Press `q` or `<Esc>` to close this inspector."

  open_markdown_float("🗄️ DBee Inspector (Masked Credentials)", lines)
end

--- Guía rápida flotante de atajos de `nvim-dbee`
function M.show_cheatsheet()
  local lines = {
    "# 🗄️ `nvim-dbee` Quick Reference",
    "",
    "## Global Keymaps (`<leader>D`)",
    "- `<leader>DD`                : Toggle full DBee UI",
    "- `<leader>Do` / `<leader>Dc` : Open / Close DBee UI",
    "- `<leader>De` (Normal/Visual): Execute SQL selection or current `.sql` buffer",
    "- `<leader>Ds`                : Export results (JSON / CSV / Table -> Clipboard, Buffer, or File)",
    "- `<leader>Di`                : Inspect detected connections (`.env` / `.dbee.json` with masked secrets)",
    "- `<leader>Dn`                : Create/open project `.dbee.json` (PostgreSQL / Oracle)",
    "- `<leader>Dr`                : Reload dynamic sources (`.env` / `.dbee.json`) and refresh Drawer",
    "- `<leader>Dh`                : Show this quick reference",
    "",
    "## Panel Keymaps",
    "- **Drawer**: `<CR>` activate/open │ `o` toggle │ `a` add │ `cw` edit/rename │ `dd` delete │ `r` refresh │ `?` help",
    "- **Editor**: `BB` (Visual/Normal) execute selection or scratchpad │ `:w` persist scratchpad",
    "- **Result**: `L`/`H` next/prev page │ `yaj`/`yaJ` copy JSON │ `yac`/`yaC` copy CSV",
    "",
    "## Safe Go Templates",
    '- PostgreSQL: `"postgres://{{ env \\"DB_USER\\" }}:{{ env \\"DB_PASS\\" }}@localhost:5432/app?sslmode=disable"`',
    '- Oracle    : `"oracle://{{ env \\"DB_USER\\" }}:{{ env \\"DB_PASS\\" }}@localhost:1521/ORCLPDB1"`',
    "",
    "> Press `q` or `<Esc>` to close this guide.",
  }

  open_markdown_float("🗄️ DBee Keymaps & Templates", lines)
end

return M
