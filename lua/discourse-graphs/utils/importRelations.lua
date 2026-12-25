local async = require("discourse-graphs.utils.async")
local console = require("discourse-graphs.utils.console")
local crossAppConverters = require("discourse-graphs.utils.crossAppConverters")
local date = require("discourse-graphs.utils.date")
local errors = require("discourse-graphs.utils.errors")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local http = require("discourse-graphs.utils.http")
local json = require("discourse-graphs.utils.json")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local pluginModule = require("discourse-graphs.plugin")
local rid = require("discourse-graphs.utils.rid")
local schemaMatching = require("discourse-graphs.utils.schemaMatching")
local sourceTriple = require("discourse-graphs.utils.sourceTriple")
local types = require("discourse-graphs.types")
local uuidv7 = require("discourse-graphs.utils.generateUid").uuidv7
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local FEATURE = "Import nodes from another space"
local PAGE_SIZE = 1000
local DEFAULT_TLDRAW_COLOR = "black"
local RELATION_INSTANCE_COLUMNS = "id, space_id, source_local_id, schema_id,"
  .. " reference_content, refs, created, last_modified, author_id,"
  .. " concepts_of_relation!inner(id, space_id, source_local_id, schema_id)"

---@class ConceptInRelation
---@field id integer
---@field space_id integer
---@field source_local_id string
---@field schema_id? integer

---@class RemoteRelationInstance
---@field id integer
---@field space_id integer
---@field source_local_id? string
---@field schema_id? integer
---@field reference_content table
---@field refs? integer[]
---@field created? string
---@field last_modified? string
---@field concepts_of_relation ConceptInRelation[]
---@field author_id? integer

local saveSettings = function(plugin, fn)
  local result = pluginModule.saveSettings(plugin, fn)
  if result.error then
    error(result.error, 0)
  end
end

local toNonEmptyString = function(value)
  if type(value) == "string" and value ~= "" then
    return value
  end
  return nil
end

local toLiteralObject = function(literalContent)
  if type(literalContent) == "string" then
    return vim.json.decode(literalContent, { luanil = { object = true } })
  end
  return type(literalContent) == "table" and literalContent or {}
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

local mapRelationTypeToLocal = function(params)
  local plugin = params.plugin
  local _, schemaData =
    async.call(http.maybeSingle, params.client, "my_concepts", {
      select = "name, literal_content, author_id",
      space_id = "eq." .. params.sourceSpaceId,
      is_schema = "eq.true",
      source_local_id = "eq." .. params.sourceRelationTypeId,
    })
  if not schemaData or not toNonEmptyString(schemaData.name) then
    return params.sourceRelationTypeId
  end

  local literal = toLiteralObject(schemaData.literal_content)
  local label = toNonEmptyString(literal.label) or schemaData.name
  local complement = toNonEmptyString(literal.complement) or ""

  local localMatch = schemaMatching.findLocalRelationTypeMatch({
    localRelationTypes = plugin.settings.relationTypes,
    id = params.sourceRelationTypeId,
    label = label,
  })
  if localMatch then
    return localMatch.id
  end

  local now = date.now()
  local tldrawColors = lazyRequire.optional("utils.tldrawColors")
  local newRelationType = json.object({
    id = params.sourceRelationTypeId,
    label = label,
    complement = complement,
    color = tldrawColors and tldrawColors.DEFAULT_TLDRAW_COLOR
      or DEFAULT_TLDRAW_COLOR,
    created = now,
    modified = now,
    importedFromRid = schemaMatching.buildSchemaRid({
      spaceUri = params.sourceSpaceUri,
      localId = params.sourceRelationTypeId,
    }),
    status = "provisional",
    authorId = schemaData.author_id,
  }, types.DISCOURSE_RELATION_TYPE_KEYS)
  saveSettings(plugin, function(settings)
    table.insert(settings.relationTypes, newRelationType)
  end)
  return newRelationType.id
end

local findOrCreateTriple = function(params)
  local plugin = params.plugin
  local existing = schemaMatching.findExistingTriple({
    discourseRelations = plugin.settings.discourseRelations or {},
    sourceId = params.sourceNodeTypeId,
    destinationId = params.destNodeTypeId,
    relationshipTypeId = params.relationTypeId,
  })
  if existing then
    return existing
  end

  local now = date.now()
  local newTriple = json.object({
    id = uuidv7(),
    sourceId = params.sourceNodeTypeId,
    destinationId = params.destNodeTypeId,
    relationshipTypeId = params.relationTypeId,
    created = params.importedCreatedAt or now,
    modified = params.importedModifiedAt or now,
    importedFromRid = toNonEmptyString(params.importedFromRid),
    status = "provisional",
    authorId = params.authorId,
  }, types.DISCOURSE_RELATION_KEYS)
  saveSettings(plugin, function(settings)
    table.insert(settings.discourseRelations, newTriple)
  end)
  return newTriple
end

local fetchRelationInstancesFromSpace = function(params)
  local query = {
    select = RELATION_INSTANCE_COLUMNS,
    space_id = "eq." .. params.spaceId,
    is_schema = "eq.false",
    is_relation = "eq.true",
    order = "id",
  }
  if params.sourceLocalIds then
    query.source_local_id = http.inList(params.sourceLocalIds)
  end
  local err, instances = async.call(
    http.getAllPages,
    params.client,
    { table = "my_concepts", query = query, limit = PAGE_SIZE }
  )
  if err then
    console.warn("Error fetching relation instances:", err)
    return {}
  end
  return instances
end

local fetchRelationInstancesForImport = function(params)
  local found = {}
  for _, spaceId in ipairs(params.spaceIds) do
    vim.list_extend(
      found,
      fetchRelationInstancesFromSpace({
        client = params.client,
        spaceId = spaceId,
      })
    )
  end
  if #params.nodeConceptIds > 0 then
    local err, referencing = async.call(http.getAllPages, params.client, {
      table = "my_concepts",
      query = {
        select = RELATION_INSTANCE_COLUMNS,
        is_schema = "eq.false",
        is_relation = "eq.true",
        space_id = "neq." .. params.localSpaceId,
        refs = "ov." .. http.toArrayLiteral(params.nodeConceptIds),
        order = "id",
      },
      limit = PAGE_SIZE,
    })
    if err then
      console.warn("Error fetching relation instances by node:", err)
    end
    vim.list_extend(found, referencing or {})
  end

  local positionById = {}
  local unique = {}
  for _, rel in ipairs(found) do
    if not positionById[rel.id] then
      positionById[rel.id] = #unique + 1
    end
    unique[positionById[rel.id]] = rel
  end
  return unique
end

local findConcept = function(rel, conceptId)
  for _, concept in ipairs(rel.concepts_of_relation) do
    if concept.id == conceptId then
      return concept
    end
  end
  return nil
end

local toRelationKey = function(concept)
  return string.format("%s:%s", concept.space_id, concept.source_local_id)
end

local readLocalNodeTypeId = function(params)
  local relationsStore = lazyRequire.need("utils.relationsStore", FEATURE)
  local file = relationsStore.resolveEndpointToFile(
    params.plugin,
    params.endpointId,
    params.importedFiles
  )
  if not file then
    error(
      errors.new(
        "fileNotFound",
        "No file in this workspace for " .. params.endpointId
      ),
      0
    )
  end
  local content = workspace.read(file) or ""
  local nodeTypeId =
    frontmatterUtils.parseFrontmatter(content).frontmatter.nodeTypeId
  if type(nodeTypeId) ~= "string" then
    error(errors.new("invalidArgument", "No nodeTypeId in " .. file.path), 0)
  end
  return nodeTypeId
end

local toTimestamp = function(databaseTimestamp)
  if databaseTimestamp == nil then
    return nil
  end
  return crossAppConverters.toEpochMs(databaseTimestamp)
end

local fetchSchemaMap = function(client, importable)
  local schemaIds = {}
  for _, entry in ipairs(importable) do
    table.insert(schemaIds, entry.rel.schema_id)
  end
  schemaIds = toUniqueList(schemaIds)
  if #schemaIds == 0 then
    return {}
  end
  local err, schemaConcepts = async.call(
    http.select,
    client,
    "my_concepts",
    { select = "id, source_local_id", id = http.inList(schemaIds) }
  )
  if err then
    console.warn("Could not look up the relations' schemas:", err)
    return nil
  end
  local schemaMap = {}
  for _, row in ipairs(schemaConcepts or {}) do
    if row.id ~= nil and type(row.source_local_id) == "string" then
      schemaMap[row.id] = row.source_local_id
    end
  end
  return schemaMap
end

local importRelation = function(params, entry)
  local plugin, rel = params.plugin, entry.rel
  local relationsStore = lazyRequire.need("utils.relationsStore", FEATURE)
  local sourceRelationTypeId = rel.schema_id and params.schemaMap[rel.schema_id]
  if not sourceRelationTypeId then
    return false
  end

  local relationSpace = params.relationSpaceInfo[rel.space_id]
  if not relationSpace then
    error(errors.new("unknown", "Unknown space " .. rel.space_id), 0)
  end

  local mappedTypeId = mapRelationTypeToLocal({
    plugin = plugin,
    client = params.client,
    sourceSpaceId = rel.space_id,
    sourceSpaceUri = relationSpace.url,
    sourceRelationTypeId = sourceRelationTypeId,
  })
  if not toNonEmptyString(mappedTypeId) then
    return false
  end

  local mappedSourceNodeTypeId = readLocalNodeTypeId({
    plugin = plugin,
    endpointId = entry.sourceEndpointId,
    importedFiles = params.importedFiles,
  })
  local mappedDestNodeTypeId = readLocalNodeTypeId({
    plugin = plugin,
    endpointId = entry.destEndpointId,
    importedFiles = params.importedFiles,
  })

  local relationImportedFromRid = toNonEmptyString(rel.source_local_id)
    and rid.spaceUriAndLocalIdToRid(
      relationSpace.url,
      rel.source_local_id,
      "relation"
    )
  findOrCreateTriple({
    plugin = plugin,
    sourceNodeTypeId = mappedSourceNodeTypeId,
    destNodeTypeId = mappedDestNodeTypeId,
    relationTypeId = mappedTypeId,
    importedCreatedAt = toTimestamp(rel.created),
    importedModifiedAt = toTimestamp(rel.last_modified),
    importedFromRid = params.sourceTripleRids[rel.id]
      or relationImportedFromRid,
    authorId = rel.author_id,
  })

  local existing = relationsStore.findRelationBySourceDestinationType(
    relationsStore.loadRelations(plugin),
    entry.sourceEndpointId,
    entry.destEndpointId,
    mappedTypeId
  )
  if existing then
    return false
  end

  local addError = async.call(relationsStore.addRelationNoCheck, plugin, {
    type = mappedTypeId,
    source = entry.sourceEndpointId,
    destination = entry.destEndpointId,
    importedFromRid = relationImportedFromRid or nil,
    tentative = false,
    authorId = rel.author_id,
  })
  if addError then
    error(addError, 0)
  end
  return true
end

local importRelationsForImportedNodes = function(params)
  local importable = {}
  for _, rel in ipairs(params.relationInstances) do
    local ends = M.resolveRelationEnds(rel, params.keyToRelationEndpointId)
    if ends then
      ends.rel = rel
      table.insert(importable, ends)
    end
  end
  if #importable == 0 then
    return { imported = 0, failed = 0 }
  end

  local schemaMap = fetchSchemaMap(params.client, importable)
  if not schemaMap then
    return { imported = 0, failed = #importable }
  end

  local importNodes = require("discourse-graphs.utils.importNodes")
  local _, relationSpaceInfo = async.call(
    importNodes.getSpaceInfoFromIds,
    params.client,
    toUniqueList(vim.tbl_map(function(entry)
      return entry.rel.space_id
    end, importable))
  )
  local tripleError, sourceTripleRids =
    async.call(sourceTriple.fetchSourceTripleRids, {
      client = params.client,
      relations = vim.tbl_map(function(entry)
        return entry.rel
      end, importable),
    })
  if tripleError then
    console.warn(
      "Could not look up the source triples of relations:",
      tripleError
    )
  end

  local context = {
    plugin = params.plugin,
    client = params.client,
    importedFiles = params.importedFiles,
    schemaMap = schemaMap,
    relationSpaceInfo = relationSpaceInfo,
    sourceTripleRids = sourceTripleRids or {},
  }
  local imported = 0
  local failed = 0
  for _, entry in ipairs(importable) do
    local err, isImported = async.catch(function()
      return importRelation(context, entry)
    end)
    if err then
      console.warn(
        string.format("Could not import relation %s:", entry.rel.id),
        err
      )
      failed = failed + 1
    elseif isImported then
      imported = imported + 1
    end
  end
  return { imported = imported, failed = failed }
end

---@param rel RemoteRelationInstance
---@param keyToRelationEndpointId table<string, string>
---@return { sourceData: ConceptInRelation, destData: ConceptInRelation, sourceEndpointId: string, destEndpointId: string }?
function M.resolveRelationEnds(rel, keyToRelationEndpointId)
  local refs = rel.reference_content or {}
  local sourceData = findConcept(rel, refs.source)
  local destData = findConcept(rel, refs.destination)
  if not sourceData or not destData then
    return nil
  end

  local sourceEndpointId = keyToRelationEndpointId[toRelationKey(sourceData)]
  local destEndpointId = keyToRelationEndpointId[toRelationKey(destData)]
  if not sourceEndpointId or not destEndpointId then
    return nil
  end
  return {
    sourceData = sourceData,
    destData = destData,
    sourceEndpointId = sourceEndpointId,
    destEndpointId = destEndpointId,
  }
end

---@param params { client: DGSupabaseClient, spaceId: integer, sourceLocalIds?: string[] }
---@param callback fun(err?: DgError, instances?: RemoteRelationInstance[])
function M.fetchRelationInstancesFromSpace(params, callback)
  async.run(function()
    return fetchRelationInstancesFromSpace(params)
  end, callback)
end

---@param params { client: DGSupabaseClient, localSpaceId: integer, spaceIds: integer[], nodeConceptIds: integer[] }
---@param callback fun(err?: DgError, instances?: RemoteRelationInstance[])
function M.fetchRelationInstancesForImport(params, callback)
  async.run(function()
    return fetchRelationInstancesForImport(params)
  end, callback)
end

---@param params { plugin: DiscourseGraphPlugin, client: DGSupabaseClient, relationInstances: RemoteRelationInstance[], keyToRelationEndpointId: table<string, string>, importedFiles: table<string, TFile> }
---@param callback fun(err?: DgError, result?: { imported: integer, failed: integer })
function M.importRelationsForImportedNodes(params, callback)
  async.run(function()
    return importRelationsForImportedNodes(params)
  end, callback)
end

return M
