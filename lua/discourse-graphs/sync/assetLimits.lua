local M = {}

M.MAX_ASSET_BYTES = 6 * 1024 * 1024

---@param size integer
---@return boolean
function M.isAssetTooLarge(size)
  return size >= M.MAX_ASSET_BYTES
end

return M
