local config = require("discourse-graphs.config")
local errors = require("discourse-graphs.utils.errors")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")

local M = {}

local FALLBACK_ADAPTER_NAME = "select"
local CONFIRM_CHOICE = 1
local SELECTED_MARK = "[x] "
local UNSELECTED_MARK = "[ ] "

M.ADAPTER_NAMES = { "snacks", "telescope", "fzf-lua", "mini.pick" }

local ADAPTER_MODULES = {
  snacks = "components.pickers.snacks",
  telescope = "components.pickers.telescope",
  ["fzf-lua"] = "components.pickers.fzfLua",
  ["mini.pick"] = "components.pickers.miniPick",
}

---@class PickerOptions
---@field prompt? string
---@field formatItem? fun(item: unknown): string
---@field getFile? fun(item: unknown): TFile?
---@field isSelected? fun(item: unknown): boolean

---@alias PickerOnChoice fun(item: unknown?, index: integer?)
---@alias PickerOnChoices fun(items: unknown[]?)
---@alias PickerSelect fun(items: unknown[], options: PickerOptions, onChoice: PickerOnChoice)
---@alias PickerSelectMany fun(items: unknown[], options: PickerOptions, onChoices: PickerOnChoices)

---@class PickerAdapter
---@field isAvailable fun(): boolean
---@field select PickerSelect
---@field selectMany? PickerSelectMany

---@class InputOptions
---@field prompt? string
---@field default? string
---@field completion? string

---@class ConfirmOptions
---@field title string
---@field message string
---@field confirmLabel? string
---@field cancelLabel? string

local findAdapter = function(name)
  local adapter = lazyRequire.optional(ADAPTER_MODULES[name])
  if adapter and adapter.isAvailable() then
    return adapter
  end
  return nil
end

local resolveAdapter = function()
  local wanted = config.get().picker
  if wanted == FALLBACK_ADAPTER_NAME then
    return nil, FALLBACK_ADAPTER_NAME
  end

  local candidates = wanted == "auto" and M.ADAPTER_NAMES or { wanted }
  for _, name in ipairs(candidates) do
    local adapter = findAdapter(name)
    if adapter then
      return adapter, name
    end
  end
  return nil, FALLBACK_ADAPTER_NAME
end

local formatWith = function(options)
  return options.formatItem or tostring
end

local selectWithUi = function(items, options, onChoice)
  vim.ui.select(items, {
    prompt = options.prompt,
    format_item = formatWith(options),
  }, onChoice)
end

local selectManyWithUi
selectManyWithUi = function(items, options, onChoices, isSelectedByIndex)
  local selectedCount = #vim.tbl_keys(isSelectedByIndex)
  local entries = { { isConfirm = true } }
  for index, item in ipairs(items) do
    table.insert(entries, { item = item, index = index })
  end

  local formatItem = formatWith(options)
  vim.ui.select(entries, {
    prompt = options.prompt,
    format_item = function(entry)
      if entry.isConfirm then
        return string.format("Confirm (%d selected)", selectedCount)
      end
      local mark = isSelectedByIndex[entry.index] and SELECTED_MARK
        or UNSELECTED_MARK
      return mark .. formatItem(entry.item)
    end,
  }, function(entry)
    if not entry then
      onChoices(nil)
      return
    end
    if not entry.isConfirm then
      isSelectedByIndex[entry.index] = not isSelectedByIndex[entry.index] or nil
      selectManyWithUi(items, options, onChoices, isSelectedByIndex)
      return
    end

    local chosen = {}
    for index, item in ipairs(items) do
      if isSelectedByIndex[index] then
        table.insert(chosen, item)
      end
    end
    onChoices(chosen)
  end)
end

local findInitialSelection = function(items, options)
  local isSelectedByIndex = {}
  for index, item in ipairs(items) do
    if options.isSelected and options.isSelected(item) then
      isSelectedByIndex[index] = true
    end
  end
  return isSelectedByIndex
end

---@return string
function M.getAdapterName()
  local _, name = resolveAdapter()
  return name
end

---@param items unknown[]
---@param options PickerOptions
---@param onChoice fun(item: unknown?, index: integer?)
function M.select(items, options, onChoice)
  local guarded = errors.guard(options.prompt or "Select", onChoice)
  local adapter = resolveAdapter()
  if adapter then
    adapter.select(items, options, guarded)
    return
  end
  selectWithUi(items, options, guarded)
end

---@param items unknown[]
---@param options PickerOptions
---@param onChoices fun(items: unknown[]?)
function M.selectMany(items, options, onChoices)
  local guarded = errors.guard(options.prompt or "Select", onChoices)
  local adapter = resolveAdapter()
  if adapter and adapter.selectMany then
    adapter.selectMany(items, options, guarded)
    return
  end
  local isSelectedByIndex = findInitialSelection(items, options)
  selectManyWithUi(items, options, guarded, isSelectedByIndex)
end

---@param options InputOptions
---@param onSubmit fun(text: string?)
function M.input(options, onSubmit)
  vim.ui.input({
    prompt = options.prompt,
    default = options.default,
    completion = options.completion,
  }, errors.guard(options.prompt or "Input", onSubmit))
end

---@param options ConfirmOptions
---@param onConfirm fun()
---@param onCancel? fun()
function M.confirm(options, onConfirm, onCancel)
  local question = string.format("%s\n%s", options.title, options.message)
  local buttons = string.format(
    "&%s\n&%s",
    options.confirmLabel or "Confirm",
    options.cancelLabel or "Cancel"
  )
  local choice = vim.fn.confirm(question, buttons, CONFIRM_CHOICE + 1)
  if choice == CONFIRM_CHOICE then
    errors.guard(options.title, onConfirm)()
    return
  end
  if onCancel then
    errors.guard(options.title, onCancel)()
  end
end

return M
