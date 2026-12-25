local helpers = dofile("tests/helpers.lua")

local M = {}

local FILETYPE = "discourse-node-form"
local MAX_OPTIONS = 20
local WAIT_TIMEOUT_MS = 2000
local WAIT_INTERVAL_MS = 5

---@return integer?
function M.findWindow()
  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    local bufnr = vim.api.nvim_win_get_buf(winid)
    if vim.bo[bufnr].filetype == FILETYPE then
      return winid
    end
  end
  return nil
end

local getBuffer = function()
  local winid = assert(M.findWindow(), "No form is open")
  return vim.api.nvim_win_get_buf(winid)
end

local toText = function(chunks)
  local parts = vim.tbl_map(function(chunk)
    return chunk[1]
  end, chunks)
  return vim.trim(table.concat(parts))
end

---@return { heading: string, content: string, placeholder?: string, rows: string[], footer: string }
function M.read()
  local bufnr = getBuffer()
  local config = vim.api.nvim_win_get_config(M.findWindow())
  local form = {
    heading = vim.trim(config.title[1][1]),
    content = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)),
    rows = {},
    footer = vim.trim(config.footer[1][1]),
  }
  local marks =
    vim.api.nvim_buf_get_extmarks(bufnr, -1, 0, -1, { details = true })
  for _, mark in ipairs(marks) do
    local details = mark[4]
    if details.virt_text then
      form.placeholder = toText(details.virt_text)
    end
    for _, chunks in ipairs(details.virt_lines or {}) do
      table.insert(form.rows, toText(chunks))
    end
  end
  return form
end

---@param text string
---@return boolean
function M.hasRow(text)
  return vim.list_contains(M.read().rows, text)
end

---@param text string
---@return boolean
function M.waitForRow(text)
  return vim.wait(WAIT_TIMEOUT_MS, function()
    return M.hasRow(text)
  end, WAIT_INTERVAL_MS)
end

---@param text string
function M.write(text)
  local bufnr = getBuffer()
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { text })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = bufnr })
end

---@param keys string
function M.press(keys)
  for key in keys:gmatch("<[^>]+>") do
    helpers.press(key)
  end
end

---@param name string
---@return boolean
function M.isTypeSelected(name)
  for _, row in ipairs(M.read().rows) do
    if row:find("● " .. name, 1, true) then
      return true
    end
  end
  return false
end

---@param name string
function M.selectType(name)
  for _ = 1, MAX_OPTIONS do
    if M.isTypeSelected(name) then
      return
    end
    M.press("<Tab>")
  end
  error(string.format("No type is called %s", name))
end

return M
