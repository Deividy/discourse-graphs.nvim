local errors = require("discourse-graphs.utils.errors")
local notice = require("discourse-graphs.utils.notice").notice
local SchemaConflictResolutionStep =
  require("discourse-graphs.components.SchemaConflictResolutionStep")
local SchemaSelectionPanel =
  require("discourse-graphs.components.SchemaSelectionPanel")
local scratchView = require("discourse-graphs.components.scratchView")
local specImport = require("discourse-graphs.utils.specImport")
local useSchemaMergePlan =
  require("discourse-graphs.components.useSchemaMergePlan")
local useSchemaSelection =
  require("discourse-graphs.components.useSchemaSelection")

local M = {}

local BUFFER_NAME = "discourse-graphs://import-schema"
local INTRODUCTION_BUFFER_NAME = "discourse-graphs://import-schema-file"
local FILETYPE = "discourse-graphs-schema"
local CHOOSE_FILE_LABEL = "Choose schema file"
local INTRODUCTION = "Pick a dg-schema-*.json file from your computer to "
  .. "preview and choose exactly what to import."
local DEPENDENCY_RULES =
  "Same dependency rules as export apply here during selection."
local LOAD_ERROR_NOTICE_MS = 6000
local INCOMPATIBLE_NOTICE_MS = 8000
local IMPORT_COMPLETE_NOTICE_MS = 7000
local IMPORT_WARNING_NOTICE_MS = 6000
local INCOMPATIBLE_ERROR_CODE = "invalidArgument"

local SELECTED_IDS_BY_CATEGORY = {
  nodeType = "selectedNodeTypeIds",
  relationType = "selectedRelationTypeIds",
  template = "selectedTemplateNames",
}

local PREVIEW_STAT_ROWS = {
  { key = "nodeTypes", label = "Node types" },
  { key = "relationTypes", label = "Relation types" },
  { key = "discourseRelations", label = "Relation triples" },
  { key = "templates", label = "Templates" },
}

---@param params { conflicts: SchemaConflict[], selection: SchemaSelectionState }
---@return SchemaConflict[]
function M.filterConflictsToSelection(params)
  return vim.tbl_filter(function(conflict)
    local selectedIds =
      params.selection[SELECTED_IDS_BY_CATEGORY[conflict.category]]
    return selectedIds[conflict.schemaId] == true
  end, params.conflicts)
end

---@param params { existingSchemaIds: table<string, boolean>, conflicts: SchemaConflict[], category: SchemaConflictCategory }
---@return table<string, string>
function M.buildExistingItemNotes(params)
  local changeCountBySchemaId = {}
  for _, conflict in ipairs(params.conflicts) do
    if conflict.category == params.category then
      changeCountBySchemaId[conflict.schemaId] = #conflict.changes
    end
  end

  local notes = {}
  for schemaId in pairs(params.existingSchemaIds) do
    local changeCount = changeCountBySchemaId[schemaId]
    notes[schemaId] = changeCount
        and string.format("in workspace, %d field(s) differ", changeCount)
      or "in workspace, identical"
  end
  return notes
end

---@param result SpecImportApplyResult
---@return string
function M.buildImportCompleteMessage(result)
  local created, merged = result.created, result.merged
  local createdMessage = string.format(
    "Import complete: %d node type(s), %d relation type(s), "
      .. "%d relation triple(s), and %d template(s) created.",
    created.nodeTypes,
    created.relationTypes,
    created.discourseRelations,
    created.templates
  )
  local mergedTotal = merged.nodeTypes + merged.relationTypes + merged.templates
  if mergedTotal == 0 then
    return createdMessage
  end
  return string.format(
    "%s Updated %d node type(s) and %d relation type(s), "
      .. "and added %d template copy(ies).",
    createdMessage,
    merged.nodeTypes,
    merged.relationTypes,
    merged.templates
  )
end

local getHeaderRows = function(preview)
  local schemaFile = preview.loadedSchemaFile.schemaFile
  local muted = scratchView.HIGHLIGHTS.muted
  local heading = scratchView.HIGHLIGHTS.heading
  local rows = {
    {
      text = "Import schema preview",
      highlight = scratchView.HIGHLIGHTS.title,
    },
    {
      text = "Source file: " .. preview.loadedSchemaFile.sourcePath,
      highlight = muted,
    },
    { text = "" },
    { text = "Schema file metadata", highlight = heading },
    { text = "  Workspace: " .. schemaFile.vaultName, highlight = muted },
    { text = "  Exported at: " .. schemaFile.exportedAt, highlight = muted },
    {
      text = "  Plugin version: " .. schemaFile.pluginVersion,
      highlight = muted,
    },
    { text = "" },
    { text = "Preview (full schema file)", highlight = heading },
  }
  for _, stat in ipairs(PREVIEW_STAT_ROWS) do
    local counts = preview.previewStats[stat.key]
    table.insert(rows, {
      text = string.format(
        "  %s: %d total (%d new, %d existing)",
        stat.label,
        counts.total,
        counts.new,
        counts.existing
      ),
      highlight = muted,
    })
  end
  table.insert(rows, { text = "" })
  return rows
end

local showLoadError = function(err)
  if errors.code(err) == INCOMPATIBLE_ERROR_CODE then
    notice(errors.message(err), INCOMPATIBLE_NOTICE_MS, vim.log.levels.ERROR)
    return
  end
  notice(
    string.format("Failed to load schema file: %s", errors.message(err)),
    LOAD_ERROR_NOTICE_MS,
    vim.log.levels.ERROR
  )
end

local openPreviewSelection

local getIntroductionRows = function()
  local rows = {
    {
      text = "Import discourse graph schema",
      highlight = scratchView.HIGHLIGHTS.title,
    },
  }
  scratchView.addText(
    rows,
    INTRODUCTION,
    { highlight = scratchView.HIGHLIGHTS.muted }
  )
  vim.list_extend(rows, {
    { text = "" },
    { text = DEPENDENCY_RULES },
    { text = "" },
    {
      text = string.format("<CR> %s  q Cancel", CHOOSE_FILE_LABEL),
      highlight = scratchView.HIGHLIGHTS.muted,
    },
  })
  return rows
end

local openIntroduction = function(plugin)
  local view
  local handleSelectSchemaFile = function()
    specImport.pickAndPreviewSchemaImport(
      { plugin = plugin },
      function(err, preview)
        if err then
          showLoadError(err)
          return
        end
        if preview then
          openPreviewSelection(plugin, preview)
          view.close()
        end
      end
    )
  end
  local choose = { desc = CHOOSE_FILE_LABEL, callback = handleSelectSchemaFile }
  view = scratchView.open({
    name = INTRODUCTION_BUFFER_NAME,
    filetype = FILETYPE,
    render = getIntroductionRows,
    onWrite = handleSelectSchemaFile,
    mappings = {
      ["<CR>"] = choose,
      q = {
        desc = "Cancel",
        callback = function()
          view.close()
        end,
      },
    },
  })
end

openPreviewSelection = function(plugin, preview)
  local loadedSchemaFile = preview.loadedSchemaFile
  local schemaFile = loadedSchemaFile.schemaFile
  local source = {
    nodeTypes = schemaFile.nodeTypes,
    relationTypes = schemaFile.relationTypes,
    relationTriples = schemaFile.discourseRelations,
    templateNames = vim.tbl_map(function(template)
      return template.name
    end, schemaFile.templates),
  }
  local selection = useSchemaSelection.useSchemaSelection({ source = source })
  local mergePlan = useSchemaMergePlan.useSchemaMergePlan()
  local selectionView, conflictView, openSelectionView

  local getSelectedConflicts = function()
    return M.filterConflictsToSelection({
      conflicts = preview.conflicts,
      selection = selection,
    })
  end

  local closeViews = function()
    if conflictView then
      conflictView.close()
    end
    if selectionView then
      selectionView.close()
    end
  end

  local handleApplyImport = function()
    local warnings = {}
    local result, applyError = specImport.applySchemaImportSelection({
      plugin = plugin,
      loadedSchemaFile = loadedSchemaFile,
      selection = selection.asSelectionPayload(),
      mergePlan = mergePlan.asMergePlan(),
      onWarning = function(message)
        table.insert(warnings, message)
      end,
    })
    if not result then
      local reason = errors.message(applyError)
      notice(
        string.format("Failed to import schema: %s", reason),
        LOAD_ERROR_NOTICE_MS,
        vim.log.levels.ERROR
      )
      return
    end

    notice(M.buildImportCompleteMessage(result), IMPORT_COMPLETE_NOTICE_MS)
    if #warnings > 0 then
      notice(
        string.format("Import warnings:\n%s", table.concat(warnings, "\n")),
        IMPORT_WARNING_NOTICE_MS,
        vim.log.levels.WARN
      )
    end
    closeViews()
  end

  local openConflictStep = function(conflicts)
    mergePlan.reset()
    conflictView = SchemaConflictResolutionStep.open({
      conflicts = conflicts,
      mergePlan = mergePlan,
      sourceWorkspaceName = schemaFile.vaultName,
      sourcePath = loadedSchemaFile.sourcePath,
      onPrimary = handleApplyImport,
      onBack = function()
        mergePlan.reset()
        openSelectionView()
        conflictView.close()
        conflictView = nil
      end,
    })
    selectionView.close()
    selectionView = nil
  end

  local handleAdvanceFromSelection = function()
    if not selection.hasAnySelection() then
      notice("Select at least one item to import.")
      return
    end
    local selectedConflicts = getSelectedConflicts()
    if #selectedConflicts > 0 then
      openConflictStep(selectedConflicts)
      return
    end
    handleApplyImport()
  end

  openSelectionView = function()
    selectionView = SchemaSelectionPanel.open({
      name = BUFFER_NAME,
      source = source,
      selection = selection,
      secondaryLabel = "Close",
      nodeTypeNotes = M.buildExistingItemNotes({
        existingSchemaIds = loadedSchemaFile.matchPlan.existingNodeTypeIds,
        conflicts = preview.conflicts,
        category = "nodeType",
      }),
      relationTypeNotes = M.buildExistingItemNotes({
        existingSchemaIds = loadedSchemaFile.matchPlan.existingRelationTypeIds,
        conflicts = preview.conflicts,
        category = "relationType",
      }),
      getHeaderRows = function()
        return getHeaderRows(preview)
      end,
      getPrimaryLabel = function()
        local conflictCount = #getSelectedConflicts()
        if conflictCount == 0 then
          return "Import selected"
        end
        return string.format("Choose what to keep (%d)", conflictCount)
      end,
      onPrimary = handleAdvanceFromSelection,
      onSecondary = function()
        selectionView.close()
      end,
      hint = "f Choose another file",
      mappings = {
        f = {
          desc = "Choose another file",
          callback = function()
            local previewView = selectionView
            openIntroduction(plugin)
            previewView.close()
          end,
        },
      },
    })
  end
  openSelectionView()
end

---@param plugin DiscourseGraphPlugin
---@param preview SpecImportPreview
function M.openPreview(plugin, preview)
  openPreviewSelection(plugin, preview)
end

---@param plugin DiscourseGraphPlugin
function M.openImportSpecsModal(plugin)
  openIntroduction(plugin)
end

return M
