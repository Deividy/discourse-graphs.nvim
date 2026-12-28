local async = require("discourse-graphs.lib.async")
local console = require("discourse-graphs.lib.console")
local contextFunctions = require("discourse-graphs.sync.contextFunctions")
local date = require("discourse-graphs.lib.date")
local errors = require("discourse-graphs.lib.errors")
local frontmatterUtils = require("discourse-graphs.host.frontmatter")
local groupAccess = require("discourse-graphs.sync.groupAccess")
local groups = require("discourse-graphs.sync.groups")
local http = require("discourse-graphs.lib.http")
local nodeAssets = require("discourse-graphs.sync.syncPublishedNodeAssets")
local publishRelations = require("discourse-graphs.sync.publishRelations")
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local sync = require("discourse-graphs.sync.syncDgNodesToSupabase")
local values = require("discourse-graphs.lib.values")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

---@class PublishNodeParams
---@field plugin DiscourseGraphPlugin
---@field file TFile
---@field frontmatter table
---@field groupId? string

---@class PublishNodeToGroupParams
---@field plugin DiscourseGraphPlugin
---@field file TFile
---@field frontmatter table
---@field myGroup string
---@field skipFrontmatterUpdate? boolean

local publishSchema = function(params, callback)
  http.maybeSingle(params.client, "Concept", {
    select = "source_local_id",
    space_id = "eq." .. params.spaceId,
    is_schema = "eq.true",
    source_local_id = "eq." .. params.nodeTypeId,
  }, function(err, schema)
    if err then
      console.error("Error checking schema existence:", err)
    end
    if not schema then
      callback()
      return
    end
    local record = groupAccess.toAccessRecord(
      params.groupId,
      params.nodeTypeId,
      params.spaceId
    )
    groupAccess.upsertResourceAccess(
      params.client,
      record,
      function(publishError)
        if publishError then
          console.error("Error publishing schema:", publishError)
        end
        callback()
      end
    )
  end)
end

---@param params PublishNodeParams
---@param callback fun(err?: DgError)
function M.publishNode(params, callback)
  local plugin = params.plugin
  async.run(function()
    local client = supabaseContext.needClient(plugin, "Cannot get client")
    local groupIds = async.await(groups.getAvailableGroupIds, client)
    if #groupIds == 0 then
      errors.raise("invalidArgument", "Cannot get group")
    end
    async.await(sync.syncAllNodesAndRelations, plugin, {})

    local commonGroups = vim.tbl_filter(function(group)
      return vim.list_contains(groupIds, group)
    end, groupAccess.getPublishedToGroups(params.frontmatter))
    local myGroup = params.groupId or commonGroups[1] or groupIds[1]
    if not vim.list_contains(groupIds, myGroup) then
      errors.raise("invalidArgument", "You are not a member of that group")
    end
    async.await(M.publishNodeToGroup, {
      plugin = plugin,
      file = params.file,
      frontmatter = params.frontmatter,
      myGroup = myGroup,
    })
  end, callback)
end

local grantNodeAccess = function(client, spaceId, params)
  local nodeTypeId = values.toNonEmptyString(params.frontmatter.nodeTypeId)
  local spaceAccessError = async.call(http.upsert, client, {
    table = "SpaceAccess",
    values = {
      account_uid = params.myGroup,
      space_id = spaceId,
      permissions = "partial",
    },
    options = { ignoreDuplicates = true },
  })
  if not contextFunctions.isIgnorableUpsertError(spaceAccessError) then
    error(spaceAccessError, 0)
  end
  async.await(
    groupAccess.upsertResourceAccess,
    client,
    groupAccess.toAccessRecord(
      params.myGroup,
      params.frontmatter.nodeInstanceId,
      spaceId
    )
  )
  if nodeTypeId then
    async.call(publishSchema, {
      client = client,
      spaceId = spaceId,
      nodeTypeId = nodeTypeId,
      groupId = params.myGroup,
    })
  end
end

local findLastModified = function(file, attachments)
  local lastModified = (workspace.stat(file) or { mtime = 0 }).mtime
  for _, attachment in ipairs(attachments) do
    local stats = workspace.stat(attachment.file) or { mtime = 0 }
    lastModified = math.max(lastModified, stats.mtime)
  end
  return lastModified
end

local addPublishedGroup = function(file, myGroup)
  local result = frontmatterUtils.processFrontMatter(file, function(fm)
    local current = groupAccess.getPublishedToGroups(fm)
    if not vim.list_contains(current, myGroup) then
      table.insert(current, myGroup)
      fm.publishedToGroups = current
    end
  end)
  errors.raiseIf(result.error)
end

---@param params PublishNodeToGroupParams
---@param callback fun(err?: DgError)
function M.publishNodeToGroup(params, callback)
  local plugin, file, myGroup = params.plugin, params.file, params.myGroup
  local nodeId = values.toNonEmptyString(params.frontmatter.nodeInstanceId)
  if not nodeId then
    callback(errors.new("invalidArgument", "Please sync the node first"))
    return
  end

  async.run(function()
    local spaceId =
      supabaseContext.needContext(plugin, "Cannot get context").spaceId
    local client = supabaseContext.needClient(plugin, "Cannot get client")
    local content = async.await(http.maybeSingle, client, "my_contents", {
      select = "last_modified",
      source_local_id = "eq." .. nodeId,
      space_id = "eq." .. spaceId,
      variant = "eq.full",
    })
    if not content then
      errors.raise("network", "no data while fetching node")
    end

    local attachments = nodeAssets.findEmbeddedAttachments(plugin, file)
    local isListed = vim.list_contains(
      groupAccess.getPublishedToGroups(params.frontmatter),
      myGroup
    )
    local isUpToDate = findLastModified(file, attachments)
      <= date.toEpochMs(content.last_modified)
    if not (isListed and isUpToDate) then
      grantNodeAccess(client, spaceId, params)
    end

    local relationsError = async.call(publishRelations.publishNodeRelations, {
      plugin = plugin,
      client = client,
      nodeId = nodeId,
      myGroup = myGroup,
      spaceId = spaceId,
    })
    if relationsError then
      console.error("Could not publish relations", relationsError)
    end
    async.await(nodeAssets.syncPublishedNodeAssets, {
      plugin = plugin,
      client = client,
      nodeId = nodeId,
      spaceId = spaceId,
      file = file,
      attachments = attachments,
    })
    if not params.skipFrontmatterUpdate and not isListed then
      addPublishedGroup(file, myGroup)
    end
  end, callback)
end

return M
