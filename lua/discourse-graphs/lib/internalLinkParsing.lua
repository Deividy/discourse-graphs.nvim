local unicode = require("discourse-graphs.lib.unicode")

local M = {}

local WIKILINK_PREFIX = "[["
local ENCODED_BYTE = "%%(%x%x)"
local MALFORMED_ESCAPE = "%%%x?[^%x]"
local TRAILING_ESCAPE = "%%%x?$"
local URI_RESERVED = "[^%w%-_%.!~%*'%(%)]"
local SURROGATE = "\237[\160-\191]"

M.INTERNAL_LINK_PATTERNS = {
  "%[%[[^%]]+%]%]",
  "%[[^%]]+%]%([^)]+%.md%)",
  "%[[^%]]+%]%([^)]+%.md#[^)]*%)",
}

---@class InternalLinkMatch
---@field match string
---@field index integer

local findNextLink = function(text, position)
  local nextStart, nextStop
  for _, pattern in ipairs(M.INTERNAL_LINK_PATTERNS) do
    local start, stop = text:find(pattern, position)
    if start and (not nextStart or start < nextStart) then
      nextStart, nextStop = start, stop
    end
  end
  return nextStart, nextStop
end

---@param text string
---@return InternalLinkMatch[]
function M.findInternalLinks(text)
  local links = {}
  local position = 1
  while position <= #text do
    local start, stop = findNextLink(text, position)
    if not start then
      break
    end
    table.insert(links, { match = text:sub(start, stop), index = start - 1 })
    position = stop + 1
  end
  return links
end

---@param text string
---@return string
function M.encodeURIComponent(text)
  return (
    text:gsub(URI_RESERVED, function(character)
      return string.format("%%%02X", character:byte())
    end)
  )
end

---@param rawPath string
---@return string
function M.decodeURIComponent(rawPath)
  if rawPath:find(MALFORMED_ESCAPE) or rawPath:find(TRAILING_ESCAPE) then
    return rawPath
  end
  local decoded = rawPath:gsub(ENCODED_BYTE, function(hex)
    return string.char(tonumber(hex, 16))
  end)
  local isWellFormed = unicode.isValid(decoded) and not decoded:find(SURROGATE)
  return isWellFormed and decoded or rawPath
end

---@param match string
---@return string
function M.extractLinktext(match)
  if vim.startswith(match, WIKILINK_PREFIX) then
    local inner = match:sub(3, -3)
    local pipeIndex = inner:find("|", 1, true)
    return pipeIndex and inner:sub(1, pipeIndex - 1) or inner
  end

  local parenOpen = match:match("^.*()%(")
  local rawPath = match:sub(parenOpen + 1, -2)
  return M.decodeURIComponent(rawPath)
end

return M
