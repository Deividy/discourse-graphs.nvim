local canvasOperations =
  require("discourse-graphs.canvas.document.canvasOperations")
local discourseNodeShapeUtils =
  require("discourse-graphs.canvas.shapes.discourseNodeShapeUtils")
local errors = require("discourse-graphs.lib.errors")
local fileManager = require("discourse-graphs.host.fileManager")
local fileUtils = require("discourse-graphs.host.file")
local jsString = require("discourse-graphs.lib.jsString")
local typeUtils = require("discourse-graphs.schema.typeUtils")

local M = {}

---@class RenameNodeParams
---@field plugin DiscourseGraphPlugin
---@field canvasFile TFile
---@field shapeId string
---@field file TFile
---@field onChange? fun(shapeId: string)

local getFolderPath = function(plugin, nodeType, file)
  local typeFolder = jsString.trim(nodeType and nodeType.folderPath or "")
  local folderPath = typeFolder ~= "" and typeFolder
    or jsString.trim(plugin.settings.nodesFolderPath or "")
  if folderPath == "" then
    local parent = vim.fs.dirname(file.path)
    return parent ~= "." and parent or ""
  end
  local _, folderError = fileUtils.checkAndCreateFolder(plugin, folderPath)
  errors.raiseIf(folderError)
  return folderPath
end

local renameNode = function(params, nodeType, submitted)
  local plugin, file = params.plugin, submitted.initialFile
  local formattedName = jsString.trim(submitted.title)
  if not file or formattedName == "" then
    return
  end
  local folderPath = getFolderPath(plugin, nodeType, file)
  local newPath = string.format("%s.md", formattedName)
  if folderPath ~= "" then
    newPath = string.format("%s/%s", folderPath, newPath)
  end
  local newFile, renameError = fileManager.renameFile(plugin, file, newPath)
  if not newFile then
    error(renameError, 0)
  end

  local result = canvasOperations.updateShape({
    plugin = plugin,
    canvasFile = params.canvasFile,
    shapeId = params.shapeId,
    change = function(shape)
      shape.props.title = formattedName
    end,
  })
  local isLocked = result.error
    and result.error.message == canvasOperations.LOCKED_SHAPE_MESSAGE
  if result.error and not isLocked then
    error(result.error, 0)
  end
  if params.onChange then
    params.onChange(params.shapeId)
  end
end

---@param params RenameNodeParams
function M.openRenameNode(params)
  local plugin = params.plugin
  local nodeTypeId = discourseNodeShapeUtils.getNodeTypeIdFromFrontmatter(
    discourseNodeShapeUtils.getFrontmatterForFile(plugin, params.file)
  )
  local nodeType = nodeTypeId and typeUtils.getNodeTypeById(plugin, nodeTypeId)
  require("discourse-graphs.nodes.ModifyNodeModal").open({
    plugin = plugin,
    nodeTypes = plugin.settings.nodeTypes,
    initialFile = params.file,
    initialNodeType = nodeType or nil,
    onSubmit = function(submitted)
      renameNode(params, nodeType, submitted)
    end,
  })
end

return M
