-- Sideways scroll sync between a session's panes.
--
-- Native 'scrollbind' only syncs sideways scrolling when 'scrollopt' includes
-- "hor", and even then it can't scroll a pane further than the end of the
-- line its cursor is on, which after hunk navigation is often a short line
-- elsewhere in the file. So copy the scrolled pane's leftcol to the others,
-- which a window without focus keeps regardless of where its cursor is.
local M = {}

local function leftcol(win)
  return vim.api.nvim_win_call(win, function()
    return vim.fn.winsaveview().leftcol
  end)
end

--- Copy the leftcol of whichever pane scrolled sideways to the other panes
--- @param session table The tab's session
function M.sync(session)
  local panes = {}
  for _, win in ipairs({ session.original_win, session.modified_win, session.result_win }) do
    if win and vim.api.nvim_win_is_valid(win) and not vim.tbl_contains(panes, win) then
      panes[#panes + 1] = win
    end
  end
  if #panes < 2 then
    return
  end

  -- Which pane moved: the current window if it did, otherwise the first that did
  local last = session.leftcols or {}
  local current = vim.api.nvim_get_current_win()
  local source
  for _, win in ipairs(panes) do
    if leftcol(win) ~= last[win] and (not source or win == current) then
      source = win
    end
  end

  if source then
    local col = leftcol(source)
    for _, win in ipairs(panes) do
      if win ~= source and leftcol(win) ~= col then
        vim.api.nvim_win_call(win, function()
          vim.fn.winrestview({ leftcol = col })
        end)
      end
    end
  end

  session.leftcols = {}
  for _, win in ipairs(panes) do
    session.leftcols[win] = leftcol(win)
  end
end

return M
