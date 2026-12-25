local async = require("discourse-graphs.utils.async")
local console = require("discourse-graphs.utils.console")
local errors = require("discourse-graphs.utils.errors")
local importNodes = require("discourse-graphs.utils.importNodes")
local importPreview = require("discourse-graphs.utils.importPreview")
local importSelection = require("discourse-graphs.utils.importSelection")
local json = require("discourse-graphs.utils.json")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local pluginModule = require("discourse-graphs.plugin")
local sharedNodes = require("discourse-graphs.utils.sharedNodes")
local spaceAuthorDisplay = require("discourse-graphs.utils.spaceAuthorDisplay")
local supabaseContext = require("discourse-graphs.utils.supabaseContext")

local M = {}

local FEATURE = "Import nodes from another space"
local FAILURE_NOTICE_MS = 5000
local SUCCESS_NOTICE_MS = 3000

---@class ImportableNode
---@field nodeInstanceId string
---@field title string
---@field spaceId integer
---@field spaceName string
---@field groupId string
---@field createdAt? integer
---@field modifiedAt? integer
---@field authorId? string

---@class GroupWithNodes
---@field groupId string
---@field nodes ImportableNode[]
---@field authorIds string[]
---@field spacePlatform string

local pluralize = function(count)
  return count ~= 1 and "s" or ""
end

local showProgress = function(message)
  vim.api.nvim_echo({ { message } }, false, {})
end

local closeWith = function(message)
  notice(message)
  return nil
end

local saveSpaceNames = function(plugin, importableNodes)
  if #importableNodes == 0 then
    return
  end
  pluginModule.saveSettings(plugin, function(settings)
    local spaceNames = json.isObject(settings.spaceNames)
        and settings.spaceNames
      or json.object({})
    for _, entry in ipairs(importableNodes) do
      spaceNames[entry.space.url] = entry.space.name
    end
    settings.spaceNames = spaceNames
  end)
end

local toGroupsWithNodes = function(importableNodes)
  local groupsWithNodes = {}
  local groupById = {}
  local isAuthorListed = {}
  for _, entry in ipairs(importableNodes) do
    local node, space = entry.node, entry.space
    local groupId = tostring(space.id)
    if not groupById[groupId] then
      groupById[groupId] = {
        groupId = groupId,
        nodes = {},
        authorIds = {},
        spacePlatform = space.platform,
      }
      isAuthorListed[groupId] = {}
      table.insert(groupsWithNodes, groupById[groupId])
    end

    local group = groupById[groupId]
    table.insert(group.nodes, {
      nodeInstanceId = node.localId,
      title = node.content.direct.value,
      spaceId = space.id,
      spaceName = space.name,
      groupId = groupId,
      createdAt = node.createdAt,
      modifiedAt = node.modifiedAt,
      authorId = node.authorId,
    })
    if not isAuthorListed[groupId][node.authorId] then
      isAuthorListed[groupId][node.authorId] = true
      table.insert(group.authorIds, node.authorId)
    end
  end
  return groupsWithNodes
end

local loadImportableNodes = function(plugin)
  local clientError, client =
    async.call(supabaseContext.getLoggedInClient, plugin)
  if clientError then
    error(clientError, 0)
  end
  if not client then
    return closeWith("Cannot get Supabase client")
  end
  local contextError, context =
    async.call(supabaseContext.getSupabaseContext, plugin)
  if contextError then
    error(contextError, 0)
  end
  if not context then
    return closeWith("Cannot get Supabase context")
  end

  local groups = lazyRequire.need("utils.groups", FEATURE)
  local groupsError, groupIds = async.call(groups.getAvailableGroupIds, client)
  if groupsError then
    error(groupsError, 0)
  end
  if #groupIds == 0 then
    return closeWith("You are not a member of any groups")
  end

  local _, userNamesByLocalId =
    async.call(importNodes.fetchUserNames, plugin, client)
  local listingError, listing = async.call(
    sharedNodes.listGroupSharedNodes,
    { client = client, currentSpaceId = context.spaceId }
  )
  if listingError then
    error(listingError, 0)
  end

  local localNodeInstanceIds = importNodes.getLocalNodeInstanceIds(plugin)
  local importableNodes = {}
  for _, node in ipairs(listing.nodes) do
    if not localNodeInstanceIds[node.localId] then
      table.insert(importableNodes, {
        node = node,
        space = sharedNodes.getSharedNodeSpace({
          node = node,
          spaces = listing.spaces,
        }),
      })
    end
  end
  saveSpaceNames(plugin, importableNodes)

  return {
    groupsWithNodes = toGroupsWithNodes(importableNodes),
    userNamesByLocalId = userNamesByLocalId or {},
  }
end

local toPreviewLines = function(previewData)
  local lines = {
    "Review what will be imported and created.",
    "",
    "Summary",
    string.format(
      "%d node%s",
      previewData.selectedNodeCount,
      pluralize(previewData.selectedNodeCount)
    ),
    string.format(
      "%d relation%s",
      previewData.relationInstanceCount,
      pluralize(previewData.relationInstanceCount)
    ),
    "",
  }
  local newTriplets = vim.tbl_filter(function(triplet)
    return triplet.isNewTriplet
  end, previewData.relationTriplets)
  local hasAnyNew = #previewData.newNodeTypeSchemas > 0
    or #previewData.newRelationTypeSchemas > 0
    or #newTriplets > 0
  if not hasAnyNew then
    table.insert(lines, "No new schemas or relations will be created.")
    return lines
  end

  table.insert(lines, "New schemas to create")
  if #previewData.newNodeTypeSchemas > 0 then
    table.insert(lines, "Node types")
    for _, nodeType in ipairs(previewData.newNodeTypeSchemas) do
      table.insert(lines, "  " .. nodeType.name)
    end
  end
  if #previewData.newRelationTypeSchemas > 0 then
    table.insert(lines, "Relation types")
    for _, relationType in ipairs(previewData.newRelationTypeSchemas) do
      local complement = relationType.complement ~= ""
          and " / " .. relationType.complement
        or ""
      table.insert(lines, "  " .. relationType.label .. complement)
    end
  end
  if #newTriplets > 0 then
    table.insert(lines, "Discourse relations")
    for _, triplet in ipairs(newTriplets) do
      table.insert(
        lines,
        string.format(
          "  %s → %s → %s",
          triplet.sourceNodeTypeName,
          triplet.relationTypeLabel,
          triplet.destNodeTypeName
        )
      )
    end
  end
  return lines
end

local openSelectStep

local runImport = function(plugin, state, selectedNodes, previewData)
  notice("Importing nodes")
  importNodes.importSelectedNodes({
    plugin = plugin,
    selectedNodes = selectedNodes,
    onProgress = function(current, total)
      showProgress(string.format("%d of %d node(s) processed", current, total))
    end,
    precomputedData = {
      nodeKeys = previewData.nodeKeys,
      keyToRid = previewData.keyToRid,
      keyToRelationEndpointId = previewData.keyToRelationEndpointId,
      relationInstances = previewData.relationInstances,
    },
  }, function(err, result)
    if err then
      console.error("Error importing nodes:", err)
      notice(
        "Import failed: " .. errors.message(err),
        FAILURE_NOTICE_MS,
        vim.log.levels.ERROR
      )
      openSelectStep(plugin, state)
      return
    end
    if result.failed > 0 then
      notice(
        string.format(
          "Import completed with some issues:\n%d files imported successfully"
            .. "\n%d files failed",
          result.success,
          result.failed
        ),
        FAILURE_NOTICE_MS
      )
      return
    end
    notice(
      string.format("Successfully imported %d node(s)", result.success),
      SUCCESS_NOTICE_MS
    )
  end)
end

local openPreviewStep = function(plugin, state, selectedNodes)
  importPreview.computeImportPreview(
    { plugin = plugin, selectedNodes = selectedNodes },
    function(err, previewData)
      if err then
        console.error("Error computing preview:", err)
        notice(
          "Failed to compute preview: " .. errors.message(err),
          FAILURE_NOTICE_MS,
          vim.log.levels.ERROR
        )
        openSelectStep(plugin, state)
        return
      end
      picker.confirm({
        title = "Import preview",
        message = table.concat(toPreviewLines(previewData), "\n"),
        confirmLabel = "Confirm Import",
        cancelLabel = "Back",
      }, function()
        runImport(plugin, state, selectedNodes, previewData)
      end, function()
        openSelectStep(plugin, state)
      end)
    end
  )
end

local makeFormatItem = function(state)
  local groupById = {}
  for _, group in ipairs(state.groupsWithNodes) do
    groupById[group.groupId] = group
  end
  local getAuthorName = function(authorId)
    return state.userNamesByLocalId[authorId] or "user " .. authorId
  end

  return function(node)
    local group = groupById[node.groupId]
    local placement =
      spaceAuthorDisplay.authorNamePlacement(group.spacePlatform)
    local headerAuthor = placement == "header"
        and group.authorIds[1]
        and string.format(" (%s)", getAuthorName(group.authorIds[1]))
      or ""
    local nodeAuthor = placement == "nodes"
        and node.authorId
        and string.format(" (%s)", getAuthorName(node.authorId))
      or ""
    return string.format(
      "📂 %s%s (%d node%s) · %s%s",
      node.spaceName,
      headerAuthor,
      #group.nodes,
      pluralize(#group.nodes),
      node.title,
      nodeAuthor
    )
  end
end

openSelectStep = function(plugin, state)
  local allNodes = {}
  for _, group in ipairs(state.groupsWithNodes) do
    vim.list_extend(allNodes, group.nodes)
  end
  if #allNodes == 0 then
    notice("No importable nodes found.")
    return
  end

  picker.selectMany(allNodes, {
    prompt = string.format(
      "Select nodes to import: %d importable node(s) found."
        .. " Select which nodes to import into your workspace.",
      #allNodes
    ),
    formatItem = makeFormatItem(state),
    isSelected = function(node)
      local key = importSelection.getImportableNodeKey(node)
      return state.selectedNodeKeys[key] == true
    end,
  }, function(chosen)
    if not chosen then
      return
    end
    state.selectedNodeKeys = {}
    for _, node in ipairs(chosen) do
      local key = importSelection.getImportableNodeKey(node)
      state.selectedNodeKeys[key] = true
    end
    local selectedNodes = importSelection.getSelectedNodes({
      groupsWithNodes = state.groupsWithNodes,
      selectedNodeKeys = state.selectedNodeKeys,
    })
    if #selectedNodes == 0 then
      notice("Please select at least one node to import")
      return
    end
    openPreviewStep(plugin, state, selectedNodes)
  end)
end

---@param plugin DiscourseGraphPlugin
---@param callback? fun(err?: DgError, groupsWithNodes?: GroupWithNodes[])
function M.loadImportableNodes(plugin, callback)
  async.run(function()
    local loaded = loadImportableNodes(plugin)
    return loaded and loaded.groupsWithNodes or nil
  end, callback)
end

---@param plugin DiscourseGraphPlugin
function M.open(plugin)
  showProgress(
    "Loading importable nodes..." .. " Fetching groups and published nodes"
  )
  async.run(function()
    return loadImportableNodes(plugin)
  end, function(err, loaded)
    if err then
      console.error("Error loading importable nodes:", err)
      notice(
        "Failed to load nodes: " .. errors.message(err),
        FAILURE_NOTICE_MS,
        vim.log.levels.ERROR
      )
      return
    end
    if not loaded then
      return
    end
    loaded.selectedNodeKeys = {}
    openSelectStep(plugin, loaded)
  end)
end

return M
