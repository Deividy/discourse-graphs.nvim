local codeReferences = require("discourse-graphs.code.codeReferences")
local console = require("discourse-graphs.lib.console")
local createNode = require("discourse-graphs.nodes.createNode")
local errors = require("discourse-graphs.lib.errors")
local frontmatterUtils = require("discourse-graphs.host.frontmatter")
local jsString = require("discourse-graphs.lib.jsString")
local lists = require("discourse-graphs.lib.lists")
local nodeTypeHighlights = require("discourse-graphs.nodes.nodeTypeHighlights")
local notice = require("discourse-graphs.lib.notice").notice
local QueryEngine = require("discourse-graphs.search.QueryEngine")
local typeUtils = require("discourse-graphs.schema.typeUtils")
local values = require("discourse-graphs.lib.values")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

---@class ModifyNodeModalParams
---@field nodeTypes DiscourseNode[]
---@field plugin DiscourseGraphPlugin
---@field onSubmit fun(params: ModifyNodeSubmitParams)
---@field initialTitle? string
---@field initialNodeType? DiscourseNode
---@field initialFile? TFile
---@field currentFile? TFile
---@field disableExistingNodeSearch? boolean
---@field codeContext? CodeContext

M.FILETYPE = "discourse-node-form"

local NAMESPACE = vim.api.nvim_create_namespace("discourse-graphs.node-form")
local MAX_FILENAME_BYTES = 255
local MD_EXTENSION_BYTES = 3
local MIN_QUERY_LENGTH = 2
local SEARCH_DELAY_MS = 250
local ERROR_NOTICE_MS = 5000
local NO_RELATION_KEY = ""
local NO_ACTIVE_RESULT = 0
local SELECTED_MARK = "●"
local UNSELECTED_MARK = "○"
local OPTION_GAP = "  "
local CONTENT_REQUIRED = "Write the content first"
local TYPE_REQUIRED = "Choose a type with <Tab>"
local WINDOW_HIGHLIGHTS =
  "NormalFloat:Normal,FloatBorder:Comment,FloatTitle:Title,FloatFooter:Comment"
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
  selected = "PmenuSel",
  source = "Visual",
}

---@class AvailableRelationship
---@field relationTypeId string
---@field label string
---@field isCurrentFileSource boolean
---@field uniqueKey string

---@class ModifyNodeFormState
---@field params ModifyNodeModalParams
---@field isEditMode boolean
---@field title string
---@field selectedNodeType? DiscourseNode
---@field selectedExistingNode? TFile
---@field selectedRelationshipKey? string
---@field searchResults TFile[]
---@field isSubmitting boolean
---@field activeIndex integer
---@field message? string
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
  return values.toNonEmptyString(frontmatter.nodeTypeId)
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

local addResultRows = function(state, rows)
  table.insert(rows, {
    { "Already there, <Down> to use one:", HIGHLIGHTS.placeholder },
  })
  local first = math.max(1, state.activeIndex - VISIBLE_RESULTS + 1)
  local last = math.min(#state.searchResults, first + VISIBLE_RESULTS - 1)
  for index = first, last do
    local isActive = index == state.activeIndex
    table.insert(rows, {
      {
        string.format("  %s  ", state.searchResults[index].basename),
        isActive and HIGHLIGHTS.selected or nil,
      },
    })
  end
end

local getTypeHighlight = function(state, nodeType)
  local settingsTypes = state.params.plugin.settings.nodeTypes
  local _, nodeIndex = lists.findById(settingsTypes, nodeType.id)
  local group = nodeTypeHighlights.getBadgeGroup(nodeIndex or 0)
  return vim.fn.hlexists(group) == 1 and group or HIGHLIGHTS.selected
end

local addTypeRows = function(state, rows)
  local maxWidth = vim.api.nvim_win_get_width(state.winid) - 1
  local row, width = {}, 0
  local nodeTypes = state.isEditMode and { state.selectedNodeType }
    or state.params.nodeTypes
  for _, nodeType in ipairs(nodeTypes) do
    local isSelected = nodeType.id == (state.selectedNodeType or {}).id
    local mark = isSelected and SELECTED_MARK or UNSELECTED_MARK
    local option = string.format(" %s %s ", mark, nodeType.name)
    local optionWidth = vim.fn.strdisplaywidth(option .. OPTION_GAP)
    if width > 0 and width + optionWidth > maxWidth then
      table.insert(rows, row)
      row, width = {}, 0
    end
    table.insert(
      row,
      { option, isSelected and getTypeHighlight(state, nodeType) or nil }
    )
    table.insert(row, { OPTION_GAP })
    width = width + optionWidth
  end
  table.insert(rows, row)
end

local addRelationshipRow = function(state, rows)
  for _, relationship in ipairs(refreshRelationship(state)) do
    if relationship.uniqueKey == state.selectedRelationshipKey then
      local target = state.params.currentFile.basename
      local isRelated = relationship.uniqueKey ~= NO_RELATION_KEY
      table.insert(rows, { { "" } })
      table.insert(rows, {
        { "Relation  ", HIGHLIGHTS.label },
        {
          isRelated
              and string.format('"%s" %s this node', target, relationship.label)
            or string.format('none with "%s"', target),
        },
      })
    end
  end
end

local addCodeRow = function(state, rows)
  local context = state.params.codeContext
  if not context then
    return
  end
  table.insert(rows, { { "" } })
  table.insert(rows, {
    { "Code  ", HIGHLIGHTS.label },
    { codeReferences.formatLocation(context) },
    { context.symbol and "  " .. context.symbol or "", HIGHLIGHTS.placeholder },
  })
end

local makeRows = function(state)
  local rows = {}
  local isAtLimit = not state.selectedExistingNode
    and #state.title >= computeMaxTitleBytes(state.selectedNodeType)
  if isAtLimit then
    table.insert(rows, { { "Character limit reached", HIGHLIGHTS.error } })
  end
  if state.selectedExistingNode then
    table.insert(rows, {
      { "Existing node, <Esc> to write a new one", HIGHLIGHTS.placeholder },
    })
  end
  if isResultListOpen(state) then
    addResultRows(state, rows)
  end

  table.insert(rows, { { "" } })
  addTypeRows(state, rows)
  addRelationshipRow(state, rows)
  addCodeRow(state, rows)
  local description = isFormValid(state)
    and state.params.describeResult
    and state.params.describeResult(state.selectedNodeType, state.title)
  if description then
    table.insert(rows, { { "" } })
    table.insert(rows, { { description, HIGHLIGHTS.placeholder } })
  end
  local message = state.message
  if state.isSubmitting then
    message = state.isEditMode and "Modifying..." or "Creating..."
  end
  if message then
    table.insert(rows, { { "" } })
    table.insert(rows, {
      {
        message,
        state.isSubmitting and HIGHLIGHTS.placeholder or HIGHLIGHTS.error,
      },
    })
  end
  return rows
end

local getEnterLabel = function(state)
  if state.isEditMode then
    return "save"
  end
  local picksResult = isResultListOpen(state)
    and state.activeIndex ~= NO_ACTIVE_RESULT
  if picksResult or state.selectedExistingNode then
    return "use existing"
  end
  return "create"
end

local makeFooter = function(state)
  local hints = { "<CR> " .. getEnterLabel(state) }
  if not state.isEditMode then
    table.insert(hints, "<Tab> type")
  end
  if #refreshRelationship(state) > 0 then
    table.insert(hints, "<C-l> relation")
  end
  table.insert(
    hints,
    "<Esc> " .. (state.selectedExistingNode and "back" or "cancel")
  )
  return string.format(" %s ", table.concat(hints, "   "))
end

local render = function(state)
  if not isFormOpen(state) then
    return
  end
  local bufnr = state.bufnr
  vim.api.nvim_buf_clear_namespace(bufnr, NAMESPACE, 0, -1)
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
  vim.api.nvim_win_set_config(state.winid, {
    footer = makeFooter(state),
    footer_pos = "center",
  })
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
    return QueryEngine.new(state.params.plugin):searchDiscourseNodesByTitle(
      jsString.trim(state.title),
      selectedNodeType and selectedNodeType.id or nil
    )
  end)
  if not ok then
    console.error("Error searching nodes:", results)
  end
  state.searchResults = ok and results or {}
  state.activeIndex = NO_ACTIVE_RESULT
end

local startSearch = function(state)
  stopSearch(state)
  if not isSearchable(state) then
    state.searchResults = {}
    state.activeIndex = NO_ACTIVE_RESULT
    return
  end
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
  if not isFormValid(state) then
    local hasContent = jsString.trim(state.title) ~= ""
    state.message = hasContent and TYPE_REQUIRED or CONTENT_REQUIRED
    render(state)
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
    and lists.findById(state.params.nodeTypes, nodeTypeId)
  if detected then
    state.selectedNodeType = detected
  end
  startSearch(state)
  render(state)
end

local handleClearSelection = function(state)
  state.selectedExistingNode = nil
  setContent(state, "")
  startSearch(state)
  render(state)
end

local handleNodeTypeChange = function(state, nodeType)
  state.message = nil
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
  state.message = nil
  startSearch(state)
  render(state)
end

local findNext = function(options, offset, isCurrent)
  for index, option in ipairs(options) do
    if isCurrent(option) then
      return options[(index - 1 + offset) % #options + 1]
    end
  end
  return offset > 0 and options[1] or options[#options]
end

local moveType = function(state, offset)
  local nodeType = findNext(state.params.nodeTypes, offset, function(option)
    return option.id == (state.selectedNodeType or {}).id
  end)
  if nodeType and not state.isEditMode then
    handleNodeTypeChange(state, nodeType)
  end
end

local moveRelationship = function(state, offset)
  local relationship = findNext(
    refreshRelationship(state),
    offset,
    function(option)
      return option.uniqueKey == state.selectedRelationshipKey
    end
  )
  if relationship then
    state.selectedRelationshipKey = relationship.uniqueKey
    render(state)
  end
end

local moveResult = function(state, offset)
  if not isResultListOpen(state) then
    return
  end
  local index = state.activeIndex + offset
  state.activeIndex =
    math.max(NO_ACTIVE_RESULT, math.min(index, #state.searchResults))
  render(state)
end

local handleEnter = function(state)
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
  map("<CR>", "Create or use the existing node", handleEnter)
  map("<Esc>", "Clear selection or cancel", handleEscape)
  map("<C-c>", "Cancel", closeForm)
  map("<Down>", "Next existing node", moveWith(moveResult, 1))
  map("<C-n>", "Next existing node", moveWith(moveResult, 1))
  map("<Up>", "Previous existing node", moveWith(moveResult, -1))
  map("<C-p>", "Previous existing node", moveWith(moveResult, -1))
  map("<Tab>", "Next type", moveWith(moveType, 1))
  map("<S-Tab>", "Previous type", moveWith(moveType, -1))
  map("<C-l>", "Next relation", moveWith(moveRelationship, 1))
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
  vim.wo[state.winid][0].winhighlight = WINDOW_HIGHLIGHTS
  vim.wo[state.winid][0].statuscolumn = " "
  vim.wo[state.winid][0].wrap = true
  vim.wo[state.winid][0].linebreak = true
  vim.bo[bufnr].filetype = M.FILETYPE
end

local highlightCode = function(state)
  local context = state.params.codeContext
  if not context or not context.firstLine then
    return
  end
  local bufnr = vim.api.nvim_win_get_buf(state.sourceWinid)
  vim.api.nvim_buf_set_extmark(bufnr, NAMESPACE, context.firstLine - 1, 0, {
    end_row = context.lastLine,
    hl_group = HIGHLIGHTS.source,
    hl_eol = true,
    strict = false,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = state.bufnr,
    callback = function()
      if vim.api.nvim_buf_is_valid(bufnr) then
        vim.api.nvim_buf_clear_namespace(bufnr, NAMESPACE, 0, -1)
      end
    end,
  })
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
    isSubmitting = false,
    activeIndex = NO_ACTIVE_RESULT,
    sourceWinid = vim.api.nvim_get_current_win(),
    wasInInsertMode = vim.api.nvim_get_mode().mode == INSERT_MODE,
  }
  nodeTypeHighlights.define(params.plugin.settings.nodeTypes)
  openWindow(state)
  setMappings(state)
  highlightCode(state)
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
