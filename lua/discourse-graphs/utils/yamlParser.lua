local errors = require("discourse-graphs.utils.errors")
local json = require("discourse-graphs.utils.json")
local unicode = require("discourse-graphs.utils.unicode")

local M = {}

local MAX_DEPTH = 100
local MAX_CODE_POINT = 0x10FFFF
local CORE_TAG_PREFIX = "tag:yaml.org,2002:"
local FLOW_INDICATORS = ",[]{}"
local INDICATORS = "-?:,[]{}#&*!|>'\"%@`"

local CONSTANTS = {
  [""] = vim.NIL,
  ["~"] = vim.NIL,
  null = vim.NIL,
  Null = vim.NIL,
  NULL = vim.NIL,
  ["true"] = true,
  True = true,
  TRUE = true,
  ["false"] = false,
  False = false,
  FALSE = false,
  [".nan"] = 0 / 0,
  [".NaN"] = 0 / 0,
  [".NAN"] = 0 / 0,
}

for _, name in ipairs({ ".inf", ".Inf", ".INF" }) do
  CONSTANTS[name] = math.huge
  CONSTANTS["+" .. name] = math.huge
  CONSTANTS["-" .. name] = -math.huge
end

local NUMBER_PATTERNS = {
  "^[-+]?%d+$",
  "^[-+]?%d+%.%d*$",
  "^[-+]?%.%d+$",
  "^[-+]?%d+%.?%d*[eE][-+]?%d+$",
  "^[-+]?%.%d+[eE][-+]?%d+$",
}

local UNESCAPES = {
  ["0"] = "\0",
  a = "\a",
  b = "\b",
  t = "\t",
  ["\t"] = "\t",
  n = "\n",
  v = "\v",
  f = "\f",
  r = "\r",
  e = "\27",
  [" "] = " ",
  ['"'] = '"',
  ["/"] = "/",
  ["\\"] = "\\",
  N = "\194\133",
  _ = "\194\160",
  L = "\226\128\168",
  P = "\226\128\169",
}

local HEX_LENGTHS = { x = 2, u = 4, U = 8 }

---@class YamlState
---@field text string
---@field position integer
---@field depth integer
---@field anchors table<string, { value: unknown }>

local fail = function(message)
  error(errors.new("malformedFrontmatter", message), 0)
end

---@param text string
---@return unknown
function M.resolvePlainScalar(text)
  local constant = CONSTANTS[text]
  if constant ~= nil then
    return constant
  end
  if text:match("^0x%x+$") then
    return tonumber(text:sub(3), 16) or tonumber(text)
  end
  if text:match("^0o[0-7]+$") then
    return tonumber(text:sub(3), 8)
  end
  for _, pattern in ipairs(NUMBER_PATTERNS) do
    if text:match(pattern) then
      local number = tonumber((text:gsub("^[-+]", "")))
      return text:sub(1, 1) == "-" and number / -1 or number
    end
  end
  return text
end

local isOneOf = function(char, set)
  return char ~= "" and set:find(char, 1, true) ~= nil
end

local isSpaceOrEnd = function(char)
  return char == "" or char == " " or char == "\t" or char == "\n"
end

local charAt = function(state, position)
  return state.text:sub(position, position)
end

local peek = function(state)
  return charAt(state, state.position)
end

local getColumn = function(state, position)
  local lineStart = position
  while lineStart > 1 and charAt(state, lineStart - 1) ~= "\n" do
    lineStart = lineStart - 1
  end
  return position - lineStart
end

local isOnlySpaceBefore = function(state, position)
  local column = getColumn(state, position)
  return state.text:sub(position - column, position - 1):match("^ *$") ~= nil
end

local skipInlineSpace = function(state)
  local start = state.position
  state.position = state.text:find("[^ \t]", start) or #state.text + 1
  return state.position > start
end

local skipComment = function(state)
  if peek(state) == "#" then
    state.position = state.text:find("\n", state.position, true)
      or #state.text + 1
  end
end

local skipSeparation = function(state)
  local hasNewline = false
  while true do
    local hasSpace = skipInlineSpace(state)
    local isLineStart = state.position == 1
      or charAt(state, state.position - 1) == "\n"
    if hasSpace or isLineStart then
      skipComment(state)
    end
    if peek(state) ~= "\n" then
      break
    end
    hasNewline = true
    state.position = state.position + 1
  end
  if hasNewline and peek(state) ~= "" then
    local column = getColumn(state, state.position)
    local lineStart = state.position - column
    local indentation = state.text:sub(lineStart, state.position - 1)
    local isCollection = isOneOf(peek(state), "[]{},")
    if indentation:find("\t", 1, true) and not isCollection then
      fail("Tabs are not allowed as indentation")
    end
  end
  return hasNewline
end

local isDocumentMarker = function(state, position)
  local marker = state.text:sub(position, position + 2)
  return (marker == "---" or marker == "...")
    and getColumn(state, position) == 0
    and isSpaceOrEnd(charAt(state, position + 3))
end

local endInlineValue = function(state)
  local hasSpace = skipInlineSpace(state)
  if peek(state) == "#" and hasSpace then
    skipComment(state)
  end
end

local readFoldedBreak = function(state, minimumIndent)
  local newlines = 0
  while peek(state) == "\n" do
    newlines = newlines + 1
    state.position = state.position + 1
    local lineStart = state.position
    skipInlineSpace(state)
    local indent = #state.text:sub(lineStart, state.position - 1):match("^ *")
    if peek(state) == "" then
      fail("Missing closing quote")
    end
    if peek(state) ~= "\n" and indent < minimumIndent then
      fail("Multi-line quoted text must be indented")
    end
    if isDocumentMarker(state, lineStart) then
      fail("Document markers are not allowed in quoted text")
    end
  end
  return newlines == 1 and " " or string.rep("\n", newlines - 1)
end

local trimInlineEnd = function(parts, firstTrimmable)
  for index = #parts, firstTrimmable, -1 do
    local trimmed = parts[index]:gsub("[ \t]+$", "")
    parts[index] = trimmed
    if trimmed ~= "" then
      return
    end
  end
end

local readSingleQuoted = function(state, minimumIndent)
  local parts = {}
  state.position = state.position + 1
  while true do
    local stop = state.text:find("['\n]", state.position)
    if not stop then
      fail("Missing closing 'quote")
    end
    table.insert(parts, state.text:sub(state.position, stop - 1))
    state.position = stop
    if peek(state) == "\n" then
      trimInlineEnd(parts, #parts)
      table.insert(parts, readFoldedBreak(state, minimumIndent))
    elseif charAt(state, stop + 1) == "'" then
      table.insert(parts, "'")
      state.position = stop + 2
    else
      state.position = stop + 1
      return table.concat(parts)
    end
  end
end

local readHexEscape = function(state, length)
  local hex = state.text:sub(state.position + 2, state.position + 1 + length)
  local codePoint = #hex == length and not hex:find("%X") and tonumber(hex, 16)
  if not codePoint or codePoint > MAX_CODE_POINT then
    fail("Invalid escape sequence")
  end
  state.position = state.position + 2 + length
  return unicode.toChar(codePoint)
end

local readEscapedBreak = function(state, minimumIndent)
  state.position = state.position + 1
  local folded = readFoldedBreak(state, minimumIndent)
  return folded == " " and "" or folded
end

local readEscape = function(state, minimumIndent)
  local escape = charAt(state, state.position + 1)
  if escape == "\n" then
    return readEscapedBreak(state, minimumIndent)
  end
  if HEX_LENGTHS[escape] then
    return readHexEscape(state, HEX_LENGTHS[escape])
  end
  if not UNESCAPES[escape] then
    fail("Invalid escape sequence \\" .. escape)
  end
  state.position = state.position + 2
  return UNESCAPES[escape]
end

local readDoubleQuoted = function(state, minimumIndent)
  local parts = {}
  state.position = state.position + 1
  while true do
    local stop = state.text:find('["\\\n]', state.position)
    if not stop then
      fail('Missing closing "quote')
    end
    table.insert(parts, state.text:sub(state.position, stop - 1))
    state.position = stop
    local char = peek(state)
    if char == '"' then
      state.position = stop + 1
      return table.concat(parts)
    end
    if char == "\n" then
      trimInlineEnd(parts, #parts)
      table.insert(parts, readFoldedBreak(state, minimumIndent))
    else
      table.insert(parts, readEscape(state, minimumIndent))
    end
  end
end

local isPlainStart = function(state, isFlow)
  local char = peek(state)
  if isSpaceOrEnd(char) then
    return false
  end
  if not isOneOf(char, INDICATORS) then
    return true
  end
  if not isOneOf(char, "-?:") then
    return false
  end
  local following = charAt(state, state.position + 1)
  return not isSpaceOrEnd(following)
    and not (isFlow and isOneOf(following, FLOW_INDICATORS))
end

local findPlainLineEnd = function(state, isFlow)
  local position = state.position
  local lastContent = position - 1
  while position <= #state.text do
    local char = charAt(state, position)
    local following = charAt(state, position + 1)
    local endsAtColon = char == ":"
      and (
        isSpaceOrEnd(following)
        or (isFlow and isOneOf(following, FLOW_INDICATORS))
      )
    local endsAtComment = char == "#" and lastContent < position - 1
    local endsAtFlow = isFlow and isOneOf(char, FLOW_INDICATORS)
    if char == "\n" or endsAtColon or endsAtComment or endsAtFlow then
      break
    end
    if char ~= " " and char ~= "\t" then
      lastContent = position
    end
    position = position + 1
  end
  return lastContent, position
end

local readPlain = function(state, minimumIndent, isFlow, isKeyPosition)
  local lastContent, stop = findPlainLineEnd(state, isFlow)
  local parts = { state.text:sub(state.position, lastContent) }
  state.position = lastContent + 1
  while not isKeyPosition and charAt(state, stop) == "\n" do
    local lineStart = state.position
    state.position = stop
    local newlines = 0
    while peek(state) == "\n" do
      newlines = newlines + 1
      state.position = state.position + 1
      lineStart = state.position
      skipInlineSpace(state)
    end
    local indentation = state.text:sub(lineStart, state.position - 1)
    local indent = #indentation:match("^ *")
    local char = peek(state)
    local isContinued = char ~= ""
      and char ~= "#"
      and indent >= minimumIndent
      and not isDocumentMarker(state, lineStart)
      and not (isFlow and isOneOf(char, FLOW_INDICATORS))
    local content, nextStop = findPlainLineEnd(state, isFlow)
    if not isContinued or content < state.position then
      state.position = stop
      break
    end
    table.insert(parts, newlines == 1 and " " or string.rep("\n", newlines - 1))
    table.insert(parts, state.text:sub(state.position, content))
    state.position = content + 1
    stop = nextStop
  end
  return table.concat(parts)
end

local readBlockHeader = function(state)
  local header = state.text:match("^[|>]([%d+-]*)", state.position)
  local indentIndicator = header:match("%d")
  local chomping = header:match("[+-]") or ""
  local isValid = #header == #(indentIndicator or "") + #chomping
    and indentIndicator ~= "0"
  if not isValid then
    fail("Invalid block scalar header")
  end
  state.position = state.position + 1 + #header
  local hasSpace = skipInlineSpace(state)
  if hasSpace then
    skipComment(state)
  end
  if peek(state) ~= "\n" and peek(state) ~= "" then
    fail("Unexpected text after a block scalar header")
  end
  state.position = state.position + 1
  return tonumber(indentIndicator), chomping
end

local listRemainingLines = function(state)
  if state.position > #state.text then
    return {}
  end
  return vim.split(state.text:sub(state.position), "\n", { plain = true })
end

local findBlockIndent = function(lines, minimumIndent)
  local longestBlank = 0
  for _, line in ipairs(lines) do
    local indent = #line:match("^ *")
    if indent < #line then
      if indent >= minimumIndent and longestBlank > indent then
        fail("Block scalars with more-indented leading empty lines")
      end
      if indent >= minimumIndent then
        return indent
      end
      break
    end
    longestBlank = math.max(longestBlank, indent)
  end
  return math.max(longestBlank, minimumIndent)
end

local collectBlockLines = function(state, blockIndent)
  local collected = {}
  local lines = listRemainingLines(state)
  for index, line in ipairs(lines) do
    local indent = #line:match("^ *")
    local isBlank = indent == #line
    if not isBlank and indent < blockIndent then
      break
    end
    table.insert(collected, line:sub(blockIndent + 1))
    state.position = state.position + #line + (index < #lines and 1 or 0)
  end
  local endsWithText = #collected == #lines
  if endsWithText and #collected > 0 and collected[#collected] == "" then
    table.remove(collected)
  end
  return collected
end

local foldBlockLines = function(lines)
  local text = ""
  local separator = ""
  local wasMoreIndented = false
  for _, line in ipairs(lines) do
    local isMoreIndented = line:match("^[ \t]") ~= nil
    if isMoreIndented then
      if separator == " " then
        separator = "\n"
      elseif not wasMoreIndented and separator == "\n" then
        separator = "\n\n"
      end
      text = text .. separator .. line
      separator = "\n"
      wasMoreIndented = true
    elseif line == "" then
      if separator == "\n" then
        text = text .. "\n"
      else
        separator = "\n"
      end
    else
      text = text .. separator .. line
      separator = " "
      wasMoreIndented = false
    end
  end
  return text
end

local readBlockScalar = function(state, parentIndent)
  local isFolded = peek(state) == ">"
  local indicator, chomping = readBlockHeader(state)
  local minimumIndent = parentIndent + 1
  local blockIndent = indicator and math.max(parentIndent, 0) + indicator
    or findBlockIndent(listRemainingLines(state), minimumIndent)
  local lines = collectBlockLines(state, blockIndent)

  if table.concat(lines):match("^ *$") then
    lines = vim.tbl_map(function()
      return ""
    end, lines)
  end

  local contentCount = #lines
  while contentCount > 0 and lines[contentCount] == "" do
    contentCount = contentCount - 1
  end
  local trailingCount = #lines - contentCount
  local content = vim.list_slice(lines, 1, contentCount)
  if contentCount == 0 then
    return chomping == "+" and string.rep("\n", trailingCount) or ""
  end
  local text = isFolded and foldBlockLines(content)
    or table.concat(content, "\n")
  if chomping == "-" then
    return text
  end
  return text
    .. (chomping == "+" and string.rep("\n", trailingCount + 1) or "\n")
end

local toKeyText

local toFlowText
toFlowText = function(value)
  if type(value) ~= "table" then
    return value == vim.NIL and "null" or toKeyText(value)
  end
  local isMapping = json.isObject(value)
  local items = {}
  for _, key in ipairs(isMapping and json.keys(value) or {}) do
    local item = value[key]
    table.insert(
      items,
      item == vim.NIL and key or key .. ": " .. toFlowText(item)
    )
  end
  for _, item in ipairs(isMapping and {} or value) do
    table.insert(items, toFlowText(item))
  end
  if #items == 0 then
    return isMapping and "{}" or "[]"
  end
  return string.format(
    isMapping and "{ %s }" or "[ %s ]",
    table.concat(items, ", ")
  )
end

toKeyText = function(key)
  if key == vim.NIL then
    return ""
  end
  if type(key) == "table" then
    return toFlowText(key)
  end
  if type(key) ~= "number" then
    return tostring(key)
  end
  if key ~= key then
    return "NaN"
  end
  if math.abs(key) == math.huge then
    return key > 0 and "Infinity" or "-Infinity"
  end
  return json.encode(key)
end

local setPair = function(mapping, seenKeys, key, value)
  local identity = type(key) .. ":" .. toKeyText(key)
  if seenKeys[identity] and type(key) ~= "table" then
    fail("Map keys must be unique")
  end
  seenKeys[identity] = true
  mapping[toKeyText(key)] = value
end

local readNode

local readProperties = function(state)
  local properties = {}
  while true do
    local char = peek(state)
    local name = char == "&" and "anchor" or char == "!" and "tag" or nil
    if not name or properties[name] then
      return properties
    end
    local pattern = name == "anchor" and "^[^ \t\n,%[%]{}]+" or "^[^ \t\n,]+"
    local text = state.text:match(pattern, state.position)
    if name == "anchor" and #text == 1 then
      fail("Anchor cannot be an empty string")
    end
    properties[name] = text
    properties.first = properties.first or state.position
    state.position = state.position + #text
    properties.stop = state.position
    skipInlineSpace(state)
  end
end

local toTagName = function(tag)
  local name = tag:match("^!!(.+)$")
  if name then
    return name
  end
  local verbatim = tag:match("^!<(.*)>$")
  if verbatim and vim.startswith(verbatim, CORE_TAG_PREFIX) then
    return verbatim:sub(#CORE_TAG_PREFIX + 1)
  end
  return nil
end

local applyTag = function(tag, text, value)
  if not tag or not text then
    return value
  end
  local name = toTagName(tag)
  local resolved = M.resolvePlainScalar(text)
  local isResolved = (name == "int" and type(resolved) == "number")
    or (name == "float" and type(resolved) == "number")
    or (name == "bool" and type(resolved) == "boolean")
    or (name == "null" and resolved == vim.NIL)
  return isResolved and resolved or text
end

local readAlias = function(state)
  local name = state.text:match("^%*([^ \t\n,%[%]{}]*)", state.position)
  if name == "" then
    fail("Alias cannot be an empty string")
  end
  state.position = state.position + 1 + #name
  local anchor = state.anchors[name]
  if not anchor then
    fail("Unresolved alias: " .. name)
  end
  return anchor.value
end

local readFlowCollection

local readFlowNode = function(state, minimumIndent)
  local properties = readProperties(state)
  if properties.first then
    skipSeparation(state)
  end
  local char = peek(state)
  local value, text
  if char == "*" then
    value = readAlias(state)
  elseif char == "[" or char == "{" then
    value = readFlowCollection(state, minimumIndent)
  elseif char == "'" then
    text = readSingleQuoted(state, minimumIndent)
    value = text
  elseif char == '"' then
    text = readDoubleQuoted(state, minimumIndent)
    value = text
  elseif isPlainStart(state, true) then
    text = readPlain(state, minimumIndent, true, false)
    value = M.resolvePlainScalar(text)
  elseif isOneOf(char, "@`%|>") then
    fail("Unexpected character " .. char)
  else
    value = vim.NIL
  end
  value = applyTag(properties.tag, text, value)
  if properties.anchor then
    state.anchors[properties.anchor:sub(2)] = { value = value }
  end
  return value
end

local isFlowValueIndicator = function(state, wasJsonLike)
  if peek(state) ~= ":" then
    return false
  end
  local following = charAt(state, state.position + 1)
  return wasJsonLike
    or isSpaceOrEnd(following)
    or isOneOf(following, FLOW_INDICATORS)
end

local checkFlowIndent = function(state, hasNewline, minimumIndent, closer)
  local char = peek(state)
  if char == "" then
    fail("Flow collection must end with a " .. closer)
  end
  local isUnderIndented = hasNewline
    and getColumn(state, state.position) < minimumIndent
  if isUnderIndented and char ~= closer then
    fail("Flow collections must be indented")
  end
end

readFlowCollection = function(state, minimumIndent)
  state.depth = state.depth + 1
  if state.depth > MAX_DEPTH then
    fail("Too many nested collections")
  end
  local isMapping = peek(state) == "{"
  local closer = isMapping and "}" or "]"
  local collection = isMapping and json.object({}) or {}
  local seenKeys = {}
  state.position = state.position + 1
  local expectsItem = true
  while true do
    checkFlowIndent(state, skipSeparation(state), minimumIndent, closer)
    local char = peek(state)
    if char == closer then
      state.position = state.position + 1
      break
    end
    if char == "," then
      if expectsItem then
        fail("Unexpected , in flow collection")
      end
      expectsItem = true
      state.position = state.position + 1
    else
      if not expectsItem then
        fail("Missing , between flow collection items")
      end
      expectsItem = false
      local isExplicit = char == "?"
        and isSpaceOrEnd(charAt(state, state.position + 1))
      if isExplicit then
        state.position = state.position + 1
        skipSeparation(state)
      end
      local wasJsonLike = isOneOf(peek(state), "\"'[{")
      local start = state.position
      local key = readFlowNode(state, minimumIndent)
      local keyEnd = state.position
      local hasNewline = skipSeparation(state)
      local isPair = isFlowValueIndicator(state, wasJsonLike)
      if isPair and not isMapping and not isExplicit then
        local spansLines = hasNewline
          or state.text:sub(start, keyEnd):find("\n", 1, true)
        if spansLines then
          fail(
            "Implicit keys of flow sequence pairs need to be on a single line"
          )
        end
      end
      local value = vim.NIL
      if isPair then
        state.position = state.position + 1
        skipSeparation(state)
        value = readFlowNode(state, minimumIndent)
      end
      if not isPair and state.position == start then
        fail("Unexpected character " .. peek(state))
      end
      if isMapping then
        setPair(collection, seenKeys, key, value)
      elseif isPair or isExplicit then
        local pair = json.object({})
        setPair(pair, {}, key, value)
        table.insert(collection, pair)
      else
        table.insert(collection, key)
      end
    end
  end
  state.depth = state.depth - 1
  return collection
end

local isIndicatorHere = function(state, indicator)
  return peek(state) == indicator
    and isSpaceOrEnd(charAt(state, state.position + 1))
end

local tryReadImplicitKey = function(state)
  local start = state.position
  local savedAnchors = vim.tbl_extend("force", {}, state.anchors)
  local lineEnd = state.text:find("\n", start, true) or #state.text + 1
  local ok, key = pcall(function()
    local isFlow = isOneOf(peek(state), "[{")
    if isOneOf(peek(state), "\"'") or isFlow then
      return readFlowNode(state, 0)
    end
    local properties = readProperties(state)
    local first = peek(state)
    local text, value
    if first == "*" then
      value = readAlias(state)
    elseif isOneOf(first, "\"'[{") then
      value = readFlowNode(state, 0)
      text = type(value) == "string" and value or nil
    elseif isPlainStart(state, false) then
      text = readPlain(state, 0, false, true)
      value = M.resolvePlainScalar(text)
    elseif isIndicatorHere(state, ":") then
      text = ""
      value = vim.NIL
    else
      fail("Not a key")
    end
    value = applyTag(properties.tag, text, value)
    if properties.anchor then
      state.anchors[properties.anchor:sub(2)] = { value = value }
    end
    return value
  end)
  skipInlineSpace(state)
  local isKey = ok
    and state.position <= lineEnd
    and isIndicatorHere(state, ":")
    and state.position - start <= 1024
  if isKey then
    state.position = state.position + 1
    return true, key
  end
  state.position = start
  state.anchors = savedAnchors
  return false, nil
end

local seekContent = function(state)
  local hasNewline = skipSeparation(state)
  if peek(state) == "" then
    return nil, hasNewline
  end
  if isDocumentMarker(state, state.position) then
    fail("Source contains multiple documents")
  end
  return getColumn(state, state.position), hasNewline
end

local readBlockSequence = function(state, indent)
  local list = {}
  while true do
    state.position = state.position + 1
    table.insert(list, readNode(state, indent, false))
    local column = seekContent(state)
    if not column or column < indent then
      break
    end
    if column > indent then
      fail("All sequence items must start at the same column")
    end
    if not isIndicatorHere(state, "-") then
      break
    end
  end
  return list
end

local readExplicitPair = function(state, indent)
  state.position = state.position + 1
  local key = readNode(state, indent, true)
  local column = seekContent(state)
  if column ~= indent or not isIndicatorHere(state, ":") then
    return key, vim.NIL
  end
  state.position = state.position + 1
  return key, readNode(state, indent, true)
end

local readBlockMapping = function(state, indent, firstKey)
  local mapping = json.object({})
  local seenKeys = {}
  local hasKey, key = firstKey ~= nil, firstKey
  while true do
    if hasKey then
      setPair(mapping, seenKeys, key, readNode(state, indent, true))
    elseif isIndicatorHere(state, "?") then
      setPair(mapping, seenKeys, readExplicitPair(state, indent))
    else
      fail("Implicit map keys need to be followed by map values")
    end
    local column = seekContent(state)
    if not column or column < indent then
      break
    end
    if column > indent then
      fail("All mapping items must start at the same column")
    end
    hasKey, key = tryReadImplicitKey(state)
    if not hasKey and isIndicatorHere(state, "-") then
      break
    end
  end
  return mapping
end

local readScalarOrFlow = function(state, parentIndent)
  local char = peek(state)
  if char == "|" or char == ">" then
    return readBlockScalar(state, parentIndent)
  end
  local minimumIndent = parentIndent + 1
  if isPlainStart(state, false) then
    local text = readPlain(state, minimumIndent, false, false)
    endInlineValue(state)
    if isIndicatorHere(state, ":") then
      fail("Nested mappings are not allowed in compact mappings")
    end
    return M.resolvePlainScalar(text), text
  end
  if not isOneOf(char, "\"'[{*") then
    fail("Unexpected character " .. char)
  end
  local value = readFlowNode(state, minimumIndent)
  endInlineValue(state)
  local rest = peek(state)
  if rest ~= "\n" and rest ~= "" then
    fail("Unexpected text after a value")
  end
  local isQuoted = char == "'" or char == '"'
  return value, isQuoted and value or nil
end

local readContent = function(state, parentIndent, isMapValue, hasNewline)
  local column = getColumn(state, state.position)
  local isAtLineStart = hasNewline and isOnlySpaceBefore(state, state.position)
  local canStartBlock = isAtLineStart or not isMapValue
  local lineStart = state.position - column
  local isTabbed = state.text
    :sub(lineStart, state.position - 1)
    :find("\t", 1, true) ~= nil
  if canStartBlock then
    local isSequence = isIndicatorHere(state, "-")
    local isExplicit = isIndicatorHere(state, "?")
    local isKey, key = false, nil
    if not isSequence and not isExplicit then
      isKey, key = tryReadImplicitKey(state)
    end
    if isTabbed and (isSequence or isExplicit or isKey) then
      fail("Tabs are not allowed as indentation")
    end
    if isSequence then
      return readBlockSequence(state, column)
    end
    if isExplicit or isKey then
      return readBlockMapping(state, column, key)
    end
  end
  return readScalarOrFlow(state, parentIndent)
end

readNode = function(state, parentIndent, isMapValue)
  state.depth = state.depth + 1
  if state.depth > MAX_DEPTH then
    fail("Too many nested collections")
  end
  local start = state.position
  local column, hasNewline = seekContent(state)
  local isSequenceOfParent = isMapValue
    and hasNewline
    and column == parentIndent
    and isIndicatorHere(state, "-")
  local isInside = column
    and (not hasNewline or column > parentIndent or isSequenceOfParent)
  if not isInside then
    state.depth = state.depth - 1
    state.position = start
    return vim.NIL
  end

  local beforeProperties = state.position
  local isKeyWithProperties = false
  local properties = {}
  if isOneOf(peek(state), "&!") then
    local canStartBlock = hasNewline or not isMapValue
    if canStartBlock then
      isKeyWithProperties = tryReadImplicitKey(state)
      state.position = beforeProperties
    end
    if not isKeyWithProperties then
      properties = readProperties(state)
      local contentColumn, hasBreak = seekContent(state)
      local isEmpty = not contentColumn
        or (
          hasBreak
          and contentColumn <= parentIndent
          and not (
            isMapValue
            and contentColumn == parentIndent
            and isIndicatorHere(state, "-")
          )
        )
      if isEmpty then
        state.position = properties.stop
        state.depth = state.depth - 1
        local value = applyTag(properties.tag, "", vim.NIL)
        if properties.anchor then
          state.anchors[properties.anchor:sub(2)] = { value = value }
        end
        return value
      end
      hasNewline = hasNewline and hasBreak or hasBreak
    end
  end

  local isAfterProperties = properties.first ~= nil
  local value, text = readContent(
    state,
    parentIndent,
    isMapValue or isAfterProperties,
    hasNewline
  )
  value = applyTag(properties.tag, text, value)
  if properties.anchor then
    state.anchors[properties.anchor:sub(2)] = { value = value }
  end
  state.depth = state.depth - 1
  return value
end

local parseDocument = function(yaml)
  local state = {
    text = yaml:gsub("\r\n", "\n"),
    position = 1,
    depth = 0,
    anchors = {},
  }
  if not seekContent(state) then
    return vim.NIL
  end
  state.position = 1
  local value = readNode(state, -1, false)
  if seekContent(state) then
    fail("Unexpected content after the document")
  end
  return value
end

---@param yaml string
---@return unknown?
---@return DgError?
function M.parse(yaml)
  local ok, value = pcall(parseDocument, yaml)
  if ok then
    return value, nil
  end
  if errors.is(value) then
    return nil, value
  end
  error(value, 0)
end

return M
