local crossAppConverters = require("discourse-graphs.utils.crossAppConverters")

local M = {}

---@class ImportedNodeContentRow
---@field text? string
---@field created? string
---@field last_modified? string
---@field author_id? integer
---@field variant? string
---@field metadata? unknown

---@class ImportedNodeContent
---@field fileName string
---@field content string
---@field createdAt integer
---@field modifiedAt integer
---@field authorId integer
---@field filePath? string

local readFilePath = function(metadata)
  if type(metadata) ~= "table" then
    return nil
  end
  local filePath = metadata.filePath
  return type(filePath) == "string" and filePath or nil
end

local findVariant = function(rows, variant)
  for _, row in ipairs(rows) do
    if row.variant == variant then
      return row
    end
  end
  return {}
end

---@param rows ImportedNodeContentRow[]
---@return ImportedNodeContent?
function M.resolveImportedNodeContent(rows)
  local direct = findVariant(rows, "direct")
  local full = findVariant(rows, "full")
  local authorId = full.author_id or direct.author_id

  local isIncomplete = type(direct.text) ~= "string"
    or direct.text == ""
    or type(full.text) ~= "string"
    or full.created == nil
    or full.last_modified == nil
    or authorId == nil
  if isIncomplete then
    return nil
  end

  return {
    fileName = direct.text,
    content = full.text,
    createdAt = crossAppConverters.toEpochMs(full.created),
    modifiedAt = crossAppConverters.toEpochMs(full.last_modified),
    filePath = readFilePath(direct.metadata),
    authorId = authorId,
  }
end

return M
