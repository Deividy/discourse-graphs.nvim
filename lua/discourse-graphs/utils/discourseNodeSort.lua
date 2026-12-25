local discourseNodeAuthor =
  require("discourse-graphs.utils.discourseNodeAuthor")
local jsString = require("discourse-graphs.utils.jsString")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

---@alias SortKey
---| "relevance"
---| "title"
---| "dateCreated"
---| "dateModified"
---| "author"

---@alias SortDirection
---| "asc"
---| "desc"

---@class SortableSearchResult
---@field file TFile
---@field title string
---@field match { score: number }

---@type { key: SortKey, label: string }[]
M.SORT_OPTIONS = {
  { key = "relevance", label = "Relevance" },
  { key = "title", label = "Alphabetical" },
  { key = "dateCreated", label = "Date created" },
  { key = "dateModified", label = "Date modified" },
  { key = "author", label = "Author" },
}

---@type SortKey
M.DEFAULT_SORT_KEY = "relevance"
---@type SortDirection
M.DEFAULT_SORT_DIRECTION = "desc"

local DIRECTION_LABELS = {
  relevance = { desc = "Best match first", asc = "Worst match first" },
  title = { asc = "A to Z", desc = "Z to A" },
  dateCreated = { desc = "Newest first", asc = "Oldest first" },
  dateModified = { desc = "Newest first", asc = "Oldest first" },
  author = { asc = "A to Z", desc = "Z to A" },
}

local DEFAULT_DIRECTIONS = {
  relevance = "desc",
  title = "asc",
  dateCreated = "desc",
  dateModified = "desc",
  author = "asc",
}

local STAT_FIELDS = { dateCreated = "ctime", dateModified = "mtime" }

---@param params { sortKey: SortKey, direction: SortDirection }
---@return string
function M.getSortDirectionLabel(params)
  return DIRECTION_LABELS[params.sortKey][params.direction]
end

---@param sortKey SortKey
---@return SortDirection
function M.getDefaultDirectionForKey(sortKey)
  return DEFAULT_DIRECTIONS[sortKey]
end

---@param sortKey SortKey
---@return string
function M.getSortOptionLabel(sortKey)
  for _, option in ipairs(M.SORT_OPTIONS) do
    if option.key == sortKey then
      return option.label
    end
  end
  return ""
end

local getAuthorName = function(result, authorNameByPath)
  return authorNameByPath and authorNameByPath[result.file.path] or ""
end

local compareUnattributedLast = function(left, right, authorNameByPath)
  local isLeftUnattributed = discourseNodeAuthor.isUnattributedAuthorName(
    getAuthorName(left, authorNameByPath)
  )
  local isRightUnattributed = discourseNodeAuthor.isUnattributedAuthorName(
    getAuthorName(right, authorNameByPath)
  )
  if isLeftUnattributed == isRightUnattributed then
    return 0
  end
  return isLeftUnattributed and 1 or -1
end

local makeStatReader = function(field)
  local valuesByPath = {}
  return function(result)
    local path = result.file.path
    if valuesByPath[path] == nil then
      local stats = result.file.stat or workspace.stat(result.file) or {}
      valuesByPath[path] = stats[field] or 0
    end
    return valuesByPath[path]
  end
end

local makeAscendingComparators = function(authorNameByPath)
  local readCreated = makeStatReader(STAT_FIELDS.dateCreated)
  local readModified = makeStatReader(STAT_FIELDS.dateModified)
  return {
    relevance = function(left, right)
      return left.match.score - right.match.score
    end,
    title = function(left, right)
      return jsString.localeCompare(left.title, right.title)
    end,
    dateCreated = function(left, right)
      return readCreated(left) - readCreated(right)
    end,
    dateModified = function(left, right)
      return readModified(left) - readModified(right)
    end,
    author = function(left, right)
      local authorDelta = jsString.localeCompare(
        getAuthorName(left, authorNameByPath),
        getAuthorName(right, authorNameByPath)
      )
      if authorDelta ~= 0 then
        return authorDelta
      end
      return jsString.localeCompare(left.title, right.title)
    end,
  }
end

---@generic T: SortableSearchResult
---@param params { results: T[], sortKey: SortKey, direction: SortDirection, authorNameByPath?: table<string, string> }
---@return T[]
function M.sortSearchResults(params)
  local authorNameByPath = params.authorNameByPath
  local compareAscending =
    makeAscendingComparators(authorNameByPath)[params.sortKey]
  local sorted = vim.list_slice(params.results)
  return jsString.sortStable(sorted, function(left, right)
    if params.sortKey == "author" then
      local unattributedDelta =
        compareUnattributedLast(left, right, authorNameByPath)
      if unattributedDelta ~= 0 then
        return unattributedDelta
      end
    end
    local delta = compareAscending(left, right)
    return params.direction == "asc" and delta or -delta
  end)
end

return M
