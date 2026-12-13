-- Regression tests for Neovim's native scrollbind in CodeDiff-shaped panes.

local function make_window(lines, filler_count)
  vim.cmd("enew")
  local bufnr = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.wo.wrap = false

  if filler_count and filler_count > 0 then
    local namespace = vim.api.nvim_create_namespace("scrollbind_test")
    local virt_lines = {}
    for i = 1, filler_count do
      virt_lines[i] = { { string.format("filler %02d", i), "Comment" } }
    end
    vim.api.nvim_buf_set_extmark(bufnr, namespace, 19, 0, { virt_lines = virt_lines })
  end

  return vim.api.nvim_get_current_win()
end

local function make_content(prefix, count)
  local lines = {}
  for i = 1, count do
    lines[i] = string.format("%s%03d", prefix, i)
  end
  return lines
end

local function topline(win)
  return vim.api.nvim_win_call(win, function()
    return vim.fn.line("w0")
  end)
end

describe("native scrollbind", function()
  local original_lines

  before_each(function()
    original_lines = vim.o.lines
    vim.o.lines = 16
    vim.cmd("tabnew")
  end)

  after_each(function()
    vim.o.lines = original_lines
    pcall(vim.cmd, "tabclose!")
  end)

  it("enables native scrollbind on both side-by-side panes", function()
    local left = make_window({ "left" })
    vim.cmd("rightbelow vsplit")
    local right = make_window({ "right" })

    require("codediff.ui.view.render").establish_scrollbind(left, right, vim.api.nvim_win_get_buf(left), vim.api.nvim_win_get_buf(right), { changes = {} }, { 1, 0 }, { 1, 0 })

    assert.is_true(vim.wo[left].scrollbind)
    assert.is_true(vim.wo[right].scrollbind)
  end)

  describe("leading virt_lines_above alignment", function()
    local function assert_aligned_after_scroll(orig_lines, mod_lines, check_orig, check_mod)
      local left = make_window(orig_lines)
      vim.cmd("rightbelow vsplit")
      local right = make_window(mod_lines)
      local left_buf = vim.api.nvim_win_get_buf(left)
      local right_buf = vim.api.nvim_win_get_buf(right)

      require("codediff.ui.view.render").compute_and_render(left_buf, right_buf, orig_lines, mod_lines, true, false, left, right, true)

      vim.api.nvim_set_current_win(right)
      vim.api.nvim_win_set_cursor(right, { check_mod, 0 })
      vim.cmd("normal! zz")
      vim.cmd("redraw")

      local orig_pos = vim.fn.screenpos(left, check_orig, 1)
      local mod_pos = vim.fn.screenpos(right, check_mod, 1)
      assert.is_true(orig_pos.row > 0, "expected original line " .. check_orig .. " to be visible")
      assert.is_true(mod_pos.row > 0, "expected modified line " .. check_mod .. " to be visible")
      assert.are.equal(mod_pos.row, orig_pos.row)
    end

    it("aligns panes when a modified hunk at line 1 places virt_lines_above on original", function()
      local orig = { "header_old_line" }
      local mod = { "inc_1", "inc_2", "inc_3", "header_new_line" }
      for _, line in ipairs(make_content("common", 50)) do
        orig[#orig + 1] = line
        mod[#mod + 1] = line
      end

      assert_aligned_after_scroll(orig, mod, 30, 33)
    end)

    it("aligns panes when a modified hunk at line 1 places virt_lines_above on modified", function()
      local orig = { "del_1", "del_2", "del_3", "header_old_line" }
      local mod = { "header_new_line" }
      for _, line in ipairs(make_content("common", 50)) do
        orig[#orig + 1] = line
        mod[#mod + 1] = line
      end

      assert_aligned_after_scroll(orig, mod, 33, 30)
    end)

    it("aligns panes when leading modified-hunk fillers exceed viewport height", function()
      local orig = { "header_old_line" }
      local mod = make_content("inc", 30)
      mod[#mod + 1] = "header_new_line"
      for _, line in ipairs(make_content("common", 50)) do
        orig[#orig + 1] = line
        mod[#mod + 1] = line
      end

      assert_aligned_after_scroll(orig, mod, 30, 60)
    end)

    it("aligns panes when leading pure insertion fillers exceed viewport height", function()
      local orig = make_content("common", 50)
      local mod = make_content("inc", 30)
      for _, line in ipairs(make_content("common", 50)) do
        mod[#mod + 1] = line
      end

      assert_aligned_after_scroll(orig, mod, 30, 60)
    end)

    it("aligns panes when the entire file is a single modified hunk with leading fillers", function()
      local orig = { "header_old_line" }
      local mod = { "inc_1", "inc_2", "inc_3", "header_new_line" }

      assert_aligned_after_scroll(orig, mod, 1, 4)
    end)

    it("preserves alignment at line 1 when scrolloff is non-zero", function()
      local saved_scrolloff = vim.o.scrolloff
      vim.o.scrolloff = 4
      local ok, err = pcall(function()
        local orig = { "header_old_line" }
        local mod = { "inc_1", "inc_2", "inc_3", "header_new_line" }
        for _, line in ipairs(make_content("common", 50)) do
          orig[#orig + 1] = line
          mod[#mod + 1] = line
        end

        assert_aligned_after_scroll(orig, mod, 30, 33)
      end)
      vim.o.scrolloff = saved_scrolloff
      if not ok then
        error(err)
      end
    end)
  end)

  it("keeps scrolling monotonic through a full-screen filler block", function()
    -- Neovim reverted #41519 in 0c9012f; version 0.13 alone no longer
    -- guarantees this upstream behavior. Keep the strict repro opt-in for
    -- builds carrying its replacement, rather than hiding oscillation here.
    if vim.env.CODEDIFF_TEST_UPSTREAM_SCROLLBIND ~= "1" then
      pending("Neovim #41519 was reverted; opt in with CODEDIFF_TEST_UPSTREAM_SCROLLBIND=1 on a fixed build")
    end

    local left = make_window(make_content("C", 60), 30)
    vim.cmd("rightbelow vsplit")
    local right_lines = make_content("C", 20)
    for i = 1, 30 do
      right_lines[#right_lines + 1] = string.format("I%03d", i)
    end
    for i = 21, 60 do
      right_lines[#right_lines + 1] = string.format("C%03d", i)
    end
    local right = make_window(right_lines)

    vim.wo[left].scrollbind = true
    vim.wo[right].scrollbind = true
    vim.api.nvim_set_current_win(right)
    vim.cmd("syncbind")

    local previous = 0
    local max_backjump = 0
    for _ = 1, 40 do
      vim.cmd("normal! \5")
      local current = topline(left)
      if current < previous then
        max_backjump = math.max(max_backjump, previous - current)
      end
      previous = current
    end

    assert.is_true(max_backjump <= 1, "native scrollbind must not oscillate; max backward jump was " .. max_backjump)
  end)
end)
