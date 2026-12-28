local errors = require("discourse-graphs.lib.errors")
local json = require("discourse-graphs.lib.json")
local types = require("discourse-graphs.types")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

---@class RelationsFile
---@field version integer
---@field lastModified integer
---@field relations table<string, RelationInstance>

local MALFORMED_RELATIONS_MESSAGE = ".discourse-graphs/relations.json is not a "
  .. "valid relations file. Fix it, for example a merge conflict, and try again"

local RELATIONS_FILE_VERSION = 1

local defaultRelationsFile = function()
  return json.object({
    version = RELATIONS_FILE_VERSION,
    lastModified = 0,
    relations = json.object({}),
  }, types.RELATIONS_FILE_KEYS)
end

---@param plugin DiscourseGraphPlugin
---@return RelationsFile
---@return DgError?
function M.loadRelations(plugin)
  local path = workspace.getRelationsFilePath(plugin.workspacePath)
  if not workspace.exists(path) then
    return defaultRelationsFile(), nil
  end
  local data = workspace.readJson(path)
  local isValid = type(data) == "table"
    and type(data.version) == "number"
    and type(data.lastModified) == "number"
    and type(data.relations) == "table"
  if not isValid then
    return defaultRelationsFile(),
      errors.new("malformedJson", MALFORMED_RELATIONS_MESSAGE)
  end
  return json.object({
    version = data.version,
    lastModified = data.lastModified,
    relations = data.relations,
  }, types.RELATIONS_FILE_KEYS)
end

return M
