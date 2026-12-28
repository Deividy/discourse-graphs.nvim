local addToCanvas = require("discourse-graphs.canvas.actions.addToCanvas")
local arrowConversion =
  require("discourse-graphs.canvas.actions.convertArrowToDiscourseRelation")
local assetStore = require("discourse-graphs.canvas.document.assetStore")
local canvasOperations =
  require("discourse-graphs.canvas.document.canvasOperations")
local canvasRecords = require("discourse-graphs.canvas.document.canvasRecords")
local nodeConversion =
  require("discourse-graphs.canvas.actions.convertToDiscourseNode")
local nodeCreationFlow =
  require("discourse-graphs.canvas.actions.nodeCreationFlow")
local nodeRenaming = require("discourse-graphs.canvas.actions.renameNode")
local openCanvases = require("discourse-graphs.canvas.view.openCanvases")
local picker = require("discourse-graphs.ui.picker")
local RelationPanel = require("discourse-graphs.canvas.overlays.RelationPanel")
local showToast =
  require("discourse-graphs.canvas.overlays.toastUtils").showToast
local TextLinkDialog =
  require("discourse-graphs.canvas.overlays.TextLinkDialog")
local tldraw = require("discourse-graphs.canvas.document.tldraw")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local ARROW_SHAPE_TYPE = "arrow"
local OPEN_NODE_FAILED_TITLE = "Cannot open node"

---@param params { plugin: DiscourseGraphPlugin, canvasFile: TFile, shapeId: string }
---@return WriteResult
function M.removeShapeFromCanvas(params)
  local result = canvasOperations.removeShape({
    plugin = params.plugin,
    canvasFile = params.canvasFile,
    shapeId = params.shapeId,
  })
  addToCanvas.reportResult(result)
  openCanvases.refresh(params.canvasFile)
  return result
end

local openNode = function(item)
  if item.file then
    vim.cmd.vsplit(vim.fn.fnameescape(item.file.absolutePath))
    return
  end
  local hasBlockRef = assetStore.extractBlockRefId(item.shape.props.src) ~= nil
  showToast({
    severity = "error",
    title = OPEN_NODE_FAILED_TITLE,
    description = hasBlockRef and "Linked file not found"
      or "No valid block reference found",
  })
end

---@param view TldrawViewState
function M.openItem(view)
  local item = openCanvases.getItemUnderCursor(view)
  if not item then
    return
  end
  if item.kind == "node" then
    openNode(item)
    return
  end
  local url = TextLinkDialog.readLinkUrl(item.shape)
  if url ~= "" then
    vim.ui.open(url)
  end
end

---@param view TldrawViewState
function M.removeItem(view)
  local item = openCanvases.getItemUnderCursor(view)
  if not item then
    return
  end
  M.removeShapeFromCanvas({
    plugin = view.plugin,
    canvasFile = view.file,
    shapeId = item.id,
  })
end

local makeOnChange = function(view)
  return function(shapeId)
    openCanvases.showChange(view.file, shapeId)
  end
end

---@param view TldrawViewState
function M.createNode(view)
  nodeCreationFlow.openCreateDiscourseNodeAt({
    plugin = view.plugin,
    canvasFile = view.file,
    onChange = makeOnChange(view),
  })
end

local readModel = function(view)
  local content = workspace.read(view.file)
  local fileState = content and tldraw.parseCanvasFileState(content)
  return fileState and canvasRecords.makeModel(fileState.data) or nil
end

local findStoredItem = function(view)
  local item = openCanvases.getItemUnderCursor(view)
  local model = item and readModel(view)
  local shape = model and model.recordsById[item.id]
  if not shape then
    return nil
  end
  return { shape = shape, model = model, kind = item.kind }
end

local convertArrow = function(view, shape, model)
  local arrow = { plugin = view.plugin, model = model, arrowId = shape.id }
  local convertTo = function(relationTypeId)
    arrowConversion.convertArrowToDiscourseRelation({
      plugin = view.plugin,
      canvasFile = view.file,
      model = model,
      arrowId = shape.id,
      relationTypeId = relationTypeId,
      onChange = makeOnChange(view),
    })
  end
  local relationTypes = arrowConversion.getValidRelationTypesForArrow(arrow)
  if #relationTypes == 0 then
    convertTo("")
    return
  end
  picker.select(relationTypes, {
    prompt = "Convert to relation",
    formatItem = function(relationType)
      return relationType.label
    end,
  }, function(relationType)
    if relationType then
      convertTo(relationType.id)
    end
  end)
end

---@param view TldrawViewState
function M.convertItem(view)
  local item = findStoredItem(view)
  if not item then
    return
  end
  if item.shape.type == ARROW_SHAPE_TYPE then
    convertArrow(view, item.shape, item.model)
    return
  end
  nodeConversion.convertToDiscourseNode({
    plugin = view.plugin,
    canvasFile = view.file,
    model = item.model,
    shape = item.shape,
    onChange = makeOnChange(view),
  })
end

---@param view TldrawViewState
function M.editLink(view)
  local item = findStoredItem(view)
  if not item then
    return
  end
  TextLinkDialog.open({
    plugin = view.plugin,
    canvasFile = view.file,
    shape = item.shape,
    onChange = makeOnChange(view),
  })
end

---@param view TldrawViewState
function M.openRelations(view)
  local item = findStoredItem(view)
  if not item or item.kind ~= "node" then
    return
  end
  RelationPanel.open({
    plugin = view.plugin,
    canvasFile = view.file,
    model = item.model,
    nodeShape = item.shape,
    onChange = makeOnChange(view),
  })
end

---@param view TldrawViewState
function M.renameNode(view)
  local item = openCanvases.getItemUnderCursor(view)
  if not item or not item.file then
    return
  end
  nodeRenaming.openRenameNode({
    plugin = view.plugin,
    canvasFile = view.file,
    shapeId = item.id,
    file = item.file,
    onChange = makeOnChange(view),
  })
end

---@param view TldrawViewState
function M.addLink(view)
  picker.input({ prompt = "Add link to canvas: " }, function(url)
    if not url or url == "" then
      return
    end
    addToCanvas.addUrlToCanvas({
      plugin = view.plugin,
      canvasFile = view.file,
      url = vim.trim(url),
    })
  end)
end

return M
