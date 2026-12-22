---@module "plugins.auto-save"
--- Guardado automático silencioso al cambiar de búfer, cambiar de vista/split
--- o perder el foco de la ventana (patrón IDE `onFocusChange` / `onWindowChange`).
--- No guarda mientras escribes (`defer_save = {}`), manteniendo 0 % de impacto en CPU.

local uv = vim.uv or vim.loop

return {
  "okuuva/auto-save.nvim",
  cmd = "ASToggle",
  event = { "BufReadPost", "BufNewFile" },
  opts = {
    enabled = true,
    -- Guardado silencioso en disco: no dispara formateadores (Conform) ni mueve el cursor
    noautocmd = true,
    -- Preserva las marcas de edición (`'[`, `']`, `'.`) al cambiar entre splits
    lockmarks = true,
    trigger_events = {
      -- Guardar inmediatamente al cambiar de búfer, de split/vista, de app o al salir
      immediate_save = { "BufLeave", "WinLeave", "FocusLost", "QuitPre", "VimSuspend" },
      -- Sin guardado diferido durante la escritura (InsertLeave / TextChanged desactivados)
      defer_save = {},
      cancel_deferred_save = {},
    },
    condition = function(buf)
      buf = buf or vim.api.nvim_get_current_buf()
      if not vim.api.nvim_buf_is_valid(buf) then
        return false
      end
      if vim.bo[buf].buftype ~= "" or not vim.bo[buf].modifiable or vim.bo[buf].readonly then
        return false
      end

      local excluded_ft = {
        gitcommit = true,
        gitrebase = true,
        harpoon = true,
        octo = true,
      }
      if excluded_ft[vim.bo[buf].filetype] then
        return false
      end

      local bufname = vim.api.nvim_buf_get_name(buf)
      if bufname == "" then
        return false
      end

      -- En scratchpads de nvim-dbee (*/dbee/notes/*), respetar su carácter efímero inicial:
      -- solo autoguardar notas que el usuario ya haya decidido persistir previamente con `:w`.
      local norm_name = bufname:gsub("\\", "/")
      if norm_name:find("/dbee/notes/", 1, true) then
        local file_stat = uv.fs_stat(bufname)
        return file_stat ~= nil and file_stat.type == "file"
      end

      -- Evitar errores E212 si el directorio padre de un archivo nuevo aún no existe en disco
      local parent_dir = vim.fn.fnamemodify(bufname, ":p:h")
      local stat = uv.fs_stat(parent_dir)
      return stat ~= nil and stat.type == "directory"
    end,
  },
  keys = {
    { "<leader>ua", "<cmd>ASToggle<cr>", desc = "Alternar AutoSave" },
  },
}
