local async = require("discourse-graphs.utils.async")
local dbToCrossAppConverters =
  require("discourse-graphs.utils.dbToCrossAppConverters")
local errors = require("discourse-graphs.utils.errors")
local http = require("discourse-graphs.utils.http")
local jsString = require("discourse-graphs.utils.jsString")
local rid = require("discourse-graphs.utils.rid")

local M = {}

local CONCEPT_COLUMNS_WITH_SLOTS = "core_title:literal_content->>core_title,"
  .. " is_schema, last_modified, schema_id, source_local_id, space_id,"
  .. " reference_content,"
  .. " concepts_of_relation(id, space_id, source_local_id)"
local DIRECT_CONTENT_COLUMNS =
  "author_id, created, last_modified, source_local_id, space_id, text, variant"
local FULL_CONTENT_SUMMARY_COLUMNS = "last_modified, source_local_id, space_id"
local SPACE_COLUMNS = "id, name, platform, url"

---@class SharedNodeSpace
---@field id integer
---@field name string
---@field platform string
---@field url string

---@class SharedNodeListing
---@field nodes CrossAppNodeWithRid[]
---@field spaces table<string, SharedNodeSpace>

local selectOrRaise = function(client, tableName, query)
  local err, rows = async.call(http.select, client, tableName, query)
  if err then
    error(err, 0)
  end
  return rows or {}
end

local getAssociatedSpaces = function(client, concepts, currentSpaceId)
  local associatedSpaceIds = {}
  for _, concept in ipairs(concepts) do
    table.insert(associatedSpaceIds, concept.space_id)
  end
  for _, concept in ipairs(concepts) do
    for _, target in ipairs(concept.concepts_of_relation or {}) do
      table.insert(associatedSpaceIds, target.space_id)
    end
  end
  table.insert(associatedSpaceIds, currentSpaceId)
  return selectOrRaise(client, "my_spaces", {
    select = SPACE_COLUMNS,
    id = http.inList(associatedSpaceIds),
  })
end

local getSharedNodeRows = function(client, currentSpaceId)
  local otherSpaces = "neq." .. currentSpaceId
  local concepts = selectOrRaise(client, "my_concepts", {
    select = CONCEPT_COLUMNS_WITH_SLOTS,
    space_id = otherSpaces,
    is_schema = "eq.false",
    is_relation = "eq.false",
  })
  local directContents = selectOrRaise(client, "my_contents", {
    select = DIRECT_CONTENT_COLUMNS,
    space_id = otherSpaces,
    variant = "eq.direct",
  })
  local fullContentSummaries = selectOrRaise(client, "my_contents", {
    select = FULL_CONTENT_SUMMARY_COLUMNS,
    space_id = otherSpaces,
    variant = "eq.full",
  })
  return {
    nodes = concepts,
    directContents = directContents,
    fullContentSummaries = fullContentSummaries,
    spaces = getAssociatedSpaces(client, concepts, currentSpaceId),
  }
end

local toSharedNodeListing = function(client, rows)
  local spaceMap = {}
  local spaces = {}
  for _, space in ipairs(rows.spaces) do
    spaceMap[space.id] = space.url
    spaces[space.url] = space
  end

  local err, nodes = async.call(dbToCrossAppConverters.dbNodesToCrossApp, {
    client = client,
    nodes = vim.tbl_map(function(concept)
      local withLiteral = vim.tbl_extend("force", {}, concept)
      withLiteral.core_title = nil
      withLiteral.literal_content = { core_title = concept.core_title }
      return withLiteral
    end, rows.nodes),
    directContents = rows.directContents,
    fullContentSummaries = rows.fullContentSummaries,
    spaceMap = spaceMap,
  })
  if err then
    error(err, 0)
  end
  jsString.sortStable(nodes, function(left, right)
    if left.modifiedAt ~= right.modifiedAt then
      return right.modifiedAt - left.modifiedAt
    end
    return jsString.localeCompare(
      left.content.direct.value,
      right.content.direct.value
    )
  end)
  return { nodes = nodes, spaces = spaces }
end

---@param params { client: DGSupabaseClient, currentSpaceId: integer }
---@param callback fun(err?: DgError, listing?: SharedNodeListing)
function M.listGroupSharedNodes(params, callback)
  async.run(function()
    local rows = getSharedNodeRows(params.client, params.currentSpaceId)
    return toSharedNodeListing(params.client, rows)
  end, callback)
end

---@param params { node: CrossAppNodeWithRid, spaces: table<string, SharedNodeSpace> }
---@return SharedNodeSpace
function M.getSharedNodeSpace(params)
  local spaceUri = rid.ridToSpaceUriAndLocalId(params.node.rid).spaceUri
  local space = params.spaces[spaceUri]
  if space == nil then
    error(errors.new("unknown", "Missing the space of " .. params.node.rid), 0)
  end
  return space
end

return M
