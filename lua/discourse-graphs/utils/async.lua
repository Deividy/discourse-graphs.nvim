local http = require("discourse-graphs.utils.http")

local M = {}

M.run = http.run

---@param fn function
---@param ... unknown
---@return DgError?
---@return unknown
function M.call(fn, ...)
  local args = vim.F.pack_len(...)
  return http.try(function(callback)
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
  return http.try(function(callback)
    http.run(body, callback)
  end)
end

return M
