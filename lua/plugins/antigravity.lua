---@module "plugins.antigravity"
--- ============================================================================
--- Professional Antigravity CLI (agy) Integration for LazyVim + snacks.nvim
--- ============================================================================
--- This module connects Neovim with a persistent interactive `agy` session
--- via `snacks.nvim`, combining deterministic startup (`-i`), safe injection
--- via *bracketed paste*, ephemeral flows (`-p`), and token management.
---
--- Main features:
---   1. Single persistent session (`count = 1`) anchored to the project root
---      (`LazyVim.root()`), with a session menu (`<leader>ac`) for `--continue`,
---      `--resume`, `--add-dir`, `--sandbox`, `--mode accept-edits`, or restart.
---   2. Deterministic startup (`agy -i <prompt>`) without race conditions and
---      *bracketed paste* delivery for active sessions.
---   3. Token efficiency:
---      • `<leader>ab` (`/btw`): quick side questions without polluting history.
---      • `<leader>ar` (Commit): ephemeral generation with `agy -p --effort low`.
---      • `<leader>ar` (Review): `git diff` excluding lockfiles.
---      • `<leader>ad`: prioritizes ERROR/WARN before sending INFO/HINT.
---      • `<leader>aq`: visible/open buffer selector instead of a full dump.
---   4. Multi-agent panel (`<leader>aA` -> `agy agentview`, `count = 5`) and
---      extended Slash Commands picker (`<leader>as`).
---   5. Active session indicator exposed in `_G._agy_is_active()` for Lualine.
--- ============================================================================

local uv = vim.uv or vim.loop

--- Current window layout mode ("float" | "right")
local current_layout = "float"

--- Anchored root directory for the active `agy` session.
--- Prevents `LazyVim.root()` from returning a different `cwd` when focus moves
--- to the terminal's own `term://...` buffer.
---@type string|nil
local session_root = nil

--- Checks if an active AGY terminal (`count = 1`) already exists in Snacks.terminal.
---@return snacks.win|nil
local function find_active_agy_term()
  if not (_G.Snacks and Snacks.terminal and Snacks.terminal.list) then
    return nil
  end
  local ok, terms = pcall(Snacks.terminal.list)
  if not ok or type(terms) ~= "table" then
    return nil
  end
  for _, term in ipairs(terms) do
    if term.buf and vim.api.nvim_buf_is_valid(term.buf) then
      local meta = vim.b[term.buf].snacks_terminal
      if meta and meta.id == 1 and (meta.cmd == "agy" or (type(meta.cmd) == "table" and meta.cmd[1] == "agy")) then
        return term
      end
    end
  end
  return nil
end

--- Fast active AGY session indicator for Lualine (`lua/plugins/lualine.lua`).
---@return boolean
_G._agy_is_active = function()
  return find_active_agy_term() ~= nil
end

--- Computes the project root from the current file buffer (ignoring terminals).
---@return string
local function detect_current_project_root()
  local target_buf = vim.api.nvim_get_current_buf()
  if vim.bo[target_buf].buftype ~= "" then
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local b = vim.api.nvim_win_get_buf(win)
      if vim.bo[b].buftype == "" and vim.api.nvim_buf_get_name(b) ~= "" then
        target_buf = b
        break
      end
    end
  end

  if _G.LazyVim and LazyVim.root then
    return LazyVim.root.get({ buf = target_buf })
  end
  return vim.fn.getcwd()
end

--- Returns the current project root directory stably.
--- While an active `agy` session exists, it always preserves the same `cwd`
--- it was started with so `Snacks.terminal` reuses the terminal ID.
---@return string
local function get_project_root()
  local active_term = find_active_agy_term()
  if active_term and active_term.buf then
    local meta = vim.b[active_term.buf].snacks_terminal
    if meta and meta.cwd then
      session_root = meta.cwd
      return session_root
    end
  end

  if session_root then
    return session_root
  end

  session_root = detect_current_project_root()
  return session_root
end

--- Converts an absolute path to a path relative to the project root
--- and quotes it if it contains spaces so `@path` does not break.
---@param full_path string
---@return string
local function to_root_relative(full_path)
  local root = vim.fs.normalize(get_project_root())
  local norm_path = vim.fs.normalize(full_path)
  local rel
  if norm_path:sub(1, #root + 1) == root .. "/" then
    rel = norm_path:sub(#root + 2)
  else
    rel = vim.fn.fnamemodify(full_path, ":.")
  end
  if rel:find("%s") then
    return '"' .. rel .. '"'
  end
  return rel
end

--- Window options for the AGY terminal (Floating or Side Split).
--- Fixes `count = 1` and a stable `cwd = get_project_root()` so Snacks.terminal
--- always reuses the same terminal ID when opening and closing.
---@param layout? "float"|"right" Window layout (defaults to `current_layout`)
---@param cwd_override? string Optional explicit root directory
---@return snacks.terminal.Opts
local function agy_term_opts(layout, cwd_override)
  layout = layout or current_layout

  ---@type snacks.win.Config
  local win_opts
  if layout == "right" then
    win_opts = {
      position = "right",
      width = 0.42,
      title = " 🚀 Antigravity CLI (agy) ",
      title_pos = "center",
    }
  else
    win_opts = {
      style = "float",
      border = "rounded",
      width = 0.90,
      height = 0.90,
      title = " 🚀 Antigravity CLI (agy) ",
      title_pos = "center",
    }
  end

  win_opts.on_buf = function(win)
    local group = vim.api.nvim_create_augroup("AgyTermBuf_" .. win.buf, { clear = true })
    vim.api.nvim_create_autocmd("BufWipeout", {
      group = group,
      buffer = win.buf,
      once = true,
      callback = function()
        session_root = nil
      end,
    })
  end

  win_opts.on_win = function(win)
    local group = vim.api.nvim_create_augroup("AgyTermWin_" .. win.buf, { clear = true })
    vim.api.nvim_create_autocmd({ "BufLeave", "WinLeave", "WinClosed" }, {
      group = group,
      buffer = win.buf,
      callback = function()
        vim.schedule(function()
          vim.cmd("silent! checktime")
        end)
      end,
    })
  end

  return {
    count = 1,
    cwd = cwd_override or get_project_root(),
    interactive = true,
    win = win_opts,
  }
end

--- Verifies that the `agy` binary is installed and available in PATH.
---@return boolean
local function ensure_agy()
  if vim.fn.executable("agy") == 1 then
    return true
  end
  vim.notify("Executable 'agy' was not found in PATH", vim.log.levels.ERROR, { title = "Antigravity" })
  return false
end

--- Safely saves modified real file buffers (without touching ephemeral
--- scratchpads such as unsaved `nvim-dbee` notes or nonexistent directories).
local function save_all_safe()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if
      vim.api.nvim_buf_is_loaded(buf)
      and vim.bo[buf].modified
      and vim.bo[buf].buftype == ""
      and vim.bo[buf].modifiable
      and not vim.bo[buf].readonly
    then
      local name = vim.api.nvim_buf_get_name(buf)
      if name ~= "" then
        local norm_name = name:gsub("\\", "/")
        local allow = true
        if norm_name:find("/dbee/notes/", 1, true) then
          local st = uv.fs_stat(name)
          allow = st ~= nil and st.type == "file"
        else
          local parent = vim.fn.fnamemodify(name, ":p:h")
          local st = uv.fs_stat(parent)
          allow = st ~= nil and st.type == "directory"
        end
        if allow then
          vim.api.nvim_buf_call(buf, function()
            vim.cmd("silent! update")
          end)
        end
      end
    end
  end
end

--- Validates that the current buffer corresponds to a real file on disk and saves it
--- if it has pending changes so `agy` always reads the latest version.
---@return string|nil rel_path Path relative to the project root
local function get_and_save_current_file()
  local full_path = vim.api.nvim_buf_get_name(0)
  if full_path == "" or vim.bo.buftype ~= "" then
    vim.notify(
      "Current buffer does not correspond to a saved file on disk",
      vim.log.levels.WARN,
      { title = "Antigravity" }
    )
    return nil
  end

  if vim.bo.modified and vim.bo.modifiable and not vim.bo.readonly then
    vim.cmd("silent! update")
  end

  return to_root_relative(full_path)
end

--- Captures the line range and selected text in Visual or Normal mode.
--- If invoked from Visual mode, exits Visual mode to update positions.
---@return { start_line: integer, end_line: integer, text: string, is_visual: boolean }
local function capture_selection()
  local mode = vim.fn.mode()
  local is_visual = mode:find("[vV\22]") ~= nil

  if is_visual then
    local pos_v = vim.fn.getpos("v")
    local pos_cur = vim.fn.getpos(".")
    local lines = vim.fn.getregion(pos_v, pos_cur, { type = mode })
    local start_line = math.min(pos_v[2], pos_cur[2])
    local end_line = math.max(pos_v[2], pos_cur[2])

    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)

    return {
      start_line = start_line,
      end_line = end_line,
      text = table.concat(lines, "\n"),
      is_visual = true,
    }
  end

  local cur_line = vim.api.nvim_win_get_cursor(0)[1]
  local line_text = vim.api.nvim_get_current_line()
  return {
    start_line = cur_line,
    end_line = cur_line,
    text = line_text,
    is_visual = false,
  }
end

--- Closes and destroys the active AGY terminal if it exists (to restart with new flags or cwd).
local function close_active_agy_term()
  local existing = find_active_agy_term()
  if existing then
    local buf = existing.buf
    pcall(function()
      existing:close()
    end)
    if buf and vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
  session_root = nil
end

--- Opens a new AGY session with custom arguments, replacing the previous one if it exists.
---@param args string[] Additional arguments for `agy`
---@param cwd_override? string Explicit root directory
local function start_agy_with_args(args, cwd_override)
  if not ensure_agy() then
    return
  end
  close_active_agy_term()
  local cmd = vim.list_extend({ "agy" }, args or {})
  local root = cwd_override or detect_current_project_root()
  session_root = root
  local term = Snacks.terminal.open(cmd, agy_term_opts(current_layout, root))
  if term then
    term:show()
    term:focus()
  end
end

--- Sends a prompt to the persistent interactive `agy` session.
--- - If no terminal exists yet: starts `agy -i <prompt>` deterministically (without fragile timers).
--- - If a terminal already exists: injects the text via *bracketed paste* and sends `<Enter>`.
---@param prompt string Text or instruction to send to agy
local function send_to_agy(prompt)
  if not ensure_agy() then
    return
  end

  local sanitized = prompt:gsub("\r\n", "\n"):gsub("\n+", " ")
  local term = find_active_agy_term()

  if not term then
    local opts = agy_term_opts(current_layout)
    term = Snacks.terminal.open({ "agy", "-i", sanitized }, opts)
    if not term or not term.buf or not vim.api.nvim_buf_is_valid(term.buf) then
      vim.notify("Failed to initialize the Antigravity terminal", vim.log.levels.ERROR, { title = "Antigravity" })
      return
    end
    term:show()
    term:focus()
    return
  end

  if not term.buf or not vim.api.nvim_buf_is_valid(term.buf) then
    vim.notify("The Antigravity terminal is no longer valid", vim.log.levels.ERROR, { title = "Antigravity" })
    return
  end

  term:show()
  term:focus()

  local function dispatch()
    if not vim.api.nvim_buf_is_valid(term.buf) then
      return
    end
    local chan = vim.bo[term.buf].channel
    if not chan or chan <= 0 then
      return
    end

    -- Bracketed paste prevents `@` or special characters from triggering premature autocompletion
    vim.api.nvim_chan_send(chan, "\x1b[200~" .. sanitized .. "\x1b[201~")

    vim.defer_fn(function()
      if vim.api.nvim_buf_is_valid(term.buf) and vim.bo[term.buf].channel > 0 then
        vim.api.nvim_chan_send(vim.bo[term.buf].channel, "\r")
        vim.cmd("startinsert")
      end
    end, 120)
  end

  vim.defer_fn(dispatch, 80)
end

--- Runs an ephemeral non-interactive prompt (`agy -p --effort low`) in the background
--- without polluting the main conversation and displays the result in a floating window.
---@param prompt string
---@param title string
---@param copy_to_clipboard? boolean
local function run_ephemeral_agy(prompt, title, copy_to_clipboard)
  if not ensure_agy() then
    return
  end

  local root = detect_current_project_root()
  vim.notify("Running ephemeral query with AGY (--effort low)...", vim.log.levels.INFO, { title = title })

  vim.system(
    { "agy", "-p", prompt, "--effort", "low", "--output-format", "text" },
    { cwd = root, text = true },
    function(res)
      vim.schedule(function()
        if res.code ~= 0 then
          local err_msg = vim.trim(res.stderr or res.stdout or "Unknown error")
          vim.notify("AGY (-p) failed:\n" .. err_msg, vim.log.levels.ERROR, { title = title })
          return
        end

        local output = vim.trim(res.stdout or "")
        if output == "" then
          vim.notify("AGY returned no content.", vim.log.levels.WARN, { title = title })
          return
        end

        if copy_to_clipboard then
          pcall(vim.fn.setreg, "+", output)
          vim.notify("Result copied to clipboard (+)", vim.log.levels.INFO, { title = title })
        end

        if _G.Snacks and Snacks.win then
          Snacks.win({
            text = output,
            title = " " .. title .. " (q to close) ",
            title_pos = "center",
            width = 0.72,
            height = 0.45,
            border = "rounded",
            wo = { wrap = true, linebreak = true },
            bo = { filetype = "markdown", modifiable = false },
            keys = {
              q = "close",
              ["<Esc>"] = "close",
              y = function()
                pcall(vim.fn.setreg, "+", output)
                vim.notify("Copied to clipboard (+)", vim.log.levels.INFO, { title = title })
              end,
            },
          })
        else
          vim.notify(output, vim.log.levels.INFO, { title = title })
        end
      end)
    end
  )
end

--- Dynamically updates the window properties of an existing `snacks.win` instance
--- to switch between floating and side split without recreating the PTY buffer.
---@param term snacks.win
---@param layout "float"|"right"
local function apply_win_layout(term, layout)
  if not term or not term.opts then
    return
  end
  term.opts.wo = term.opts.wo or {}
  if layout == "right" then
    term.opts.position = "right"
    term.opts.width = 0.42
    term.opts.height = 0.4
    term.opts.border = "none"
    term.opts.backdrop = false
    term.opts.wo.winfixwidth = true
    term.opts.wo.winfixheight = false
  else
    term.opts.position = "float"
    term.opts.width = 0.90
    term.opts.height = 0.90
    term.opts.border = "rounded"
    term.opts.backdrop = 60
    term.opts.zindex = term.opts.zindex or 50
    term.opts.wo.winfixwidth = false
    term.opts.wo.winfixheight = false
  end
end

--- Toggles the AGY terminal in the requested layout ("float" or "right").
---@param target_layout "float"|"right"
local function toggle_agy_layout(target_layout)
  if not ensure_agy() then
    return
  end

  local layout_changed = current_layout ~= target_layout
  current_layout = target_layout
  local existing = find_active_agy_term()

  if existing then
    if layout_changed then
      if existing:valid() then
        existing:hide()
      end
      apply_win_layout(existing, target_layout)
      existing:show()
      existing:focus()
      return
    end
    existing:toggle()
    return
  end

  Snacks.terminal.toggle("agy", agy_term_opts(target_layout))
end

--- Opens or toggles the multi-agent `agy agentview` panel in a dedicated floating terminal (`count = 5`).
local function toggle_agy_agentview()
  if not ensure_agy() then
    return
  end
  Snacks.terminal.toggle({ "agy", "agentview" }, {
    count = 5,
    cwd = detect_current_project_root(),
    interactive = true,
    win = {
      style = "float",
      border = "rounded",
      width = 0.92,
      height = 0.90,
      title = " 🛰️ Antigravity Agent View ",
      title_pos = "center",
    },
  })
end

--- Prompts the user for an instruction via `vim.ui.input` and sends it to `agy`
--- with an exact `@file (lines X to Y)` reference without duplicating snippets in the prompt.
---@param action_type "edit"|"ask"|"test"|"btw" Action type
local function prompt_with_selection(action_type)
  if not ensure_agy() then
    return
  end

  local sel = capture_selection()
  local rel_file = get_and_save_current_file()
  if not rel_file then
    return
  end

  local range_label = sel.start_line == sel.end_line and string.format("L%d", sel.start_line)
    or string.format("L%d-L%d", sel.start_line, sel.end_line)

  if action_type == "test" then
    vim.ui.input({
      prompt = string.format("🧪 Tests with AGY (%s:%s) [Enter = generate and run]: ", rel_file, range_label),
    }, function(instruction)
      if instruction == nil then
        return
      end
      local extra = vim.trim(instruction) ~= "" and (" Additional instructions: " .. vim.trim(instruction)) or ""
      local message = string.format(
        "For @%s (lines %d to %d): generate or update unit tests covering main and edge cases, and run the corresponding test suite.%s",
        rel_file,
        sel.start_line,
        sel.end_line,
        extra
      )
      send_to_agy(message)
    end)
    return
  end

  local titles = {
    edit = string.format("🚀 Edit with AGY (%s:%s): ", rel_file, range_label),
    ask = string.format("💬 Ask AGY (%s:%s): ", rel_file, range_label),
    btw = string.format("💡 /btw off-history (%s:%s): ", rel_file, range_label),
  }

  vim.ui.input({ prompt = titles[action_type] }, function(instruction)
    if not instruction or vim.trim(instruction) == "" then
      return
    end

    local clean = vim.trim(instruction)
    local message
    if action_type == "edit" then
      message = string.format(
        "In @%s (lines %d to %d), apply this change directly in the file: %s",
        rel_file,
        sel.start_line,
        sel.end_line,
        clean
      )
    elseif action_type == "btw" then
      message = string.format("/btw Regarding @%s (lines %d to %d): %s", rel_file, sel.start_line, sel.end_line, clean)
    else
      message = string.format("Regarding @%s (lines %d to %d): %s", rel_file, sel.start_line, sel.end_line, clean)
    end

    send_to_agy(message)
  end)
end

--- Collects `@rel` paths of real file buffers (visible in the current tab or all).
---@param visible_only boolean
---@return string[]
local function collect_buffer_refs(visible_only)
  local refs = {}
  local seen = {}
  local bufs = {}

  if visible_only then
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      table.insert(bufs, vim.api.nvim_win_get_buf(win))
    end
  else
    bufs = vim.api.nvim_list_bufs()
  end

  for _, buf in ipairs(bufs) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buflisted and vim.bo[buf].buftype == "" then
      local name = vim.api.nvim_buf_get_name(buf)
      if name ~= "" then
        local rel = to_root_relative(name)
        if not seen[rel] then
          seen[rel] = true
          table.insert(refs, "@" .. rel)
        end
      end
    end
  end

  return refs
end

return {
  -- Menu and icon integration in Which-Key when pressing <leader>a
  {
    "folke/which-key.nvim",
    optional = true,
    opts = {
      spec = {
        { "<leader>a", group = "Antigravity (AGY)", icon = "🚀", mode = { "n", "x" } },
        { "<leader>ag", desc = "Toggle AGY Floating", icon = "🖥️", mode = { "n", "t" } },
        { "<leader>av", desc = "Toggle AGY Side Split", icon = "🪟", mode = { "n", "t" } },
        { "<leader>aA", desc = "Toggle AGY Agent View", icon = "🛰️", mode = { "n", "t" } },
        { "<leader>ac", desc = "AGY Sessions (--continue, --resume, flags)", icon = "🔄", mode = "n" },
        { "<leader>ae", desc = "Edit selection/line with AGY", icon = "✏️", mode = { "n", "x" } },
        { "<leader>aa", desc = "Ask AGY about selection/line", icon = "💬", mode = { "n", "x" } },
        { "<leader>ab", desc = "Quick /btw query (no history)", icon = "💡", mode = { "n", "x" } },
        { "<leader>at", desc = "Generate/run tests for selection", icon = "🧪", mode = { "n", "x" } },
        { "<leader>af", desc = "Send current file to AGY", icon = "📄", mode = "n" },
        { "<leader>ad", desc = "Fix LSP diagnostics with AGY", icon = "🩺", mode = "n" },
        { "<leader>aq", desc = "Send Quickfix or buffers to AGY", icon = "📚", mode = "n" },
        { "<leader>ar", desc = "Git Review / Ephemeral Commit with AGY", icon = "🔍", mode = "n" },
        { "<leader>as", desc = "AGY Slash Commands (/plan, /btw...)", icon = "⚡", mode = { "n", "x" } },
      },
    },
  },

  {
    "folke/snacks.nvim",
    keys = {
      -- 1. Show / Hide the floating Antigravity terminal
      {
        "<leader>ag",
        function()
          toggle_agy_layout("float")
        end,
        mode = { "n", "t" },
        desc = "Toggle AGY Floating",
      },

      -- 2. Show / Hide the same Antigravity session in a Right Side Split
      {
        "<leader>av",
        function()
          toggle_agy_layout("right")
        end,
        mode = { "n", "t" },
        desc = "Toggle AGY Side Split",
      },

      -- 3. Open / Hide multi-agent panel (agy agentview)
      {
        "<leader>aA",
        function()
          toggle_agy_agentview()
        end,
        mode = { "n", "t" },
        desc = "Toggle AGY Agent View",
      },

      -- 4. Session management menu and advanced `agy` flags
      {
        "<leader>ac",
        function()
          if not ensure_agy() then
            return
          end
          local items = {
            { id = "continue", label = "⏩ Continue last conversation (agy --continue)" },
            { id = "resume", label = "📜 Pick a previous conversation (agy --resume)" },
            { id = "accept_edits", label = "⚡ New session with auto-edit (agy --mode accept-edits)" },
            { id = "sandbox", label = "🛡️  New sandboxed session (agy --sandbox)" },
            { id = "add_dir", label = "📂 New session adding another directory (agy --add-dir ...)" },
            { id = "restart_root", label = "🔄 Restart session at current project root" },
          }

          vim.ui.select(items, {
            prompt = "🔄 Antigravity CLI Session:",
            format_item = function(item)
              return item.label
            end,
          }, function(choice)
            if not choice then
              return
            end
            if choice.id == "continue" then
              start_agy_with_args({ "--continue" })
            elseif choice.id == "resume" then
              start_agy_with_args({ "--resume" })
            elseif choice.id == "accept_edits" then
              start_agy_with_args({ "--mode", "accept-edits" })
            elseif choice.id == "sandbox" then
              start_agy_with_args({ "--sandbox" })
            elseif choice.id == "add_dir" then
              vim.ui.input({
                prompt = "📂 Additional directory (--add-dir): ",
                completion = "dir",
              }, function(dir)
                if not dir or vim.trim(dir) == "" then
                  return
                end
                local expanded = vim.fn.expand(vim.trim(dir))
                start_agy_with_args({ "--add-dir", expanded })
              end)
            elseif choice.id == "restart_root" then
              start_agy_with_args({})
            end
          end)
        end,
        mode = "n",
        desc = "AGY Sessions (--continue, --resume, flags)",
      },

      -- 5. Select code + write a comment for AGY to edit the file directly
      {
        "<leader>ae",
        function()
          prompt_with_selection("edit")
        end,
        mode = { "n", "x" },
        desc = "Edit selection/line with AGY",
      },

      -- 6. Select code + ask AGY a question or request an explanation
      {
        "<leader>aa",
        function()
          prompt_with_selection("ask")
        end,
        mode = { "n", "x" },
        desc = "Ask AGY about selection/line",
      },

      -- 7. Quick /btw query about selection or line (does not pollute history or spend future context)
      {
        "<leader>ab",
        function()
          prompt_with_selection("btw")
        end,
        mode = { "n", "x" },
        desc = "Quick /btw query (no history)",
      },

      -- 8. Generate or update unit tests for the current function/selection
      {
        "<leader>at",
        function()
          prompt_with_selection("test")
        end,
        mode = { "n", "x" },
        desc = "Generate/run tests for selection",
      },

      -- 9. Send the entire current file with an optional instruction
      {
        "<leader>af",
        function()
          if not ensure_agy() then
            return
          end
          local rel_file = get_and_save_current_file()
          if not rel_file then
            return
          end

          vim.ui.input({
            prompt = string.format("📄 Instruction for @%s (Enter = concise review): ", rel_file),
          }, function(instruction)
            if instruction == nil then
              return
            end
            local clean = vim.trim(instruction)
            local msg = clean ~= "" and string.format("In @%s: %s", rel_file, clean)
              or string.format("Review @%s and give me a concise list of potential bugs or concrete improvements.", rel_file)
            send_to_agy(msg)
          end)
        end,
        mode = "n",
        desc = "Send current file to AGY",
      },

      -- 10. Send prioritized LSP diagnostics (filters to ERROR/WARN when present to save tokens)
      {
        "<leader>ad",
        function()
          if not ensure_agy() then
            return
          end
          local rel_file = get_and_save_current_file()
          if not rel_file then
            return
          end

          local diags = vim.diagnostic.get(0)
          if #diags == 0 then
            vim.notify("No active diagnostics (errors/warnings) in this file", vim.log.levels.INFO, {
              title = "Antigravity",
            })
            return
          end

          -- If ERROR or WARN exist, filter out INFO/HINT to avoid wasting tokens on cosmetic suggestions
          local critical = vim.tbl_filter(function(d)
            return d.severity == vim.diagnostic.severity.ERROR or d.severity == vim.diagnostic.severity.WARN
          end, diags)
          local selected = #critical > 0 and critical or diags

          table.sort(selected, function(a, b)
            local sa = a.severity or vim.diagnostic.severity.HINT
            local sb = b.severity or vim.diagnostic.severity.HINT
            if sa ~= sb then
              return sa < sb
            end
            return (a.lnum or 0) < (b.lnum or 0)
          end)

          local severity_names = {
            [vim.diagnostic.severity.ERROR] = "ERROR",
            [vim.diagnostic.severity.WARN] = "WARN",
            [vim.diagnostic.severity.INFO] = "INFO",
            [vim.diagnostic.severity.HINT] = "HINT",
          }

          local summary = {}
          for i, d in ipairs(selected) do
            if i <= 12 then
              local sev = severity_names[d.severity] or "DIAG"
              local msg = d.message:gsub("%s+", " ")
              local src = d.source and (" (" .. d.source .. ")") or ""
              table.insert(summary, string.format("[L%d %s%s] %s", d.lnum + 1, sev, src, msg))
            end
          end

          local prompt = string.format(
            "Fix the following LSP diagnostics (%d prioritized of %d total) in @%s: %s",
            #summary,
            #diags,
            rel_file,
            table.concat(summary, " ; ")
          )
          send_to_agy(prompt)
        end,
        mode = "n",
        desc = "Fix LSP diagnostics with AGY",
      },

      -- 11. Send Quickfix files or choose buffer scope (avoids massive token dumps)
      {
        "<leader>aq",
        function()
          if not ensure_agy() then
            return
          end

          save_all_safe()

          local qf_list = vim.fn.getqflist()
          if #qf_list > 0 then
            local refs = {}
            local seen = {}
            local qf_details = {}
            for i, item in ipairs(qf_list) do
              if item.bufnr and item.bufnr > 0 and vim.api.nvim_buf_is_valid(item.bufnr) then
                local name = vim.api.nvim_buf_get_name(item.bufnr)
                if name ~= "" then
                  local rel = to_root_relative(name)
                  if not seen[rel] then
                    seen[rel] = true
                    table.insert(refs, "@" .. rel)
                  end
                  if i <= 10 then
                    local text = vim.trim(item.text or ""):gsub("%s+", " ")
                    table.insert(qf_details, string.format("[%s:L%d] %s", rel, item.lnum or 1, text))
                  end
                end
              end
            end

            if #refs > 0 then
              vim.ui.input({
                prompt = string.format("📚 Quickfix (%d files) -> Instruction (Enter = resolve): ", #refs),
              }, function(instruction)
                if instruction == nil then
                  return
                end
                local action = vim.trim(instruction) ~= "" and vim.trim(instruction)
                  or "Resolve the following items from the Quickfix list"
                local msg = string.format(
                  "Context %s — %s: %s",
                  table.concat(refs, " "),
                  action,
                  table.concat(qf_details, " ; ")
                )
                send_to_agy(msg)
              end)
              return
            end
          end

          local visible_refs = collect_buffer_refs(true)
          local all_refs = collect_buffer_refs(false)

          if #all_refs == 0 then
            vim.notify("No file buffers or active Quickfix list found", vim.log.levels.WARN, {
              title = "Antigravity",
            })
            return
          end

          local function ask_and_send(selected_refs, label)
            vim.ui.input({
              prompt = string.format("📚 Send %s (%s): ", label, table.concat(selected_refs, " ")),
            }, function(instruction)
              if not instruction or vim.trim(instruction) == "" then
                return
              end
              local msg = string.format("Considering %s: %s", table.concat(selected_refs, " "), vim.trim(instruction))
              send_to_agy(msg)
            end)
          end

          -- If all open buffers are already visible (and few), send directly
          if #all_refs <= 3 and #all_refs == #visible_refs then
            ask_and_send(all_refs, string.format("%d buffers", #all_refs))
            return
          end

          local scopes = {}
          if #visible_refs > 0 then
            table.insert(scopes, {
              id = "visible",
              label = string.format("🪟 Visible split buffers only (%d files) — Recommended", #visible_refs),
              refs = visible_refs,
            })
          end
          table.insert(scopes, {
            id = "pick_one",
            label = "🎯 Pick a specific buffer",
          })
          table.insert(scopes, {
            id = "all",
            label = string.format("📚 All open buffers (%d files — higher token usage)", #all_refs),
            refs = all_refs,
          })

          vim.ui.select(scopes, {
            prompt = "📚 File scope for AGY:",
            format_item = function(item)
              return item.label
            end,
          }, function(choice)
            if not choice then
              return
            end
            if choice.id == "pick_one" then
              vim.ui.select(all_refs, { prompt = "🎯 Select file:" }, function(ref)
                if ref then
                  ask_and_send({ ref }, ref)
                end
              end)
            else
              ask_and_send(choice.refs, string.format("%d files", #choice.refs))
            end
          end)
        end,
        mode = "n",
        desc = "Send Quickfix or buffers to AGY",
      },

      -- 12. Git workflows with AGY (excludes lockfiles and uses ephemeral `-p` mode for Conventional Commit)
      {
        "<leader>ar",
        function()
          if not ensure_agy() then
            return
          end
          save_all_safe()

          local lock_excludes = "':(exclude)*lock*' ':(exclude)*.lock'"
          local actions = {
            {
              mode = "interactive",
              label = "🔍 Code Review of current changes (git diff without lockfiles)",
              prompt = string.format(
                "Run `git status -s` and `git diff HEAD -- . %s` to review my current changes. Concisely point out potential bugs, regressions, or edge cases before committing.",
                lock_excludes
              ),
            },
            {
              mode = "ephemeral_commit",
              label = "📝 Draft Conventional Commit (ephemeral: agy -p --effort low, 0 history)",
              prompt = string.format(
                "Run `git status -s` and `git diff HEAD -- . %s` and respond ONLY with a clear commit message following Conventional Commits (title and brief body if applicable), with no extra text.",
                lock_excludes
              ),
            },
            {
              mode = "interactive",
              label = "🛠️  Resolve current merge conflicts",
              prompt = "Find files with merge conflicts (`git status -s`), analyze both branches, and help me resolve them cleanly.",
            },
            {
              mode = "ephemeral",
              label = "📊 Summarize last 5 commits (ephemeral: agy -p --effort low)",
              prompt = "Run `git log -n 5 --stat` and return a concise bulleted executive summary of what changed.",
            },
          }

          vim.ui.select(actions, {
            prompt = "🔍 Git Action with Antigravity:",
            format_item = function(item)
              return item.label
            end,
          }, function(choice)
            if not choice then
              return
            end
            if choice.mode == "ephemeral_commit" then
              run_ephemeral_agy(choice.prompt, "AGY Conventional Commit", true)
            elseif choice.mode == "ephemeral" then
              run_ephemeral_agy(choice.prompt, "AGY Git Summary", false)
            else
              send_to_agy(choice.prompt)
            end
          end)
        end,
        mode = "n",
        desc = "Git Review / Ephemeral Commit with AGY",
      },

      -- 13. Extended interactive picker for native Antigravity CLI Slash Commands
      {
        "<leader>as",
        function()
          if not ensure_agy() then
            return
          end

          local sel = capture_selection()
          local full_path = vim.api.nvim_buf_get_name(0)
          local rel_file = (full_path ~= "" and vim.bo.buftype == "") and get_and_save_current_file() or nil

          local context_suffix = ""
          if rel_file then
            if sel.is_visual then
              context_suffix = string.format("in @%s (lines %d to %d)", rel_file, sel.start_line, sel.end_line)
            else
              context_suffix = string.format("in @%s", rel_file)
            end
          end

          local slash_commands = {
            {
              cmd = "/btw",
              label = "💡 /btw      — Quick side question (does NOT enter history)",
              needs_input = true,
            },
            {
              cmd = "/plan",
              label = "🗺️  /plan     — Plan step by step before writing code",
              needs_input = true,
            },
            {
              cmd = "/compact",
              label = "🧹 /compact  — Compact history to free up context window",
              needs_input = false,
            },
            {
              cmd = "/clear",
              label = "✨ /clear    — Clear context and start a new task",
              needs_input = false,
            },
            {
              cmd = "/boost",
              label = "🔥 /boost    — Deep reasoning, multiple perspectives, and verification",
              needs_input = true,
            },
            {
              cmd = "/grill-me",
              label = "🎯 /grill-me — Interactive interview to align on design decisions",
              needs_input = true,
            },
            {
              cmd = "/goal",
              label = "🏁 /goal     — Thorough execution until the goal is fully achieved",
              needs_input = true,
            },
            {
              cmd = "/teamwork",
              label = "🤝 /teamwork — Orchestrate a team of autonomous subagents in parallel",
              needs_input = true,
            },
            {
              cmd = "/learn",
              label = "🧠 /learn    — Save a learning or convention for future sessions",
              needs_input = true,
            },
            {
              cmd = "/resume",
              label = "📜 /resume   — Resume a saved previous conversation",
              needs_input = false,
            },
            {
              cmd = "/usage",
              label = "📊 /usage    — Check usage quota (5h / weekly)",
              needs_input = false,
            },
            {
              cmd = "/config",
              label = "⚙️  /config   — Open interactive AGY configuration menu",
              needs_input = false,
            },
            {
              cmd = "/hooks",
              label = "🪝 /hooks    — View and manage lifecycle hooks",
              needs_input = false,
            },
          }

          vim.ui.select(slash_commands, {
            prompt = "⚡ Antigravity Slash Command:",
            format_item = function(item)
              return item.label
            end,
          }, function(choice)
            if not choice then
              return
            end

            if not choice.needs_input then
              send_to_agy(choice.cmd)
              return
            end

            local input_prompt = context_suffix ~= ""
                and string.format("%s (%s): ", choice.cmd, context_suffix)
              or string.format("%s -> Goal: ", choice.cmd)

            vim.ui.input({ prompt = input_prompt }, function(instruction)
              if not instruction or vim.trim(instruction) == "" then
                return
              end
              local msg = context_suffix ~= ""
                  and string.format("%s %s: %s", choice.cmd, context_suffix, vim.trim(instruction))
                or string.format("%s %s", choice.cmd, vim.trim(instruction))
              send_to_agy(msg)
            end)
          end)
        end,
        mode = { "n", "x" },
        desc = "AGY Slash Commands (/plan, /btw...)",
      },
    },
  },
}
