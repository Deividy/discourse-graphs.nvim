local errors = require("discourse-graphs.lib.errors")
local json = require("discourse-graphs.lib.json")
local jsString = require("discourse-graphs.lib.jsString")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

M.DG_METADATA_FILE = ".dg.metadata"
M.IMPORT_ROOT = "import"

local SHORT_ID_LENGTH = 6
local SHORT_ID_ALPHABET = "0123456789abcdefghijklmnopqrstuvwxyz"
local INVALID_FILE_NAME_CHARS = '[<>:"/\\|?*]'
local METADATA_KEYS = { "spaceUri", "spaceName" }

---@param fileName string
---@return string
function M.sanitizeFileName(fileName)
  local withoutInvalidChars = fileName:gsub(INVALID_FILE_NAME_CHARS, "")
  return jsString.trim(jsString.collapseWhitespace(withoutInvalidChars))
end

---@param name string
---@return string
function M.sanitizeFolderName(name)
  local visibleName = M.sanitizeFileName(name):gsub("^[.%s]+", "")
  return visibleName
end

---@param path string
---@return string
function M.sanitizePathForImport(path)
  local segments = {}
  for _, rawSegment in ipairs(vim.split(path, "/", { plain = true })) do
    local segment = M.sanitizeFolderName(rawSegment)
    if M.sanitizeFileName(rawSegment) == ".." then
      table.remove(segments)
    elseif segment ~= "" then
      table.insert(segments, segment)
    end
  end
  return table.concat(segments, "/")
end

local generateShortId = function()
  local bytes = { vim.uv.random(SHORT_ID_LENGTH):byte(1, SHORT_ID_LENGTH) }
  return table.concat(vim.tbl_map(function(byte)
    local index = byte % #SHORT_ID_ALPHABET + 1
    return SHORT_ID_ALPHABET:sub(index, index)
  end, bytes))
end

local toAbsolutePath = function(plugin, path)
  return vim.fs.joinpath(plugin.workspacePath, path)
end

local toMetadataPath = function(plugin, folderPath)
  return toAbsolutePath(plugin, folderPath .. "/" .. M.DG_METADATA_FILE)
end

local listImportFolders = function(plugin)
  local root = toAbsolutePath(plugin, M.IMPORT_ROOT)
  if not workspace.exists(root) then
    return {}
  end
  local folders = {}
  for name, kind in vim.fs.dir(root) do
    if kind == "directory" then
      table.insert(folders, M.IMPORT_ROOT .. "/" .. name)
    end
  end
  table.sort(folders)
  return folders
end

local readImportFolderMetadata = function(plugin, folderPath)
  local metadataPath = toMetadataPath(plugin, folderPath)
  if not workspace.exists(metadataPath) then
    return nil
  end
  local parsed = workspace.readJson(metadataPath)
  if json.isObject(parsed) and type(parsed.spaceUri) == "string" then
    return parsed
  end
  return nil
end

local writeImportFolderMetadata = function(params)
  local metadataPath = toMetadataPath(params.plugin, params.folderPath)
  local _, err = workspace.modify(metadataPath, json.encode(params.metadata, 2))
  errors.raiseIf(err)
end

local resolveMetadataDuplicate = function(params)
  local existingMetadataPath =
    toMetadataPath(params.plugin, params.existingFolderPath)
  local newMetadataPath = toMetadataPath(params.plugin, params.newFolderPath)
  local existingStat = workspace.stat(existingMetadataPath)
  local newStat = workspace.stat(newMetadataPath)

  local newIsNewer = existingStat
    and newStat
    and existingStat.mtime < newStat.mtime
  if newIsNewer then
    workspace.delete(existingMetadataPath)
    return params.newFolderPath
  end

  workspace.delete(newMetadataPath)
  return params.existingFolderPath
end

local buildSpaceUriToFolderMap = function(plugin)
  local map = {}
  for _, folderPath in ipairs(listImportFolders(plugin)) do
    local metadata = readImportFolderMetadata(plugin, folderPath)
    if metadata and map[metadata.spaceUri] then
      map[metadata.spaceUri] = resolveMetadataDuplicate({
        plugin = plugin,
        existingFolderPath = map[metadata.spaceUri],
        newFolderPath = folderPath,
      })
    elseif metadata then
      map[metadata.spaceUri] = folderPath
    end
  end
  return map
end

local findUnclaimedFolder = function(plugin, sanitized)
  for _, folderPath in ipairs(listImportFolders(plugin)) do
    local isUnclaimed = vim.fs.basename(folderPath) == sanitized
      and not readImportFolderMetadata(plugin, folderPath)
    if isUnclaimed then
      return folderPath
    end
  end
  return nil
end

---@param params { plugin: DiscourseGraphPlugin, spaceUri: string, spaceName: string }
---@return string
function M.resolveFolderForSpaceUri(params)
  local plugin, spaceUri, spaceName =
    params.plugin, params.spaceUri, params.spaceName
  local knownFolderPath = buildSpaceUriToFolderMap(plugin)[spaceUri]

  if knownFolderPath then
    local existingMetadata = readImportFolderMetadata(plugin, knownFolderPath)
    if existingMetadata and existingMetadata.spaceName ~= spaceName then
      existingMetadata.spaceName = spaceName
      writeImportFolderMetadata({
        plugin = plugin,
        folderPath = knownFolderPath,
        metadata = existingMetadata,
      })
    end
    return knownFolderPath
  end

  local sanitized = M.sanitizeFolderName(spaceName)
  local metadata =
    json.object({ spaceUri = spaceUri, spaceName = spaceName }, METADATA_KEYS)
  local unclaimedFolderPath = findUnclaimedFolder(plugin, sanitized)
  if unclaimedFolderPath then
    writeImportFolderMetadata({
      plugin = plugin,
      folderPath = unclaimedFolderPath,
      metadata = metadata,
    })
    return unclaimedFolderPath
  end

  local newPath = M.IMPORT_ROOT .. "/" .. sanitized
  if workspace.exists(toAbsolutePath(plugin, newPath)) then
    newPath = string.format("%s-%s", newPath, generateShortId())
  end
  local _, err = workspace.createFolder(plugin, newPath)
  errors.raiseIf(err)
  writeImportFolderMetadata({
    plugin = plugin,
    folderPath = newPath,
    metadata = metadata,
  })
  return newPath
end

return M
