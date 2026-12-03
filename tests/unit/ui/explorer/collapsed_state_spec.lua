local Tree = require("codediff.ui.lib.tree")
local config = require("codediff.config")
local explorer_tree = require("codediff.ui.explorer.tree")
local state_key = explorer_tree._test.state_key

local function dir_node(name, dir_path, group, children)
  return Tree.Node({
    text = name,
    data = { type = "directory", name = name, dir_path = dir_path, group = group },
  }, children or {})
end

local function group_node(name, children)
  return Tree.Node({
    text = name,
    data = { type = "group", name = name },
  }, children or {})
end

local function find_dir(tree, dir_path, group)
  local found = nil
  local function walk(node)
    if found or not node.data then
      return
    end
    if node.data.type == "directory" and node.data.dir_path == dir_path and node.data.group == group then
      found = node
      return
    end
    for _, id in ipairs(node:get_child_ids() or {}) do
      local child = tree:get_node(id)
      if child then
        walk(child)
      end
    end
  end
  for _, node in ipairs(tree:get_nodes()) do
    walk(node)
  end
  return found
end

describe("state_key", function()
  it("returns nil for nodes without data", function()
    local node = Tree.Node({ text = "x" })
    node.data = nil
    assert.is_nil(state_key(node))
  end)

  it("returns nil for file nodes", function()
    local node = Tree.Node({ text = "foo.lua", data = { path = "src/foo.lua" } })
    assert.is_nil(state_key(node))
  end)

  it("keys group by name", function()
    assert.equal("group:unstaged", state_key(group_node("unstaged")))
  end)

  it("keys directory by group and full dir_path", function()
    local node = dir_node("internal", "src/internal", "unstaged")
    assert.equal("dir:unstaged:src/internal", state_key(node))
  end)

  it("distinguishes same dir_path in different groups", function()
    local n1 = dir_node("internal", "src/internal", "unstaged")
    local n2 = dir_node("internal", "src/internal", "staged")
    assert.not_equal(state_key(n1), state_key(n2))
  end)

  it("distinguishes same basename with different dir_path", function()
    local n1 = dir_node("utils", "a/utils", "unstaged")
    local n2 = dir_node("utils", "b/utils", "unstaged")
    assert.not_equal(state_key(n1), state_key(n2))
  end)

  it("falls back to name when dir_path is absent", function()
    local node = Tree.Node({
      text = "bar",
      data = { type = "directory", name = "bar", group = "unstaged" },
    })
    assert.equal("dir:unstaged:bar", state_key(node))
  end)
end)

describe("explorer_tree.rebuild collapsed state", function()
  local original_view_mode

  before_each(function()
    original_view_mode = config.options.explorer and config.options.explorer.view_mode
    config.setup({ explorer = { view_mode = "tree" } })
  end)

  after_each(function()
    config.setup({ explorer = { view_mode = original_view_mode or "list" } })
  end)

  it("preserves collapsed state independently for same-named sibling subdirectories", function()
    local status_result = {
      unstaged = {
        { path = "a/utils/one.lua", status = "M" },
        { path = "b/utils/two.lua", status = "M" },
      },
      staged = {},
      conflicts = {},
    }
    local root_nodes = explorer_tree.create_tree_data(status_result, "/tmp/repo", nil, false)
    local tree = Tree({
      bufnr = vim.api.nvim_create_buf(false, true),
      nodes = root_nodes,
    })
    local explorer = {
      tree = tree,
      is_hidden = true,
      data = { status_result = status_result, git_root = "/tmp/repo" },
    }

    -- Start with everything expanded, then collapse only a/utils
    explorer_tree.rebuild(explorer)
    local a_utils = find_dir(tree, "a/utils", "unstaged")
    local b_utils = find_dir(tree, "b/utils", "unstaged")
    assert.is_not_nil(a_utils)
    assert.is_not_nil(b_utils)
    a_utils:collapse()
    b_utils:expand()

    explorer_tree.rebuild(explorer)

    local a_utils_after = find_dir(tree, "a/utils", "unstaged")
    local b_utils_after = find_dir(tree, "b/utils", "unstaged")
    assert.is_false(a_utils_after:is_expanded())
    assert.is_true(b_utils_after:is_expanded())
  end)

  it("does not bleed collapsed state across staged and unstaged groups", function()
    local status_result = {
      unstaged = { { path = "src/utils/file.lua", status = "M" } },
      staged = { { path = "src/utils/file.lua", status = "M" } },
      conflicts = {},
    }
    local root_nodes = explorer_tree.create_tree_data(status_result, "/tmp/repo", nil, false)
    local tree = Tree({
      bufnr = vim.api.nvim_create_buf(false, true),
      nodes = root_nodes,
    })
    local explorer = {
      tree = tree,
      is_hidden = true,
      data = { status_result = status_result, git_root = "/tmp/repo" },
    }

    explorer_tree.rebuild(explorer)
    local unstaged_utils = find_dir(tree, "src/utils", "unstaged")
    local staged_utils = find_dir(tree, "src/utils", "staged")
    assert.is_not_nil(unstaged_utils)
    assert.is_not_nil(staged_utils)
    unstaged_utils:collapse()
    staged_utils:expand()

    explorer_tree.rebuild(explorer)

    assert.is_false(find_dir(tree, "src/utils", "unstaged"):is_expanded())
    assert.is_true(find_dir(tree, "src/utils", "staged"):is_expanded())
  end)
end)
