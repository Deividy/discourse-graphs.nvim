local assetStore =
  require("discourse-graphs.components.canvas.stores.assetStore")
local canvasOperations =
  require("discourse-graphs.components.canvas.utils.canvasOperations")
local canvasRecords =
  require("discourse-graphs.components.canvas.utils.canvasRecords")
local console = require("discourse-graphs.utils.console")
local createNode = require("discourse-graphs.utils.createNode")
local errors = require("discourse-graphs.utils.errors")
local fileManager = require("discourse-graphs.utils.fileManager")
local jsString = require("discourse-graphs.utils.jsString")
local showToast =
  require("discourse-graphs.components.canvas.utils.toastUtils").showToast
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local IMAGE_SHAPE_TYPE = "image"
local RICH_TEXT_SHAPE_TYPES = { text = true, geo = true, note = true }

---@class ConvertToDiscourseNodeParams
---@field plugin DiscourseGraphPlugin
---@field canvasFile TFile
---@field model CanvasModel
---@field shape table
---@field nodeType? DiscourseNode
---@field onChange? fun(shapeId: string)

local getShapeText = function(shape)
  if not RICH_TEXT_SHAPE_TYPES[shape.type] then
    return ""
  end
  local text = canvasRecords.renderPlaintextFromRichText(shape.props.richText)
  return jsString.trim(text)
end

local getImageFileFromShape = function(params)
  local asset = params.model.recordsById[params.shape.props.assetId]
  local src = asset and type(asset.props) == "table" and asset.props.src
  return assetStore.resolveLinkedFileFromSrc({
    plugin = params.plugin,
    canvasFile = params.canvasFile,
    src = src or nil,
  })
end

local embedImageInNode = function(plugin, nodeFile, imageFile)
  local link = fileManager.fileToLinktext(plugin, imageFile, nodeFile.path)
  local result = workspace.append(nodeFile, string.format("\n![[%s]]\n", link))
  if result.error then
    error(result.error, 0)
  end
end

local convertShape = function(params, submitted, imageFile)
  local plugin = params.plugin
  local file = submitted.selectedExistingNode
    or createNode.createDiscourseNode({
      plugin = plugin,
      nodeType = submitted.nodeType,
      text = submitted.title,
    })
  if not file then
    error(errors.new("unknown", "Failed to create discourse node file"), 0)
  end
  if imageFile then
    embedImageInNode(plugin, file, imageFile)
  end

  local result = canvasOperations.createDiscourseNodeShape({
    plugin = plugin,
    canvasFile = params.canvasFile,
    nodeFile = file,
    nodeType = submitted.nodeType,
    replacedShapeId = params.shape.id,
  })
  if result.error then
    error(result.error, 0)
  end
  return result.shapeId
end

local openModal = function(params, options)
  require("discourse-graphs.components.ModifyNodeModal").open({
    plugin = params.plugin,
    nodeTypes = params.plugin.settings.nodeTypes,
    initialNodeType = params.nodeType,
    initialTitle = options.initialTitle,
    onSubmit = function(submitted)
      local ok, shapeId =
        pcall(convertShape, params, submitted, options.imageFile)
      if not ok then
        console.error(options.errorMessage, shapeId)
        error(shapeId, 0)
      end
      showToast({
        severity = "success",
        title = "Shape Converted",
        description = string.format(
          "Converted %s to %s",
          options.kind,
          submitted.nodeType.name
        ),
      })
      if params.onChange then
        params.onChange(shapeId)
      end
    end,
  })
end

local convertTextBearingShapeToNode = function(params)
  local text = getShapeText(params.shape)
  if text == "" then
    showToast({
      severity = "warning",
      title = "Cannot Convert",
      description = "Shape has no text to convert",
    })
    return
  end
  openModal(params, {
    kind = "shape",
    initialTitle = text,
    errorMessage = "Error creating node from shape text:",
  })
end

---@param params ConvertToDiscourseNodeParams
function M.convertToDiscourseNode(params)
  local shapeType = params.shape.type
  if shapeType == IMAGE_SHAPE_TYPE then
    openModal(params, {
      kind = "image",
      initialTitle = "",
      imageFile = getImageFileFromShape(params),
      errorMessage = "Error creating node from image:",
    })
    return
  end
  if RICH_TEXT_SHAPE_TYPES[shapeType] then
    convertTextBearingShapeToNode(params)
    return
  end
  showToast({
    severity = "warning",
    title = "Cannot Convert",
    description = "Only shapes with text or images can be converted",
  })
end

return M
