local ModifyNodeModal = require("discourse-graphs.components.ModifyNodeModal")
local NodeTagSuggestModal =
  require("discourse-graphs.components.NodeTagSuggestModal")
local createNode = require("discourse-graphs.utils.createNode")
local editorUtils = require("discourse-graphs.utils.editor")
local errors = require("discourse-graphs.utils.errors")
local getNodeTagColors =
  require("discourse-graphs.utils.colorUtils").getNodeTagColors
local jsString = require("discourse-graphs.utils.jsString")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local nonProseMask = require("discourse-graphs.utils.maskNonProse")
local notice = require("discourse-graphs.utils.notice").notice
local pluginRegistry = require("discourse-graphs.plugin")
local taggedLine = require("discourse-graphs.utils.taggedLine")
local workspace = require("discourse-graphs.utils.workspace")

local blankSpans = nonProseMask.blankSpans
local maskNonProse = nonProseMask.maskNonProse

local M = {}

local DISCOURSE_TAG_GROUP = "DgDiscourseTag"
local NAMESPACE = vim.api.nvim_create_namespace("discourse-graphs.tags")
local AUGROUP_PREFIX = "discourse-graphs.tags."
local REFRESH_EVENTS = { "BufEnter", "TextChanged", "TextChangedI" }
local HOTKEY_VARIABLE = "discourse_graphs_node_tag_hotkey"
local INFO_NOTICE_MS = 3000
local ERROR_NOTICE_MS = 5000
local ATTACHED_VARIABLE = "discourse_graphs_tags"
local HOTKEY_MODE = "i"
local COMMENT_START = "^[%p%s]+"
local PROSE_PROBE = "x"
local TAG = "()#([^%s#`]+)"
local TAG_NAME = "^[%w_/\128-\255-]+"

---@class TagStyle
---@field nodeTypeId string
---@field nodeIndex integer
---@field highlightGroup string
---@field backgroundColor string
---@field textColor string

---@class TaggedRange
---@field line integer
---@field from integer
---@field to integer
---@field tag string
---@field style TagStyle

---@class CreateNodeFromTagParams
---@field plugin DiscourseGraphPlugin
---@field nodeType DiscourseNode
---@field title string
---@field editor Editor
---@field lineNumber integer
---@field selectedExistingNode? TFile
---@field relationshipId? string
---@field relationshipTargetFile? TFile

---@param plugin DiscourseGraphPlugin
---@return table<string, TagStyle>
function M.buildTagStyleIndex(plugin)
  local index = {}
  for nodeIndex, nodeType in ipairs(plugin.settings.nodeTypes) do
    if type(nodeType.tag) == "string" and nodeType.tag ~= "" then
      local colors = getNodeTagColors(nodeType, nodeIndex)
      index[nodeType.tag] = {
        nodeTypeId = nodeType.id,
        nodeIndex = nodeIndex,
        highlightGroup = DISCOURSE_TAG_GROUP .. nodeIndex,
        backgroundColor = colors.backgroundColor,
        textColor = colors.textColor,
      }
    end
  end
  return index
end

local hideWikilinks = function(line)
  return blankSpans(line, "[[", "]]")
end

local collectLineRanges = function(ranges, params)
  local lineText = params.lineText
  for from, word in hideWikilinks(params.prose):gmatch(TAG) do
    local name = word:match(TAG_NAME) or ""
    local isAfterSpace = from == 1
      or lineText:sub(from - 1, from - 1):match("%s")
    local isTag = isAfterSpace and name:match("[^%d]") ~= nil
    local tag = name:match("^[^_]*")
    local style = isTag and params.styles[tag]
    if style then
      table.insert(ranges, {
        line = params.line,
        from = from - 1,
        to = from + #name,
        tag = tag,
        style = style,
      })
    end
  end
end

---@param lines string[]
---@param styles table<string, TagStyle>
---@return TaggedRange[]
function M.collectTaggedRanges(lines, styles)
  local ranges = {}
  for number, prose in ipairs(maskNonProse(lines)) do
    collectLineRanges(ranges, {
      lineText = lines[number],
      prose = prose,
      line = number - 1,
      styles = styles,
    })
  end
  return ranges
end

local resolveTargetFile = function(params)
  local selectedExistingNode = params.selectedExistingNode
  if selectedExistingNode then
    return {
      file = selectedExistingNode,
      linkText = string.format("[[%s]]", selectedExistingNode.basename),
    }
  end

  local formattedNodeName = jsString.trim(
    createNode.formatNodeName(params.title, params.nodeType) or ""
  )
  if formattedNodeName == "" then
    notice("Failed to format node name", INFO_NOTICE_MS)
    return nil
  end

  local newFile = createNode.createDiscourseNodeFile({
    plugin = params.plugin,
    formattedNodeName = formattedNodeName,
    nodeType = params.nodeType,
  })
  if not newFile then
    notice("Failed to create discourse node file", INFO_NOTICE_MS)
    return nil
  end

  return {
    file = newFile,
    linkText = string.format("[[%s]]", formattedNodeName),
  }
end

local replaceTaggedLine = function(params)
  local editor, lineNumber = params.editor, params.lineNumber
  local resolved = resolveTargetFile(params)
  if not resolved then
    return
  end

  if params.relationshipId and params.relationshipTargetFile then
    lazyRequire
      .need("components.canvas.utils.relationJsonUtils", "Add relation")
      .addRelationIfRequested(params.plugin, resolved.file, {
        relationshipId = params.relationshipId,
        relationshipTargetFile = params.relationshipTargetFile,
      })
  end

  local lastLine = vim.api.nvim_buf_line_count(editor.bufnr) - 1
  if lineNumber < 0 or lineNumber > lastLine then
    notice("Could not replace tag with discourse node", INFO_NOTICE_MS)
    return
  end

  local lineText = editorUtils.getLine(editor, lineNumber)
  editorUtils.replaceRange(
    editor,
    taggedLine.extractListPrefix(lineText) .. resolved.linkText,
    { line = lineNumber, ch = 0 },
    { line = lineNumber, ch = #lineText }
  )
end

---@param params CreateNodeFromTagParams
function M.createNodeFromTag(params)
  local ok, err = xpcall(replaceTaggedLine, function(tagError)
    return tagError
  end, params)
  if ok then
    return
  end
  notice(
    string.format("Error creating discourse node: %s", errors.message(err)),
    ERROR_NOTICE_MS,
    vim.log.levels.ERROR
  )
end

local findTaggedRangeAtCursor = function(plugin, editor, cursor)
  local lines = vim.api.nvim_buf_get_lines(editor.bufnr, 0, -1, false)
  local styles = M.buildTagStyleIndex(plugin)
  for _, range in ipairs(M.collectTaggedRanges(lines, styles)) do
    local isUnderCursor = range.line == cursor.line
      and range.from <= cursor.ch
      and cursor.ch < range.to
    if isUnderCursor then
      return range
    end
  end
  return nil
end

---@param params { plugin: DiscourseGraphPlugin, editor: Editor, file?: TFile }
function M.createNodeFromTagAtCursor(params)
  local plugin, editor = params.plugin, params.editor
  local cursor = editorUtils.getCursor(editor)
  local range = findTaggedRangeAtCursor(plugin, editor, cursor)
  if not range then
    notice("No node tag under the cursor", INFO_NOTICE_MS)
    return
  end

  local lineNumber = cursor.line
  local lineText = editorUtils.getLine(editor, lineNumber)
  local nodeTypes = plugin.settings.nodeTypes
  local codeReferences = lazyRequire.need("utils.codeReferences")
  if params.file and codeReferences.isCodeFile(params.file) then
    codeReferences.openConvertCodeToNodeModal({
      plugin = plugin,
      editor = editor,
      file = params.file,
      initialTitle = taggedLine
        .titleFromTaggedLine(lineText)
        :gsub(COMMENT_START, ""),
      initialNodeType = nodeTypes[range.style.nodeIndex],
    })
    return
  end
  ModifyNodeModal.open({
    nodeTypes = nodeTypes,
    plugin = plugin,
    initialTitle = taggedLine.titleFromTaggedLine(lineText),
    initialNodeType = nodeTypes[range.style.nodeIndex],
    currentFile = params.file,
    onSubmit = function(submitted)
      M.createNodeFromTag({
        plugin = plugin,
        nodeType = submitted.nodeType,
        title = submitted.title,
        editor = editor,
        lineNumber = lineNumber,
        selectedExistingNode = submitted.selectedExistingNode,
        relationshipId = submitted.relationshipId,
        relationshipTargetFile = submitted.relationshipTargetFile,
      })
    end,
  })
end

local setTagHighlights = function(styles)
  for _, style in pairs(styles) do
    vim.api.nvim_set_hl(0, style.highlightGroup, {
      bg = style.backgroundColor,
      fg = style.textColor,
    })
  end
end

---@param plugin DiscourseGraphPlugin
---@param bufnr integer
function M.refreshTagDecorations(plugin, bufnr)
  vim.api.nvim_buf_clear_namespace(bufnr, NAMESPACE, 0, -1)
  local styles = M.buildTagStyleIndex(plugin)
  if next(styles) == nil then
    return
  end

  setTagHighlights(styles)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  for _, range in ipairs(M.collectTaggedRanges(lines, styles)) do
    vim.api.nvim_buf_set_extmark(bufnr, NAMESPACE, range.line, range.from, {
      end_col = range.to,
      hl_group = range.style.highlightGroup,
    })
  end
end

local typeLiterally = function(text)
  vim.api.nvim_feedkeys(text, "ni", false)
end

local isAtProseWordStart = function(editor)
  local cursor = editorUtils.getCursor(editor)
  local lines = vim.api.nvim_buf_get_lines(editor.bufnr, 0, -1, false)
  local before = lines[cursor.line + 1]:sub(1, cursor.ch)
  if before ~= "" and not before:match("%s$") then
    return false
  end
  lines[cursor.line + 1] = before .. PROSE_PROBE
  local prose = maskNonProse(lines)[cursor.line + 1]
  return prose:sub(cursor.ch + 1, cursor.ch + 1) == PROSE_PROBE
end

local openNodeTagSuggest = function(bufnr, hotkey)
  local plugin = assert(pluginRegistry.getPlugin(bufnr))
  local editor = editorUtils.getActiveEditor()
  if not isAtProseWordStart(editor) then
    typeLiterally(hotkey)
    return
  end
  NodeTagSuggestModal.open({
    plugin = plugin,
    editor = editor,
    file = workspace.getActiveFile(plugin, bufnr),
    onCancel = function()
      typeLiterally(hotkey)
    end,
  })
end

---@param plugin DiscourseGraphPlugin
---@param bufnr integer
function M.syncNodeTagHotkey(plugin, bufnr)
  local hotkey = plugin.settings.nodeTagHotkey
  local wanted = type(hotkey) == "string" and hotkey or ""
  local mapped = vim.b[bufnr][HOTKEY_VARIABLE] or ""
  if wanted == mapped then
    return
  end

  if mapped ~= "" then
    vim.keymap.del(HOTKEY_MODE, vim.fn.keytrans(mapped), { buffer = bufnr })
  end
  vim.b[bufnr][HOTKEY_VARIABLE] = wanted
  if wanted == "" then
    return
  end
  vim.keymap.set(
    HOTKEY_MODE,
    vim.fn.keytrans(wanted),
    errors.guard("Insert node tag", function()
      openNodeTagSuggest(bufnr, wanted)
    end),
    { buffer = bufnr, desc = "Discourse Graphs: insert node tag" }
  )
end

local refresh = function(bufnr)
  local plugin = pluginRegistry.getPlugin(bufnr)
  if not plugin then
    return
  end
  M.refreshTagDecorations(plugin, bufnr)
  M.syncNodeTagHotkey(plugin, bufnr)
end

---@param plugin DiscourseGraphPlugin
function M.refreshDiscourseTagColors(plugin)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    local isAttached = vim.api.nvim_buf_is_loaded(bufnr)
      and vim.b[bufnr][ATTACHED_VARIABLE] == plugin.workspacePath
    if isAttached then
      refresh(bufnr)
    end
  end
end

---@param plugin DiscourseGraphPlugin
---@param bufnr integer
function M.attach(plugin, bufnr)
  vim.b[bufnr][ATTACHED_VARIABLE] = plugin.workspacePath
  M.refreshTagDecorations(plugin, bufnr)
  M.syncNodeTagHotkey(plugin, bufnr)

  vim.api.nvim_create_autocmd(REFRESH_EVENTS, {
    group = vim.api.nvim_create_augroup(AUGROUP_PREFIX .. bufnr, {}),
    buffer = bufnr,
    callback = errors.guard("Refresh discourse tags", function()
      refresh(bufnr)
    end),
  })
end

return M
