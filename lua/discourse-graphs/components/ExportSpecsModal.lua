local errors = require("discourse-graphs.utils.errors")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local notice = require("discourse-graphs.utils.notice").notice
local scratchView = require("discourse-graphs.components.scratchView")
local SchemaSelectionPanel =
  require("discourse-graphs.components.SchemaSelectionPanel")
local specExport = require("discourse-graphs.utils.specExport")
local specValidation = require("discourse-graphs.utils.specValidation")
local useSchemaSelection =
  require("discourse-graphs.components.useSchemaSelection")

local M = {}

local BUFFER_NAME = "discourse-graphs://export-schema"
local EXPORT_NOTICE_MS = 6000
local TITLE = "Export discourse graph schema"

local getTemplateFiles = function(plugin)
  local templates = lazyRequire.optional("utils.templates")
  return templates and templates.getTemplateFiles(plugin) or {}
end

---@param plugin DiscourseGraphPlugin
---@return SchemaSelectionSource
function M.getSource(plugin)
  return {
    nodeTypes = plugin.settings.nodeTypes,
    relationTypes = plugin.settings.relationTypes,
    relationTriples = plugin.settings.discourseRelations,
    templateNames = getTemplateFiles(plugin),
  }
end

---@param source SchemaSelectionSource
---@return SchemaSelectionState
function M.getSelection(source)
  local referencedNames =
    useSchemaSelection.getReferencedTemplateNames(source.nodeTypes)
  return useSchemaSelection.useSchemaSelection({
    source = source,
    initialTemplateNames = vim.tbl_filter(function(name)
      return vim.list_contains(source.templateNames, name)
    end, referencedNames),
  })
end

local getHeaderRows = function(outputFileName)
  local rows = { { text = TITLE, highlight = scratchView.HIGHLIGHTS.title } }
  scratchView.addText(
    rows,
    string.format(
      "Select the node types, relation types, relation triples, "
        .. "and templates to include in %s.",
      outputFileName
    ),
    { highlight = scratchView.HIGHLIGHTS.muted }
  )
  table.insert(rows, { text = "" })
  return rows
end

---@param plugin DiscourseGraphPlugin
function M.openExportSpecsModal(plugin)
  local source = M.getSource(plugin)
  local selection = M.getSelection(source)
  local outputFileName =
    specValidation.getDgSchemaFileName(specExport.getWorkspaceName(plugin))
  local view

  local handleExport = function()
    if not selection.hasAnySelection() then
      notice("Select at least one schema item or template to export.")
      return
    end

    local warnings = {}
    specExport.exportSchemaSelection({
      plugin = plugin,
      selection = selection.asSelectionPayload(),
      onWarning = function(message)
        table.insert(warnings, message)
      end,
    }, function(err, filePath)
      if err then
        notice(
          string.format("Schema export failed: %s", errors.message(err)),
          EXPORT_NOTICE_MS,
          vim.log.levels.ERROR
        )
        return
      end
      if not filePath then
        return
      end

      notice(
        string.format("Exported schema to %s.", filePath),
        EXPORT_NOTICE_MS
      )
      if #warnings > 0 then
        notice(
          string.format("Export warnings:\n%s", table.concat(warnings, "\n")),
          EXPORT_NOTICE_MS,
          vim.log.levels.WARN
        )
      end
      view.close()
    end)
  end

  view = SchemaSelectionPanel.open({
    name = BUFFER_NAME,
    source = source,
    selection = selection,
    secondaryLabel = "Cancel",
    getHeaderRows = function()
      return getHeaderRows(outputFileName)
    end,
    getPrimaryLabel = function()
      return "Export schema"
    end,
    onPrimary = handleExport,
    onSecondary = function()
      view.close()
    end,
  })
end

return M
