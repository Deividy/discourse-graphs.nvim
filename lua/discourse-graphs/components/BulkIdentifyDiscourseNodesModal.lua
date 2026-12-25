local console = require("discourse-graphs.utils.console")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local jsString = require("discourse-graphs.utils.jsString")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local scratchView = require("discourse-graphs.components.scratchView")
local typeUtils = require("discourse-graphs.utils.typeUtils")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local ERROR_NOTICE_MS = 5000
local ROOT_DIRECTORY = "(Root)"
local VIEW_NAME = "Discourse graph: bulk identify"
local FILETYPE = "discourse-graph-bulk-identify"
local HIGHLIGHTS = scratchView.HIGHLIGHTS
local SELECTED_MARK = "[x]"
local PARTIAL_MARK = "[-]"
local UNSELECTED_MARK = "[ ]"

---@class BulkIdentifyState
---@field plugin DiscourseGraphPlugin
---@field step "patterns" | "review" | "identifying"
---@field patterns BulkImportPattern[]
---@field candidates BulkImportCandidate[]
---@field isScanning boolean
---@field progress { current: integer, total: integer }
---@field view ScratchView

---@class BulkIdentifyResult
---@field successCount integer
---@field failureCount integer

---@param file TFile
---@return string
function M.getDirectoryPath(file)
  local parentPath = file.path:match("^(.*)/[^/]*$")
  if parentPath and parentPath ~= "" then
    return "/" .. parentPath
  end
  return ROOT_DIRECTORY
end

---@param plugin DiscourseGraphPlugin
---@return BulkImportPattern[]
function M.getInitialPatterns(plugin)
  return vim.tbl_map(function(nodeType)
    return {
      nodeTypeId = nodeType.id,
      alternativePattern = nodeType.format,
      enabled = false,
    }
  end, plugin.settings.nodeTypes)
end

local isWritten = function(result)
  return result.outcome == "written" or result.outcome == "unchanged"
end

local prependNodeTypeId = function(candidate)
  return workspace.process(candidate.file, function(data)
    return string.format(
      "---\nnodeTypeId: %s\n---\n\n%s",
      candidate.matchedNodeType.id,
      data
    )
  end)
end

local identifyCandidate = function(candidate)
  local result = frontmatterUtils.processFrontMatter(
    candidate.file,
    function(fm)
      fm.nodeTypeId = candidate.matchedNodeType.id
    end
  )
  if isWritten(result) then
    return true
  end
  local path = candidate.file.path
  console.error(
    string.format("Error processing file %s:", path),
    result.error or result.outcome
  )

  local fallback = prependNodeTypeId(candidate)
  if isWritten(fallback) then
    notice(
      string.format(
        "Problem processing %s's frontmatter. Preserved original content.",
        candidate.file.basename
      )
    )
    return true
  end

  console.error(
    string.format("Failed fallback for %s:", path),
    fallback.error or fallback.outcome
  )
  notice(
    string.format("Failed to process %s. Skipping...", candidate.file.basename)
  )
  return false
end

---@param candidates BulkImportCandidate[]
---@param onProgress? fun(current: integer, total: integer)
---@return BulkIdentifyResult
function M.handleBulkIdentify(candidates, onProgress)
  local selectedCandidates = vim.tbl_filter(function(candidate)
    return candidate.selected
  end, candidates)

  local successCount = 0
  for index, candidate in ipairs(selectedCandidates) do
    if identifyCandidate(candidate) then
      successCount = successCount + 1
    end
    if onProgress then
      onProgress(index, #selectedCandidates)
    end
  end

  local failureCount = #selectedCandidates - successCount
  if failureCount > 0 then
    notice(
      string.format(
        "Identification completed with some issues:\n"
          .. "%d files processed successfully\n%d files skipped",
        successCount,
        failureCount
      ),
      ERROR_NOTICE_MS
    )
  else
    notice(
      string.format(
        "Successfully identified %d files as discourse nodes",
        successCount
      )
    )
  end

  return { successCount = successCount, failureCount = failureCount }
end

---@param plugin DiscourseGraphPlugin
---@param patterns BulkImportPattern[]
---@return BulkImportCandidate[]?
function M.handleScanWorkspace(plugin, patterns)
  local enabledPatterns = vim.tbl_filter(function(pattern)
    return pattern.enabled and jsString.trim(pattern.alternativePattern) ~= ""
  end, patterns)

  local ok, foundCandidates = pcall(function()
    local QueryEngine = require("discourse-graphs.services.QueryEngine")
    local queryEngine = QueryEngine.new(plugin)
    return queryEngine:scanForBulkImportCandidates(
      enabledPatterns,
      plugin.settings.nodeTypes
    )
  end)
  if not ok then
    console.warn("Error scanning workspace:", foundCandidates)
    notice("Error scanning workspace for candidates")
    return nil
  end
  return foundCandidates
end

local addButton = function(rows, label, action, isDisabled)
  table.insert(rows, {
    text = string.format("[%s]", label),
    highlight = isDisabled and HIGHLIGHTS.muted or HIGHLIGHTS.accent,
    data = not isDisabled and { action = action } or nil,
  })
end

local addBlank = function(rows)
  table.insert(rows, { text = "" })
end

local setAll = function(list, field, value)
  for _, item in ipairs(list) do
    item[field] = value
  end
end

local hasEnabledPattern = function(patterns)
  for _, pattern in ipairs(patterns) do
    if pattern.enabled then
      return true
    end
  end
  return false
end

local countSelected = function(candidates)
  local count = 0
  for _, candidate in ipairs(candidates) do
    if candidate.selected then
      count = count + 1
    end
  end
  return count
end

local renderInPlace = function(state)
  state.view.render()
  vim.cmd.redraw()
end

local scan = function(state)
  state.isScanning = true
  renderInPlace(state)
  local candidates = M.handleScanWorkspace(state.plugin, state.patterns)
  state.isScanning = false
  if candidates then
    state.candidates = candidates
    state.step = "review"
  end
end

local makePlaceholder = function(nodeType)
  return string.format(
    'e.g., for "%s" you might use "C - {content}"',
    nodeType and nodeType.format or ""
  )
end

local editPattern = function(state, pattern, nodeType)
  picker.input({
    prompt = string.format("%s: ", makePlaceholder(nodeType)),
    default = pattern.alternativePattern,
  }, function(text)
    if text then
      pattern.alternativePattern = text
      state.view.render()
    end
  end)
end

local addPatternRows = function(state, rows, pattern)
  local nodeType = typeUtils.getNodeTypeById(state.plugin, pattern.nodeTypeId)
  table.insert(rows, {
    text = string.format(
      "%s %s",
      pattern.enabled and SELECTED_MARK or UNSELECTED_MARK,
      nodeType and nodeType.name or ""
    ),
    data = {
      action = function()
        pattern.enabled = not pattern.enabled
      end,
    },
  })
  if not pattern.enabled then
    return
  end
  local isEmpty = pattern.alternativePattern == ""
  table.insert(rows, {
    text = "    "
      .. (isEmpty and makePlaceholder(nodeType) or pattern.alternativePattern),
    highlight = isEmpty and HIGHLIGHTS.muted or nil,
    data = {
      action = function()
        editPattern(state, pattern, nodeType)
      end,
    },
  })
end

local renderPatternsStep = function(state)
  local rows = {
    {
      text = "Configure Identification Patterns",
      highlight = HIGHLIGHTS.title,
    },
  }
  scratchView.addText(
    rows,
    "Files with title matching these patterns will be identified as "
      .. "discourse nodes.",
    { highlight = HIGHLIGHTS.muted }
  )
  addBlank(rows)
  addButton(rows, "Enable All", function()
    setAll(state.patterns, "enabled", true)
  end)
  addButton(rows, "Disable All", function()
    setAll(state.patterns, "enabled", false)
  end)
  addBlank(rows)
  scratchView.addText(
    rows,
    "💡 Use {content} as placeholder for the main content in your "
      .. "alternative patterns."
  )
  addBlank(rows)
  for _, pattern in ipairs(state.patterns) do
    addPatternRows(state, rows, pattern)
  end
  addBlank(rows)
  addButton(rows, "Cancel", function()
    state.view.close()
  end)
  addButton(
    rows,
    state.isScanning and "Scanning..." or "Scan Workspace",
    function()
      scan(state)
    end,
    state.isScanning or not hasEnabledPattern(state.patterns)
  )
  return rows
end

local groupByDirectory = function(candidates)
  local groups = {}
  local groupByPath = {}
  for _, candidate in ipairs(candidates) do
    local path = M.getDirectoryPath(candidate.file)
    if not groupByPath[path] then
      groupByPath[path] = { path = path, candidates = {} }
      table.insert(groups, groupByPath[path])
    end
    table.insert(groupByPath[path].candidates, candidate)
  end
  return groups
end

local addFolderRows = function(rows, group)
  local selectedCount = countSelected(group.candidates)
  local areAllSelected = selectedCount == #group.candidates
  local mark = selectedCount > 0 and PARTIAL_MARK or UNSELECTED_MARK
  table.insert(rows, {
    text = string.format(
      "%s 📂 %s",
      areAllSelected and SELECTED_MARK or mark,
      group.path
    ),
    highlight = HIGHLIGHTS.heading,
    data = {
      action = function()
        setAll(group.candidates, "selected", not areAllSelected)
      end,
    },
  })
  for _, candidate in ipairs(group.candidates) do
    table.insert(rows, {
      text = string.format(
        "    %s %s",
        candidate.selected and SELECTED_MARK or UNSELECTED_MARK,
        candidate.file.basename
      ),
      data = {
        action = function()
          candidate.selected = not candidate.selected
        end,
      },
    })
  end
end

local identify = function(state)
  state.step = "identifying"
  state.progress = { current = 0, total = countSelected(state.candidates) }
  renderInPlace(state)
  M.handleBulkIdentify(state.candidates, function(current, total)
    state.progress = { current = current, total = total }
    renderInPlace(state)
  end)
  state.view.close()
end

local renderReviewStep = function(state)
  local rows = {
    { text = "Review candidates", highlight = HIGHLIGHTS.title },
  }
  scratchView.addText(
    rows,
    string.format(
      "%d potential matches found. Review and select which files to "
        .. "identify as discourse nodes.",
      #state.candidates
    ),
    { highlight = HIGHLIGHTS.muted }
  )
  addBlank(rows)
  addButton(rows, "Select All", function()
    setAll(state.candidates, "selected", true)
  end)
  addButton(rows, "Deselect All", function()
    setAll(state.candidates, "selected", false)
  end)
  addBlank(rows)
  for _, group in ipairs(groupByDirectory(state.candidates)) do
    addFolderRows(rows, group)
  end
  addBlank(rows)
  addButton(rows, "Back", function()
    state.step = "patterns"
  end)
  local selectedCount = countSelected(state.candidates)
  addButton(
    rows,
    string.format("Identify selected as discourse nodes (%d)", selectedCount),
    function()
      identify(state)
    end,
    selectedCount == 0
  )
  return rows
end

local renderIdentifyingStep = function(state)
  return {
    {
      text = "Identifying files as discourse nodes",
      highlight = HIGHLIGHTS.title,
    },
    {
      text = string.format(
        "%d of %d files processed",
        state.progress.current,
        state.progress.total
      ),
      highlight = HIGHLIGHTS.muted,
    },
  }
end

local STEP_RENDERERS = {
  patterns = renderPatternsStep,
  review = renderReviewStep,
  identifying = renderIdentifyingStep,
}

---@param plugin DiscourseGraphPlugin
function M.open(plugin)
  local state = {
    plugin = plugin,
    step = "patterns",
    patterns = M.getInitialPatterns(plugin),
    candidates = {},
    isScanning = false,
    progress = { current = 0, total = 0 },
  }
  local runAction = function(row)
    if not row or not row.data then
      return
    end
    row.data.action()
    state.view.render()
  end
  local close = function()
    state.view.close()
  end
  state.view = scratchView.open({
    name = VIEW_NAME,
    filetype = FILETYPE,
    render = function()
      return STEP_RENDERERS[state.step](state)
    end,
    mappings = {
      ["<CR>"] = { callback = runAction, desc = "Run the row's action" },
      ["<Space>"] = { callback = runAction, desc = "Run the row's action" },
      ["<Esc>"] = { callback = close, desc = "Close" },
      q = { callback = close, desc = "Close" },
    },
  })
end

return M
