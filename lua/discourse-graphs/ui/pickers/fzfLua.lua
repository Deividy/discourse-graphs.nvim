local M = {}

local DEFAULT_PROMPT = "Select"
local PROMPT_SUFFIX = "> "
local LINE_FORMAT = "%d. %s"
local LINE_INDEX = "^(%d+)%. "

---@param items unknown[]
---@param options PickerOptions
---@return string[]
function M.makeLines(items, options)
  local formatItem = options.formatItem or tostring
  local lines = {}
  for index, item in ipairs(items) do
    local text = formatItem(item):gsub("[\r\n]+", " ")
    table.insert(lines, string.format(LINE_FORMAT, index, text))
  end
  return lines
end

---@param line string?
---@return integer?
function M.parseIndex(line)
  return line and tonumber(line:match(LINE_INDEX)) or nil
end

---@param items unknown[]
---@param options PickerOptions
---@param onChoice PickerOnChoice
---@return table
function M.makeFzfOptions(items, options, onChoice)
  local completed = false
  local complete = function(index)
    if completed then
      return
    end
    completed = true
    onChoice(index and items[index], index)
  end

  return {
    prompt = (options.prompt or DEFAULT_PROMPT) .. PROMPT_SUFFIX,
    actions = {
      ["enter"] = function(selected)
        complete(M.parseIndex(selected[1]))
      end,
    },
    fn_selected = vim.schedule_wrap(function(selected, resolvedOptions)
      if selected then
        require("fzf-lua.actions").act(selected, resolvedOptions)
      end
      complete(nil)
    end),
  }
end

---@return boolean
function M.isAvailable()
  return (pcall(require, "fzf-lua"))
end

---@param items unknown[]
---@param options PickerOptions
---@param onChoice PickerOnChoice
function M.select(items, options, onChoice)
  require("fzf-lua").fzf_exec(
    M.makeLines(items, options),
    M.makeFzfOptions(items, options, onChoice)
  )
end

return M
