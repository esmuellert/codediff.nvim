local git = require("codediff.core.git")
local panel = require("codediff.ui.refresh.panel")
local path = require("codediff.core.path")

describe("panel revision resolution cache", function()
  local original_resolve_revision
  local original_get_status_with_line_stats
  local original_get_diff_revisions_with_line_stats
  local resolve_calls
  local rev_hashes

  before_each(function()
    original_resolve_revision = git.resolve_revision
    original_get_status_with_line_stats = git.get_status_with_line_stats
    original_get_diff_revisions_with_line_stats = git.get_diff_revisions_with_line_stats
    resolve_calls = {}
    rev_hashes = {
      HEAD = string.rep("a", 40),
      ["HEAD~10"] = string.rep("b", 40),
    }
    git.resolve_revision = function(revision, _, callback)
      resolve_calls[#resolve_calls + 1] = revision
      callback(nil, rev_hashes[revision] or string.rep("f", 40))
    end
  end)

  after_each(function()
    git.resolve_revision = original_resolve_revision
    git.get_status_with_line_stats = original_get_status_with_line_stats
    git.get_diff_revisions_with_line_stats = original_get_diff_revisions_with_line_stats
  end)

  it("caches resolved symbolic revisions across repeated file comparisons", function()
    local data = panel.new({
      panel = { name = "explorer" },
      git_root = "/tmp/repo",
      original = path.empty(),
      modified = path.empty(),
    })
    local p = { name = "explorer", data = data }

    for i = 1, 5 do
      local comparison = panel.comparison(p, { path = "file" .. i .. ".lua", status = "M", group = "unstaged" })
      local done_called = false
      local resolved_result
      panel.resolve(comparison, function(err, resolved)
        assert.is_nil(err)
        resolved_result = resolved
        done_called = true
      end)
      assert.is_true(vim.wait(1000, function()
        return done_called
      end, 5))
      assert.equals(rev_hashes.HEAD, resolved_result.original_revision)
    end

    assert.same({ "HEAD" }, resolve_calls)
  end)

  it("skips git.resolve_revision for full 40-char and 64-char SHAs", function()
    local sha40 = string.rep("0123456789abcdef", 2) .. "01234567"
    local sha64 = string.rep("0123456789abcdef", 4)
    local done_called = false
    local resolved_result

    panel.resolve({
      git_root = "/tmp/repo",
      original_revision = sha40,
      modified_revision = sha64,
      resolved_revisions = {},
    }, function(err, resolved)
      assert.is_nil(err)
      resolved_result = resolved
      done_called = true
    end)

    assert.is_true(done_called)
    assert.equals(sha40, resolved_result.original_revision)
    assert.equals(sha64, resolved_result.modified_revision)
    assert.same({}, resolve_calls)
  end)

  it("clears the revision cache when M.read runs", function()
    local data = panel.new({
      panel = { name = "explorer" },
      git_root = "/tmp/repo",
      original = path.empty(),
      modified = path.empty(),
    })
    local p = { name = "explorer", data = data }

    local first_done = false
    panel.resolve(panel.comparison(p, { path = "a.lua", status = "M", group = "unstaged" }), function(err, resolved)
      assert.is_nil(err)
      assert.equals(string.rep("a", 40), resolved.original_revision)
      first_done = true
    end)
    assert.is_true(vim.wait(1000, function()
      return first_done
    end, 5))
    assert.same({ "HEAD" }, resolve_calls)

    -- Simulate HEAD moving to a new commit and a panel refresh running
    rev_hashes.HEAD = string.rep("c", 40)
    git.get_status_with_line_stats = function(_, callback)
      callback(nil, { unstaged = { { path = "a.lua", status = "M" } }, staged = {}, conflicts = {} })
    end

    local read_done = false
    local next_data
    panel.read({ panel = p }, function(err, updated)
      assert.is_nil(err)
      next_data = updated
      read_done = true
    end)
    assert.is_true(vim.wait(1000, function()
      return read_done
    end, 5))
    p.data = next_data

    local second_done = false
    panel.resolve(panel.comparison(p, { path = "a.lua", status = "M", group = "unstaged" }), function(err, resolved)
      assert.is_nil(err)
      assert.equals(string.rep("c", 40), resolved.original_revision)
      second_done = true
    end)
    assert.is_true(vim.wait(1000, function()
      return second_done
    end, 5))
    assert.same({ "HEAD", "HEAD" }, resolve_calls)
  end)
end)
