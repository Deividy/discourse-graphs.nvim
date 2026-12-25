local json = require("discourse-graphs.utils.json")
local yamlParser = require("discourse-graphs.utils.yamlParser")

local M = {}

local INDENT_STEP = "  "
local MULTILINE_DOUBLE_QUOTED_LENGTH = 40
local MAX_IMPLICIT_KEY_LENGTH = 1024
local CONTROL_CHARACTERS = "[%z\1-\8\11-\31\127]"
local C1_CONTROL_CHARACTERS = "\194[\128-\159]"
local LONE_SURROGATES = "\237[\160-\191][\128-\191]"
local HEX_ESCAPES = {
  ["0000"] = "\\0",
  ["0007"] = "\\a",
  ["000b"] = "\\v",
  ["001b"] = "\\e",
}

local PLAIN_FORBIDDEN_PATTERNS = {
  "^[\n\t ,%[%]{}#&*!|>'\"%%@`]",
  "^[?-]$",
  "^[?-][ \t]",
  "[\n:][ \t]",
  "[ \t]\n",
  "[\n\t ]#",
  "[\n\t :]$",
}

---@class YamlWriterContext
---@field indent string
---@field isKey boolean

local hasDocumentMarker = function(text)
  local lines = text:gsub("\r", "\n"):gsub("\226\128[\168\169]", "\n")
  for _, line in ipairs(vim.split(lines, "\n", { plain = true })) do
    if line:match("^%%") or line:match("^%-%-%-") or line:match("^%.%.%.") then
      return true
    end
  end
  return false
end

local hasControlCharacter = function(text)
  return text:find(CONTROL_CHARACTERS) ~= nil
    or text:find(C1_CONTROL_CHARACTERS) ~= nil
    or text:find(LONE_SURROGATES) ~= nil
end

local countUtf16Units = function(text)
  local _, continuationBytes = text:gsub("[\128-\191]", "")
  local _, astralCharacters = text:gsub("[\240-\247]", "")
  return #text - continuationBytes + astralCharacters
end

local writeDoubleQuoted = function(text, context)
  local encoded = json.encode(text)
  local isOneLine = context.isKey
    or countUtf16Units(encoded) < MULTILINE_DOUBLE_QUOTED_LENGTH
  local parts = {}
  local cursor = 1
  while cursor <= #encoded do
    local char = encoded:sub(cursor, cursor)
    local escape = encoded:sub(cursor + 1, cursor + 1)
    if char == " " and encoded:sub(cursor + 1, cursor + 2) == "\\n" then
      table.insert(parts, "\\ ")
      cursor = cursor + 1
    elseif char ~= "\\" then
      table.insert(parts, char)
      cursor = cursor + 1
    elseif escape == "u" then
      local hex = encoded:sub(cursor + 2, cursor + 5)
      local isByte = hex:sub(1, 2) == "00"
      table.insert(
        parts,
        HEX_ESCAPES[hex]
          or (isByte and "\\x" or "\\u") .. hex:sub(isByte and 3 or 1)
      )
      cursor = cursor + 6
    elseif
      escape ~= "n"
      or isOneLine
      or encoded:sub(cursor + 2, cursor + 2) == '"'
    then
      table.insert(parts, char .. escape)
      cursor = cursor + 2
    else
      table.insert(parts, "\n\n")
      cursor = cursor + 2
      while encoded:match('^\\n[^"]', cursor) do
        table.insert(parts, "\n")
        cursor = cursor + 2
      end
      table.insert(parts, context.indent)
      if encoded:sub(cursor, cursor) == " " then
        table.insert(parts, "\\")
      end
    end
  end
  return table.concat(parts)
end

local writeSingleQuoted = function(text, context)
  local mustEscape = (context.isKey and text:find("\n", 1, true))
    or text:find("[ \t]\n")
    or text:find("\n[ \t]")
  if mustEscape then
    return writeDoubleQuoted(text, context)
  end
  local escaped = text:gsub("'", "''"):gsub("\n+", function(newlines)
    return newlines .. "\n" .. context.indent
  end)
  return "'" .. escaped .. "'"
end

local writeQuoted = function(text, context)
  local hasDouble = text:find('"', 1, true) ~= nil
  local hasSingle = text:find("'", 1, true) ~= nil
  if hasDouble and not hasSingle then
    return writeSingleQuoted(text, context)
  end
  return writeDoubleQuoted(text, context)
end

local indentAfterNewlines = function(text, indent)
  return (
    text:gsub("\n+", function(newlines)
      return newlines .. indent
    end)
  )
end

local getChomping = function(tail)
  local firstNewline = tail:find("\n", 1, true)
  if not firstNewline then
    return "-"
  end
  return firstNewline == #tail and "" or "+"
end

local writeBlockLiteral = function(text, context)
  if text:find("\n[\t ]+$") then
    return writeQuoted(text, context)
  end
  local indent = context.indent
  local body, tail = text:match("^(.-)([\n\t ]*)$")
  local chomping = body == "" and "+" or getChomping(tail)
  local indentedTail = tail:gsub("\n$", ""):gsub("(\n+)([^\n])", function(a, b)
    return a .. indent .. b
  end)

  local leading = body:match("^[ \n]*")
  local start = leading:match("^.*\n") or ""
  local indicator = leading:find(" ", 1, true) and tostring(#INDENT_STEP) or ""
  return string.format("|%s%s\n", indicator, chomping)
    .. indent
    .. indentAfterNewlines(start, indent)
    .. indentAfterNewlines(body:sub(#start + 1), indent)
    .. indentedTail
end

local canBePlain = function(text)
  for _, pattern in ipairs(PLAIN_FORBIDDEN_PATTERNS) do
    if text:find(pattern) then
      return false
    end
  end
  return true
end

local writeString = function(text, context)
  if hasControlCharacter(text) then
    return writeDoubleQuoted(text, context)
  end
  if text:find("\n", 1, true) then
    return context.isKey and writeQuoted(text, context)
      or writeBlockLiteral(text, context)
  end
  local isUnsafeKey = context.isKey
    and context.indent == INDENT_STEP
    and hasDocumentMarker(text)
  local isPlain = canBePlain(text)
    and not isUnsafeKey
    and type(yamlParser.resolvePlainScalar(text)) == "string"
  return isPlain and text or writeQuoted(text, context)
end

local writeNumber = function(value)
  if value ~= value then
    return ".nan"
  end
  if value == math.huge then
    return ".inf"
  end
  if value == -math.huge then
    return "-.inf"
  end
  if value == 0 and 1 / value < 0 then
    return "-0"
  end
  return json.encode(value)
end

local writeNode

local writeKey = function(key, indent)
  local text = writeString(key, { indent = indent, isKey = true })
  if countUtf16Units(text) > MAX_IMPLICIT_KEY_LENGTH then
    return "? " .. text .. "\n" .. indent:sub(1, -#INDENT_STEP - 1) .. ":", true
  end
  return text .. ":", false
end

local writePair = function(key, value, indent)
  local valueIndent = indent .. INDENT_STEP
  local prefix, isExplicit = writeKey(key, valueIndent)
  local text = writeNode(value, valueIndent)
  if text == "" then
    return prefix
  end
  local isCollection = type(value) == "table" and next(value) ~= nil
  if isCollection and not isExplicit then
    return prefix .. "\n" .. valueIndent .. text
  end
  return prefix .. " " .. text
end

local writeMapping = function(mapping, indent)
  local entries = {}
  for _, key in ipairs(json.keys(mapping)) do
    table.insert(entries, writePair(key, mapping[key], indent))
  end
  return table.concat(entries, "\n" .. indent)
end

local writeSequence = function(list, indent)
  local items = {}
  for _, item in ipairs(list) do
    table.insert(items, "- " .. writeNode(item, indent .. INDENT_STEP))
  end
  return table.concat(items, "\n" .. indent)
end

writeNode = function(value, indent)
  if value == vim.NIL or value == nil then
    return ""
  end
  local kind = type(value)
  if kind == "string" then
    return writeString(value, { indent = indent, isKey = false })
  end
  if kind == "number" then
    return writeNumber(value)
  end
  if kind == "boolean" then
    return tostring(value)
  end
  if kind ~= "table" then
    error(string.format("Cannot write a %s as YAML", kind), 0)
  end
  local isMapping = json.isObject(value)
  if next(value) == nil then
    return isMapping and "{}" or "[]"
  end
  return isMapping and writeMapping(value, indent)
    or writeSequence(value, indent)
end

---@param value table
---@return string
function M.stringify(value)
  return writeNode(value, "") .. "\n"
end

return M
