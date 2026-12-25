local async = require("discourse-graphs.utils.async")
local console = require("discourse-graphs.utils.console")
local crossAppConverters = require("discourse-graphs.utils.crossAppConverters")
local errors = require("discourse-graphs.utils.errors")
local titleContent = require("discourse-graphs.utils.extractContentFromTitle")
local http = require("discourse-graphs.utils.http")
local rid = require("discourse-graphs.utils.rid")

local M = {}

local SLOT_TARGET_BATCH_SIZE = 200
local SUBTYPE_SCHEMA = "schema"
local SUBTYPE_RELATION = "relation"
local SUBTYPE_NOTE = "note"

---@class DbSlotTarget
---@field id integer
---@field space_id integer
---@field source_local_id? string

---@class DbNodeConcept
---@field is_schema boolean
---@field last_modified? string
---@field literal_content table
---@field schema_id? integer
---@field source_local_id? string
---@field space_id integer
---@field reference_content table
---@field concepts_of_relation? DbSlotTarget[]

---@class DbNodeContent
---@field author_id? integer
---@field created? string
---@field last_modified? string
---@field source_local_id? string
---@field space_id? integer
---@field text? string
---@field variant? string

---@class DbNodeRow
---@field concept DbNodeConcept
---@field direct? DbNodeContent
---@field fullLastModified? string

---@class CrossAppNodeWithRid
---@field rid string
---@field localId string
---@field createdAt integer
---@field modifiedAt integer
---@field authorId string
---@field nodeType string
---@field coreTitle string
---@field content { direct: { value: string } }
---@field slots? table<string, string>
---@field sourceData? unknown

local fail = function(message)
  error(errors.new("invalidArgument", message), 0)
end

local selectOrRaise = function(client, query)
  local err, rows = async.call(http.select, client, "my_concepts", query)
  if err then
    error(err, 0)
  end
  return rows or {}
end

local toSubtype = function(row)
  if row.is_schema then
    return SUBTYPE_SCHEMA
  end
  return row.is_relation and SUBTYPE_RELATION or SUBTYPE_NOTE
end

local getConceptMap = function(client, conceptIds, spaceMap)
  if #conceptIds == 0 then
    return {}
  end
  local rows = selectOrRaise(client, {
    select = "id, space_id, source_local_id, is_schema, is_relation",
    id = http.inList(conceptIds),
    source_local_id = "not.is.null",
  })
  local conceptMap = {}
  for _, row in ipairs(rows) do
    local spaceUri = spaceMap[row.space_id or 0]
    if spaceUri ~= nil then
      conceptMap[row.id] = rid.spaceUriAndLocalIdToRid(
        spaceUri,
        row.source_local_id,
        toSubtype(row)
      )
    end
  end
  return conceptMap
end

local getSchemaFormatMap = function(client, schemaIds)
  if #schemaIds == 0 then
    return {}
  end
  local rows = selectOrRaise(client, {
    select = "id, format:literal_content->>format,"
      .. " sourceDataFormat:literal_content->source_data->>format",
    id = http.inList(schemaIds),
  })
  local formatMap = {}
  for _, row in ipairs(rows) do
    local format = row.format ~= "" and row.format or nil
    local sourceDataFormat = row.sourceDataFormat ~= "" and row.sourceDataFormat
      or nil
    formatMap[row.id] = format or sourceDataFormat or ""
  end
  return formatMap
end

local getSlotTargetMap = function(client, conceptIds)
  local slotTargetMap = {}
  for start = 1, #conceptIds, SLOT_TARGET_BATCH_SIZE do
    local batch =
      vim.list_slice(conceptIds, start, start + SLOT_TARGET_BATCH_SIZE - 1)
    local rows = selectOrRaise(client, {
      select = "id, space_id, source_local_id",
      id = http.inList(batch),
    })
    for _, target in ipairs(rows) do
      slotTargetMap[target.id] = target
    end
  end
  return slotTargetMap
end

local getAccountMap = function(client, accountIds)
  if #accountIds == 0 then
    return {}
  end
  local err, rows = async.call(http.select, client, "my_accounts", {
    select = "id,account_local_id",
    id = http.inList(accountIds),
  })
  if err then
    error(err, 0)
  end
  local accountMap = {}
  for _, row in ipairs(rows or {}) do
    accountMap[row.id] = row.account_local_id
  end
  return accountMap
end

local asSimpleLocalId = function(nodeTypeRid, spaceUrl)
  if nodeTypeRid == nil or not rid.isRid(nodeTypeRid) then
    return nodeTypeRid
  end
  local parts = rid.ridToSpaceUriAndLocalId(nodeTypeRid)
  if spaceUrl ~= parts.spaceUri then
    fail("Unexpected spaceUri")
  end
  return parts.sourceLocalId
end

local getResourceKey = function(row)
  return string.format("%s:%s", row.space_id, row.source_local_id)
end

local normalizeUtcTimestamp = function(timestamp)
  if type(timestamp) ~= "string" or timestamp == "" then
    return nil
  end
  return crossAppConverters.toEpochMs(timestamp)
end

local getLatestTimestamp = function(timestamps)
  local latest = nil
  for _, timestamp in pairs(timestamps) do
    local epochMs = normalizeUtcTimestamp(timestamp)
    if epochMs and (latest == nil or epochMs > latest) then
      latest = epochMs
    end
  end
  return latest
end

local getCoreTitle = function(concept)
  local coreTitle = (concept.literal_content or {}).core_title
  return type(coreTitle) == "string" and coreTitle or nil
end

local groupDbNodeRows = function(params)
  local directByResource = {}
  for _, content in ipairs(params.directContents) do
    local isDirect = type(content.space_id) == "number"
      and type(content.source_local_id) == "string"
      and content.variant == "direct"
    if isDirect then
      directByResource[getResourceKey(content)] = content
    end
  end

  local fullModifiedByResource = {}
  for _, summary in ipairs(params.fullContentSummaries) do
    local isKeyed = type(summary.space_id) == "number"
      and type(summary.source_local_id) == "string"
    if isKeyed then
      fullModifiedByResource[getResourceKey(summary)] = summary.last_modified
    end
  end

  return vim.tbl_map(function(concept)
    return {
      concept = concept,
      direct = directByResource[getResourceKey(concept)],
      fullLastModified = fullModifiedByResource[getResourceKey(concept)],
    }
  end, params.nodes)
end

local listSlotTargets = function(concept, slotTargetMap)
  if concept.concepts_of_relation then
    return concept.concepts_of_relation
  end
  local targets = {}
  for _, id in pairs(concept.reference_content or {}) do
    table.insert(targets, slotTargetMap[id])
  end
  return targets
end

local toSlots = function(concept, params)
  local nodeRidById = {}
  for _, target in ipairs(listSlotTargets(concept, params.slotTargetMap)) do
    local slotSpaceUrl = params.spaceMap[target.space_id]
    if target.space_id == concept.space_id then
      nodeRidById[target.id] = target.source_local_id
    elseif slotSpaceUrl and target.source_local_id then
      nodeRidById[target.id] = rid.spaceUriAndLocalIdToRid(
        slotSpaceUrl,
        target.source_local_id,
        SUBTYPE_NOTE
      )
    end
  end

  local slots = {}
  for key, id in pairs(concept.reference_content or {}) do
    slots[key] = nodeRidById[id]
  end
  return next(slots) and slots or nil
end

local getSchemaIds = function(concepts)
  local schemaIds = {}
  local isListed = {}
  for _, concept in ipairs(concepts) do
    local schemaId = concept.schema_id
    if type(schemaId) == "number" and not isListed[schemaId] then
      isListed[schemaId] = true
      table.insert(schemaIds, schemaId)
    end
  end
  return schemaIds
end

local toSetList = function(values)
  local list = {}
  local isListed = {}
  for _, value in ipairs(values) do
    if type(value) == "number" and not isListed[value] then
      isListed[value] = true
      table.insert(list, value)
    end
  end
  return list
end

local dbNodesToCrossApp = function(params)
  local client, nodes = params.client, params.nodes
  local authorIds = toSetList(vim.tbl_map(function(content)
    return content.author_id or false
  end, params.directContents))
  local slotTargetIds = {}
  for _, node in ipairs(nodes) do
    if node.concepts_of_relation == nil then
      vim.list_extend(
        slotTargetIds,
        vim.tbl_values(node.reference_content or {})
      )
    end
  end

  local maps = {
    spaceMap = params.spaceMap,
    accountMap = getAccountMap(client, authorIds),
    schemaMap = getConceptMap(client, getSchemaIds(nodes), params.spaceMap),
    formatMap = getSchemaFormatMap(
      client,
      getSchemaIds(vim.tbl_filter(function(node)
        return getCoreTitle(node) == nil
      end, nodes))
    ),
    slotTargetMap = getSlotTargetMap(client, toSetList(slotTargetIds)),
  }

  local crossAppNodes = {}
  for _, row in ipairs(groupDbNodeRows(params)) do
    maps.row = row
    local ok, node = pcall(M.dbNodeToCrossApp, maps)
    if ok then
      table.insert(crossAppNodes, node)
    else
      console.warn(
        string.format(
          "Skipped node %s of space %s:",
          row.concept.source_local_id,
          row.concept.space_id
        ),
        node
      )
    end
  end
  return crossAppNodes
end

---@param params { row: DbNodeRow, spaceMap: table<integer, string>, accountMap: table<integer, string>, schemaMap: table<integer, string>, formatMap: table<integer, string>, slotTargetMap: table<integer, DbSlotTarget> }
---@return CrossAppNodeWithRid
function M.dbNodeToCrossApp(params)
  local concept, direct = params.row.concept, params.row.direct
  if concept.is_schema ~= false then
    fail("Not a node instance")
  end
  if concept.schema_id == nil then
    fail("Missing node type")
  end
  if type(concept.source_local_id) ~= "string" then
    fail("Missing local id")
  end
  local spaceUrl = params.spaceMap[concept.space_id]
  if spaceUrl == nil then
    fail("Missing space")
  end
  if direct == nil then
    fail("Missing direct content")
  end

  local created = normalizeUtcTimestamp(direct.created)
  if created == nil then
    fail("Missing created date")
  end
  local modifiedAt = getLatestTimestamp({
    concept.last_modified,
    direct.last_modified,
    params.row.fullLastModified,
  }) or created

  local authorId = params.accountMap[direct.author_id or 0]
  if authorId == nil then
    fail("Missing author")
  end
  local coreTitle = getCoreTitle(concept)
    or titleContent.extractContentFromTitle(
      params.formatMap[concept.schema_id] or "",
      direct.text
    )
  local nodeType =
    asSimpleLocalId(params.schemaMap[concept.schema_id], spaceUrl)
  if nodeType == nil then
    fail("Missing node type")
  end
  return {
    rid = rid.spaceUriAndLocalIdToRid(
      spaceUrl,
      concept.source_local_id,
      SUBTYPE_NOTE
    ),
    localId = concept.source_local_id,
    createdAt = created,
    modifiedAt = modifiedAt,
    authorId = authorId,
    nodeType = nodeType,
    coreTitle = coreTitle,
    content = { direct = { value = direct.text } },
    slots = toSlots(concept, params),
    sourceData = (concept.literal_content or {}).source_data,
  }
end

---@param params { client: DGSupabaseClient, nodes: DbNodeConcept[], directContents: DbNodeContent[], fullContentSummaries: DbNodeContent[], spaceMap: table<integer, string> }
---@param callback fun(err?: DgError, nodes?: CrossAppNodeWithRid[])
function M.dbNodesToCrossApp(params, callback)
  async.run(function()
    return dbNodesToCrossApp(params)
  end, callback)
end

return M
