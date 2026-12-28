local errors = require("discourse-graphs.lib.errors")

local M = {}

---@generic T
---@param fn fun(): T
---@param callback fun(err?: DgError, result?: T)
function M.run(fn, callback)
  local thread = coroutine.create(fn)
  local step
  step = function(...)
    local resumed = vim.F.pack_len(coroutine.resume(thread, ...))
    if not resumed[1] then
      local err = resumed[2]
      callback(errors.is(err) and err or errors.new("unknown", tostring(err)))
      return
    end
    if coroutine.status(thread) == "dead" then
      callback(nil, resumed[2])
      return
    end
    local isResumed = false
    local resume = function(...)
      if not isResumed then
        isResumed = true
        step(...)
      end
    end
    local isStarted, startError = pcall(resumed[2], resume)
    if not isStarted then
      if isResumed then
        error(startError, 0)
      end
      resume(startError)
    end
  end
  step()
end

---@param fn function
---@param ... unknown
---@return DgError?
---@return unknown
function M.call(fn, ...)
  local args = vim.F.pack_len(...)
  return coroutine.yield(function(callback)
    args[args.n + 1] = callback
    fn(unpack(args, 1, args.n + 1))
  end)
end

---@param fn function
---@param ... unknown
---@return unknown
function M.await(fn, ...)
  local err, result = M.call(fn, ...)
  if err then
    error(err, 0)
  end
  return result
end

---@generic T
---@param body fun(): T
---@return DgError?
---@return T?
function M.catch(body)
  return coroutine.yield(function(callback)
    M.run(body, callback)
  end)
end

return M
