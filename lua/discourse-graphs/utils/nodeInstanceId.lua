local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local uuidv7 = require("discourse-graphs.utils.generateUid").uuidv7

local M = {}

local toExistingId = function(frontmatter)
  local existingId = frontmatter and frontmatter["nodeInstanceId"]
  if type(existingId) == "string" and existingId ~= "" then
    return existingId
  end
  return nil
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@param frontmatter table
---@return string?
---@return DgError?
function M.ensureNodeInstanceId(plugin, file, frontmatter)
  local existingId = toExistingId(frontmatter)
  if existingId then
    return existingId, nil
  end

  local nodeInstanceId = uuidv7()
  local result = frontmatterUtils.processFrontMatter(file, function(fm)
    fm.nodeInstanceId = nodeInstanceId
  end)
  if result.outcome == "unreadable" then
    return nil, result.error
  end
  return nodeInstanceId, nil
end

return M
