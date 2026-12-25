local InlineNodeTypePicker =
  require("discourse-graphs.components.InlineNodeTypePicker")
local editorUtils = require("discourse-graphs.utils.editor")
local jsString = require("discourse-graphs.utils.jsString")
local picker = require("discourse-graphs.components.picker")

local M = {}

local INSERT_MODE = "i"

---@class NodeTagItem
---@field nodeType DiscourseNode
---@field tag string

---@param nodeTypes DiscourseNode[]
---@return NodeTagItem[]
function M.initializeItems(nodeTypes)
  local items = {}
  for _, nodeType in ipairs(nodeTypes) do
    if type(nodeType.tag) == "string" and nodeType.tag ~= "" then
      table.insert(items, { nodeType = nodeType, tag = nodeType.tag })
    end
  end
  return items
end

local resumeInsertMode = function(editor, newCursor)
  local isInEditor = vim.api.nvim_get_current_win() == editor.winid
  local isInInsertMode = vim.api.nvim_get_mode().mode == INSERT_MODE
  if not isInEditor or isInInsertMode then
    return
  end
  local lineLength = #editorUtils.getLine(editor, newCursor.line)
  vim.cmd(newCursor.ch >= lineLength and "startinsert!" or "startinsert")
end

local selectItem = function(editor, item, opened)
  local tagText = string.format("#%s ", item.tag)
  local cursor = opened.cursor
  editorUtils.replaceRange(editor, tagText, cursor, cursor)
  local newCursor = { line = cursor.line, ch = cursor.ch + #tagText }
  editorUtils.setCursor(editor, newCursor)
  if opened.wasInInsertMode then
    resumeInsertMode(editor, newCursor)
  end
end

local openInlineNodeTypePicker = function(params)
  local selectedText = editorUtils.getSelection(params.editor)
  if jsString.trim(selectedText) == "" then
    return false
  end
  InlineNodeTypePicker.open({
    editor = params.editor,
    nodeTypes = params.plugin.settings.nodeTypes,
    plugin = params.plugin,
    selectedText = jsString.trim(selectedText),
  })
  return true
end

---@param params { plugin: DiscourseGraphPlugin, editor: Editor, file?: TFile, onCancel?: fun() }
function M.open(params)
  if openInlineNodeTypePicker(params) then
    return
  end

  local editor = params.editor
  local items = M.initializeItems(params.plugin.settings.nodeTypes)
  if #items == 0 then
    vim.lsp.util.open_floating_preview(
      { "No node tags available" },
      "",
      { border = "rounded", focusable = false }
    )
    return
  end

  local opened = {
    cursor = editorUtils.getCursor(editor),
    wasInInsertMode = vim.api.nvim_get_mode().mode == INSERT_MODE,
  }
  picker.select(items, {
    prompt = "Insert node tag",
    formatItem = function(item)
      return string.format("#%s  %s", item.tag, item.nodeType.name)
    end,
  }, function(item)
    if item then
      selectItem(editor, item, opened)
      return
    end
    if opened.wasInInsertMode then
      resumeInsertMode(editor, opened.cursor)
    end
    if params.onCancel then
      params.onCancel()
    end
  end)
end

return M
