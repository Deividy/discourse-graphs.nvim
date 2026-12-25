local M = {}

local REQUIRED_NODE_TYPE_REASON = "This node type is required by a selected "
  .. "relation triple. Remove the triple first."
local REQUIRED_RELATION_TYPE_REASON = "This relation type is required by a "
  .. "selected relation triple. Remove the triple first."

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

local pluck = function(items, key)
  return vim.tbl_map(function(item)
    return item[key]
  end, items)
end

local unique = function(values)
  local seen = {}
  return vim.tbl_filter(function(value)
    local isFirst = not seen[value]
    seen[value] = true
    return isFirst
  end, values)
end

local toSet = function(values)
  local set = {}
  for _, value in ipairs(values) do
    set[value] = true
  end
  return set
end

---@param nodeTypes DiscourseNode[]
---@return string[]
function M.getReferencedTemplateNames(nodeTypes)
  local names = {}
  for _, nodeType in ipairs(nodeTypes) do
    if nodeType.template and nodeType.template ~= "" then
      table.insert(names, nodeType.template)
    end
  end
  return unique(names)
end

---@param params { source: SchemaSelectionSource, initialTemplateNames?: string[] }
---@return SchemaSelectionState
function M.useSchemaSelection(params)
  local source = params.source
  local nodeTypeIds = pluck(source.nodeTypes, "id")
  local relationTypeIds = pluck(source.relationTypes, "id")
  local relationIds = pluck(source.relationTriples, "id")
  local state = {}
  local ordered = {}

  local select = function(key, values)
    ordered[key] = unique(values)
    state[key] = toSet(values)
  end

  local toggle = function(key, value, shouldSelect)
    local others = vim.tbl_filter(function(candidate)
      return candidate ~= value
    end, ordered[key])
    local isAdded = shouldSelect and not state[key][value]
    if isAdded then
      table.insert(others, value)
    end
    if isAdded or not shouldSelect then
      select(key, others)
    end
  end

  local getRequiredIds = function(keys)
    local requiredIds = {}
    for _, relation in ipairs(source.relationTriples) do
      if state.selectedRelationIds[relation.id] then
        vim.list_extend(
          requiredIds,
          vim.tbl_map(function(key)
            return relation[key]
          end, keys)
        )
      end
    end
    return requiredIds
  end

  local listRequiredRelationTypeIds = function()
    return getRequiredIds({ "relationshipTypeId" })
  end

  local listRequiredNodeTypeIds = function()
    return getRequiredIds({ "sourceId", "destinationId" })
  end

  local selectRequired = function()
    select(
      "selectedRelationTypeIds",
      vim.list_extend(
        ordered.selectedRelationTypeIds,
        listRequiredRelationTypeIds()
      )
    )
    select(
      "selectedNodeTypeIds",
      vim.list_extend(ordered.selectedNodeTypeIds, listRequiredNodeTypeIds())
    )
  end

  select("selectedNodeTypeIds", nodeTypeIds)
  select("selectedRelationTypeIds", relationTypeIds)
  select("selectedRelationIds", relationIds)
  select(
    "selectedTemplateNames",
    params.initialTemplateNames or source.templateNames
  )
  selectRequired()

  state.getRequiredRelationTypeIds = function()
    return toSet(listRequiredRelationTypeIds())
  end

  state.getRequiredNodeTypeIds = function()
    return toSet(listRequiredNodeTypeIds())
  end

  state.selectAllNodeTypes = function()
    select("selectedNodeTypeIds", nodeTypeIds)
  end

  state.deselectOptionalNodeTypes = function()
    select("selectedNodeTypeIds", listRequiredNodeTypeIds())
  end

  state.toggleNodeType = function(nodeTypeId, shouldSelect)
    if not shouldSelect and state.getRequiredNodeTypeIds()[nodeTypeId] then
      return { ok = false, reason = REQUIRED_NODE_TYPE_REASON }
    end
    toggle("selectedNodeTypeIds", nodeTypeId, shouldSelect)
    return { ok = true }
  end

  state.selectAllRelationTypes = function()
    select("selectedRelationTypeIds", relationTypeIds)
  end

  state.deselectOptionalRelationTypes = function()
    select("selectedRelationTypeIds", listRequiredRelationTypeIds())
  end

  state.toggleRelationType = function(relationTypeId, shouldSelect)
    local isRequired = state.getRequiredRelationTypeIds()[relationTypeId]
    if not shouldSelect and isRequired then
      return { ok = false, reason = REQUIRED_RELATION_TYPE_REASON }
    end
    toggle("selectedRelationTypeIds", relationTypeId, shouldSelect)
    return { ok = true }
  end

  state.selectAllRelationTriples = function()
    select("selectedRelationIds", relationIds)
    selectRequired()
  end

  state.deselectAllRelationTriples = function()
    select("selectedRelationIds", {})
  end

  state.toggleRelationTriple = function(relationId, shouldSelect)
    toggle("selectedRelationIds", relationId, shouldSelect)
    selectRequired()
    return { ok = true }
  end

  state.selectAllTemplates = function()
    select("selectedTemplateNames", source.templateNames)
  end

  state.deselectAllTemplates = function()
    select("selectedTemplateNames", {})
  end

  state.toggleTemplate = function(templateName, shouldSelect)
    toggle("selectedTemplateNames", templateName, shouldSelect)
    return { ok = true }
  end

  state.hasAnySelection = function()
    return #ordered.selectedNodeTypeIds > 0
      or #ordered.selectedRelationTypeIds > 0
      or #ordered.selectedRelationIds > 0
      or #ordered.selectedTemplateNames > 0
  end

  ---@return SchemaSelection
  state.asSelectionPayload = function()
    return {
      nodeTypeIds = vim.list_slice(ordered.selectedNodeTypeIds),
      relationTypeIds = vim.list_slice(ordered.selectedRelationTypeIds),
      discourseRelationIds = vim.list_slice(ordered.selectedRelationIds),
      templateNames = vim.list_slice(ordered.selectedTemplateNames),
    }
  end

  return state
end

return M
