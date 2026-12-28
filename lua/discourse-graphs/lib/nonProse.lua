local M = {}

local TAB_COLUMNS = "    "
local CODE_INDENT_COLUMNS = 4
local MAX_MARKER_INDENT_COLUMNS = 3
local MAX_HEADING_LEVEL = 6
local MAX_LINE_CODE_TICKS = 2
local MIN_FENCE_LENGTH = 3
local FRONTMATTER_OPENER = "---"
local FRONTMATTER_CLOSER = "^%-%-%-[ \t]*$"
local SETEXT_UNDERLINES = { "^ ? ? ?=+%s*$", "^ ? ? ?%-%-+%s*$" }
local FENCE_INFO = "^[ \t]*[%w_/+#-]*[^`]*$"
local FENCE_RUNS = { "^ ?(```+)()", "^ ?(~~~+)()" }
local LIST_MARKERS = { "^[*+-]%s+", "^%d+[.)]%s+" }
local TASK_BOX = "^%[.%]%f[%s]"
local COMMENT_MARK = "%%"
local HTML_COMMENT_OPENER = "<!--"
local HTML_COMMENT_CLOSER = "-->"
local BLOCK_MATH_MARK = "$$"
local INLINE_MATH_MARK = "$"
local INTERNAL_LINK = "^!?%[%[.-%]%]()"
local FOOTNOTE_REFERENCE = "^%[%^[^%]%s]*%]()"
local AUTOLINKS =
  { "^<https?://[^>]+>()", "^<ftps?://[^>]+>()", "^<[^> ]+@[^>]+>()" }
local MARK_CHARACTERS = "[`$%%%[%]\\<!]"

---@class ProseScanner
---@field isInFrontmatter boolean
---@field fence? string
---@field mathMark? string
---@field isInComment boolean
---@field isInHtmlComment boolean
---@field codeTicks integer
---@field isInQuote boolean
---@field isInList boolean
---@field listIndents integer[]
---@field isIndentedCode boolean
---@field allowsIndentedCode boolean
---@field isInLinkText boolean
---@field ranges [integer, integer][]

local newScanner = function()
  return {
    isInFrontmatter = false,
    isInComment = false,
    isInHtmlComment = false,
    codeTicks = 0,
    isInQuote = false,
    isInList = false,
    listIndents = {},
    isIndentedCode = false,
    allowsIndentedCode = true,
    isInLinkText = false,
    ranges = {},
  }
end

local mark = function(scanner, first, last)
  if last >= first then
    table.insert(scanner.ranges, { first, last })
  end
end

local markFrom = function(scanner, line, first)
  mark(scanner, first, #line)
  return #line + 1
end

local matchAny = function(patterns, text, position)
  for _, pattern in ipairs(patterns) do
    local captures = { text:match(pattern, position) }
    if #captures > 0 then
      return unpack(captures)
    end
  end
  return nil
end

local findFence = function(text)
  local run, infoStart = matchAny(FENCE_RUNS, text)
  if run and text:match(FENCE_INFO, infoStart) then
    return run
  end
  return nil
end

local closesFence = function(line, fence)
  local run = line:match("^%s*([`~]+) *$")
  return run ~= nil and #run >= #fence and run == fence:sub(1, 1):rep(#run)
end

local measureIndent = function(line)
  local indent = line:match("^%s*"):gsub("\t", TAB_COLUMNS)
  return #indent
end

local isRule = function(text)
  local char = text:match("^[*_-]")
  if not char then
    return false
  end
  local compact = text:gsub("%s", "")
  return #compact >= 3 and compact == char:rep(#compact)
end

local isHeading = function(text)
  local level = text:match("^(#+) ") or text:match("^(#+)$")
  return level ~= nil and #level <= MAX_HEADING_LEVEL
end

local scanMath = function(scanner, line, first, searchFrom)
  local position = searchFrom
  while position <= #line do
    if
      line:sub(position, position + #scanner.mathMark - 1) == scanner.mathMark
    then
      local last = position + #scanner.mathMark - 1
      scanner.mathMark = nil
      mark(scanner, first, last)
      return last + 1
    end
    local char = line:sub(position, position)
    if char == "%" then
      break
    end
    position = position + (char == "\\" and 2 or 1)
  end
  return markFrom(scanner, line, first)
end

local scanHtmlComment = function(scanner, line, first, searchFrom)
  local _, last = line:find(HTML_COMMENT_CLOSER, searchFrom, true)
  if not last then
    return markFrom(scanner, line, first)
  end
  scanner.isInHtmlComment = false
  mark(scanner, first, last)
  return last + 1
end

local scanCode = function(scanner, line, first, searchFrom)
  local position = searchFrom
  while true do
    local from, to = line:find("`+", position)
    if not from then
      return markFrom(scanner, line, first)
    end
    if to - from + 1 == scanner.codeTicks then
      scanner.codeTicks = 0
      mark(scanner, first, to)
      return to + 1
    end
    position = to + 1
  end
end

local opensInlineMath = function(line, position)
  if not line:match("^%$[^%s$]", position) then
    return false
  end
  local closer = line:find("[^\\]%$", position + 1)
  if not closer then
    return false
  end
  local before = line:sub(closer, closer)
  local after = line:sub(closer + 2, closer + 2)
  return not before:match("%s") and not after:match("%d")
end

local skipLinkTarget = function(line, position)
  local opener = line:sub(position, position)
  local balanced = opener == "(" and "^%b()()" or "^%b[]()"
  local isTarget = line:match("^%(.-%)", position)
    or line:match("^%[.-%]", position)
  if not isTarget then
    return position
  end
  return line:match(balanced, position) or #line + 1
end

local MARK_SCANNERS = {
  ["\\"] = function(_, _, position)
    return position + 2
  end,
  ["`"] = function(scanner, line, position)
    local _, last = line:find("`+", position)
    local ticks = last - position + 1
    if scanner.isInQuote and ticks > 1 then
      return last + 1
    end
    scanner.codeTicks = ticks
    return scanCode(scanner, line, position, last + 1)
  end,
  ["$"] = function(scanner, line, position)
    if scanner.isInLinkText then
      return position + 1
    end
    local isBlock = vim.startswith(line:sub(position), BLOCK_MATH_MARK)
    if not isBlock and not opensInlineMath(line, position) then
      return position + 1
    end
    scanner.mathMark = isBlock and BLOCK_MATH_MARK or INLINE_MATH_MARK
    return scanMath(scanner, line, position, position + #scanner.mathMark)
  end,
  ["%"] = function(scanner, line, position)
    if line:sub(position, position + 1) ~= COMMENT_MARK then
      return position + 1
    end
    scanner.isInComment = not scanner.isInComment
    mark(scanner, position, position + 1)
    return position + 2
  end,
  ["<"] = function(scanner, line, position)
    if vim.startswith(line:sub(position), HTML_COMMENT_OPENER) then
      scanner.isInHtmlComment = true
      return scanHtmlComment(
        scanner,
        line,
        position,
        position + #HTML_COMMENT_OPENER
      )
    end
    local after = matchAny(AUTOLINKS, line, position)
    if not after then
      return position + 1
    end
    mark(scanner, position, after - 1)
    return after
  end,
  ["!"] = function(scanner, line, position)
    local after = line:match(INTERNAL_LINK, position)
    if after then
      mark(scanner, position, after - 1)
      return after
    end
    return position + 1
  end,
  ["["] = function(scanner, line, position)
    local after = line:match(INTERNAL_LINK, position)
      or line:match(FOOTNOTE_REFERENCE, position)
    if after then
      mark(scanner, position, after - 1)
      return after
    end
    local nestedCloser = scanner.isInLinkText
      and line:find("]", position + 1, true)
    if nestedCloser then
      return nestedCloser + 1
    end
    scanner.isInLinkText = true
    return position + 1
  end,
  ["]"] = function(scanner, line, position)
    if not scanner.isInLinkText then
      return position + 1
    end
    mark(scanner, position, position)
    scanner.isInLinkText = false
    return skipLinkTarget(line, position + 1)
  end,
}

local scanOpenSpan = function(scanner, line, position)
  if scanner.mathMark then
    return scanMath(scanner, line, position, position)
  end
  if scanner.isInHtmlComment then
    return scanHtmlComment(scanner, line, position, position)
  end
  if scanner.codeTicks > 0 then
    return scanCode(scanner, line, position, position)
  end
  return nil
end

local scanInline = function(scanner, line, first)
  local position = scanOpenSpan(scanner, line, first) or first
  while position <= #line do
    local found = line:find(MARK_CHARACTERS, position)
    if scanner.isInLinkText or scanner.isInComment then
      mark(scanner, position, (found or #line + 1) - 1)
    end
    if not found then
      return
    end
    local char = line:sub(found, found)
    position = MARK_SCANNERS[char](scanner, line, found)
    if scanner.isInLinkText or scanner.isInComment then
      mark(scanner, found, char == "]" and found or position - 1)
    end
  end
end

local skipLinkDefinition = function(scanner, line)
  local label, after = line:match("^%[([^%]]*)%]:()")
  if not label or label:match("^%^.*%s") then
    return 1
  end
  mark(scanner, 1, after - 1)
  return after
end

local updateList = function(scanner, indent)
  while
    scanner.isInList
    and indent < (scanner.listIndents[#scanner.listIndents] or 0)
  do
    table.remove(scanner.listIndents)
    scanner.isInList = #scanner.listIndents > 0
  end
  return scanner.isInList and scanner.listIndents[#scanner.listIndents] or 0
end

local scanQuote = function(scanner, line, position)
  scanner.isInQuote = true
  local textStart = position
  while line:match("^>", textStart) do
    textStart = line:match("^>%s*()", textStart)
  end
  local text = line:sub(textStart)
  if not findFence(text) then
    scanInline(scanner, line, textStart)
    return
  end
  local isClosing = scanner.codeTicks == MIN_FENCE_LENGTH
  scanner.codeTicks = isClosing and 0 or MIN_FENCE_LENGTH
  markFrom(scanner, line, textStart)
end

local openFence = function(scanner, line, fence)
  scanner.fence = fence
  scanner.isInQuote = false
  markFrom(scanner, line, 1)
end

local scanListItem = function(scanner, line, item)
  scanner.isInList = true
  scanner.isInQuote = false
  scanner.codeTicks = 0
  table.insert(scanner.listIndents, item.indent + #item.marker)
  local textStart = item.position + #item.marker
  local taskBox = line:match(TASK_BOX, textStart)
  textStart = textStart + (taskBox and #taskBox or 0)
  local fence = findFence(line:sub(textStart))
  if fence then
    openFence(scanner, line, fence)
    return
  end
  scanInline(scanner, line, textStart)
end

local scanBlankLine = function(scanner)
  scanner.isInQuote = false
  scanner.isIndentedCode = false
  scanner.allowsIndentedCode = true
end

local scanBlock = function(scanner, line)
  local indent = measureIndent(line)
  local listIndent = updateList(scanner, indent)
  local position = #line:match("^%s*") + 1
  local text = line:sub(position)

  local isIndentedCode = indent - listIndent >= CODE_INDENT_COLUMNS
    and (scanner.isIndentedCode or scanner.allowsIndentedCode)
  scanner.isIndentedCode = isIndentedCode
  if isIndentedCode then
    markFrom(scanner, line, 1)
    return
  end

  local canStartBlock = indent <= listIndent + MAX_MARKER_INDENT_COLUMNS
  scanner.allowsIndentedCode = canStartBlock and isHeading(text)
    or matchAny(SETEXT_UNDERLINES, line) ~= nil
  if canStartBlock and isHeading(text) then
    scanner.isInQuote = false
    scanInline(scanner, line, position)
    return
  end
  if canStartBlock and vim.startswith(text, ">") then
    scanQuote(scanner, line, position)
    return
  end
  local marker = canStartBlock
    and not isRule(text)
    and matchAny(LIST_MARKERS, text)
  if marker then
    scanListItem(
      scanner,
      line,
      { indent = indent, position = position, marker = marker }
    )
    return
  end
  local fence = canStartBlock and findFence(text)
  if fence then
    openFence(scanner, line, fence)
    return
  end
  scanInline(
    scanner,
    line,
    math.max(position, skipLinkDefinition(scanner, line))
  )
end

local scanLine = function(scanner, line)
  scanner.ranges = {}
  scanner.isInLinkText = false
  if scanner.isInFrontmatter then
    scanner.isInFrontmatter = line:match(FRONTMATTER_CLOSER) == nil
    markFrom(scanner, line, 1)
    return
  end
  if scanner.fence then
    if closesFence(line, scanner.fence) then
      scanner.fence = nil
      scanner.allowsIndentedCode = true
    end
    markFrom(scanner, line, 1)
    return
  end
  if scanner.mathMark or scanner.isInHtmlComment then
    scanInline(scanner, line, 1)
    return
  end
  if line:match("^%s*$") then
    scanBlankLine(scanner)
    return
  end
  if scanner.codeTicks <= MAX_LINE_CODE_TICKS then
    scanner.codeTicks = 0
  end
  scanBlock(scanner, line)
end

---@param params { lines: string[], line: integer, ch: integer }
---@return boolean
function M.isInNonProse(params)
  local scanner = newScanner()
  scanner.isInFrontmatter = params.lines[1] == FRONTMATTER_OPENER
  local firstLine = 1
  if scanner.isInFrontmatter then
    if params.line == 0 then
      return true
    end
    firstLine = 2
  end
  for index = firstLine, params.line + 1 do
    scanLine(scanner, params.lines[index] or "")
  end
  for _, range in ipairs(scanner.ranges) do
    if params.ch >= range[1] and params.ch <= range[2] then
      return true
    end
  end
  return false
end

return M
