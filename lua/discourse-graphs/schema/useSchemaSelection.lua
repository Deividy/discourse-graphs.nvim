local lists = require("discourse-graphs.lib.lists")

local M = {}

local NODE_TYPES = "selectedNodeTypeIds"
local RELATION_TYPES = "selectedRelationTypeIds"
local TRIPLES = "selectedRelationIds"
local TEMPLATES = "selectedTemplateNames"

local REQUIRED_BY_TRIPLE = {
  [NODE_TYPES] = { "sourceId", "destinationId" },
  [RELATION_TYPES] = { "relationshipTypeId" },
}

local REQUIRED_REASONS = {
  [NODE_TYPES] = "This node type is required by a selected "
    .. "relation triple. Remove the triple first.",
  [RELATION_TYPES] = "This relation type is required by a "
    .. "selected relation triple. Remove the triple first.",
}

---@class SchemaSelectionSource
---@field nodeTypes DiscourseNode[]
---@field relationTypes DiscourseRelationType[]
---@field relationTriples DiscourseRelation[]
---@field templateNames string[]

---@class SelectionToggleResult
---@field ok boolean
---@field reason? string

---@class SchemaSelectionState
---@field selectedNodeTypeIds table<string, boolean>
---@field selectedRelationTypeIds table<string, boolean>
---@field selectedRelationIds table<string, boolean>
---@field selectedTemplateNames table<string, boolean>

---@param nodeTypes DiscourseNode[]
---@return string[]
function M.getReferencedTemplateNames(nodeTypes)
  local names = {}
  for _, nodeType in ipairs(nodeTypes) do
    if nodeType.template and nodeType.template ~= "" then
      table.insert(names, nodeType.template)
    end
  end
  return lists.toUniqueList(names)
end

local select = function(state, key, values)
  state.ordered[key] = lists.toUniqueList(values)
  state[key] = lists.toSet(values)
end

local toggle = function(state, key, item)
  local others = vim.tbl_filter(function(candidate)
    return candidate ~= item.id
  end, state.ordered[key])
  local isAdded = item.shouldSelect and not state[key][item.id]
  if isAdded then
    table.insert(others, item.id)
  end
  if isAdded or not item.shouldSelect then
    select(state, key, others)
  end
end

local listRequiredIds = function(state, key)
  local requiredIds = {}
  for _, relation in ipairs(state.source.relationTriples) do
    if state.selectedRelationIds[relation.id] then
      for _, relationKey in ipairs(REQUIRED_BY_TRIPLE[key]) do
        table.insert(requiredIds, relation[relationKey])
      end
    end
  end
  return requiredIds
end

local selectRequired = function(state)
  for key in pairs(REQUIRED_BY_TRIPLE) do
    local ids = vim.list_slice(state.ordered[key])
    select(state, key, vim.list_extend(ids, listRequiredIds(state, key)))
  end
end

local toggleType = function(state, key, item)
  local isRequired = vim.list_contains(listRequiredIds(state, key), item.id)
  if not item.shouldSelect and isRequired then
    return { ok = false, reason = REQUIRED_REASONS[key] }
  end
  toggle(state, key, item)
  return { ok = true }
end

local addNodeTypeActions = function(state)
  state.getRequiredNodeTypeIds = function()
    return lists.toSet(listRequiredIds(state, NODE_TYPES))
  end
  state.selectAllNodeTypes = function()
    select(state, NODE_TYPES, lists.listIds(state.source.nodeTypes))
  end
  state.deselectOptionalNodeTypes = function()
    select(state, NODE_TYPES, listRequiredIds(state, NODE_TYPES))
  end
  state.toggleNodeType = function(id, shouldSelect)
    return toggleType(
      state,
      NODE_TYPES,
      { id = id, shouldSelect = shouldSelect }
    )
  end
end

local addRelationTypeActions = function(state)
  state.getRequiredRelationTypeIds = function()
    return lists.toSet(listRequiredIds(state, RELATION_TYPES))
  end
  state.selectAllRelationTypes = function()
    select(state, RELATION_TYPES, lists.listIds(state.source.relationTypes))
  end
  state.deselectOptionalRelationTypes = function()
    select(state, RELATION_TYPES, listRequiredIds(state, RELATION_TYPES))
  end
  state.toggleRelationType = function(id, shouldSelect)
    return toggleType(
      state,
      RELATION_TYPES,
      { id = id, shouldSelect = shouldSelect }
    )
  end
end

local addRelationTripleActions = function(state)
  state.selectAllRelationTriples = function()
    select(state, TRIPLES, lists.listIds(state.source.relationTriples))
    selectRequired(state)
  end
  state.deselectAllRelationTriples = function()
    select(state, TRIPLES, {})
  end
  state.toggleRelationTriple = function(id, shouldSelect)
    toggle(state, TRIPLES, { id = id, shouldSelect = shouldSelect })
    selectRequired(state)
    return { ok = true }
  end
end

local addTemplateActions = function(state)
  state.selectAllTemplates = function()
    select(state, TEMPLATES, state.source.templateNames)
  end
  state.deselectAllTemplates = function()
    select(state, TEMPLATES, {})
  end
  state.toggleTemplate = function(name, shouldSelect)
    toggle(state, TEMPLATES, { id = name, shouldSelect = shouldSelect })
    return { ok = true }
  end
end

local addPayload = function(state)
  local ordered = state.ordered
  state.hasAnySelection = function()
    return vim.iter(ordered):any(function(_, selected)
      return #selected > 0
    end)
  end

  ---@return SchemaSelection
  state.asSelectionPayload = function()
    return {
      nodeTypeIds = vim.list_slice(ordered[NODE_TYPES]),
      relationTypeIds = vim.list_slice(ordered[RELATION_TYPES]),
      discourseRelationIds = vim.list_slice(ordered[TRIPLES]),
      templateNames = vim.list_slice(ordered[TEMPLATES]),
    }
  end
end

---@param params { source: SchemaSelectionSource, initialTemplateNames?: string[] }
---@return SchemaSelectionState
function M.useSchemaSelection(params)
  local state = { source = params.source, ordered = {} }
  addNodeTypeActions(state)
  addRelationTypeActions(state)
  addRelationTripleActions(state)
  addTemplateActions(state)
  addPayload(state)

  state.selectAllNodeTypes()
  state.selectAllRelationTypes()
  state.selectAllRelationTriples()
  local templateNames = params.initialTemplateNames
    or params.source.templateNames
  select(state, TEMPLATES, templateNames)
  return state
end

return M
