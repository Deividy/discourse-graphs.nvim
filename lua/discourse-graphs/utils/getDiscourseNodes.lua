local QueryEngine = require("discourse-graphs.services.QueryEngine")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local metadataCache = require("discourse-graphs.utils.metadataCache")

local M = {}

---@class DiscourseNodeInWorkspace
---@field file TFile
---@field frontmatter table
---@field nodeTypeId string
---@field nodeInstanceId string

---@param plugin DiscourseGraphPlugin
---@param includeImported? boolean
---@return DiscourseNodeInWorkspace[]?
---@return DgError?
function M.collectDiscourseNodesFromWorkspace(plugin, includeImported)
  local ensureNodeInstanceId = lazyRequire.need(
    "utils.nodeInstanceId",
    "Collect discourse nodes"
  ).ensureNodeInstanceId
  local queryEngine = QueryEngine.new(plugin)
  local files = queryEngine:getFilesWithNodeTypeId({
    excludeImported = includeImported ~= true,
  })

  local dgNodes = {}
  for _, file in ipairs(files) do
    local frontmatter = metadataCache.getFrontmatter(plugin, file)
    local nodeTypeId = frontmatter and frontmatter.nodeTypeId
    if nodeTypeId and nodeTypeId ~= vim.NIL and nodeTypeId ~= "" then
      local nodeInstanceId, err =
        ensureNodeInstanceId(plugin, file, frontmatter)
      if not nodeInstanceId then
        return nil, err
      end
      table.insert(dgNodes, {
        file = file,
        frontmatter = frontmatter,
        nodeTypeId = nodeTypeId,
        nodeInstanceId = nodeInstanceId,
      })
    end
  end
  return dgNodes, nil
end

return M
