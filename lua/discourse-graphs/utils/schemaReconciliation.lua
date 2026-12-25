local M = {}

---@class SchemaReferenceProbeRow
---@field source_local_id? string
---@field schema_id? integer

local toSet = function(ids)
  local set = {}
  for _, id in ipairs(ids) do
    set[id] = true
  end
  return set
end

local difference = function(left, right)
  local result = {}
  for id in pairs(left) do
    if not right[id] then
      result[id] = true
    end
  end
  return result
end

local isMissing = function(value)
  return value == nil or value == vim.NIL
end

---@param params { databaseSchemaIds: string[], localSchemaIds: string[] }
---@return { staleSchemaIds: table<string, boolean>, missingSchemaIds: table<string, boolean> }
function M.diffSchemaIds(params)
  local database = toSet(params.databaseSchemaIds)
  local localIds = toSet(params.localSchemaIds)
  return {
    staleSchemaIds = difference(database, localIds),
    missingSchemaIds = difference(localIds, database),
  }
end

---@param params { rows: SchemaReferenceProbeRow[], items: { id: string, typeId: string }[], typeIds: table<string, boolean> }
---@return table<string, boolean>
function M.findIdsMissingSchema(params)
  local idsWithoutSchema = {}
  for _, row in ipairs(params.rows) do
    if isMissing(row.schema_id) and not isMissing(row.source_local_id) then
      idsWithoutSchema[row.source_local_id] = true
    end
  end

  local result = {}
  for _, item in ipairs(params.items) do
    if idsWithoutSchema[item.id] and params.typeIds[item.typeId] then
      result[item.id] = true
    end
  end
  return result
end

return M
