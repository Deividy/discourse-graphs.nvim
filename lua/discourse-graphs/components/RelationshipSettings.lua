local date = require("discourse-graphs.utils.date")
local generateUid = require("discourse-graphs.utils.generateUid").generateUid
local json = require("discourse-graphs.utils.json")
local lists = require("discourse-graphs.utils.lists")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local schemaList = require("discourse-graphs.components.schemaList")
local scratchView = require("discourse-graphs.components.scratchView")
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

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

local isCompleteRelation = function(relation)
  for _, fieldConfig in ipairs(M.FIELD_CONFIG_ARRAY) do
    local value = relation[fieldConfig.key]
    if value == nil or value == "" then
      return false
    end
  end
  return true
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

---@type SchemaList
local LIST = {
  name = "discourseRelations",
  addText = "Add relation",
  acceptText = "Accept this relation triplet from %s to create "
    .. "instances of this relation",
  isComplete = isCompleteRelation,
  getErrors = M.getRelationErrors,
}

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
  if
    fieldConfig.optionsKey ~= "relationTypes" or schemaList.isImported(relation)
  then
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
      schemaList.change(
        context,
        LIST,
        { id = relation.id, key = fieldConfig.key, value = option.id }
      )
      schemaList.save(context, LIST)
    end
    if onDone then
      onDone()
    end
  end)
end

local getDeleteMessage = function(context, relation)
  local sourceNode =
    lists.findById(context.plugin.settings.nodeTypes, relation.sourceId)
  local targetNode =
    lists.findById(context.plugin.settings.nodeTypes, relation.destinationId)
  local relationType = lists.findById(
    context.plugin.settings.relationTypes,
    relation.relationshipTypeId
  )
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
    schemaList.remove(context, LIST, relation.id)
    notice("Relation deleted")
  end)
end

local getFieldValue = function(context, relation, fieldConfig)
  local item = lists.findById(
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
      if typeUtils.isProvisionalSchema(relation) then
        schemaList.accept(
          context.plugin.settings.relationTypes,
          relation.relationshipTypeId
        )
        schemaList.acceptAndSave(context, LIST, relation.id)
      end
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
      if not schemaList.isImported(relation) then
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
  schemaList.addFooter(
    rows,
    { context = context, list = LIST, schema = relation, data = data }
  )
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

  return schemaList.getRows(
    context,
    LIST,
    { onAdd = M.add, addSchema = addRelation }
  )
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
  table.insert(context.useList(LIST.name).items, newRelation)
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
