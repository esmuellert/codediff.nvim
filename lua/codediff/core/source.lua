-- Explicit comparison inputs. A disk source must never resolve through the
-- file's existing buffer: that buffer may contain the very edits being reviewed.
local M = {}
local api = vim.api

---@class ComparisonSource
---@field kind "buffer"|"disk"
---@field bufnr number? Existing user buffer, for kind="buffer"
---@field path Path? File to read independently, for kind="disk"

---@param ref Path
---@return string[]
function M.read_disk(ref)
  local known = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    known[buf] = true
  end
  local reader = api.nvim_create_buf(false, true)
  vim.bo[reader].swapfile = false
  local ok, lines = pcall(function()
    api.nvim_buf_call(reader, function()
      -- ++edit applies Neovim's encoding, BOM and fileformat detection. :read
      -- bypasses named-buffer reuse and leaves the scratch's empty line last.
      vim.cmd("silent noautocmd keepalt 0read ++edit " .. vim.fn.fnameescape(ref.absolute))
    end)
    local value = api.nvim_buf_get_lines(reader, 0, -2, false)
    return #value > 0 and value or { "" }
  end)
  api.nvim_buf_delete(reader, { force = true })
  -- :read can also register an unloaded alternate-file buffer, even with
  -- keepalt. Remove only that new entry; existing file buffers belong to users.
  local filename = vim.fn.fnamemodify(ref.absolute, ":p")
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if not known[buf] and not api.nvim_buf_is_loaded(buf) and not vim.bo[buf].buflisted and vim.fn.fnamemodify(api.nvim_buf_get_name(buf), ":p") == filename then
      api.nvim_buf_delete(buf, { force = true })
    end
  end
  if not ok then
    error(lines)
  end
  return lines
end

function M.is_owned(buf)
  return buf and api.nvim_buf_is_valid(buf) and vim.b[buf].codediff_disk_path ~= nil
end

---@param source ComparisonSource
---@param previous number? Existing presentation buffer, e.g. during a layout toggle
---@return number
function M.prepare_buffer(source, previous)
  if source.kind == "buffer" then
    assert(source.bufnr and api.nvim_buf_is_valid(source.bufnr), "Comparison buffer no longer exists")
    vim.fn.bufload(source.bufnr)
    return source.bufnr
  end

  assert(source.kind == "disk" and source.path, "Invalid comparison source")
  local lines = M.read_disk(source.path)
  local buf = previous
  if not M.is_owned(buf) or vim.b[buf].codediff_disk_path ~= source.path.absolute then
    buf = api.nvim_create_buf(false, true)
    vim.bo[buf].buftype = "nofile"
    -- The original side can be hidden in inline layout without being destroyed.
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].swapfile = false
    vim.b[buf].codediff_disk_path = source.path.absolute
    api.nvim_buf_set_name(buf, "codediff-disk://" .. buf .. "/" .. source.path.absolute)
  end
  require("codediff.core.virtual_file").set_content(buf, lines, source.path.absolute)
  vim.bo[buf].modified = false
  return buf
end

return M
