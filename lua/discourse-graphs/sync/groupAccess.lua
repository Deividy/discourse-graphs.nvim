local console = require("discourse-graphs.lib.console")
local contextFunctions = require("discourse-graphs.sync.contextFunctions")
local groups = require("discourse-graphs.sync.groups")
local http = require("discourse-graphs.lib.http")
local json = require("discourse-graphs.lib.json")
local lists = require("discourse-graphs.lib.lists")
local orderedSet = require("discourse-graphs.lib.orderedSet")

local M = {}

---@param groupId string
---@param sourceLocalId string
---@param spaceId integer
---@return table
function M.toAccessRecord(groupId, sourceLocalId, spaceId)
  return {
    account_uid = groupId,
    source_local_id = sourceLocalId,
    space_id = spaceId,
  }
end

---@param client DGSupabaseClient
---@param records table|table[]
---@param callback fun(err?: DgError)
function M.upsertResourceAccess(client, records, callback)
  http.upsert(client, {
    table = "ResourceAccess",
    values = records,
    options = { ignoreDuplicates = true },
  }, function(err)
    if not contextFunctions.isIgnorableUpsertError(err) then
      callback(err)
      return
    end
    callback(nil)
  end)
end

---@param params { client: DGSupabaseClient, groupIds: string[], spaceId: integer }
---@param callback fun(err?: DgError, withAccess?: table<string, true>)
function M.getGroupIdsWithSpaceAccess(params, callback)
  if #params.groupIds == 0 then
    callback(nil, {})
    return
  end
  groups.ensurePartialSpaceAccess({
    client = params.client,
    groupIds = params.groupIds,
    spaceId = params.spaceId,
  }, function(err, access)
    if err then
      callback(err, nil)
      return
    end
    if access.missing then
      console.error(
        "Could not give these groups access to the space",
        access.missing
      )
    end
    local withAccess = json.object({})
    for _, groupId in ipairs(params.groupIds) do
      if access.existing[groupId] ~= nil then
        withAccess[groupId] = true
      end
    end
    callback(nil, withAccess)
  end)
end

---@param frontmatter table
---@return string[]
function M.getPublishedToGroups(frontmatter)
  local publishedToGroups = frontmatter.publishedToGroups
  if type(publishedToGroups) ~= "table" or json.isObject(publishedToGroups) then
    return {}
  end
  return vim.tbl_filter(function(group)
    return type(group) == "string"
  end, publishedToGroups)
end

---@param params { client: DGSupabaseClient, frontmatterByNode: table<string, table> }
---@param callback fun(err?: DgError, groupsByNode?: table<string, table<string, true>>)
function M.getPublishedGroupsByNode(params, callback)
  local importedRidByNode = {}
  local importedRids = {}
  for _, node in ipairs(json.keys(params.frontmatterByNode)) do
    local importedFromRid = params.frontmatterByNode[node].importedFromRid
    if type(importedFromRid) == "string" then
      importedRidByNode[node] = importedFromRid
      table.insert(importedRids, importedFromRid)
    end
  end
  groups.getPublishedGroupIdsByRid({
    client = params.client,
    rids = lists.toUniqueList(importedRids),
  }, function(err, groupIdsByRid)
    if err then
      callback(err, nil)
      return
    end
    local groupsByNode = {}
    for node, frontmatter in pairs(params.frontmatterByNode) do
      local importedRid = importedRidByNode[node]
      local groupIds = importedRid == nil
          and M.getPublishedToGroups(frontmatter)
        or (groupIdsByRid[importedRid] or {})
      groupsByNode[node] = orderedSet.from(groupIds)
    end
    callback(nil, groupsByNode)
  end)
end

return M
