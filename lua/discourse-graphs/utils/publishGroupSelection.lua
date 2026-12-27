local async = require("discourse-graphs.utils.async")
local config = require("discourse-graphs.config")
local console = require("discourse-graphs.utils.console")
local errors = require("discourse-graphs.utils.errors")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local groups = require("discourse-graphs.utils.groups")
local http = require("discourse-graphs.utils.http")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local lists = require("discourse-graphs.utils.lists")
local notice = require("discourse-graphs.utils.notice").notice
local publishNode = require("discourse-graphs.utils.publishNode")
local supabaseContext = require("discourse-graphs.utils.supabaseContext")
local values = require("discourse-graphs.utils.values")

local M = {}

local FEATURE = "Publish current node to lab space"
local INFO_NOTICE_MS = 3000
local ERROR_NOTICE_MS = 5000
local SECRET_TOKEN_EXPIRY_INTERVAL = "45s"
local CONNECTION_FAILURE = "Failed to connect to the database"

M.PUBLISH_TO_ALL_ITEM_ID = "__publish_to_all_groups__"
M.getPublishedToGroups = publishNode.getPublishedToGroups

---@class PublishGroupOption
---@field id string
---@field name string
---@field isPublished boolean

---@class PublishGroupSuggestItem: PublishGroupOption
---@field isPublishToAll? boolean

local needSync = function()
  return lazyRequire.need("utils.syncDgNodesToSupabase", FEATURE)
end

local toPlural = function(count)
  return count == 1 and "" or "s"
end

local encodeURIComponent = function(value)
  return (
    value:gsub("[^%w%-_%.!~%*'%(%)]", function(character)
      return string.format("%%%02X", character:byte())
    end)
  )
end

local nextRoot = function()
  local nextApiRoot = config.get().nextApiRoot or ""
  if nextApiRoot == "" then
    local _, configError = config.getSupabaseConfig()
    return nil, configError
  end
  local parts = vim.split(nextApiRoot, "/", { plain = true })
  return table.concat(vim.list_slice(parts, 1, 3), "/") .. "/", nil
end

local readFrontmatter = function(file)
  local frontmatter = frontmatterUtils.getFrontmatter(file)
  if not frontmatter then
    return nil, errors.new("unreadable", "File metadata not available")
  end
  return frontmatter, nil
end

local getClient = function(plugin, callback)
  supabaseContext.getLoggedInClient(plugin, function(err, client)
    if not client then
      callback(err or errors.new("network", "Cannot connect to database"), nil)
      return
    end
    callback(nil, client)
  end)
end

---@param err unknown
function M.notifyPublishError(err)
  notice(
    string.format("Publish failed: %s", errors.message(err)),
    ERROR_NOTICE_MS,
    vim.log.levels.ERROR
  )
  console.error("Publish failed:", err)
end

---@param groupOptions PublishGroupOption[]
---@return PublishGroupOption[]
function M.getUnpublishedGroups(groupOptions)
  return vim.tbl_filter(function(group)
    return not group.isPublished
  end, groupOptions)
end

---@param params { groups: PublishGroupOption[] }
---@return PublishGroupSuggestItem[]
function M.buildPublishGroupPickerItems(params)
  local items = {}
  table.insert(items, {
    id = M.PUBLISH_TO_ALL_ITEM_ID,
    name = "Publish to all groups",
    isPublished = #M.getUnpublishedGroups(params.groups) == 0,
    isPublishToAll = true,
  })
  return vim.list_extend(items, params.groups)
end

---@param item PublishGroupSuggestItem
---@return boolean
function M.isPublishToAllItem(item)
  return item.isPublishToAll == true
end

---@param plugin DiscourseGraphPlugin
---@param callback fun(err?: DgError, groups?: MyGroup[])
function M.loadMyGroups(plugin, callback)
  getClient(plugin, function(err, client)
    if err then
      callback(err, nil)
      return
    end
    groups.getMyGroups(client, callback)
  end)
end

---@param myGroups MyGroup[]
---@param publishedToGroups string[]
---@return PublishGroupOption[]
function M.withPublishedState(myGroups, publishedToGroups)
  return vim.tbl_map(function(group)
    return {
      id = group.id,
      name = group.name,
      isPublished = vim.list_contains(publishedToGroups, group.id),
    }
  end, myGroups)
end

---@param params { plugin: DiscourseGraphPlugin, file: TFile, frontmatter: table, groupId: string }
---@param callback fun(err?: DgError)
function M.publishNodeToSelectedGroup(params, callback)
  local publishedToGroups = publishNode.getPublishedToGroups(params.frontmatter)
  if vim.list_contains(publishedToGroups, params.groupId) then
    callback(errors.new("invalidArgument", "Already shared with this group"))
    return
  end
  local nodeInstanceId = params.frontmatter.nodeInstanceId
  if type(nodeInstanceId) ~= "string" or nodeInstanceId == "" then
    callback(errors.new("invalidArgument", "Please sync the node first"))
    return
  end
  publishNode.publishNode({
    plugin = params.plugin,
    file = params.file,
    frontmatter = params.frontmatter,
    groupId = params.groupId,
  }, callback)
end

local addPublishedGroups = function(file, groupIds)
  local result = frontmatterUtils.processFrontMatter(file, function(fm)
    fm.publishedToGroups = lists.toUniqueList(
      vim.list_extend(publishNode.getPublishedToGroups(fm), groupIds)
    )
  end)
  if result.error then
    error(result.error, 0)
  end
end

---@param params { plugin: DiscourseGraphPlugin, file: TFile }
---@param callback fun(err?: DgError, publishedCount?: integer)
function M.publishNodeToAllGroups(params, callback)
  local plugin, file = params.plugin, params.file
  local frontmatter, frontmatterError = readFrontmatter(file)
  if not frontmatter then
    callback(frontmatterError, nil)
    return
  end

  async.run(function()
    local client = async.await(getClient, plugin)
    local existingPublish = publishNode.getPublishedToGroups(frontmatter)
    local toPublish = vim.tbl_filter(function(groupId)
      return not vim.list_contains(existingPublish, groupId)
    end, async.await(groups.getAvailableGroupIds, client))
    if #toPublish == 0 then
      return 0
    end
    if not values.toNonEmptyString(frontmatter.nodeInstanceId) then
      error(errors.new("invalidArgument", "Please sync the node first"), 0)
    end

    async.await(needSync().syncAllNodesAndRelations, plugin, {})
    for _, groupId in ipairs(toPublish) do
      async.await(publishNode.publishNodeToGroup, {
        plugin = plugin,
        file = file,
        frontmatter = frontmatter,
        myGroup = groupId,
        skipFrontmatterUpdate = true,
      })
    end
    addPublishedGroups(file, toPublish)
    return #toPublish
  end, callback)
end

---@param params { plugin: DiscourseGraphPlugin, file: TFile, groupId: string }
---@param callback fun(err?: DgError)
function M.publishToSelectedGroupWithNotice(params, callback)
  local frontmatter, frontmatterError = readFrontmatter(params.file)
  if not frontmatter then
    callback(frontmatterError)
    return
  end
  M.publishNodeToSelectedGroup({
    plugin = params.plugin,
    file = params.file,
    frontmatter = frontmatter,
    groupId = params.groupId,
  }, function(err)
    if err then
      callback(err)
      return
    end
    notice("Published successfully", INFO_NOTICE_MS)
    callback(nil)
  end)
end

---@param params { plugin: DiscourseGraphPlugin, file: TFile }
---@param callback fun(err?: DgError)
function M.publishToAllGroupsWithNotice(params, callback)
  M.publishNodeToAllGroups(params, function(err, publishedCount)
    if err then
      callback(err)
      return
    end
    if publishedCount == 0 then
      notice("Already published to all groups", INFO_NOTICE_MS)
      callback(nil)
      return
    end
    notice(
      string.format(
        "Published to %d group%s",
        publishedCount,
        toPlural(publishedCount)
      ),
      INFO_NOTICE_MS
    )
    callback(nil)
  end)
end

---@param params { plugin: DiscourseGraphPlugin, file: TFile }
function M.openPublishGroupPicker(params)
  local plugin = params.plugin
  local file = params.file

  local notifyFailure = function(err)
    if err then
      M.notifyPublishError(err)
    end
  end
  local onChoose = function(item)
    if M.isPublishToAllItem(item) then
      M.publishToAllGroupsWithNotice(params, notifyFailure)
      return
    end
    if item.isPublished then
      return
    end
    M.publishToSelectedGroupWithNotice(
      { plugin = plugin, file = file, groupId = item.id },
      notifyFailure
    )
  end

  M.loadMyGroups(plugin, function(err, myGroups)
    if err then
      notice(errors.message(err), ERROR_NOTICE_MS)
      return
    end
    local frontmatter = frontmatterUtils.getFrontmatter(file) or {}
    local groupOptions = M.withPublishedState(
      myGroups,
      publishNode.getPublishedToGroups(frontmatter)
    )
    if #groupOptions == 0 then
      notice("You are not a member of any groups", ERROR_NOTICE_MS)
      return
    end
    require("discourse-graphs.components.PublishGroupSuggestModal").open({
      items = M.buildPublishGroupPickerItems({
        groups = groupOptions,
      }),
      onChoose = onChoose,
    })
  end)
end

---@param plugin DiscourseGraphPlugin
---@param callback? fun(err?: DgError, url?: string)
function M.openGroupManagement(plugin, callback)
  local finish = callback or function() end
  local failConnection = function(cause)
    notice(CONNECTION_FAILURE, INFO_NOTICE_MS)
    finish(errors.new("network", CONNECTION_FAILURE, cause), nil)
  end

  supabaseContext.getLoggedInClient(plugin, function(clientError, client)
    if not client or not client.session then
      failConnection(clientError)
      return
    end
    http.rpc(client, "create_secret_token", {
      v_payload = http.encodeBody({
        access_token = client.session.accessToken,
        refresh_token = client.session.refreshToken,
      }),
      expiry_interval = SECRET_TOKEN_EXPIRY_INTERVAL,
    }, function(tokenError, token)
      if tokenError or type(token) ~= "string" then
        failConnection(tokenError)
        return
      end
      if token == "" then
        finish(nil, nil)
        return
      end
      local root, rootError = nextRoot()
      if not root then
        notice(errors.message(rootError), ERROR_NOTICE_MS)
        finish(rootError, nil)
        return
      end
      local url = string.format(
        "%sauth/token?t=%s&url=/auth/group",
        root,
        encodeURIComponent(token)
      )
      vim.ui.open(url)
      finish(nil, url)
    end)
  end)
end

return M
