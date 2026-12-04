-- LuaLS type definitions for the codediff.nvim public API.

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
