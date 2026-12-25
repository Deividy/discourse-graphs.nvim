local M = {}

local DEFAULT_TITLE = "Select"

---@class TelescopePickerEntry
---@field value { item: unknown, index: integer }
---@field display string
---@field ordinal string
---@field path? string

---@param items unknown[]
---@param options PickerOptions
---@return TelescopePickerEntry[]
function M.makeEntries(items, options)
  local formatItem = options.formatItem or tostring
  local entries = {}
  for index, item in ipairs(items) do
    local text = formatItem(item)
    local file = options.getFile and options.getFile(item)
    table.insert(entries, {
      value = { item = item, index = index },
      display = text,
      ordinal = text,
      path = file and file.absolutePath or nil,
    })
  end
  return entries
end

---@return boolean
function M.isAvailable()
  return (pcall(require, "telescope.pickers"))
end

---@param items unknown[]
---@param options PickerOptions
---@param onChoice PickerOnChoice
function M.select(items, options, onChoice)
  local actions = require("telescope.actions")
  local actionState = require("telescope.actions.state")
  local config = require("telescope.config").values
  local finders = require("telescope.finders")
  local pickers = require("telescope.pickers")

  local completed = false
  local complete = function(entry)
    if completed then
      return
    end
    completed = true
    vim.schedule(function()
      onChoice(entry and entry.value.item, entry and entry.value.index)
    end)
  end

  pickers
    .new({}, {
      prompt_title = options.prompt or DEFAULT_TITLE,
      finder = finders.new_table({
        results = M.makeEntries(items, options),
        entry_maker = function(entry)
          return entry
        end,
      }),
      sorter = config.generic_sorter({}),
      previewer = options.getFile and config.file_previewer({}) or nil,
      attach_mappings = function(promptBufnr)
        actions.select_default:replace(function()
          complete(actionState.get_selected_entry())
          actions.close(promptBufnr)
        end)
        actions.close:enhance({
          post = function()
            complete(nil)
          end,
        })
        return true
      end,
    })
    :find()
end

return M
