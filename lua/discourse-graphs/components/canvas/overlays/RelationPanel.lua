local assetStore =
  require("discourse-graphs.components.canvas.stores.assetStore")
local canvasOperations =
  require("discourse-graphs.components.canvas.utils.canvasOperations")
local console = require("discourse-graphs.utils.console")
local discourseNodeShapeUtils =
  require("discourse-graphs.components.canvas.shapes.discourseNodeShapeUtils")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local relationShape =
  require("discourse-graphs.components.canvas.shapes.DiscourseRelationShape")
local relationTypeUtils =
  require("discourse-graphs.components.canvas.utils.relationTypeUtils")
local relationUtils =
  require("discourse-graphs.components.canvas.utils.relationUtils")
local relationsStore = require("discourse-graphs.utils.relationsStore")
local showToast =
  require("discourse-graphs.components.canvas.utils.toastUtils").showToast
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

local PANEL_TITLE = "Context"

---@class GroupedRelation
---@field key string
---@field label string
---@field isSource boolean
---@field relationTypeId string
---@field linkedFiles TFile[]

---@class RelationPanelParams
---@field plugin DiscourseGraphPlugin
---@field canvasFile TFile
---@field model CanvasModel
---@field nodeShape table
---@field onChange? fun()

local getRelationCounterpartId = function(relation, nodeInstanceId, isSource)
  if isSource then
    return relation.source == nodeInstanceId and relation.destination or nil
  end
  return relation.destination == nodeInstanceId and relation.source or nil
end

local addLinkedFiles = function(plugin, group, relations, nodeInstanceId)
  for _, relation in ipairs(relations) do
    local otherId = relation.type == group.relationTypeId
      and getRelationCounterpartId(relation, nodeInstanceId, group.isSource)
    local file = otherId
      and relationsStore.getFileForNodeInstanceId(plugin, otherId)
    local isListed = file
      and vim.iter(group.linkedFiles):any(function(linked)
        return linked.path == file.path
      end)
    if file and not isListed then
      table.insert(group.linkedFiles, file)
    end
  end
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return GroupedRelation[]
function M.computeRelations(plugin, file)
  local nodeTypeId = discourseNodeShapeUtils.getNodeTypeIdFromFrontmatter(
    discourseNodeShapeUtils.getFrontmatterForFile(plugin, file)
  )
  if not nodeTypeId or nodeTypeId == "" then
    return {}
  end
  local nodeInstanceId = relationsStore.getNodeInstanceIdForFile(plugin, file)
  if not nodeInstanceId then
    return {}
  end

  local relations =
    relationsStore.getRelationsForNodeInstanceId(plugin, nodeInstanceId)
  local settings = plugin.settings
  local groups, groupsByKey = {}, {}
  local acceptedRelations =
    vim.tbl_filter(typeUtils.isAcceptedSchema, settings.discourseRelations)
  local collect = function(relationType, typeLevelRelation)
    local isSource = typeLevelRelation.sourceId == nodeTypeId
    local key = string.format("%s-%s", relationType.id, isSource)
    if groupsByKey[key] then
      return
    end
    local group = {
      key = key,
      label = isSource and relationType.label or relationType.complement,
      isSource = isSource,
      relationTypeId = relationType.id,
      linkedFiles = {},
    }
    groupsByKey[key] = group
    addLinkedFiles(plugin, group, relations, nodeInstanceId)
    if #group.linkedFiles > 0 then
      table.insert(groups, group)
    end
  end
  for _, relationType in
    ipairs(vim.tbl_filter(typeUtils.isAcceptedSchema, settings.relationTypes))
  do
    for _, relation in ipairs(acceptedRelations) do
      local isMatch = relation.relationshipTypeId == relationType.id
        and (
          relation.sourceId == nodeTypeId
          or relation.destinationId == nodeTypeId
        )
      if isMatch then
        collect(relationType, relation)
      end
    end
  end
  return groups
end

local findNodeShapeForFile = function(params, file)
  local blockRefId = assetStore.findBlockRefForFile({
    plugin = params.plugin,
    canvasFile = params.canvasFile,
    targetFile = file,
  })
  if not blockRefId then
    return nil
  end
  return vim.iter(vim.tbl_values(params.model.recordsById)):find(function(shape)
    return relationTypeUtils.isDiscourseNodeShape(shape)
      and assetStore.extractBlockRefId(shape.props.src) == blockRefId
  end)
end

---@param params RelationPanelParams
---@param targetFile TFile
---@param relationTypeId string
---@return table?
function M.checkExistingRelation(params, targetFile, relationTypeId)
  local target = findNodeShapeForFile(params, targetFile)
  if not target then
    return nil
  end
  local nodeId = params.nodeShape.id
  local isConnection = function(shape)
    local isSameType = shape.type == relationShape.DISCOURSE_RELATION_SHAPE_TYPE
      and shape.props.relationTypeId == relationTypeId
    if not isSameType then
      return false
    end
    local bindings = relationUtils.getArrowBindings(params.model, shape)
    local startId = bindings.start and bindings.start.toId
    local endId = bindings["end"] and bindings["end"].toId
    return (startId == nodeId and endId == target.id)
      or (startId == target.id and endId == nodeId)
  end
  return vim.iter(vim.tbl_values(params.model.recordsById)):find(isConnection)
end

local notifyChange = function(params)
  if params.onChange then
    params.onChange()
  end
end

---@param params RelationPanelParams
---@param currentFile TFile
---@param targetFile TFile
---@param group GroupedRelation
function M.handleCreateRelationTo(params, currentFile, targetFile, group)
  local plugin = params.plugin
  local sourceFile = group.isSource and currentFile or targetFile
  local destFile = group.isSource and targetFile or currentFile
  local sourceId = relationsStore.getNodeInstanceIdForFile(plugin, sourceFile)
  local destId = relationsStore.getNodeInstanceIdForFile(plugin, destFile)
  if not sourceId or not destId then
    M.showUnresolvedNodesToast()
    return
  end

  local relation, addError = relationsStore.addRelation(plugin, {
    type = group.relationTypeId,
    source = sourceId,
    destination = destId,
  })
  local result = canvasOperations.addRelatedNodeShape({
    plugin = plugin,
    canvasFile = params.canvasFile,
    nodeShapeId = params.nodeShape.id,
    targetFile = targetFile,
    relationTypeId = group.relationTypeId,
    isSource = group.isSource,
    relationInstanceId = relation and relation.id,
  })
  notifyChange(params)
  if addError or result.error then
    console.error("Failed to create relation to file", addError or result.error)
    showToast({
      severity = "error",
      title = "Failed to create relation",
      description = "Could not create relation to file",
    })
  end
end

function M.showUnresolvedNodesToast()
  showToast({
    severity = "error",
    title = "Could not resolve nodes",
    description = "Could not resolve node instance IDs for the selected files.",
  })
end

local removeRelationShape = function(params, shape)
  local result = canvasOperations.removeShape({
    plugin = params.plugin,
    canvasFile = params.canvasFile,
    shapeId = shape.id,
  })
  notifyChange(params)
  if result.error then
    console.error("Failed to delete relation", result.error)
    showToast({
      severity = "error",
      title = "Failed to delete relation",
      description = "Could not delete relation",
    })
  end
end

local listEntries = function(params, groups)
  local entries = {}
  for _, group in ipairs(groups) do
    for _, file in ipairs(group.linkedFiles) do
      table.insert(entries, {
        group = group,
        file = file,
        existing = M.checkExistingRelation(params, file, group.relationTypeId),
      })
    end
  end
  return entries
end

local formatEntry = function(entry)
  return string.format(
    "%s %s: %s (%s)",
    entry.group.isSource and "→" or "←",
    entry.group.label,
    entry.file.basename,
    entry.existing and "Remove this relation from canvas"
      or "Add this relation to canvas"
  )
end

---@param params RelationPanelParams
function M.open(params)
  local src = params.nodeShape.props.src
  if type(src) ~= "string" or src == "" then
    notice("This node is not linked to a file.")
    return
  end
  local currentFile = assetStore.resolveLinkedFileFromSrc({
    plugin = params.plugin,
    canvasFile = params.canvasFile,
    src = src,
  })
  if not currentFile then
    notice("Linked file not found.")
    return
  end
  local entries =
    listEntries(params, M.computeRelations(params.plugin, currentFile))
  if #entries == 0 then
    notice("No relations found.")
    return
  end
  picker.select(entries, {
    prompt = PANEL_TITLE,
    formatItem = formatEntry,
  }, function(entry)
    if not entry then
      return
    end
    if entry.existing then
      removeRelationShape(params, entry.existing)
      return
    end
    M.handleCreateRelationTo(params, currentFile, entry.file, entry.group)
  end)
end

return M
