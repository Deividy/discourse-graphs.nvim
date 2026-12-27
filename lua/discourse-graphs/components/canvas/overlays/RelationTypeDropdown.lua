local console = require("discourse-graphs.utils.console")
local createRelationTypeModal =
  require("discourse-graphs.components.canvas.CreateRelationTypeModal")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local relationTypeUtils =
  require("discourse-graphs.components.canvas.utils.relationTypeUtils")
local showToast =
  require("discourse-graphs.components.canvas.utils.toastUtils").showToast
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

local MENU_TITLE = "Relation type"
local ADD_EXISTING_LABEL = "Add existing…"
local CREATE_NEW_LABEL = "Create new"
local ALL_AVAILABLE_MESSAGE =
  "All relation types are already available for these nodes"

---@class RelationTypeDropdownParams
---@field plugin DiscourseGraphPlugin
---@field sourceNodeTypeId string
---@field targetNodeTypeId string
---@field onSelect fun(relationTypeId: string)

local toNodePair = function(params)
  return {
    settings = params.plugin.settings,
    sourceNodeTypeId = params.sourceNodeTypeId,
    targetNodeTypeId = params.targetNodeTypeId,
  }
end

local getNodeTypeName = function(params, nodeTypeId, fallback)
  local nodeType = typeUtils.getNodeTypeById(params.plugin, nodeTypeId)
  return nodeType and nodeType.name or fallback
end

local showRelationAddedToast = function(params, label)
  showToast({
    severity = "success",
    title = "Discourse relation added",
    description = string.format(
      "%s relation added for %s and %s",
      label,
      getNodeTypeName(params, params.sourceNodeTypeId, "source"),
      getNodeTypeName(params, params.targetNodeTypeId, "target")
    ),
  })
end

local handleAssociate = function(params, relationType)
  local isAssociated, saveError =
    relationTypeUtils.associateRelationTypeWithNodePair({
      plugin = params.plugin,
      relationTypeId = relationType.id,
      sourceNodeTypeId = params.sourceNodeTypeId,
      targetNodeTypeId = params.targetNodeTypeId,
    })
  if not isAssociated then
    console.error("Couldn't add relation", saveError)
    showToast({ severity = "error", title = "Couldn't add relation" })
    return false
  end
  showRelationAddedToast(params, relationType.label)
  return true
end

local pickExisting
pickExisting = function(params)
  local relationTypes =
    relationTypeUtils.getAssociableRelationTypesForNodePair(toNodePair(params))
  if #relationTypes == 0 then
    notice(ALL_AVAILABLE_MESSAGE)
    M.open(params)
    return
  end
  picker.select(relationTypes, {
    prompt = MENU_TITLE,
    formatItem = function(relationType)
      return string.format(
        "%s / %s",
        relationType.label,
        relationType.complement
      )
    end,
  }, function(relationType)
    if relationType and not handleAssociate(params, relationType) then
      pickExisting(params)
      return
    end
    M.open(params)
  end)
end

local createNew = function(params)
  createRelationTypeModal.open({
    getRelationTypes = function()
      return params.plugin.settings.relationTypes
    end,
    onSubmit = function(fields)
      local relationType, saveError =
        relationTypeUtils.createRelationTypeForNodePair({
          plugin = params.plugin,
          label = fields.label,
          complement = fields.complement,
          color = fields.color,
          sourceNodeTypeId = params.sourceNodeTypeId,
          targetNodeTypeId = params.targetNodeTypeId,
        })
      if not relationType then
        error(saveError, 0)
      end
      showToast({ severity = "success", title = "Relation type created" })
      showRelationAddedToast(params, relationType.label)
    end,
    onClose = function()
      M.open(params)
    end,
  })
end

---@param params RelationTypeDropdownParams
function M.open(params)
  local entries = vim.tbl_map(function(relationType)
    return {
      label = relationType.label,
      run = function()
        params.onSelect(relationType.id)
      end,
    }
  end, relationTypeUtils.getValidRelationTypesForNodePair(toNodePair(params)))
  table.insert(entries, {
    label = ADD_EXISTING_LABEL,
    run = function()
      pickExisting(params)
    end,
  })
  table.insert(entries, {
    label = CREATE_NEW_LABEL,
    run = function()
      createNew(params)
    end,
  })

  picker.select(entries, {
    prompt = MENU_TITLE,
    formatItem = function(entry)
      return entry.label
    end,
  }, function(entry)
    if entry then
      entry.run()
    end
  end)
end

return M
