local source = require("codediff.core.source")
local path = require("codediff.core.path")
local support = require("tests.support")

describe("disk comparison inputs", function()
  local directory, buffers
  before_each(function()
    directory = support.create_temp_dir()
    buffers = {}
  end)
  after_each(function()
    for _, buf in ipairs(buffers) do
      if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_delete(buf, { force = true })
      end
    end
    vim.fn.delete(directory, "rf")
  end)

  it("decodes BOM/CRLF at a Unicode path independently of the modified file buffer", function()
    local file = directory .. "/文件 name.txt"
    vim.fn.writefile({ "\239\187\191开始\r", "结束\r" }, file)
    local buf = vim.fn.bufadd(file)
    buffers[#buffers + 1] = buf
    vim.fn.bufload(buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "unsaved" })
    local current = vim.api.nvim_get_current_buf()
    local tick = vim.api.nvim_buf_get_changedtick(buf)
    assert.same({ "开始", "结束" }, source.read_disk(path.make_ref(file)))
    assert.equals(current, vim.api.nvim_get_current_buf())
    assert.equals(tick, vim.api.nvim_buf_get_changedtick(buf))
    assert.same({ "unsaved" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  end)

  it("uses Neovim's encoding detection for UTF-16 files", function()
    local file = directory .. "/utf16.txt"
    -- UTF-16LE BOM followed by alpha, CRLF and beta, without a final newline.
    vim.fn.writefile(vim.fn.list2blob({ 255, 254, 177, 3, 13, 0, 10, 0, 178, 3 }), file)
    assert.same({ "α", "β" }, source.read_disk(path.make_ref(file)))
  end)

  it("preserves empty lines without adding a line for the final newline", function()
    local file = directory .. "/empty.txt"
    vim.fn.writefile({}, file)
    assert.same({ "" }, source.read_disk(path.make_ref(file)))
    vim.fn.writefile({ "", "text", "" }, file)
    assert.same({ "", "text", "" }, source.read_disk(path.make_ref(file)))
    vim.fn.writefile({ "no final newline" }, file, "b")
    assert.same({ "no final newline" }, source.read_disk(path.make_ref(file)))
  end)

  it("reports read failures without leaving temporary buffers behind", function()
    local before = vim.api.nvim_list_bufs()
    assert.is_false(pcall(source.read_disk, path.make_ref(directory .. "/missing.txt")))
    assert.same(before, vim.api.nvim_list_bufs())
  end)
end)
