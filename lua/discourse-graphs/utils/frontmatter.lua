local json = require("discourse-graphs.utils.json")
local splitFrontmatter =
  require("discourse-graphs.utils.splitFrontmatter").splitFrontmatter
local workspace = require("discourse-graphs.utils.workspace")
local yamlParser = require("discourse-graphs.utils.yamlParser")
local yamlWriter = require("discourse-graphs.utils.yamlWriter")

local M = {}

local OPENING = "^%-%-%-\r?\n"
local CLOSING = "\n%-%-%-[ \t]*()\r?(\n?)"
local MARKDOWN_EXTENSION = "md"

---@class FrontmatterInfo
---@field yaml string
---@field from integer
---@field to integer
---@field contentStart integer

---@param content string
---@return FrontmatterInfo?
function M.getFrontMatterInfo(content)
  local _, openingEnd = content:find(OPENING)
  if not openingEnd then
    return nil
  end
  local position = 1
  while true do
    local first, last, afterDashes, newline = content:find(CLOSING, position)
    if not first then
      return nil
    end
    local isAtEnd = afterDashes == #content + 1
    if newline == "\n" or isAtEnd then
      return {
        yaml = content:sub(openingEnd + 1, first),
        from = openingEnd + 1,
        to = first,
        contentStart = last + 1,
      }
    end
    position = first + 1
  end
end

---@param yaml string
---@return unknown?
---@return DgError?
function M.parseYaml(yaml)
  return yamlParser.parse(yaml)
end

---@param value table
---@return string
function M.stringifyYaml(value)
  return yamlWriter.stringify(value)
end

---@class ParsedFrontmatter
---@field frontmatter table
---@field body string

---@param content string
---@return ParsedFrontmatter
function M.parseFrontmatter(content)
  local split = splitFrontmatter(content)
  if split.yaml == nil then
    return { frontmatter = json.object({}), body = split.body }
  end
  local data = M.parseYaml(split.yaml)
  if not json.isObject(data) then
    return { frontmatter = json.object({}), body = split.body }
  end
  return { frontmatter = data, body = split.body }
end

---@param content string
---@return table?
---@return DgError?
function M.readFrontmatter(content)
  local info = M.getFrontMatterInfo(content)
  if not info then
    return nil, nil
  end
  local data, parseError = M.parseYaml(info.yaml)
  if parseError then
    return nil, parseError
  end
  if not json.isObject(data) then
    return nil, nil
  end
  return data, nil
end

---@param target TFile|string
---@return table?
---@return DgError?
function M.getFrontmatter(target)
  local content, err = workspace.read(target)
  if not content then
    return nil, err
  end
  return M.readFrontmatter(content)
end

local applyToSequence = function(list, fn)
  local items = json.copy(list)
  fn(list)
  return items, next(list) == nil
end

local applyToData = function(data, fn)
  if type(data) ~= "table" then
    data = json.object({})
  end
  if not json.isObject(data) then
    return applyToSequence(data, fn)
  end
  fn(data)
  return data, #json.keys(data) == 0
end

---@param content string
---@param fn fun(frontmatter: table)
---@return string?
---@return DgError?
function M.applyFrontMatter(content, fn)
  local info = M.getFrontMatterInfo(content)
  local parsed, parseError = vim.NIL, nil
  if info then
    parsed, parseError = M.parseYaml(info.yaml)
  end
  if parseError then
    return nil, parseError
  end
  if parsed ~= vim.NIL and type(parsed) ~= "table" then
    info, parsed = nil, vim.NIL
  end

  local data, isEmpty = applyToData(parsed, fn)
  if isEmpty then
    return info and content:sub(info.contentStart) or content, nil
  end
  local yaml = M.stringifyYaml(data)
  if not info then
    return "---\n" .. yaml .. "---\n" .. content, nil
  end
  return content:sub(1, info.from - 1) .. yaml .. content:sub(info.to + 1), nil
end

---@param target TFile|string
---@param fn fun(frontmatter: table)
---@return WriteResult
function M.processFrontMatter(target, fn)
  local path = type(target) == "table" and target.path or target
  if not path:lower():match("%." .. MARKDOWN_EXTENSION .. "$") then
    return { outcome = "unchanged" }
  end
  return workspace.process(target, function(content)
    return M.applyFrontMatter(content, fn)
  end)
end

return M
