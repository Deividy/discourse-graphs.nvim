local M = {}

local WIKILINK_PREFIX = "[["
local ENCODED_BYTE = "%%(%x%x)"
local MALFORMED_ESCAPE = "%%%x?[^%x]"
local TRAILING_ESCAPE = "%%%x?$"
local LAST_ASCII_BYTE = 127
local UTF8_SEQUENCES = {
  "^[\194-\223][\128-\191]",
  "^\224[\160-\191][\128-\191]",
  "^[\225-\236\238\239][\128-\191][\128-\191]",
  "^\237[\128-\159][\128-\191]",
  "^\240[\144-\191][\128-\191][\128-\191]",
  "^[\241-\243][\128-\191][\128-\191][\128-\191]",
  "^\244[\128-\143][\128-\191][\128-\191]",
}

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

local findSequenceEnd = function(bytes, position)
  if bytes:byte(position) <= LAST_ASCII_BYTE then
    return position
  end
  for _, sequence in ipairs(UTF8_SEQUENCES) do
    local _, stop = bytes:find(sequence, position)
    if stop then
      return stop
    end
  end
  return nil
end

local isWellFormedUtf8 = function(bytes)
  local position = 1
  while position <= #bytes do
    local stop = findSequenceEnd(bytes, position)
    if not stop then
      return false
    end
    position = stop + 1
  end
  return true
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
  return isWellFormedUtf8(decoded) and decoded or rawPath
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
