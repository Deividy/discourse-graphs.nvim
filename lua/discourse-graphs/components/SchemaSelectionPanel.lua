local jsString = require("discourse-graphs.utils.jsString")
local scratchView = require("discourse-graphs.components.scratchView")

local M = {}

local FILETYPE = "discourse-graphs-schema"
local SELECTED_MARK = "[x]"
local UNSELECTED_MARK = "[ ]"
local REQUIRED_NOTE = "required by selected triple"
local NO_TEMPLATES_TEXT = "No template files found."

---@class SchemaSelectionPanelParams
---@field name string
---@field getHeaderRows fun(): ScratchRow[]
---@field source SchemaSelectionSource
---@field selection SchemaSelectionState
---@field nodeTypeNotes? table<string, string>
---@field relationTypeNotes? table<string, string>
---@field getPrimaryLabel fun(): string
---@field onPrimary fun()
---@field secondaryLabel string
---@field onSecondary fun()
---@field mappings? table<string, ScratchMapping>
---@field hint? string

local indexById = function(items)
  local byId = {}
  for _, item in ipairs(items) do
    byId[item.id] = item
  end
  return byId
end

local sortByName = function(nodeTypes)
  local sorted = vim.list_slice(nodeTypes)
  jsString.sortStable(sorted, function(left, right)
    return jsString.localeCompare(left.name, right.name)
  end)
  return sorted
end

local getTemplateUsers = function(sortedNodeTypes)
  local namesByTemplate = {}
  for _, nodeType in ipairs(sortedNodeTypes) do
    local template = nodeType.template
    if template and template ~= "" then
      namesByTemplate[template] = namesByTemplate[template] or {}
      table.insert(namesByTemplate[template], nodeType.name)
    end
  end
  return namesByTemplate
end

local formatItem = function(isSelected, parts)
  local mark = isSelected and SELECTED_MARK or UNSELECTED_MARK
  local present = vim.tbl_filter(function(part)
    return part ~= nil and part ~= ""
  end, parts)
  return string.format("  %s %s", mark, table.concat(present, "  "))
end

local addSection = function(rows, section)
  table.insert(rows, { text = "" })
  table.insert(rows, {
    text = section.heading,
    highlight = scratchView.HIGHLIGHTS.heading,
    data = { section = section },
  })
  for _, item in ipairs(section.items) do
    table.insert(rows, {
      text = formatItem(item.isSelected, item.parts),
      data = { section = section, toggle = item.toggle },
    })
  end
  if #section.items == 0 and section.emptyText then
    table.insert(rows, {
      text = "  " .. section.emptyText,
      highlight = scratchView.HIGHLIGHTS.muted,
      data = { section = section },
    })
  end
end

local makeTypeSection = function(params)
  local selection = params.selection
  local requiredIds = params.getRequiredIds()
  local items = {}
  for _, schemaType in ipairs(params.types) do
    local id = schemaType.id
    local isSelected = params.getSelectedIds()[id] == true
    local note = params.notes and params.notes[id]
    table.insert(items, {
      isSelected = isSelected,
      parts = {
        schemaType[params.labelField],
        note and string.format("(%s)", note),
        requiredIds[id] and REQUIRED_NOTE,
      },
      toggle = not requiredIds[id] and function()
        selection[params.toggleName](id, not isSelected)
      end or nil,
    })
  end
  return {
    heading = params.heading,
    items = items,
    selectAll = selection[params.selectAllName],
    deselect = selection[params.deselectName],
  }
end

local makeTripleSection = function(source, selection)
  local nodeTypeById = indexById(source.nodeTypes)
  local relationTypeById = indexById(source.relationTypes)
  local items = {}
  for _, relation in ipairs(source.relationTriples) do
    local sourceType = nodeTypeById[relation.sourceId]
    local destinationType = nodeTypeById[relation.destinationId]
    local relationType = relationTypeById[relation.relationshipTypeId]
    local isSelected = selection.selectedRelationIds[relation.id] == true
    table.insert(items, {
      isSelected = isSelected,
      parts = {
        sourceType and sourceType.name or relation.sourceId,
        relationType and relationType.label or relation.relationshipTypeId,
        destinationType and destinationType.name or relation.destinationId,
      },
      toggle = function()
        selection.toggleRelationTriple(relation.id, not isSelected)
      end,
    })
  end
  return {
    heading = "Relation triples",
    items = items,
    selectAll = selection.selectAllRelationTriples,
    deselect = selection.deselectAllRelationTriples,
  }
end

local makeTemplateSection = function(source, selection, sortedNodeTypes)
  local usersByTemplate = getTemplateUsers(sortedNodeTypes)
  local items = {}
  for _, templateName in ipairs(source.templateNames) do
    local users = usersByTemplate[templateName]
    local isSelected = selection.selectedTemplateNames[templateName] == true
    table.insert(items, {
      isSelected = isSelected,
      parts = {
        string.format("%s.md", templateName),
        users and string.format("(used by %s)", table.concat(users, ", ")),
      },
      toggle = function()
        selection.toggleTemplate(templateName, not isSelected)
      end,
    })
  end
  return {
    heading = "Templates",
    items = items,
    emptyText = NO_TEMPLATES_TEXT,
    selectAll = selection.selectAllTemplates,
    deselect = selection.deselectAllTemplates,
  }
end

---@param params SchemaSelectionPanelParams
---@return ScratchRow[]
function M.getRows(params)
  local source, selection = params.source, params.selection
  local sortedNodeTypes = sortByName(source.nodeTypes)
  local rows = {}
  table.insert(rows, {
    text = "Selection summary",
    highlight = scratchView.HIGHLIGHTS.heading,
  })
  table.insert(rows, {
    text = string.format(
      "  %d node type(s)  %d relation type(s)  "
        .. "%d relation triple(s)  %d template(s)",
      vim.tbl_count(selection.selectedNodeTypeIds),
      vim.tbl_count(selection.selectedRelationTypeIds),
      vim.tbl_count(selection.selectedRelationIds),
      vim.tbl_count(selection.selectedTemplateNames)
    ),
    highlight = scratchView.HIGHLIGHTS.muted,
  })

  addSection(
    rows,
    makeTypeSection({
      heading = "Node types",
      types = sortedNodeTypes,
      labelField = "name",
      selection = selection,
      notes = params.nodeTypeNotes,
      getSelectedIds = function()
        return selection.selectedNodeTypeIds
      end,
      getRequiredIds = selection.getRequiredNodeTypeIds,
      toggleName = "toggleNodeType",
      selectAllName = "selectAllNodeTypes",
      deselectName = "deselectOptionalNodeTypes",
    })
  )
  addSection(
    rows,
    makeTypeSection({
      heading = "Relation types",
      types = source.relationTypes,
      labelField = "label",
      selection = selection,
      notes = params.relationTypeNotes,
      getSelectedIds = function()
        return selection.selectedRelationTypeIds
      end,
      getRequiredIds = selection.getRequiredRelationTypeIds,
      toggleName = "toggleRelationType",
      selectAllName = "selectAllRelationTypes",
      deselectName = "deselectOptionalRelationTypes",
    })
  )
  addSection(rows, makeTripleSection(source, selection))
  addSection(rows, makeTemplateSection(source, selection, sortedNodeTypes))
  return rows
end

local getFooterRows = function(params)
  return {
    { text = "" },
    {
      text = string.format(
        "<Space> toggle  a select all  n deselect  :w %s  %sq %s",
        params.getPrimaryLabel(),
        params.hint and (params.hint .. "  ") or "",
        params.secondaryLabel
      ),
      highlight = scratchView.HIGHLIGHTS.muted,
    },
  }
end

---@param params SchemaSelectionPanelParams
---@return ScratchView
function M.open(params)
  local view
  local toggle = {
    desc = "Toggle schema item",
    callback = function(row)
      if not row or not row.data or not row.data.toggle then
        return
      end
      row.data.toggle()
      view.render()
    end,
  }
  local callSection = function(functionName, desc)
    return {
      desc = desc,
      callback = function(row)
        if row and row.data and row.data.section then
          row.data.section[functionName]()
          view.render()
        end
      end,
    }
  end

  local mappings = {
    ["<Space>"] = toggle,
    ["<CR>"] = toggle,
    a = callSection("selectAll", "Select all"),
    n = callSection("deselect", "Deselect"),
    q = { desc = params.secondaryLabel, callback = params.onSecondary },
  }
  view = scratchView.open({
    name = params.name,
    filetype = FILETYPE,
    mappings = vim.tbl_extend("force", mappings, params.mappings or {}),
    onWrite = params.onPrimary,
    render = function()
      local rows = params.getHeaderRows()
      vim.list_extend(rows, M.getRows(params))
      vim.list_extend(rows, getFooterRows(params))
      return rows
    end,
  })
  return view
end

return M
