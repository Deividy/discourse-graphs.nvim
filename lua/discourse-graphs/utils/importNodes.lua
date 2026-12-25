local async = require("discourse-graphs.utils.async")
local console = require("discourse-graphs.utils.console")
local crossAppConverters = require("discourse-graphs.utils.crossAppConverters")
local date = require("discourse-graphs.utils.date")
local errors = require("discourse-graphs.utils.errors")
local files = require("discourse-graphs.utils.files")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local http = require("discourse-graphs.utils.http")
local importFolderMetadata =
  require("discourse-graphs.utils.importFolderMetadata")
local importRelations = require("discourse-graphs.utils.importRelations")
local importedNodeContent =
  require("discourse-graphs.utils.importedNodeContent")
local internalLinkParsing =
  require("discourse-graphs.utils.internalLinkParsing")
local json = require("discourse-graphs.utils.json")
local jsString = require("discourse-graphs.utils.jsString")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local notice = require("discourse-graphs.utils.notice").notice
local pluginModule = require("discourse-graphs.plugin")
local rid = require("discourse-graphs.utils.rid")
local schemaMatching = require("discourse-graphs.utils.schemaMatching")
local spaceFromRid = require("discourse-graphs.utils.spaceFromRid")
local supabaseContext = require("discourse-graphs.utils.supabaseContext")
local typeUtils = require("discourse-graphs.utils.typeUtils")
local validateNodeType = require("discourse-graphs.utils.validateNodeType")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local FEATURE = "Import nodes from another space"
local ASSETS_BUCKET_NAME = "assets"
local FOLDER_OCCUPANT = "folder"
local HASH_SUFFIX_LENGTH = 8
local CONTENT_HASH_LENGTH = 64
local MAX_TEMPLATE_FILE_NAME_BYTES = 200
local TEMPLATE_CREATED_NOTICE_MS = 4000
local TEMPLATE_SKIPPED_NOTICE_MS = 6000
local MS_PER_SECOND = 1000
local MARKDOWN_SUFFIX = ".md"
local WIKI_LINK_PATTERN = "%[%[([^%]]+)%]%]"
local MARKDOWN_LINK_PATTERN = "(!?)%[([^%]]*)%]%(([^)]+)%)"
local MARKDOWN_IMAGE_PATTERN = "!%[([^%]]*)%]%(([^)]+)%)"
local UTF8_CHARACTER_PATTERN = "[%z\1-\127\194-\244][\128-\191]*"
local HALF_MS = 0.5
local URI_UNRESERVED_PATTERN = "[^%w%-_%.!~%*'%(%)]"
local UNRESOLVABLE_TEMPLATE_REASONS = {
  ["Templates folder path is not configured"] = true,
}
local NODE_TYPE_KEYS = {
  "id",
  "name",
  "format",
  "color",
  "tag",
  "template",
  "keyImage",
  "created",
  "modified",
  "authorId",
  "importedFromRid",
}

---@class SpaceInfo
---@field name string
---@field url string
---@field platform string

---@class NodeInstanceImportInfo
---@field conceptId? integer
---@field schema? { nodeTypeId: string, name: string }
---@field coreTitle? string
---@field sourceDocumentId? integer

---@class ImportSelectedNodesOptions
---@field plugin DiscourseGraphPlugin
---@field selectedNodes ImportableNode[]
---@field onProgress? fun(current: integer, total: integer)
---@field precomputedData? { nodeKeys: table<string, boolean>, keyToRid: table<string, string>, keyToRelationEndpointId: table<string, string>, relationInstances: RemoteRelationInstance[] }

local importNodes

local raise = function(code, message, cause)
  error(errors.new(code, message, cause), 0)
end

local raiseIfError = function(err)
  if err then
    error(err, 0)
  end
end

local needValue = function(err, value, message)
  raiseIfError(err)
  if not value then
    raise("network", message)
  end
  return value
end

local needWritten = function(result)
  raiseIfError(result.error)
  return result
end

local saveSettings = function(plugin, fn)
  local result = pluginModule.saveSettings(plugin, fn)
  if result.error then
    error(result.error, 0)
  end
end

local isFalsy = function(value)
  return not value or value == vim.NIL or value == "" or value == 0
end

local toNonEmptyString = function(value)
  if type(value) == "string" and value ~= "" then
    return value
  end
  return nil
end

local toUniqueList = function(values)
  local unique = {}
  local isListed = {}
  for _, value in ipairs(values) do
    if not isListed[value] then
      isListed[value] = true
      table.insert(unique, value)
    end
  end
  return unique
end

local find = function(items, predicate)
  for _, item in ipairs(items) do
    if predicate(item) then
      return item
    end
  end
  return nil
end

local newQueryEngine = function(plugin)
  return lazyRequire.need("services.QueryEngine", FEATURE).new(plugin)
end

local readFrontmatter = function(file)
  return frontmatterUtils.getFrontmatter(file) or {}
end

local readParsedFrontmatter = function(file)
  local content = workspace.read(file) or ""
  return frontmatterUtils.parseFrontmatter(content).frontmatter
end

local toFolderPath = function(path)
  return path:match("^(.*)/[^/]*$") or ""
end

local splitPath = function(path)
  return vim.tbl_filter(function(part)
    return part ~= ""
  end, vim.split(path, "/", { plain = true }))
end

local setFileTimes = function(absolutePath, stat)
  for _, time in ipairs({ stat.ctime or 0, stat.mtime or 0 }) do
    if time > 0 then
      local seconds = (time + HALF_MS) / MS_PER_SECOND
      vim.uv.fs_utime(absolutePath, seconds, seconds)
    end
  end
end

local toOptionalEpochMs = function(databaseTimestamp)
  if not databaseTimestamp then
    return 0
  end
  return crossAppConverters.toEpochMs(databaseTimestamp) or 0
end

local fetchNodeContentForImport = function(params)
  local err, rows = async.call(http.select, params.client, "my_contents", {
    select = "text, created, last_modified, variant, metadata, author_id",
    source_local_id = "eq." .. params.nodeInstanceId,
    space_id = "eq." .. params.spaceId,
    variant = http.inList({ "direct", "full" }),
  })
  if err then
    console.error("Error fetching node content for import:", err)
    return nil
  end
  return importedNodeContent.resolveImportedNodeContent(rows or {})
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
  if files.sha256(content) ~= filehash:lower() then
    console.error(string.format("File %s does not match its hash", filehash))
    return nil
  end
  return content
end

local normalizePathForLookup = function(path)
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

local encodeURIComponent = function(segment)
  return (
    segment:gsub(URI_UNRESERVED_PATTERN, function(character)
      return string.format("%%%02X", character:byte())
    end)
  )
end

local encodeSegments = function(path)
  local segments = vim.split(path, "/", { plain = true })
  return table.concat(vim.tbl_map(encodeURIComponent, segments), "/")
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

local makeLinkResolver = function(params)
  local targetFile, originalNodePath =
    params.targetFile, params.originalNodePath
  local oldPathToNewPath = params.oldPathToNewPath
  local metadataCache = lazyRequire.need("utils.metadataCache", FEATURE)
  local noteDir = toFolderPath(targetFile.path)
  local noteParts = splitPath(noteDir)
  local pathParts = vim.split(targetFile.path, "/", { plain = true })
  local importFolder = pathParts[1] == importFolderMetadata.IMPORT_ROOT
      and #pathParts >= 2
      and table.concat(pathParts, "/", 1, 2)
    or nil

  local newPaths = {}
  for _, newPath in pairs(oldPathToNewPath) do
    newPaths[newPath] = true
  end

  local resolver = {}

  local getFirstLinkpathDest = function(linkPath)
    return metadataCache.getFirstLinkpathDest(
      params.plugin,
      linkPath,
      targetFile.path
    )
  end

  local getCanonicalFromOriginalNote = function(linkPath)
    if not originalNodePath then
      return nil
    end
    return normalizePathForLookup(
      resolvePathRelativeToBase(toFolderPath(originalNodePath), linkPath)
    )
  end

  local getLinkCanonicalForMatch = function(linkPath)
    local resolved = resolvePathRelativeToBase(noteDir, linkPath)
    local segments = vim.split(resolved, "/", { plain = true })
    if vim.startswith(resolved, "import/") and #segments > 2 then
      return table.concat(segments, "/", 3)
    end
    return resolved
  end

  function resolver.getRelativeLinkPath(assetPath)
    local targetParts = splitPath(assetPath)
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

  function resolver.getNewPathForLink(linkPath)
    local canonical = normalizePathForLookup(getLinkCanonicalForMatch(linkPath))
    local fromOriginal = getCanonicalFromOriginalNote(linkPath)
    return oldPathToNewPath[canonical]
      or oldPathToNewPath[normalizePathForLookup(linkPath)]
      or (fromOriginal and oldPathToNewPath[fromOriginal])
      or nil
  end

  function resolver.findImportedAssetFile(linkPath)
    local resolvedFile = getFirstLinkpathDest(linkPath)
    if not resolvedFile then
      return nil
    end
    if newPaths[resolvedFile.path] then
      return resolvedFile
    end
    if not resolvedFile.path:find("/assets/", 1, true) then
      return nil
    end
    for newPath in pairs(newPaths) do
      local newFile = getFirstLinkpathDest(newPath)
      if newFile and newFile.path == resolvedFile.path then
        return resolvedFile
      end
    end
    return nil
  end

  local toDeadLinkPath = function(path)
    local isWorkspaceRelative = path:find("/", 1, true)
      and not vim.startswith(path, ".")
      and not vim.startswith(path, "/")
    local canonicalSourcePath = isWorkspaceRelative
        and normalizePathForLookup(path)
      or getCanonicalFromOriginalNote(path)
      or normalizePathForLookup(path)
    return string.format("%s/%s", importFolder, canonicalSourcePath)
  end

  local resolveFilePath = function(path)
    local importedAssetFile = resolver.findImportedAssetFile(path)
    if importedAssetFile then
      return resolver.getRelativeLinkPath(importedAssetFile.path)
    end

    local newPath = resolver.getNewPathForLink(path)
    if newPath then
      return resolver.getRelativeLinkPath(newPath)
    end

    local resolvedFile = getFirstLinkpathDest(path)
    local isInImportFolder = importFolder
      and resolvedFile
      and vim.startswith(resolvedFile.path, importFolder .. "/")
    if isInImportFolder then
      return resolver.getRelativeLinkPath(resolvedFile.path)
    end
    if importFolder and originalNodePath and not resolvedFile then
      return toDeadLinkPath(path)
    end
    return path
  end

  function resolver.processLink(linkPath)
    if isExternalUrl(linkPath) then
      return linkPath
    end
    local filePath, fragment = splitFragment(linkPath)
    return resolveFilePath(filePath) .. fragment
  end

  return resolver
end

local updateWikiLinks = function(content, resolver)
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
      local processedPath = resolver.processLink(linkPath)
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
        toNonEmptyString(alias) or linkPath
      )
    end)
  )
end

local updateMarkdownLinks = function(content, resolver)
  return (
    content:gsub(
      MARKDOWN_LINK_PATTERN,
      function(imagePrefix, linkText, rawLinkPath)
        if imagePrefix ~= "" then
          return nil
        end
        local mappedFromUrl = resolver.getNewPathForLink(rawLinkPath)
        if mappedFromUrl then
          return string.format(
            "[%s](%s)",
            linkText,
            encodePathForMarkdownLink(
              resolver.getRelativeLinkPath(mappedFromUrl)
            )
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
          encodePathForMarkdownLink(resolver.processLink(linkPath))
        )
      end
    )
  )
end

local updateImageLinks = function(content, resolver)
  return (
    content:gsub(MARKDOWN_IMAGE_PATTERN, function(alt, linkPath)
      local cleanPath = jsString.trim((linkPath:gsub('%s+"[^"]*"$', "")))
      local importedAssetFile = not isExternalUrl(cleanPath)
          and resolver.findImportedAssetFile(cleanPath)
        or nil
      local newPath = importedAssetFile and importedAssetFile.path
        or resolver.getNewPathForLink(cleanPath)
      if not newPath then
        return nil
      end
      return string.format(
        "![%s](%s)",
        alt,
        encodePathForMarkdownLink(resolver.getRelativeLinkPath(newPath))
      )
    end)
  )
end

local updateMarkdownAssetLinks = function(params)
  local resolver = makeLinkResolver(params)
  local withWikiLinks = updateWikiLinks(params.content, resolver)
  local withMarkdownLinks = updateMarkdownLinks(withWikiLinks, resolver)
  return updateImageLinks(withMarkdownLinks, resolver)
end

local disambiguateAssetPath = function(assetPath, filehash, suffixLength)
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

local readBinary = function(absolutePath)
  local file = io.open(absolutePath, "rb")
  if not file then
    return nil
  end
  local content = file:read("*a")
  file:close()
  return content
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
  return files.sha256(readBinary(toAbsolutePath(plugin, path)) or "")
end

local resolveAssetTargetPath = function(params)
  local filehash = params.filehash
  local candidates = {
    params.candidatePath,
    disambiguateAssetPath(params.candidatePath, filehash),
    disambiguateAssetPath(params.candidatePath, filehash, #filehash),
  }
  for _, candidate in ipairs(candidates) do
    local hash = occupantHash(params.plugin, candidate, params.claimedPaths)
    if hash == nil or hash == filehash then
      return candidate
    end
  end
  raise(
    "fileExists",
    string.format(
      "No free path for asset %s: %s holds different content",
      params.candidatePath,
      candidates[#candidates]
    )
  )
end

local getAssetPathRelativeToNote = function(assetFilePath, originalNodePath)
  local noteDir = toFolderPath(originalNodePath)
  local isUnderNote = noteDir ~= ""
    and vim.startswith(assetFilePath, noteDir .. "/")
  if not isUnderNote then
    return assetFilePath
  end
  return assetFilePath:sub(#noteDir + 2)
end

local sanitizePathForImport = function(path)
  local segments = {}
  for _, rawSegment in ipairs(vim.split(path, "/", { plain = true })) do
    local segment = importFolderMetadata.sanitizeFolderName(rawSegment)
    if M.sanitizeFileName(rawSegment) == ".." then
      table.remove(segments)
    elseif segment ~= "" then
      table.insert(segments, segment)
    end
  end
  return table.concat(segments, "/")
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
  needWritten(frontmatterUtils.processFrontMatter(file, function(fm)
    local assets = toImportedAssets(fm)
    assets[params.filehash] = params.targetPath
    fm.importedAssets = assets
  end))
  setFileTimes(file.absolutePath, params.stat)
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
  raiseIfError(writeError)
  setFileTimes(
    absolutePath,
    { ctime = fileRef.created, mtime = fileRef.last_modified }
  )
end

local importAsset = function(state, fileRef)
  local plugin, filehash = state.plugin, fileRef.filehash
  local existingAssetPath = state.importedAssets[filehash]
  local hasExistingFile = type(existingAssetPath) == "string"
    and vim.startswith(existingAssetPath, state.importBasePath .. "/")
    and workspace.getFileByPath(plugin, existingAssetPath) ~= nil

  local reuseWithoutWriting = false
  if hasExistingFile then
    local refLastModifiedMs = fileRef.last_modified or 0
    local localMtimeMs =
      workspace.stat(toAbsolutePath(plugin, existingAssetPath)).mtime
    reuseWithoutWriting = not (
      refLastModifiedMs > 0 and localMtimeMs > refLastModifiedMs
    )
  end

  local localPath = fileRef.sourcePath or fileRef.filepath
  local pathForImport = state.originalNodePath
      and getAssetPathRelativeToNote(localPath, state.originalNodePath)
    or localPath
  local sanitizedAssetPath = sanitizePathForImport(pathForImport)
  if sanitizedAssetPath == "" then
    sanitizedAssetPath = "asset-" .. filehash:sub(1, HASH_SUFFIX_LENGTH)
  end
  local targetPath = hasExistingFile and existingAssetPath
    or resolveAssetTargetPath({
      plugin = plugin,
      candidatePath = state.importBasePath .. "/" .. sanitizedAssetPath,
      filehash = filehash,
      claimedPaths = state.claimedPaths,
    })
  state.claimedPaths[targetPath] = filehash
  state.claimedTargetPath = targetPath
  state.setPathMapping(fileRef.filepath, targetPath)
  if reuseWithoutWriting then
    return
  end

  local _, folderError =
    workspace.createFolder(plugin, toFolderPath(targetPath))
  raiseIfError(folderError)
  local record = {
    targetMarkdownFile = state.targetMarkdownFile,
    filehash = filehash,
    targetPath = targetPath,
    stat = state.stat,
  }
  if isCurrentCopy(plugin, targetPath, fileRef) then
    recordImportedAsset(record)
    return
  end

  local fileContent = downloadFileFromStorage(state.client, filehash)
  if not fileContent then
    state.unsetPathMapping(fileRef.filepath)
    state.claimedPaths[targetPath] = nil
    table.insert(state.errors, "Failed to download file: " .. fileRef.filepath)
    return
  end
  writeAsset(plugin, targetPath, fileContent, fileRef)
  recordImportedAsset(record)
end

local importAssetsForNode = function(params)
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
    pathMapping[normalizePathForLookup(oldPath)] = newPath
  end
  state.unsetPathMapping = function(oldPath)
    pathMapping[oldPath] = nil
    pathMapping[normalizePathForLookup(oldPath)] = nil
  end

  local fileReferences = fetchFileReferences(params)
  if #fileReferences == 0 then
    return { success = true, pathMapping = pathMapping, errors = {} }
  end

  state.importedAssets =
    toImportedAssets(readFrontmatter(params.targetMarkdownFile))
  for _, hash in ipairs(json.keys(state.importedAssets)) do
    state.claimedPaths[state.importedAssets[hash]] = hash
  end

  for _, fileRef in ipairs(fileReferences) do
    state.claimedTargetPath = nil
    local err = async.catch(function()
      importAsset(state, fileRef)
    end)
    if err then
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
  end

  return {
    success = #state.errors == 0 or next(pathMapping) ~= nil,
    pathMapping = pathMapping,
    errors = state.errors,
  }
end

local parseSchemaLiteralContent = function(literalContent, fallbackName)
  local obj = literalContent
  if type(obj) == "string" then
    obj = vim.json.decode(obj, { luanil = { object = true, array = true } })
  end
  if type(obj) ~= "table" then
    obj = {}
  end
  local src = type(obj.source_data) == "table" and obj.source_data or obj
  local name = toNonEmptyString(obj.name)
    or toNonEmptyString(obj.label)
    or fallbackName
  local formatFromSchema = validateNodeType.normalizeImportedNodeFormat(
    toNonEmptyString(obj.format) or toNonEmptyString(src.format) or ""
  )
  local defaultFormat = string.format(
    "%s - {content}",
    vim.fn.toupper(vim.fn.strcharpart(name, 0, 3))
  )
  local keyImage = src.keyImage
  if keyImage == nil then
    keyImage = obj.keyImage
  end
  return {
    name = name,
    format = toNonEmptyString(formatFromSchema)
      or validateNodeType.normalizeImportedNodeFormat(defaultFormat),
    color = toNonEmptyString(src.color) or toNonEmptyString(obj.color),
    tag = toNonEmptyString(src.tag) or toNonEmptyString(obj.tag),
    template = toNonEmptyString(obj.template),
    templateContent = toNonEmptyString(obj.template_content),
    keyImage = keyImage,
  }
end

local truncateToUtf8Bytes = function(text, maxBytes)
  local truncated = {}
  local byteLength = 0
  for character in text:gmatch(UTF8_CHARACTER_PATTERN) do
    byteLength = byteLength + #character
    if byteLength > maxBytes then
      break
    end
    table.insert(truncated, character)
  end
  return table.concat(truncated)
end

local createImportedTemplate = function(plugin, newNodeType, parsed)
  local templates = lazyRequire.need("utils.templates", FEATURE)
  local result = templates.createTemplateFile({
    plugin = plugin,
    templateName = newNodeType.template,
    content = parsed.templateContent,
  })
  if result.created then
    notice(
      string.format(
        'Template "%s" created for imported node type "%s".',
        newNodeType.template,
        parsed.name
      ),
      TEMPLATE_CREATED_NOTICE_MS
    )
    return
  end
  if not UNRESOLVABLE_TEMPLATE_REASONS[result.reason] then
    return
  end
  newNodeType.template = nil
  notice(
    string.format(
      'Node type "%s" imported without template: %s.'
        .. " Set templatesFolder in the discourse-graphs config.",
      parsed.name,
      result.reason
    ),
    TEMPLATE_SKIPPED_NOTICE_MS
  )
end

local mapNodeTypeIdToLocal = function(params)
  local plugin, sourceNodeTypeId = params.plugin, params.sourceNodeTypeId
  local _, schemaData =
    async.call(http.maybeSingle, params.client, "my_concepts", {
      select = "name, literal_content, author_id",
      space_id = "eq." .. params.sourceSpaceId,
      is_schema = "eq.true",
      source_local_id = "eq." .. sourceNodeTypeId,
    })
  if not schemaData or not toNonEmptyString(schemaData.name) then
    return sourceNodeTypeId
  end

  local localMatch = schemaMatching.findLocalNodeTypeMatch({
    localNodeTypes = plugin.settings.nodeTypes,
    id = sourceNodeTypeId,
    name = schemaData.name,
  })
  if localMatch then
    return localMatch.id
  end

  local parsed =
    parseSchemaLiteralContent(schemaData.literal_content, schemaData.name)
  local now = date.now()
  local newNodeType = json.object({
    id = sourceNodeTypeId,
    name = parsed.name,
    format = parsed.format,
    color = parsed.color,
    tag = parsed.tag,
    template = parsed.template,
    keyImage = parsed.keyImage,
    created = now,
    modified = now,
    authorId = schemaData.author_id,
    importedFromRid = schemaMatching.buildSchemaRid({
      spaceUri = params.sourceSpaceUri,
      localId = sourceNodeTypeId,
    }),
  }, NODE_TYPE_KEYS)

  if parsed.templateContent and not newNodeType.template then
    newNodeType.template = M.getUntitledTemplateFileName({
      nodeTypeName = parsed.name,
      sourceSpaceName = params.sourceSpaceName,
    })
  end
  if parsed.templateContent and not newNodeType.template then
    notice(
      string.format(
        'Node type "%s" imported without template:'
          .. " the template file name would be too long.",
        parsed.name
      ),
      TEMPLATE_SKIPPED_NOTICE_MS
    )
  end
  if parsed.templateContent and newNodeType.template then
    createImportedTemplate(plugin, newNodeType, parsed)
  end

  saveSettings(plugin, function(settings)
    table.insert(settings.nodeTypes, newNodeType)
  end)
  return newNodeType.id
end

local writeRawContent = function(plugin, filePath, rawContent)
  local file = workspace.getFileByPath(plugin, filePath)
  if file then
    needWritten(workspace.process(file, function()
      return rawContent
    end))
    return file
  end
  local created, createError = workspace.create(plugin, filePath, rawContent)
  raiseIfError(createError)
  return created
end

local processFileContent = function(params)
  local plugin = params.plugin
  local ctime, mtime = params.importedCreatedAt, params.importedModifiedAt
  local hasDates = ctime ~= nil and mtime ~= nil
  local stat = hasDates and { ctime = ctime, mtime = mtime } or {}
  local previousFile = workspace.getFileByPath(plugin, params.filePath)
  local importedAssets = previousFile
    and readFrontmatter(previousFile).importedAssets
  local file = writeRawContent(plugin, params.filePath, params.rawContent)
  setFileTimes(file.absolutePath, stat)

  needWritten(frontmatterUtils.processFrontMatter(file, function(fm)
    fm.nodeTypeId = params.nodeTypeId
    fm.nodeInstanceId = params.nodeInstanceId
    fm.importedFromRid = rid.spaceUriAndLocalIdToRid(
      params.sourceSpaceUri,
      params.nodeInstanceId,
      "note"
    )
    fm.lastModified = params.importedModifiedAt
    fm.importedAssets = importedAssets or nil
    if params.authorId and params.authorId ~= 0 then
      fm.authorId = params.authorId
    end
  end))
  setFileTimes(file.absolutePath, stat)
  return file
end

local findLocalFileByNodeInstanceId = function(queryEngine, nodeInstanceId)
  return find(
    queryEngine:getFilesWithNodeTypeId({ excludeImported = true }),
    function(file)
      return readFrontmatter(file).nodeInstanceId == nodeInstanceId
    end
  )
end

local resolveSourceFiles = function(params, sources)
  local plugin, client, importedFiles =
    params.plugin, params.client, params.importedFiles
  local spaceIds = {}
  for _, source in ipairs(sources) do
    table.insert(spaceIds, source.space_id)
  end
  local _, sourceSpaceInfo =
    async.call(M.getSpaceInfoFromIds, client, toUniqueList(spaceIds))
  local queryEngine = newQueryEngine(plugin)

  local pendingSources = {}
  local sourceRids = {}
  for _, source in ipairs(sources) do
    local sourceSpaceUri = source.id ~= nil
      and source.space_id ~= nil
      and source.source_local_id ~= nil
      and (sourceSpaceInfo[source.space_id] or {}).url
    if sourceSpaceUri then
      local sourceRid = rid.spaceUriAndLocalIdToRid(
        sourceSpaceUri,
        source.source_local_id,
        "note"
      )
      sourceRids[source.id] = sourceRid
      local isLocal = source.space_id == params.localSpaceId
      local file = importedFiles[sourceRid]
        or (isLocal and findLocalFileByNodeInstanceId(
          queryEngine,
          source.source_local_id
        ))
        or (not isLocal and queryEngine:getFileByImportedFromRid(sourceRid))
        or nil
      importedFiles[sourceRid] = file
      if not file then
        table.insert(pendingSources, {
          nodeInstanceId = source.source_local_id,
          spaceId = source.space_id,
          title = "",
          spaceName = "",
          groupId = "",
        })
      end
    end
  end
  if #pendingSources > 0 then
    importNodes({
      plugin = plugin,
      selectedNodes = pendingSources,
      importedFiles = importedFiles,
    })
  end

  local sourceFiles = {}
  for id, sourceRid in pairs(sourceRids) do
    sourceFiles[id] = importedFiles[sourceRid]
  end
  return sourceFiles, queryEngine
end

local makeLegacyEndpointLister = function(params, queryEngine)
  local localSpaceUri = supabaseContext.getLocalSpaceUri(params.plugin)
  local indexedFiles = queryEngine:getFilesWithNodeInstanceId()

  return function(file, nodeInstanceId)
    local hasOtherIndexedFile = find(indexedFiles, function(candidate)
      return candidate.path ~= file.path
        and readFrontmatter(candidate).nodeInstanceId == nodeInstanceId
    end)
    local hasOtherImportedFile = false
    for importedRid, candidate in pairs(params.importedFiles) do
      local sourceLocalId =
        rid.ridToSpaceUriAndLocalId(importedRid).sourceLocalId
      hasOtherImportedFile = hasOtherImportedFile
        or (candidate.path ~= file.path and sourceLocalId == nodeInstanceId)
    end
    if hasOtherIndexedFile or hasOtherImportedFile then
      return {}
    end
    return {
      nodeInstanceId,
      rid.spaceUriAndLocalIdToRid(localSpaceUri, nodeInstanceId, "note"),
    }
  end
end

local findSourceTriple = function(plugin, currentNodeTypeId, sourceNodeTypeId)
  local settings = plugin.settings
  return find(settings.discourseRelations, function(relation)
    return typeUtils.isAcceptedSchema(relation)
      and relation.sourceId == currentNodeTypeId
      and relation.destinationId == sourceNodeTypeId
      and find(settings.relationTypes, function(relationType)
          return relationType.id == relation.relationshipTypeId
            and typeUtils.isAcceptedSchema(relationType)
        end)
        ~= nil
  end)
end

local addSourceRelation = function(params, node, sourceFile, listLegacy)
  local plugin = params.plugin
  local relationsStore = lazyRequire.need("utils.relationsStore", FEATURE)
  local current = readParsedFrontmatter(node.file)
  local source = readParsedFrontmatter(sourceFile)
  local sourceNodeType = find(plugin.settings.nodeTypes, function(nodeType)
    return nodeType.id == source.nodeTypeId
  end)
  local isSource = sourceNodeType
    and jsString.toLowerCase(sourceNodeType.name) == "source"
  if not isSource then
    return
  end
  local triple = findSourceTriple(plugin, current.nodeTypeId, source.nodeTypeId)
  if not triple or type(source.nodeInstanceId) ~= "string" then
    return
  end

  local currentEndpoint =
    rid.spaceUriAndLocalIdToRid(params.spaceUri, node.nodeId, "note")
  local sourceEndpoint = type(source.importedFromRid) == "string"
      and source.importedFromRid
    or source.nodeInstanceId
  local currentEndpoints = { currentEndpoint }
  vim.list_extend(currentEndpoints, listLegacy(node.file, node.nodeId))
  local sourceEndpoints = { sourceEndpoint }
  vim.list_extend(
    sourceEndpoints,
    listLegacy(sourceFile, source.nodeInstanceId)
  )

  local relations = relationsStore.loadRelations(plugin)
  for _, from in ipairs(currentEndpoints) do
    for _, to in ipairs(sourceEndpoints) do
      local existing = relationsStore.findRelationBySourceDestinationType(
        relations,
        from,
        to,
        triple.relationshipTypeId
      )
      if existing then
        return
      end
    end
  end
  local addError = async.call(relationsStore.addRelationNoCheck, plugin, {
    type = triple.relationshipTypeId,
    source = currentEndpoint,
    destination = sourceEndpoint,
  })
  raiseIfError(addError)
end

local importSourceDocumentRelations = function(params)
  local nodesWithSource = {}
  local sourceDocumentIds = {}
  for _, nodeId in ipairs(json.keys(params.nodeImportInfoByInstance)) do
    local info = params.nodeImportInfoByInstance[nodeId]
    local file = params.importedFiles[rid.spaceUriAndLocalIdToRid(
      params.spaceUri,
      nodeId,
      "note"
    )]
    if file and info.sourceDocumentId ~= nil then
      table.insert(nodesWithSource, {
        file = file,
        nodeId = nodeId,
        sourceDocumentId = info.sourceDocumentId,
      })
      table.insert(sourceDocumentIds, info.sourceDocumentId)
    end
  end
  if #nodesWithSource == 0 then
    return
  end

  local err, sources = async.call(http.select, params.client, "my_concepts", {
    select = "id, source_local_id, space_id",
    is_schema = "eq.false",
    is_relation = "eq.false",
    id = http.inList(toUniqueList(sourceDocumentIds)),
  })
  raiseIfError(err)

  local sourceFiles, queryEngine = resolveSourceFiles(params, sources or {})
  local listLegacy = makeLegacyEndpointLister(params, queryEngine)
  for _, node in ipairs(nodesWithSource) do
    local sourceFile = sourceFiles[node.sourceDocumentId]
    if sourceFile then
      addSourceRelation(params, node, sourceFile, listLegacy)
    else
      local warning = string.format(
        "Imported %s, but its Source is unavailable."
          .. " No source relation was created.",
        node.file.basename
      )
      console.warn(warning)
      notice(warning)
    end
  end
end

local findFreeImportPath = function(plugin, desiredFilePath, importedFromRid)
  local finalFilePath = desiredFilePath
  local counter = 1
  local occupiedFile = workspace.getFileByPath(plugin, finalFilePath)
  while occupiedFile do
    local occupantRid = readParsedFrontmatter(occupiedFile).importedFromRid
    if occupantRid == importedFromRid then
      break
    end
    finalFilePath = string.format(
      "%s (%d)%s",
      desiredFilePath:sub(1, -#MARKDOWN_SUFFIX - 1),
      counter,
      MARKDOWN_SUFFIX
    )
    counter = counter + 1
    occupiedFile = workspace.getFileByPath(plugin, finalFilePath)
  end
  return finalFilePath
end

local renameToTitle = function(plugin, processedFile, names)
  local fileManager = lazyRequire.need("utils.fileManager", FEATURE)
  local currentDir = processedFile.path:find("/", 1, true)
      and toFolderPath(processedFile.path)
    or names.importFolderPath
  local targetPath =
    string.format("%s/%s.md", currentDir, names.sanitizedFileName)
  local counter = 1
  while
    workspace.exists(toAbsolutePath(plugin, targetPath))
    and targetPath ~= processedFile.path
  do
    targetPath = string.format(
      "%s/%s (%d).md",
      currentDir,
      names.sanitizedFileName,
      counter
    )
    counter = counter + 1
  end
  if targetPath == processedFile.path then
    return processedFile
  end
  local renamed, renameError =
    fileManager.renameFile(plugin, processedFile, targetPath)
  raiseIfError(renameError)
  return renamed
end

local importNode = function(space, node)
  local plugin, client = space.plugin, space.client
  local createNode = lazyRequire.need("utils.createNode", FEATURE)
  local importedFromRid =
    rid.spaceUriAndLocalIdToRid(space.spaceUri, node.nodeInstanceId, "note")
  local existingFile = space.importedFiles[importedFromRid]
    or space.queryEngine:findExistingImportedFile(
      node.nodeInstanceId,
      importedFromRid
    )

  local nodeContent = fetchNodeContentForImport({
    client = client,
    spaceId = space.spaceId,
    nodeInstanceId = node.nodeInstanceId,
  })
  if not nodeContent then
    return false
  end
  local originalNodePath = nodeContent.filePath
  local nodeImportInfo = space.nodeImportInfoByInstance[node.nodeInstanceId]
    or {}

  local frontmatter =
    frontmatterUtils.parseFrontmatter(nodeContent.content).frontmatter
  local sourceNodeTypeId = type(frontmatter.nodeTypeId) == "string"
      and frontmatter.nodeTypeId
    or (nodeImportInfo.schema or {}).nodeTypeId
  if sourceNodeTypeId == nil then
    console.error(
      string.format(
        "Error processing file content for node %s:",
        node.nodeInstanceId
      ),
      "importedNode missing sourceNodeTypeId"
    )
    return false
  end

  local mappedNodeTypeId = mapNodeTypeIdToLocal({
    plugin = plugin,
    client = client,
    sourceSpaceId = space.spaceId,
    sourceSpaceUri = space.spaceUri,
    sourceSpaceName = space.spaceName,
    sourceNodeTypeId = sourceNodeTypeId,
  })
  local localNodeType = typeUtils.getNodeTypeById(plugin, mappedNodeTypeId)
  local decoratedTitle = nodeImportInfo.coreTitle ~= nil
      and localNodeType
      and createNode.formatNodeName(nodeImportInfo.coreTitle, localNodeType)
    or nil
  local sanitizedFileName =
    M.sanitizeFileName(decoratedTitle or nodeContent.fileName)

  local finalFilePath = existingFile and existingFile.path
  if not finalFilePath then
    local hasSourceFolder = originalNodePath
      and originalNodePath:find("/", 1, true)
    local sourceFolder = hasSourceFolder
        and sanitizePathForImport(toFolderPath(originalNodePath))
      or ""
    local pathUnderImport = sanitizedFileName .. MARKDOWN_SUFFIX
    if sourceFolder ~= "" then
      pathUnderImport = sourceFolder .. "/" .. pathUnderImport
    end
    finalFilePath = findFreeImportPath(
      plugin,
      space.importFolderPath .. "/" .. pathUnderImport,
      importedFromRid
    )
    local _, folderError =
      workspace.createFolder(plugin, toFolderPath(finalFilePath))
    raiseIfError(folderError)
  end

  local processedFile = processFileContent({
    plugin = plugin,
    sourceSpaceUri = space.spaceUri,
    rawContent = nodeContent.content,
    filePath = finalFilePath,
    importedCreatedAt = node.createdAt or nodeContent.createdAt,
    importedModifiedAt = node.modifiedAt or nodeContent.modifiedAt,
    authorId = nodeContent.authorId,
    nodeInstanceId = node.nodeInstanceId,
    nodeTypeId = mappedNodeTypeId,
  })

  local assetImportResult = importAssetsForNode({
    plugin = plugin,
    client = client,
    spaceId = space.spaceId,
    nodeInstanceId = node.nodeInstanceId,
    importBasePath = space.importFolderPath,
    targetMarkdownFile = processedFile,
    originalNodePath = originalNodePath,
  })

  local currentContent = workspace.read(processedFile) or ""
  local updatedContent = updateMarkdownAssetLinks({
    plugin = plugin,
    content = currentContent,
    oldPathToNewPath = assetImportResult.pathMapping,
    targetFile = processedFile,
    originalNodePath = originalNodePath,
  })
  if updatedContent ~= currentContent then
    local stat = workspace.stat(processedFile) or {}
    needWritten(workspace.process(processedFile, function()
      return updatedContent
    end))
    setFileTimes(
      processedFile.absolutePath,
      { ctime = stat.ctime, mtime = date.now() }
    )
  end

  if existingFile and processedFile.basename ~= sanitizedFileName then
    processedFile = renameToTitle(plugin, processedFile, {
      sanitizedFileName = sanitizedFileName,
      importFolderPath = space.importFolderPath,
    })
  end

  space.importedFiles[importedFromRid] = processedFile
  return true
end

local importRelationsOfImportedNodes = function(params, run)
  local plugin, client = params.plugin, run.client
  local relationsStore = lazyRequire.need("utils.relationsStore", FEATURE)
  local precomputedData = params.precomputedData or {}

  local keyToRelationEndpointId = precomputedData.keyToRelationEndpointId
  if not keyToRelationEndpointId then
    local keyToRid = precomputedData.keyToRid
    if not keyToRid then
      local infoError, info = async.call(relationsStore.getImportedNodesInfo, {
        queryEngine = run.queryEngine,
        plugin = plugin,
        client = client,
      })
      raiseIfError(infoError)
      keyToRid = info.keyToRid
    end
    keyToRelationEndpointId = vim.tbl_extend(
      "force",
      {},
      keyToRid,
      relationsStore.getLocalNodeKeyToEndpointId(plugin, run.context.spaceId)
    )
  end

  local relationInstances = precomputedData.relationInstances
  if not relationInstances then
    local _, fetched =
      async.call(importRelations.fetchRelationInstancesForImport, {
        client = client,
        localSpaceId = run.context.spaceId,
        spaceIds = run.importedSpaceIds,
        nodeConceptIds = run.importedNodeConceptIds,
      })
    relationInstances = fetched or {}
  end

  local importError, result =
    async.call(importRelations.importRelationsForImportedNodes, {
      plugin = plugin,
      client = client,
      relationInstances = relationInstances,
      keyToRelationEndpointId = keyToRelationEndpointId,
      importedFiles = params.importedFiles,
    })
  raiseIfError(importError)
  if result.imported > 0 then
    console.log(string.format("Imported %d relation(s)", result.imported))
  end
  if result.failed > 0 then
    notice(
      string.format(
        "Nodes imported, but %d relation(s) could not be imported.",
        result.failed
      )
    )
  end
end

local groupBySpace = function(selectedNodes)
  local spaceIds = {}
  local nodesBySpace = {}
  for _, node in ipairs(selectedNodes) do
    if not nodesBySpace[node.spaceId] then
      nodesBySpace[node.spaceId] = {}
      table.insert(spaceIds, node.spaceId)
    end
    table.insert(nodesBySpace[node.spaceId], node)
  end
  return spaceIds, nodesBySpace
end

local importSpace = function(params, run, space)
  local plugin, client = params.plugin, run.client
  space.plugin = plugin
  space.client = client
  space.queryEngine = run.queryEngine
  space.importedFiles = params.importedFiles
  space.importFolderPath = importFolderMetadata.resolveFolderForSpaceUri({
    plugin = plugin,
    spaceUri = space.spaceUri,
    spaceName = space.spaceName,
  })

  local _, nodeImportInfoByInstance =
    async.call(M.fetchNodeImportInfoForInstances, {
      client = client,
      spaceId = space.spaceId,
      nodeInstanceIds = vim.tbl_map(function(node)
        return node.nodeInstanceId
      end, space.nodes),
    })
  space.nodeImportInfoByInstance = nodeImportInfoByInstance
  table.insert(run.importedSpaceIds, space.spaceId)
  for _, nodeId in ipairs(json.keys(nodeImportInfoByInstance)) do
    table.insert(
      run.importedNodeConceptIds,
      nodeImportInfoByInstance[nodeId].conceptId
    )
  end

  for _, node in ipairs(space.nodes) do
    local err, isImported = async.catch(function()
      return importNode(space, node)
    end)
    if err then
      console.error(
        string.format("Error importing node %s:", node.nodeInstanceId),
        err
      )
    end
    run.count(not err and isImported == true)
  end

  local sourceError = async.catch(function()
    importSourceDocumentRelations({
      plugin = plugin,
      client = client,
      localSpaceId = run.context.spaceId,
      spaceUri = space.spaceUri,
      nodeImportInfoByInstance = nodeImportInfoByInstance,
      importedFiles = params.importedFiles,
    })
  end)
  if sourceError then
    console.warn("Could not import source documents:", sourceError)
    notice("Nodes imported, but their source relations could not be imported.")
  end
end

importNodes = function(params)
  local plugin = params.plugin
  local clientError, client =
    async.call(supabaseContext.getLoggedInClient, plugin)
  needValue(clientError, client, "Cannot get Supabase client")
  local contextError, context =
    async.call(supabaseContext.getSupabaseContext, plugin)
  needValue(contextError, context, "Cannot get Supabase context")

  local totalNodes = #params.selectedNodes
  local run = {
    client = client,
    context = context,
    queryEngine = newQueryEngine(plugin),
    importedSpaceIds = {},
    importedNodeConceptIds = {},
    successCount = 0,
    failedCount = 0,
    processedCount = 0,
  }
  run.count = function(isSuccess)
    local counter = isSuccess and "successCount" or "failedCount"
    run[counter] = run[counter] + 1
    run.processedCount = run.processedCount + 1
    if params.onProgress then
      params.onProgress(run.processedCount, totalNodes)
    end
  end

  local spaceIds, nodesBySpace = groupBySpace(params.selectedNodes)
  local _, spaceInfoById = async.call(M.getSpaceInfoFromIds, client, spaceIds)

  for _, spaceId in ipairs(spaceIds) do
    local spaceInfo = spaceInfoById[spaceId]
    if spaceInfo then
      importSpace(params, run, {
        spaceId = spaceId,
        spaceUri = spaceInfo.url,
        spaceName = spaceInfo.name,
        nodes = nodesBySpace[spaceId],
      })
    else
      for _ = 1, #nodesBySpace[spaceId] do
        run.count(false)
      end
    end
  end

  local relationsError = async.catch(function()
    importRelationsOfImportedNodes(params, run)
  end)
  if relationsError then
    console.warn(
      "Failed to import relations for imported nodes:",
      relationsError
    )
  end

  return { success = run.successCount, failed = run.failedCount }
end

M.parseFrontmatter = frontmatterUtils.parseFrontmatter
M.getSpaceNameIdFromRid = spaceFromRid.getSpaceNameIdFromRid

M.sanitizeFileName = importFolderMetadata.sanitizeFileName

---@param plugin DiscourseGraphPlugin
---@return table<string, boolean>
function M.getLocalNodeInstanceIds(plugin)
  local nodeInstanceIds = {}
  for _, file in ipairs(newQueryEngine(plugin):getFilesWithNodeInstanceId()) do
    local nodeInstanceId = readFrontmatter(file).nodeInstanceId
    if toNonEmptyString(nodeInstanceId) then
      nodeInstanceIds[nodeInstanceId] = true
    end
  end
  return nodeInstanceIds
end

---@param client DGSupabaseClient
---@param spaceIds integer[]
---@param callback fun(err?: DgError, spaceInfoById?: table<integer, SpaceInfo>)
function M.getSpaceInfoFromIds(client, spaceIds, callback)
  if #spaceIds == 0 then
    callback(nil, {})
    return
  end
  http.select(
    client,
    "my_spaces",
    { select = "id, name, url, platform", id = http.inList(spaceIds) },
    function(err, data)
      if err then
        console.error("Error fetching spaces:", err)
      end
      local spaceMap = {}
      for _, row in ipairs(not err and data or {}) do
        local isComplete = row.id ~= nil
          and row.name ~= nil
          and row.url ~= nil
          and row.platform ~= nil
        if isComplete then
          spaceMap[row.id] =
            { name = row.name, url = row.url, platform = row.platform }
        end
      end
      callback(nil, spaceMap)
    end
  )
end

---@param plugin DiscourseGraphPlugin
---@param client DGSupabaseClient
---@param callback fun(err?: DgError, namesByLocalId?: table<string, string>)
function M.fetchUserNames(plugin, client, callback)
  async.run(function()
    local err, accounts = async.call(http.select, client, "my_accounts", {
      select = "id, name, account_local_id",
      agent_type = "eq.person",
    })
    if err or not accounts then
      console.error(err)
      return {}
    end
    local nameById = json.object({})
    local nameByLocalId = {}
    for _, account in ipairs(accounts) do
      if account.name ~= nil then
        nameById[tostring(account.id)] = account.name
        nameByLocalId[account.account_local_id] = account.name
      end
    end
    saveSettings(plugin, function(settings)
      settings.userNames = nameById
    end)
    return nameByLocalId
  end, callback)
end

---@param params { client: DGSupabaseClient, spaceId: integer, nodeInstanceIds: string[] }
---@param callback fun(err?: DgError, infoByInstance?: table<string, NodeInstanceImportInfo>)
function M.fetchNodeImportInfoForInstances(params, callback)
  async.run(function()
    local client, spaceId = params.client, params.spaceId
    local instanceError, instanceRows =
      async.call(http.select, client, "my_concepts", {
        select = "id, source_local_id, schema_id,"
          .. " core_title:literal_content->>core_title,"
          .. " sourceDocument:reference_content->sourceDocument",
        space_id = "eq." .. spaceId,
        is_schema = "eq.false",
        is_relation = "eq.false",
        source_local_id = http.inList(params.nodeInstanceIds),
      })
    if instanceError or not instanceRows then
      console.error("Error fetching node instance concepts:", instanceError)
      return json.object({})
    end

    local schemaIds = {}
    for _, row in ipairs(instanceRows) do
      table.insert(schemaIds, row.schema_id)
    end
    schemaIds = toUniqueList(schemaIds)

    local schemasById = {}
    if #schemaIds > 0 then
      local schemaError, schemaRows =
        async.call(http.select, client, "my_concepts", {
          select = "id, source_local_id, name",
          space_id = "eq." .. spaceId,
          is_schema = "eq.true",
          is_relation = "eq.false",
          id = http.inList(schemaIds),
        })
      if schemaError then
        console.error("Error fetching node type schemas:", schemaError)
      end
      for _, row in ipairs(schemaRows or {}) do
        local isComplete = row.id ~= nil
          and row.source_local_id ~= nil
          and row.name ~= nil
        if isComplete then
          schemasById[row.id] =
            { nodeTypeId = row.source_local_id, name = row.name }
        end
      end
    end

    local result = json.object({})
    for _, row in ipairs(instanceRows) do
      if row.source_local_id ~= nil then
        result[row.source_local_id] = {
          conceptId = row.id,
          schema = row.schema_id and schemasById[row.schema_id] or nil,
          coreTitle = row.core_title,
          sourceDocumentId = type(row.sourceDocument) == "number"
              and row.sourceDocument
            or nil,
        }
      end
    end
    return result
  end, callback)
end

---@param params { nodeTypeName: string, sourceSpaceName: string }
---@return string?
function M.getUntitledTemplateFileName(params)
  local templates = lazyRequire.need("utils.templates", FEATURE)
  local templateName = M.sanitizeFileName(params.nodeTypeName)
  local sourceName = M.sanitizeFileName(params.sourceSpaceName)
  local fileName = templates.getImportedTemplateFileName({
    templateName = templateName,
    sourceName = sourceName,
  })
  local overflowBytes = #fileName - MAX_TEMPLATE_FILE_NAME_BYTES
  if overflowBytes <= 0 then
    return fileName
  end

  local truncatedFileName = templates.getImportedTemplateFileName({
    templateName = truncateToUtf8Bytes(
      templateName,
      #templateName - overflowBytes
    ),
    sourceName = sourceName,
  })
  if #truncatedFileName <= MAX_TEMPLATE_FILE_NAME_BYTES then
    return truncatedFileName
  end
  return nil
end

---@param params { plugin: DiscourseGraphPlugin, client: DGSupabaseClient, sourceSpaceId: integer, sourceSpaceUri: string, sourceSpaceName: string, sourceNodeTypeId: string }
---@param callback fun(err?: DgError, nodeTypeId?: string)
function M.mapNodeTypeIdToLocal(params, callback)
  async.run(function()
    return mapNodeTypeIdToLocal(params)
  end, callback)
end

---@param options ImportSelectedNodesOptions
---@param callback fun(err?: DgError, result?: { success: integer, failed: integer })
function M.importSelectedNodes(options, callback)
  async.run(function()
    return importNodes({
      plugin = options.plugin,
      selectedNodes = options.selectedNodes,
      onProgress = options.onProgress,
      precomputedData = options.precomputedData,
      importedFiles = {},
    })
  end, callback)
end

---@param params { plugin: DiscourseGraphPlugin, file: TFile, client?: DGSupabaseClient }
---@param callback fun(err?: DgError, result?: { success: boolean, error?: string })
function M.refreshImportedFile(params, callback)
  async.run(function()
    local plugin, file = params.plugin, params.file
    local supabaseClient = params.client
    if not supabaseClient then
      local clientError, client =
        async.call(supabaseContext.getLoggedInClient, plugin)
      supabaseClient =
        needValue(clientError, client, "Cannot get Supabase client")
    end

    local frontmatter = readFrontmatter(file)
    local importedFromRid = frontmatter.importedFromRid
    local nodeInstanceId = frontmatter.nodeInstanceId
    if isFalsy(importedFromRid) or isFalsy(nodeInstanceId) then
      return {
        success = false,
        error = "Missing frontmatter: importedFromRid or nodeInstanceId",
      }
    end
    local isString = type(importedFromRid) == "string"
      and type(nodeInstanceId) == "string"
    if not isString then
      return {
        success = false,
        error = "Non-string frontmatter: importedFromRid or nodeInstanceId",
      }
    end

    local _, space = async.call(
      spaceFromRid.getSpaceNameIdFromRid,
      supabaseClient,
      importedFromRid
    )
    if space.spaceId == -1 then
      return { success = false, error = "Could not get the space Id" }
    end
    local publishedToGroups = frontmatter.publishedToGroups
    local importError, result = async.call(M.importSelectedNodes, {
      plugin = plugin,
      selectedNodes = {
        {
          nodeInstanceId = nodeInstanceId,
          title = file.basename,
          spaceId = space.spaceId,
          spaceName = space.spaceName,
          groupId = type(publishedToGroups) == "table" and publishedToGroups[1]
            or "",
        },
      },
    })
    raiseIfError(importError)
    return {
      success = result.success > 0,
      error = result.failed > 0 and "Failed to refresh imported file" or nil,
    }
  end, callback)
end

---@param plugin DiscourseGraphPlugin
---@param callback fun(err?: DgError, result?: { success: integer, failed: integer, errors: { file: string, error: string }[] })
function M.refreshAllImportedFiles(plugin, callback)
  async.run(function()
    local importedFiles = newQueryEngine(plugin):getImportedNodePages()
    local clientError, client =
      async.call(supabaseContext.getLoggedInClient, plugin)
    needValue(clientError, client, "Cannot get Supabase client")

    local summary = { success = 0, failed = 0, errors = {} }
    for _, file in ipairs(importedFiles) do
      local refreshError, result = async.call(
        M.refreshImportedFile,
        { plugin = plugin, file = file, client = client }
      )
      raiseIfError(refreshError)
      if result.success then
        summary.success = summary.success + 1
      else
        summary.failed = summary.failed + 1
        table.insert(summary.errors, {
          file = file.path,
          error = result.error or "Unknown error",
        })
      end
    end
    return summary
  end, callback)
end

M.updateMarkdownAssetLinks = updateMarkdownAssetLinks
M.sanitizePathForImport = sanitizePathForImport
M.disambiguateAssetPath = disambiguateAssetPath

return M
