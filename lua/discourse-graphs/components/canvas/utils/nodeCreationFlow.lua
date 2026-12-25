local canvasOperations =
  require("discourse-graphs.components.canvas.utils.canvasOperations")
local console = require("discourse-graphs.utils.console")
local createNode = require("discourse-graphs.utils.createNode")
local errors = require("discourse-graphs.utils.errors")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local relationJsonUtils =
  require("discourse-graphs.components.canvas.utils.relationJsonUtils")
local showToast =
  require("discourse-graphs.components.canvas.utils.toastUtils").showToast

local M = {}

---@class CreateNodeAtParams
---@field plugin DiscourseGraphPlugin
---@field canvasFile TFile
---@field initialNodeType? DiscourseNode
---@field onChange? fun(shapeId: string)

local showFailure = function(err)
  console.error("Error creating discourse node:", err)
  showToast({
    severity = "error",
    title = "Failed to create node",
    description = string.format(
      "Could not create discourse node: %s",
      errors.message(err)
    ),
  })
end

local getNodeFile = function(plugin, submitted)
  if submitted.selectedExistingNode then
    return submitted.selectedExistingNode
  end
  local file = createNode.createDiscourseNode({
    plugin = plugin,
    nodeType = submitted.nodeType,
    text = submitted.title,
  })
  if not file then
    error(errors.new("unknown", "Failed to get discourse node file"), 0)
  end
  return file
end

local createShape = function(params, submitted, file)
  local result = canvasOperations.createDiscourseNodeShape({
    plugin = params.plugin,
    canvasFile = params.canvasFile,
    nodeFile = file,
    nodeType = submitted.nodeType,
  })
  if result.error then
    showFailure(result.error)
    return
  end
  if params.onChange then
    params.onChange(result.shapeId)
  end
end

local createNodeOnCanvas = function(params, submitted)
  local file = getNodeFile(params.plugin, submitted)
  relationJsonUtils.addRelationIfRequested(params.plugin, file, {
    relationshipId = submitted.relationshipId,
    relationshipTargetFile = submitted.relationshipTargetFile,
  }, function(relationError)
    if relationError then
      showFailure(relationError)
      return
    end
    createShape(params, submitted, file)
  end)
end

---@param params CreateNodeAtParams
function M.openCreateDiscourseNodeAt(params)
  lazyRequire.need("components.ModifyNodeModal").open({
    plugin = params.plugin,
    nodeTypes = params.plugin.settings.nodeTypes,
    initialNodeType = params.initialNodeType,
    currentFile = params.canvasFile,
    onSubmit = function(submitted)
      local ok, err = pcall(createNodeOnCanvas, params, submitted)
      if not ok then
        showFailure(err)
      end
    end,
  })
end

return M
