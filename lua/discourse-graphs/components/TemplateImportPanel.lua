local jsString = require("discourse-graphs.utils.jsString")
local scratchView = require("discourse-graphs.components.scratchView")

local M = {}

local BUFFER_NAME = "discourse-graphs://import-template"
local FILETYPE = "discourse-graphs-settings"
local HINT = "<CR> select a template, or import it  "
  .. "q back to node type settings"
local SELECTED_MARK = "(x)"
local UNSELECTED_MARK = "( )"

---@class TemplateImportPanelParams
---@field nodeTypeName string
---@field templateFolderPath string
---@field formatRelativeTime fun(timestamp?: integer): string
---@field onImport fun(candidate: TemplateImportCandidate)

---@class TemplateImportPanel
---@field setCandidates fun(candidates: TemplateImportCandidate[])
---@field setError fun(message: string)
---@field close fun()

local addCandidate = function(rows, params, state, candidate)
  local isSelected = candidate == state.selectedCandidate
  local data = {
    activate = function()
      state.selectedCandidate = candidate
      state.view.render()
    end,
  }
  table.insert(rows, {
    text = string.format(
      "  %s %s.md",
      isSelected and SELECTED_MARK or UNSELECTED_MARK,
      candidate.templateName
    ),
    highlight = isSelected and scratchView.HIGHLIGHTS.accent or nil,
    data = data,
  })
  if candidate.authorName and candidate.authorName ~= "" then
    table.insert(rows, {
      text = "      " .. candidate.authorName,
      highlight = scratchView.HIGHLIGHTS.muted,
      data = data,
    })
  end
  table.insert(rows, {
    text = string.format(
      "      %s - %s",
      candidate.spaceName,
      params.formatRelativeTime(candidate.lastModified)
    ),
    highlight = scratchView.HIGHLIGHTS.muted,
    data = data,
  })
end

local addList = function(rows, params, state)
  if state.isLoading then
    table.insert(rows, {
      text = "  Loading shared templates...",
      highlight = scratchView.HIGHLIGHTS.muted,
    })
    return
  end
  if state.error then
    scratchView.addText(
      rows,
      state.error,
      { indent = 2, highlight = scratchView.HIGHLIGHTS.error }
    )
    return
  end
  if #state.candidates == 0 then
    scratchView.addText(
      rows,
      string.format(
        "No new shared templates available for node type %s. "
          .. "Already imported templates are hidden here.",
        params.nodeTypeName
      ),
      { indent = 2, highlight = scratchView.HIGHLIGHTS.muted }
    )
    return
  end
  for _, candidate in ipairs(state.candidates) do
    addCandidate(rows, params, state, candidate)
  end
end

local addPreview = function(rows, state)
  local candidate = state.selectedCandidate
  if not candidate then
    table.insert(rows, {
      text = "Select a shared template to preview its content.",
      highlight = scratchView.HIGHLIGHTS.muted,
    })
    return
  end
  table.insert(rows, {
    text = string.format("%s.md", candidate.templateName),
    highlight = scratchView.HIGHLIGHTS.heading,
  })
  local content = jsString.trim(candidate.templateContent)
  if content == "" then
    content = "This template is empty."
  end
  for _, line in ipairs(vim.split(content, "\r?\n")) do
    table.insert(rows, { text = line })
  end
end

local getRows = function(params, state)
  local rows = {
    {
      text = "Import template from groups",
      highlight = scratchView.HIGHLIGHTS.title,
    },
  }
  scratchView.addText(
    rows,
    string.format(
      "%s templates shared by members of your Discourse Graphs groups.",
      params.nodeTypeName
    ),
    { highlight = scratchView.HIGHLIGHTS.muted }
  )
  table.insert(rows, { text = "" })
  addList(rows, params, state)
  table.insert(rows, { text = "" })
  addPreview(rows, state)
  table.insert(rows, { text = "" })
  scratchView.addText(
    rows,
    string.format(
      "Imports a copy to %s and auto-renames on conflict.",
      params.templateFolderPath
    ),
    { highlight = scratchView.HIGHLIGHTS.muted }
  )
  table.insert(rows, {
    text = "<Import & use>",
    highlight = state.selectedCandidate and scratchView.HIGHLIGHTS.accent
      or scratchView.HIGHLIGHTS.muted,
    data = {
      activate = function()
        if state.selectedCandidate then
          params.onImport(state.selectedCandidate)
        end
      end,
    },
  })
  table.insert(rows, { text = "" })
  table.insert(rows, { text = HINT, highlight = scratchView.HIGHLIGHTS.muted })
  return rows
end

---@param params TemplateImportPanelParams
---@return TemplateImportPanel
function M.open(params)
  local state = { candidates = {}, isLoading = true }
  state.view = scratchView.open({
    name = BUFFER_NAME,
    filetype = FILETYPE,
    render = function()
      return getRows(params, state)
    end,
    mappings = {
      ["<CR>"] = {
        desc = "Select or import template",
        callback = function(row)
          if row and row.data then
            row.data.activate()
          end
        end,
      },
      q = {
        desc = "Back to node type settings",
        callback = function()
          state.view.close()
        end,
      },
    },
  })
  return {
    setCandidates = function(candidates)
      state.isLoading = false
      state.candidates = candidates
      state.selectedCandidate = candidates[1]
      state.view.render()
    end,
    setError = function(message)
      state.isLoading = false
      state.error = message
      state.view.render()
    end,
    close = state.view.close,
  }
end

return M
