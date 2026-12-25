local M = {}

local FIELD_SELECTION_KEYS = {
  nodeType = "nodeTypeFields",
  relationType = "relationTypeFields",
}

---@class SchemaMergePlanState
---@field nodeTypeFields table<string, table<string, boolean>>
---@field relationTypeFields table<string, table<string, boolean>>
---@field templateNames table<string, boolean>

---@return SchemaMergePlanState
function M.useSchemaMergePlan()
  local state = {}

  state.reset = function()
    state.nodeTypeFields = {}
    state.relationTypeFields = {}
    state.templateNames = {}
  end
  state.reset()

  local setFields = function(category, schemaId, fields)
    local selections = state[FIELD_SELECTION_KEYS[category]]
    selections[schemaId] = next(fields) ~= nil and fields or nil
  end

  ---@param params { category: SchemaConflictCategory, schemaId: string, field: string }
  ---@return boolean
  state.isFieldSelected = function(params)
    if params.category == "template" then
      return state.templateNames[params.schemaId] == true
    end
    local selections = state[FIELD_SELECTION_KEYS[params.category]]
    local fields = selections[params.schemaId] or {}
    return fields[params.field] == true
  end

  ---@param params { category: SchemaConflictCategory, schemaId: string, field: string, shouldSelect: boolean }
  state.toggleField = function(params)
    if params.category == "template" then
      state.templateNames[params.schemaId] = params.shouldSelect or nil
      return
    end
    local selections = state[FIELD_SELECTION_KEYS[params.category]]
    local fields = selections[params.schemaId] or {}
    fields[params.field] = params.shouldSelect or nil
    setFields(params.category, params.schemaId, fields)
  end

  ---@param params { conflict: SchemaConflict, shouldSelect: boolean }
  state.setAllFields = function(params)
    local conflict = params.conflict
    if conflict.category == "template" then
      state.templateNames[conflict.schemaId] = params.shouldSelect or nil
      return
    end
    local fields = {}
    for _, change in ipairs(params.shouldSelect and conflict.changes or {}) do
      fields[change.field] = true
    end
    setFields(conflict.category, conflict.schemaId, fields)
  end

  ---@param conflict SchemaConflict
  ---@return integer
  state.countSelectedFields = function(conflict)
    local count = 0
    for _, change in ipairs(conflict.changes) do
      local isSelected = state.isFieldSelected({
        category = conflict.category,
        schemaId = conflict.schemaId,
        field = change.field,
      })
      count = count + (isSelected and 1 or 0)
    end
    return count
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
