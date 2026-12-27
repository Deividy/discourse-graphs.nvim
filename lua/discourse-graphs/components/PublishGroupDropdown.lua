local errors = require("discourse-graphs.utils.errors")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local notice = require("discourse-graphs.utils.notice").notice
local publishGroupSelection =
  require("discourse-graphs.utils.publishGroupSelection")
local PublishGroupSuggestModal =
  require("discourse-graphs.components.PublishGroupSuggestModal")

local M = {}

local ERROR_NOTICE_MS = 5000
local LOADING_TEXT = "Loading groups..."

---@type table<string, boolean>
local isPublishingByPath = {}

local toStateKey = function(plugin, file)
  return plugin.workspacePath .. "/" .. file.path
end

local runPublishAction = function(params, action, onPublish)
  local key = toStateKey(params.plugin, params.file)
  if isPublishingByPath[key] then
    return
  end
  isPublishingByPath[key] = true
  action(params, function(err)
    isPublishingByPath[key] = nil
    if err then
      publishGroupSelection.notifyPublishError(err)
      return
    end
    onPublish()
  end)
end

---@param params { plugin: DiscourseGraphPlugin, file: TFile, onPublish: fun() }
function M.open(params)
  local plugin = params.plugin
  local file = params.file
  local frontmatter = frontmatterUtils.getFrontmatter(file)
  if not frontmatter then
    return
  end

  local onChoose = function(item)
    if publishGroupSelection.isPublishToAllItem(item) then
      runPublishAction(
        params,
        publishGroupSelection.publishToAllGroupsWithNotice,
        params.onPublish
      )
      return
    end
    runPublishAction(
      { plugin = plugin, file = file, groupId = item.id },
      publishGroupSelection.publishToSelectedGroupWithNotice,
      params.onPublish
    )
  end

  vim.api.nvim_echo({ { LOADING_TEXT } }, false, {})
  publishGroupSelection.loadMyGroups(plugin, function(err, myGroups)
    if err then
      notice(errors.message(err), ERROR_NOTICE_MS)
      return
    end
    local groupOptions = publishGroupSelection.withPublishedState(
      myGroups,
      publishGroupSelection.getPublishedToGroups(frontmatter)
    )
    if #groupOptions == 0 then
      notice("You are not a member of any groups.", ERROR_NOTICE_MS)
    end
    PublishGroupSuggestModal.open({
      prompt = "Publish to a group",
      items = publishGroupSelection.buildPublishGroupPickerItems({
        groups = groupOptions,
      }),
      onChoose = onChoose,
    })
  end)
end

return M
