-- Explorer window position and layout.
-- Verifies that :CodeDiff opens the explorer at the LEFTMOST column (not
-- between the diff panes) and that the diff panes appear to its right.

local h = require("tests.support")
h.ensure_plugin_loaded()

describe("Explorer window layout", function()
  local repo
  local original_statuscolumn
  local saved_opts

  before_each(function()
    original_statuscolumn = vim.o.statuscolumn
    saved_opts = nil
    vim.o.statuscolumn = "%s%=%l %C "
    require("codediff").setup({})
    repo = h.create_temp_git_repo()
    repo.write_file("file1.txt", { "line 1", "line 2" })
    repo.write_file("file2.txt", { "hello" })
    repo.git("add .")
    repo.git("commit -m initial")
    repo.write_file("file1.txt", { "line 1", "line 2 modified" })
    repo.write_file("file2.txt", { "hello world" })
    vim.cmd("edit " .. repo.path("file1.txt"))
  end)

  after_each(function()
    vim.o.statuscolumn = original_statuscolumn
    if saved_opts then
      for k, v in pairs(saved_opts) do
        vim.o[k] = v
      end
    end
    h.close_extra_tabs()
    if repo then
      repo.cleanup()
    end
  end)

  it("puts the explorer at column 0 with diff panes to its right", function()
    vim.cmd("CodeDiff")
    assert.is_true(h.wait_for_explorer(5000), "explorer window should appear")
    assert.is_true(h.wait_for_diff_ready(5000), "diff session should register")

    local explorer_win = h.find_window_by_filetype("codediff-explorer")
    assert.is_not_nil(explorer_win, "explorer window not found")
    assert.equal("", vim.wo[explorer_win].statuscolumn, "explorer should not inherit the user's status column")
    assert.equal(0, vim.fn.getwininfo(explorer_win)[1].textoff, "explorer rows should use the full window width")

    local wins = vim.api.nvim_tabpage_list_wins(0)
    assert.is_true(#wins >= 3, "expected at least 3 windows (explorer + 2 diff panes), got " .. #wins)

    -- Explorer must be leftmost.
    local explorer_col = vim.api.nvim_win_get_position(explorer_win)[2]
    assert.equal(0, explorer_col, "explorer should be at column 0 (leftmost), got " .. explorer_col)

    -- Reasonable width — not filling the whole screen.
    local explorer_width = vim.api.nvim_win_get_width(explorer_win)
    assert.is_true(explorer_width <= 60, "explorer should be a reasonable width, got " .. explorer_width)

    -- Every other window is to the right of the explorer.
    for _, w in ipairs(wins) do
      if w ~= explorer_win then
        local col = vim.api.nvim_win_get_position(w)[2]
        assert.is_true(col > explorer_col, "diff pane at column " .. col .. " should be right of explorer at column " .. explorer_col)
      end
    end
  end)

  it("keeps panel and diff pane window options local to their windows", function()
    saved_opts = {
      number = vim.o.number,
      list = vim.o.list,
      signcolumn = vim.o.signcolumn,
      wrap = vim.o.wrap,
    }
    vim.o.number = true
    vim.o.list = true
    vim.o.signcolumn = "yes"
    vim.o.wrap = true

    vim.cmd("CodeDiff")
    assert.is_true(h.wait_for_explorer(5000), "explorer window should appear")
    assert.is_true(h.wait_for_diff_ready(5000), "diff session should register")

    local explorer_win = h.find_window_by_filetype("codediff-explorer")
    assert.is_not_nil(explorer_win, "explorer window not found")
    assert.is_false(vim.wo[explorer_win].number)
    assert.equal("no", vim.wo[explorer_win].signcolumn)
    assert.is_false(vim.wo[explorer_win].wrap)

    vim.api.nvim_set_current_win(explorer_win)
    vim.cmd("tabnew " .. repo.path("file2.txt"))
    assert.is_true(vim.wo.number)
    assert.is_true(vim.wo.list)
    assert.equal("yes", vim.wo.signcolumn)
    assert.is_true(vim.wo.wrap)
  end)

  it("preserves resized explorer width when switching files (regression: #594)", function()
    local saved_columns = vim.o.columns
    vim.o.columns = 140

    -- Add an untracked file so switching exercises layout.arrange() across
    -- both single-pane and two-pane transitions.
    repo.write_file("file3_untracked.txt", { "new file" })

    vim.cmd("CodeDiff")
    assert.is_true(h.wait_for_explorer(5000), "explorer window should appear")
    assert.is_true(h.wait_for_diff_ready(5000), "diff session should register")

    local explorer_win = h.find_window_by_filetype("codediff-explorer")
    assert.is_not_nil(explorer_win, "explorer window not found")

    -- Resize explorer wider than default (40)
    local custom_width = 55
    vim.api.nvim_win_set_width(explorer_win, custom_width)
    assert.equal(custom_width, vim.api.nvim_win_get_width(explorer_win))

    local lifecycle = require("codediff.ui.lifecycle")
    local actions = require("codediff.ui.explorer.actions")
    local tabpage = vim.api.nvim_get_current_tabpage()
    local explorer = lifecycle.get_panel_view(tabpage)
    local session = lifecycle.get_session(tabpage)

    -- Cycle through all files in explorer (includes untracked single-pane -> two-pane)
    for _ = 1, 3 do
      local prev_file = explorer.data.current_file_path
      actions.navigate_next(explorer)
      local switched = vim.wait(5000, function()
        return explorer.data.current_file_path ~= prev_file
      end, 50)
      assert.is_true(switched, "should switch to next file")
      vim.wait(100)
      assert.equal(
        custom_width,
        vim.api.nvim_win_get_width(explorer_win),
        "explorer width should remain " .. custom_width .. " after switching to " .. tostring(explorer.data.current_file_path)
      )
    end

    -- When back on a two-pane file, diff panes should split remaining space equally
    if not session.single_pane then
      local orig_w = vim.api.nvim_win_get_width(session.original_win)
      local mod_w = vim.api.nvim_win_get_width(session.modified_win)
      assert.is_true(math.abs(orig_w - mod_w) <= 2, "diff panes should split remaining space equally (orig=" .. orig_w .. ", mod=" .. mod_w .. ")")
    end

    vim.o.columns = saved_columns
  end)
end)
