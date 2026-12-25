local console = require("discourse-graphs.utils.console")
local decorateTitle = require("discourse-graphs.utils.decorateTitle")
local editorUtils = require("discourse-graphs.utils.editor")
local errors = require("discourse-graphs.utils.errors")
local extractContentFromTitle = require(
  "discourse-graphs.utils.extractContentFromTitle"
).extractContentFromTitle
local fileManager = require("discourse-graphs.utils.fileManager")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local getDiscourseNodeFormatInnerExpression = require(
  "discourse-graphs.utils.getDiscourseNodeFormatExpression"
).getDiscourseNodeFormatInnerExpression
local jsString = require("discourse-graphs.utils.jsString")
local metadataCache = require("discourse-graphs.utils.metadataCache")
local notice = require("discourse-graphs.utils.notice").notice
local templates = require("discourse-graphs.utils.templates")
local checkInvalidChars =
  require("discourse-graphs.utils.validateNodeType").checkInvalidChars
local uuidv7 = require("discourse-graphs.utils.generateUid").uuidv7
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local INFO_NOTICE_MS = 3000
local ERROR_NOTICE_MS = 5000
local CREATED_NOTICE_MS = 10000

---@class CreateDiscourseNodeFileParams
---@field plugin DiscourseGraphPlugin
---@field formattedNodeName string
---@field nodeType DiscourseNode

---@class CreateDiscourseNodeParams
---@field plugin DiscourseGraphPlugin
---@field nodeType DiscourseNode
---@field text string
---@field editor? Editor

---@class ConvertPageToDiscourseNodeParams
---@field plugin DiscourseGraphPlugin
---@field file TFile
---@field nodeType DiscourseNode
---@field title? string

---@class ModifyDiscourseNodeParams
---@field plugin DiscourseGraphPlugin
---@field file TFile
---@field nodeType DiscourseNode
---@field title string

local removeUnsupportedPlaceholders = function(format)
  return (
    format:gsub(decorateTitle.FORMAT_PLACEHOLDER, function(placeholder)
      if placeholder:lower() == decorateTitle.CONTENT_PLACEHOLDER then
        return placeholder
      end
      return ""
    end)
  )
end

local toWriteError = function(result, file)
  if result.outcome == "written" or result.outcome == "unchanged" then
    return nil
  end
  local message = string.format("Could not write %s", file.path)
  return result.error or errors.new("unreadable", message)
end

local getNodeFolderPath = function(plugin, nodeType)
  local typeFolderPath = jsString.trim(nodeType.folderPath or "")
  if typeFolderPath ~= "" then
    return typeFolderPath
  end
  return jsString.trim(plugin.settings.nodesFolderPath or "")
end

local getFolder = function(path)
  return path:match("^(.*)/[^/]*$") or ""
end

local joinPath = function(folderPath, fileName)
  if folderPath == "" then
    return fileName
  end
  return string.format("%s/%s", folderPath, fileName)
end

local createFolderIfMissing = function(plugin, folderPath)
  if folderPath == "" then
    return nil
  end
  if workspace.exists(vim.fs.joinpath(plugin.workspacePath, folderPath)) then
    return nil
  end
  local _, err = workspace.createFolder(plugin, folderPath)
  return err
end

local setNodeTypeId = function(file, nodeType)
  local result = frontmatterUtils.processFrontMatter(file, function(fm)
    fm.nodeTypeId = nodeType.id
    fm.nodeInstanceId = fm.nodeInstanceId or uuidv7()
  end)
  return toWriteError(result, file)
end

local noticeError = function(prefix, err)
  notice(
    string.format("%s: %s", prefix, errors.message(err)),
    ERROR_NOTICE_MS,
    vim.log.levels.ERROR
  )
end

local writeNodeFile = function(plugin, fileName, nodeType)
  local folderPath = getNodeFolderPath(plugin, nodeType)
  local folderError = createFolderIfMissing(plugin, folderPath)
  if folderError then
    return nil, folderError
  end

  local fullPath = joinPath(folderPath, fileName)
  local newFile, createError = workspace.create(plugin, fullPath, "")
  if not newFile then
    return nil, createError
  end

  local frontmatterError = setNodeTypeId(newFile, nodeType)
  if frontmatterError then
    return nil, frontmatterError
  end
  return newFile, nil
end

---@param text string
---@param nodeType DiscourseNode
---@return string?
function M.formatNodeName(text, nodeType)
  local lines = {}
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    local trimmed = jsString.trim(line)
    if trimmed ~= "" then
      table.insert(lines, trimmed)
    end
  end

  return decorateTitle.decorateTitle(
    removeUnsupportedPlaceholders(nodeType.format),
    table.concat(lines, " ")
  )
end

---@param format string
---@param title string
---@return string
function M.extractNodeContent(format, title)
  local fileNameFormat = jsString.trim(removeUnsupportedPlaceholders(format))
  if fileNameFormat == format then
    return extractContentFromTitle(format, title)
  end

  local inner = getDiscourseNodeFormatInnerExpression(fileNameFormat)
  local expression = string.format("^%s$", (inner:gsub("%s+", "%%s+")))
  local content = jsString.trim(title):match(expression)
  if content == nil then
    return extractContentFromTitle(format, title)
  end
  return jsString.trim(content)
end

---@param params CreateDiscourseNodeFileParams
---@return TFile?
function M.createDiscourseNodeFile(params)
  local plugin, formattedNodeName, nodeType =
    params.plugin, params.formattedNodeName, params.nodeType
  local fileName = string.format("%s.md", formattedNodeName)

  local existingFile =
    metadataCache.getFirstLinkpathDest(plugin, formattedNodeName, "")
  if existingFile then
    notice(
      string.format(
        "File %s already exists at %s",
        formattedNodeName,
        existingFile.path
      ),
      INFO_NOTICE_MS
    )
    return existingFile
  end

  local newFile, err = writeNodeFile(plugin, fileName, nodeType)
  if not newFile then
    console.error("Error creating discourse node:", err)
    noticeError("Error creating node", err)
    return nil
  end

  local template = nodeType.template
  local hasTemplate = type(template) == "string"
    and jsString.trim(template) ~= ""
  if hasTemplate then
    local templateApplied = templates.applyTemplate({
      plugin = plugin,
      targetFile = newFile,
      templateName = template,
      isNewFile = true,
    })
    if not templateApplied then
      notice(
        string.format('Warning: Could not apply template "%s"', template),
        INFO_NOTICE_MS
      )
    end
  end

  notice(
    string.format("Created discourse node: %s", formattedNodeName),
    CREATED_NOTICE_MS
  )

  return newFile
end

---@param params CreateDiscourseNodeParams
---@return TFile?
function M.createDiscourseNode(params)
  local plugin, nodeType, editor = params.plugin, params.nodeType, params.editor
  local formattedNodeName =
    jsString.trim(M.formatNodeName(params.text, nodeType) or "")
  if formattedNodeName == "" then
    return nil
  end

  local isFilenameValid = checkInvalidChars(formattedNodeName)
  if not isFilenameValid.isValid then
    notice(isFilenameValid.error, ERROR_NOTICE_MS)
    return nil
  end

  local newFile = M.createDiscourseNodeFile({
    plugin = plugin,
    formattedNodeName = formattedNodeName,
    nodeType = nodeType,
  })

  if newFile and editor and editorUtils.canReplaceSelection(editor) then
    editorUtils.replaceSelection(
      editor,
      string.format("[[%s]]", formattedNodeName)
    )
  end

  return newFile
end

local moveNodeFile = function(plugin, file, newPath, folderPath)
  if file.path == newPath then
    return file, nil
  end
  local folderError = createFolderIfMissing(plugin, folderPath)
  if folderError then
    return nil, folderError
  end
  return fileManager.renameFile(plugin, file, newPath)
end

local moveAndSetNodeTypeId = function(params, newPath, folderPath)
  local plugin, file = params.plugin, params.file
  local movedFile, moveError = moveNodeFile(plugin, file, newPath, folderPath)
  if not movedFile then
    return moveError
  end
  return setNodeTypeId(movedFile, params.nodeType)
end

local getDestinationPath = function(plugin, file, nodeType, nodeName)
  local folderPath = getNodeFolderPath(plugin, nodeType)
  local fileName = string.format("%s.md", nodeName)
  if folderPath ~= "" then
    return joinPath(folderPath, fileName), folderPath
  end
  return joinPath(getFolder(file.path), fileName), folderPath
end

---@param params ConvertPageToDiscourseNodeParams
---@return string?
function M.describeConversion(params)
  local plugin, file, nodeType = params.plugin, params.file, params.nodeType
  local name = jsString.trim(M.formatNodeName(params.title, nodeType) or "")
  if name == "" then
    return nil
  end
  local newPath = getDestinationPath(plugin, file, nodeType, name)
  if newPath == file.path then
    return nil
  end
  return string.format("Renames %s to %s", file.path, newPath)
end

---@param params ConvertPageToDiscourseNodeParams
---@return boolean
function M.convertPageToDiscourseNode(params)
  local plugin, file, nodeType = params.plugin, params.file, params.nodeType
  local title = params.title
  local hasTitle = type(title) == "string" and title ~= ""
  local formattedNodeName = jsString.trim(
    M.formatNodeName(hasTitle and title or file.basename, nodeType) or ""
  )
  if formattedNodeName == "" then
    notice("Failed to format node name", INFO_NOTICE_MS)
    return false
  end

  local isFilenameValid = checkInvalidChars(formattedNodeName)
  if not isFilenameValid.isValid then
    notice(isFilenameValid.error, ERROR_NOTICE_MS)
    return false
  end

  local newPath, folderPath =
    getDestinationPath(plugin, file, nodeType, formattedNodeName)
  local destinationFile = workspace.getFileByPath(plugin, newPath)
  if destinationFile and destinationFile.path ~= file.path then
    notice(
      string.format(
        "Destination file already exists at %s",
        destinationFile.path
      ),
      ERROR_NOTICE_MS
    )
    return false
  end

  local err = moveAndSetNodeTypeId(params, newPath, folderPath)
  if err then
    console.error("Error converting to discourse node:", err)
    noticeError("Error converting to discourse node", err)
    return false
  end

  notice("Converted page to discourse node", CREATED_NOTICE_MS)
  return true
end

---@param params ModifyDiscourseNodeParams
---@return boolean
function M.modifyDiscourseNode(params)
  local plugin, file, nodeType = params.plugin, params.file, params.nodeType
  local formattedName = jsString.trim(params.title or "")
  if formattedName == "" then
    return false
  end

  local isFilenameValid = checkInvalidChars(formattedName)
  if not isFilenameValid.isValid then
    notice(isFilenameValid.error, ERROR_NOTICE_MS)
    return false
  end

  local newPath, folderPath =
    getDestinationPath(plugin, file, nodeType, formattedName)
  local err = moveAndSetNodeTypeId(params, newPath, folderPath)
  if err then
    noticeError("Error modifying node", err)
    return false
  end
  return true
end

return M
