local M = {}

local toText = function(value)
  if type(value) == "string" then
    return value
  end
  local meta = getmetatable(value)
  if type(meta) == "table" and meta.__tostring then
    return tostring(value)
  end
  return vim.inspect(value, { newline = " ", indent = "" })
end

local write = function(highlight, ...)
  local texts = {}
  for index = 1, select("#", ...) do
    texts[index] = toText((select(index, ...)))
  end
  local chunks = { { table.concat(texts, " "), highlight } }
  if vim.in_fast_event() then
    vim.schedule(function()
      vim.api.nvim_echo(chunks, true, {})
    end)
    return
  end
  vim.api.nvim_echo(chunks, true, {})
end

---@param ... unknown
function M.log(...)
  write(nil, ...)
end

---@param ... unknown
function M.warn(...)
  write("WarningMsg", ...)
end

---@param ... unknown
function M.error(...)
  write("ErrorMsg", ...)
end

return M
