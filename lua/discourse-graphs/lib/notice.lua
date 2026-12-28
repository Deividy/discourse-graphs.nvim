local M = {}

local NOTICE_TITLE = "Discourse Graphs"
local DEFAULT_NOTICE_MS = 4000

local isInAutocommand = function()
  local isExpanded, match = pcall(vim.fn.expand, "<amatch>")
  return isExpanded and match ~= ""
end

---@param message string
---@param timeout? number
---@param level? integer
function M.notice(message, timeout, level)
  local show = function()
    vim.notify(
      message,
      level or vim.log.levels.INFO,
      { title = NOTICE_TITLE, timeout = timeout or DEFAULT_NOTICE_MS }
    )
  end

  local isError = level == vim.log.levels.ERROR
  if vim.in_fast_event() or (isError and isInAutocommand()) then
    vim.schedule(show)
    return
  end
  show()
end

return M
