local M = {}

local MS_PER_SECOND = 1000
local MICROSECONDS_PER_MS = 1000

---@return integer
function M.now()
  local seconds, microseconds = vim.uv.gettimeofday()
  return seconds * MS_PER_SECOND
    + math.floor(microseconds / MICROSECONDS_PER_MS)
end

return M
