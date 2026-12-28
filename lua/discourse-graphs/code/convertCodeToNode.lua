local DiscourseContextView =
  require("discourse-graphs.context.DiscourseContextView")
local addRelation = require("discourse-graphs.relations.addRelation")
local codeContext = require("discourse-graphs.code.codeContext")
local codeReferenceOverlay =
  require("discourse-graphs.code.codeReferenceOverlay")
local codeReferences = require("discourse-graphs.code.codeReferences")
local createNode = require("discourse-graphs.nodes.createNode")
local editorUtils = require("discourse-graphs.host.editor")

local M = {}

local refresh = function(plugin, file)
  codeReferenceOverlay.refresh(plugin, file)
  DiscourseContextView.refresh()
end

local isOnBlankLine = function(editor)
  local cursor = editorUtils.getCursor(editor)
  return not editorUtils.somethingSelected(editor)
    and vim.trim(editorUtils.getLine(editor, cursor.line)) == ""
end

---@param params { plugin: DiscourseGraphPlugin, editor: Editor, file: TFile, initialTitle?: string, initialNodeType?: DiscourseNode, isWholeFile?: boolean }
function M.openConvertCodeToNodeModal(params)
  local plugin, file = params.plugin, params.file
  local context = codeContext.getCodeContext(params.editor, file, {
    isWholeFile = params.isWholeFile or isOnBlankLine(params.editor),
  })
  require("discourse-graphs.nodes.ModifyNodeModal").open({
    nodeTypes = plugin.settings.nodeTypes,
    plugin = plugin,
    initialTitle = params.initialTitle or "",
    initialNodeType = params.initialNodeType,
    currentFile = codeReferences.getNodeAtCursor(plugin, params.editor, file),
    codeContext = context,
    onSubmit = function(submitted)
      local note = submitted.selectedExistingNode
        or createNode.createDiscourseNode({
          plugin = plugin,
          nodeType = submitted.nodeType,
          text = submitted.title,
        })
      if not note then
        return false
      end
      codeReferences.addCodeReference(plugin, note, context)
      addRelation.addRelationIfRequested(plugin, note, {
        relationshipId = submitted.relationshipId,
        relationshipTargetFile = submitted.relationshipTargetFile,
      })
      refresh(plugin, file)
      return true
    end,
  })
end

return M
