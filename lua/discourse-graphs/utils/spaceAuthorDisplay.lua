local M = {}

local PLACEMENT_BY_PLATFORM = { Obsidian = "header" }

---@param spacePlatform string
---@return "header" | "nodes"
function M.authorNamePlacement(spacePlatform)
  return PLACEMENT_BY_PLATFORM[spacePlatform] or "nodes"
end

return M
