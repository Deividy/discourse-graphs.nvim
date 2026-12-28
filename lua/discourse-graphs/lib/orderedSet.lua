local json = require("discourse-graphs.lib.json")

local M = {}

---@param items string[]
---@return table<string, true>
function M.from(items)
  local set = json.object({})
  for _, value in ipairs(items) do
    set[value] = true
  end
  return set
end

---@param left table<string, true>
---@param right table<string, true>
---@return table<string, true>
function M.difference(left, right)
  return M.from(vim.tbl_filter(function(value)
    return not right[value]
  end, json.keys(left)))
end

---@param left table<string, true>
---@param right table<string, true>
---@return table<string, true>
function M.intersection(left, right)
  local isLeftSmaller = #json.keys(left) <= #json.keys(right)
  local smaller = isLeftSmaller and left or right
  local larger = isLeftSmaller and right or left
  return M.from(vim.tbl_filter(function(value)
    return larger[value]
  end, json.keys(smaller)))
end

return M
