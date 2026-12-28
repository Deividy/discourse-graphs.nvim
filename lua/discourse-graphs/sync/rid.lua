local M = {}

local ORN_WITH_SUBTYPE = "^orn:([%w_]+)%.([%w_]+):(.*)/([^/]+)$"
local ORN_WITHOUT_SUBTYPE = "^orn:([%w_]+):(.*)/([^/]+)$"

---@param value string
---@return boolean
function M.isRid(value)
  return vim.startswith(value, "https://") or vim.startswith(value, "orn:")
end

---@param spaceUri string
---@param localId string
---@param subtype string
---@return string
function M.spaceUriAndLocalIdToRid(spaceUri, localId, subtype)
  if vim.startswith(spaceUri, "http") then
    return string.format("%s/%s", spaceUri, localId)
  end
  local parts = vim.split(spaceUri, ":", { plain = true })
  if #parts == 2 then
    return string.format(
      "orn:%s.%s:%s/%s",
      parts[1],
      subtype,
      parts[2],
      localId
    )
  end
  error("Unrecognized spaceUri", 0)
end

---@param rid string
---@return { spaceUri: string, sourceLocalId: string }
function M.ridToSpaceUriAndLocalId(rid)
  local platform, _, identifier, sourceLocalId = rid:match(ORN_WITH_SUBTYPE)
  if platform then
    return {
      spaceUri = string.format("%s:%s", platform, identifier),
      sourceLocalId = sourceLocalId,
    }
  end

  platform, identifier, sourceLocalId = rid:match(ORN_WITHOUT_SUBTYPE)
  if platform then
    return {
      spaceUri = string.format("%s:%s", platform, identifier),
      sourceLocalId = sourceLocalId,
    }
  end

  local parts = vim.split(rid, "/", { plain = true })
  sourceLocalId = table.remove(parts)
  return { spaceUri = table.concat(parts, "/"), sourceLocalId = sourceLocalId }
end

return M
