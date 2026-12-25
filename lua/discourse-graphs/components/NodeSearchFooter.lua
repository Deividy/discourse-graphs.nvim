local M = {}

local ENABLED_GROUP = "FloatFooter"
local DISABLED_GROUP = "DgSearchMuted"
local SEPARATOR = "  "

---@class NodeSearchFooterProps
---@field canAct boolean
---@field canInsertLink boolean
---@field isActiveResultLinkable boolean
---@field isPreviewOpen boolean
---@field isPreviewToggleVisible boolean

local listActions = function(props)
  local actions = {}
  if props.canInsertLink then
    table.insert(actions, {
      text = "<C-l> insert link at cursor",
      isDisabled = not props.canAct or not props.isActiveResultLinkable,
    })
  end
  vim.list_extend(actions, {
    { text = "<CR> open", isDisabled = not props.canAct },
    { text = "<C-t> tab", isDisabled = not props.canAct },
    { text = "<C-s> split", isDisabled = not props.canAct },
  })
  if props.isPreviewToggleVisible and props.isPreviewOpen then
    table.insert(actions, { text = "<Left> close preview" })
  elseif props.isPreviewToggleVisible then
    table.insert(actions, {
      text = "<Right> preview",
      isDisabled = not props.canAct,
    })
  end
  table.insert(actions, { text = "<Esc> close" })
  return actions
end

---@param props NodeSearchFooterProps
---@return [string, string][]
function M.formatFooter(props)
  local chunks = { { " ", ENABLED_GROUP } }
  for index, action in ipairs(listActions(props)) do
    if index > 1 then
      table.insert(chunks, { SEPARATOR, ENABLED_GROUP })
    end
    table.insert(chunks, {
      action.text,
      action.isDisabled and DISABLED_GROUP or ENABLED_GROUP,
    })
  end
  table.insert(chunks, { " ", ENABLED_GROUP })
  return chunks
end

return M
