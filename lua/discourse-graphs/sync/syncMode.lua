local errors = require("discourse-graphs.lib.errors")
local fileChangeSync = require("discourse-graphs.sync.fileChangeSync")
local notice = require("discourse-graphs.lib.notice").notice
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local sync = require("discourse-graphs.sync.syncDgNodesToSupabase")

local M = {}

local ERROR_NOTICE_MS = 5000

---@param plugin DiscourseGraphPlugin
function M.initialize(plugin)
  if plugin.settings.syncModeEnabled ~= true then
    return
  end
  sync.initializeSupabaseSync(plugin, function(err)
    if err then
      notice(
        string.format("Initial sync failed: %s", errors.message(err)),
        ERROR_NOTICE_MS,
        vim.log.levels.ERROR
      )
    end
  end)
  fileChangeSync.initialize(plugin)
end

---@param plugin DiscourseGraphPlugin
function M.unload(plugin)
  fileChangeSync.unload(plugin)
  sync.unload(plugin)
  supabaseContext.unload(plugin.workspacePath)
end

return M
