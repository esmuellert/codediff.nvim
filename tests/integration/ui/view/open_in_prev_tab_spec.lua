local h = require("tests.support")
h.ensure_plugin_loaded()

local commands = require("codediff.commands")
local config = require("codediff.config")
local lifecycle = require("codediff.ui.lifecycle")
local panes = require("codediff.ui.view.actions.panes")

describe("open_in_prev_tab", function()
  local repo
  local saved_close_opt
  local saved_cwd

  before_each(function()
    saved_cwd = vim.fn.getcwd()
    saved_close_opt = config.options.keymaps.view.close_on_open_in_prev_tab
    config.options = vim.deepcopy(config.defaults)
    config.options.keymaps.view.close_on_open_in_prev_tab = true
    require("codediff").setup(config.options)
    require("codediff.ui.highlights").setup()

    repo = h.create_temp_git_repo()
    repo.write_file("a.txt", { "line 1", "line 2", "line 3" })
    repo.git("add .")
    repo.git("commit -m init")
    repo.write_file("a.txt", { "line 1", "modified line 2", "line 3" })
    vim.api.nvim_set_current_dir(repo.dir)
  end)

  after_each(function()
    config.options.keymaps.view.close_on_open_in_prev_tab = saved_close_opt
    lifecycle.cleanup_all()
    h.close_extra_tabs()
    if saved_cwd then
      vim.api.nvim_set_current_dir(saved_cwd)
      saved_cwd = nil
    end
    if repo then
      repo.cleanup()
      repo = nil
    end
  end)

  local function open_explorer_diff(target_file)
    vim.cmd("edit " .. vim.fn.fnameescape(vim.uv.fs_realpath(target_file) or target_file))
    local file_buf = vim.api.nvim_get_current_buf()
    vim.bo[file_buf].buflisted = false

    vim.cmd("enew")
    commands.vscode_diff({ fargs = {} })

    local tp
    assert.is_true(
      vim.wait(15000, function()
        for _, t in ipairs(vim.api.nvim_list_tabpages()) do
          local s = lifecycle.get_session(t)
          if s and (s.panel or {}).view and (s.panel or {}).view.bufnr then
            tp = t
            return true
          end
        end
        return false
      end, 50),
      "explorer never became ready"
    )

    local ex = (lifecycle.get_session(tp).panel or {}).view
    ex.on_file_select({ path = "a.txt", group = "unstaged", status = "M", git_root = repo.dir })

    assert.is_true(
      vim.wait(15000, function()
        local s = lifecycle.get_session(tp)
        return s ~= nil and s.modified_bufnr == file_buf and s.stored_diff_result ~= nil
      end, 50),
      "diff view never became ready for a.txt"
    )
    return tp, lifecycle.get_session(tp), file_buf
  end

  local function focus_explorer_file(explorer, filename)
    vim.api.nvim_set_current_win(explorer.split.winid)
    local lines = vim.api.nvim_buf_get_lines(explorer.bufnr, 0, -1, false)
    for lnum, line in ipairs(lines) do
      if line:find(filename, 1, true) then
        vim.api.nvim_win_set_cursor(explorer.split.winid, { lnum, 0 })
        return
      end
    end
    error("Could not find " .. filename .. " in explorer buffer")
  end

  it("marks an unlisted real-file buffer as listed when opened from the diff pane (#477)", function()
    local target = repo.path("a.txt")
    local tp, session, file_buf = open_explorer_diff(target)
    assert.is_false(vim.bo[file_buf].buflisted)

    vim.api.nvim_set_current_win(session.modified_win)
    panes.open_in_prev_tab({
      tabpage = tp,
      original_bufnr = session.original_bufnr,
      modified_bufnr = session.modified_bufnr,
    })

    local opened_buf = vim.api.nvim_get_current_buf()
    assert.equals(file_buf, opened_buf)
    assert.is_true(vim.bo[opened_buf].buflisted)
    assert.equals(1, vim.fn.buflisted(opened_buf))
  end)

  it("marks an unlisted real-file buffer as listed when opened from the virtual original pane (#477)", function()
    local target = repo.path("a.txt")
    local tp, session, file_buf = open_explorer_diff(target)
    assert.is_false(vim.bo[file_buf].buflisted)

    vim.api.nvim_set_current_win(session.original_win)
    panes.open_in_prev_tab({
      tabpage = tp,
      original_bufnr = session.original_bufnr,
      modified_bufnr = session.modified_bufnr,
    })

    local opened_buf = vim.api.nvim_get_current_buf()
    assert.equals(file_buf, opened_buf)
    assert.is_true(vim.bo[opened_buf].buflisted)
    assert.equals(1, vim.fn.buflisted(opened_buf))
  end)

  it("marks an unlisted real-file buffer as listed when opened from the explorer panel (#477)", function()
    local target = repo.path("a.txt")
    local tp, session, file_buf = open_explorer_diff(target)
    assert.is_false(vim.bo[file_buf].buflisted)

    local explorer = (session.panel or {}).view
    focus_explorer_file(explorer, "a.txt")
    panes.open_in_prev_tab({
      tabpage = tp,
      original_bufnr = session.original_bufnr,
      modified_bufnr = session.modified_bufnr,
    })

    local opened_buf = vim.api.nvim_get_current_buf()
    assert.equals(file_buf, opened_buf)
    assert.is_true(vim.bo[opened_buf].buflisted)
    assert.equals(1, vim.fn.buflisted(opened_buf))
  end)
end)
