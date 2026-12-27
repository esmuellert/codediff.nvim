-- Two branches of the explorer's file-select handler had no coverage: a file
-- added in the revision being viewed, and directory comparison mode. Stubbing
-- either left all 90 specs green.

local h = require("tests.support")

local function open_explorer_on(dir, focus_file)
  local lifecycle = require("codediff.ui.lifecycle")
  lifecycle.cleanup_all()
  if focus_file then
    vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/" .. focus_file))
  end
  vim.cmd("CodeDiff")
  local tabpage, explorer
  local ready = vim.wait(15000, function()
    for _, tp in ipairs(vim.api.nvim_list_tabpages()) do
      local e = lifecycle.get_panel_view(tp)
      if e and e.winid and vim.api.nvim_win_is_valid(e.winid) then
        tabpage, explorer = tp, e
        return true
      end
    end
    return false
  end, 50)
  assert.is_true(ready, "explorer should open")
  return tabpage, explorer
end

describe("explorer file select: added files", function()
  local repo, saved_cwd

  before_each(function()
    h.ensure_plugin_loaded()
    saved_cwd = vim.fn.getcwd()
    repo = h.create_temp_git_repo()
    repo.write_file("kept.txt", { "k1", "k2" })
    repo.git("add -A")
    repo.git("commit -qm base")
    -- Added and staged, so the explorer lists it under Staged Changes with
    -- status "A" rather than as untracked.
    repo.write_file("added.txt", { "new1", "new2", "new3" })
    repo.git("add added.txt")
    vim.cmd("cd " .. vim.fn.fnameescape(repo.dir))
  end)

  after_each(function()
    if saved_cwd and vim.fn.isdirectory(saved_cwd) == 1 then
      pcall(vim.cmd, "cd " .. vim.fn.fnameescape(saved_cwd))
    end
    require("codediff.ui.lifecycle").cleanup_all()
    if repo then
      repo.cleanup()
    end
    while vim.fn.tabpagenr("$") > 1 do
      vim.cmd("tabclose!")
    end
  end)

  it("shows the added file's contents, not an empty diff", function()
    local tabpage, explorer = open_explorer_on(repo.dir, "kept.txt")

    explorer.on_file_select({
      path = "added.txt",
      status = "A",
      group = "staged",
      git_root = repo.dir,
    }, {})

    local lifecycle = require("codediff.ui.lifecycle")
    assert.is_true(
      vim.wait(15000, function()
        local s = lifecycle.get_session(tabpage)
        if not (s and s.modified_bufnr and vim.api.nvim_buf_is_valid(s.modified_bufnr)) then
          return false
        end
        local text = table.concat(vim.api.nvim_buf_get_lines(s.modified_bufnr, 0, -1, false), "\n")
        return text:find("new1", 1, true) ~= nil
      end, 50),
      "an added file must show its staged contents"
    )

    -- An added file has nothing to compare against, so it is shown one-sided.
    local session = lifecycle.get_session(tabpage)
    assert.is_not_nil(session.single_side, "an added file should render as a single side")
  end)
end)

describe("explorer file select: directory comparison", function()
  local dir_a, dir_b, saved_cwd

  before_each(function()
    h.ensure_plugin_loaded()
    saved_cwd = vim.fn.getcwd()
    dir_a = h.create_temp_dir()
    dir_b = h.create_temp_dir()
    vim.fn.writefile({ "left1", "same" }, dir_a .. "/f.txt")
    vim.fn.writefile({ "right1", "same" }, dir_b .. "/f.txt")
  end)

  after_each(function()
    if saved_cwd and vim.fn.isdirectory(saved_cwd) == 1 then
      pcall(vim.cmd, "cd " .. vim.fn.fnameescape(saved_cwd))
    end
    require("codediff.ui.lifecycle").cleanup_all()
    for _, d in ipairs({ dir_a, dir_b }) do
      if d then
        vim.fn.delete(d, "rf")
      end
    end
    while vim.fn.tabpagenr("$") > 1 do
      vim.cmd("tabclose!")
    end
  end)

  it("diffs the two directories' copies of the file", function()
    local lifecycle = require("codediff.ui.lifecycle")
    lifecycle.cleanup_all()
    vim.cmd("CodeDiff dir " .. vim.fn.fnameescape(dir_a) .. " " .. vim.fn.fnameescape(dir_b))

    local tabpage, explorer
    assert.is_true(
      vim.wait(15000, function()
        for _, tp in ipairs(vim.api.nvim_list_tabpages()) do
          local e = lifecycle.get_panel_view(tp)
          if e and e.winid and vim.api.nvim_win_is_valid(e.winid) then
            tabpage, explorer = tp, e
            return true
          end
        end
        return false
      end, 50),
      "directory explorer should open"
    )

    explorer.on_file_select({ path = "f.txt", status = "M", group = "unstaged" }, {})

    assert.is_true(
      vim.wait(15000, function()
        local s = lifecycle.get_session(tabpage)
        if not (s and s.original_bufnr and s.modified_bufnr) then
          return false
        end
        if not (vim.api.nvim_buf_is_valid(s.original_bufnr) and vim.api.nvim_buf_is_valid(s.modified_bufnr)) then
          return false
        end
        local left = table.concat(vim.api.nvim_buf_get_lines(s.original_bufnr, 0, -1, false), "\n")
        local right = table.concat(vim.api.nvim_buf_get_lines(s.modified_bufnr, 0, -1, false), "\n")
        return left:find("left1", 1, true) ~= nil and right:find("right1", 1, true) ~= nil
      end, 50),
      "each side must come from its own directory"
    )
  end)
end)

describe("explorer file select: submodules", function()
  local parent, child, group, saved_cwd

  after_each(function()
    if group then
      vim.api.nvim_del_augroup_by_id(group)
    end
    require("codediff.ui.lifecycle").cleanup_all()
    while vim.fn.tabpagenr("$") > 1 do
      vim.cmd("tabclose!")
    end
    vim.fn.chdir(saved_cwd)
    parent.cleanup()
    child.cleanup()
  end)

  it("previews and stages a gitlink without entering its directory (#628)", function()
    saved_cwd = vim.fn.getcwd()
    parent, child = h.create_temp_git_repo(), h.create_temp_git_repo()
    local name = "nested repo"
    child.write_file("file.txt", { "original" })
    local original = child.commit("original")
    parent.write_file("tracked.txt", { "original" })
    parent.command({ "-c", "protocol.file.allow=always", "submodule", "add", child.dir, name })
    parent.commit("add submodule")
    child.write_file("file.txt", { "next" })
    local updated = child.commit("next")
    parent.command({ "-C", name, "fetch", "origin" })
    parent.write_file("tracked.txt", { "changed" })
    parent.write_file(name .. "/file.txt", { "dirty" })

    local entered = false
    group = vim.api.nvim_create_augroup("CodeDiffTestSubmoduleEnter", { clear = true })
    vim.api.nvim_create_autocmd("BufEnter", {
      group = group,
      callback = function(event)
        if vim.fn.isdirectory(event.file) == 1 then
          entered = true
        end
      end,
    })
    h.ensure_plugin_loaded()
    vim.fn.chdir(parent.dir)
    local tabpage, explorer = open_explorer_on(parent.dir, "tracked.txt")
    assert.is_true(h.wait_for_diff_ready(5000))
    local lifecycle = require("codediff.ui.lifecycle")
    local refresh = require("codediff.ui.refresh")
    local session = lifecycle.get_session(tabpage)
    local function preview()
      return vim.api.nvim_buf_get_lines(session.modified_bufnr, 0, -1, false)
    end
    local function select_submodule(group_name)
      for _, entry in ipairs(require("codediff.ui.explorer").get_all_files(explorer.tree)) do
        if entry.data.path == name and entry.data.group == group_name then
          local line = vim.api.nvim_buf_get_lines(explorer.bufnr, entry.node._line - 1, entry.node._line, false)[1]
          assert.is_truthy(line:find(name .. " (submodule)", 1, true))
          vim.api.nvim_set_current_win(explorer.winid)
          vim.api.nvim_win_set_cursor(explorer.winid, { entry.node._line, 0 })
          assert.is_true(explorer.on_file_select(entry.data))
          return
        end
      end
      error("missing submodule row")
    end

    local function toggle_stage()
      local mapping = vim.fn.maparg("-", "n", false, true)
      assert.is_function(mapping.callback)
      mapping.callback()
    end

    select_submodule("unstaged")
    assert.same({ name .. " has uncommitted changes" }, preview())
    assert.is_false(vim.bo[session.modified_bufnr].modifiable)
    assert.is_true(require("codediff.ui.view").toggle_layout(tabpage))
    assert.same({ name .. " has uncommitted changes" }, preview())

    vim.api.nvim_set_current_win(explorer.winid)
    toggle_stage()
    assert.equals("", parent.command({ "diff", "--cached", "--name-only" }))

    parent.write_file(name .. "/file.txt", { "original" })
    parent.command({ "-C", name, "checkout", "--detach", updated })
    parent.write_file(name .. "/file.txt", { "dirty again" })
    refresh.request(tabpage, { full = true })
    assert.is_true(vim.wait(5000, function()
      return preview()[1] == ("Submodule commit: %s → %s"):format(original:sub(1, 7), updated:sub(1, 7))
    end))
    assert.equals(name .. " has uncommitted changes", preview()[2])
    select_submodule("unstaged")
    toggle_stage()
    assert.is_true(vim.wait(5000, function()
      return vim.trim(parent.command({ "rev-parse", ":" .. name })) == updated
    end))
    assert.equals("dirty again", parent.read_file(name .. "/file.txt")[1])
    refresh.request(tabpage, { full = true })
    assert.is_true(vim.wait(5000, function()
      for _, entry in ipairs(explorer.data.status_result.staged) do
        if entry.path == name then
          return true
        end
      end
    end))
    select_submodule("staged")
    assert.equals(1, #preview())
    toggle_stage()
    assert.is_true(vim.wait(5000, function()
      return vim.trim(parent.command({ "rev-parse", ":" .. name })) == original
    end))
    assert.is_false(entered)
  end)
end)
