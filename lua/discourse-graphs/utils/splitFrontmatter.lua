local M = {}

local DELIMITER_LINE = "^%-%-%-[ \t]*$"

---@class SplitFrontmatter
---@field yaml string?
---@field body string
---@field opening? string
---@field closing? string
---@field lineEnding? string

local readLine = function(content, position)
  local lineEnd = content:find("\n", position, true)
  if not lineEnd then
    return content:sub(position), "", #content + 1
  end
  local hasCarriageReturn = content:sub(lineEnd - 1, lineEnd - 1) == "\r"
    and lineEnd > position
  local textEnd = hasCarriageReturn and lineEnd - 2 or lineEnd - 1
  return content:sub(position, textEnd),
    content:sub(textEnd + 1, lineEnd),
    lineEnd + 1
end

---@param content string
---@return SplitFrontmatter
function M.splitFrontmatter(content)
  local firstLine, firstEnding, position = readLine(content, 1)
  if not firstLine:match(DELIMITER_LINE) or firstEnding == "" then
    return { yaml = nil, body = content }
  end

  local yamlStart = position
  while position <= #content do
    local lineStart = position
    local line, ending, nextPosition = readLine(content, position)
    if line:match(DELIMITER_LINE) then
      local yaml = content:sub(yamlStart, lineStart - 1):gsub("\r?\n$", "")
      return {
        yaml = yaml,
        body = content:sub(nextPosition),
        opening = firstLine .. firstEnding,
        closing = line .. ending,
        lineEnding = firstEnding,
      }
    end
    position = nextPosition
  end

  return { yaml = nil, body = content }
end

return M
