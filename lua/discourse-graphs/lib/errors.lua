local M = {}

local ERROR_NOTICE_MS = 5000

---@alias DgErrorCode
---| "invalidConfig"
---| "notConfigured"
---| "fileNotFound"
---| "fileExists"
---| "unreadable"
---| "malformedJson"
---| "malformedFrontmatter"
---| "invalidArgument"
---| "network"
---| "unknown"

M.ERROR_CODES = {
  "invalidConfig",
  "notConfigured",
  "fileNotFound",
  "fileExists",
  "unreadable",
  "malformedJson",
  "malformedFrontmatter",
  "invalidArgument",
  "network",
  "unknown",
}

---@class DgError
---@field code DgErrorCode
---@field message string
---@field cause? unknown

local DgError = {}
DgError.__index = DgError
DgError.__tostring = function(err)
  return err.message
end

---@param code DgErrorCode
---@param message string
---@param cause? unknown
---@return DgError
function M.new(code, message, cause)
  if not vim.list_contains(M.ERROR_CODES, code) then
    error(string.format("Unknown error code: %s", tostring(code)), 2)
  end
  return setmetatable(
    { code = code, message = message, cause = cause },
    DgError
  )
end

---@param code DgErrorCode
---@param message string
---@param cause? unknown
function M.raise(code, message, cause)
  error(M.new(code, message, cause), 0)
end

---@param err? unknown
function M.raiseIf(err)
  if err then
    error(err, 0)
  end
end

---@param value unknown
---@return boolean
function M.is(value)
  return getmetatable(value) == DgError
end

---@param err unknown
---@return string
function M.message(err)
  if M.is(err) then
    return err.message
  end
  return tostring(err)
end

---@param err unknown
---@return DgErrorCode
function M.code(err)
  if M.is(err) then
    return err.code
  end
  return "unknown"
end

local toErrorWithTraceback = function(err)
  if M.is(err) then
    return err
  end
  return debug.traceback(tostring(err), 2)
end

---@generic F: function
---@param context string
---@param fn F
---@return F
function M.guard(context, fn)
  return function(...)
    local result = vim.F.pack_len(xpcall(fn, toErrorWithTraceback, ...))
    if result[1] then
      return unpack(result, 2, result.n)
    end

    local err = result[2]
    local notice = require("discourse-graphs.lib.notice").notice
    notice(
      string.format("%s failed: %s", context, M.message(err)),
      ERROR_NOTICE_MS,
      vim.log.levels.ERROR
    )
    return nil
  end
end

---@generic F: function
---@param message string
---@param fn F
---@return F
function M.logged(message, fn)
  return function(...)
    local result = vim.F.pack_len(xpcall(fn, toErrorWithTraceback, ...))
    if result[1] then
      return unpack(result, 2, result.n)
    end
    require("discourse-graphs.lib.console").error(message, result[2])
    return nil
  end
end

return M
