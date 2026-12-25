local config = require("discourse-graphs.config")
local console = require("discourse-graphs.utils.console")
local contextFunctions = require("discourse-graphs.utils.contextFunctions")
local errors = require("discourse-graphs.utils.errors")
local http = require("discourse-graphs.utils.http")
local rid = require("discourse-graphs.utils.rid")

local M = {}

local LOCAL_ID_BATCH_SIZE = 50
local MAX_ROWS = 1000
local SPACE_SHARING_SELECT = "space_id,group_id,sharing_permissions,"
  .. "Space!SpaceAccess_space_id_fkey!inner(url)"

---@class MyGroup
---@field id string
---@field name string

---@class SpaceSharing
---@field spaceId integer
---@field fullAccessGroupIds string[]
---@field partialAccessGroupIds string[]

local getUserId = function(client)
  return client.session and client.session.userId or ""
end

local toUniqueList = function(values)
  local seen = {}
  local unique = {}
  for _, value in ipairs(values) do
    if not seen[value] then
      seen[value] = true
      table.insert(unique, value)
    end
  end
  return unique
end

local forEachSeries = function(items, step, done)
  local visit
  visit = function(index)
    if index > #items then
      done(nil)
      return
    end
    step(items[index], function(err)
      if err then
        done(err)
        return
      end
      visit(index + 1)
    end)
  end
  visit(1)
end

local toBatches = function(items, batchSize)
  local batches = {}
  for start = 1, #items, batchSize do
    table.insert(batches, vim.list_slice(items, start, start + batchSize - 1))
  end
  return batches
end

local toFetchGroupsError = function(err)
  console.error("Error fetching groups:", err)
  return errors.new(
    "network",
    "Failed to fetch groups: " .. errors.message(err),
    err
  )
end

local getSpaceSharingByUrl = function(params, callback)
  http.select(params.client, "my_pseudo_accounts", {
    select = SPACE_SHARING_SELECT,
    ["Space.url"] = http.inList(params.spaceUris),
    sharing_permissions = "not.is.null",
  }, function(err, rows)
    if err then
      callback(err, nil)
      return
    end
    local sharingByUrl = {}
    for _, row in ipairs(rows) do
      local url = (row.Space or {}).url
      local isComplete = row.space_id ~= nil
        and row.group_id ~= nil
        and row.sharing_permissions ~= nil
        and url ~= nil
      if isComplete then
        sharingByUrl[url] = sharingByUrl[url]
          or {
            spaceId = row.space_id,
            fullAccessGroupIds = {},
            partialAccessGroupIds = {},
          }
        local sharing = sharingByUrl[url]
        local groupIds = row.sharing_permissions == "partial"
            and sharing.partialAccessGroupIds
          or sharing.fullAccessGroupIds
        table.insert(groupIds, row.group_id)
      end
    end
    callback(nil, sharingByUrl)
  end)
end

local toPartialRids = function(rids, sharingByUrl)
  local partialRids = {}
  for _, nodeRid in ipairs(toUniqueList(rids)) do
    local parsed = rid.ridToSpaceUriAndLocalId(nodeRid)
    local sharing = sharingByUrl[parsed.spaceUri]
    if sharing and #sharing.partialAccessGroupIds > 0 then
      table.insert(partialRids, {
        rid = nodeRid,
        sourceLocalId = parsed.sourceLocalId,
        sharing = sharing,
      })
    end
  end
  return partialRids
end

local toResourceKey = function(spaceId, sourceLocalId)
  return string.format("%s/%s", tostring(spaceId), sourceLocalId)
end

local collectFromBatch = function(batch, mapItem)
  local values = {}
  for _, node in ipairs(batch) do
    vim.list_extend(values, mapItem(node))
  end
  return toUniqueList(values)
end

local getGrantedGroupIdsByRid = function(params, callback)
  local partialRids = toPartialRids(params.rids, params.sharingByUrl)
  local groupCount = #collectFromBatch(partialRids, function(node)
    return node.sharing.partialAccessGroupIds
  end)
  local batchSize = math.max(
    1,
    math.min(LOCAL_ID_BATCH_SIZE, math.floor(MAX_ROWS / groupCount))
  )
  local groupIdsByRid = {}

  local fetchBatch = function(batch, done)
    http.select(params.client, "ResourceAccess", {
      select = "account_uid,space_id,source_local_id",
      space_id = http.inList(collectFromBatch(batch, function(node)
        return { node.sharing.spaceId }
      end)),
      account_uid = http.inList(collectFromBatch(batch, function(node)
        return node.sharing.partialAccessGroupIds
      end)),
      source_local_id = http.inList(collectFromBatch(batch, function(node)
        return { node.sourceLocalId }
      end)),
    }, function(err, rows)
      if err then
        done(err)
        return
      end
      local nodeByResource = {}
      for _, node in ipairs(batch) do
        local key = toResourceKey(node.sharing.spaceId, node.sourceLocalId)
        nodeByResource[key] = node
      end
      for _, row in ipairs(rows) do
        local key = toResourceKey(row.space_id, row.source_local_id)
        local node = nodeByResource[key]
        local isPartialGroup = node
          and vim.list_contains(
            node.sharing.partialAccessGroupIds,
            row.account_uid
          )
        if isPartialGroup then
          groupIdsByRid[node.rid] = groupIdsByRid[node.rid] or {}
          table.insert(groupIdsByRid[node.rid], row.account_uid)
        end
      end
      done(nil)
    end)
  end

  forEachSeries(toBatches(partialRids, batchSize), fetchBatch, function(err)
    if err then
      callback(err, nil)
      return
    end
    callback(nil, groupIdsByRid)
  end)
end

---@param client DGSupabaseClient
---@param callback fun(err?: DgError, groupIds?: string[])
function M.getAvailableGroupIds(client, callback)
  http.select(client, "group_membership", {
    select = "group_id",
    member_id = "eq." .. getUserId(client),
  }, function(err, rows)
    if err then
      callback(toFetchGroupsError(err), nil)
      return
    end
    callback(
      nil,
      vim.tbl_map(function(row)
        return row.group_id
      end, rows or {})
    )
  end)
end

---@param client DGSupabaseClient
---@param callback fun(err?: DgError, groups?: MyGroup[])
function M.getMyGroups(client, callback)
  http.select(client, "group_membership", {
    select = "group_id,my_groups!group_id(name)",
    member_id = "eq." .. getUserId(client),
  }, function(err, rows)
    if err then
      callback(toFetchGroupsError(err), nil)
      return
    end
    local groups = {}
    for _, row in ipairs(rows or {}) do
      local hasGroup = type(row.group_id) == "string"
        and type(row.my_groups) == "table"
      if hasGroup then
        table.insert(
          groups,
          { id = row.group_id, name = row.my_groups.name or row.group_id }
        )
      end
    end
    callback(nil, groups)
  end)
end

---@param params { client: DGSupabaseClient, groupIds: string[], spaceId: integer }
---@param callback fun(err?: DgError, access?: { existing: table<string, string>, missing?: table<string, string> })
function M.ensurePartialSpaceAccess(params, callback)
  http.select(params.client, "SpaceAccess", {
    select = "*",
    space_id = "eq." .. params.spaceId,
    account_uid = http.inList(params.groupIds),
  }, function(_, rows)
    local existingAccessByGroupId = {}
    for _, row in ipairs(rows or {}) do
      existingAccessByGroupId[row.account_uid] = row.permissions
    end
    local missingAccess = {}
    for _, groupId in ipairs(params.groupIds) do
      if existingAccessByGroupId[groupId] == nil then
        table.insert(missingAccess, {
          space_id = params.spaceId,
          permissions = "partial",
          account_uid = groupId,
        })
      end
    end
    if #missingAccess == 0 then
      callback(nil, { existing = existingAccessByGroupId })
      return
    end
    http.upsert(params.client, {
      table = "SpaceAccess",
      values = missingAccess,
      options = { ignoreDuplicates = true },
    }, function(upsertError)
      if not contextFunctions.isIgnorableUpsertError(upsertError) then
        local missing = {}
        for _, access in ipairs(missingAccess) do
          missing[access.account_uid] = access.permissions
        end
        callback(nil, { existing = existingAccessByGroupId, missing = missing })
        return
      end
      for _, access in ipairs(missingAccess) do
        existingAccessByGroupId[access.account_uid] = "partial"
      end
      callback(nil, { existing = existingAccessByGroupId })
    end)
  end)
end

---@param params { client: DGSupabaseClient, rids: string[] }
---@param callback fun(err?: DgError, groupIdsByRid?: table<string, string[]>)
function M.getPublishedGroupIdsByRid(params, callback)
  local result = {}
  local spaceUriByRid = {}
  local spaceUris = {}
  for _, nodeRid in ipairs(params.rids) do
    result[nodeRid] = {}
    spaceUriByRid[nodeRid] = rid.ridToSpaceUriAndLocalId(nodeRid).spaceUri
    table.insert(spaceUris, spaceUriByRid[nodeRid])
  end
  if #params.rids == 0 then
    callback(nil, result)
    return
  end

  getSpaceSharingByUrl({
    client = params.client,
    spaceUris = toUniqueList(spaceUris),
  }, function(sharingError, sharingByUrl)
    if sharingError then
      callback(sharingError, nil)
      return
    end
    getGrantedGroupIdsByRid({
      client = params.client,
      rids = params.rids,
      sharingByUrl = sharingByUrl,
    }, function(grantError, grantedGroupIdsByRid)
      if grantError then
        callback(grantError, nil)
        return
      end
      for nodeRid, spaceUri in pairs(spaceUriByRid) do
        local sharing = sharingByUrl[spaceUri]
        if sharing then
          result[nodeRid] = vim.list_extend(
            vim.list_extend({}, sharing.fullAccessGroupIds),
            grantedGroupIdsByRid[nodeRid] or {}
          )
        end
      end
      callback(nil, result)
    end)
  end)
end

return M
