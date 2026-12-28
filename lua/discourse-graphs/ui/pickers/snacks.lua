local M = {}

local DEFAULT_TITLE = "Select"

---@class SnacksPickerItem
---@field idx integer
---@field text string
---@field item unknown
---@field file? string

---@param items unknown[]
---@param options PickerOptions
---@return SnacksPickerItem[]
function M.makeItems(items, options)
  local formatItem = options.formatItem or tostring
  local pickerItems = {}
  for idx, item in ipairs(items) do
    local file = options.getFile and options.getFile(item)
    table.insert(pickerItems, {
      idx = idx,
      text = formatItem(item),
      item = item,
      file = file and file.absolutePath or nil,
    })
  end
  return pickerItems
end

---@param items unknown[]
---@param options PickerOptions
---@param onChoice PickerOnChoice
---@return table
function M.makePickerOptions(items, options, onChoice)
  local completed = false
  local complete = function(item)
    if completed then
      return
    end
    completed = true
    vim.schedule(function()
      onChoice(item and item.item, item and item.idx)
    end)
  end

  return {
    source = "select",
    title = options.prompt or DEFAULT_TITLE,
    items = M.makeItems(items, options),
    format = "text",
    preview = options.getFile and "file" or nil,
    layout = { preset = options.getFile and "default" or "select" },
    actions = {
      confirm = function(picker, item)
        complete(item)
        picker:close()
      end,
    },
    on_close = function()
      complete(nil)
    end,
  }
end

---@return boolean
function M.isAvailable()
  local isInstalled, snacks = pcall(require, "snacks")
  return isInstalled and snacks.picker ~= nil
end

---@param items unknown[]
---@param options PickerOptions
---@param onChoice PickerOnChoice
function M.select(items, options, onChoice)
  require("snacks").picker.pick(M.makePickerOptions(items, options, onChoice))
end

return M
