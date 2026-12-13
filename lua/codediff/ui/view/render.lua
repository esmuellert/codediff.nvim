-- Diff computation and rendering for diff view
local compat = require("codediff.core.compat")

local M = {}

local core = require("codediff.ui.core")
local config = require("codediff.config")
local diff_module = require("codediff.core.diff")
local cursor_util = require("codediff.ui.view.cursor")

--- Count virtual lines anchored above line 1 in `buf` (pure insertions/deletions, modified hunks,
--- or moved-block annotations).
--- @param buf number
--- @return number
local function count_top_virt_lines(buf)
  local count = 0
  local marks = vim.api.nvim_buf_get_extmarks(buf, -1, { 0, 0 }, { 0, -1 }, { details = true, type = "virt_lines" })
  for _, mark in ipairs(marks) do
    local details = mark[4]
    if details.virt_lines_above then
      count = count + #details.virt_lines
    end
  end
  return count
end

--- Establish native scrollbind between two windows, accounting for any virtual
--- lines anchored above line 1.
--- @param orig_win number
--- @param mod_win number
--- @param orig_buf number
--- @param mod_buf number
--- @param lines_diff table: diff result with .changes
--- @param orig_cursor table|nil: {line, col} to restore on original side
--- @param mod_cursor table|nil: {line, col} to restore on modified side
function M.establish_scrollbind(orig_win, mod_win, orig_buf, mod_buf, lines_diff, orig_cursor, mod_cursor)
  local function set_cursor(win, cursor)
    if cursor then
      pcall(vim.api.nvim_win_set_cursor, win, cursor_util.clamp_cursor(win, cursor))
    end
  end

  local orig_top_virt = count_top_virt_lines(orig_buf)
  local mod_top_virt = count_top_virt_lines(mod_buf)
  local first = (orig_top_virt > 0 or mod_top_virt > 0) and lines_diff and lines_diff.changes and lines_diff.changes[1]
  local has_unchanged_anchor = first and first.original.end_line <= vim.api.nvim_buf_line_count(orig_buf) and first.modified.end_line <= vim.api.nvim_buf_line_count(mod_buf)

  if has_unchanged_anchor then
    -- When virtual lines sit above line 1 on either side, anchor scrollbind on the
    -- first corresponding unchanged line past the leading hunk so both panes
    -- start at the exact same visual row with topfill = 0 (and bypass Neovim's
    -- `topfill <= winheight - 1` clamp when leading fillers exceed the viewport).
    local anchor_orig = first.original.end_line
    local anchor_mod = first.modified.end_line
    local saved_orig_so = vim.wo[orig_win].scrolloff
    local saved_mod_so = vim.wo[mod_win].scrolloff
    vim.wo[orig_win].scrolloff = 0
    vim.wo[mod_win].scrolloff = 0
    vim.api.nvim_win_call(orig_win, function()
      vim.fn.winrestview({ lnum = anchor_orig, topline = anchor_orig, topfill = 0 })
    end)
    vim.api.nvim_win_call(mod_win, function()
      vim.fn.winrestview({ lnum = anchor_mod, topline = anchor_mod, topfill = 0 })
    end)
    vim.wo[orig_win].scrollbind = true
    vim.wo[mod_win].scrollbind = true
    vim.wo[orig_win].scrolloff = saved_orig_so
    vim.wo[mod_win].scrolloff = saved_mod_so
  else
    if orig_top_virt > 0 or mod_top_virt > 0 then
      -- Entire file is covered by the leading hunk; align at line 1 with topfill.
      vim.api.nvim_win_call(orig_win, function()
        vim.fn.winrestview({ lnum = 1, topline = 1, topfill = orig_top_virt })
      end)
      vim.api.nvim_win_call(mod_win, function()
        vim.fn.winrestview({ lnum = 1, topline = 1, topfill = mod_top_virt })
      end)
    else
      set_cursor(orig_win, { 1, 0 })
      set_cursor(mod_win, { 1, 0 })
    end
    vim.wo[orig_win].scrollbind = true
    vim.wo[mod_win].scrollbind = true
    set_cursor(orig_win, orig_cursor)
    set_cursor(mod_win, mod_cursor)
  end
end

function M.diff_options()
  return {
    max_computation_time_ms = config.options.diff.max_computation_time_ms,
    ignore_trim_whitespace = config.options.diff.ignore_trim_whitespace,
    compute_moves = config.options.diff.compute_moves,
  }
end

-- Initial opens and data updates share computation and decoration rendering.
function M.render_diff(original_buf, modified_buf, original_lines, modified_lines, layout)
  local result = diff_module.compute_diff(original_lines, modified_lines, M.diff_options())
  if not result then
    vim.notify("Failed to compute diff", vim.log.levels.ERROR)
    return
  end
  if layout == "inline" then
    require("codediff.ui.inline").render_inline_diff(modified_buf, result, original_lines, modified_lines)
  else
    core.render_diff(original_buf, modified_buf, original_lines, modified_lines, result)
  end
  return result
end

-- Common logic: Compute diff and render highlights
-- @param auto_scroll_to_first_hunk boolean: Whether to auto-scroll to first change (default true)
-- @param line_range table?: Optional {start_line, end_line} to scroll to instead of first hunk
function M.compute_and_render(
  original_buf,
  modified_buf,
  original_lines,
  modified_lines,
  original_is_virtual,
  modified_is_virtual,
  original_win,
  modified_win,
  auto_scroll_to_first_hunk,
  line_range
)
  local lines_diff = M.render_diff(original_buf, modified_buf, original_lines, modified_lines)
  if not lines_diff then
    return
  end

  -- Setup scroll synchronization (only if windows provided)
  if original_win and modified_win and vim.api.nvim_win_is_valid(original_win) and vim.api.nvim_win_is_valid(modified_win) then
    -- Save cursor position if we need to preserve it (on update)
    local saved_cursor = nil
    if not auto_scroll_to_first_hunk then
      saved_cursor = vim.api.nvim_win_get_cursor(modified_win)
    end

    -- Step 1: Disable native scrollbind while repositioning cursors and disable wrap
    vim.wo[original_win].scrollbind = false
    vim.wo[modified_win].scrollbind = false
    compat.set_win_local(original_win, "wrap", false)
    compat.set_win_local(modified_win, "wrap", false)

    -- Step 2: Determine target cursor positions.
    -- The two panes show different content, so original/modified line
    -- numbers for the same hunk diverge whenever there are insertions or
    -- deletions before it. Use per-pane coordinates (matches the
    -- ui/view/navigation.lua next_hunk/prev_hunk convention).
    local orig_cursor, mod_cursor
    if auto_scroll_to_first_hunk and #lines_diff.changes > 0 then
      -- Honor session.pending_cursor_landing (set by the cycle-hunks-across-
      -- files navigation path; see ui/view/navigation.lua). It's a one-shot
      -- intent — read and clear here so the next render doesn't reapply it.
      -- Look up the session by the modified window's tabpage rather than
      -- find_tabpage_by_buffer (the session's bufnrs are updated AFTER
      -- this render in the file-switch path) or current tabpage (this code
      -- can run from a scheduled callback on a different tab).
      local lifecycle = require("codediff.ui.lifecycle")
      local tabpage = (modified_win and vim.api.nvim_win_is_valid(modified_win)) and vim.api.nvim_win_get_tabpage(modified_win) or nil
      local session = tabpage and lifecycle.get_session(tabpage) or nil
      local landing = session and session.pending_cursor_landing
      if session then
        session.pending_cursor_landing = nil
      end

      if line_range then
        -- Range mode: find the first hunk overlapping the line range, then
        -- use original-side coords for that hunk on both panes (line_range
        -- itself is original-side input from history mode).
        local target_line
        local range_start, range_end = line_range[1], line_range[2]
        for _, change in ipairs(lines_diff.changes) do
          local hunk_start = change.original.start_line
          local hunk_end = change.original.end_line
          if hunk_end >= range_start and hunk_start <= range_end then
            target_line = hunk_start
            break
          end
        end
        if not target_line then
          target_line = range_start
        end
        orig_cursor = { target_line, 0 }
        mod_cursor = { target_line, 0 }
      else
        local hunk = landing == "last" and lines_diff.changes[#lines_diff.changes] or lines_diff.changes[1]
        orig_cursor = { hunk.original.start_line, 0 }
        mod_cursor = { hunk.modified.start_line, 0 }
      end
    elseif saved_cursor then
      orig_cursor = { saved_cursor[1], 0 }
      mod_cursor = saved_cursor
    else
      orig_cursor = { 1, 0 }
      mod_cursor = { 1, 0 }
    end

    -- Step 3: Position cursors and establish native scrollbind
    M.establish_scrollbind(original_win, modified_win, original_buf, modified_buf, lines_diff, orig_cursor, mod_cursor)

    -- Step 4: Center view on first hunk for initial open
    if auto_scroll_to_first_hunk and #lines_diff.changes > 0 then
      if vim.api.nvim_win_is_valid(modified_win) then
        vim.api.nvim_set_current_win(modified_win)
        vim.cmd("normal! zz")
      end
    end
  end

  return lines_diff
end

-- Consume a session data change without re-running file selection or window setup.
function M.update(session, data, changes)
  local api = vim.api
  local result_view = require("codediff.ui.conflict.view.result")
  if not changes.inputs and not changes.redraw then
    if changes.result then
      result_view.render(session)
    end
    return
  end

  local helpers = require("codediff.ui.view.helpers")
  local views = {}
  for _, side in ipairs({ "original", "modified", "result" }) do
    local win = session[side .. "_win"]
    if win and api.nvim_win_is_valid(win) and not views[win] then
      views[win] = { view = api.nvim_win_call(win, vim.fn.winsaveview), scrollbind = vim.wo[win].scrollbind }
      vim.wo[win].scrollbind = false
    end
  end
  local focused = api.nvim_get_current_win()
  local old_original, old_modified = session.original_bufnr, session.modified_bufnr
  local ok, err = xpcall(function()
    if changes.inputs then
      local original = helpers.update_content(session, "original", data.sources.original, data.original)
      local modified = helpers.update_content(session, "modified", data.sources.modified, data.modified)
      if original ~= old_original or modified ~= old_modified then
        require("codediff.ui.lifecycle").update_buffers(session.tabpage, original, modified)
      end
    end
    if session.result_bufnr then
      local diffs =
        assert(require("codediff.ui.conflict.view.inputs").compute_and_render_conflict(session.original_bufnr, session.modified_bufnr, data.base, data.original, data.modified))
      if changes.inputs then
        result_view.set_inputs(session, data.base, diffs)
      end
      session.stored_diff_result = diffs.base_to_modified_diff
      require("codediff.ui.conflict").attach_gutter(session.original_win, session.modified_win)
      result_view.render(session)
    elseif session.single_side then
      core.render_whole_file(session[session.single_side .. "_bufnr"], session.single_side)
      session.stored_diff_result = { changes = {}, moves = {} }
    else
      session.stored_diff_result = assert(M.render_diff(session.original_bufnr, session.modified_bufnr, data.original, data.modified, session.layout))
    end
    session.changedtick.original = api.nvim_buf_get_changedtick(session.original_bufnr)
    session.changedtick.modified = api.nvim_buf_get_changedtick(session.modified_bufnr)
    if old_original ~= session.original_bufnr or old_modified ~= session.modified_bufnr then
      if session.reapply_keymaps then
        session.reapply_keymaps()
      end
    end
    require("codediff.ui.view.compact").refresh(session.tabpage)
  end, debug.traceback)
  for win, saved in pairs(views) do
    if api.nvim_win_is_valid(win) then
      api.nvim_win_call(win, function()
        local cursor = cursor_util.clamp_cursor(win, { saved.view.lnum, saved.view.col })
        saved.view.lnum, saved.view.col = cursor[1], cursor[2]
        vim.fn.winrestview(saved.view)
      end)
      vim.wo[win].scrollbind = saved.scrollbind
    end
  end
  if api.nvim_win_is_valid(focused) and api.nvim_get_current_win() ~= focused then
    api.nvim_set_current_win(focused)
  end
  if not ok then
    error(err)
  end
  M.emit_render(session.tabpage)
end

--- Emit User CodeDiffRender event after diff computation and rendering complete.
--- @param tabpage number
function M.emit_render(tabpage)
  local lifecycle = require("codediff.ui.lifecycle")
  local session = lifecycle.get_session(tabpage)
  if not session then
    return
  end

  local file_path
  if session.panel and session.panel.data and session.panel.data.current_selection and session.panel.data.current_selection.path then
    file_path = session.panel.data.current_selection.path
  elseif session.modified and (session.modified.relative ~= "" or session.modified.absolute ~= "") then
    file_path = session.modified.relative ~= "" and session.modified.relative or session.modified.absolute
  elseif session.original and (session.original.relative ~= "" or session.original.absolute ~= "") then
    file_path = session.original.relative ~= "" and session.original.relative or session.original.absolute
  end

  vim.api.nvim_exec_autocmds("User", {
    pattern = "CodeDiffRender",
    modeline = false,
    data = {
      tabpage = tabpage,
      path = file_path,
      original_bufnr = session.original_bufnr,
      modified_bufnr = session.modified_bufnr,
      layout = session.layout or "side-by-side",
    },
  })
end

return M
