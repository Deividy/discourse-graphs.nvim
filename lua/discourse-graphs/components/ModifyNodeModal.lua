local console = require("discourse-graphs.utils.console")
local createNode = require("discourse-graphs.utils.createNode")
local errors = require("discourse-graphs.utils.errors")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local jsString = require("discourse-graphs.utils.jsString")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local typeUtils = require("discourse-graphs.utils.typeUtils")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

M.FILETYPE = "discourse-node-form"

local NAMESPACE = vim.api.nvim_create_namespace("discourse-graphs.node-form")
local MAX_FILENAME_BYTES = 255
local MD_EXTENSION_BYTES = 3
local MIN_QUERY_LENGTH = 2
local SEARCH_DELAY_MS = 250
local ERROR_NOTICE_MS = 5000
local NO_RELATION_KEY = ""
local TYPE_PLACEHOLDER = "Select node type"
local CONTENT_LABEL = "Content  "
local INSERT_MODE = "i"
local MAX_WIDTH = 80
local SCREEN_MARGIN = 4
local VISIBLE_RESULTS = 8
local CONTINUATION_FIRST = 0x80
local CONTINUATION_LAST = 0xBF
local HIGHLIGHTS = {
  label = "Statement",
  placeholder = "Comment",
  error = "DiagnosticError",
  focused = "PmenuSel",
}

---@class AvailableRelationship
---@field relationTypeId string
---@field label string
---@field isCurrentFileSource boolean
---@field uniqueKey string

---@alias ModifyNodeFormField "content" | "type" | "relationship" | "cancel" | "confirm"

---@class ModifyNodeFormState
---@field params ModifyNodeModalParams
---@field isEditMode boolean
---@field title string
---@field selectedNodeType? DiscourseNode
---@field selectedExistingNode? TFile
---@field selectedRelationshipKey? string
---@field searchResults TFile[]
---@field isSearching boolean
---@field isSubmitting boolean
---@field activeIndex integer
---@field focus ModifyNodeFormField
---@field timer? uv.uv_timer_t
---@field bufnr integer
---@field winid integer
---@field sourceWinid integer
---@field wasInInsertMode boolean

local isContinuationByte = function(byte)
  return byte ~= nil
    and byte >= CONTINUATION_FIRST
    and byte <= CONTINUATION_LAST
end

local trimToByteLimit = function(str, maxBytes)
  if #str <= maxBytes then
    return str
  end
  local last = maxBytes
  while last > 0 and isContinuationByte(str:byte(last + 1)) do
    last = last - 1
  end
  return str:sub(1, last)
end

local computeMaxTitleBytes = function(nodeType)
  local emptyName = nodeType and createNode.formatNodeName("", nodeType)
  local formatOverhead = emptyName and #emptyName or 0
  return math.max(1, MAX_FILENAME_BYTES - MD_EXTENSION_BYTES - formatOverhead)
end

local getNodeTypeIdForFile = function(file)
  local frontmatter = frontmatterUtils.getFrontmatter(file) or {}
  local nodeTypeId = frontmatter.nodeTypeId
  if type(nodeTypeId) == "string" and nodeTypeId ~= "" then
    return nodeTypeId
  end
  return nil
end

local findNodeType = function(nodeTypes, nodeTypeId)
  for _, nodeType in ipairs(nodeTypes) do
    if nodeType.id == nodeTypeId then
      return nodeType
    end
  end
  return nil
end

local toAvailableRelationship = function(plugin, relation, currentNodeTypeId)
  local relationType =
    typeUtils.getRelationTypeById(plugin, relation.relationshipTypeId)
  if not relationType or typeUtils.isProvisionalSchema(relationType) then
    return nil
  end

  local isCurrentFileSource = relation.sourceId == currentNodeTypeId
  return {
    relationTypeId = relation.relationshipTypeId,
    label = isCurrentFileSource and relationType.label
      or relationType.complement,
    isCurrentFileSource = isCurrentFileSource,
    uniqueKey = relation.id,
  }
end

---@param state ModifyNodeFormState
---@return AvailableRelationship[]
function M.getAvailableRelationships(state)
  local params, selectedNodeType = state.params, state.selectedNodeType
  local currentFile = params.currentFile
  if not currentFile or not selectedNodeType or state.isEditMode then
    return {}
  end

  local currentNodeTypeId = getNodeTypeIdForFile(currentFile)
  if not currentNodeTypeId then
    return {}
  end

  local relations = {}
  for _, relation in ipairs(params.plugin.settings.discourseRelations) do
    local linksBothTypes = (
      relation.sourceId == currentNodeTypeId
      and relation.destinationId == selectedNodeType.id
    )
      or (
        relation.sourceId == selectedNodeType.id
        and relation.destinationId == currentNodeTypeId
      )
    local available = linksBothTypes
      and not typeUtils.isProvisionalSchema(relation)
      and toAvailableRelationship(params.plugin, relation, currentNodeTypeId)
    if available then
      table.insert(relations, available)
    end
  end

  table.insert(relations, {
    uniqueKey = NO_RELATION_KEY,
    label = "No relation",
    relationTypeId = "",
    isCurrentFileSource = false,
  })
  return relations
end

local getPlaceholder = function(state)
  local selectedNodeType = state.selectedNodeType
  if state.isEditMode then
    return "Enter new content"
  end
  if state.params.disableExistingNodeSearch then
    return selectedNodeType
        and string.format(
          "Enter %s content",
          jsString.toLowerCase(selectedNodeType.name)
        )
      or "Enter content"
  end
  return selectedNodeType
      and string.format(
        "Search for existing %s or enter new content",
        jsString.toLowerCase(selectedNodeType.name)
      )
    or "Search for existing nodes or enter new content"
end

local isFormOpen = function(state)
  return vim.api.nvim_win_is_valid(state.winid)
    and vim.api.nvim_buf_is_valid(state.bufnr)
end

local isFormValid = function(state)
  return jsString.trim(state.title) ~= "" and state.selectedNodeType ~= nil
end

local isSearchable = function(state)
  local query = jsString.trim(state.title)
  return not state.isEditMode
    and not state.params.disableExistingNodeSearch
    and vim.str_utfindex(query, "utf-16") >= MIN_QUERY_LENGTH
end

local isResultListOpen = function(state)
  return isSearchable(state)
    and not state.selectedExistingNode
    and state.focus == "content"
    and #state.searchResults > 0
end

local refreshRelationship = function(state)
  local available = M.getAvailableRelationships(state)
  if #available == 0 then
    return available
  end
  for _, relationship in ipairs(available) do
    if relationship.uniqueKey == state.selectedRelationshipKey then
      return available
    end
  end
  state.selectedRelationshipKey = available[1].uniqueKey
  return available
end

local listFields = function(state)
  local fields = { "content" }
  if not state.isEditMode then
    table.insert(fields, "type")
  end
  if #refreshRelationship(state) > 0 then
    table.insert(fields, "relationship")
  end
  vim.list_extend(fields, { "cancel", "confirm" })
  return fields
end

local addResultRows = function(state, rows)
  if state.isSearching then
    table.insert(rows, { { "  Searching...", HIGHLIGHTS.placeholder } })
    return
  end
  local first = math.max(1, state.activeIndex - VISIBLE_RESULTS + 1)
  local last = math.min(#state.searchResults, first + VISIBLE_RESULTS - 1)
  for index = first, last do
    local isActive = index == state.activeIndex
    table.insert(rows, {
      {
        string.format("  %s", state.searchResults[index].basename),
        isActive and HIGHLIGHTS.focused or nil,
      },
    })
  end
end

local makeFieldRow = function(state, field, label, value)
  return {
    { label .. "  ", HIGHLIGHTS.label },
    { value, state.focus == field and HIGHLIGHTS.focused or nil },
  }
end

local getConfirmLabel = function(state)
  if state.isSubmitting then
    return state.isEditMode and "Modifying..." or "Creating..."
  end
  return "Confirm"
end

local getButtonHighlight = function(state, field, isEnabled)
  if state.focus == field then
    return HIGHLIGHTS.focused
  end
  return not isEnabled and HIGHLIGHTS.placeholder or nil
end

local makeRows = function(state)
  local rows = {}
  local isAtLimit = not state.selectedExistingNode
    and #state.title >= computeMaxTitleBytes(state.selectedNodeType)
  if isAtLimit then
    table.insert(rows, { { "Character limit reached", HIGHLIGHTS.error } })
  end
  if state.selectedExistingNode then
    table.insert(
      rows,
      { { "✕ Clear selection <Esc>", HIGHLIGHTS.placeholder } }
    )
  end
  if isResultListOpen(state) then
    addResultRows(state, rows)
  end

  local selectedNodeType = state.selectedNodeType
  table.insert(rows, { { "" } })
  table.insert(
    rows,
    makeFieldRow(
      state,
      "type",
      "Type",
      selectedNodeType and selectedNodeType.name or TYPE_PLACEHOLDER
    )
  )
  for _, relationship in ipairs(refreshRelationship(state)) do
    if relationship.uniqueKey == state.selectedRelationshipKey then
      local label = string.format(
        'Relationship with "%s"',
        state.params.currentFile.basename
      )
      table.insert(
        rows,
        makeFieldRow(state, "relationship", label, relationship.label)
      )
    end
  end
  local description = isFormValid(state)
    and state.params.describeResult
    and state.params.describeResult(state.selectedNodeType, state.title)
  if description then
    table.insert(rows, { { description, HIGHLIGHTS.placeholder } })
  end
  table.insert(rows, { { "" } })
  local canConfirm = isFormValid(state) and not state.isSubmitting
  table.insert(rows, {
    { "[Cancel]", getButtonHighlight(state, "cancel", true) },
    { "  " },
    {
      string.format("[%s]", getConfirmLabel(state)),
      getButtonHighlight(state, "confirm", canConfirm),
    },
  })
  return rows
end

local render = function(state)
  if not isFormOpen(state) then
    return
  end
  local bufnr = state.bufnr
  vim.api.nvim_buf_clear_namespace(bufnr, NAMESPACE, 0, -1)
  vim.api.nvim_buf_set_extmark(bufnr, NAMESPACE, 0, 0, {
    virt_text = { { CONTENT_LABEL, HIGHLIGHTS.label } },
    virt_text_pos = "inline",
    right_gravity = false,
  })
  if state.title == "" then
    vim.api.nvim_buf_set_extmark(bufnr, NAMESPACE, 0, 0, {
      virt_text = { { getPlaceholder(state), HIGHLIGHTS.placeholder } },
      virt_text_pos = "inline",
    })
  end
  local lastLine = vim.api.nvim_buf_line_count(bufnr) - 1
  vim.api.nvim_buf_set_extmark(bufnr, NAMESPACE, lastLine, 0, {
    virt_lines = makeRows(state),
  })
  local height = vim.api.nvim_win_text_height(state.winid, {}).all
  vim.api.nvim_win_set_height(
    state.winid,
    math.max(1, math.min(height, vim.o.lines - SCREEN_MARGIN))
  )
end

local setContent = function(state, title)
  state.title = title
  if not isFormOpen(state) then
    return
  end
  local bufnr = state.bufnr
  local lines = vim.split(title, "\n", { plain = true })
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = state.selectedExistingNode == nil
    and not state.isSubmitting
  vim.api.nvim_win_set_cursor(state.winid, { #lines, #lines[#lines] })
end

local stopSearch = function(state)
  if state.timer then
    state.timer:stop()
    state.timer:close()
    state.timer = nil
  end
end

local searchNodes = function(state)
  local selectedNodeType = state.selectedNodeType
  local ok, results = pcall(function()
    local QueryEngine = require("discourse-graphs.services.QueryEngine")
    return QueryEngine.new(state.params.plugin):searchDiscourseNodesByTitle(
      jsString.trim(state.title),
      selectedNodeType and selectedNodeType.id or nil
    )
  end)
  if not ok then
    console.error("Error searching nodes:", results)
  end
  state.searchResults = ok and results or {}
  state.activeIndex = 1
  state.isSearching = false
end

local startSearch = function(state)
  stopSearch(state)
  if not isSearchable(state) then
    state.searchResults = {}
    state.activeIndex = 1
    return
  end
  state.isSearching = true
  state.timer = vim.defer_fn(function()
    state.timer = nil
    if isFormOpen(state) then
      searchNodes(state)
      render(state)
    end
  end, SEARCH_DELAY_MS)
end

local closeForm = function(state)
  stopSearch(state)
  if not isFormOpen(state) then
    return
  end
  vim.api.nvim_win_close(state.winid, true)
  if vim.api.nvim_win_is_valid(state.sourceWinid) then
    vim.api.nvim_set_current_win(state.sourceWinid)
  end
  vim.cmd(state.wasInInsertMode and "startinsert" or "stopinsert")
end

local submit = function(state)
  local params = state.params
  local key = state.selectedRelationshipKey
  local run = function()
    return pcall(params.onSubmit, {
      nodeType = state.selectedNodeType,
      title = jsString.trim(state.title),
      initialFile = params.initialFile,
      selectedExistingNode = state.selectedExistingNode,
      relationshipId = key ~= NO_RELATION_KEY and key or nil,
      relationshipTargetFile = params.currentFile,
    })
  end
  if not vim.api.nvim_win_is_valid(state.sourceWinid) then
    return run()
  end
  local ok, err
  vim.api.nvim_win_call(state.sourceWinid, function()
    ok, err = run()
  end)
  return ok, err
end

local handleConfirm = function(state)
  if not isFormValid(state) or state.isSubmitting then
    return
  end
  state.isSubmitting = true
  render(state)
  vim.cmd.redraw()
  local ok, err = submit(state)
  state.isSubmitting = false
  if ok and err == false then
    render(state)
    return
  end
  if ok then
    closeForm(state)
    return
  end
  local action = state.isEditMode and "modifying" or "creating"
  console.error(string.format("Error %s node:", action), err)
  notice(
    string.format("Error %s node: %s", action, errors.message(err)),
    ERROR_NOTICE_MS,
    vim.log.levels.ERROR
  )
  render(state)
end

local handleSelect = function(state, file)
  state.selectedExistingNode = file
  setContent(state, file.basename)
  local nodeTypeId = getNodeTypeIdForFile(file)
  local detected = nodeTypeId
    and findNodeType(state.params.nodeTypes, nodeTypeId)
  if detected then
    state.selectedNodeType = detected
  end
  state.focus = "confirm"
  startSearch(state)
  render(state)
end

local handleClearSelection = function(state)
  state.selectedExistingNode = nil
  state.focus = "content"
  setContent(state, "")
  startSearch(state)
  render(state)
end

local handleNodeTypeChange = function(state, nodeType)
  state.selectedNodeType = nodeType
  if state.selectedExistingNode then
    state.selectedExistingNode = nil
    setContent(state, "")
  elseif #state.title > computeMaxTitleBytes(nodeType) then
    setContent(
      state,
      trimToByteLimit(state.title, computeMaxTitleBytes(nodeType))
    )
  end
  state.selectedRelationshipKey = nil
  startSearch(state)
  render(state)
end

local handleQueryChange = function(state)
  local lines = vim.api.nvim_buf_get_lines(state.bufnr, 0, -1, false)
  local query = table.concat(lines, "\n")
  if query == state.title then
    return
  end
  local limited =
    trimToByteLimit(query, computeMaxTitleBytes(state.selectedNodeType))
  if limited ~= query then
    setContent(state, limited)
  end
  state.title = limited
  state.focus = "content"
  startSearch(state)
  render(state)
end

local listOptions = function(state)
  if state.focus == "relationship" then
    return M.getAvailableRelationships(state),
      function(relationship)
        return relationship.uniqueKey == state.selectedRelationshipKey
      end
  end
  local options = { { name = TYPE_PLACEHOLDER } }
  vim.list_extend(options, state.params.nodeTypes)
  return options,
    function(nodeType)
      return nodeType.id == (state.selectedNodeType or {}).id
    end
end

local selectOption = function(state, option)
  if state.focus == "relationship" then
    state.selectedRelationshipKey = option.uniqueKey
    render(state)
    return
  end
  handleNodeTypeChange(state, option.id and option or nil)
end

local moveOption = function(state, offset)
  local options, isCurrent = listOptions(state)
  for index, option in ipairs(options) do
    if isCurrent(option) then
      local wanted = options[index + offset]
      if wanted then
        selectOption(state, wanted)
      end
      return
    end
  end
end

local openOptions = function(state)
  picker.select((listOptions(state)), {
    prompt = state.focus == "type" and "Type" or string.format(
      'Relationship with "%s"',
      state.params.currentFile.basename
    ),
    formatItem = function(option)
      return option.label or option.name
    end,
  }, function(option)
    if not isFormOpen(state) then
      return
    end
    vim.api.nvim_set_current_win(state.winid)
    if option then
      selectOption(state, option)
    end
  end)
end

local isSelectField = function(state)
  return state.focus == "type" or state.focus == "relationship"
end

local handleArrow = function(state, offset)
  if isSelectField(state) then
    moveOption(state, offset)
    return
  end
  if state.focus ~= "content" or state.selectedExistingNode then
    return
  end
  local last = math.max(1, #state.searchResults)
  state.activeIndex = math.max(1, math.min(state.activeIndex + offset, last))
  render(state)
end

local handleEnter = function(state)
  if state.focus == "cancel" then
    closeForm(state)
    return
  end
  if isSelectField(state) then
    openOptions(state)
    return
  end
  if state.focus == "confirm" then
    handleConfirm(state)
    return
  end
  if state.selectedExistingNode then
    return
  end
  local result = isResultListOpen(state)
    and state.searchResults[state.activeIndex]
  if result then
    handleSelect(state, result)
    return
  end
  handleConfirm(state)
end

local handleEscape = function(state)
  if state.selectedExistingNode then
    handleClearSelection(state)
    return
  end
  closeForm(state)
end

local moveFocus = function(state, offset)
  local fields = listFields(state)
  for index, field in ipairs(fields) do
    if field == state.focus then
      state.focus = fields[(index - 1 + offset) % #fields + 1]
      break
    end
  end
  render(state)
end

local setMappings = function(state)
  local map = function(keys, desc, callback)
    vim.keymap.set(
      { "n", "i" },
      keys,
      errors.guard(desc, function()
        if not state.isSubmitting then
          callback(state)
        end
      end),
      { buffer = state.bufnr, nowait = true, desc = desc }
    )
  end
  local moveWith = function(move, offset)
    return function()
      move(state, offset)
    end
  end
  map("<CR>", "Select or confirm", handleEnter)
  map("<Esc>", "Clear selection or cancel", handleEscape)
  map("<Down>", "Next option", moveWith(handleArrow, 1))
  map("<C-n>", "Next option", moveWith(handleArrow, 1))
  map("<Up>", "Previous option", moveWith(handleArrow, -1))
  map("<C-p>", "Previous option", moveWith(handleArrow, -1))
  map("<Tab>", "Next field", moveWith(moveFocus, 1))
  map("<S-Tab>", "Previous field", moveWith(moveFocus, -1))
end

local openWindow = function(state)
  local source = workspace.getViewSource(vim.api.nvim_get_current_buf())
  local bufnr = vim.api.nvim_create_buf(false, true)
  state.bufnr = bufnr
  workspace.setViewSource(bufnr, source)
  vim.bo[bufnr].bufhidden = "wipe"

  local width = math.min(MAX_WIDTH, vim.o.columns - SCREEN_MARGIN)
  local heading = state.isEditMode and "Modify discourse node"
    or "Create discourse node"
  state.winid = vim.api.nvim_open_win(bufnr, true, {
    relative = "editor",
    width = math.max(1, width),
    height = 1,
    row = math.floor(vim.o.lines / 4),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    style = "minimal",
    border = "rounded",
    title = string.format(" %s ", heading),
  })
  vim.wo[state.winid][0].wrap = true
  vim.wo[state.winid][0].linebreak = true
  vim.bo[bufnr].filetype = M.FILETYPE
end

---@param params ModifyNodeModalParams
function M.open(params)
  local initialFile = params.initialFile
  local state = {
    params = params,
    isEditMode = initialFile ~= nil,
    title = "",
    selectedNodeType = params.initialNodeType,
    searchResults = {},
    isSearching = false,
    isSubmitting = false,
    activeIndex = 1,
    focus = "content",
    sourceWinid = vim.api.nvim_get_current_win(),
    wasInInsertMode = vim.api.nvim_get_mode().mode == INSERT_MODE,
  }
  openWindow(state)
  setMappings(state)
  setContent(
    state,
    initialFile and initialFile.basename or params.initialTitle or ""
  )
  startSearch(state)
  render(state)

  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    buffer = state.bufnr,
    callback = errors.guard("Search nodes", function()
      handleQueryChange(state)
    end),
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = state.bufnr,
    callback = function()
      stopSearch(state)
    end,
  })
  vim.cmd("startinsert!")
end

return M
