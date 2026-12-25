local M = {}

local MODULE_PREFIX = "discourse-graphs."

local isMissingModule = function(name, err)
  return type(err) == "string"
    and err:find(string.format("module '%s' not found", name), 1, true) ~= nil
end

---@param name string
---@return table?
function M.optional(name)
  local fullName = MODULE_PREFIX .. name
  local ok, result = pcall(require, fullName)
  if ok then
    return result
  end
  if isMissingModule(fullName, result) then
    return nil
  end
  error(result, 0)
end

---@param name string
---@param _? string
---@return table
function M.need(name, _)
  return require(MODULE_PREFIX .. name)
end

return M
