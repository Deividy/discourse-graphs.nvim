local jsString = require("discourse-graphs.utils.jsString")
local unicode = require("discourse-graphs.utils.unicode")
local utf16 = require("discourse-graphs.utils.utf16")

local M = {}

local LAST_CHARACTER = "[%z\1-\127\194-\244][\128-\191]*$"

M.MAX_NODE_SEARCH_TRIGGER_LENGTH = 5

local hasWhitespace = function(text)
  for char in text:gmatch(unicode.CHAR_PATTERN) do
    if jsString.isWhitespace(char) then
      return true
    end
  end
  return false
end

---@param params { lineBeforeCursor: string, trigger: string }
---@return integer?
function M.getTypedTriggerStart(params)
  local lineBeforeCursor = params.lineBeforeCursor
  local trigger = params.trigger
  if not trigger or trigger == "" then
    return nil
  end
  if not vim.endswith(lineBeforeCursor, trigger) then
    return nil
  end
  local start = #lineBeforeCursor - #trigger
  local charBefore = lineBeforeCursor:sub(1, start):match(LAST_CHARACTER)
  if start == 0 or jsString.isWhitespace(charBefore) then
    return start
  end
  return nil
end

---@param params { value: string, nodeTagHotkey: string }
---@return string?
function M.validateNodeSearchTrigger(params)
  local value = params.value
  local nodeTagHotkey = params.nodeTagHotkey
  if utf16.length(value) > M.MAX_NODE_SEARCH_TRIGGER_LENGTH then
    return string.format(
      "The trigger can be at most %d characters.",
      M.MAX_NODE_SEARCH_TRIGGER_LENGTH
    )
  end
  if hasWhitespace(value) then
    return "The trigger can't contain spaces."
  end
  local hasHotkey = nodeTagHotkey
    and nodeTagHotkey ~= ""
    and value:find(nodeTagHotkey, 1, true) ~= nil
  if hasHotkey then
    return string.format(
      "The trigger can't contain the node tag hotkey (%s).",
      nodeTagHotkey
    )
  end
  return nil
end

return M
