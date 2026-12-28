local M = {}

---@param links table<string, string>
function M.setDefaults(links)
  for name, link in pairs(links) do
    vim.api.nvim_set_hl(0, name, { link = link, default = true })
  end
end

return M
