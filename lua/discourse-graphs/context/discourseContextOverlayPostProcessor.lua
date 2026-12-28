local discourseContextBadge =
  require("discourse-graphs.context.discourseContextBadge")
local discourseLinkUtils =
  require("discourse-graphs.context.discourseLinkUtils")
local internalLinkParsing = require("discourse-graphs.lib.internalLinkParsing")
local relationsIndex = require("discourse-graphs.relations.relationsIndex")

local M = {}

local EMBED_PREFIX = "!"
local NOT_A_TARGET = false

M.NAMESPACE = vim.api.nvim_create_namespace("dg-discourse-context-overlay")

---@class DiscourseLinkTargetCache
---@field version integer
---@field settings Settings
---@field targetsByLink table<string, DiscourseLinkTarget|false>

---@type table<string, DiscourseLinkTargetCache>
local cachesByWorkspacePath = {}

local getCache = function(plugin)
  local version = relationsIndex.getVersion(plugin)
  local cache = cachesByWorkspacePath[plugin.workspacePath]
  local isCurrent = cache ~= nil
    and cache.version == version
    and cache.settings == plugin.settings
  if not isCurrent then
    cache = {
      version = version,
      settings = plugin.settings,
      targetsByLink = {},
    }
    cachesByWorkspacePath[plugin.workspacePath] = cache
  end
  return cache
end

local resolveTarget = function(plugin, linktext, sourcePath)
  local cache = getCache(plugin)
  local key = string.format("%s\n%s", sourcePath, linktext)
  if cache.targetsByLink[key] == nil then
    cache.targetsByLink[key] = discourseLinkUtils.resolveDiscourseLinkTarget({
      plugin = plugin,
      linktext = linktext,
      sourcePath = sourcePath,
    }) or NOT_A_TARGET
  end
  return cache.targetsByLink[key] or nil
end

---@param plugin DiscourseGraphPlugin
function M.clearCache(plugin)
  cachesByWorkspacePath[plugin.workspacePath] = nil
end

local listVisibleRanges = function(bufnr)
  local ranges = {}
  for _, winid in ipairs(vim.fn.win_findbuf(bufnr)) do
    table.insert(ranges, {
      from = vim.fn.line("w0", winid) - 1,
      to = vim.fn.line("w$", winid),
    })
  end
  return ranges
end

local makePositionFinder = function(range, lines)
  local index, lineStart = 1, 0
  return function(offset)
    while offset > lineStart + #lines[index] do
      lineStart = lineStart + #lines[index] + 1
      index = index + 1
    end
    return range.from + index - 1, offset - lineStart
  end
end

local addRangeBadges = function(params, range)
  local lines =
    vim.api.nvim_buf_get_lines(params.bufnr, range.from, range.to, false)
  local text = table.concat(lines, "\n")
  local findPosition = makePositionFinder(range, lines)
  for _, link in ipairs(internalLinkParsing.findInternalLinks(text)) do
    local lineNumber, column = findPosition(link.index + #link.match)
    local key = string.format("%d:%d", lineNumber, column)
    local isEmbed = text:sub(link.index, link.index) == EMBED_PREFIX
    local target = not isEmbed
      and not params.isBadgedByPosition[key]
      and resolveTarget(
        params.plugin,
        internalLinkParsing.extractLinktext(link.match),
        params.sourcePath
      )
    if target then
      params.isBadgedByPosition[key] = true
      local badge = discourseContextBadge.createDiscourseContextBadge(target)
      vim.api.nvim_buf_set_extmark(
        params.bufnr,
        M.NAMESPACE,
        lineNumber,
        column,
        { virt_text = badge.virtText, virt_text_pos = "inline" }
      )
    end
  end
end

---@param bufnr integer
function M.removeDiscourseContextBadges(bufnr)
  vim.api.nvim_buf_clear_namespace(bufnr, M.NAMESPACE, 0, -1)
end

---@param params { plugin: DiscourseGraphPlugin, bufnr: integer, sourcePath: string }
function M.applyDiscourseContextBadges(params)
  M.removeDiscourseContextBadges(params.bufnr)
  local isBadgedByPosition = {}
  for _, range in ipairs(listVisibleRanges(params.bufnr)) do
    addRangeBadges({
      plugin = params.plugin,
      bufnr = params.bufnr,
      sourcePath = params.sourcePath,
      isBadgedByPosition = isBadgedByPosition,
    }, range)
  end
end

return M
