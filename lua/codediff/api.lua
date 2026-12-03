-- Public Lua API for codediff.nvim
-- Provides stable, read-safe access to sessions, files, navigation, keymaps, and URLs.

local M = {}

local lifecycle = require("codediff.ui.lifecycle")
local virtual_file = require("codediff.core.virtual_file")
local git = require("codediff.core.git")
local path_mod = require("codediff.core.path")

---@class CodeDiffOpenOpts
---@field git_root? string Repository root directory (alias: cwd)
---@field cwd? string Working directory / repository root
---@field original_revision? string Original git revision (e.g. "HEAD", commit SHA, branch)
---@field modified_revision? string Modified git revision (e.g. "WORKING", ":0", commit SHA)
---@field path? string File path to focus or diff
---@field layout? "side-by-side"|"inline" Layout override
---@field mode? "explorer"|"file"|"history" View mode (default: "explorer")
---@field staged? boolean Open staged-only explorer (--staged)
---@field exit_on_close? boolean Exit Neovim when this session closes
---@field base? string Base revision for history mode
---@field reverse? boolean Reverse commit order in history mode
---@field line_range? number[] Line range { start_line, end_line } for history mode

---@class CodeDiffPaneSnapshot
---@field bufnr number Buffer number
---@field winid number|nil Window ID (nil when hidden, e.g. original pane in inline mode)
---@field path string|nil File path
---@field revision string|nil Git revision (nil or "WORKING" for working tree)

---@class CodeDiffPanelSnapshot
---@field bufnr number Panel buffer number
---@field winid number|nil Panel window ID

---@class CodeDiffChangeRange
---@field start_line number 1-based start line
---@field end_line number 1-based exclusive end line

---@class CodeDiffHunk
---@field original CodeDiffChangeRange
---@field modified CodeDiffChangeRange

---@class CodeDiffSessionSnapshot
---@field tabpage number Tabpage handle
---@field git_root string|nil Git repository root
---@field layout "side-by-side"|"inline" Current layout
---@field mode "explorer"|"history"|"standalone" Session mode
---@field original CodeDiffPaneSnapshot
---@field modified CodeDiffPaneSnapshot
---@field result CodeDiffPanelSnapshot|nil Merge result pane (conflict mode only)
---@field explorer CodeDiffPanelSnapshot|nil Explorer or history panel (when present)
---@field changes CodeDiffHunk[] Copied list of diff hunks

---@class CodeDiffFileEntry
---@field path string Relative file path
---@field old_path string|nil Previous path for renames/copies
---@field group string Group name ("unstaged", "staged", "conflicts", or commit hash)
---@field status string Git status code (e.g. "M", "A", "D", "??")

---@class CodeDiffSelectOpts
---@field group? string Group name ("unstaged", "staged", "conflicts", or commit hash)
---@field tabpage? number Target tabpage (defaults to current tabpage)

---@class CodeDiffJumpOpts
---@field side? "original"|"modified"|"result" Target pane (default: "modified")
---@field line number 1-based target line number
---@field col? number 0-based target column (default: 0)
---@field path? string Optional file path to select before jumping
---@field group? string Optional group when selecting `path`
---@field tabpage? number Target tabpage (defaults to current tabpage)

---@class CodeDiffParsedUrl
---@field git_root string Git repository root
---@field revision string Git revision or index slot (e.g. "HEAD", ":0")
---@field path string Repo-relative file path

---@param ref Path|nil
---@return string|nil
local function ref_to_string(ref)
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
---@return string|nil
local function current_session_path(sess)
  if sess.panel and sess.panel.data and sess.panel.data.current_selection and sess.panel.data.current_selection.path then
    return sess.panel.data.current_selection.path
  end
  return ref_to_string(sess.modified) or ref_to_string(sess.original)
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

--- Programmatically open a CodeDiff session.
---@param opts? CodeDiffOpenOpts
---@return boolean success
function M.open(opts)
  opts = opts or {}
  local mode = opts.mode or "explorer"
  local global_opts = {
    layout = opts.layout,
    exit_on_close = opts.exit_on_close,
    repo = opts.git_root or opts.cwd,
  }

  if mode == "history" then
    local range = opts.original_revision
    if opts.original_revision and opts.modified_revision then
      range = opts.original_revision .. ".." .. opts.modified_revision
    end
    local flags = {
      base = opts.base,
      reverse = opts.reverse,
    }
    require("codediff.commands.handlers.history").run(range, opts.path, flags, opts.line_range, global_opts)
    return true
  end

  if mode == "file" then
    local rev1 = opts.original_revision or "HEAD"
    local rev2 = opts.modified_revision
    if not opts.path then
      require("codediff.commands.handlers.git_diff").run(rev1, rev2, global_opts)
      return true
    end

    local is_abs = opts.path:match("^/") or opts.path:match("^%a:[/\\]")
    local target
    if is_abs then
      target = vim.fn.fnamemodify(opts.path, ":p")
    elseif global_opts.repo then
      target = vim.fn.fnamemodify(global_opts.repo .. "/" .. opts.path, ":p")
    else
      target = vim.fn.fnamemodify(opts.path, ":p")
    end
    local filetype = vim.filetype.match({ filename = target }) or ""
    local seed = global_opts.repo or target
    git.get_git_root(seed, function(err_root, git_root)
      if err_root then
        vim.schedule(function()
          vim.notify(tostring(err_root), vim.log.levels.ERROR)
        end)
        return
      end

      local relative_path = git.get_relative_path(target, git_root)
      git.resolve_revision(rev1, git_root, function(err_rev1, hash1)
        if err_rev1 then
          vim.schedule(function()
            vim.notify(tostring(err_rev1), vim.log.levels.ERROR)
          end)
          return
        end

        git.resolve_path_at_revision(hash1, git_root, relative_path, function(_, orig_path)
          if rev2 and rev2 ~= "WORKING" then
            git.resolve_revision(rev2, git_root, function(err_rev2, hash2)
              if err_rev2 then
                vim.schedule(function()
                  vim.notify(tostring(err_rev2), vim.log.levels.ERROR)
                end)
                return
              end
              git.resolve_path_at_revision(hash2, git_root, relative_path, function(_, mod_path)
                vim.schedule(function()
                  require("codediff.ui.view").create({
                    panel = nil,
                    git_root = git_root,
                    original = path_mod.make_ref(orig_path, git_root),
                    modified = path_mod.make_ref(mod_path, git_root),
                    original_revision = hash1,
                    modified_revision = hash2,
                    source_revisions = { original = rev1, modified = rev2 },
                    layout = global_opts.layout,
                    exit_on_close = global_opts.exit_on_close,
                  }, filetype)
                end)
              end)
            end)
          else
            vim.schedule(function()
              require("codediff.ui.view").create({
                panel = nil,
                git_root = git_root,
                original = path_mod.make_ref(orig_path, git_root),
                modified = path_mod.make_ref(relative_path, git_root),
                original_revision = hash1,
                modified_revision = "WORKING",
                source_revisions = { original = rev1, modified = "WORKING" },
                layout = global_opts.layout,
                exit_on_close = global_opts.exit_on_close,
              }, filetype)
            end)
          end
        end)
      end)
    end)
    return true
  end

  if mode ~= "explorer" then
    return false
  end

  local pathspec = opts.path and { opts.path } or nil
  if opts.staged then
    require("codediff.commands.handlers.explorer_staged").run(opts.original_revision, global_opts, pathspec)
  else
    require("codediff.commands.handlers.explorer").run(opts.original_revision, opts.modified_revision, global_opts, pathspec)
  end
  return true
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
      path = ref_to_string(sess.original),
      revision = sess.original_revision,
    },
    modified = {
      bufnr = sess.modified_bufnr,
      winid = sess.modified_win,
      path = ref_to_string(sess.modified),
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

---@param panel table
---@param path string
---@param group? string
---@return table|nil
local function find_panel_file(panel, path, group)
  local data = panel.data
  if not data then
    return nil
  end
  if panel.name == "explorer" then
    local status_result = data.status_result or {}
    local groups = group and { group } or { "conflicts", "unstaged", "staged" }
    for _, g in ipairs(groups) do
      for _, entry in ipairs(status_result[g] or {}) do
        if entry.path == path then
          return vim.tbl_extend("force", vim.deepcopy(entry), {
            group = g,
            git_root = data.git_root,
          })
        end
      end
    end
  elseif panel.name == "history" then
    local commits = data.commits or {}
    local commit_files = data.files or {}
    for _, commit in ipairs(commits) do
      if not group or commit.hash == group then
        for _, entry in ipairs(commit_files[commit.hash] or {}) do
          if entry.path == path then
            return vim.tbl_extend("force", vim.deepcopy(entry), {
              commit_hash = commit.hash,
              git_root = data.git_root,
            })
          end
        end
      end
    end
  end
  return nil
end

--- Select a file in the active explorer/history panel.
---@param path string Repo-relative file path
---@param opts? CodeDiffSelectOpts
---@return boolean success
function M.select_file(path, opts)
  if type(path) ~= "string" or path == "" then
    return false
  end
  opts = opts or {}
  local tabpage = opts.tabpage or vim.api.nvim_get_current_tabpage()
  local sess = lifecycle.get_session(tabpage)
  if not sess or not sess.panel then
    return false
  end

  local selection = find_panel_file(sess.panel, path, opts.group)
  if not selection then
    return false
  end

  return require("codediff.ui.refresh").select(tabpage, selection)
end

---@param tabpage number
---@param side string
---@param line number
---@param col number
---@return boolean
local function jump_in_session(tabpage, side, line, col)
  local sess = lifecycle.get_session(tabpage)
  if not sess then
    return false
  end

  local win
  if side == "original" then
    win = sess.original_win
  elseif side == "modified" then
    win = sess.modified_win
  elseif side == "result" then
    win = sess.result_win
  end

  if not win or not vim.api.nvim_win_is_valid(win) then
    return false
  end

  local cursor_util = require("codediff.ui.view.cursor")
  local target = cursor_util.clamp_cursor(win, { line, math.max(0, col or 0) })
  vim.api.nvim_set_current_win(win)
  pcall(vim.api.nvim_win_set_cursor, win, target)
  return true
end

--- Jump cursor/focus to a pane and line (optionally selecting a file first).
---@param opts CodeDiffJumpOpts
---@return boolean success
function M.jump_to(opts)
  if type(opts) ~= "table" or type(opts.line) ~= "number" then
    return false
  end
  local side = opts.side or "modified"
  if side ~= "original" and side ~= "modified" and side ~= "result" then
    return false
  end

  local tabpage = opts.tabpage or vim.api.nvim_get_current_tabpage()
  local sess = lifecycle.get_session(tabpage)
  if not sess then
    return false
  end

  local col = opts.col or 0
  if opts.path then
    local cur_path = current_session_path(sess)
    local cur_group = sess.panel and sess.panel.data and sess.panel.data.current_file_group
    local needs_select = opts.path ~= cur_path or (opts.group ~= nil and opts.group ~= cur_group)
    if needs_select then
      local augroup = vim.api.nvim_create_augroup("CodeDiffApiJump_" .. tabpage, { clear = true })
      vim.api.nvim_create_autocmd("User", {
        group = augroup,
        pattern = "CodeDiffRender",
        callback = function(ev)
          if ev.data and ev.data.tabpage == tabpage and ev.data.path == opts.path then
            pcall(vim.api.nvim_del_augroup_by_id, augroup)
            jump_in_session(tabpage, side, opts.line, col)
          end
        end,
      })
      if not M.select_file(opts.path, { group = opts.group, tabpage = tabpage }) then
        pcall(vim.api.nvim_del_augroup_by_id, augroup)
        return false
      end
      return true
    end
  end

  return jump_in_session(tabpage, side, opts.line, col)
end

--- Register a tab-scoped keymap that cleans up and restores on tab close.
---@param tabpage number|nil Tabpage handle (defaults to current tabpage)
---@param mode string|string[] Keymap mode(s)
---@param lhs string Left-hand side
---@param rhs function|string Right-hand side
---@param opts? table Optional keymap options
---@return boolean success
function M.set_keymap(tabpage, mode, lhs, rhs, opts)
  tabpage = tabpage or vim.api.nvim_get_current_tabpage()
  return require("codediff.ui.lifecycle.keymaps").set_tab_keymap(tabpage, mode, lhs, rhs, opts)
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
