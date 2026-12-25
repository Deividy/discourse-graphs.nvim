local SearchDropdown = require("discourse-graphs.components.SearchDropdown")

local M = {}

M.TITLE = "Display options"
M.TOGGLE_KEY = "<C-d>"
M.SHOW_CANDIDATES_LABEL = "Show candidate nodes"

local PANEL_WIDTH_COLUMNS = 32
local CHECKED_MARK = "[x] "
local UNCHECKED_MARK = "[ ] "

---@param params { getShowCandidates: fun(): boolean, onShowCandidatesChange: fun(showCandidates: boolean), row: integer, right: integer, onClose: fun() }
---@return SearchDropdown
function M.open(params)
  return SearchDropdown.open({
    title = M.TITLE,
    row = params.row,
    right = params.right,
    width = PANEL_WIDTH_COLUMNS,
    toggleKey = M.TOGGLE_KEY,
    buildItems = function()
      local showCandidates = params.getShowCandidates()
      local mark = showCandidates and CHECKED_MARK or UNCHECKED_MARK
      return {
        {
          id = "candidates",
          chunks = { { mark .. M.SHOW_CANDIDATES_LABEL } },
          activate = function()
            params.onShowCandidatesChange(not showCandidates)
          end,
        },
      }
    end,
    onClose = params.onClose,
  })
end

return M
