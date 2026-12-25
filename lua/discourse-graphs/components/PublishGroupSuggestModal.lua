local picker = require("discourse-graphs.components.picker")

local M = {}

local PLACEHOLDER = "Choose a group to share with"
local PUBLISHED_MARK = "✓ "
local UNPUBLISHED_MARK = "  "

---@param item PublishGroupSuggestItem
---@return string
function M.getItemText(item)
  if item.isPublishToAll or item.isPublishToWeb then
    return item.name
  end
  return item.isPublished and string.format("%s (shared)", item.name)
    or item.name
end

---@param item PublishGroupSuggestItem
---@return string
function M.renderSuggestion(item)
  if item.isPublishToAll then
    return item.name
  end
  return (item.isPublished and PUBLISHED_MARK or UNPUBLISHED_MARK) .. item.name
end

---@param params { items: PublishGroupSuggestItem[], onChoose: fun(item: PublishGroupSuggestItem), prompt?: string }
function M.open(params)
  picker.select(params.items, {
    prompt = params.prompt or PLACEHOLDER,
    formatItem = M.renderSuggestion,
  }, function(item)
    if not item then
      return
    end
    if item.isPublished and not item.isPublishToWeb then
      return
    end
    params.onChoose(item)
  end)
end

return M
