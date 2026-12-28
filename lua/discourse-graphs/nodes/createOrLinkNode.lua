local addRelation = require("discourse-graphs.relations.addRelation")
local createNode = require("discourse-graphs.nodes.createNode")
local editorUtils = require("discourse-graphs.host.editor")

local M = {}

---@class ModifyNodeSubmitParams
---@field nodeType DiscourseNode
---@field title string
---@field initialFile? TFile
---@field selectedExistingNode? TFile
---@field relationshipId? string
---@field relationshipTargetFile? TFile

---@param plugin DiscourseGraphPlugin
---@param editor? Editor
---@return fun(params: ModifyNodeSubmitParams): boolean
function M.makeSubmitHandler(plugin, editor)
  return function(params)
    local relationParams = {
      relationshipId = params.relationshipId,
      relationshipTargetFile = params.relationshipTargetFile,
    }

    local selectedExistingNode = params.selectedExistingNode
    if selectedExistingNode then
      if editor and editorUtils.canReplaceSelection(editor) then
        editorUtils.replaceSelection(
          editor,
          string.format("[[%s]]", selectedExistingNode.basename)
        )
      end
      addRelation.addRelationIfRequested(
        plugin,
        selectedExistingNode,
        relationParams
      )
      return true
    end

    local newFile = createNode.createDiscourseNode({
      plugin = plugin,
      nodeType = params.nodeType,
      text = params.title,
      editor = editor,
    })
    if not newFile then
      return false
    end
    addRelation.addRelationIfRequested(plugin, newFile, relationParams)
    return true
  end
end

return M
