local M = {}

---@param value unknown
---@return boolean
function M.isTruthy(value)
  local isNotANumber = value ~= value
  return value ~= nil
    and value ~= vim.NIL
    and value ~= false
    and value ~= ""
    and value ~= 0
    and not isNotANumber
end

---@param value unknown
---@return string?
function M.toNonEmptyString(value)
  if type(value) == "string" and value ~= "" then
    return value
  end
  return nil
end

---@param literalContent unknown
---@return table
function M.toLiteralObject(literalContent)
  if type(literalContent) == "string" then
    return vim.json.decode(literalContent, { luanil = { object = true } })
  end
  return type(literalContent) == "table" and literalContent or {}
end

return M
