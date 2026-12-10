-- Comparisons that explicitly select live buffers or on-disk content.
local M = {}
local api = vim.api
local path = require("codediff.core.path")

local function resolve_buffer(arg)
  local buf
  if arg == "%" then
    buf = api.nvim_get_current_buf()
  elseif arg == "#" then
    buf = vim.fn.bufnr("#")
  elseif arg and arg:match("^%d+$") then
    buf = tonumber(arg)
    if buf == 0 then
      buf = api.nvim_get_current_buf()
    end
  end
  if not buf or buf < 0 or buf > 2147483647 or not api.nvim_buf_is_valid(buf) then
    vim.notify("Invalid buffer: " .. tostring(arg), vim.log.levels.ERROR)
    return
  end
  local bt = vim.bo[buf].buftype
  if bt ~= "" and bt ~= "nofile" and bt ~= "nowrite" then
    vim.notify("Cannot compare a " .. bt .. " buffer", vim.log.levels.ERROR)
    return
  end
  return buf
end

local function buffer_path(buf)
  return vim.bo[buf].buftype == "" and path.make_ref(api.nvim_buf_get_name(buf)) or path.empty()
end

function M.run(a, b, opts)
  if not a or not b then
    vim.notify("Usage: :CodeDiff buffer <bufnr1> <bufnr2> (% = current, # = alternate)", vim.log.levels.ERROR)
    return
  end
  local original = resolve_buffer(a)
  if not original then
    return
  end
  local modified = resolve_buffer(b)
  if not modified then
    return
  end
  if original == modified then
    vim.notify("Choose two different buffers to compare", vim.log.levels.ERROR)
    return
  end
  require("codediff.ui.view").create({
    original = buffer_path(original),
    modified = buffer_path(modified),
    original_source = { kind = "buffer", bufnr = original },
    modified_source = { kind = "buffer", bufnr = modified },
    layout = opts.layout,
    exit_on_close = opts.exit_on_close,
  })
end

function M.disk(file, opts)
  local buf = resolve_buffer("%")
  if not buf then
    return
  end
  if file then
    file = require("codediff.commands.parse").expand_arg_path(file)
  else
    file = vim.bo[buf].buftype == "" and api.nvim_buf_get_name(buf) or ""
  end
  if file == "" then
    vim.notify("Current buffer has no file path. Use :CodeDiff disk <file>", vim.log.levels.ERROR)
    return
  end
  local ref = path.make_ref(file)
  if vim.fn.filereadable(ref.absolute) ~= 1 then
    vim.notify("Cannot read disk file: " .. ref.absolute, vim.log.levels.ERROR)
    return
  end
  require("codediff.ui.view").create({
    original = ref,
    modified = buffer_path(buf),
    original_source = { kind = "disk", path = ref },
    modified_source = { kind = "buffer", bufnr = buf },
    layout = opts.layout,
    exit_on_close = opts.exit_on_close,
  })
end

return M
