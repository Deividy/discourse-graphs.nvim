local M = {}

local FRONTMATTER_DELIMITER = "^%-%-%-[ \t]*$"
local FENCE = "^%s*([`~][`~][`~]+)"
local BLANK = "^%s*$"
local INDENTED = { "^    ", "^ ? ? ?\t" }
local LIST_ITEMS = { "^%s*[-*+]%s", "^%s*%d+[.)]%s" }
local INLINE_CODE = "(`+)[^`]+%1"
local HIDDEN_SPANS = {
  "%%%%.-%%%%",
  "<!%-%-.-%-%->",
  "%$%$.-%$%$",
  "%$[^%s$]%$",
  "%$[^%s$][^$\n]*[^%s$]%$",
}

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

local maskInlineCode = function(line)
  local masked = line
  local position = 1
  while true do
    local first, last = masked:find(INLINE_CODE, position)
    if not first then
      return masked
    end
    masked = masked:sub(1, first - 1)
      .. blank(masked:sub(first, last))
      .. masked:sub(last + 1)
    position = last + 1
  end
end

---@param lines string[]
---@return string[]
function M.maskNonProse(lines)
  local frontmatterEnd = findFrontmatterEnd(lines)
  local state = { canStartCode = true, isInList = false }
  local kept = {}
  for number, line in ipairs(lines) do
    local isHidden = number <= frontmatterEnd or isCodeLine(state, line)
    table.insert(kept, isHidden and blank(line) or maskInlineCode(line))
  end

  local text = table.concat(kept, "\n")
  for _, span in ipairs(HIDDEN_SPANS) do
    text = text:gsub(span, blank)
  end
  return vim.split(text, "\n", { plain = true })
end

return M
