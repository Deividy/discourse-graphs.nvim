local M = {}

local CHARACTERWISE_VISUAL_MODE = "v"

---@class EditorPosition
---@field line integer
---@field ch integer

---@class EditorRange
---@field from EditorPosition
---@field to EditorPosition

---@class Editor
---@field bufnr integer
---@field winid integer
---@field selection? EditorRange

local readLine = function(bufnr, line)
  return vim.api.nvim_buf_get_lines(bufnr, line, line + 1, false)[1] or ""
end

local findCharacterEnd = function(text, ch)
  if ch >= #text then
    return #text
  end
  local character = vim.fn.strcharpart(text:sub(ch + 1), 0, 1)
  return ch + math.max(#character, 1)
end

local makeLinewiseRange = function(bufnr, firstLine, lastLine)
  return {
    from = { line = firstLine, ch = 0 },
    to = { line = lastLine, ch = #readLine(bufnr, lastLine) },
  }
end

local makeCommandRange = function(bufnr, commandOptions)
  local firstLine = commandOptions.line1 - 1
  local lastLine = commandOptions.line2 - 1
  local visualStart = vim.api.nvim_buf_get_mark(bufnr, "<")
  local visualEnd = vim.api.nvim_buf_get_mark(bufnr, ">")
  local isLastVisualSelection = visualStart[1] - 1 == firstLine
    and visualEnd[1] - 1 == lastLine
    and vim.fn.visualmode() == CHARACTERWISE_VISUAL_MODE
  if not isLastVisualSelection then
    return makeLinewiseRange(bufnr, firstLine, lastLine)
  end

  local startText = readLine(bufnr, firstLine)
  local endText = readLine(bufnr, lastLine)
  local isExclusive = vim.o.selection == "exclusive"
  return {
    from = { line = firstLine, ch = math.min(visualStart[2], #startText) },
    to = {
      line = lastLine,
      ch = isExclusive and math.min(visualEnd[2], #endText)
        or findCharacterEnd(endText, visualEnd[2]),
    },
  }
end

---@return Editor
function M.getActiveEditor()
  return {
    bufnr = vim.api.nvim_get_current_buf(),
    winid = vim.api.nvim_get_current_win(),
  }
end

---@param commandOptions vim.api.keyset.create_user_command.command_args
---@return Editor
function M.fromCommand(commandOptions)
  local editor = M.getActiveEditor()
  if commandOptions.range and commandOptions.range > 0 then
    editor.selection = makeCommandRange(editor.bufnr, commandOptions)
  end
  return editor
end

---@param editor Editor
---@return EditorPosition
function M.getCursor(editor)
  local isShown = vim.api.nvim_win_is_valid(editor.winid)
    and vim.api.nvim_win_get_buf(editor.winid) == editor.bufnr
  if not isShown then
    return { line = 0, ch = 0 }
  end
  local cursor = vim.api.nvim_win_get_cursor(editor.winid)
  return { line = cursor[1] - 1, ch = cursor[2] }
end

---@param editor Editor
---@param position EditorPosition
function M.setCursor(editor, position)
  local isShown = vim.api.nvim_win_is_valid(editor.winid)
    and vim.api.nvim_win_get_buf(editor.winid) == editor.bufnr
  if isShown then
    vim.api.nvim_win_set_cursor(
      editor.winid,
      { position.line + 1, position.ch }
    )
  end
end

---@param editor Editor
---@param line integer
---@return string
function M.getLine(editor, line)
  return readLine(editor.bufnr, line)
end

---@param editor Editor
---@param from EditorPosition
---@param to EditorPosition
---@return string
function M.getRange(editor, from, to)
  local lines = vim.api.nvim_buf_get_text(
    editor.bufnr,
    from.line,
    from.ch,
    to.line,
    to.ch,
    {}
  )
  return table.concat(lines, "\n")
end

---@param editor Editor
---@param replacement string
---@param from EditorPosition
---@param to? EditorPosition
---@return EditorPosition
function M.replaceRange(editor, replacement, from, to)
  to = to or from
  local lines = vim.split(replacement, "\n", { plain = true })
  vim.api.nvim_buf_set_text(
    editor.bufnr,
    from.line,
    from.ch,
    to.line,
    to.ch,
    lines
  )
  if #lines == 1 then
    return { line = from.line, ch = from.ch + #lines[1] }
  end
  return { line = from.line + #lines - 1, ch = #lines[#lines] }
end

---@param editor Editor
---@return boolean
function M.somethingSelected(editor)
  return editor.selection ~= nil and M.getSelection(editor) ~= ""
end

---@param editor Editor
---@return boolean
function M.canReplaceSelection(editor)
  return vim.bo[editor.bufnr].modifiable and M.somethingSelected(editor)
end

---@param editor Editor
---@return string
function M.getSelection(editor)
  if not editor.selection then
    return ""
  end
  return M.getRange(editor, editor.selection.from, editor.selection.to)
end

---@param editor Editor
---@param replacement string
function M.replaceSelection(editor, replacement)
  local from = editor.selection and editor.selection.from or M.getCursor(editor)
  local to = editor.selection and editor.selection.to or from
  local inserted = M.replaceRange(editor, replacement, from, to)
  editor.selection = nil
  M.setCursor(editor, {
    line = inserted.line,
    ch = math.max(inserted.ch - 1, 0),
  })
end

return M
