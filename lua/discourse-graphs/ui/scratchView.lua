local errors = require("discourse-graphs.lib.errors")
local setLines = require("discourse-graphs.ui.setLines").setLines
local workspace = require("discourse-graphs.host.workspace")

local M = {}

M.TEXT_WIDTH = 78
M.SWATCH = "●"
M.HIGHLIGHTS = {
  title = "Title",
  heading = "Statement",
  muted = "Comment",
  error = "DiagnosticError",
  warning = "DiagnosticWarn",
  accent = "Special",
}

local NAMESPACE = vim.api.nvim_create_namespace("DiscourseGraphsScratchView")
local AUGROUP_PREFIX = "DiscourseGraphsScratchView"
local LABEL_WIDTH = 20
local SWATCH_HIGHLIGHT_PREFIX = "DiscourseGraphsSwatch"
local WINDOW_OPTIONS = {
  number = false,
  relativenumber = false,
  wrap = false,
  cursorline = true,
  signcolumn = "no",
  list = false,
  spell = false,
}

---@class ScratchMark
---@field first integer
---@field last integer
---@field highlight string

---@class ScratchRow
---@field text string
---@field highlight? string
---@field marks? ScratchMark[]
---@field data? table

---@class ScratchMapping
---@field callback fun(row: ScratchRow?)
---@field desc string

---@class ScratchViewOptions
---@field name string
---@field filetype string
---@field render fun(): ScratchRow[]
---@field mappings table<string, ScratchMapping>
---@field onWrite? fun()
---@field onClose? fun()

---@class ScratchView
---@field bufnr integer
---@field rows ScratchRow[]
---@field render fun()
---@field getRow fun(): ScratchRow?
---@field close fun()

---@param text string
---@param indent? integer
---@return string[]
function M.wrap(text, indent)
  local prefix = string.rep(" ", indent or 0)
  local lines, line = {}, prefix
  for word in text:gmatch("%S+") do
    local isFull = #line > #prefix and #line + #word + 1 > M.TEXT_WIDTH
    if isFull then
      table.insert(lines, line)
      line = prefix
    end
    line = line == prefix and (prefix .. word) or (line .. " " .. word)
  end
  if line ~= prefix then
    table.insert(lines, line)
  end
  return lines
end

---@param rows ScratchRow[]
---@param text string
---@param options? { indent?: integer, highlight?: string, data?: table }
function M.addText(rows, text, options)
  options = options or {}
  for _, line in ipairs(M.wrap(text, options.indent)) do
    table.insert(rows, {
      text = line,
      highlight = options.highlight,
      data = options.data,
    })
  end
end

---@param text string
---@param width integer
---@return string
function M.pad(text, width)
  local missing = width - vim.fn.strdisplaywidth(text)
  return text .. string.rep(" ", math.max(missing, 1))
end

---@param params { label: string, value: string, indent?: integer }
---@return string
function M.formatField(params)
  local indent = string.rep(" ", params.indent or 0)
  return indent .. M.pad(params.label, LABEL_WIDTH) .. params.value
end

---@param color string
---@return string
function M.getSwatchHighlight(color)
  local hex = color:match("^#(%x%x%x%x%x%x)$")
  if not hex then
    return M.HIGHLIGHTS.muted
  end
  local name = SWATCH_HIGHLIGHT_PREFIX .. hex:lower()
  vim.api.nvim_set_hl(0, name, { fg = color })
  return name
end

---@param text string
---@param color string
---@return ScratchMark[]
function M.markSwatch(text, color)
  local first, last = text:find(M.SWATCH, 1, true)
  return {
    {
      first = first - 1,
      last = last,
      highlight = M.getSwatchHighlight(color),
    },
  }
end

local wipeBufferNamed = function(name)
  local bufnr = vim.fn.bufnr(string.format("^%s$", vim.fn.escape(name, "[]*?")))
  if bufnr ~= -1 then
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end
end

local addMark = function(bufnr, line, mark)
  vim.api.nvim_buf_set_extmark(bufnr, NAMESPACE, line, mark.first, {
    end_col = mark.last,
    hl_group = mark.highlight,
  })
end

local setRows = function(bufnr, rows)
  local lines = vim.tbl_map(function(row)
    return row.text
  end, rows)
  setLines(bufnr, lines)
  vim.bo[bufnr].modified = false

  vim.api.nvim_buf_clear_namespace(bufnr, NAMESPACE, 0, -1)
  for index, row in ipairs(rows) do
    if row.highlight then
      addMark(
        bufnr,
        index - 1,
        { first = 0, last = #row.text, highlight = row.highlight }
      )
    end
    for _, mark in ipairs(row.marks or {}) do
      addMark(bufnr, index - 1, mark)
    end
  end
end

local closeWindows = function(bufnr)
  for _, winid in ipairs(vim.fn.win_findbuf(bufnr)) do
    if #vim.api.nvim_list_wins() > 1 then
      vim.api.nvim_win_close(winid, true)
    end
  end
end

local openBuffer = function(options)
  local source = workspace.getViewSource(vim.api.nvim_get_current_buf())
  wipeBufferNamed(options.name)
  vim.cmd.tabnew()
  local bufnr = vim.api.nvim_get_current_buf()
  workspace.setViewSource(bufnr, source)
  vim.api.nvim_buf_set_name(bufnr, options.name)
  vim.bo[bufnr].buftype = options.onWrite and "acwrite" or "nofile"
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].filetype = options.filetype
  for name, value in pairs(WINDOW_OPTIONS) do
    vim.wo[0][0][name] = value
  end
  return bufnr
end

local setMappings = function(view, mappings)
  for keys, mapping in pairs(mappings) do
    vim.keymap.set(
      "n",
      keys,
      errors.guard(mapping.desc, function()
        mapping.callback(view.getRow())
      end),
      { buffer = view.bufnr, nowait = true, desc = mapping.desc }
    )
  end
end

local watchBuffer = function(bufnr, options)
  local augroup = vim.api.nvim_create_augroup(
    string.format("%s%d", AUGROUP_PREFIX, bufnr),
    { clear = true }
  )
  if options.onWrite then
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      group = augroup,
      buffer = bufnr,
      callback = errors.guard(options.name, options.onWrite),
    })
  end
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = augroup,
    buffer = bufnr,
    callback = errors.guard(options.name, function()
      vim.api.nvim_del_augroup_by_id(augroup)
      if options.onClose then
        options.onClose()
      end
    end),
  })
end

local closeBuffer = function(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  vim.bo[bufnr].modified = false
  closeWindows(bufnr)
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end
end

---@param options ScratchViewOptions
---@return ScratchView
function M.open(options)
  local bufnr = openBuffer(options)
  local view = { bufnr = bufnr, rows = {} }

  view.render = function()
    if not vim.api.nvim_buf_is_valid(bufnr) then
      return
    end
    view.rows = options.render()
    setRows(bufnr, view.rows)
  end

  view.getRow = function()
    local line = vim.api.nvim_win_get_cursor(0)[1]
    return view.rows[line]
  end

  view.close = function()
    closeBuffer(bufnr)
  end

  setMappings(view, options.mappings)
  watchBuffer(bufnr, options)
  view.render()
  return view
end

return M
