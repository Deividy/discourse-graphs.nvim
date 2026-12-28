local config = require("discourse-graphs.config")
local errors = require("discourse-graphs.lib.errors")
local fileContent = require("discourse-graphs.host.fileContent")
local json = require("discourse-graphs.lib.json")
local normalizeNfc = require("discourse-graphs.lib.unicode").normalizeNfc

local uv = vim.uv

local M = {}

local DEPENDENCIES_FOLDER = "node_modules"

local DATA_FILE_NAME = "data.json"
local LOCAL_FILE_NAME = "local.json"
local RELATIONS_FILE_NAME = "relations.json"
local DATA_FOLDER_NAME = ".discourse-graphs"
local GIT_FOLDER_NAME = ".git"
local MARKDOWN_EXTENSION = "md"
local FOLDER_MODE = 493
local NS_PER_MS = 1000000
local MS_PER_SECOND = 1000
local ROOT_PATH = "/"
local NO_BREAK_SPACES = { "\194\160", "\226\128\175" }
local VIEW_WORKSPACE_VARIABLE = "discourse_graphs_workspace_path"
local VIEW_FILE_VARIABLE = "discourse_graphs_file_path"
local RACY_WINDOW_SECONDS = 2

---@class TFile
---@field path string
---@field name string
---@field basename string
---@field extension string
---@field absolutePath string

---@class FileStats
---@field ctime integer
---@field mtime integer
---@field size integer

---@class FolderListing
---@field token string
---@field scannedAtSeconds integer
---@field entries FolderEntry[]

---@class FolderEntry
---@field file? TFile
---@field folder? string
---@field absolutePath string
---@field linkTarget? string

---@type table<string, table<string, FolderListing>>
local listingsByWorkspacePath = {}

---@param path string
---@return string
function M.normalizePath(path)
  local normalized = path:gsub("[\\/]+", "/"):gsub("^/", ""):gsub("/$", "")
  for _, space in ipairs(NO_BREAK_SPACES) do
    normalized = normalized:gsub(space, " ")
  end
  return normalized == "" and ROOT_PATH or normalizeNfc(normalized)
end

local leavesFolder = function(relativePath)
  return vim.list_contains(vim.split(relativePath, "/", { plain = true }), "..")
end

local toRealPath = function(path)
  local real = uv.fs_realpath(path)
  if real then
    return vim.fs.normalize(real)
  end
  local parent = uv.fs_realpath(vim.fs.dirname(path))
  if parent then
    return vim.fs.joinpath(vim.fs.normalize(parent), vim.fs.basename(path))
  end
  return vim.fs.normalize(path)
end

local toAbsolutePath = function(target)
  if type(target) == "table" then
    return target.absolutePath
  end
  return vim.fs.normalize(vim.fn.fnamemodify(target, ":p"))
end

local isInside = function(folder, path)
  return path == folder or vim.startswith(path, folder .. "/")
end

local getStartFolder = function(path)
  if uv.fs_stat(path) and vim.fn.isdirectory(path) == 1 then
    return path
  end
  return vim.fs.dirname(path)
end

---@param path? string
---@return string
function M.findWorkspacePath(path)
  local override = config.get().workspacePath
  if override then
    return toRealPath(vim.fn.fnamemodify(vim.fn.expand(override), ":p"))
  end

  local start = toAbsolutePath(path and path ~= "" and path or uv.cwd())
  local root = vim.fs.root(start, { DATA_FOLDER_NAME, GIT_FOLDER_NAME })
    or getStartFolder(start)
  return toRealPath(root)
end

---@param path string
---@return boolean
function M.isHomeFolder(path)
  return path == toRealPath(uv.os_homedir())
end

---@param bufnr? integer
---@return string
function M.getWorkspacePath(bufnr)
  bufnr = bufnr or 0
  if vim.bo[bufnr].buftype ~= "" then
    return M.findWorkspacePath(vim.b[bufnr][VIEW_WORKSPACE_VARIABLE])
  end
  return M.findWorkspacePath(vim.api.nvim_buf_get_name(bufnr))
end

---@param bufnr integer
---@param source { workspacePath?: string, filePath?: string }
function M.setViewSource(bufnr, source)
  vim.b[bufnr][VIEW_WORKSPACE_VARIABLE] = source.workspacePath
  vim.b[bufnr][VIEW_FILE_VARIABLE] = source.filePath
end

---@param bufnr integer
---@return { workspacePath?: string, filePath?: string }
function M.getViewSource(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  local isFileBuffer = name ~= "" and vim.bo[bufnr].buftype == ""
  return {
    workspacePath = (M.getWorkspacePath(bufnr)),
    filePath = isFileBuffer and name or vim.b[bufnr][VIEW_FILE_VARIABLE],
  }
end

---@param workspacePath string
---@return string
function M.getDataFilePath(workspacePath)
  return vim.fs.joinpath(workspacePath, DATA_FOLDER_NAME, DATA_FILE_NAME)
end

---@param workspacePath string
---@return string
function M.getLocalDataFilePath(workspacePath)
  return vim.fs.joinpath(workspacePath, DATA_FOLDER_NAME, LOCAL_FILE_NAME)
end

---@param workspacePath string
---@return string
function M.getRelationsFilePath(workspacePath)
  return vim.fs.joinpath(workspacePath, DATA_FOLDER_NAME, RELATIONS_FILE_NAME)
end

local isAbsolute = function(path)
  return path:match("^/") ~= nil or path:match("^%a:[/\\]") ~= nil
end

local findInsideWorkspace = function(plugin, path)
  for _, candidate in ipairs({ vim.fs.normalize(path), toRealPath(path) }) do
    if isInside(plugin.workspacePath, candidate) then
      return candidate
    end
  end
  return nil
end

---@param plugin DiscourseGraphPlugin
---@param path string
---@return string?
function M.toWorkspaceRelativePath(plugin, path)
  if not isAbsolute(path) then
    return M.normalizePath(path)
  end
  local inside = findInsideWorkspace(plugin, path)
  return inside and M.normalizePath(inside:sub(#plugin.workspacePath + 1))
end

---@param plugin DiscourseGraphPlugin
---@param path string
---@return TFile?
function M.makeFile(plugin, path)
  local relativePath = M.toWorkspaceRelativePath(plugin, path)
  local isFilePath = relativePath
    and relativePath ~= ROOT_PATH
    and not leavesFolder(relativePath)
  if not isFilePath then
    return nil
  end
  local name = vim.fs.basename(relativePath)
  local extension = name:match("^.+%.([^.]+)$") or ""
  local basename = extension == "" and name or name:sub(1, -#extension - 2)
  return {
    path = relativePath,
    name = name,
    basename = basename,
    extension = extension:lower(),
    absolutePath = isAbsolute(path) and findInsideWorkspace(plugin, path)
      or vim.fs.joinpath(plugin.workspacePath, relativePath),
  }
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return boolean
function M.isStoredInWorkspace(plugin, file)
  return isInside(plugin.workspacePath, toRealPath(file.absolutePath))
end

---@param target TFile|string
---@return boolean
function M.exists(target)
  return uv.fs_stat(toAbsolutePath(target)) ~= nil
end

---@param plugin DiscourseGraphPlugin
---@param bufnr? integer
---@return TFile?
function M.getActiveFile(plugin, bufnr)
  bufnr = bufnr or 0
  local name = vim.api.nvim_buf_get_name(bufnr)
  if vim.bo[bufnr].buftype ~= "" then
    name = vim.b[bufnr][VIEW_FILE_VARIABLE] or ""
  end
  if name == "" then
    return nil
  end
  return M.makeFile(plugin, name)
end

local toMilliseconds = function(time)
  return time.sec * MS_PER_SECOND + math.floor(time.nsec / NS_PER_MS + 0.5)
end

---@param target TFile|string
---@return FileStats?
function M.stat(target)
  local stats = uv.fs_stat(toAbsolutePath(target))
  if not stats then
    return nil
  end
  return {
    ctime = toMilliseconds(stats.birthtime),
    mtime = toMilliseconds(stats.mtime),
    size = stats.size,
  }
end

local isLinkIntoWorkspace = function(plugin, linkTarget)
  return isInside(plugin.workspacePath, linkTarget)
    or isInside(linkTarget, plugin.workspacePath)
end

local makeEntry = function(plugin, relativePath, absolutePath, kind)
  local linkTarget = kind == "link" and uv.fs_realpath(absolutePath) or nil
  if kind == "link" then
    local isOutside = linkTarget and not isLinkIntoWorkspace(plugin, linkTarget)
    local stats = isOutside and uv.fs_stat(linkTarget)
    kind = stats and stats.type or nil
  end
  if kind == "directory" then
    return {
      folder = relativePath,
      absolutePath = absolutePath,
      linkTarget = linkTarget,
    }
  end
  if kind ~= "file" then
    return nil
  end
  local file = assert(M.makeFile(plugin, relativePath))
  file.absolutePath = absolutePath
  return { file = file, absolutePath = absolutePath }
end

---@param name string
---@return boolean
function M.isIgnoredName(name)
  return vim.startswith(name, ".") or name == DEPENDENCIES_FOLDER
end

local scanFolder = function(plugin, relativeFolder, absoluteFolder)
  local names = {}
  local kindsByName = {}
  for name, kind in vim.fs.dir(absoluteFolder) do
    if not M.isIgnoredName(name) then
      table.insert(names, name)
      kindsByName[name] = kind
    end
  end
  table.sort(names, function(left, right)
    return left > right
  end)

  local entries = {}
  for _, name in ipairs(names) do
    local path = M.normalizePath(relativeFolder .. "/" .. name)
    local absolutePath = vim.fs.joinpath(absoluteFolder, name)
    table.insert(
      entries,
      makeEntry(plugin, path, absolutePath, kindsByName[name])
    )
  end
  return entries
end

local getListings = function(plugin)
  local listings = listingsByWorkspacePath[plugin.workspacePath]
  if not listings then
    listings = {}
    listingsByWorkspacePath[plugin.workspacePath] = listings
  end
  return listings
end

local listFolder = function(plugin, relativeFolder, absoluteFolder)
  local listings = getListings(plugin)
  local stats = uv.fs_stat(absoluteFolder)
  if not stats then
    listings[relativeFolder] = nil
    return {}
  end

  local token = fileContent.makeToken(stats)
  local cached = listings[relativeFolder]
  local isSettled = cached
    and cached.token == token
    and stats.mtime.sec + RACY_WINDOW_SECONDS <= cached.scannedAtSeconds
  if isSettled then
    return cached.entries
  end

  local listing = {
    token = token,
    scannedAtSeconds = os.time(),
    entries = scanFolder(plugin, relativeFolder, absoluteFolder),
  }
  listings[relativeFolder] = listing
  return listing.entries
end

local isLinkedAlready = function(linkTargets, linkTarget)
  for _, known in ipairs(linkTargets) do
    if isInside(known, linkTarget) or isInside(linkTarget, known) then
      return true
    end
  end
  return false
end

local collectFiles
collectFiles = function(plugin, folder, collected)
  local entries = listFolder(plugin, folder.folder, folder.absolutePath)
  for _, entry in ipairs(entries) do
    if entry.file then
      table.insert(collected.files, entry.file)
    elseif not entry.linkTarget then
      collectFiles(plugin, entry, collected)
    elseif not isLinkedAlready(collected.linkTargets, entry.linkTarget) then
      table.insert(collected.linkTargets, entry.linkTarget)
      collectFiles(plugin, entry, collected)
    end
  end
end

local makeRootEntry = function(plugin)
  return { folder = "", absolutePath = plugin.workspacePath }
end

---@param plugin DiscourseGraphPlugin
---@return TFile[]
function M.getFiles(plugin)
  local collected = { files = {}, linkTargets = {} }
  collectFiles(plugin, makeRootEntry(plugin), collected)
  return collected.files
end

local findEntry = function(plugin, path)
  local entry = makeRootEntry(plugin)
  local currentPath = ""
  for name in vim.gsplit(path, "/", { plain = true }) do
    currentPath = currentPath == "" and name or currentPath .. "/" .. name
    local children = entry.folder
        and listFolder(plugin, entry.folder, entry.absolutePath)
      or {}
    entry = nil
    for _, child in ipairs(children) do
      local childPath = child.folder or child.file.path
      if childPath == currentPath then
        entry = child
      end
    end
    if not entry then
      return nil
    end
  end
  return entry
end

---@param plugin DiscourseGraphPlugin
---@param path string
---@return TFile?
function M.getFileByPath(plugin, path)
  local relativePath = M.toWorkspaceRelativePath(plugin, path)
  if not relativePath or relativePath == ROOT_PATH then
    return nil
  end
  local entry = findEntry(plugin, relativePath)
  return entry and entry.file or nil
end

---@param plugin DiscourseGraphPlugin
---@return TFile[]
function M.getMarkdownFiles(plugin)
  local files = {}
  for _, file in ipairs(M.getFiles(plugin)) do
    if file.extension == MARKDOWN_EXTENSION then
      table.insert(files, file)
    end
  end
  return files
end

---@param plugin DiscourseGraphPlugin
---@param path? string
function M.forgetFolderOf(plugin, path)
  if not path then
    listingsByWorkspacePath[plugin.workspacePath] = nil
    return
  end
  local folder = vim.fs.dirname(path)
  getListings(plugin)[folder == "." and "" or folder] = nil
end

---@param target TFile|string
---@return integer?
function M.findBuffer(target)
  local path = toAbsolutePath(target)
  local realPath = toRealPath(path)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(bufnr)
    local isLoadedFile = name ~= ""
      and vim.api.nvim_buf_is_loaded(bufnr)
      and vim.bo[bufnr].buftype == ""
    if isLoadedFile then
      local bufferPath = vim.fs.normalize(name)
      if bufferPath == path or toRealPath(bufferPath) == realPath then
        return bufnr
      end
    end
  end
  return nil
end

local makeOutsideError = function(path)
  return errors.new("invalidArgument", path .. " is outside the workspace")
end

---@param target TFile|string
---@return string?
---@return DgError?
function M.read(target)
  local path = toAbsolutePath(target)
  local bufnr = M.findBuffer(path)
  if bufnr and vim.bo[bufnr].modified then
    return fileContent.readBufferText(bufnr), nil
  end
  local content, err = fileContent.readDisk(path)
  if content == nil and not err then
    return nil, errors.new("fileNotFound", path .. " does not exist")
  end
  return content, err
end

---@param target TFile|string
---@param fn fun(content: string?): string?, DgError?
---@param options? ProcessOptions
---@return WriteResult
function M.process(target, fn, options)
  options = options or {}
  local path = toAbsolutePath(target)
  local bufnr = M.findBuffer(path)
  if bufnr then
    return fileContent.processBuffer(bufnr, path, fn)
  end
  return fileContent.processDisk(path, fn, options)
end

---@param target TFile|string
---@return unknown?
---@return DgError?
function M.readJson(target)
  local content, err = M.read(target)
  if not content then
    return nil, err
  end
  return json.decode(content)
end

---@param plugin DiscourseGraphPlugin
---@param path string
---@return boolean?
---@return DgError?
function M.createFolder(plugin, path)
  local relativePath = M.normalizePath(path)
  if leavesFolder(relativePath) then
    return nil, makeOutsideError(path)
  end
  local folder = vim.fs.joinpath(plugin.workspacePath, relativePath)
  local ok, err = pcall(vim.fn.mkdir, folder, "p", FOLDER_MODE)
  if not ok then
    return nil, errors.new("unreadable", tostring(err))
  end
  return true, nil
end

---@param plugin DiscourseGraphPlugin
---@param path string
---@param data string
---@return TFile?
---@return DgError?
function M.create(plugin, path, data)
  local file = M.makeFile(plugin, path)
  if not file then
    return nil, makeOutsideError(path)
  end
  if M.exists(file) then
    return nil, errors.new("fileExists", "File already exists.")
  end

  local result = fileContent.processDisk(file.absolutePath, function()
    return data
  end, { create = true })
  if result.outcome == "unreadable" then
    return nil, result.error
  end
  fileContent.reloadCleanBuffer(M.findBuffer(file))
  return file, nil
end

---@param target TFile|string
---@param data string
---@return boolean?
---@return DgError?
function M.modify(target, data)
  local path = toAbsolutePath(target)
  local err = fileContent.writeInPlace(path, data)
  if err then
    return nil, err
  end
  local bufnr = M.findBuffer(path)
  if bufnr then
    vim.cmd(string.format("silent! checktime %d", bufnr))
  end
  return true, nil
end

---@param result WriteResult
---@param file TFile
---@return DgError?
function M.getWriteError(result, file)
  if result.outcome == "written" or result.outcome == "unchanged" then
    return nil
  end
  local message = string.format("Could not write %s", file.path)
  return result.error or errors.new("unreadable", message)
end

---@param result WriteResult
---@param file TFile
function M.assertWritten(result, file)
  local err = M.getWriteError(result, file)
  errors.raiseIf(err)
end

---@param target TFile|string
---@param data string
---@return WriteResult
function M.append(target, data)
  return M.process(target, function(content)
    return content .. data
  end)
end

local isSameEntry = function(left, right)
  local leftStats = uv.fs_stat(left.absolutePath)
  local rightStats = uv.fs_stat(right.absolutePath)
  return left.path:lower() == right.path:lower()
    and leftStats ~= nil
    and rightStats ~= nil
    and leftStats.ino == rightStats.ino
    and leftStats.dev == rightStats.dev
end

local renameCase = function(file, renamed)
  local bufnr = M.findBuffer(file)
  local ok, err = uv.fs_rename(file.absolutePath, renamed.absolutePath)
  if ok and bufnr then
    vim.api.nvim_buf_set_name(bufnr, renamed.absolutePath)
    vim.api.nvim_buf_call(bufnr, function()
      vim.cmd(vim.bo[bufnr].modified and "silent write!" or "silent edit!")
    end)
  end
  return ok, err
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@param newPath string
---@return TFile?
---@return DgError?
function M.rename(plugin, file, newPath)
  local renamed = M.makeFile(plugin, newPath)
  if not renamed then
    return nil, makeOutsideError(newPath)
  end
  if renamed.path == file.path then
    return file, nil
  end
  if isSameEntry(file, renamed) then
    local ok, renameError = renameCase(file, renamed)
    if not ok then
      return nil, errors.new("unreadable", renameError)
    end
    return renamed, nil
  end
  if M.exists(renamed) then
    return nil, errors.new("fileExists", "Destination file already exists!")
  end
  vim.lsp.util.rename(file.absolutePath, renamed.absolutePath)
  if not M.exists(renamed) then
    return nil, errors.new("unreadable", "Could not rename " .. file.path)
  end
  return renamed, nil
end

---@param target TFile|string
---@return boolean?
---@return DgError?
function M.delete(target)
  local ok, err = uv.fs_unlink(toAbsolutePath(target))
  if not ok then
    return nil, errors.new("unreadable", err)
  end
  return true, nil
end

---@param path string
---@return string
function M.getParentPath(path)
  return path:match("^(.*)/[^/]*$") or ""
end

return M
