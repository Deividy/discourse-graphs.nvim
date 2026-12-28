local assetLinks = require("discourse-graphs.import.updateMarkdownAssetLinks")
local async = require("discourse-graphs.lib.async")
local console = require("discourse-graphs.lib.console")
local date = require("discourse-graphs.lib.date")
local errors = require("discourse-graphs.lib.errors")
local fileUtils = require("discourse-graphs.host.file")
local frontmatterUtils = require("discourse-graphs.host.frontmatter")
local http = require("discourse-graphs.lib.http")
local importFolderMetadata =
  require("discourse-graphs.import.importFolderMetadata")
local json = require("discourse-graphs.lib.json")
local sha256 = require("discourse-graphs.lib.sha256").sha256
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local ASSETS_BUCKET_NAME = "assets"
local FOLDER_OCCUPANT = "folder"
local HASH_SUFFIX_LENGTH = 8
local CONTENT_HASH_LENGTH = 64

local toOptionalEpochMs = function(databaseTimestamp)
  if not databaseTimestamp then
    return 0
  end
  return date.toEpochMs(databaseTimestamp) or 0
end

local isContentHash = function(value)
  return type(value) == "string"
    and #value == CONTENT_HASH_LENGTH
    and value:match("^%x+$") ~= nil
end

local fetchFileReferences = function(params)
  local err, rows =
    async.call(http.select, params.client, "my_file_references", {
      select = "filepath, filehash, source_path, created, last_modified",
      space_id = "eq." .. params.spaceId,
      source_local_id = "eq." .. params.nodeInstanceId,
    })
  if err then
    console.error("Error fetching file references:", err)
    return {}
  end
  local validRows = vim.tbl_filter(function(row)
    return isContentHash(row.filehash)
  end, rows or {})
  return vim.tbl_map(function(row)
    return {
      filepath = row.filepath,
      filehash = row.filehash,
      sourcePath = row.source_path,
      created = toOptionalEpochMs(row.created),
      last_modified = toOptionalEpochMs(row.last_modified),
    }
  end, validRows)
end

local downloadFileFromStorage = function(client, filehash)
  local err, content = async.call(
    http.download,
    client,
    { bucket = ASSETS_BUCKET_NAME, path = filehash }
  )
  if err then
    console.error(
      string.format("Exception downloading file %s:", filehash),
      err
    )
    return nil
  end
  if sha256(content) ~= filehash:lower() then
    console.error(string.format("File %s does not match its hash", filehash))
    return nil
  end
  return content
end

---@param assetPath string
---@param filehash string
---@param suffixLength? integer
---@return string
function M.disambiguateAssetPath(assetPath, filehash, suffixLength)
  local suffix = "-" .. filehash:sub(1, suffixLength or HASH_SUFFIX_LENGTH)
  local dir, name = assetPath:match("^(.*/)([^/]*)$")
  if not dir then
    dir, name = "", assetPath
  end
  local stem, extension = name:match("^(.+)(%.[^.]*)$")
  if not stem then
    return dir .. name .. suffix
  end
  return dir .. stem .. suffix .. extension
end

local toAbsolutePath = function(plugin, path)
  return vim.fs.joinpath(plugin.workspacePath, path)
end

local occupantHash = function(plugin, path, claimedPaths)
  if claimedPaths[path] ~= nil then
    return claimedPaths[path]
  end
  local stats = vim.uv.fs_stat(toAbsolutePath(plugin, path))
  if not stats then
    return nil
  end
  if stats.type ~= "file" then
    return FOLDER_OCCUPANT
  end
  return sha256(fileUtils.readBinary(toAbsolutePath(plugin, path)) or "")
end

local resolveAssetTargetPath = function(params)
  local filehash = params.filehash
  local candidates = {
    params.candidatePath,
    M.disambiguateAssetPath(params.candidatePath, filehash),
    M.disambiguateAssetPath(params.candidatePath, filehash, #filehash),
  }
  for _, candidate in ipairs(candidates) do
    local hash = occupantHash(params.plugin, candidate, params.claimedPaths)
    if hash == nil or hash == filehash then
      return candidate
    end
  end
  errors.raise(
    "fileExists",
    string.format(
      "No free path for asset %s: %s holds different content",
      params.candidatePath,
      candidates[#candidates]
    )
  )
end

local getAssetPathRelativeToNote = function(assetFilePath, originalNodePath)
  local noteDir = workspace.getParentPath(originalNodePath)
  local isUnderNote = noteDir ~= ""
    and vim.startswith(assetFilePath, noteDir .. "/")
  if not isUnderNote then
    return assetFilePath
  end
  return assetFilePath:sub(#noteDir + 2)
end

local toImportedAssets = function(frontmatter)
  local importedAssets = frontmatter.importedAssets
  if json.isObject(importedAssets) then
    return json.copy(importedAssets)
  end
  return json.object({})
end

local recordImportedAsset = function(params)
  local file = params.targetMarkdownFile
  errors.raiseIf(frontmatterUtils.processFrontMatter(file, function(fm)
    local assets = toImportedAssets(fm)
    assets[params.filehash] = params.targetPath
    fm.importedAssets = assets
  end).error)
  fileUtils.setFileTimes(file.absolutePath, params.stat)
end

local isFile = function(plugin, path)
  local stats = vim.uv.fs_stat(toAbsolutePath(plugin, path))
  return stats ~= nil and stats.type == "file"
end

local isCurrentCopy = function(plugin, targetPath, fileRef)
  if not isFile(plugin, targetPath) then
    return false
  end
  local localMtimeMs = workspace.stat(toAbsolutePath(plugin, targetPath)).mtime
  local refLastModifiedMs = fileRef.last_modified or 0
  return refLastModifiedMs <= 0 or localMtimeMs == refLastModifiedMs
end

local writeAsset = function(plugin, targetPath, fileContent, fileRef)
  local absolutePath = toAbsolutePath(plugin, targetPath)
  local _, writeError = workspace.modify(absolutePath, fileContent)
  errors.raiseIf(writeError)
  fileUtils.setFileTimes(
    absolutePath,
    { ctime = fileRef.created, mtime = fileRef.last_modified }
  )
end

local findExistingAsset = function(state, filehash)
  local path = state.importedAssets[filehash]
  local isInImportFolder = type(path) == "string"
    and vim.startswith(path, state.importBasePath .. "/")
  if isInImportFolder and workspace.getFileByPath(state.plugin, path) then
    return path
  end
  return nil
end

local isLocallyNewer = function(plugin, path, fileRef)
  local refLastModifiedMs = fileRef.last_modified or 0
  return refLastModifiedMs > 0
    and workspace.stat(toAbsolutePath(plugin, path)).mtime > refLastModifiedMs
end

local chooseAssetPath = function(state, fileRef)
  local localPath = fileRef.sourcePath or fileRef.filepath
  local pathForImport = state.originalNodePath
      and getAssetPathRelativeToNote(localPath, state.originalNodePath)
    or localPath
  local assetPath = importFolderMetadata.sanitizePathForImport(pathForImport)
  if assetPath == "" then
    assetPath = "asset-" .. fileRef.filehash:sub(1, HASH_SUFFIX_LENGTH)
  end
  return resolveAssetTargetPath({
    plugin = state.plugin,
    candidatePath = state.importBasePath .. "/" .. assetPath,
    filehash = fileRef.filehash,
    claimedPaths = state.claimedPaths,
  })
end

local importAsset = function(state, fileRef)
  local plugin, filehash = state.plugin, fileRef.filehash
  local existingPath = findExistingAsset(state, filehash)
  local isReused = existingPath
    and not isLocallyNewer(plugin, existingPath, fileRef)
  local targetPath = existingPath or chooseAssetPath(state, fileRef)
  state.claimedPaths[targetPath] = filehash
  state.claimedTargetPath = targetPath
  state.setPathMapping(fileRef.filepath, targetPath)
  if isReused then
    return
  end

  local _, folderError =
    workspace.createFolder(plugin, workspace.getParentPath(targetPath))
  errors.raiseIf(folderError)
  if not isCurrentCopy(plugin, targetPath, fileRef) then
    local fileContent = downloadFileFromStorage(state.client, filehash)
    if not fileContent then
      state.unsetPathMapping(fileRef.filepath)
      state.claimedPaths[targetPath] = nil
      table.insert(
        state.errors,
        "Failed to download file: " .. fileRef.filepath
      )
      return
    end
    writeAsset(plugin, targetPath, fileContent, fileRef)
  end
  recordImportedAsset({
    targetMarkdownFile = state.targetMarkdownFile,
    filehash = filehash,
    targetPath = targetPath,
    stat = state.stat,
  })
end

local reportFailedAsset = function(state, fileRef, err)
  state.unsetPathMapping(fileRef.filepath)
  if state.claimedTargetPath ~= nil then
    state.claimedPaths[state.claimedTargetPath] = nil
  end
  local errorMessage = string.format(
    "Error importing asset %s: Error: %s",
    fileRef.filepath,
    errors.message(err)
  )
  table.insert(state.errors, errorMessage)
  console.error(errorMessage, err)
end

---@param params { plugin: DiscourseGraphPlugin, client: DGSupabaseClient, spaceId: integer, nodeInstanceId: string, importBasePath: string, targetMarkdownFile: TFile, originalNodePath?: string }
---@return { success: boolean, pathMapping: table<string, string>, errors: string[] }
function M.importAssetsForNode(params)
  local pathMapping = {}
  local state = {
    plugin = params.plugin,
    client = params.client,
    importBasePath = params.importBasePath,
    targetMarkdownFile = params.targetMarkdownFile,
    originalNodePath = params.originalNodePath,
    stat = workspace.stat(params.targetMarkdownFile) or {},
    errors = {},
    claimedPaths = {},
  }
  state.setPathMapping = function(oldPath, newPath)
    pathMapping[oldPath] = newPath
    pathMapping[assetLinks.normalizePathForLookup(oldPath)] = newPath
  end
  state.unsetPathMapping = function(oldPath)
    pathMapping[oldPath] = nil
    pathMapping[assetLinks.normalizePathForLookup(oldPath)] = nil
  end

  local fileReferences = fetchFileReferences(params)
  if #fileReferences == 0 then
    return { success = true, pathMapping = pathMapping, errors = {} }
  end

  state.importedAssets =
    toImportedAssets(frontmatterUtils.getProperties(params.targetMarkdownFile))
  for _, hash in ipairs(json.keys(state.importedAssets)) do
    state.claimedPaths[state.importedAssets[hash]] = hash
  end

  for _, fileRef in ipairs(fileReferences) do
    state.claimedTargetPath = nil
    local err = async.catch(function()
      importAsset(state, fileRef)
    end)
    if err then
      reportFailedAsset(state, fileRef, err)
    end
  end

  return {
    success = #state.errors == 0 or next(pathMapping) ~= nil,
    pathMapping = pathMapping,
    errors = state.errors,
  }
end

return M
