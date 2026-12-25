local editorUtils = require("discourse-graphs.utils.editor")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

---@class EditorInsertTarget
---@field editor Editor
---@field file TFile
---@field from EditorPosition
---@field to EditorPosition

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@param sourcePath string
---@return string
function M.generateMarkdownLink(plugin, file, sourcePath)
  local fileManager = lazyRequire.optional("utils.fileManager")
  if fileManager and fileManager.generateMarkdownLink then
    return fileManager.generateMarkdownLink(plugin, file, sourcePath)
  end
  return string.format("[[%s]]", file.basename)
end

---@param plugin DiscourseGraphPlugin
---@param editor Editor?
---@return EditorInsertTarget?
function M.snapshotInsertTarget(plugin, editor)
  if not editor or not vim.api.nvim_buf_is_valid(editor.bufnr) then
    return nil
  end
  local file = workspace.getActiveFile(plugin, editor.bufnr)
  if not file or not vim.bo[editor.bufnr].modifiable then
    return nil
  end
  local cursor = editorUtils.getCursor(editor)
  return {
    editor = editor,
    file = file,
    from = editor.selection and editor.selection.from or cursor,
    to = editor.selection and editor.selection.to or cursor,
  }
end

---@param params { plugin: DiscourseGraphPlugin, file: TFile, target: EditorInsertTarget }
function M.insertLinkAtInsertTarget(params)
  local target = params.target
  local editor = target.editor
  local link =
    M.generateMarkdownLink(params.plugin, params.file, target.file.path)
  editorUtils.replaceRange(editor, link, target.from, target.to)

  if vim.api.nvim_win_is_valid(editor.winid) then
    vim.api.nvim_set_current_win(editor.winid)
  end
  editorUtils.setCursor(editor, {
    line = target.from.line,
    ch = target.from.ch + #link,
  })
end

return M
