local jsString = require("discourse-graphs.utils.jsString")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local schemaFieldDiff = require("discourse-graphs.utils.schemaFieldDiff")
local scratchView = require("discourse-graphs.components.scratchView")
local tldrawColors = require("discourse-graphs.utils.tldrawColors")

local M = {}

local BUFFER_NAME = "discourse-graphs://import-schema-conflicts"
local FILETYPE = "discourse-graphs-schema"
local FIELD_COLUMN_WIDTH = 14
local VALUE_COLUMN_WIDTH = 28
local CHOSEN_MARK = "(x)"
local OTHER_MARK = "( )"
local COPY_MARK = "⧉"
local VALUE_TEXT_WIDTH = VALUE_COLUMN_WIDTH - 5
local ROW_INDENT = "    "
local EMPTY_VALUE = "empty"
local INTRODUCTION = "Every field starts on your value. Names are never "
  .. "changed by an import, because renaming a type does not retag the "
  .. "pages already using it."

local FIELD_LABELS = {
  format = "Format",
  template = "Template",
  description = "Description",
  shortcut = "Shortcut",
  color = "Color",
  tag = "Tag",
  keyImage = "Key image",
  folderPath = "Folder path",
  complement = "Complement",
  content = "File contents",
}

local CATEGORY_HEADINGS = {
  nodeType = "Node types",
  relationType = "Relation types",
  template = "Templates",
}

local CATEGORY_ORDER = { "nodeType", "relationType", "template" }

---@class SchemaConflictStepParams
---@field conflicts SchemaConflict[]
---@field mergePlan SchemaMergePlanState
---@field sourceWorkspaceName string
---@field sourcePath string
---@field onPrimary fun()
---@field onBack fun()

---@param value string|boolean|nil
---@return string
function M.formatFieldValue(value)
  if value == nil or value == "" then
    return EMPTY_VALUE
  end
  if type(value) == "boolean" then
    return value and "on" or "off"
  end
  local collapsed = jsString.trim(jsString.collapseWhitespace(value))
  return collapsed == "" and EMPTY_VALUE or collapsed
end

---@param value string|boolean|nil
---@return string
function M.describeTemplateBody(value)
  if type(value) ~= "string" then
    return M.formatFieldValue(value)
  end
  local lineCount = #vim.split(value, "\n", { plain = true })
  return string.format(
    "%d bytes, %d line%s",
    #value,
    lineCount,
    lineCount == 1 and "" or "s"
  )
end

local splitWord = function(word)
  local pieces, piece = {}, ""
  for _, char in ipairs(vim.fn.split(word, "\\zs")) do
    if vim.fn.strdisplaywidth(piece .. char) > VALUE_TEXT_WIDTH then
      table.insert(pieces, piece)
      piece = ""
    end
    piece = piece .. char
  end
  table.insert(pieces, piece)
  return pieces
end

local wrapText = function(text)
  local lines, line = {}, nil
  for _, word in ipairs(vim.split(text, " ", { plain = true })) do
    for index, piece in ipairs(splitWord(word)) do
      local joined = line and index == 1 and (line .. " " .. piece)
      if joined and vim.fn.strdisplaywidth(joined) <= VALUE_TEXT_WIDTH then
        line = joined
      else
        table.insert(lines, line)
        line = piece
      end
    end
  end
  table.insert(lines, line)
  return lines
end

local makeCell = function(isChosen, text, swatchColor)
  local mark = isChosen and CHOSEN_MARK or OTHER_MARK
  local swatch = swatchColor and scratchView.SWATCH .. " " or ""
  return {
    mark = mark .. " ",
    lines = wrapText(swatch .. text),
    swatchColor = swatchColor,
  }
end

local addCellRows = function(rows, label, cells, options)
  local lineCount = math.max(#cells[1].lines, #cells[2].lines)
  for index = 1, lineCount do
    local text = ROW_INDENT
      .. scratchView.pad(index == 1 and label or "", FIELD_COLUMN_WIDTH)
    local marks = {}
    for _, cell in ipairs(cells) do
      local prefix = index == 1 and cell.mark or string.rep(" ", #cell.mark)
      if index == 1 and cell.swatchColor then
        local first = #text + #prefix
        table.insert(marks, {
          first = first,
          last = first + #scratchView.SWATCH,
          highlight = scratchView.getSwatchHighlight(cell.swatchColor),
        })
      end
      text = text
        .. scratchView.pad(
          prefix .. (cell.lines[index] or ""),
          VALUE_COLUMN_WIDTH
        )
    end
    table.insert(rows, {
      text = text,
      marks = marks,
      highlight = options.highlight,
      data = options.data,
    })
  end
end

local resolveSwatchColor = function(field, value)
  if field ~= "color" or type(value) ~= "string" then
    return nil
  end
  return tldrawColors.COLOR_PALETTE[value]
    or (vim.startswith(value, "#") and value or nil)
end

local addChange = function(rows, conflict, change, mergePlan)
  local takesImported = mergePlan.isFieldSelected({
    category = conflict.category,
    schemaId = conflict.schemaId,
    field = change.field,
  })
  local isTemplateBody = conflict.category == "template"
    and change.field == schemaFieldDiff.TEMPLATE_CONTENT_FIELD
  local describe = isTemplateBody and M.describeTemplateBody
    or M.formatFieldValue
  local importedText = describe(change.importedValue)
  if isTemplateBody then
    importedText = string.format("%s %s", importedText, COPY_MARK)
  end
  addCellRows(rows, FIELD_LABELS[change.field] or change.field, {
    makeCell(
      not takesImported,
      describe(change.localValue),
      resolveSwatchColor(change.field, change.localValue)
    ),
    makeCell(
      takesImported,
      importedText,
      resolveSwatchColor(change.field, change.importedValue)
    ),
  }, { data = { conflict = conflict, change = change } })
end

local addConflict = function(rows, conflict, params)
  local selectedCount = params.mergePlan.countSelectedFields(conflict)
  table.insert(rows, {
    text = "  " .. conflict.label,
    highlight = scratchView.HIGHLIGHTS.accent,
    data = { conflict = conflict },
  })
  addCellRows(rows, "Field", {
    makeCell(selectedCount == 0, "Keep all mine"),
    makeCell(
      selectedCount == #conflict.changes,
      "Use all from " .. params.sourceWorkspaceName
    ),
  }, {
    highlight = scratchView.HIGHLIGHTS.muted,
    data = { conflict = conflict },
  })
  for _, change in ipairs(conflict.changes) do
    addChange(rows, conflict, change, params.mergePlan)
  end
end

local getCopiedTemplateNames = function(params)
  local templates = lazyRequire.optional("utils.templates")
  local names = {}
  for _, conflict in ipairs(params.conflicts) do
    local isCopied = conflict.category == "template"
      and params.mergePlan.isFieldSelected({
        category = conflict.category,
        schemaId = conflict.schemaId,
        field = schemaFieldDiff.TEMPLATE_CONTENT_FIELD,
      })
    if isCopied and templates then
      table.insert(
        names,
        string.format(
          "%s.md",
          templates.getImportedTemplateFileName({
            templateName = conflict.schemaId,
            sourceName = params.sourceWorkspaceName,
          })
        )
      )
    end
  end
  return names
end

local countFields = function(params)
  local totalFields, selectedFields = 0, 0
  for _, conflict in ipairs(params.conflicts) do
    totalFields = totalFields + #conflict.changes
    selectedFields = selectedFields
      + params.mergePlan.countSelectedFields(conflict)
  end
  return selectedFields, totalFields
end

---@param params SchemaConflictStepParams
---@return ScratchRow[]
function M.getRows(params)
  local rows = {
    {
      text = string.format(
        "%d item(s) already in this workspace",
        #params.conflicts
      ),
      highlight = scratchView.HIGHLIGHTS.heading,
    },
  }
  scratchView.addText(
    rows,
    INTRODUCTION,
    { indent = 2, highlight = scratchView.HIGHLIGHTS.muted }
  )

  for _, category in ipairs(CATEGORY_ORDER) do
    local categoryConflicts = vim.tbl_filter(function(conflict)
      return conflict.category == category
    end, params.conflicts)
    if #categoryConflicts > 0 then
      table.insert(rows, { text = "" })
      table.insert(rows, {
        text = string.format(
          "%s (%d)",
          CATEGORY_HEADINGS[category],
          #categoryConflicts
        ),
        highlight = scratchView.HIGHLIGHTS.heading,
      })
    end
    for _, conflict in ipairs(categoryConflicts) do
      addConflict(rows, conflict, params)
    end
  end

  local copiedNames = getCopiedTemplateNames(params)
  if #copiedNames > 0 then
    table.insert(rows, { text = "" })
    scratchView.addText(
      rows,
      string.format(
        "%s Your template file is never overwritten — the imported "
          .. "version is added beside it as %s, and node types using it "
          .. "are repointed at the copy.",
        COPY_MARK,
        table.concat(copiedNames, ", ")
      ),
      { highlight = scratchView.HIGHLIGHTS.muted }
    )
  end

  table.insert(rows, { text = "" })
  table.insert(rows, {
    text = string.format(
      "%d of %d field(s) will come from the file",
      countFields(params)
    ),
  })
  return rows
end

local getHeaderRows = function(params)
  return {
    { text = "Choose what to keep", highlight = scratchView.HIGHLIGHTS.title },
    {
      text = string.format("Source file: %s", params.sourcePath),
      highlight = scratchView.HIGHLIGHTS.muted,
    },
    { text = "" },
  }
end

local getFooterRows = function()
  return {
    { text = "" },
    {
      text = "<Space> switch field  m keep all mine  t use all from file  "
        .. ":w Import selected  b Back",
      highlight = scratchView.HIGHLIGHTS.muted,
    },
  }
end

---@param params SchemaConflictStepParams
---@return ScratchView
function M.open(params)
  local view
  local mergePlan = params.mergePlan
  local toggle = {
    desc = "Switch field",
    callback = function(row)
      local data = row and row.data
      if not data or not data.change then
        return
      end
      local selector = {
        category = data.conflict.category,
        schemaId = data.conflict.schemaId,
        field = data.change.field,
      }
      selector.shouldSelect = not mergePlan.isFieldSelected(selector)
      mergePlan.toggleField(selector)
      view.render()
    end,
  }
  local setAllFields = function(shouldSelect, desc)
    return {
      desc = desc,
      callback = function(row)
        if row and row.data and row.data.conflict then
          mergePlan.setAllFields({
            conflict = row.data.conflict,
            shouldSelect = shouldSelect,
          })
          view.render()
        end
      end,
    }
  end
  local back = { desc = "Back", callback = params.onBack }

  view = scratchView.open({
    name = BUFFER_NAME,
    filetype = FILETYPE,
    onWrite = params.onPrimary,
    mappings = {
      ["<Space>"] = toggle,
      ["<CR>"] = toggle,
      m = setAllFields(false, "Keep all mine"),
      t = setAllFields(true, "Use all from file"),
      b = back,
      q = back,
    },
    render = function()
      local rows = getHeaderRows(params)
      vim.list_extend(rows, M.getRows(params))
      vim.list_extend(rows, getFooterRows())
      return rows
    end,
  })
  return view
end

return M
