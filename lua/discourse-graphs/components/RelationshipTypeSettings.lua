local date = require("discourse-graphs.utils.date")
local generateUid = require("discourse-graphs.utils.generateUid").generateUid
local ImportedSchemaMeta =
  require("discourse-graphs.components.ImportedSchemaMeta")
local json = require("discourse-graphs.utils.json")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local scratchView = require("discourse-graphs.components.scratchView")
local tldrawColors = require("discourse-graphs.utils.tldrawColors")
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

local LIST = "relationTypes"
local ACCEPTED_STATUS = "accepted"
local LABEL_WIDTH = 28
local ACCEPT_TEXT = "Accept this relation type from %s to create relations "
  .. "of this type"
local NEW_RELATION_TYPE_KEYS =
  { "id", "label", "complement", "color", "created", "modified" }

---@class RelationTypeFieldConfig
---@field key "label" | "complement" | "color"
---@field label string
---@field placeholder? string

---@type RelationTypeFieldConfig[]
M.FIELD_CONFIG_ARRAY = {
  { key = "label", label = "Label", placeholder = "Label (e.g., supports)" },
  {
    key = "complement",
    label = "Complement",
    placeholder = "Complement (e.g., is supported by)",
  },
  { key = "color", label = "Color" },
}

local isImported = function(relationType)
  return typeUtils.getImportInfo(relationType.importedFromRid).isImported
end

local indexOfId = function(relationTypes, id)
  for index, relationType in ipairs(relationTypes) do
    if relationType.id == id then
      return index
    end
  end
  return nil
end

local dropIncompleteLocalTypes = function(relationTypes)
  return vim.tbl_filter(function(relationType)
    return isImported(relationType)
      or typeUtils.isCompleteRelationType(relationType)
  end, relationTypes)
end

local saveSettings = function(context)
  local state = context.useList(LIST)
  state.errors = {}
  for index, message in pairs(typeUtils.getRelationTypeErrors(state.items)) do
    state.errors[state.items[index].id] = message
  end
  if next(state.errors) then
    context.refresh()
    return
  end

  local persisted, importedTypes = {}, {}
  for _, relationType in ipairs(dropIncompleteLocalTypes(state.items)) do
    table.insert(
      isImported(relationType) and importedTypes or persisted,
      relationType
    )
  end
  context.persistList(LIST, vim.list_extend(persisted, importedTypes))
end

local handleRelationTypeChange = function(context, id, field, value)
  local items = context.useList(LIST).items
  local index = indexOfId(items, id)
  if not index then
    return
  end
  local updated = json.copy(items[index])
  updated[field] = value
  updated.modified = date.now()
  items[index] = updated
end

local editText = function(context, relationType, fieldConfig, onDone)
  picker.input({
    prompt = string.format("%s: ", fieldConfig.placeholder),
    default = relationType[fieldConfig.key] or "",
  }, function(text)
    if text == nil then
      return
    end
    if text ~= relationType[fieldConfig.key] then
      handleRelationTypeChange(context, relationType.id, fieldConfig.key, text)
    end
    saveSettings(context)
    if onDone then
      onDone()
    end
  end)
end

local editColor = function(context, relationType)
  picker.select(tldrawColors.TLDRAW_COLOR_NAMES, {
    prompt = "Color",
    formatItem = function(colorName)
      return tldrawColors.TLDRAW_COLOR_LABELS[colorName]
    end,
  }, function(colorName)
    if not colorName then
      return
    end
    handleRelationTypeChange(context, relationType.id, "color", colorName)
    saveSettings(context)
  end)
end

local EDITORS = {
  label = editText,
  complement = editText,
  color = editColor,
}

local FORMATTERS = {
  label = function(value)
    return value or ""
  end,
  complement = function(value)
    return value or ""
  end,
  color = function(value)
    return string.format(
      "%s %s",
      scratchView.SWATCH,
      tldrawColors.TLDRAW_COLOR_LABELS[value] or ""
    )
  end,
}

local confirmDeleteRelationType = function(context, relationType)
  picker.confirm({
    title = "Delete relation type",
    message = string.format(
      'Are you sure you want to delete the relation type "%s"?',
      relationType.label
    ),
  }, function()
    local isUsed = vim
      .iter(context.plugin.settings.discourseRelations)
      :any(function(relation)
        return relation.relationshipTypeId == relationType.id
      end)
    if isUsed then
      notice(
        "Cannot delete this relation type as it is used in one or more "
          .. "relations."
      )
      return
    end
    local state = context.useList(LIST)
    state.items = vim.tbl_filter(function(candidate)
      return candidate.id ~= relationType.id
    end, state.items)
    context.persistList(LIST, dropIncompleteLocalTypes(state.items))
    notice("Relation type deleted successfully")
  end)
end

local acceptRelationType = function(context, relationType)
  if not typeUtils.isProvisionalSchema(relationType) then
    return
  end
  local items = context.useList(LIST).items
  local index = indexOfId(items, relationType.id)
  if not index then
    return
  end
  local accepted = json.copy(items[index])
  accepted.status = ACCEPTED_STATUS
  items[index] = accepted
  context.persistList(LIST, dropIncompleteLocalTypes(items))
end

local getRowData = function(context, relationType)
  return {
    delete = function()
      confirmDeleteRelationType(context, relationType)
    end,
    accept = function()
      acceptRelationType(context, relationType)
    end,
  }
end

local addField = function(rows, context, relationType, fieldConfig)
  local data = getRowData(context, relationType)
  data.activate = function()
    if not isImported(relationType) then
      EDITORS[fieldConfig.key](context, relationType, fieldConfig)
    end
  end
  local text = scratchView.formatField({
    label = fieldConfig.label,
    value = FORMATTERS[fieldConfig.key](relationType[fieldConfig.key]),
    indent = 6,
  })
  local color = tldrawColors.COLOR_PALETTE[relationType.color]
    or tldrawColors.COLOR_PALETTE[tldrawColors.DEFAULT_TLDRAW_COLOR]
  table.insert(rows, {
    text = text,
    marks = fieldConfig.key == "color" and scratchView.markSwatch(text, color)
      or nil,
    data = data,
  })
end

local addRelationType = function(rows, context, relationType)
  local data = getRowData(context, relationType)
  table.insert(rows, {
    text = string.format(
      "  %s/ %s",
      scratchView.pad(relationType.label, LABEL_WIDTH),
      relationType.complement
    ),
    highlight = scratchView.HIGHLIGHTS.accent,
    data = data,
  })
  for _, fieldConfig in ipairs(M.FIELD_CONFIG_ARRAY) do
    addField(rows, context, relationType, fieldConfig)
  end
  local message = context.useList(LIST).errors[relationType.id]
  if message then
    table.insert(rows, {
      text = "    " .. message,
      highlight = scratchView.HIGHLIGHTS.error,
      data = data,
    })
  end
  ImportedSchemaMeta.addRows(rows, {
    plugin = context.plugin,
    schema = relationType,
    acceptText = ACCEPT_TEXT,
    data = data,
  })
  table.insert(rows, { text = "" })
end

local addGroup = function(rows, context, heading, relationTypes)
  if heading and #relationTypes > 0 then
    table.insert(rows, {
      text = "  " .. heading,
      highlight = scratchView.HIGHLIGHTS.heading,
    })
  end
  for _, relationType in ipairs(relationTypes) do
    addRelationType(rows, context, relationType)
  end
end

---@param context SettingsContext
---@return ScratchRow[]
function M.getRows(context)
  local groups = typeUtils.groupByImportSource(context.useList(LIST).items)
  local rows = {}
  addGroup(
    rows,
    context,
    groups.showLocalHeading and "Local" or nil,
    groups["local"]
  )
  table.insert(rows, {
    text = "  <Add relation type>",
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
  local now = date.now()
  local newRelationType = json.object({
    id = generateUid("rel"),
    label = "",
    complement = "",
    color = tldrawColors.DEFAULT_TLDRAW_COLOR,
    created = now,
    modified = now,
  }, NEW_RELATION_TYPE_KEYS)
  table.insert(context.useList(LIST).items, newRelationType)
  context.refresh()

  local labelConfig, complementConfig =
    M.FIELD_CONFIG_ARRAY[1], M.FIELD_CONFIG_ARRAY[2]
  editText(context, newRelationType, labelConfig, function()
    editText(context, newRelationType, complementConfig)
  end)
end

return M
