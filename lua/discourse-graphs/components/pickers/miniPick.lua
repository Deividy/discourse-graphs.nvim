local M = {}

---@class MiniPickEntry
---@field text string
---@field item unknown
---@field index integer
---@field path? string

---@param items unknown[]
---@param options PickerOptions
---@return MiniPickEntry[]
function M.makeEntries(items, options)
  local formatItem = options.formatItem or tostring
  local entries = {}
  for index, item in ipairs(items) do
    local file = options.getFile and options.getFile(item)
    table.insert(entries, {
      text = formatItem(item),
      item = item,
      index = index,
      path = file and file.absolutePath or nil,
    })
  end
  return entries
end

---@param items unknown[]
---@param options PickerOptions
---@return table
function M.makeStartOptions(items, options)
  return {
    source = {
      items = M.makeEntries(items, options),
      name = options.prompt,
      choose = function() end,
    },
  }
end

---@return boolean
function M.isAvailable()
  local isInstalled = pcall(require, "mini.pick")
  return isInstalled and _G.MiniPick ~= nil
end

---@param items unknown[]
---@param options PickerOptions
---@param onChoice PickerOnChoice
function M.select(items, options, onChoice)
  local entry = require("mini.pick").start(M.makeStartOptions(items, options))
  onChoice(entry and entry.item, entry and entry.index)
end

return M
