local helpers = dofile("tests/helpers.lua")
local editorUtils = require("discourse-graphs.utils.editor")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local LINES = {
  "First line of text",
  "- Swallows migrate #clm-candidate",
  "Caf\195\169 au lait",
}

local captured

local makeBuffer = function()
  vim.cmd.enew()
  vim.api.nvim_buf_set_lines(0, 0, -1, false, LINES)
  vim.api.nvim_create_user_command("CaptureEditor", function(commandOptions)
    captured = editorUtils.fromCommand(commandOptions)
  end, { range = true })
end

local selectAndCapture = function(keys)
  vim.cmd("normal! " .. keys)
  vim.cmd(vim.api.nvim_replace_termcodes("normal! <Esc>", true, false, true))
  vim.cmd("'<,'>CaptureEditor")
  return captured
end

local readLines = function()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end

T["editor: without a range nothing is selected"] = function()
  makeBuffer()
  vim.cmd("CaptureEditor")
  eq(captured.selection, nil)
  eq(editorUtils.getSelection(captured), "")
  eq(editorUtils.somethingSelected(captured), false)
end

T["editor: a characterwise selection is exact"] = function()
  makeBuffer()
  local editor = selectAndCapture("1G0wve")
  eq(editorUtils.getSelection(editor), "line")
  eq(editorUtils.somethingSelected(editor), true)
  editorUtils.replaceSelection(editor, "[[CLM - line]]")
  eq(readLines()[1], "First [[CLM - line]] of text")
  eq(editor.selection, nil)
end

T["editor: a selection ending on a wide character keeps it whole"] = function()
  makeBuffer()
  local editor = selectAndCapture("3G0v3l")
  eq(editorUtils.getSelection(editor), "Caf\195\169")
end

T["editor: a selection across lines is replaced as one"] = function()
  makeBuffer()
  local editor = selectAndCapture("1G0wwvj0")
  eq(editorUtils.getSelection(editor), "of text\n-")
  editorUtils.replaceSelection(editor, "X")
  eq(readLines(), { "First line X Swallows migrate #clm-candidate", LINES[3] })
end

T["editor: a linewise selection takes whole lines"] = function()
  makeBuffer()
  local editor = selectAndCapture("1GVj")
  eq(editorUtils.getSelection(editor), LINES[1] .. "\n" .. LINES[2])
  vim.cmd("2,3CaptureEditor")
  eq(editorUtils.getSelection(captured), LINES[2] .. "\n" .. LINES[3])
end

T["editor: with no selection the text goes in at the cursor"] = function()
  makeBuffer()
  vim.api.nvim_win_set_cursor(0, { 1, 6 })
  local editor = editorUtils.getActiveEditor()
  eq(editorUtils.getCursor(editor), { line = 0, ch = 6 })
  editorUtils.replaceSelection(editor, "[[link]] ")
  eq(readLines()[1], "First [[link]] line of text")
end

T["editor: lines and ranges are read and written by position"] = function()
  makeBuffer()
  local editor = editorUtils.getActiveEditor()
  eq(editorUtils.getLine(editor, 1), LINES[2])

  local from = { line = 0, ch = 0 }
  local to = { line = 0, ch = 5 }
  eq(editorUtils.getRange(editor, from, to), "First")
  local inserted = editorUtils.replaceRange(editor, "One\nTwo", from, to)
  eq(inserted, { line = 1, ch = 3 })
  eq(readLines()[1], "One")
  eq(readLines()[2], "Two line of text")
end

return T
