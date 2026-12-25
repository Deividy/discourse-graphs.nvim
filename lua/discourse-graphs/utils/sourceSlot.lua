local SOURCE_SLOT = require("discourse-graphs.constants").SOURCE_SLOT
local console = require("discourse-graphs.utils.console")
local http = require("discourse-graphs.utils.http")
local jsString = require("discourse-graphs.utils.jsString")
local rid = require("discourse-graphs.utils.rid")

local M = {}

M.SOURCE_SLOT_PROBE_SELECT =
  "reference_content, concepts_of_relation(id, space_id, source_local_id)"

---@class SourceSlotProbeRow
---@field source_local_id? string
---@field reference_content? table
---@field concepts_of_relation { id?: integer, space_id?: integer, source_local_id?: string }[]

local indexNodesByEndpoint = function(params)
  local index = {}
  for _, node in ipairs(params.nodes) do
    index[node.nodeInstanceId] = node
    local localRid = rid.spaceUriAndLocalIdToRid(
      params.localSpaceUri,
      node.nodeInstanceId,
      "note"
    )
    index[localRid] = node
    local importedFromRid = node.frontmatter.importedFromRid
    if type(importedFromRid) == "string" then
      index[importedFromRid] = node
    end
  end
  return index
end

local isSourceNodeType = function(nodeType)
  return nodeType ~= nil and jsString.toLowerCase(nodeType.name) == "source"
end

local isEarlier = function(relation, other)
  local hasBothDates = type(relation.created) == "number"
    and type(other.created) == "number"
  if hasBothDates and relation.created ~= other.created then
    return relation.created < other.created
  end
  return jsString.localeCompare(relation.id, other.id) < 0
end

local storedSourceDocumentOf = function(row)
  local content = row.reference_content
  if type(content) ~= "table" or vim.islist(content) then
    return nil
  end
  local conceptId = content[SOURCE_SLOT]
  if type(conceptId) ~= "number" then
    return nil
  end
  for _, candidate in ipairs(row.concepts_of_relation or {}) do
    if candidate.id == conceptId then
      return {
        spaceId = candidate.space_id,
        localId = candidate.source_local_id,
      }
    end
  end
  return nil
end

local storedMatchesWanted = function(params)
  local stored, wanted = params.stored, params.wanted
  if wanted == nil then
    return stored == nil
  end
  if stored == nil then
    return false
  end
  if rid.isRid(wanted) then
    return stored.spaceId ~= params.spaceId
      and stored.localId == rid.ridToSpaceUriAndLocalId(wanted).sourceLocalId
  end
  return stored.spaceId == params.spaceId and stored.localId == wanted
end

---@param node DiscourseNodeInWorkspace
---@return string
function M.referenceIdOf(node)
  local importedFromRid = node.frontmatter.importedFromRid
  if type(importedFromRid) == "string" then
    return importedFromRid
  end
  return node.nodeInstanceId
end

---@param params { relations: RelationInstance[], nodes: DiscourseNodeInWorkspace[], localSpaceUri: string, nodeTypesById: table<string, DiscourseNode> }
---@return table<string, string>
function M.indexSourceSlotValues(params)
  local nodesByEndpoint = indexNodesByEndpoint(params)
  local earliestByNodeId = {}
  for _, relation in ipairs(params.relations) do
    local node = nodesByEndpoint[relation.source]
    local sourceDocumentNode = nodesByEndpoint[relation.destination]
    local sourceType = sourceDocumentNode
      and params.nodeTypesById[sourceDocumentNode.nodeTypeId]
    local isCandidate = relation.tentative ~= false
      and node ~= nil
      and isSourceNodeType(sourceType)
    local current = isCandidate and earliestByNodeId[node.nodeInstanceId]
    local isEarliest = isCandidate
      and (not current or isEarlier(relation, current.relation))
    if isEarliest then
      earliestByNodeId[node.nodeInstanceId] =
        { relation = relation, sourceDocumentNode = sourceDocumentNode }
    end
  end

  local sourceSlotByNodeId = {}
  for nodeInstanceId, candidate in pairs(earliestByNodeId) do
    sourceSlotByNodeId[nodeInstanceId] =
      M.referenceIdOf(candidate.sourceDocumentNode)
  end
  return sourceSlotByNodeId
end

---@param params { rows: SourceSlotProbeRow[], sourceSlotByNodeId: table<string, string>, spaceId: integer }
---@return table<string, true>
function M.findStaleSourceSlotNodeIds(params)
  local stale = {}
  for _, row in ipairs(params.rows) do
    local matches = row.source_local_id == nil
      or storedMatchesWanted({
        stored = storedSourceDocumentOf(row),
        wanted = params.sourceSlotByNodeId[row.source_local_id],
        spaceId = params.spaceId,
      })
    if not matches then
      stale[row.source_local_id] = true
    end
  end
  return stale
end

---@param params { sourceSlotByNodeId: table<string, string>, client: DGSupabaseClient, spaceId: integer, pendingNodeIds: table<string, true> }
---@param callback fun(err?: DgError, kept?: table<string, string>)
function M.filterAvailableSourceSlotValues(params, callback)
  local sourceIds = {}
  local available = {}
  for _, sourceId in pairs(params.sourceSlotByNodeId) do
    if available[sourceId] == nil then
      available[sourceId] = false
      table.insert(sourceIds, sourceId)
    end
  end

  local finish = function()
    local kept = {}
    for nodeInstanceId, sourceId in pairs(params.sourceSlotByNodeId) do
      if available[sourceId] then
        kept[nodeInstanceId] = sourceId
      else
        console.warn(
          string.format(
            "Source %s is not in the database yet; "
              .. "pushing node %s without %s",
            sourceId,
            nodeInstanceId,
            SOURCE_SLOT
          )
        )
      end
    end
    callback(nil, kept)
  end

  local checkNext
  checkNext = function(index)
    local sourceId = sourceIds[index]
    if sourceId == nil then
      finish()
      return
    end
    if not rid.isRid(sourceId) and params.pendingNodeIds[sourceId] then
      available[sourceId] = true
      checkNext(index + 1)
      return
    end
    http.rpc(
      params.client,
      "rid_or_local_id_to_concept_db_id",
      { rid = sourceId, default_space_id = params.spaceId },
      function(err, data)
        if err then
          callback(err, nil)
          return
        end
        available[sourceId] = data ~= nil
        checkNext(index + 1)
      end
    )
  end
  checkNext(1)
end

return M
