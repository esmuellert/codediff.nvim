-- Integration tests for the public Lua API (require("codediff")) and CodeDiffRender event
local h = require("tests.support")

describe("codediff public API", function()
  local codediff
  local lifecycle
  local repo
  local render_events
  local augroup

  before_each(function()
    h.ensure_plugin_loaded()
    codediff = require("codediff")
    lifecycle = require("codediff.ui.lifecycle")
    codediff.setup({
      diff = { layout = "side-by-side" },
    })

    repo = h.create_temp_git_repo()
    repo.write_file("a.lua", { "line 1", "line 2", "line 3", "line 4", "line 5" })
    repo.write_file("b.lua", { "b1", "b2", "b3", "b4" })
    repo.git({ "add", "-A" })
    repo.git({ "commit", "-m", "initial commit" })

    -- Create unstaged changes in a.lua and b.lua
    repo.write_file("a.lua", { "line 1", "line 2 modified", "line 3", "line 4", "line 5" })
    repo.write_file("b.lua", { "b1", "b2", "b3 modified", "b4" })

    render_events = {}
    augroup = vim.api.nvim_create_augroup("TestPublicApiRender", { clear = true })
    vim.api.nvim_create_autocmd("User", {
      group = augroup,
      pattern = "CodeDiffRender",
      callback = function(ev)
        render_events[#render_events + 1] = vim.deepcopy(ev.data)
      end,
    })
  end)

  after_each(function()
    pcall(vim.api.nvim_del_augroup_by_id, augroup)
    lifecycle.cleanup_all()
    if repo then
      repo.cleanup()
    end
  end)

  describe("parse_url", function()
    it("parses valid codediff:/// URLs and rejects invalid ones", function()
      local parsed_head = codediff.parse_url("codediff:////tmp/my-repo///HEAD/lua/init.lua")
      assert.are.same({
        git_root = "/tmp/my-repo",
        revision = "HEAD",
        path = "lua/init.lua",
      }, parsed_head)

      local parsed_staged = codediff.parse_url("codediff:////tmp/my-repo///:0/src/main.lua")
      assert.are.same({
        git_root = "/tmp/my-repo",
        revision = ":0",
        path = "src/main.lua",
      }, parsed_staged)

      local parsed_sha = codediff.parse_url("codediff:////tmp/my-repo///deadbeef1234/file.txt")
      assert.are.same({
        git_root = "/tmp/my-repo",
        revision = "deadbeef1234",
        path = "file.txt",
      }, parsed_sha)

      assert.is_nil(codediff.parse_url("file:///tmp/foo.lua"))
      assert.is_nil(codediff.parse_url("not-a-url"))
      assert.is_nil(codediff.parse_url(nil))
    end)
  end)

  describe("non-session guards", function()
    it("returns nil/false/empty when current tab has no CodeDiff session", function()
      assert.is_nil(codediff.get_session())
      assert.are.same({}, codediff.get_files())
      assert.is_false(codediff.select_file("a.lua"))
      assert.is_false(codediff.jump_to({ line = 1 }))
      assert.is_false(codediff.set_keymap(nil, "n", "gx", function() end))
      assert.is_false(codediff.refresh())
    end)
  end)

  describe("open, get_session, get_files, select_file, jump_to, refresh, CodeDiffRender (side-by-side)", function()
    it("opens explorer via codediff.open, returns immutable snapshot, switches files, jumps, refreshes, and fires CodeDiffRender", function()
      local ok = codediff.open({ git_root = repo.dir, layout = "side-by-side" })
      assert.is_true(ok)

      local ready = vim.wait(6000, function()
        local snap = codediff.get_session()
        return snap ~= nil and snap.modified.path ~= nil and #snap.changes > 0 and #render_events >= 1
      end, 50)
      assert.is_true(ready, "CodeDiff session should become ready and emit CodeDiffRender")

      local snap = codediff.get_session()
      assert.is_not_nil(snap)
      assert.are.equal("side-by-side", snap.layout)
      assert.are.equal("explorer", snap.mode)
      assert.is_number(snap.tabpage)
      assert.is_number(snap.original.bufnr)
      assert.is_number(snap.original.winid)
      assert.is_number(snap.modified.bufnr)
      assert.is_number(snap.modified.winid)
      assert.is_nil(snap.result)
      assert.is_not_nil(snap.explorer)
      assert.is_number(snap.explorer.bufnr)
      assert.is_true(#snap.changes >= 1)

      -- Verify CodeDiffRender payload on initial open
      local first_ev = render_events[1]
      assert.are.equal(snap.tabpage, first_ev.tabpage)
      assert.are.equal(snap.modified.path, first_ev.path)
      assert.are.equal(snap.original.bufnr, first_ev.original_bufnr)
      assert.are.equal(snap.modified.bufnr, first_ev.modified_bufnr)
      assert.are.equal("side-by-side", first_ev.layout)

      -- Mutating snapshot must NOT mutate internal session state
      local orig_layout = snap.layout
      local orig_start = snap.changes[1].modified.start_line
      snap.layout = "inline"
      snap.changes[1].modified.start_line = 9999
      snap.changes[2] = { original = { start_line = 1, end_line = 1 }, modified = { start_line = 1, end_line = 1 } }
      snap.modified.bufnr = -1
      local snap2 = codediff.get_session(snap.tabpage)
      assert.are.equal(orig_layout, snap2.layout)
      assert.are.equal(orig_start, snap2.changes[1].modified.start_line)
      assert.are.equal(1, #snap2.changes)
      assert.is_true(snap2.modified.bufnr > 0)

      -- get_files returns copied list of unstaged files
      local files = codediff.get_files(snap.tabpage)
      assert.are.equal(2, #files)
      local paths = {}
      for _, f in ipairs(files) do
        paths[f.path] = f.group
      end
      assert.are.equal("unstaged", paths["a.lua"])
      assert.are.equal("unstaged", paths["b.lua"])
      files[1].path = "mutated.lua"
      local files2 = codediff.get_files(snap.tabpage)
      assert.is_true(files2[1].path ~= "mutated.lua")

      -- select_file returns false for unknown file
      assert.is_false(codediff.select_file("nonexistent.lua", { tabpage = snap.tabpage }))

      -- select_file switches to b.lua and emits CodeDiffRender
      local count_before_switch = #render_events
      assert.is_true(codediff.select_file("b.lua", { group = "unstaged", tabpage = snap.tabpage }))
      local switched = vim.wait(5000, function()
        local s = codediff.get_session(snap.tabpage)
        return s and s.modified.path == "b.lua" and #render_events > count_before_switch
      end, 50)
      assert.is_true(switched, "select_file should switch to b.lua and emit CodeDiffRender")
      assert.are.equal("b.lua", render_events[#render_events].path)

      -- jump_to on already-open file (original side)
      assert.is_true(codediff.jump_to({ side = "original", line = 2, col = 1, tabpage = snap.tabpage }))
      local s_cur = codediff.get_session(snap.tabpage)
      assert.are.equal(s_cur.original.winid, vim.api.nvim_get_current_win())
      assert.are.same({ 2, 1 }, vim.api.nvim_win_get_cursor(s_cur.original.winid))

      -- jump_to with a different path selects it and jumps once rendered
      assert.is_true(codediff.jump_to({
        path = "a.lua",
        group = "unstaged",
        side = "modified",
        line = 4,
        col = 2,
        tabpage = snap.tabpage,
      }))
      local jumped = vim.wait(5000, function()
        local s = codediff.get_session(snap.tabpage)
        if not s or s.modified.path ~= "a.lua" then
          return false
        end
        local cur = vim.api.nvim_win_get_cursor(s.modified.winid)
        return vim.api.nvim_get_current_win() == s.modified.winid and cur[1] == 4 and cur[2] == 2
      end, 50)
      assert.is_true(jumped, "jump_to with path should select a.lua and move cursor to line 4, col 2")

      -- refresh updates diff when file changes on disk and emits CodeDiffRender
      local count_before_refresh = #render_events
      repo.write_file("a.lua", { "line 1", "line 2 modified", "line 3", "line 4", "line 5 modified" })
      assert.is_true(codediff.refresh(snap.tabpage))
      local refreshed = vim.wait(5000, function()
        local s = codediff.get_session(snap.tabpage)
        return s and #s.changes == 2 and #render_events > count_before_refresh
      end, 50)
      assert.is_true(refreshed, "refresh should update hunks and emit CodeDiffRender")
    end)
  end)

  describe("inline mode", function()
    it("opens inline mode, switches files, refreshes, and emits CodeDiffRender with layout = 'inline'", function()
      assert.is_true(codediff.open({ git_root = repo.dir, layout = "inline" }))

      local ready = vim.wait(6000, function()
        local snap = codediff.get_session()
        return snap ~= nil and snap.layout == "inline" and snap.modified.path ~= nil and #snap.changes > 0 and #render_events >= 1
      end, 50)
      assert.is_true(ready, "inline session should become ready and emit CodeDiffRender")

      local snap = codediff.get_session()
      assert.are.equal("inline", snap.layout)
      assert.are.equal("inline", render_events[#render_events].layout)

      -- Switch file in inline mode
      local target_path = snap.modified.path == "a.lua" and "b.lua" or "a.lua"
      local count_before_switch = #render_events
      assert.is_true(codediff.select_file(target_path, { tabpage = snap.tabpage }))
      local switched = vim.wait(5000, function()
        local s = codediff.get_session(snap.tabpage)
        return s and s.modified.path == target_path and #render_events > count_before_switch
      end, 50)
      assert.is_true(switched, "inline select_file should emit CodeDiffRender")
      assert.are.equal("inline", render_events[#render_events].layout)
      assert.are.equal(target_path, render_events[#render_events].path)

      -- Refresh in inline mode
      local count_before_refresh = #render_events
      repo.write_file(target_path, { "x1", "x2", "x3", "x4", "x5" })
      assert.is_true(codediff.refresh(snap.tabpage))
      local refreshed = vim.wait(5000, function()
        return #render_events > count_before_refresh
      end, 50)
      assert.is_true(refreshed, "inline refresh should emit CodeDiffRender")
      assert.are.equal("inline", render_events[#render_events].layout)
    end)
  end)

  describe("set_keymap", function()
    it("registers a tab-scoped keymap and cleans it up when the CodeDiff tab closes", function()
      -- Pre-open the real file in tab 1 with an existing buffer-local keymap
      vim.cmd("edit " .. vim.fn.fnameescape(repo.dir .. "/a.lua"))
      local real_buf = vim.api.nvim_get_current_buf()
      local prior_called = false
      vim.keymap.set("n", "<leader>z", function()
        prior_called = true
      end, { buffer = real_buf })

      assert.is_true(codediff.open({ git_root = repo.dir, path = "a.lua", mode = "file", original_revision = "HEAD" }))
      local ready = vim.wait(6000, function()
        local snap = codediff.get_session()
        return snap ~= nil and snap.modified.bufnr == real_buf and #snap.changes > 0
      end, 50)
      assert.is_true(ready)

      local snap = codediff.get_session()
      local api_called = false
      assert.is_true(codediff.set_keymap(snap.tabpage, "n", "<leader>z", function()
        api_called = true
      end))

      vim.api.nvim_set_current_win(snap.modified.winid)
      local keys = vim.api.nvim_replace_termcodes("<leader>z", true, false, true)
      vim.api.nvim_feedkeys(keys, "x", false)
      assert.is_true(api_called)
      assert.is_false(prior_called)

      -- Close CodeDiff tab and verify prior keymap is restored on real_buf
      lifecycle.close(snap.tabpage)
      vim.api.nvim_set_current_buf(real_buf)
      api_called = false
      vim.api.nvim_feedkeys(keys, "x", false)
      assert.is_false(api_called)
      assert.is_true(prior_called)
    end)
  end)

  describe("downstream companion plugin workflows", function()
    it("Neogit pattern: 2-revision comparison and working-tree explorer focused on a specific path", function()
      -- Commit current changes so HEAD~1..HEAD has a.lua and b.lua
      repo.git({ "add", "-A" })
      repo.git({ "commit", "-m", "second commit" })

      -- 1) 2-revision comparison focused on b.lua
      assert.is_true(codediff.open({
        git_root = repo.dir,
        original_revision = "HEAD~1",
        modified_revision = "HEAD",
        path = "b.lua",
      }))

      local ready = vim.wait(6000, function()
        local snap = codediff.get_session()
        return snap ~= nil and snap.modified.path == "b.lua" and #snap.changes > 0
      end, 50)
      assert.is_true(ready, "2-revision open with path should focus b.lua")

      local snap = codediff.get_session()
      assert.is_not_nil(snap.original.revision)
      assert.is_not_nil(snap.modified.revision)
      assert.are_not.equal("WORKING", snap.modified.revision)
      assert.is_true(vim.api.nvim_buf_is_valid(snap.original.bufnr))
      assert.is_true(vim.api.nvim_buf_is_valid(snap.modified.bufnr))
      assert.are.equal("b.lua", snap.original.path)
      assert.are.equal("b.lua", snap.modified.path)

      lifecycle.close(snap.tabpage)

      -- 2) Working-tree explorer focused on b.lua
      repo.write_file("a.lua", { "line 1", "line 2 wt", "line 3", "line 4", "line 5" })
      repo.write_file("b.lua", { "b1", "b2", "b3 wt", "b4" })

      assert.is_true(codediff.open({
        git_root = repo.dir,
        path = "b.lua",
      }))

      local wt_ready = vim.wait(6000, function()
        local s = codediff.get_session()
        return s ~= nil and s.modified.path == "b.lua" and #s.changes > 0
      end, 50)
      assert.is_true(wt_ready, "working-tree open with path should focus b.lua")

      local wt_snap = codediff.get_session()
      assert.are.equal("explorer", wt_snap.mode)
      assert.are.equal("b.lua", wt_snap.modified.path)
      assert.is_true(vim.api.nvim_buf_is_valid(wt_snap.original.bufnr))
      assert.is_true(vim.api.nvim_buf_is_valid(wt_snap.modified.bufnr))
    end)

    it("review.nvim / atlas.nvim pattern: CodeDiffRender extmarks and persistent tab keymap across file switches", function()
      local ns = vim.api.nvim_create_namespace("TestDownstreamReviewExtmarks")
      local render_calls = 0

      vim.api.nvim_create_autocmd("User", {
        group = augroup,
        pattern = "CodeDiffRender",
        callback = function(ev)
          local snap = codediff.get_session(ev.data.tabpage)
          if not snap or #snap.changes == 0 then
            return
          end
          render_calls = render_calls + 1
          local line = snap.changes[1].modified.start_line - 1
          vim.api.nvim_buf_set_extmark(snap.modified.bufnr, ns, line, 0, {
            virt_text = { { " [review comment]", "Comment" } },
          })
        end,
      })

      assert.is_true(codediff.open({ git_root = repo.dir, layout = "side-by-side" }))
      local ready = vim.wait(6000, function()
        local snap = codediff.get_session()
        return snap ~= nil and snap.modified.path ~= nil and #snap.changes > 0 and render_calls >= 1
      end, 50)
      assert.is_true(ready)

      local snap = codediff.get_session()
      local marks1 = vim.api.nvim_buf_get_extmarks(snap.modified.bufnr, ns, 0, -1, {})
      assert.are.equal(1, #marks1, "initial render should place extmark on modified buffer")

      -- Register custom keymap via codediff.set_keymap
      local custom_keymap_hits = 0
      assert.is_true(codediff.set_keymap(snap.tabpage, "n", "<leader>r", function()
        custom_keymap_hits = custom_keymap_hits + 1
      end))

      vim.api.nvim_set_current_win(snap.modified.winid)
      local keys = vim.api.nvim_replace_termcodes("<leader>r", true, false, true)
      vim.api.nvim_feedkeys(keys, "x", false)
      assert.are.equal(1, custom_keymap_hits)

      -- Switch file via select_file: CodeDiffRender should fire again and custom keymap should still work
      local target = snap.modified.path == "a.lua" and "b.lua" or "a.lua"
      local calls_before_switch = render_calls
      assert.is_true(codediff.select_file(target, { group = "unstaged", tabpage = snap.tabpage }))
      local switched = vim.wait(5000, function()
        local s = codediff.get_session(snap.tabpage)
        return s and s.modified.path == target and render_calls > calls_before_switch
      end, 50)
      assert.is_true(switched, "select_file should fire CodeDiffRender for new file")

      local snap2 = codediff.get_session(snap.tabpage)
      local marks2 = vim.api.nvim_buf_get_extmarks(snap2.modified.bufnr, ns, 0, -1, {})
      assert.are.equal(1, #marks2, "extmark should be placed on newly switched modified buffer")

      vim.api.nvim_set_current_win(snap2.modified.winid)
      vim.api.nvim_feedkeys(keys, "x", false)
      assert.are.equal(2, custom_keymap_hits, "custom keymap should remain active after switching files")

      -- Refresh: CodeDiffRender should fire again with updated path/buffer
      local calls_before_refresh = render_calls
      repo.write_file(target, { "r1", "r2 modified", "r3", "r4", "r5" })
      assert.is_true(codediff.refresh(snap.tabpage))
      local refreshed = vim.wait(5000, function()
        return render_calls > calls_before_refresh
      end, 50)
      assert.is_true(refreshed, "refresh should fire CodeDiffRender again")

      local snap3 = codediff.get_session(snap.tabpage)
      local marks3 = vim.api.nvim_buf_get_extmarks(snap3.modified.bufnr, ns, 0, -1, {})
      assert.is_true(#marks3 >= 1, "extmark should be re-applied after refresh")

      -- Close tab and verify custom keymap is cleaned up
      local mod_buf = snap3.modified.bufnr
      lifecycle.close(snap.tabpage)
      if vim.api.nvim_buf_is_valid(mod_buf) then
        vim.api.nvim_set_current_buf(mod_buf)
        vim.api.nvim_feedkeys(keys, "x", false)
        assert.are.equal(2, custom_keymap_hits, "custom keymap should be cleaned up after tab close")
      end
    end)

    it("ghlite.nvim pattern: parses live codediff:/// original buffer name matching the session", function()
      assert.is_true(codediff.open({
        git_root = repo.dir,
        original_revision = "HEAD",
        path = "a.lua",
        mode = "file",
      }))

      local ready = vim.wait(6000, function()
        local snap = codediff.get_session()
        return snap ~= nil and snap.original.bufnr ~= nil and vim.api.nvim_buf_is_valid(snap.original.bufnr)
      end, 50)
      assert.is_true(ready)

      local snap = codediff.get_session()
      local orig_name = vim.api.nvim_buf_get_name(snap.original.bufnr)
      assert.is_truthy(orig_name:match("^codediff:///"))

      local parsed = codediff.parse_url(orig_name)
      assert.is_not_nil(parsed)
      assert.are.equal(snap.git_root, parsed.git_root)
      assert.are.equal(snap.original.revision, parsed.revision)
      assert.are.equal(snap.original.path, parsed.path)
    end)

    it("ibhagwan / gitsigns-style guard pattern: get_session() returns snapshot in CodeDiff tab and nil in regular tab", function()
      assert.is_true(codediff.open({ git_root = repo.dir }))
      local ready = vim.wait(6000, function()
        return codediff.get_session() ~= nil
      end, 50)
      assert.is_true(ready)

      local diff_tab = vim.api.nvim_get_current_tabpage()
      local snap = codediff.get_session()
      assert.is_not_nil(snap)
      assert.are.equal(diff_tab, snap.tabpage)

      -- Switch to a regular non-CodeDiff tab
      vim.cmd("tabnew")
      local regular_tab = vim.api.nvim_get_current_tabpage()
      assert.are_not.equal(diff_tab, regular_tab)
      assert.is_nil(codediff.get_session())

      -- Switching back returns the valid snapshot
      vim.api.nvim_set_current_tabpage(diff_tab)
      assert.is_not_nil(codediff.get_session())

      vim.api.nvim_set_current_tabpage(regular_tab)
      vim.cmd("tabclose")
    end)
  end)

  describe("open modes (staged and history)", function()
    it("opens staged-only explorer with staged = true", function()
      repo.git({ "add", "a.lua" })
      assert.is_true(codediff.open({ git_root = repo.dir, staged = true }))

      local ready = vim.wait(6000, function()
        local snap = codediff.get_session()
        return snap ~= nil and snap.modified.revision == ":0"
      end, 50)
      assert.is_true(ready)

      local files = codediff.get_files()
      assert.are.equal(1, #files)
      assert.are.equal("a.lua", files[1].path)
      assert.are.equal("staged", files[1].group)
    end)

    it("opens history mode with mode = 'history'", function()
      assert.is_true(codediff.open({ git_root = repo.dir, mode = "history" }))

      local ready = vim.wait(6000, function()
        local snap = codediff.get_session()
        return snap ~= nil and snap.mode == "history"
      end, 50)
      assert.is_true(ready)
    end)
  end)
end)
