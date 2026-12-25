local console = require("discourse-graphs.utils.console")
local discourseLinkFrontmatter =
  require("discourse-graphs.utils.discourseLinkFrontmatter")
local errors = require("discourse-graphs.utils.errors")
local jsString = require("discourse-graphs.utils.jsString")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local relationsStore = require("discourse-graphs.utils.relationsStore")
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

local MIN_QUERY_LENGTH = 2
local ENTRY_INDENT = "    "
local ACTION_GAP = "  "
local SOURCE_ARROW = "→"
local TARGET_ARROW = "←"
local DELETE_ACTION = "×"
local ACCEPT_ACTION = "✓"
local CURRENT_RELATIONSHIPS_TITLE = "Current Relationships"
local ADD_RELATION_LABEL = "Add a new relation"
local RELATIONSHIP_TYPE_LABEL = "Relationship Type:"
local RELATION_TYPE_PLACEHOLDER = "Select relation type"
local NODE_LABEL = "Node to link with:"
local NODE_PLACEHOLDER = "Search nodes (type at least 2 characters)..."
local LINK_HINT = "💡 You can link with:"
local CONFIRM_LABEL = "Confirm"
local CANCEL_LABEL = "Cancel"
local FEATURE = "Add a new relation"

M.KEYMAPS = {
  open = "<CR>",
  delete = "x",
  accept = "a",
  add = "n",
  toggleTentative = "t",
}

local SEARCH_ERRORS = {
  noEngine = "Search engine not initialized",
  noNodeType = "Active file does not have a node type",
  noRelationType = "Please select a relationship type first",
  noCompatibleTypes = "No compatible node types available "
    .. "for the selected relation type",
  noResults = "No matching nodes found. Try a different search term.",
}

---@class RelationTypeOption
---@field id string
---@field label string
---@field isSource boolean

---@class LinkedEntry
---@field file TFile
---@field relation RelationInstance

---@class GroupedRelation
---@field relationTypeOptions RelationTypeOption
---@field linkedEntries LinkedEntry[]

---@class RelationshipSectionRow
---@field kind "entry" | "toggleTentative" | "add"
---@field entry? LinkedEntry
---@field group? GroupedRelation
---@field isTentative? boolean

---@class RelationshipSectionContext
---@field plugin DiscourseGraphPlugin
---@field activeFile TFile
---@field row? RelationshipSectionRow
---@field toggleTentative fun()
---@field onAddStart? fun()
---@field onAddEnd? fun()

local getActiveNodeTypeId = function(plugin, activeFile)
  local frontmatter =
    discourseLinkFrontmatter.getFileFrontmatter(plugin, activeFile)
  local nodeTypeId = frontmatter and frontmatter.nodeTypeId
  return discourseLinkFrontmatter.isTruthy(nodeTypeId) and nodeTypeId or nil
end

---@param plugin DiscourseGraphPlugin
---@param activeNodeTypeId string?
---@return RelationTypeOption[]
function M.getAvailableRelationTypes(plugin, activeNodeTypeId)
  if not activeNodeTypeId then
    return {}
  end

  local options = {}
  local hasOption = function(relationTypeId, isSource)
    for _, option in ipairs(options) do
      if option.id == relationTypeId and option.isSource == isSource then
        return true
      end
    end
    return false
  end

  for _, relation in ipairs(plugin.settings.discourseRelations) do
    local isRelevant = typeUtils.isAcceptedSchema(relation)
      and (
        relation.sourceId == activeNodeTypeId
        or relation.destinationId == activeNodeTypeId
      )
    local relationType = isRelevant
      and typeUtils.getRelationTypeById(plugin, relation.relationshipTypeId)
    local isSource = relation.sourceId == activeNodeTypeId
    if relationType and not hasOption(relationType.id, isSource) then
      table.insert(options, {
        id = relationType.id,
        label = isSource and relationType.label or relationType.complement,
        isSource = isSource,
      })
    end
  end

  return options
end

---@param params { plugin: DiscourseGraphPlugin, selectedRelationType: RelationTypeOption?, activeNodeTypeId: string? }
---@return DiscourseNode[]
function M.getCompatibleNodeTypes(params)
  local plugin = params.plugin
  local selectedRelationType = params.selectedRelationType
  local activeNodeTypeId = params.activeNodeTypeId
  if not selectedRelationType or not activeNodeTypeId then
    return {}
  end

  local compatibleNodeTypes = {}
  local isListed = {}
  for _, relation in ipairs(plugin.settings.discourseRelations) do
    local activeSideId = selectedRelationType.isSource and relation.sourceId
      or relation.destinationId
    local otherSideId = selectedRelationType.isSource and relation.destinationId
      or relation.sourceId
    local isMatch = typeUtils.isAcceptedSchema(relation)
      and relation.relationshipTypeId == selectedRelationType.id
      and activeSideId == activeNodeTypeId
    if isMatch and not isListed[otherSideId] then
      isListed[otherSideId] = true
      table.insert(
        compatibleNodeTypes,
        typeUtils.getNodeTypeById(plugin, otherSideId)
      )
    end
  end
  return compatibleNodeTypes
end

local searchCompatibleNodes = function(params)
  local plugin = params.plugin
  local queryEngine = relationsStore.getQueryEngine(plugin)
  if not queryEngine.searchCompatibleNodeByTitle then
    return {}, SEARCH_ERRORS.noEngine
  end

  local activeNodeTypeId = getActiveNodeTypeId(plugin, params.activeFile)
  if not activeNodeTypeId then
    return {}, SEARCH_ERRORS.noNodeType
  end
  local selectedRelationType = params.selectedRelationType
  if not selectedRelationType then
    return {}, SEARCH_ERRORS.noRelationType
  end

  local compatibleNodeTypes = M.getCompatibleNodeTypes({
    plugin = plugin,
    selectedRelationType = selectedRelationType,
    activeNodeTypeId = activeNodeTypeId,
  })
  if #compatibleNodeTypes == 0 then
    return {}, SEARCH_ERRORS.noCompatibleTypes
  end

  local results = queryEngine:searchCompatibleNodeByTitle({
    query = params.query,
    compatibleNodeTypeIds = vim.tbl_map(function(nodeType)
      return nodeType.id
    end, compatibleNodeTypes),
    activeFile = params.activeFile,
    selectedRelationType = selectedRelationType.id,
  })
  local queryLength = vim.str_utfindex(params.query, "utf-16")
  if #results == 0 and queryLength >= MIN_QUERY_LENGTH then
    return results, SEARCH_ERRORS.noResults
  end
  return results, nil
end

---@param params { plugin: DiscourseGraphPlugin, activeFile: TFile, selectedRelationType: RelationTypeOption?, query: string }
---@return TFile[]
---@return string?
function M.searchNodes(params)
  local ok, results, searchError = pcall(searchCompatibleNodes, params)
  if not ok then
    return {}, errors.message(results)
  end
  return results, searchError
end

local noticeFailure = function(action, err)
  console.error(string.format("Failed to %s relationship:", action), err)
  notice(
    string.format("Failed to %s relationship: %s", action, errors.message(err))
  )
end

local noticeAdded = function(relationType, selectedNode, result)
  if result.alreadyExisted then
    notice(
      string.format(
        "This %s relation already exists between these nodes.",
        relationType.label
      )
    )
    return
  end
  notice(
    string.format(
      "Successfully added %s with %s",
      relationType.label,
      selectedNode.basename
    )
  )
end

---@param params { plugin: DiscourseGraphPlugin, activeFile: TFile, selectedRelationType: RelationTypeOption?, selectedNode: TFile? }
function M.addRelationship(params)
  local plugin = params.plugin
  local selectedRelationType = params.selectedRelationType
  local selectedNode = params.selectedNode
  if not selectedRelationType or not selectedNode then
    return
  end

  local relationType =
    typeUtils.getRelationTypeById(plugin, selectedRelationType.id)
  if not relationType then
    return
  end

  local activeNodeId, activeError =
    relationsStore.getNodeInstanceIdForFile(plugin, params.activeFile)
  local selectedNodeId, selectedError =
    relationsStore.getNodeInstanceIdForFile(plugin, selectedNode)
  if activeError or selectedError then
    noticeFailure("add", activeError or selectedError)
    return
  end
  if not activeNodeId or not selectedNodeId then
    notice("Could not resolve node instance IDs for the selected files.")
    return
  end

  local isSource = selectedRelationType.isSource
  relationsStore.addRelation(plugin, {
    type = selectedRelationType.id,
    source = isSource and activeNodeId or selectedNodeId,
    destination = isSource and selectedNodeId or activeNodeId,
  }, function(addError, result)
    if addError then
      noticeFailure("add", addError)
      return
    end
    noticeAdded(relationType, selectedNode, result)
  end)
end

---@param relations RelationInstance[]
---@param activeIds table<string, boolean>
---@param plugin DiscourseGraphPlugin
---@return GroupedRelation[]
function M.buildGroupedRelations(relations, activeIds, plugin)
  local groups = {}
  local groupsByKey = {}

  local getGroup = function(relation, relationType, isSource)
    local relationKey =
      string.format("%s-%s", relation.type, isSource and "source" or "target")
    if not groupsByKey[relationKey] then
      groupsByKey[relationKey] = {
        relationTypeOptions = {
          id = relationType.id,
          label = isSource and relationType.label or relationType.complement,
          isSource = isSource,
        },
        linkedEntries = {},
      }
      table.insert(groups, groupsByKey[relationKey])
    end
    return groupsByKey[relationKey]
  end

  local hasEntry = function(group, relation)
    for _, entry in ipairs(group.linkedEntries) do
      if entry.relation.id == relation.id then
        return true
      end
    end
    return false
  end

  for _, relation in ipairs(relations) do
    local relationType = typeUtils.getRelationTypeById(plugin, relation.type)
    if relationType then
      local isSource = activeIds[relation.source] == true
      local group = getGroup(relation, relationType, isSource)
      local otherId = isSource and relation.destination or relation.source
      local linkedFile = relationsStore.resolveEndpointToFile(plugin, otherId)
      if linkedFile and not hasEntry(group, relation) then
        table.insert(
          group.linkedEntries,
          { file = linkedFile, relation = relation }
        )
      end
    end
  end
  return groups
end

---@param plugin DiscourseGraphPlugin
---@param activeFile TFile
---@return { acceptedGroups: GroupedRelation[], tentativeGroups: GroupedRelation[] }
function M.loadCurrentRelationships(plugin, activeFile)
  local current = { acceptedGroups = {}, tentativeGroups = {} }
  local frontmatter =
    discourseLinkFrontmatter.getFileFrontmatter(plugin, activeFile)
  if not frontmatter then
    return current
  end

  local nodeInstanceId = frontmatter.nodeInstanceId
  local importedFromRid = frontmatter.importedFromRid
  local activeIds = {}
  if discourseLinkFrontmatter.isTruthy(nodeInstanceId) then
    activeIds[nodeInstanceId] = true
  end
  if discourseLinkFrontmatter.isTruthy(importedFromRid) then
    activeIds[importedFromRid] = true
  end
  if next(activeIds) == nil then
    return current
  end

  local relations = relationsStore.getRelationsForFile(plugin, activeFile)
  local accepted = vim.tbl_filter(function(relation)
    return relation.tentative ~= false
  end, relations)
  local tentative = vim.tbl_filter(function(relation)
    return relation.tentative == false
  end, relations)

  current.acceptedGroups = M.buildGroupedRelations(accepted, activeIds, plugin)
  current.tentativeGroups =
    M.buildGroupedRelations(tentative, activeIds, plugin)
  return current
end

---@param plugin DiscourseGraphPlugin
---@param entry LinkedEntry
---@param relationTypeId string
function M.deleteRelationship(plugin, entry, relationTypeId)
  local relationType = typeUtils.getRelationTypeById(plugin, relationTypeId)
  if not relationType then
    return
  end

  local removed, removeError =
    relationsStore.removeRelationBySourceDestinationType(
      plugin,
      entry.relation.source,
      entry.relation.destination,
      relationTypeId
    )
  if not removed then
    noticeFailure("delete", removeError)
    return
  end
  notice(
    string.format(
      "Successfully removed %s with %s",
      relationType.label,
      entry.file.basename
    )
  )
end

---@param plugin DiscourseGraphPlugin
---@param relationId string
function M.acceptRelation(plugin, relationId)
  local isUpdated, updateError =
    relationsStore.updateRelation(plugin, relationId, { tentative = true })
  if not isUpdated then
    noticeFailure("accept", updateError)
  end
end

local formatInfoTooltip = function(plugin, relation)
  local isTruthy = discourseLinkFrontmatter.isTruthy
  local hasRid = isTruthy(relation.importedFromRid)
  local hasAuthor = isTruthy(relation.authorId)
  if not hasRid and not hasAuthor then
    return nil
  end
  local user = hasAuthor
    and typeUtils.getUserNameById(plugin, relation.authorId)
  local space = hasRid
    and typeUtils.getAndFormatImportSource(
      relation.importedFromRid,
      plugin.settings.spaceNames
    )
  if hasRid and hasAuthor then
    return string.format("Relation by %s, imported from space %s", user, space)
  end
  if hasAuthor then
    return string.format("Relation by %s", user)
  end
  return string.format("Imported from space %s", space)
end

local countEntries = function(groups)
  local count = 0
  for _, group in ipairs(groups) do
    count = count + #group.linkedEntries
  end
  return count
end

local renderGroups = function(rendered, params)
  for _, group in ipairs(params.groups) do
    if #group.linkedEntries > 0 then
      local options = group.relationTypeOptions
      local arrow = options.isSource and SOURCE_ARROW or TARGET_ARROW
      table.insert(rendered.lines, string.format("%s %s", arrow, options.label))
    end
    for _, entry in ipairs(group.linkedEntries) do
      local tooltip = formatInfoTooltip(params.plugin, entry.relation)
      table.insert(
        rendered.lines,
        table.concat({
          ENTRY_INDENT,
          entry.file.basename,
          tooltip and string.format("%s(%s)", ACTION_GAP, tooltip) or "",
          ACTION_GAP,
          params.action,
        })
      )
      rendered.rows[#rendered.lines] = {
        kind = "entry",
        entry = entry,
        group = group,
        isTentative = params.isTentative,
      }
    end
  end
end

---@param params { plugin: DiscourseGraphPlugin, activeFile: TFile, showTentative: boolean }
---@return { lines: string[], rows: table<integer, RelationshipSectionRow> }
function M.render(params)
  local plugin = params.plugin
  local rendered = { lines = {}, rows = {} }
  local current = M.loadCurrentRelationships(plugin, params.activeFile)

  if countEntries(current.acceptedGroups) > 0 then
    table.insert(rendered.lines, CURRENT_RELATIONSHIPS_TITLE)
    renderGroups(rendered, {
      plugin = plugin,
      groups = current.acceptedGroups,
      action = DELETE_ACTION,
      isTentative = false,
    })
    table.insert(rendered.lines, "")
  end

  local tentativeCount = countEntries(current.tentativeGroups)
  if tentativeCount > 0 then
    table.insert(
      rendered.lines,
      string.format(
        "%s (%d) tentative %s",
        params.showTentative and "Hide" or "Show",
        tentativeCount,
        tentativeCount == 1 and "relation" or "relations"
      )
    )
    rendered.rows[#rendered.lines] = { kind = "toggleTentative" }
    if params.showTentative then
      renderGroups(rendered, {
        plugin = plugin,
        groups = current.tentativeGroups,
        action = ACCEPT_ACTION,
        isTentative = true,
      })
    end
    table.insert(rendered.lines, "")
  end

  table.insert(rendered.lines, string.format("[%s]", ADD_RELATION_LABEL))
  rendered.rows[#rendered.lines] = { kind = "add" }
  return rendered
end

local isEditorWindow = function(winid)
  return winid ~= 0
    and vim.api.nvim_win_is_valid(winid)
    and vim.api.nvim_win_get_config(winid).relative == ""
    and vim.bo[vim.api.nvim_win_get_buf(winid)].buftype == ""
end

---@param file TFile
function M.openLinkedFile(file)
  local candidates = { vim.fn.win_getid(vim.fn.winnr("#")) }
  vim.list_extend(candidates, vim.api.nvim_tabpage_list_wins(0))
  local editorWindow = vim.tbl_filter(isEditorWindow, candidates)[1]
  if editorWindow then
    vim.api.nvim_set_current_win(editorWindow)
  else
    vim.cmd("leftabove vnew")
  end
  vim.cmd.edit(vim.fn.fnameescape(file.absolutePath))
end

local formatNodePrompt = function(params)
  local compatibleNodeTypes = M.getCompatibleNodeTypes({
    plugin = params.plugin,
    selectedRelationType = params.selectedRelationType,
    activeNodeTypeId = getActiveNodeTypeId(params.plugin, params.activeFile),
  })
  local parts = {}
  if #compatibleNodeTypes > 0 then
    table.insert(parts, LINK_HINT)
  end
  for _, nodeType in ipairs(compatibleNodeTypes) do
    table.insert(parts, nodeType.name)
  end
  vim.list_extend(parts, { NODE_LABEL, NODE_PLACEHOLDER, "" })
  return table.concat(parts, " ")
end

local confirmNode = function(params, selectedNode)
  picker.select({ CONFIRM_LABEL, CANCEL_LABEL }, {
    prompt = string.format(
      "%s %s",
      params.selectedRelationType.label,
      selectedNode.basename
    ),
  }, function(choice)
    params.onEnd()
    if choice ~= CONFIRM_LABEL then
      return
    end
    M.addRelationship({
      plugin = params.plugin,
      activeFile = params.activeFile,
      selectedRelationType = params.selectedRelationType,
      selectedNode = selectedNode,
    })
  end)
end

local selectSearchResult = function(params, results)
  picker.select(results, {
    prompt = NODE_LABEL,
    formatItem = function(file)
      return file.basename
    end,
    getFile = function(file)
      return file
    end,
  }, function(selectedNode)
    if not selectedNode then
      params.onEnd()
      return
    end
    confirmNode(params, selectedNode)
  end)
end

local selectNode = function(params)
  picker.input({ prompt = formatNodePrompt(params) }, function(text)
    if not text then
      params.onEnd()
      return
    end
    local results, searchError = M.searchNodes({
      plugin = params.plugin,
      activeFile = params.activeFile,
      selectedRelationType = params.selectedRelationType,
      query = jsString.trim(text),
    })
    if searchError then
      params.onEnd()
      notice(string.format("Search error: %s", searchError))
      return
    end
    if #results == 0 then
      params.onEnd()
      return
    end
    selectSearchResult(params, results)
  end)
end

local ignoreEnd = function() end

---@param params { plugin: DiscourseGraphPlugin, editor?: Editor, file?: TFile, onEnd?: fun() }
function M.openAddRelationship(params)
  local plugin = params.plugin
  local activeFile = params.file
  local onEnd = params.onEnd or ignoreEnd
  if not activeFile then
    onEnd()
    notice("No file is open")
    return
  end

  local activeNodeTypeId = getActiveNodeTypeId(plugin, activeFile)
  if not activeNodeTypeId then
    onEnd()
    notice("Not a discourse node (no nodeTypeId)")
    return
  end
  local availableRelationTypes =
    M.getAvailableRelationTypes(plugin, activeNodeTypeId)
  if #availableRelationTypes == 0 then
    onEnd()
    notice("No relations are set up for this node type")
    return
  end
  local onSelect = errors.guard(FEATURE, function(selectedRelationType)
    if not selectedRelationType then
      onEnd()
      return
    end
    selectNode({
      plugin = plugin,
      activeFile = activeFile,
      selectedRelationType = selectedRelationType,
      onEnd = onEnd,
    })
  end)

  if #availableRelationTypes == 1 then
    onSelect(availableRelationTypes[1])
    return
  end
  picker.select(availableRelationTypes, {
    prompt = string.format(
      "%s %s",
      RELATIONSHIP_TYPE_LABEL,
      RELATION_TYPE_PLACEHOLDER
    ),
    formatItem = function(option)
      return option.label
    end,
  }, onSelect)
end

local startAddRelationship = function(context)
  if context.onAddStart then
    context.onAddStart()
  end
  M.openAddRelationship({
    plugin = context.plugin,
    file = context.activeFile,
    onEnd = context.onAddEnd,
  })
end

local ACTIONS = {
  open = function(context)
    local row = context.row
    if row.kind == "entry" then
      M.openLinkedFile(row.entry.file)
      return
    end
    if row.kind == "add" then
      startAddRelationship(context)
      return
    end
    context.toggleTentative()
  end,
  delete = function(context)
    local row = context.row
    if row.kind == "entry" and not row.isTentative then
      M.deleteRelationship(
        context.plugin,
        row.entry,
        row.group.relationTypeOptions.id
      )
    end
  end,
  accept = function(context)
    local row = context.row
    if row.kind == "entry" and row.isTentative then
      M.acceptRelation(context.plugin, row.entry.relation.id)
    end
  end,
  add = startAddRelationship,
  toggleTentative = function(context)
    context.toggleTentative()
  end,
}

local ROW_ACTIONS = { open = true, delete = true, accept = true }

---@param name "open" | "delete" | "accept" | "add" | "toggleTentative"
---@param context RelationshipSectionContext?
function M.runAction(name, context)
  if not context then
    return
  end
  if ROW_ACTIONS[name] and not context.row then
    return
  end
  ACTIONS[name](context)
end

---@param bufnr integer
---@param getContext fun(): RelationshipSectionContext?
function M.setKeymaps(bufnr, getContext)
  for name, key in pairs(M.KEYMAPS) do
    vim.keymap.set(
      "n",
      key,
      errors.guard(FEATURE, function()
        M.runAction(name, getContext())
      end),
      { buffer = bufnr, nowait = true, desc = name }
    )
  end
end

return M
