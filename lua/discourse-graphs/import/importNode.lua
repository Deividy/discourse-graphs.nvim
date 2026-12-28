local assetLinks = require("discourse-graphs.import.updateMarkdownAssetLinks")
local async = require("discourse-graphs.lib.async")
local console = require("discourse-graphs.lib.console")
local createNode = require("discourse-graphs.nodes.createNode")
local date = require("discourse-graphs.lib.date")
local errors = require("discourse-graphs.lib.errors")
local fileManager = require("discourse-graphs.host.fileManager")
local fileUtils = require("discourse-graphs.host.file")
local frontmatterUtils = require("discourse-graphs.host.frontmatter")
local http = require("discourse-graphs.lib.http")
local importAssets = require("discourse-graphs.import.importAssetsForNode")
local importedNodeContent =
  require("discourse-graphs.import.importedNodeContent")
local importFolderMetadata =
  require("discourse-graphs.import.importFolderMetadata")
local nodeTypeMapping = require("discourse-graphs.import.mapNodeTypeIdToLocal")
local rid = require("discourse-graphs.sync.rid")
local typeUtils = require("discourse-graphs.schema.typeUtils")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local MARKDOWN_SUFFIX = ".md"

---@class ImportedSpace
---@field plugin DiscourseGraphPlugin
---@field client DGSupabaseClient
---@field spaceId integer
---@field spaceUri string
---@field spaceName string
---@field importFolderPath string
---@field importedFiles table<string, TFile>
---@field queryEngine QueryEngine
---@field nodes ImportableNode[]
---@field nodeImportInfoByInstance table<string, NodeInstanceImportInfo>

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

local writeRawContent = function(plugin, filePath, rawContent)
  local file = workspace.getFileByPath(plugin, filePath)
  if file then
    errors.raiseIf(workspace.process(file, function()
      return rawContent
    end).error)
    return file
  end
  local created, createError = workspace.create(plugin, filePath, rawContent)
  errors.raiseIf(createError)
  return created
end

local processFileContent = function(params)
  local plugin = params.plugin
  local ctime, mtime = params.importedCreatedAt, params.importedModifiedAt
  local hasDates = ctime ~= nil and mtime ~= nil
  local stat = hasDates and { ctime = ctime, mtime = mtime } or {}
  local previousFile = workspace.getFileByPath(plugin, params.filePath)
  local importedAssets = previousFile
    and frontmatterUtils.getProperties(previousFile).importedAssets
  local addMetadata = function(fm)
    fm.nodeTypeId = params.nodeTypeId
    fm.nodeInstanceId = params.nodeInstanceId
    fm.importedFromRid = params.importedFromRid
    fm.lastModified = params.importedModifiedAt
    fm.importedAssets = importedAssets or nil
    if params.authorId and params.authorId ~= 0 then
      fm.authorId = params.authorId
    end
  end
  local content, frontmatterError =
    frontmatterUtils.applyFrontMatter(params.rawContent, addMetadata)
  errors.raiseIf(frontmatterError)
  local file = writeRawContent(plugin, params.filePath, content)
  fileUtils.setFileTimes(file.absolutePath, stat)
  return file
end

local findFreeImportPath = function(plugin, desiredFilePath, importedFromRid)
  local finalFilePath = desiredFilePath
  local counter = 1
  local occupiedFile = workspace.getFileByPath(plugin, finalFilePath)
  while occupiedFile do
    local occupantRid = frontmatterUtils.parseFile(occupiedFile).importedFromRid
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
  local currentDir = processedFile.path:find("/", 1, true)
      and workspace.getParentPath(processedFile.path)
    or names.importFolderPath
  local targetPath =
    string.format("%s/%s.md", currentDir, names.sanitizedFileName)
  local counter = 1
  while
    workspace.exists(vim.fs.joinpath(plugin.workspacePath, targetPath))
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
  errors.raiseIf(renameError)
  return renamed
end

local findSourceNodeTypeId = function(nodeContent, schema)
  local frontmatter =
    frontmatterUtils.parseFrontmatter(nodeContent.content).frontmatter
  if type(frontmatter.nodeTypeId) == "string" then
    return frontmatter.nodeTypeId
  end
  return schema and schema.nodeTypeId
end

local toFileName = function(space, node)
  local nodeType = node.info.coreTitle ~= nil
    and typeUtils.getNodeTypeById(space.plugin, node.nodeTypeId)
  local title = nodeType
      and createNode.formatNodeName(node.info.coreTitle, nodeType)
    or node.content.fileName
  return importFolderMetadata.sanitizeFileName(title)
end

local createImportPath = function(space, node)
  local originalPath = node.content.filePath
  local folders = { space.importFolderPath }
  if originalPath and originalPath:find("/", 1, true) then
    local sourceFolder = importFolderMetadata.sanitizePathForImport(
      workspace.getParentPath(originalPath)
    )
    if sourceFolder ~= "" then
      table.insert(folders, sourceFolder)
    end
  end
  local filePath = findFreeImportPath(
    space.plugin,
    table.concat(folders, "/") .. "/" .. node.fileName .. MARKDOWN_SUFFIX,
    node.importedFromRid
  )
  local _, folderError =
    workspace.createFolder(space.plugin, workspace.getParentPath(filePath))
  errors.raiseIf(folderError)
  return filePath
end

local importAttachments = function(space, node, file)
  local result = importAssets.importAssetsForNode({
    plugin = space.plugin,
    client = space.client,
    spaceId = space.spaceId,
    nodeInstanceId = node.nodeInstanceId,
    importBasePath = space.importFolderPath,
    targetMarkdownFile = file,
    originalNodePath = node.content.filePath,
  })
  local content = workspace.read(file) or ""
  local updatedContent = assetLinks.updateMarkdownAssetLinks({
    plugin = space.plugin,
    content = content,
    oldPathToNewPath = result.pathMapping,
    targetFile = file,
    originalNodePath = node.content.filePath,
  })
  if updatedContent == content then
    return
  end
  local stat = workspace.stat(file) or {}
  errors.raiseIf(workspace.process(file, function()
    return updatedContent
  end).error)
  fileUtils.setFileTimes(
    file.absolutePath,
    { ctime = stat.ctime, mtime = date.now() }
  )
end

local readRemoteNode = function(space, importable)
  local nodeInstanceId = importable.nodeInstanceId
  local content = fetchNodeContentForImport({
    client = space.client,
    spaceId = space.spaceId,
    nodeInstanceId = nodeInstanceId,
  })
  if not content then
    return nil
  end
  local info = space.nodeImportInfoByInstance[nodeInstanceId] or {}
  local sourceNodeTypeId = findSourceNodeTypeId(content, info.schema)
  if sourceNodeTypeId == nil then
    console.error(
      string.format(
        "Error processing file content for node %s:",
        nodeInstanceId
      ),
      "importedNode missing sourceNodeTypeId"
    )
    return nil
  end
  return {
    nodeInstanceId = nodeInstanceId,
    content = content,
    info = info,
    nodeTypeId = nodeTypeMapping.mapNodeTypeIdToLocal({
      plugin = space.plugin,
      client = space.client,
      sourceSpaceId = space.spaceId,
      sourceSpaceUri = space.spaceUri,
      sourceSpaceName = space.spaceName,
      sourceNodeTypeId = sourceNodeTypeId,
    }),
  }
end

---@param space ImportedSpace
---@param importable ImportableNode
---@return boolean
function M.importNode(space, importable)
  local plugin, nodeInstanceId = space.plugin, importable.nodeInstanceId
  local importedFromRid =
    rid.spaceUriAndLocalIdToRid(space.spaceUri, nodeInstanceId, "note")
  local existingFile = space.importedFiles[importedFromRid]
    or space.queryEngine:findExistingImportedFile(
      nodeInstanceId,
      importedFromRid
    )
  local node = readRemoteNode(space, importable)
  if not node then
    return false
  end
  node.importedFromRid = importedFromRid
  node.fileName = toFileName(space, node)

  local file = processFileContent({
    plugin = plugin,
    importedFromRid = importedFromRid,
    rawContent = node.content.content,
    filePath = existingFile and existingFile.path
      or createImportPath(space, node),
    importedCreatedAt = importable.createdAt or node.content.createdAt,
    importedModifiedAt = importable.modifiedAt or node.content.modifiedAt,
    authorId = node.content.authorId,
    nodeInstanceId = nodeInstanceId,
    nodeTypeId = node.nodeTypeId,
  })
  importAttachments(space, node, file)

  if existingFile and file.basename ~= node.fileName then
    file = renameToTitle(plugin, file, {
      sanitizedFileName = node.fileName,
      importFolderPath = space.importFolderPath,
    })
  end
  space.importedFiles[importedFromRid] = file
  return true
end

return M
