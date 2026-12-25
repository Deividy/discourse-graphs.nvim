local date = require("discourse-graphs.utils.date")
local generateUid = require("discourse-graphs.utils.generateUid").generateUid
local ImportedSchemaMeta =
  require("discourse-graphs.components.ImportedSchemaMeta")
local json = require("discourse-graphs.utils.json")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local scratchView = require("discourse-graphs.components.scratchView")
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

local LIST = "discourseRelations"
local ACCEPTED_STATUS = "accepted"
local ACCEPT_TEXT = "Accept this relation triplet from %s to create "
  .. "instances of this relation"
local DUPLICATE_RELATION_ERROR = "Duplicate relation"
local NEW_RELATION_KEYS = {
  "id",
  "sourceId",
  "destinationId",
  "relationshipTypeId",
  "created",
  "modified",
}

---@class RelationFieldConfig
---@field key "sourceId" | "relationshipTypeId" | "destinationId"
---@field label string
---@field prompt string
---@field optionsKey "nodeTypes" | "relationTypes"

---@type RelationFieldConfig[]
M.FIELD_CONFIG_ARRAY = {
  {
    key = "sourceId",
    label = "Source",
    prompt = "Source Node Type",
    optionsKey = "nodeTypes",
  },
  {
    key = "relationshipTypeId",
    label = "Relation",
    prompt = "Relation Type",
    optionsKey = "relationTypes",
  },
  {
    key = "destinationId",
    label = "Target",
    prompt = "Target Node Type",
    optionsKey = "nodeTypes",
  },
}

local findById = function(items, id)
  for index, item in ipairs(items) do
    if item.id == id then
      return item, index
    end
  end
  return nil, nil
end

local isImported = function(relation)
  return typeUtils.getImportInfo(relation.importedFromRid).isImported
end

local isCompleteRelation = function(relation)
  for _, fieldConfig in ipairs(M.FIELD_CONFIG_ARRAY) do
    local value = relation[fieldConfig.key]
    if value == nil or value == "" then
      return false
    end
  end
  return true
end

local dropIncompleteLocalRelations = function(relations)
  return vim.tbl_filter(function(relation)
    return isImported(relation) or isCompleteRelation(relation)
  end, relations)
end

---@param relations DiscourseRelation[]
---@return table<string, string>
function M.getRelationErrors(relations)
  local errorsById, seenIds = {}, {}
  for _, relation in ipairs(vim.tbl_filter(isCompleteRelation, relations)) do
    local key = string.format(
      "%s-%s-%s",
      relation.relationshipTypeId,
      relation.sourceId,
      relation.destinationId
    )
    local previousId = seenIds[key]
    if previousId then
      errorsById[relation.id] = DUPLICATE_RELATION_ERROR
      errorsById[previousId] = DUPLICATE_RELATION_ERROR
    end
    seenIds[key] = relation.id
  end
  return errorsById
end

local saveSettings = function(context)
  local state = context.useList(LIST)
  state.errors = M.getRelationErrors(state.items)
  if next(state.errors) then
    context.refresh()
    return
  end

  local persisted, importedRelations = {}, {}
  for _, relation in ipairs(dropIncompleteLocalRelations(state.items)) do
    table.insert(
      isImported(relation) and importedRelations or persisted,
      relation
    )
  end
  context.persistList(LIST, vim.list_extend(persisted, importedRelations))
end

local handleRelationChange = function(context, id, field, value)
  local items = context.useList(LIST).items
  local relation, index = findById(items, id)
  if not relation then
    return
  end
  local updated = json.copy(relation)
  updated[field] = value
  updated.modified = date.now()
  items[index] = updated
  saveSettings(context)
end

local OPTION_LABELS = {
  nodeTypes = function(nodeType)
    return nodeType.name
  end,
  relationTypes = function(relationType)
    return string.format("%s / %s", relationType.label, relationType.complement)
  end,
}

local getOptions = function(context, relation, fieldConfig)
  local options = context.plugin.settings[fieldConfig.optionsKey]
  if fieldConfig.optionsKey ~= "relationTypes" or isImported(relation) then
    return options
  end
  return vim.tbl_filter(typeUtils.isAcceptedSchema, options)
end

local editField = function(context, relation, fieldConfig, onDone)
  local options = { { id = "", label = fieldConfig.prompt } }
  for _, item in ipairs(getOptions(context, relation, fieldConfig)) do
    table.insert(options, {
      id = item.id,
      label = OPTION_LABELS[fieldConfig.optionsKey](item),
    })
  end
  picker.select(options, {
    prompt = fieldConfig.prompt,
    formatItem = function(option)
      return option.label
    end,
  }, function(option)
    if not option then
      return
    end
    if option.id ~= relation[fieldConfig.key] then
      handleRelationChange(context, relation.id, fieldConfig.key, option.id)
    end
    if onDone then
      onDone()
    end
  end)
end

local getDeleteMessage = function(context, relation)
  local sourceNode =
    findById(context.plugin.settings.nodeTypes, relation.sourceId)
  local targetNode =
    findById(context.plugin.settings.nodeTypes, relation.destinationId)
  local relationType =
    findById(context.plugin.settings.relationTypes, relation.relationshipTypeId)
  if not sourceNode or not targetNode or not relationType then
    return "Are you sure you want to delete this relation?"
  end
  return string.format(
    'Are you sure you want to delete the relation between "%s" and "%s" (%s)?',
    sourceNode.name,
    targetNode.name,
    relationType.label
  )
end

local confirmDeleteRelation = function(context, relation)
  picker.confirm({
    title = "Delete relation",
    message = getDeleteMessage(context, relation),
  }, function()
    local state = context.useList(LIST)
    state.items = vim.tbl_filter(function(candidate)
      return candidate.id ~= relation.id
    end, state.items)
    context.persistList(LIST, dropIncompleteLocalRelations(state.items))
    notice("Relation deleted")
  end)
end

local acceptRelationType = function(settings, relationTypeId)
  local relationType, index = findById(settings.relationTypes, relationTypeId)
  if not relationType or not typeUtils.isProvisionalSchema(relationType) then
    return
  end
  local accepted = json.copy(relationType)
  accepted.status = ACCEPTED_STATUS
  settings.relationTypes[index] = accepted
end

local acceptRelation = function(context, relation)
  if not typeUtils.isProvisionalSchema(relation) then
    return
  end
  local items = context.useList(LIST).items
  local _, index = findById(items, relation.id)
  if not index then
    return
  end
  local accepted = json.copy(items[index])
  accepted.status = ACCEPTED_STATUS
  items[index] = accepted
  acceptRelationType(context.plugin.settings, accepted.relationshipTypeId)
  context.persistList(LIST, dropIncompleteLocalRelations(items))
end

local getFieldValue = function(context, relation, fieldConfig)
  local item = findById(
    getOptions(context, relation, fieldConfig),
    relation[fieldConfig.key]
  )
  return item and OPTION_LABELS[fieldConfig.optionsKey](item)
    or fieldConfig.prompt
end

local getRowData = function(context, relation)
  return {
    delete = function()
      confirmDeleteRelation(context, relation)
    end,
    accept = function()
      acceptRelation(context, relation)
    end,
  }
end

local addRelation = function(rows, context, relation)
  local data = getRowData(context, relation)
  local values = vim.tbl_map(function(fieldConfig)
    return getFieldValue(context, relation, fieldConfig)
  end, M.FIELD_CONFIG_ARRAY)
  table.insert(rows, {
    text = "  " .. table.concat(values, "  →  "),
    highlight = scratchView.HIGHLIGHTS.accent,
    data = data,
  })
  for index, fieldConfig in ipairs(M.FIELD_CONFIG_ARRAY) do
    local fieldData = getRowData(context, relation)
    fieldData.activate = function()
      if not isImported(relation) then
        editField(context, relation, fieldConfig)
      end
    end
    table.insert(rows, {
      text = scratchView.formatField({
        label = fieldConfig.label,
        value = values[index],
        indent = 6,
      }),
      data = fieldData,
    })
  end
  local message = context.useList(LIST).errors[relation.id]
  if message then
    table.insert(rows, {
      text = "    " .. message,
      highlight = scratchView.HIGHLIGHTS.error,
      data = data,
    })
  end
  ImportedSchemaMeta.addRows(rows, {
    plugin = context.plugin,
    schema = relation,
    acceptText = ACCEPT_TEXT,
    data = data,
  })
  table.insert(rows, { text = "" })
end

local addGroup = function(rows, context, heading, discourseRelations)
  if heading and #discourseRelations > 0 then
    table.insert(rows, {
      text = "  " .. heading,
      highlight = scratchView.HIGHLIGHTS.heading,
    })
  end
  for _, relation in ipairs(discourseRelations) do
    addRelation(rows, context, relation)
  end
end

local getMissingTypesMessage = function(settings)
  if #settings.nodeTypes == 0 then
    return "You need to create some node types first."
  end
  if #settings.relationTypes == 0 then
    return "You need to create some relation types first."
  end
  return nil
end

---@param context SettingsContext
---@return ScratchRow[]
function M.getRows(context)
  local missingTypesMessage = getMissingTypesMessage(context.plugin.settings)
  if missingTypesMessage then
    return { { text = "  " .. missingTypesMessage } }
  end

  local groups = typeUtils.groupByImportSource(context.useList(LIST).items)
  local rows = {}
  addGroup(
    rows,
    context,
    groups.showLocalHeading and "Local" or nil,
    groups["local"]
  )
  table.insert(rows, {
    text = "  <Add relation>",
    highlight = scratchView.HIGHLIGHTS.accent,
    data = {
      activate = function()
        M.add(context)
      end,
    },
  })
  table.insert(rows, { text = "" })
  addGroup(rows, context, "Imported", groups.imported)
  return rows
end

---@param context SettingsContext
function M.add(context)
  if getMissingTypesMessage(context.plugin.settings) then
    return
  end

  local now = date.now()
  local newRelation = json.object({
    id = generateUid("rel3"),
    sourceId = "",
    destinationId = "",
    relationshipTypeId = "",
    created = now,
    modified = now,
  }, NEW_RELATION_KEYS)
  table.insert(context.useList(LIST).items, newRelation)
  context.refresh()

  local editFieldAt
  editFieldAt = function(index)
    local fieldConfig = M.FIELD_CONFIG_ARRAY[index]
    if fieldConfig then
      editField(context, newRelation, fieldConfig, function()
        editFieldAt(index + 1)
      end)
    end
  end
  editFieldAt(1)
end

return M
