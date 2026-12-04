-- Interactive public API actions: open, select_file, jump_to, set_keymap.

local M = {}

local lifecycle = require("codediff.ui.lifecycle")
local git = require("codediff.core.git")
local path_mod = require("codediff.core.path")
local session_api = require("codediff.api.session")

---@param sess table
---@return string|nil
local function current_session_path(sess)
  if sess.panel and sess.panel.data and sess.panel.data.current_selection and sess.panel.data.current_selection.path then
    return sess.panel.data.current_selection.path
  end
  return session_api.ref_to_string(sess.modified) or session_api.ref_to_string(sess.original)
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
  return require("codediff.ui.lifecycle.keymaps").set_custom_tab_keymap(tabpage, mode, lhs, rhs, opts)
end

return M
