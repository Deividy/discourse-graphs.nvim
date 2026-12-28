local M = {}

local FRONTMATTER_DELIMITER = "^%-%-%-[ \t]*$"
local FENCE = "^%s*([`~][`~][`~]+)"
local BLANK = "^%s*$"
local INDENTED = { "^    ", "^ ? ? ?\t" }
local LIST_ITEMS = { "^%s*[-*+]%s", "^%s*%d+[.)]%s" }
local HIDDEN_SPANS = { { "%%", "%%" }, { "<!--", "-->" }, { "$$", "$$" } }
local INLINE_MATH = { "%$[^%s$]%$", "%$[^%s$][^$\n]*[^%s$]%$" }

local matchesAny = function(line, patterns)
  for _, pattern in ipairs(patterns) do
    if line:find(pattern) then
      return true
    end
  end
  return false
end

local blank = function(text)
  return (text:gsub("[^\n]", " "))
end

local findFrontmatterEnd = function(lines)
  if not (lines[1] or ""):match(FRONTMATTER_DELIMITER) then
    return 0
  end
  for number = 2, #lines do
    if lines[number]:match(FRONTMATTER_DELIMITER) then
      return number
    end
  end
  return 0
end

local isClosingFence = function(fence, openFence)
  return fence ~= nil
    and fence:sub(1, 1) == openFence:sub(1, 1)
    and #fence >= #openFence
end

local isIndentedCode = function(state, line)
  return state.canStartCode
    and not state.isInList
    and matchesAny(line, INDENTED)
end

local isCodeLine = function(state, line)
  local fence = line:match(FENCE)
  if state.openFence then
    if isClosingFence(fence, state.openFence) then
      state.openFence = nil
    end
    return true
  end
  if line:match(BLANK) then
    state.canStartCode = true
    return false
  end
  if isIndentedCode(state, line) then
    return true
  end
  if fence then
    state.openFence = fence
    state.canStartCode = true
    return true
  end

  state.canStartCode = false
  if matchesAny(line, LIST_ITEMS) then
    state.isInList = true
  elseif not line:match("^%s") then
    state.isInList = false
  end
  return false
end

local blankRanges = function(text, findRange)
  local pieces = {}
  local position = 1
  while true do
    local first, last = findRange(text, position)
    if not first then
      table.insert(pieces, text:sub(position))
      return table.concat(pieces)
    end
    table.insert(pieces, text:sub(position, first - 1))
    table.insert(pieces, blank(text:sub(first, last)))
    position = last + 1
  end
end

local findInlineCode = function(line, position)
  local openFirst, openLast = line:find("`+", position)
  if not openFirst then
    return nil
  end
  local closeFirst, closeLast = line:find("`+", openLast + 1)
  if not closeFirst then
    return nil
  end
  local ticks = math.min(openLast - openFirst, closeLast - closeFirst)
  return openLast - ticks, closeFirst + ticks
end

---@param text string
---@param open string
---@param close string
---@return string
function M.blankSpans(text, open, close)
  return blankRanges(text, function(_, position)
    local first, openLast = text:find(open, position, true)
    if not first then
      return nil
    end
    local _, last = text:find(close, openLast + 1, true)
    return last and first, last
  end)
end

---@param lines string[]
---@return string[]
function M.maskNonProse(lines)
  local frontmatterEnd = findFrontmatterEnd(lines)
  local state = { canStartCode = true, isInList = false }
  local kept = {}
  for number, line in ipairs(lines) do
    local isHidden = number <= frontmatterEnd or isCodeLine(state, line)
    table.insert(
      kept,
      isHidden and blank(line) or blankRanges(line, findInlineCode)
    )
  end

  local text = table.concat(kept, "\n")
  for _, span in ipairs(HIDDEN_SPANS) do
    text = M.blankSpans(text, span[1], span[2])
  end
  for _, pattern in ipairs(INLINE_MATH) do
    text = text:gsub(pattern, blank)
  end
  return vim.split(text, "\n", { plain = true })
end

return M
