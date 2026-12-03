-- Git revision file content and its in-memory cache.
local M = {}

local run_git_async = require("codediff.core.git.runner").run_async

-- Validate UTF-8 byte sequences in pure Lua so valid UTF-8 avoids iconv work.
local function is_valid_utf8(s, start_idx)
  local len = #s
  local i = start_idx or 1
  while i <= len do
    local b1 = s:byte(i)
    if b1 < 0x80 then
      i = i + 1
    elseif b1 >= 0xC2 and b1 <= 0xDF then
      if i + 1 > len then
        return false
      end
      local b2 = s:byte(i + 1)
      if b2 < 0x80 or b2 > 0xBF then
        return false
      end
      i = i + 2
    elseif b1 >= 0xE0 and b1 <= 0xEF then
      if i + 2 > len then
        return false
      end
      local b2, b3 = s:byte(i + 1, i + 2)
      if b1 == 0xE0 then
        if b2 < 0xA0 or b2 > 0xBF then
          return false
        end
      elseif b1 == 0xED then
        if b2 < 0x80 or b2 > 0x9F then
          return false
        end
      else
        if b2 < 0x80 or b2 > 0xBF then
          return false
        end
      end
      if b3 < 0x80 or b3 > 0xBF then
        return false
      end
      i = i + 3
    elseif b1 >= 0xF0 and b1 <= 0xF4 then
      if i + 3 > len then
        return false
      end
      local b2, b3, b4 = s:byte(i + 1, i + 3)
      if b1 == 0xF0 then
        if b2 < 0x90 or b2 > 0xBF then
          return false
        end
      elseif b1 == 0xF4 then
        if b2 < 0x80 or b2 > 0x8F then
          return false
        end
      else
        if b2 < 0x80 or b2 > 0xBF then
          return false
        end
      end
      if b3 < 0x80 or b3 > 0xBF or b4 < 0x80 or b4 > 0xBF then
        return false
      end
      i = i + 4
    else
      return false
    end
  end
  return true
end

local function convert_bom(rest, from_enc)
  local converted = vim.iconv(rest, from_enc, "utf-8")
  if not converted then
    return nil
  end
  return (converted:gsub("\r\n", "\n"))
end

-- Decode raw git show bytes into internal UTF-8 following Neovim fileencodings.
function M.decode_content(output, fileencodings)
  if not output or output == "" then
    return output
  end

  -- Fast path: pure ASCII needs no BOM check or encoding conversion.
  if not output:find("[\x80-\xff]") then
    return output
  end

  if not fileencodings or fileencodings == "" then
    return output
  end

  local has_nul = output:find("\0", 1, true) ~= nil
  local raw_qmarks = nil

  for _, raw_enc in ipairs(vim.split(fileencodings, ",", { plain = true, trimempty = true })) do
    local enc = vim.trim(raw_enc):lower()
    if enc == "ucs-bom" then
      if output:sub(1, 4) == "\x00\x00\xfe\xff" then
        local converted = convert_bom(output:sub(5), "utf-32be")
        if converted then
          return converted
        end
      elseif output:sub(1, 4) == "\xff\xfe\x00\x00" then
        local converted = convert_bom(output:sub(5), "utf-32le")
        if converted then
          return converted
        end
      elseif output:sub(1, 3) == "\xef\xbb\xbf" then
        if is_valid_utf8(output, 4) then
          return output:sub(4)
        end
      elseif output:sub(1, 2) == "\xfe\xff" then
        local converted = convert_bom(output:sub(3), "utf-16be")
        if converted then
          return converted
        end
      elseif output:sub(1, 2) == "\xff\xfe" then
        local converted = convert_bom(output:sub(3), "utf-16le")
        if converted then
          return converted
        end
      end
    elseif enc == "utf-8" or enc == "utf8" or enc == "default" then
      if not has_nul and is_valid_utf8(output, 1) then
        return output
      end
    elseif not has_nul then
      local converted = vim.iconv(output, enc, "utf-8")
      if converted then
        if raw_qmarks == nil then
          raw_qmarks = select(2, output:gsub("%?", ""))
        end
        local converted_qmarks = select(2, converted:gsub("%?", ""))
        if converted_qmarks <= raw_qmarks and is_valid_utf8(converted, 1) then
          return converted
        end
      end
    end
  end

  return output
end

-- LRU Cache for git file content
-- Stores recently fetched file content to avoid redundant git calls
local ContentCache = {}
ContentCache.__index = ContentCache

function ContentCache.new(max_size)
  local self = setmetatable({}, ContentCache)
  self.max_size = max_size or 50 -- Default: cache 50 files
  self.cache = {} -- {key -> lines}
  self.access_order = {} -- List of keys in LRU order (most recent last)
  return self
end

function ContentCache:_make_key(revision, git_root, rel_path, fileencodings)
  return git_root .. ":::" .. revision .. ":::" .. rel_path .. ":::" .. (fileencodings or "")
end

-- Helper to update access order (move key to end = most recently used)
function ContentCache:_update_access_order(key)
  for i, k in ipairs(self.access_order) do
    if k == key then
      table.remove(self.access_order, i)
      break
    end
  end
  table.insert(self.access_order, key)
end

function ContentCache:get(revision, git_root, rel_path, fileencodings)
  local key = self:_make_key(revision, git_root, rel_path, fileencodings)
  local entry = self.cache[key]

  if entry then
    self:_update_access_order(key)
    -- Return a copy to prevent cache corruption
    return vim.list_extend({}, entry)
  end

  return nil
end

function ContentCache:put(revision, git_root, rel_path, lines, fileencodings)
  local key = self:_make_key(revision, git_root, rel_path, fileencodings)

  -- If already exists, update access order
  if self.cache[key] then
    self:_update_access_order(key)
  else
    -- Check if cache is full
    if #self.access_order >= self.max_size then
      -- Evict least recently used (first item)
      local lru_key = table.remove(self.access_order, 1)
      self.cache[lru_key] = nil
    end
    table.insert(self.access_order, key)
  end

  -- Store a copy to prevent cache corruption
  self.cache[key] = vim.list_extend({}, lines)
end

function ContentCache:clear()
  self.cache = {}
  self.access_order = {}
end

-- Global cache instance
local file_content_cache = ContentCache.new(50)

-- Public API to clear cache if needed
function M.clear_cache()
  file_content_cache:clear()
end

-- Get file content from a specific git revision (async, atomic)
-- revision: e.g., "HEAD", "HEAD~1", commit hash, branch name, tag
-- git_root: absolute path to git repository root
-- rel_path: relative path from git root (with forward slashes)
-- callback: function(err, lines) where lines is a table of strings
function M.get_file_content(revision, git_root, rel_path, callback)
  -- Capture fileencodings on the main loop before async git execution.
  local fencs = not vim.in_fast_event() and vim.o.fileencodings or nil

  -- Branches, HEAD and index stages can change without changing the path.
  local is_mutable = not require("codediff.core.git.revision").is_fixed(revision)

  -- Check cache first (only for immutable revisions)
  if not is_mutable and fencs ~= nil then
    local cached_lines = file_content_cache:get(revision, git_root, rel_path, fencs)
    if cached_lines then
      callback(nil, cached_lines)
      return
    end
  end

  -- Cache miss or mutable revision - fetch from git
  local git_object = revision .. ":" .. rel_path

  run_git_async({ "show", git_object }, { cwd = git_root }, function(err, output)
    if err then
      if err:match("does not exist") or err:match("exists on disk, but not in") or err:match("is in the index, but not at stage") then
        callback(string.format("File %s' not found in revision %s'", rel_path, revision), nil)
      else
        callback(err, nil)
      end
      return
    end

    local function finish(encodings)
      if not is_mutable then
        local cached_lines = file_content_cache:get(revision, git_root, rel_path, encodings)
        if cached_lines then
          callback(nil, cached_lines)
          return
        end
      end

      local decoded = M.decode_content(output, encodings)
      local lines = vim.split(decoded, "\n")
      if lines[#lines] == "" then
        table.remove(lines, #lines)
      end

      -- Store in cache (only for immutable revisions)
      if not is_mutable then
        file_content_cache:put(revision, git_root, rel_path, lines, encodings)
      end

      callback(nil, lines)
    end

    if fencs ~= nil then
      finish(fencs)
    else
      vim.schedule(function()
        finish(vim.o.fileencodings)
      end)
    end
  end)
end

return M
