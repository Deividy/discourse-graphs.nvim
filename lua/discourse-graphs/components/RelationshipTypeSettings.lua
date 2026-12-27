local date = require("discourse-graphs.utils.date")
local generateUid = require("discourse-graphs.utils.generateUid").generateUid
local json = require("discourse-graphs.utils.json")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local schemaList = require("discourse-graphs.components.schemaList")
local scratchView = require("discourse-graphs.components.scratchView")
local tldrawColors = require("discourse-graphs.utils.tldrawColors")
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

local LABEL_WIDTH = 28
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

---@type SchemaList
local LIST = {
  name = "relationTypes",
  addText = "Add relation type",
  acceptText = "Accept this relation type from %s to create relations "
    .. "of this type",
  isComplete = typeUtils.isCompleteRelationType,
  getErrors = function(relationTypes)
    local errorsById = {}
    local errorsByIndex = typeUtils.getRelationTypeErrors(relationTypes)
    for index, message in pairs(errorsByIndex) do
      errorsById[relationTypes[index].id] = message
    end
    return errorsById
  end,
}

local editText = function(context, relationType, fieldConfig, onDone)
  picker.input({
    prompt = string.format("%s: ", fieldConfig.placeholder),
    default = relationType[fieldConfig.key] or "",
  }, function(text)
    if text == nil then
      return
    end
    if text ~= relationType[fieldConfig.key] then
      schemaList.change(
        context,
        LIST,
        { id = relationType.id, key = fieldConfig.key, value = text }
      )
    end
    schemaList.save(context, LIST)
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
    schemaList.change(
      context,
      LIST,
      { id = relationType.id, key = "color", value = colorName }
    )
    schemaList.save(context, LIST)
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
    schemaList.remove(context, LIST, relationType.id)
    notice("Relation type deleted successfully")
  end)
end

local getRowData = function(context, relationType)
  return {
    delete = function()
      confirmDeleteRelationType(context, relationType)
    end,
    accept = function()
      schemaList.acceptAndSave(context, LIST, relationType.id)
    end,
  }
end

local addField = function(rows, context, relationType, fieldConfig)
  local data = getRowData(context, relationType)
  data.activate = function()
    if not schemaList.isImported(relationType) then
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
  schemaList.addFooter(
    rows,
    { context = context, list = LIST, schema = relationType, data = data }
  )
end

---@param context SettingsContext
---@return ScratchRow[]
function M.getRows(context)
  return schemaList.getRows(
    context,
    LIST,
    { onAdd = M.add, addSchema = addRelationType }
  )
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
  table.insert(context.useList(LIST.name).items, newRelationType)
  context.refresh()

  local labelConfig, complementConfig =
    M.FIELD_CONFIG_ARRAY[1], M.FIELD_CONFIG_ARRAY[2]
  editText(context, newRelationType, labelConfig, function()
    editText(context, newRelationType, complementConfig)
  end)
end

return M
