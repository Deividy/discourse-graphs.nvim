local M = {}

local BADGE_ICON = "⇄"

M.DISCOURSE_CONTEXT_BADGE_CLASS = "DgDiscourseContextBadge"

---@class DiscourseContextBadgeProps
---@field file TFile
---@field nodeType DiscourseNode
---@field relationCount integer

---@class DiscourseContextBadge
---@field path string
---@field label string
---@field virtText string[][]

---@param props { nodeType: DiscourseNode, relationCount: integer }
---@return string
function M.badgeTooltip(props)
  local relations = props.relationCount == 1 and "relation" or "relations"
  return string.format(
    "%s: %d %s — open discourse context",
    props.nodeType.name,
    props.relationCount,
    relations
  )
end

---@param props DiscourseContextBadgeProps
---@return DiscourseContextBadge
function M.createDiscourseContextBadge(props)
  vim.api.nvim_set_hl(
    0,
    M.DISCOURSE_CONTEXT_BADGE_CLASS,
    { link = "Comment", default = true }
  )
  return {
    path = props.file.path,
    label = M.badgeTooltip(props),
    virtText = {
      {
        string.format(" %s %d", BADGE_ICON, props.relationCount),
        M.DISCOURSE_CONTEXT_BADGE_CLASS,
      },
    },
  }
end

return M
