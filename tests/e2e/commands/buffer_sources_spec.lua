local h = require("tests.support.e2e")
local support = require("tests.support")

for _, layout in ipairs({ "side-by-side", "inline" }) do
  describe("buffer comparisons / " .. layout, function()
    local screen, directory

    before_each(function()
      directory = support.create_temp_dir()
      screen = h.screen("files", layout)
    end)

    after_each(function()
      local ok, err = pcall(h.close, screen)
      vim.fn.delete(directory, "rf")
      assert(ok, err)
    end)

    local function ready()
      screen:await(function()
        h.assert_no_errors(screen)
        return screen:exec([[
          local s = refresh_session()
          return s and s.stored_diff_result and s.refresh and not s.refresh.loading
        ]])
      end, "buffer comparison did not become ready")
      h.idle(screen)
    end

    local function toggle()
      h.action(screen, "view", "toggle_layout")
      ready()
    end

    local function open_buffers(exit_on_close)
      local buffers = screen:exec([[
        local exit_on_close = ...
        local a = vim.api.nvim_create_buf(true, false)
        local b = vim.api.nvim_create_buf(true, false)
        vim.api.nvim_buf_set_lines(a, 0, -1, false, { 'unsaved left' })
        vim.api.nvim_buf_set_lines(b, 0, -1, false, { 'unsaved right' })
        vim.api.nvim_set_current_buf(b)
        vim.cmd('CodeDiff buffer ' .. a .. ' ' .. b .. (exit_on_close and ' --exit-on-close' or ''))
        refresh_test.tab = vim.api.nvim_get_current_tabpage()
        return { a, b }
      ]], { exit_on_close or false })
      ready()
      screen:exec([[
        refresh_test.controller = refresh_session().refresh
        refresh_test.closes = 0
        local tab = refresh_test.tab
        vim.api.nvim_create_autocmd('User', {
          pattern = 'CodeDiffClose',
          callback = function(event)
            if event.data.tabpage == tab then refresh_test.closes = refresh_test.closes + 1 end
          end,
        })
      ]])
      return buffers
    end

    local function expect_closed()
      screen:await(function()
        h.assert_no_errors(screen)
        return screen:exec([[
          return not vim.api.nvim_tabpage_is_valid(refresh_test.tab) and refresh_session() == nil
        ]])
      end, "removing the comparison input did not close its tab")
      h.idle(screen)
    end

    for _, command in ipairs({ "bunload", "bdelete", "bwipeout" }) do
      it("closes on " .. command .. " of either live input and preserves the other buffer", function()
        for removed = 1, 2 do
          local buffers = open_buffers()
          -- Closing the last window of the remaining modified buffer must hide it.
          screen:exec("vim.o.hidden = false")
          screen:command(command .. "! " .. buffers[removed])
          expect_closed()
          assert.same({ true, true, removed == 1 and "unsaved right" or "unsaved left", true, 1 }, screen:exec([[
            local buf = ...
            return { vim.api.nvim_buf_is_valid(buf), vim.api.nvim_buf_is_loaded(buf),
              vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1],
              refresh_test.controller.closed, refresh_test.closes }
          ]], { buffers[3 - removed] }))
          assert.is_false(screen:exec("return vim.api.nvim_buf_is_loaded(...)", { buffers[removed] }))
          screen:exec("vim.o.hidden = true")
        end
      end)
    end

    it("closes disk comparisons when their live input is unloaded and deletes the disk snapshot", function()
      local file = directory .. "/saved.txt"
      vim.fn.writefile({ "saved text" }, file)
      screen:exec([[
        vim.api.nvim_create_buf(true, false)
        vim.cmd('edit ' .. vim.fn.fnameescape(...))
        vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'unsaved text' })
        vim.cmd('CodeDiff disk')
        refresh_test.tab = vim.api.nvim_get_current_tabpage()
      ]], { file })
      ready()
      local panes = h.panes(screen)
      screen:command("bunload! " .. panes.modified.buf)
      expect_closed()
      assert.is_false(screen:exec("return vim.api.nvim_buf_is_valid(...)", { panes.original.buf }))
    end)

    it("closes every comparison using an unloaded input while preserving the current unrelated tab", function()
      local buffers = open_buffers()
      local tabs = screen:exec([[
        local a, b = ...
        local first = refresh_test.tab
        vim.cmd('CodeDiff buffer ' .. b .. ' ' .. a)
        refresh_test.tab = vim.api.nvim_get_current_tabpage()
        return { first, refresh_test.tab }
      ]], buffers)
      ready()
      screen:command("tabnew")
      local current = screen:exec("return vim.api.nvim_get_current_tabpage()")
      screen:command("bunload! " .. buffers[1])
      expect_closed()
      assert.same({ false, false, current, "unsaved right" }, screen:exec([[
        local first, buf = ...
        return { vim.api.nvim_tabpage_is_valid(first),
          require('codediff.ui.lifecycle').get_session(first) ~= nil,
          vim.api.nvim_get_current_tabpage(), vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1] }
      ]], { tabs[1], buffers[2] }))
    end)

    it("keeps a comparison open when :edit! reloads its live input or an unrelated buffer is removed", function()
      local file = directory .. "/reload.txt"
      vim.fn.writefile({ "saved text" }, file)
      screen:exec([[
        vim.cmd('edit ' .. vim.fn.fnameescape(...))
        vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'unsaved text' })
        vim.cmd('CodeDiff disk')
        refresh_test.tab = vim.api.nvim_get_current_tabpage()
      ]], { file })
      ready()
      screen:command("edit!")
      h.expect_lines(screen, "modified", { "saved text" })
      screen:exec([[
        local unrelated = vim.api.nvim_create_buf(true, false)
        vim.api.nvim_buf_delete(unrelated, { force = true })
      ]])
      h.idle(screen)
      assert.is_true(screen:exec("return vim.api.nvim_tabpage_is_valid(refresh_test.tab) and refresh_session() ~= nil"))
    end)

    it("leaves a replacement tab when the last comparison loses its input, even with --exit-on-close", function()
      local buffers = open_buffers(true)
      screen:command("tabonly!")
      screen:command("bunload! " .. buffers[1])
      expect_closed()
      assert.same({ 1, "unsaved right" }, screen:exec([[
        return { #vim.api.nvim_list_tabpages(), vim.api.nvim_buf_get_lines(..., 0, -1, false)[1] }
      ]], { buffers[2] }))
    end)

    it("compares unnamed buffers, follows edits on both sides and preserves them on close (#51)", function()
      local buffers = screen:exec([[
        local a = vim.api.nvim_create_buf(true, false)
        local b = vim.api.nvim_create_buf(true, false)
        vim.api.nvim_buf_set_lines(a, 0, -1, false, { 'header', 'left', 'tail' })
        vim.api.nvim_buf_set_lines(b, 0, -1, false, { 'header', 'right', 'tail' })
        vim.bo[a].filetype = 'text'
        vim.api.nvim_set_current_buf(a)
        vim.api.nvim_set_current_buf(b)
        refresh_test.buffers = { a, b }
        vim.cmd('CodeDiff buffer # %')
        refresh_test.tab = vim.api.nvim_get_current_tabpage()
        return { a, b }
      ]])
      ready()
      assert.equals(buffers[1], h.panes(screen).original.buf)
      assert.equals(buffers[2], h.panes(screen).modified.buf)
      h.expect_lines(screen, "original", { "header", "left", "tail" })
      h.expect_lines(screen, "modified", { "header", "right", "tail" })

      h.focus(screen, "modified", 2)
      h.feed(screen, "ccright edited<Esc>")
      h.expect_text(screen, "modified", "right edited")
      screen:command("tabprevious")
      screen:command("buffer " .. buffers[1])
      h.feed(screen, "2Gccleft edited<Esc>")
      screen:command("tabnext")
      h.expect_lines(screen, "original", { "header", "left edited", "tail" })

      toggle()
      toggle()
      assert.equals(buffers[1], h.panes(screen).original.buf)
      assert.equals(buffers[2], h.panes(screen).modified.buf)
      h.expect_lines(screen, "original", { "header", "left edited", "tail" })
      h.expect_text(screen, "modified", "right edited")

      if layout == "side-by-side" then
        h.action(screen, "view", "diff_get", "original", 2)
        h.expect_lines(screen, "original", { "header", "right edited", "tail" })
        h.feed(screen, "u")
        h.expect_lines(screen, "original", { "header", "left edited", "tail" })
        h.action(screen, "view", "diff_put", "original", 2)
        h.expect_lines(screen, "modified", { "header", "left edited", "tail" })
        h.focus(screen, "modified", 2)
        h.feed(screen, "u")
        h.expect_lines(screen, "modified", { "header", "right edited", "tail" })
      end

      screen:command("CodeDiff")
      assert.same({ true, true, "text", true, true }, screen:exec([[
        local a, b = unpack(refresh_test.buffers)
        return { vim.api.nvim_buf_is_valid(a), vim.api.nvim_buf_is_valid(b),
          vim.bo[a].filetype, vim.bo[a].modified, vim.bo[b].modified }
      ]]))
      assert.same({ "header", "right edited", "tail" }, screen:exec([[
        return vim.api.nvim_buf_get_lines(refresh_test.buffers[2], 0, -1, false)
      ]]))
    end)

    it("keeps disk and memory independent through hunk actions, saving and external changes", function()
      local file = directory .. "/文件 name.txt"
      vim.fn.writefile({ "header", "saved", "tail" }, file)
      screen:exec([[
        local file = ...
        vim.cmd('edit ' .. vim.fn.fnameescape(file))
        refresh_test.user_buf = vim.api.nvim_get_current_buf()
      ]], { file })
      h.feed(screen, "2Gccunsaved<Esc>")
      screen:command("CodeDiff disk")
      screen:exec("refresh_test.tab = vim.api.nvim_get_current_tabpage()")
      ready()
      local panes = h.panes(screen)
      assert.is_not.equal(panes.original.buf, panes.modified.buf)
      h.expect_lines(screen, "original", { "header", "saved", "tail" })
      h.expect_lines(screen, "modified", { "header", "unsaved", "tail" })
      assert.same({ true, false }, screen:exec([[
        local buf = refresh_session().original_bufnr
        return { vim.bo[buf].readonly, vim.bo[buf].modifiable }
      ]]))

      h.action(screen, "view", "diff_get", "modified", 2)
      h.expect_lines(screen, "modified", { "header", "saved", "tail" })
      h.feed(screen, "u")
      h.expect_lines(screen, "modified", { "header", "unsaved", "tail" })
      if layout == "side-by-side" then
        h.action(screen, "view", "diff_put", "modified", 2)
        assert.same({ "header", "saved", "tail" }, vim.fn.readfile(file))
        h.expect_lines(screen, "original", { "header", "saved", "tail" })
      end

      screen:command("write")
      h.expect_lines(screen, "original", { "header", "unsaved", "tail" })
      screen:await(function()
        return screen:exec("return #refresh_session().stored_diff_result.changes == 0")
      end, "saving did not clear the diff")
      h.focus(screen, "modified", 2)
      h.feed(screen, "ccanother edit<Esc>")
      vim.fn.writefile({ "header", "external", "tail" }, file)
      h.expect_lines(screen, "original", { "header", "external", "tail" })
      h.expect_lines(screen, "modified", { "header", "another edit", "tail" })

      toggle()
      toggle()
      assert.equals(panes.modified.buf, h.panes(screen).modified.buf)
      assert.equals(panes.original.buf, h.panes(screen).original.buf)
      h.expect_lines(screen, "original", { "header", "external", "tail" })
      h.expect_lines(screen, "modified", { "header", "another edit", "tail" })
      screen:command("CodeDiff")
      assert.same({ true, false, "another edit" }, screen:exec([[
        local user, disk = ...
        return { vim.api.nvim_buf_is_valid(user), vim.api.nvim_buf_is_valid(disk),
          vim.api.nvim_buf_get_lines(user, 1, 2, false)[1] }
      ]], { panes.modified.buf, panes.original.buf }))
    end)

    it("compares an unnamed buffer with a specified disk file even when that file has unsaved edits", function()
      local file = directory .. "/other.txt"
      vim.fn.writefile({ "disk text" }, file)
      screen:exec([[
        local file = ...
        local other = vim.fn.bufadd(file)
        vim.fn.bufload(other)
        vim.api.nvim_buf_set_lines(other, 0, -1, false, { 'other unsaved text' })
        local current = vim.api.nvim_create_buf(true, false)
        vim.api.nvim_buf_set_lines(current, 0, -1, false, { 'current text' })
        vim.api.nvim_set_current_buf(current)
        refresh_test.other = other
        vim.cmd('CodeDiff disk ' .. vim.fn.fnameescape(file))
        refresh_test.tab = vim.api.nvim_get_current_tabpage()
      ]], { file })
      ready()
      h.expect_lines(screen, "original", { "disk text" })
      h.expect_lines(screen, "modified", { "current text" })
      vim.fn.writefile({ "new disk text" }, file)
      h.expect_lines(screen, "original", { "new disk text" })
      assert.same({ "other unsaved text" }, screen:exec([[
        return vim.api.nvim_buf_get_lines(refresh_test.other, 0, -1, false)
      ]]))
    end)

    it("keeps an empty readonly input intact across refresh and layout changes", function()
      local buf = screen:exec([[
        local a = vim.api.nvim_create_buf(true, false)
        local b = vim.api.nvim_create_buf(true, false)
        vim.api.nvim_buf_set_lines(b, 0, -1, false, { 'added' })
        vim.bo[a].readonly = true
        vim.bo[a].modifiable = false
        vim.api.nvim_set_current_buf(b)
        vim.cmd('CodeDiff buffer ' .. a .. ' ' .. b)
        refresh_test.tab = vim.api.nvim_get_current_tabpage()
        return a
      ]])
      ready()
      h.expect_lines(screen, "original", { "" })
      h.expect_lines(screen, "modified", { "added" })
      toggle()
      toggle()
      assert.equals(buf, h.panes(screen).original.buf)
      screen:command("CodeDiff")
      assert.same({ true, true, false }, screen:exec([[
        local buf = ...
        return { vim.api.nvim_buf_is_valid(buf), vim.bo[buf].readonly, vim.bo[buf].modifiable }
      ]], { buf }))
    end)
  end)
end

describe("buffer comparison validation", function()
  local screen
  before_each(function()
    screen = h.screen("files", "side-by-side")
  end)
  after_each(function()
    h.close(screen)
  end)

  it("rejects invalid inputs without opening a tab or modifying the current buffer", function()
    local results = screen:exec([[
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'keep this text' })
      local tabs = #vim.api.nvim_list_tabpages()
      local messages = {}
      for _, command in ipairs({ 'CodeDiff buffer', 'CodeDiff buffer % 999999',
        'CodeDiff buffer % %', 'CodeDiff disk', 'CodeDiff disk /missing/codediff-file',
        'CodeDiff buffer % 999999999999999999999999999999999999' }) do
        vim.cmd(command)
        assert(#vim.api.nvim_list_tabpages() == tabs)
        messages[#messages + 1] = refresh_test.errors[#refresh_test.errors]
      end
      refresh_test.errors = {}
      return { messages, vim.api.nvim_buf_get_lines(0, 0, -1, false) }
    ]])
    assert.equals(6, #results[1])
    assert.same({ "keep this text" }, results[2])
    assert.is_truthy(results[1][1]:find("Usage:", 1, true))
    assert.is_truthy(results[1][2]:find("Invalid buffer", 1, true))
    assert.is_truthy(results[1][3]:find("different buffers", 1, true))
    assert.is_truthy(results[1][4]:find("no file path", 1, true))
    assert.is_truthy(results[1][5]:find("Cannot read disk file", 1, true))
    assert.is_truthy(results[1][6]:find("Invalid buffer", 1, true))
  end)
end)
