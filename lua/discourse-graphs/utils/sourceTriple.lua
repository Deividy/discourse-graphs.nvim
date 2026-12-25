local async = require("discourse-graphs.utils.async")
local http = require("discourse-graphs.utils.http")
local schemaMatching = require("discourse-graphs.utils.schemaMatching")
local tripleMatching = require("discourse-graphs.utils.tripleMatching")

local M = {}

local SCHEMA_COLUMNS =
  "id, space_id, source_local_id, name, literal_content, reference_content"

---@class SchemaRow
---@field id integer
---@field space_id integer
---@field source_local_id string
---@field name string
---@field literal_content unknown
---@field reference_content unknown

local refsOf = function(row)
  if type(row.reference_content) == "table" then
    return row.reference_content
  end
  return {}
end

local literalOf = function(row)
  if type(row.literal_content) == "table" then
    return row.literal_content
  end
  return {}
end

local isTriple = function(row)
  return refsOf(row).source ~= nil and refsOf(row).destination ~= nil
end

local toUniqueList = function(values)
  local unique = {}
  local isListed = {}
  for _, value in ipairs(values) do
    if not isListed[value] then
      isListed[value] = true
      table.insert(unique, value)
    end
  end
  return unique
end

local findEnd = function(rel, conceptId)
  for _, concept in ipairs(rel.concepts_of_relation) do
    if concept.id == conceptId then
      return concept
    end
  end
  return nil
end

local fetchSchemas = function(client, ids)
  if #ids == 0 then
    return {}
  end
  local err, data = async.call(
    http.select,
    client,
    "my_concepts",
    { select = SCHEMA_COLUMNS, id = http.inList(ids) }
  )
  if err then
    error(err, 0)
  end
  return data or {}
end

---@param params { relations: RemoteRelationInstance[], schemasById: table<integer, SchemaRow>, candidateTriples: SchemaRow[], spaceUriById: table<integer, string> }
---@return table<integer, string>
function M.selectSourceTripleRids(params)
  local schemasById = params.schemasById

  local ridOf = function(row)
    local spaceUri = params.spaceUriById[row.space_id]
    if spaceUri == nil then
      return nil
    end
    return schemaMatching.buildSchemaRid({
      spaceUri = spaceUri,
      localId = row.source_local_id,
    })
  end

  local identityOf = function(row)
    local importedFromRid = literalOf(row).importedFromRid
    return {
      rid = ridOf(row),
      localId = row.source_local_id,
      importedFromRid = type(importedFromRid) == "string" and importedFromRid
        or nil,
      name = row.name,
    }
  end

  local toCandidate = function(triple, schema)
    local tripleRid = ridOf(triple)
    if tripleRid == nil then
      return nil
    end
    local label = literalOf(schema).label
    local names = tripleMatching.parseTripleEndNames(
      triple.name,
      type(label) == "string" and label or schema.name
    )
    local toEnd = function(role)
      local endSchema = schemasById[refsOf(triple)[role] or -1]
      if endSchema == nil then
        return { name = names and names[role] or nil }
      end
      return identityOf(endSchema)
    end
    return {
      candidate = tripleRid,
      source = toEnd("source"),
      destination = toEnd("destination"),
    }
  end

  local result = {}
  for _, rel in ipairs(params.relations) do
    local schema = rel.schema_id and schemasById[rel.schema_id]
    if schema and isTriple(schema) then
      result[rel.id] = ridOf(schema)
    elseif schema then
      local endIdentity = function(conceptId)
        local relationEnd = findEnd(rel, conceptId)
        local endSchema = relationEnd
          and relationEnd.schema_id
          and schemasById[relationEnd.schema_id]
        return endSchema and identityOf(endSchema) or {}
      end
      local candidates = {}
      for _, triple in ipairs(params.candidateTriples) do
        local isOfType = triple.space_id == schema.space_id
          and refsOf(triple).relation_type == schema.id
        local candidate = isOfType and toCandidate(triple, schema) or nil
        if candidate then
          table.insert(candidates, candidate)
        end
      end
      local relRefs = refsOf(rel)
      result[rel.id] = tripleMatching.pickTripleCandidate(candidates, {
        source = endIdentity(relRefs.source),
        destination = endIdentity(relRefs.destination),
      })
    end
  end
  return result
end

local fetchSourceTripleRids = function(client, relations)
  if #relations == 0 then
    return {}
  end
  local schemasById = {}
  local addSchemas = function(rows)
    for _, row in ipairs(rows) do
      schemasById[row.id] = row
    end
  end

  local schemaIds = {}
  for _, rel in ipairs(relations) do
    table.insert(schemaIds, rel.schema_id)
    for _, concept in ipairs(rel.concepts_of_relation) do
      table.insert(schemaIds, concept.schema_id)
    end
  end
  addSchemas(fetchSchemas(client, toUniqueList(schemaIds)))

  local relationTypeIds = {}
  for _, rel in ipairs(relations) do
    local schema = rel.schema_id and schemasById[rel.schema_id]
    if schema and not isTriple(schema) then
      table.insert(relationTypeIds, schema.id)
    end
  end
  relationTypeIds = toUniqueList(relationTypeIds)

  local candidateTriples = {}
  if #relationTypeIds > 0 then
    local err, data = async.call(http.select, client, "my_concepts", {
      select = SCHEMA_COLUMNS,
      is_schema = "eq.true",
      is_relation = "eq.true",
      refs = "ov." .. http.toArrayLiteral(relationTypeIds),
    })
    if err then
      error(err, 0)
    end
    candidateTriples = data or {}
    local endIds = {}
    for _, triple in ipairs(candidateTriples) do
      for _, role in ipairs({ "source", "destination" }) do
        local id = refsOf(triple)[role]
        if type(id) == "number" and not schemasById[id] then
          table.insert(endIds, id)
        end
      end
    end
    addSchemas(fetchSchemas(client, toUniqueList(endIds)))
  end

  local spaceIds = {}
  for _, row in pairs(schemasById) do
    table.insert(spaceIds, row.space_id)
  end
  for _, row in ipairs(candidateTriples) do
    table.insert(spaceIds, row.space_id)
  end
  local importNodes = require("discourse-graphs.utils.importNodes")
  local spaceError, spaceInfo =
    async.call(importNodes.getSpaceInfoFromIds, client, toUniqueList(spaceIds))
  if spaceError then
    error(spaceError, 0)
  end
  local spaceUriById = {}
  for id, info in pairs(spaceInfo) do
    spaceUriById[id] = info.url
  end

  return M.selectSourceTripleRids({
    relations = relations,
    schemasById = schemasById,
    candidateTriples = candidateTriples,
    spaceUriById = spaceUriById,
  })
end

---@param params { client: DGSupabaseClient, relations: RemoteRelationInstance[] }
---@param callback fun(err?: DgError, tripleRids?: table<integer, string>)
function M.fetchSourceTripleRids(params, callback)
  async.run(function()
    return fetchSourceTripleRids(params.client, params.relations)
  end, callback)
end

return M
