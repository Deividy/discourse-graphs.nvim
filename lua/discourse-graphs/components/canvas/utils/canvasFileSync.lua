local constants = require("discourse-graphs.constants")
local json = require("discourse-graphs.utils.json")

local M = {}

---@class TldrawPluginMetaData
---@field uuid string
---@field ["plugin-version"] string
---@field ["tldraw-version"] string

---@class TldrawRawData
---@field tldrawFileFormatVersion integer
---@field schema unknown
---@field records unknown

---@class TLData
---@field meta TldrawPluginMetaData
---@field raw TldrawRawData

---@class CanvasFileState
---@field text string
---@field data TLData

---@class CanvasBlockRange
---@field textFirst integer
---@field textLast integer

---@param content string
---@return boolean
function M.hasCanvasBlock(content)
  return content:find(constants.TLDATA_DELIMITER_START, 1, true) ~= nil
end

---@param content string
---@return CanvasBlockRange?
function M.findCanvasBlock(content)
  local _, startLast = content:find(constants.TLDATA_DELIMITER_START, 1, true)
  if not startLast then
    return nil
  end
  local endFirst =
    content:find(constants.TLDATA_DELIMITER_END, startLast + 1, true)
  if not endFirst then
    return nil
  end
  return { textFirst = startLast + 1, textLast = endFirst - 1 }
end

---@param content string
---@return CanvasFileState?
function M.parseCanvasFileState(content)
  local block = M.findCanvasBlock(content)
  if not block then
    return nil
  end
  local text = vim.trim(content:sub(block.textFirst, block.textLast))
  if text == "" then
    return nil
  end
  local data = json.decode(text)
  if not json.isObject(data) or not json.isObject(data.raw) then
    return nil
  end
  return { text = text, data = data }
end

return M
