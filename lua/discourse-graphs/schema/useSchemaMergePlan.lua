local M = {}

local TEMPLATE_CATEGORY = "template"
local FIELD_SELECTION_KEYS = {
  nodeType = "nodeTypeFields",
  relationType = "relationTypeFields",
}

---@class SchemaMergePlanState
---@field nodeTypeFields table<string, table<string, boolean>>
---@field relationTypeFields table<string, table<string, boolean>>
---@field templateNames table<string, boolean>

local getFields = function(state, category, schemaId)
  return state[FIELD_SELECTION_KEYS[category]][schemaId] or {}
end

local setFields = function(state, conflict, fields)
  local selections = state[FIELD_SELECTION_KEYS[conflict.category]]
  selections[conflict.schemaId] = next(fields) ~= nil and fields or nil
end

local isFieldSelected = function(state, params)
  if params.category == TEMPLATE_CATEGORY then
    return state.templateNames[params.schemaId] == true
  end
  local fields = getFields(state, params.category, params.schemaId)
  return fields[params.field] == true
end

local toggleField = function(state, params)
  if params.category == TEMPLATE_CATEGORY then
    state.templateNames[params.schemaId] = params.shouldSelect or nil
    return
  end
  local fields = getFields(state, params.category, params.schemaId)
  fields[params.field] = params.shouldSelect or nil
  setFields(state, params, fields)
end

local setAllFields = function(state, params)
  local conflict = params.conflict
  if conflict.category == TEMPLATE_CATEGORY then
    state.templateNames[conflict.schemaId] = params.shouldSelect or nil
    return
  end
  local fields = {}
  for _, change in ipairs(params.shouldSelect and conflict.changes or {}) do
    fields[change.field] = true
  end
  setFields(state, conflict, fields)
end

local countSelectedFields = function(state, conflict)
  local selected = vim.tbl_filter(function(change)
    return isFieldSelected(state, {
      category = conflict.category,
      schemaId = conflict.schemaId,
      field = change.field,
    })
  end, conflict.changes)
  return #selected
end

---@return SchemaMergePlanState
function M.useSchemaMergePlan()
  local state = {}

  state.reset = function()
    state.nodeTypeFields = {}
    state.relationTypeFields = {}
    state.templateNames = {}
  end
  state.reset()

  ---@param params { category: SchemaConflictCategory, schemaId: string, field: string }
  ---@return boolean
  state.isFieldSelected = function(params)
    return isFieldSelected(state, params)
  end

  ---@param params { category: SchemaConflictCategory, schemaId: string, field: string, shouldSelect: boolean }
  state.toggleField = function(params)
    toggleField(state, params)
  end

  ---@param params { conflict: SchemaConflict, shouldSelect: boolean }
  state.setAllFields = function(params)
    setAllFields(state, params)
  end

  ---@param conflict SchemaConflict
  ---@return integer
  state.countSelectedFields = function(conflict)
    return countSelectedFields(state, conflict)
  end

  ---@return SchemaMergePlan
  state.asMergePlan = function()
    return {
      nodeTypeFields = state.nodeTypeFields,
      relationTypeFields = state.relationTypeFields,
      templateNames = state.templateNames,
    }
  end

  return state
end

return M
