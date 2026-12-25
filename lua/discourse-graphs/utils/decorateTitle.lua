local M = {}

M.FORMAT_PLACEHOLDER = "{[a-zA-Z]+}"
M.CONTENT_PLACEHOLDER = "{content}"

---@param format string
---@return string[]
function M.findPlaceholders(format)
  local placeholders = {}
  for placeholder in format:gmatch(M.FORMAT_PLACEHOLDER) do
    table.insert(placeholders, placeholder)
  end
  return placeholders
end

---@param format string
---@param coreTitle string
---@return string?
function M.decorateTitle(format, coreTitle)
  local placeholders = M.findPlaceholders(format)
  if #placeholders == 0 then
    return nil
  end
  for _, placeholder in ipairs(placeholders) do
    if placeholder:lower() ~= M.CONTENT_PLACEHOLDER then
      return nil
    end
  end
  return (
    format:gsub(M.FORMAT_PLACEHOLDER, function()
      return coreTitle
    end)
  )
end

return M
