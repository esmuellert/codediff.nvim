-- vscode-diff main API
local M = {}

-- Configuration setup
function M.setup(opts)
  local config = require("codediff.config")
  config.setup(opts)

  local highlights = require("codediff.ui.highlights")
  highlights.setup()
end

-- Navigate to next hunk in the current diff view
-- Returns true if navigation succeeded, false otherwise
function M.next_hunk()
  local navigation = require("codediff.ui.view.navigation")
  return navigation.next_hunk()
end

-- Navigate to previous hunk in the current diff view
-- Returns true if navigation succeeded, false otherwise
function M.prev_hunk()
  local navigation = require("codediff.ui.view.navigation")
  return navigation.prev_hunk()
end

-- Navigate to next file in explorer/history mode
-- In single-file history mode, navigates to next commit instead
-- Returns true if navigation succeeded, false otherwise
function M.next_file()
  local navigation = require("codediff.ui.view.navigation")
  return navigation.next_file()
end

-- Navigate to previous file in explorer/history mode
-- In single-file history mode, navigates to previous commit instead
-- Returns true if navigation succeeded, false otherwise
function M.prev_file()
  local navigation = require("codediff.ui.view.navigation")
  return navigation.prev_file()
end

function M.open(opts)
  return require("codediff.api").open(opts)
end

function M.get_session(tabpage)
  return require("codediff.api").get_session(tabpage)
end

function M.get_files(tabpage)
  return require("codediff.api").get_files(tabpage)
end

function M.select_file(path, opts)
  return require("codediff.api").select_file(path, opts)
end

function M.jump_to(opts)
  return require("codediff.api").jump_to(opts)
end

function M.set_keymap(tabpage, mode, lhs, rhs, opts)
  return require("codediff.api").set_keymap(tabpage, mode, lhs, rhs, opts)
end

function M.refresh(tabpage)
  return require("codediff.api").refresh(tabpage)
end

function M.parse_url(url)
  return require("codediff.api").parse_url(url)
end

return M
