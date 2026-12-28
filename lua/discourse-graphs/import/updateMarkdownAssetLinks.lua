local importFolderMetadata =
  require("discourse-graphs.import.importFolderMetadata")
local internalLinkParsing = require("discourse-graphs.lib.internalLinkParsing")
local jsString = require("discourse-graphs.lib.jsString")
local metadataCache = require("discourse-graphs.host.metadataCache")
local values = require("discourse-graphs.lib.values")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local MARKDOWN_SUFFIX = ".md"
local WIKI_LINK_PATTERN = "%[%[([^%]]+)%]%]"
local MARKDOWN_LINK_PATTERN = "(!?)%[([^%]]*)%]%(([^)]+)%)"
local MARKDOWN_IMAGE_PATTERN = "!%[([^%]]*)%]%(([^)]+)%)"

local splitPath = function(path)
  return vim.tbl_filter(function(part)
    return part ~= ""
  end, vim.split(path, "/", { plain = true }))
end

---@param path string
---@return string
function M.normalizePathForLookup(path)
  local withoutDotSlash = path:gsub("^%./", "")
  return jsString.trim((withoutDotSlash:gsub("/+", "/")))
end

local resolvePathRelativeToBase = function(baseDir, relativePath)
  local result = splitPath(baseDir)
  local collapsed = jsString.trim((relativePath:gsub("/+", "/")))
  for _, part in ipairs(vim.split(collapsed, "/", { plain = true })) do
    if part == ".." then
      table.remove(result)
    elseif part ~= "." and part ~= "" then
      table.insert(result, part)
    end
  end
  return table.concat(result, "/")
end

local encodeSegments = function(path)
  local segments = vim.split(path, "/", { plain = true })
  return table.concat(
    vim.tbl_map(internalLinkParsing.encodeURIComponent, segments),
    "/"
  )
end

local encodePathForMarkdownLink = function(linkPath)
  local hashIndex = linkPath:find("#", 1, true)
  if not hashIndex then
    return encodeSegments(linkPath)
  end
  return encodeSegments(linkPath:sub(1, hashIndex - 1))
    .. linkPath:sub(hashIndex)
end

local isExternalUrl = function(path)
  return vim.startswith(path, "http://") or vim.startswith(path, "https://")
end

local splitFragment = function(linkPath)
  local hashIndex = linkPath:find("#", 1, true)
  if not hashIndex then
    return linkPath, ""
  end
  return linkPath:sub(1, hashIndex - 1), linkPath:sub(hashIndex)
end

local makeNote = function(params)
  local path = params.targetFile.path
  local pathParts = vim.split(path, "/", { plain = true })
  local isImported = pathParts[1] == importFolderMetadata.IMPORT_ROOT
    and #pathParts >= 2
  local newPaths = {}
  for _, newPath in pairs(params.oldPathToNewPath) do
    newPaths[newPath] = true
  end
  return {
    plugin = params.plugin,
    path = path,
    folder = workspace.getParentPath(path),
    importFolder = isImported and table.concat(pathParts, "/", 1, 2) or nil,
    originalPath = params.originalNodePath,
    oldPathToNewPath = params.oldPathToNewPath,
    newPaths = newPaths,
  }
end

local findLinkedFile = function(note, linkPath)
  return metadataCache.getFirstLinkpathDest(note.plugin, linkPath, note.path)
end

local toPathFromOriginalNote = function(note, linkPath)
  if not note.originalPath then
    return nil
  end
  local originalFolder = workspace.getParentPath(note.originalPath)
  return M.normalizePathForLookup(
    resolvePathRelativeToBase(originalFolder, linkPath)
  )
end

local toPathInSourceSpace = function(note, linkPath)
  local resolved = resolvePathRelativeToBase(note.folder, linkPath)
  local segments = vim.split(resolved, "/", { plain = true })
  if segments[1] == importFolderMetadata.IMPORT_ROOT and #segments > 2 then
    return table.concat(segments, "/", 3)
  end
  return resolved
end

local getRelativeLinkPath = function(note, assetPath)
  local noteParts, targetParts = splitPath(note.folder), splitPath(assetPath)
  local shared = 0
  while
    shared < #noteParts
    and shared < #targetParts
    and noteParts[shared + 1] == targetParts[shared + 1]
  do
    shared = shared + 1
  end
  local segments = {}
  for _ = 1, #noteParts - shared do
    table.insert(segments, "..")
  end
  vim.list_extend(segments, targetParts, shared + 1)
  return table.concat(segments, "/")
end

local getNewPathForLink = function(note, linkPath)
  local newPaths = note.oldPathToNewPath
  local fromOriginal = toPathFromOriginalNote(note, linkPath)
  return newPaths[M.normalizePathForLookup(toPathInSourceSpace(note, linkPath))]
    or newPaths[M.normalizePathForLookup(linkPath)]
    or (fromOriginal and newPaths[fromOriginal])
    or nil
end

local findImportedAssetFile = function(note, linkPath)
  local linkedFile = findLinkedFile(note, linkPath)
  if not linkedFile then
    return nil
  end
  if note.newPaths[linkedFile.path] then
    return linkedFile
  end
  if not linkedFile.path:find("/assets/", 1, true) then
    return nil
  end
  for newPath in pairs(note.newPaths) do
    local newFile = findLinkedFile(note, newPath)
    if newFile and newFile.path == linkedFile.path then
      return linkedFile
    end
  end
  return nil
end

local toDeadLinkPath = function(note, path)
  local isWorkspaceRelative = path:find("/", 1, true)
    and not vim.startswith(path, ".")
    and not vim.startswith(path, "/")
  local sourcePath = not isWorkspaceRelative
      and toPathFromOriginalNote(note, path)
    or M.normalizePathForLookup(path)
  return string.format("%s/%s", note.importFolder, sourcePath)
end

local resolveFilePath = function(note, path)
  local importedAssetFile = findImportedAssetFile(note, path)
  local newPath = importedAssetFile and importedAssetFile.path
    or getNewPathForLink(note, path)
  if newPath then
    return getRelativeLinkPath(note, newPath)
  end
  if not note.importFolder then
    return path
  end
  local linkedFile = findLinkedFile(note, path)
  if not linkedFile then
    return note.originalPath and toDeadLinkPath(note, path) or path
  end
  if vim.startswith(linkedFile.path, note.importFolder .. "/") then
    return getRelativeLinkPath(note, linkedFile.path)
  end
  return path
end

local processLink = function(note, linkPath)
  if isExternalUrl(linkPath) then
    return linkPath
  end
  local filePath, fragment = splitFragment(linkPath)
  return resolveFilePath(note, filePath) .. fragment
end

local updateWikiLinks = function(content, note)
  return (
    content:gsub(WIKI_LINK_PATTERN, function(linkContent)
      local parts = vim.tbl_map(
        jsString.trim,
        vim.split(linkContent, "|", { plain = true })
      )
      local linkPath, alias = parts[1], parts[2]
      if linkPath == "" then
        return nil
      end
      local processedPath = processLink(note, linkPath)
      local pathBeforeHash, pathAfterHash = splitFragment(processedPath)
      local hasGainedSuffix = vim.endswith(pathBeforeHash, MARKDOWN_SUFFIX)
        and not vim.endswith(linkPath, MARKDOWN_SUFFIX)
      if hasGainedSuffix then
        processedPath = pathBeforeHash:sub(1, -#MARKDOWN_SUFFIX - 1)
          .. pathAfterHash
      end
      return string.format(
        "[[%s|%s]]",
        processedPath,
        values.toNonEmptyString(alias) or linkPath
      )
    end)
  )
end

local updateMarkdownLinks = function(content, note)
  return (
    content:gsub(
      MARKDOWN_LINK_PATTERN,
      function(imagePrefix, linkText, rawLinkPath)
        if imagePrefix ~= "" then
          return nil
        end
        local mappedFromUrl = getNewPathForLink(note, rawLinkPath)
        if mappedFromUrl then
          return string.format(
            "[%s](%s)",
            linkText,
            encodePathForMarkdownLink(getRelativeLinkPath(note, mappedFromUrl))
          )
        end
        local segments = vim.split(rawLinkPath, "/", { plain = true })
        local linkPath = table.concat(
          vim.tbl_map(internalLinkParsing.decodeURIComponent, segments),
          "/"
        )
        if isExternalUrl(linkPath) then
          return nil
        end
        return string.format(
          "[%s](%s)",
          linkText,
          encodePathForMarkdownLink(processLink(note, linkPath))
        )
      end
    )
  )
end

local updateImageLinks = function(content, note)
  return (
    content:gsub(MARKDOWN_IMAGE_PATTERN, function(alt, linkPath)
      local cleanPath = jsString.trim((linkPath:gsub('%s+"[^"]*"$', "")))
      local importedAssetFile = not isExternalUrl(cleanPath)
          and findImportedAssetFile(note, cleanPath)
        or nil
      local newPath = importedAssetFile and importedAssetFile.path
        or getNewPathForLink(note, cleanPath)
      if not newPath then
        return nil
      end
      return string.format(
        "![%s](%s)",
        alt,
        encodePathForMarkdownLink(getRelativeLinkPath(note, newPath))
      )
    end)
  )
end

---@param params { plugin: DiscourseGraphPlugin, content: string, oldPathToNewPath: table<string, string>, targetFile: TFile, originalNodePath?: string }
---@return string
function M.updateMarkdownAssetLinks(params)
  local note = makeNote(params)
  local withWikiLinks = updateWikiLinks(params.content, note)
  local withMarkdownLinks = updateMarkdownLinks(withWikiLinks, note)
  return updateImageLinks(withMarkdownLinks, note)
end

return M
