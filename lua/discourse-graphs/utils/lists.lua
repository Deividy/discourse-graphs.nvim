local M = {}

---@generic T
---@param items T[]
---@param isMatch fun(item: T): boolean?
---@return T?
---@return integer?
function M.find(items, isMatch)
  for index, item in ipairs(items) do
    if isMatch(item) then
      return item, index
    end
  end
  return nil, nil
end

---@generic T
---@param items T[]
---@param id unknown
---@return T?
---@return integer?
function M.findById(items, id)
  return M.find(items, function(item)
    return item.id == id
  end)
end

---@generic T
---@param items T[]
---@param key string
---@return table<unknown, T>
function M.indexBy(items, key)
  local byKey = {}
  for _, item in ipairs(items) do
    byKey[item[key]] = item
  end
  return byKey
end

---@generic T
---@param items T[]
---@param key string
---@return unknown[] keys
---@return table<unknown, T[]> groups
function M.groupBy(items, key)
  local keys, groups = {}, {}
  for _, item in ipairs(items) do
    local value = item[key]
    if not groups[value] then
      groups[value] = {}
      table.insert(keys, value)
    end
    table.insert(groups[value], item)
  end
  return keys, groups
end

---@param items { id: string }[]
---@return string[]
function M.listIds(items)
  return vim.tbl_map(function(item)
    return item.id
  end, items)
end

---@param values unknown[]
---@return table<unknown, true>
function M.toSet(values)
  local set = {}
  for _, value in ipairs(values) do
    set[value] = true
  end
  return set
end

---@generic T
---@param values T[]
---@return T[]
function M.toUniqueList(values)
  local seen = {}
  return vim.tbl_filter(function(value)
    local isFirst = not seen[value]
    seen[value] = true
    return isFirst
  end, values)
end

return M
