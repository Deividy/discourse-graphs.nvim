local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local metadataCache = require("discourse-graphs.utils.metadataCache")

local M = {}

M.LOCAL_AUTHOR_NAME = "You"
M.UNRESOLVED_AUTHOR_NAME = "Unknown"

local getFrontmatterAuthorId = function(plugin, file)
  local frontmatter = metadataCache.getFrontmatter(plugin, file) or {}
  return frontmatter.authorId
end

---@param params { plugin: DiscourseGraphPlugin, file: TFile, userNames: table<string, string> }
---@return string
function M.resolveAuthorName(params)
  local authorId = getFrontmatterAuthorId(params.plugin, params.file)
  if authorId == nil or authorId == vim.NIL then
    return M.LOCAL_AUTHOR_NAME
  end
  if type(authorId) ~= "number" then
    return M.UNRESOLVED_AUTHOR_NAME
  end
  local userNames = params.userNames or {}
  return userNames[tostring(authorId)]
    or userNames[authorId]
    or M.UNRESOLVED_AUTHOR_NAME
end

---@param authorName string
---@return boolean
function M.isUnattributedAuthorName(authorName)
  return authorName == M.UNRESOLVED_AUTHOR_NAME
end

---@param params { plugin: DiscourseGraphPlugin, files: TFile[], userNames: table<string, string> }
---@return table<string, string>
function M.buildAuthorNameByPath(params)
  local byPath = {}
  for _, file in ipairs(params.files) do
    byPath[file.path] = M.resolveAuthorName({
      plugin = params.plugin,
      file = file,
      userNames = params.userNames,
    })
  end
  return byPath
end

local hasMissingName = function(plugin, candidates)
  local userNames = plugin.settings.userNames or {}
  for _, candidate in ipairs(candidates) do
    local authorId = getFrontmatterAuthorId(plugin, candidate.file)
    if type(authorId) == "number" and not userNames[tostring(authorId)] then
      return true
    end
  end
  return false
end

---@param params { plugin: DiscourseGraphPlugin, candidates: SearchableNode[]? }
---@param onChange? fun(userNames: table<string, string>)
---@return table<string, string>
function M.useAuthorNames(params, onChange)
  local plugin = params.plugin
  local userNames = plugin.settings.userNames or {}
  local canRefresh = onChange ~= nil
    and params.candidates ~= nil
    and plugin.settings.syncModeEnabled == true
    and hasMissingName(plugin, params.candidates)
  if not canRefresh then
    return userNames
  end

  local supabaseContext = lazyRequire.optional("utils.supabaseContext")
  local importNodes = lazyRequire.optional("utils.importNodes")
  local canFetch = supabaseContext
    and supabaseContext.getLoggedInClient
    and importNodes
    and importNodes.fetchUserNames
  if not canFetch then
    return userNames
  end

  supabaseContext.getLoggedInClient(plugin, function(clientError, client)
    if clientError or not client then
      return
    end
    importNodes.fetchUserNames(plugin, client, function(fetchError)
      if not fetchError then
        onChange(plugin.settings.userNames or {})
      end
    end)
  end)
  return userNames
end

return M
