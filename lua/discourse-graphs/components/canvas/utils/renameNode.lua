local canvasOperations =
  require("discourse-graphs.components.canvas.utils.canvasOperations")
local discourseNodeShapeUtils =
  require("discourse-graphs.components.canvas.shapes.discourseNodeShapeUtils")
local fileManager = require("discourse-graphs.utils.fileManager")
local jsString = require("discourse-graphs.utils.jsString")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local typeUtils = require("discourse-graphs.utils.typeUtils")
local workspace = require("discourse-graphs.utils.workspace")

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
  if
    not workspace.exists(vim.fs.joinpath(plugin.workspacePath, folderPath))
  then
    local _, folderError = workspace.createFolder(plugin, folderPath)
    if folderError then
      error(folderError, 0)
    end
  end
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
  lazyRequire.need("components.ModifyNodeModal").open({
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
