local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local json = require("discourse-graphs.utils.json")
local jsString = require("discourse-graphs.utils.jsString")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local maskNonProse = require("discourse-graphs.utils.maskNonProse").maskNonProse
local unicode = require("discourse-graphs.utils.unicode")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local uv = vim.uv

local HEAD_CHUNK_BYTES = 4096
local READ_MODE = 292
local RACY_WINDOW_SECONDS = 2
local MARKDOWN_EXTENSION = "md"
local FRONTMATTER_START = "^%-%-%-\r?\n"
local DELIMITER_LINE = "^%-%-%-[ \t]*$"
local FENCE_LINE = "^%s*([`~])%1%1"
local TAG_PATTERN = "()#([^%s!\"#$%%&'()*+,.:;<=>?@^`{|}~%[%]\\]+)"
local TAG_BOUNDARY = "^[%s*=~]?$"
local WIKILINK = "%[%[[^\n]-%]%]"
local BLOCK_TOGGLES = { ["$$"] = true, ["%%"] = true }

---@class TagCache
---@field tag string
---@field line integer

---@class CachedMetadata
---@field frontmatter? table
---@field tags TagCache[]

---@class MetadataEntry
---@field token string
---@field readAtSeconds integer
---@field frontmatter table|false
---@field tags? TagCache[]

---@class WorkspaceMetadata
---@field entriesByPath table<string, MetadataEntry>
---@field isSubscribed boolean

---@type table<string, WorkspaceMetadata>
local metadataByWorkspacePath = {}

local dropPath = function(plugin, metadata, path)
  if not path then
    return
  end
  metadata.entriesByPath[path] = nil
  workspace.forgetFolderOf(plugin, path)
end

local subscribe = function(plugin, metadata)
  local fileChangeListener = lazyRequire.optional("utils.fileChangeListener")
  if not fileChangeListener or not fileChangeListener.onChange then
    return
  end
  metadata.isSubscribed = true
  fileChangeListener.onChange(plugin, function(change)
    dropPath(plugin, metadata, change.filePath)
    dropPath(plugin, metadata, change.oldPath)
  end)
end

local getMetadata = function(plugin)
  local metadata = metadataByWorkspacePath[plugin.workspacePath]
  if not metadata then
    metadata = { entriesByPath = {}, isSubscribed = false }
    metadataByWorkspacePath[plugin.workspacePath] = metadata
  end
  if not metadata.isSubscribed then
    subscribe(plugin, metadata)
  end
  return metadata
end

local makeToken = function(stats)
  return string.format(
    "%d:%d:%d",
    stats.mtime.sec,
    stats.mtime.nsec,
    stats.size
  )
end

local isSettled = function(token, stats, readAtSeconds)
  return token == makeToken(stats)
    and stats.mtime.sec + RACY_WINDOW_SECONDS <= readAtSeconds
end

local readHead = function(path)
  local fd = uv.fs_open(path, "r", READ_MODE)
  if not fd then
    return nil
  end
  local content = uv.fs_read(fd, HEAD_CHUNK_BYTES, 0) or ""
  local isComplete = #content < HEAD_CHUNK_BYTES
  while
    not isComplete
    and content:match(FRONTMATTER_START)
    and not frontmatterUtils.getFrontMatterInfo(content)
  do
    local chunk = uv.fs_read(fd, HEAD_CHUNK_BYTES, #content) or ""
    content = content .. chunk
    isComplete = #chunk < HEAD_CHUNK_BYTES
  end
  uv.fs_close(fd)
  return content
end

local parseFrontmatterBlock = function(content)
  return frontmatterUtils.readFrontmatter(content) or false
end

---@param lines string[]
---@return table<integer, boolean>
function M.findNonProseLines(lines)
  local isNonProseByLine = {}
  local closer = nil
  local hasFrontmatter = lines[1] ~= nil
    and lines[1]:match(DELIMITER_LINE) ~= nil

  for index, line in ipairs(lines) do
    local text = line:gsub("\r$", "")
    local trimmed = vim.trim(text)
    local fence = text:match(FENCE_LINE) and trimmed:match("^[`~]+")
    if closer then
      isNonProseByLine[index] = true
      if closer(text, trimmed, index) then
        closer = nil
      end
    elseif index == 1 and hasFrontmatter then
      isNonProseByLine[index] = true
      closer = function(candidate, _, candidateIndex)
        return candidateIndex > 1 and candidate:match(DELIMITER_LINE) ~= nil
      end
    elseif fence then
      isNonProseByLine[index] = true
      closer = function(_, candidate)
        return candidate:match("^[`~]+$") ~= nil
          and vim.startswith(candidate, fence)
      end
    elseif BLOCK_TOGGLES[trimmed] then
      isNonProseByLine[index] = true
      closer = function(_, candidate)
        return candidate == trimmed
      end
    end
  end
  return isNonProseByLine
end

local isPunctuationBlock = function(char)
  local first, second = char:byte(1, 2)
  return (first == 226 and second == 128)
    or (first == 226 and second == 129 and char:byte(3) <= 175)
    or (first == 226 and (second == 184 or second == 185))
end

local readTagName = function(text)
  for position, char in text:gmatch("()(" .. unicode.CHAR_PATTERN .. ")") do
    if isPunctuationBlock(char) or jsString.isWhitespace(char) then
      return text:sub(1, position - 1)
    end
  end
  return text
end

local hideWikilinks = function(line)
  return (
    line:gsub(WIKILINK, function(link)
      return string.rep(" ", #link)
    end)
  )
end

---@param content string
---@return TagCache[]
function M.getTags(content)
  local tags = {}
  if not content:find("#", 1, true) then
    return tags
  end
  local lines = vim.split(content, "\n", { plain = true })
  for index, line in ipairs(maskNonProse(lines)) do
    local prose = hideWikilinks(line)
    for start, text in prose:gmatch(TAG_PATTERN) do
      local before = prose:sub(start - 1, start - 1)
      local isAtBoundary = start == 1 or before:match(TAG_BOUNDARY) ~= nil
      local name = isAtBoundary and readTagName(text) or ""
      if name:match("%D") then
        table.insert(tags, { tag = "#" .. name, line = index - 1 })
      end
    end
  end
  return tags
end

local findModifiedBuffer = function(file)
  for _, info in ipairs(vim.fn.getbufinfo({ bufmodified = 1 })) do
    local isFileBuffer = info.name ~= ""
      and info.loaded == 1
      and vim.bo[info.bufnr].buftype == ""
    if isFileBuffer then
      local name = vim.fs.normalize(info.name)
      local isSameFile = name == file.absolutePath
        or uv.fs_realpath(name) == file.absolutePath
      if isSameFile then
        return info.bufnr
      end
    end
  end
  return nil
end

local readBufferEntry = function(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local content = table.concat(lines, "\n")
  return {
    frontmatter = parseFrontmatterBlock(content),
    tags = M.getTags(content),
  }
end

local readEntry = function(plugin, file)
  local bufnr = findModifiedBuffer(file)
  if bufnr then
    return readBufferEntry(bufnr)
  end

  local metadata = getMetadata(plugin)
  local stats = uv.fs_stat(file.absolutePath)
  if not stats or stats.type ~= "file" then
    metadata.entriesByPath[file.path] = nil
    return nil
  end

  local cached = metadata.entriesByPath[file.path]
  if cached and isSettled(cached.token, stats, cached.readAtSeconds) then
    return cached
  end

  local head = readHead(file.absolutePath)
  if not head then
    return nil
  end
  local entry = {
    token = makeToken(stats),
    readAtSeconds = os.time(),
    frontmatter = parseFrontmatterBlock(head),
  }
  metadata.entriesByPath[file.path] = entry
  return entry
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return table?
function M.getFrontmatter(plugin, file)
  local entry = readEntry(plugin, file)
  return entry and entry.frontmatter or nil
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return CachedMetadata?
function M.getFileCache(plugin, file)
  local entry = readEntry(plugin, file)
  if not entry then
    return nil
  end
  if not entry.tags then
    entry.tags = M.getTags(workspace.read(file) or "")
  end
  return { frontmatter = entry.frontmatter or nil, tags = entry.tags }
end

---@param plugin DiscourseGraphPlugin
---@param path? string
function M.invalidate(plugin, path)
  if not path then
    metadataByWorkspacePath[plugin.workspacePath] = nil
    workspace.forgetFolderOf(plugin)
    return
  end
  dropPath(plugin, getMetadata(plugin), path)
end

---@class LinkIndex
---@field filesByPath table<string, TFile>
---@field filesByName table<string, { file: TFile, path: string }[]>

---@param plugin DiscourseGraphPlugin
---@return LinkIndex
function M.makeLinkIndex(plugin)
  local index = { filesByPath = {}, filesByName = {} }
  for _, file in ipairs(workspace.getFiles(plugin)) do
    local path = jsString.toLowerCase(file.path)
    local name = vim.fs.basename(path)
    index.filesByPath[file.path] = file
    index.filesByName[name] = index.filesByName[name] or {}
    table.insert(index.filesByName[name], { file = file, path = path })
  end
  return index
end

local getFolder = function(path)
  return path:match("^(.*)/[^/]*$") or ""
end

local resolveRelative = function(target, sourceFolder)
  if vim.startswith(target, "./../") then
    target = target:sub(3)
  end
  if vim.startswith(target, "./") then
    target = target:sub(3)
  end
  while vim.startswith(target, "../") do
    target = target:sub(4)
    sourceFolder = getFolder(sourceFolder)
  end
  return sourceFolder == "" and target or sourceFolder .. "/" .. target
end

local findExactPath = function(entries, target)
  for _, entry in ipairs(entries) do
    if entry.path == target then
      return entry.file
    end
  end
  return nil
end

local isShorterPath = function(left, right)
  return vim.str_utfindex(left.path, "utf-16")
    - vim.str_utfindex(right.path, "utf-16")
end

local rankByFolder = function(entries, target, sourceFolder)
  local inside, outside = {}, {}
  for _, entry in ipairs(entries) do
    if vim.endswith(entry.path, target) then
      local isInside = vim.startswith(entry.path, sourceFolder)
      table.insert(isInside and inside or outside, {
        file = entry.file,
        path = entry.file.path,
      })
    end
  end
  local ranked = jsString.sortStable(inside, isShorterPath)
  vim.list_extend(ranked, jsString.sortStable(outside, isShorterPath))
  return vim.tbl_map(function(entry)
    return entry.file
  end, ranked)
end

local findNamesakes = function(index, linkpath)
  local target = jsString.toLowerCase(linkpath)
  local name = target:match("[^/]*$")
  local entries = name:find(".", 1, true) and index.filesByName[name]
  if entries then
    return entries, target
  end
  return index.filesByName[name .. "." .. MARKDOWN_EXTENSION],
    target .. "." .. MARKDOWN_EXTENSION
end

---@param index LinkIndex
---@param linkpath string
---@param sourcePath string
---@return TFile[]
function M.getLinkpathDest(index, linkpath, sourcePath)
  if linkpath == "" and index.filesByPath[sourcePath] then
    return { index.filesByPath[sourcePath] }
  end
  local entries, target = findNamesakes(index, linkpath)
  if not entries then
    return {}
  end
  if #entries == 1 and not target:find("/", 1, true) then
    return { entries[1].file }
  end

  local sourceFolder = getFolder(jsString.toLowerCase(sourcePath))
  local isRelative = vim.startswith(target, "./")
    or vim.startswith(target, "../")
  if isRelative then
    target = resolveRelative(target, sourceFolder)
  end
  local exact = findExactPath(entries, (target:gsub("^/", "")))
  if exact then
    return { exact }
  end
  if vim.startswith(linkpath, "/") then
    return {}
  end
  return rankByFolder(entries, target, sourceFolder)
end

---@param plugin DiscourseGraphPlugin
---@param linkpath string
---@param sourcePath string
---@return TFile?
function M.getFirstLinkpathDest(plugin, linkpath, sourcePath)
  local index = M.makeLinkIndex(plugin)
  return M.getLinkpathDest(index, linkpath, sourcePath or "")[1]
end

return M
