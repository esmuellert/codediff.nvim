-- Completion queries use a deterministic fixture, not the checkout's refs.
local git = require("codediff.core.git")
local commands = require("codediff.commands")
local fixture = require("tests.fixtures.refresh_repo")
local h = require("tests.support")

describe("Command Completion", function()
  local repo, non_repo

  before_each(function()
    repo = fixture.new("history")
    repo.command({ "update-ref", "refs/remotes/origin/main", repo.second })
    non_repo = h.create_temp_dir()
  end)

  after_each(function()
    if repo then
      repo.cleanup()
    end
    if non_repo then
      vim.fn.delete(non_repo, "rf")
    end
  end)

  describe("git.get_git_root_sync", function()
    it("Returns git root for valid directory", function()
      assert.equals(repo.dir, git.get_git_root_sync(repo.dir))
    end)

    it("Returns nil for non-git directory", function()
      assert.is_nil(git.get_git_root_sync(non_repo))
    end)

    it("Handles file path input", function()
      assert.equals(repo.dir, git.get_git_root_sync(repo.path("a.txt")))
    end)
  end)

  describe("git.get_rev_candidates", function()
    it("Returns empty table for nil git_root", function()
      assert.same({}, git.get_rev_candidates(nil))
    end)

    it("Returns HEAD refs for valid git repo", function()
      local candidates = git.get_rev_candidates(repo.dir)
      assert.is_true(vim.tbl_contains(candidates, "HEAD"))
      assert.is_true(vim.tbl_contains(candidates, "HEAD~1"))
    end)

    it("Returns branches for valid git repo", function()
      local candidates = git.get_rev_candidates(repo.dir)
      for _, branch in ipairs({ "main", "review/left", "review/right" }) do
        assert.is_true(vim.tbl_contains(candidates, branch), "missing fixture branch " .. branch)
      end
    end)

    it("Returns tags for valid git repo", function()
      local candidates = git.get_rev_candidates(repo.dir)
      for _, tag in ipairs({ "fixture/base", "fixture/one", "fixture/two" }) do
        assert.is_true(vim.tbl_contains(candidates, tag), "missing fixture tag " .. tag)
      end
    end)

    it("Returns remotes for valid git repo", function()
      assert.is_true(vim.tbl_contains(git.get_rev_candidates(repo.dir), "origin/main"))
    end)
  end)

  describe("commands.SUBCOMMANDS", function()
    it("Exports SUBCOMMANDS list", function()
      assert.is_table(commands.SUBCOMMANDS)
      assert.is_true(#commands.SUBCOMMANDS > 0)
    end)

    it("Contains expected subcommands", function()
      for _, name in ipairs({ "file", "buffer", "disk", "pr", "install" }) do
        assert.is_true(vim.tbl_contains(commands.SUBCOMMANDS, name), "missing subcommand " .. name)
      end
    end)
  end)

  describe("Completion caching", function()
    it("Returns consistent results on repeated calls", function()
      assert.same(git.get_rev_candidates(repo.dir), git.get_rev_candidates(repo.dir))
    end)
  end)

  it("completes buffer numbers and current/alternate symbols for both operands", function()
    local buf = vim.api.nvim_create_buf(true, false)
    for _, line in ipairs({ "CodeDiff buffer ", "CodeDiff buffer % " }) do
      local candidates = commands.complete("", line)
      assert.is_true(vim.tbl_contains(candidates, tostring(buf)))
      assert.is_true(vim.tbl_contains(candidates, "%"))
      assert.is_true(vim.tbl_contains(candidates, "#"))
    end
    local lead = tostring(buf)
    assert.is_true(vim.tbl_contains(commands.complete(lead, "CodeDiff buffer " .. lead), lead))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  describe(":CodeDiff file completion", function()
    local prev_cwd

    before_each(function()
      prev_cwd = vim.fn.getcwd()
      vim.fn.chdir(repo.dir)
    end)

    after_each(function()
      if prev_cwd then
        vim.fn.chdir(prev_cwd)
      end
    end)

    it("completes disk file paths", function()
      assert.is_true(vim.tbl_contains(commands.complete("a.", "CodeDiff disk a."), "a.txt"))
    end)

    it("Completes both files and revisions for argument 1", function()
      local all = commands.complete("", "CodeDiff file ")
      assert.is_true(vim.tbl_contains(all, "a.txt"))
      assert.is_true(vim.tbl_contains(all, "HEAD"))
      assert.is_true(vim.tbl_contains(all, "main"))

      local file_lead = commands.complete("a.", "CodeDiff file a.")
      assert.is_true(vim.tbl_contains(file_lead, "a.txt"))

      local rev_lead = commands.complete("HE", "CodeDiff file HE")
      assert.is_true(vim.tbl_contains(rev_lead, "HEAD"))
    end)

    it("Completes both files and revisions for argument 2", function()
      local all = commands.complete("", "CodeDiff file a.txt ")
      assert.is_true(vim.tbl_contains(all, "b.txt"))
      assert.is_true(vim.tbl_contains(all, "HEAD"))

      local rev_lead = commands.complete("HE", "CodeDiff file main HE")
      assert.is_true(vim.tbl_contains(rev_lead, "HEAD"))

      local file_lead = commands.complete("b.", "CodeDiff file a.txt b.")
      assert.is_true(vim.tbl_contains(file_lead, "b.txt"))
    end)

    it("Deduplicates candidates when a file name matches a revision", function()
      vim.fn.writefile({ "shadow" }, repo.path("main"))
      local cands = commands.complete("ma", "CodeDiff file ma")
      local count = 0
      for _, c in ipairs(cands) do
        if c == "main" then
          count = count + 1
        end
      end
      assert.equals(1, count)
    end)
  end)
end)
