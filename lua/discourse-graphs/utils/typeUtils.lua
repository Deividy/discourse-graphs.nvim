local rid = require("discourse-graphs.utils.rid")

local M = {}

local SPACE_PREFIX = "obsidian:"
local SHORT_WORKSPACE_ID_LENGTH = 8

---@class ImportInfo
---@field isImported boolean
---@field spaceUri? string
---@field sourceLocalId? string

---@class ImportSourceGroups
---@field local unknown[]
---@field imported unknown[]
---@field showLocalHeading boolean

---@param plugin DiscourseGraphPlugin
---@param nodeTypeId string
---@return DiscourseNode?
function M.getNodeTypeById(plugin, nodeTypeId)
  for _, node in ipairs(plugin.settings.nodeTypes) do
    if node.id == nodeTypeId then
      return node
    end
  end
  return nil
end

---@param plugin DiscourseGraphPlugin
---@param relationTypeId string
---@return DiscourseRelationType?
function M.getRelationTypeById(plugin, relationTypeId)
  for _, relation in ipairs(plugin.settings.relationTypes) do
    if relation.id == relationTypeId then
      return relation
    end
  end
  return nil
end

---@param importedFromRid string?
---@return ImportInfo
function M.getImportInfo(importedFromRid)
  if not importedFromRid or importedFromRid == "" then
    return { isImported = false }
  end
  local parsed = rid.ridToSpaceUriAndLocalId(importedFromRid)
  return {
    isImported = true,
    spaceUri = parsed.spaceUri,
    sourceLocalId = parsed.sourceLocalId,
  }
end

---@generic T
---@param items T[]
---@return ImportSourceGroups
function M.groupByImportSource(items)
  local groups = { ["local"] = {}, imported = {} }
  for _, item in ipairs(items) do
    local isImported = item.importedFromRid and item.importedFromRid ~= ""
    table.insert(isImported and groups.imported or groups["local"], item)
  end
  groups.showLocalHeading = #groups.imported > 0
  return groups
end

---@param spaceUri string
---@param spaceNames? table<string, string>
---@return string
function M.formatImportSource(spaceUri, spaceNames)
  local knownName = spaceNames and spaceNames[spaceUri]
  if knownName and knownName ~= "" then
    return knownName
  end

  if vim.startswith(spaceUri, SPACE_PREFIX) then
    local workspaceId = spaceUri:gsub(SPACE_PREFIX, "", 1)
    return string.format(
      "Workspace %s...",
      workspaceId:sub(1, SHORT_WORKSPACE_ID_LENGTH)
    )
  end

  if vim.startswith(spaceUri, "http") then
    return spaceUri
  end

  local parts = vim.split(spaceUri, ":", { plain = true })
  if #parts == 2 then
    return string.format("%s: %s", parts[1], parts[2])
  end

  return spaceUri
end

---@param schema { status?: ImportStatus, importedFromRid?: string }
---@return boolean
function M.isAcceptedSchema(schema)
  local isImported = schema.importedFromRid and schema.importedFromRid ~= ""
  return not isImported or schema.status == "accepted"
end

---@param schema { status?: ImportStatus, importedFromRid?: string }
---@return boolean
function M.isProvisionalSchema(schema)
  return not M.isAcceptedSchema(schema)
end

---@param importedFromRid string?
---@param spaceNames? table<string, string>
---@return string
function M.getAndFormatImportSource(importedFromRid, spaceNames)
  local importInfo = M.getImportInfo(importedFromRid)
  return M.formatImportSource(importInfo.spaceUri or "", spaceNames)
end

---@param plugin DiscourseGraphPlugin
---@param id number
---@return string
function M.getUserNameById(plugin, id)
  local userNames = plugin.settings.userNames or {}
  local name = userNames[tostring(id)]
  if name and name ~= "" then
    return name
  end
  return string.format("user %s", id)
end

---@param rt DiscourseRelationType
---@return boolean
function M.isCompleteRelationType(rt)
  local isFilled = function(value)
    return value ~= nil and value ~= ""
  end
  return isFilled(rt.id) and isFilled(rt.label) and isFilled(rt.complement)
end

local flagDuplicates = function(relationTypes, field, errorsByIndex)
  local seen = {}
  for index, rt in ipairs(relationTypes) do
    if M.isCompleteRelationType(rt) then
      local message = string.format('Duplicate %s "%s"', field, rt[field])
      local previous = seen[rt[field]]
      if previous then
        errorsByIndex[index] = message
        errorsByIndex[previous] = errorsByIndex[previous] or message
      end
      seen[rt[field]] = index
    end
  end
end

---@param relationTypes DiscourseRelationType[]
---@return table<integer, string>
function M.getRelationTypeErrors(relationTypes)
  local errorsByIndex = {}
  flagDuplicates(relationTypes, "label", errorsByIndex)
  flagDuplicates(relationTypes, "complement", errorsByIndex)
  return errorsByIndex
end

return M
