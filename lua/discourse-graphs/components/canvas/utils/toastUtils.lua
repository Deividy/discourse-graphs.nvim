local notice = require("discourse-graphs.utils.notice").notice

local M = {}

local TOAST_DURATION_MS = 4000
local LEVELS = {
  error = vim.log.levels.ERROR,
  warning = vim.log.levels.WARN,
}

---@param params { severity: "success"|"info"|"warning"|"error", title: string, description?: string }
function M.showToast(params)
  local message = params.title
  if params.description then
    message = string.format("%s: %s", params.title, params.description)
  end
  notice(message, TOAST_DURATION_MS, LEVELS[params.severity])
end

return M
