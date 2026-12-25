local editorUtils = require("discourse-graphs.utils.editor")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local SAFE_GIT_OPTIONS =
  { "-c", "safe.bareRepository=explicit", "-c", "core.fsmonitor=false" }
local SAFE_GIT_ENV = { GIT_ALLOW_PROTOCOL = "none", GIT_NO_LAZY_FETCH = "1" }
local GIT_TIMEOUT_MS = 2000
local SHORT_COMMIT_LENGTH = 7
local SYMBOL_KINDS = {
  "function",
  "method",
  "class",
  "struct",
  "interface",
  "enum",
  "trait",
  "impl",
  "type",
}
local SYMBOL_SUFFIXES = {
  "",
  "_declaration",
  "_definition",
  "_expression",
  "_item",
  "_spec",
  "_specifier",
  "_signature",
}
local OTHER_SYMBOL_TYPES = { "arrow_function", "local_function" }
local NAME_FIELDS = { "name", "declarator", "left", "pattern", "type" }
local MAX_NAME_DISTANCE = 3

---@class CodeContext
---@field path string
---@field firstLine? integer
---@field lastLine? integer
---@field lines? string[]
---@field language? string
---@field symbol? string
---@field commit? string
---@field url? string

local symbolTypes = {}
for _, kind in ipairs(SYMBOL_KINDS) do
  for _, suffix in ipairs(SYMBOL_SUFFIXES) do
    symbolTypes[kind .. suffix] = true
  end
end
for _, name in ipairs(OTHER_SYMBOL_TYPES) do
  symbolTypes[name] = true
end

local getNameNode
getNameNode = function(node)
  for _, field in ipairs(NAME_FIELDS) do
    local named = node:field(field)[1]
    if named then
      return getNameNode(named) or named
    end
  end
  return nil
end

local getOwnName = function(node, bufnr)
  local nameNode = node:field("name")[1] or getNameNode(node)
  return nameNode and vim.treesitter.get_node_text(nameNode, bufnr) or nil
end

local getAssignedName = function(node, bufnr)
  local parent = node:parent()
  for _ = 1, MAX_NAME_DISTANCE do
    if not parent or symbolTypes[parent:type()] then
      return nil
    end
    local target = getNameNode(parent)
    if not target and parent:named_child(0) then
      target = getNameNode(parent:named_child(0))
    end
    if target then
      return vim.treesitter.get_node_text(target, bufnr)
    end
    parent = parent:parent()
  end
  return nil
end

local getLastLine = function(node)
  local _, _, endRow, endColumn = node:range()
  return endColumn == 0 and endRow or endRow + 1
end

local findSymbol = function(bufnr, firstLine, lastLine)
  local hasParser, parser = pcall(vim.treesitter.get_parser, bufnr)
  if not hasParser or not parser then
    return nil
  end
  parser:parse()
  local line =
    vim.api.nvim_buf_get_lines(bufnr, firstLine - 1, firstLine, false)[1]
  local column = #(line or ""):match("^%s*")
  local node = vim.treesitter.get_node({
    bufnr = bufnr,
    pos = { firstLine - 1, column },
  })

  local names = {}
  local symbol
  while node do
    local contains = symbolTypes[node:type()] and getLastLine(node) >= lastLine
    local name = contains
      and (getOwnName(node, bufnr) or getAssignedName(node, bufnr))
    if name and not name:find("\n", 1, true) then
      table.insert(names, 1, name)
      symbol = symbol
        or { firstLine = node:range() + 1, lastLine = getLastLine(node) }
    end
    node = node:parent()
  end
  if symbol then
    symbol.name = table.concat(names, ".")
  end
  return symbol
end

local readGit = function(folder, arguments)
  local command = vim.list_extend({ "git" }, SAFE_GIT_OPTIONS)
  vim.list_extend(command, { "-C", folder })
  vim.list_extend(command, arguments)
  local ok, process = pcall(vim.system, command, { env = SAFE_GIT_ENV })
  if not ok then
    return nil
  end
  local result = process:wait(GIT_TIMEOUT_MS)
  return result.code == 0 and result.stdout or nil
end

local runGit = function(folder, arguments)
  local output = readGit(folder, arguments)
  return output and vim.trim(output)
end

local toUnixLines = function(content)
  return (content:gsub("\r\n", "\n"))
end

local isCommitted = function(file, folder, name)
  local committed = readGit(folder, { "cat-file", "blob", "HEAD:./" .. name })
  local current = committed and workspace.read(file)
  return current ~= nil and toUnixLines(committed) == toUnixLines(current)
end

---@param remote string
---@return string?
function M.getWebUrl(remote)
  local path = remote:gsub("%.git$", "")
  local host, repository = path:match("^%a[%w+.-]*://([^/]+)/(.+)$")
  if not host then
    host, repository = path:match("^([^/:]+):(.+)$")
  end
  if not host or not host:find(".", 1, true) then
    return nil
  end
  local name = host:gsub("^.*@", ""):gsub(":%d+$", "")
  return string.format("https://%s/%s", name, repository)
end

local encodePath = function(path)
  return (vim.uri_encode(path, "rfc2396"):gsub("%%2[Ff]", "/"))
end

local getCommit = function(file)
  local folder = vim.fs.dirname(file.absolutePath)
  local name = vim.fs.basename(file.absolutePath)
  local commit = isCommitted(file, folder, name)
    and runGit(folder, { "rev-parse", "HEAD" })
  if not commit then
    return nil
  end
  local prefix = runGit(folder, { "rev-parse", "--show-prefix" }) or ""
  local remote = runGit(folder, { "remote", "get-url", "origin" })
  local remoteBranches = remote
    and runGit(folder, { "branch", "-r", "--contains", commit })
  local isPushed = remoteBranches ~= nil and remoteBranches ~= ""
  local webUrl = isPushed and M.getWebUrl(remote) or nil
  return {
    hash = commit:sub(1, SHORT_COMMIT_LENGTH),
    url = webUrl and string.format(
      "%s/blob/%s/%s",
      webUrl,
      commit,
      encodePath(prefix .. name)
    ),
  }
end

local getSelectedLines = function(editor)
  local from, to = editor.selection.from, editor.selection.to
  return from.line + 1, to.line + 1
end

---@param editor Editor
---@param file TFile
---@param options? { isWholeFile?: boolean }
---@return CodeContext
function M.getCodeContext(editor, file, options)
  local bufnr = editor.bufnr
  local commit = not vim.bo[bufnr].modified and getCommit(file) or {}
  local context = { path = file.path, commit = commit.hash, url = commit.url }
  if options and options.isWholeFile then
    return context
  end

  local cursorLine = editorUtils.getCursor(editor).line + 1
  local firstLine, lastLine = cursorLine, cursorLine
  local hasSelection = editorUtils.somethingSelected(editor)
  if hasSelection then
    firstLine, lastLine = getSelectedLines(editor)
  end
  local symbol = findSymbol(bufnr, firstLine, lastLine)
  if symbol and not hasSelection then
    firstLine, lastLine = symbol.firstLine, symbol.lastLine
  end

  context.firstLine = firstLine
  context.lastLine = lastLine
  context.lines =
    vim.api.nvim_buf_get_lines(bufnr, firstLine - 1, lastLine, false)
  context.language = vim.bo[bufnr].filetype
  context.symbol = symbol and symbol.name
  if context.url then
    context.url = string.format("%s#L%d-L%d", context.url, firstLine, lastLine)
  end
  return context
end

return M
