local async = require("discourse-graphs.lib.async")
local errors = require("discourse-graphs.lib.errors")
local http = require("discourse-graphs.lib.http")
local lists = require("discourse-graphs.lib.lists")
local remoteInfo = require("discourse-graphs.import.remoteInfo")
local schemaMatching = require("discourse-graphs.schema.schemaMatching")
local tripleMatching = require("discourse-graphs.import.tripleMatching")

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
  errors.raiseIf(err)
  return data or {}
end

local ridOf = function(params, row)
  local spaceUri = params.spaceUriById[row.space_id]
  if spaceUri == nil then
    return nil
  end
  return schemaMatching.buildSchemaRid({
    spaceUri = spaceUri,
    localId = row.source_local_id,
  })
end

local identityOf = function(params, row)
  local importedFromRid = literalOf(row).importedFromRid
  return {
    rid = ridOf(params, row),
    localId = row.source_local_id,
    importedFromRid = type(importedFromRid) == "string" and importedFromRid
      or nil,
    name = row.name,
  }
end

local toCandidate = function(params, triple, schema)
  local tripleRid = ridOf(params, triple)
  if tripleRid == nil then
    return nil
  end
  local label = literalOf(schema).label
  local names = tripleMatching.parseTripleEndNames(
    triple.name,
    type(label) == "string" and label or schema.name
  )
  local toEnd = function(role)
    local endSchema = params.schemasById[refsOf(triple)[role] or -1]
    if endSchema == nil then
      return { name = names and names[role] or nil }
    end
    return identityOf(params, endSchema)
  end
  return {
    candidate = tripleRid,
    source = toEnd("source"),
    destination = toEnd("destination"),
  }
end

local getEndIdentity = function(params, rel, role)
  local relationEnd =
    lists.findById(rel.concepts_of_relation, refsOf(rel)[role])
  local endSchema = relationEnd
    and relationEnd.schema_id
    and params.schemasById[relationEnd.schema_id]
  return endSchema and identityOf(params, endSchema) or {}
end

local pickTripleOfType = function(params, rel, schema)
  local candidates = {}
  for _, triple in ipairs(params.candidateTriples) do
    local isOfType = triple.space_id == schema.space_id
      and refsOf(triple).relation_type == schema.id
    local candidate = isOfType and toCandidate(params, triple, schema) or nil
    if candidate then
      table.insert(candidates, candidate)
    end
  end
  return tripleMatching.pickTripleCandidate(candidates, {
    source = getEndIdentity(params, rel, "source"),
    destination = getEndIdentity(params, rel, "destination"),
  })
end

---@param params { relations: RemoteRelationInstance[], schemasById: table<integer, SchemaRow>, candidateTriples: SchemaRow[], spaceUriById: table<integer, string> }
---@return table<integer, string>
function M.selectSourceTripleRids(params)
  local result = {}
  for _, rel in ipairs(params.relations) do
    local schema = rel.schema_id and params.schemasById[rel.schema_id]
    if schema and isTriple(schema) then
      result[rel.id] = ridOf(params, schema)
    elseif schema then
      result[rel.id] = pickTripleOfType(params, rel, schema)
    end
  end
  return result
end

local fetchCandidateTriples = function(client, relationTypeIds)
  if #relationTypeIds == 0 then
    return {}
  end
  return async.await(http.select, client, "my_concepts", {
    select = SCHEMA_COLUMNS,
    is_schema = "eq.true",
    is_relation = "eq.true",
    refs = "ov." .. http.toArrayLiteral(relationTypeIds),
  }) or {}
end

local fetchSpaceUris = function(client, rows)
  local spaceIds = vim.tbl_map(function(row)
    return row.space_id
  end, rows)
  local spaceInfo = async.await(
    remoteInfo.getSpaceInfoFromIds,
    client,
    lists.toUniqueList(spaceIds)
  )
  return vim.tbl_map(function(info)
    return info.url
  end, spaceInfo)
end

local listSchemaIds = function(relations)
  local schemaIds = {}
  for _, rel in ipairs(relations) do
    table.insert(schemaIds, rel.schema_id)
    for _, concept in ipairs(rel.concepts_of_relation) do
      table.insert(schemaIds, concept.schema_id)
    end
  end
  return lists.toUniqueList(schemaIds)
end

local listMissingEndIds = function(triples, schemasById)
  local endIds = {}
  for _, triple in ipairs(triples) do
    for _, role in ipairs({ "source", "destination" }) do
      local id = refsOf(triple)[role]
      if type(id) == "number" and not schemasById[id] then
        table.insert(endIds, id)
      end
    end
  end
  return lists.toUniqueList(endIds)
end

local fetchSourceTripleRids = function(client, relations)
  if #relations == 0 then
    return {}
  end
  local schemas = fetchSchemas(client, listSchemaIds(relations))
  local schemasById = lists.indexBy(schemas, "id")
  local relationTypeIds = {}
  for _, rel in ipairs(relations) do
    local schema = rel.schema_id and schemasById[rel.schema_id]
    if schema and not isTriple(schema) then
      table.insert(relationTypeIds, schema.id)
    end
  end

  local candidateTriples =
    fetchCandidateTriples(client, lists.toUniqueList(relationTypeIds))
  local endIds = listMissingEndIds(candidateTriples, schemasById)
  vim.list_extend(schemas, fetchSchemas(client, endIds))
  local rows = vim.list_extend(vim.list_slice(schemas), candidateTriples)
  return M.selectSourceTripleRids({
    relations = relations,
    schemasById = lists.indexBy(schemas, "id"),
    candidateTriples = candidateTriples,
    spaceUriById = fetchSpaceUris(client, rows),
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
