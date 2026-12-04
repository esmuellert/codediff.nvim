-- Read-only state inspection, URL parsing, and refresh helpers for the public API.

local M = {}

local lifecycle = require("codediff.ui.lifecycle")
local virtual_file = require("codediff.core.virtual_file")

---@param ref Path|nil
---@return string|nil
function M.ref_to_string(ref)
  if not ref then
    return nil
  end
  if ref.relative and ref.relative ~= "" then
    return ref.relative
  end
  if ref.absolute and ref.absolute ~= "" then
    return ref.absolute
  end
  return nil
end

---@param sess table
---@return CodeDiffHunk[]
local function copy_changes(sess)
  local out = {}
  local raw = sess.stored_diff_result and sess.stored_diff_result.changes or {}
  for i, change in ipairs(raw) do
    out[i] = {
      original = {
        start_line = change.original.start_line,
        end_line = change.original.end_line,
      },
      modified = {
        start_line = change.modified.start_line,
        end_line = change.modified.end_line,
      },
    }
  end
  return out
end

--- Return a shallow read-only snapshot of the active CodeDiff session for `tabpage`.
---@param tabpage? number Tabpage handle (defaults to current tabpage)
---@return CodeDiffSessionSnapshot|nil
function M.get_session(tabpage)
  tabpage = tabpage or vim.api.nvim_get_current_tabpage()
  local sess = lifecycle.get_session(tabpage)
  if not sess then
    return nil
  end

  local result_snap = nil
  if sess.result_bufnr or sess.result_win then
    result_snap = {
      bufnr = sess.result_bufnr,
      winid = sess.result_win,
    }
  end

  local explorer_snap = nil
  if sess.panel and sess.panel.view then
    explorer_snap = {
      bufnr = sess.panel.view.bufnr,
      winid = sess.panel.view.winid,
    }
  end

  return {
    tabpage = sess.tabpage,
    git_root = sess.git_root,
    layout = sess.layout or "side-by-side",
    mode = lifecycle.event_mode(sess.panel),
    original = {
      bufnr = sess.original_bufnr,
      winid = sess.original_win,
      path = M.ref_to_string(sess.original),
      revision = sess.original_revision,
    },
    modified = {
      bufnr = sess.modified_bufnr,
      winid = sess.modified_win,
      path = M.ref_to_string(sess.modified),
      revision = sess.modified_revision,
    },
    result = result_snap,
    explorer = explorer_snap,
    changes = copy_changes(sess),
  }
end

--- Return a copied list of files in the current explorer/history panel.
---@param tabpage? number Tabpage handle (defaults to current tabpage)
---@return CodeDiffFileEntry[]
function M.get_files(tabpage)
  tabpage = tabpage or vim.api.nvim_get_current_tabpage()
  local sess = lifecycle.get_session(tabpage)
  if not sess or not sess.panel or not sess.panel.data then
    return {}
  end

  local files = {}
  local panel = sess.panel
  if panel.name == "explorer" then
    local status_result = panel.data.status_result or {}
    for _, group in ipairs({ "conflicts", "unstaged", "staged" }) do
      for _, entry in ipairs(status_result[group] or {}) do
        files[#files + 1] = {
          path = entry.path,
          old_path = entry.old_path,
          group = group,
          status = entry.status,
        }
      end
    end
  elseif panel.name == "history" then
    local commits = panel.data.commits or {}
    local commit_files = panel.data.files or {}
    for _, commit in ipairs(commits) do
      for _, entry in ipairs(commit_files[commit.hash] or {}) do
        files[#files + 1] = {
          path = entry.path,
          old_path = entry.old_path,
          group = commit.hash,
          status = entry.status,
        }
      end
    end
  end
  return files
end

--- Trigger a refresh of the active CodeDiff session.
---@param tabpage? number Tabpage handle (defaults to current tabpage)
---@return boolean success
function M.refresh(tabpage)
  tabpage = tabpage or vim.api.nvim_get_current_tabpage()
  local sess = lifecycle.get_session(tabpage)
  if not sess then
    return false
  end
  require("codediff.ui.refresh").request(tabpage, { full = true })
  return true
end

--- Parse a codediff:/// virtual buffer URL.
---@param url string Virtual buffer URL
---@return CodeDiffParsedUrl|nil
function M.parse_url(url)
  if type(url) ~= "string" then
    return nil
  end
  local git_root, revision, filepath = virtual_file.parse_url(url)
  if not git_root or not revision or not filepath then
    return nil
  end
  return {
    git_root = git_root,
    revision = revision,
    path = filepath,
  }
end

return M
