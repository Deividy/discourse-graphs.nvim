local date = require("discourse-graphs.utils.date")
local ImportedSchemaMeta =
  require("discourse-graphs.components.ImportedSchemaMeta")
local json = require("discourse-graphs.utils.json")
local lists = require("discourse-graphs.utils.lists")
local scratchView = require("discourse-graphs.components.scratchView")
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

local ACCEPTED_STATUS = "accepted"

---@class SchemaList
---@field name SettingsListName
---@field addText string
---@field acceptText string
---@field isComplete fun(schema: table): boolean
---@field getErrors fun(schemas: table[]): table<string, string>

---@param schema table
---@return boolean
function M.isImported(schema)
  return typeUtils.getImportInfo(schema.importedFromRid).isImported
end

local persist = function(context, list, schemas)
  context.persistList(
    list.name,
    vim.tbl_filter(function(schema)
      return M.isImported(schema) or list.isComplete(schema)
    end, schemas)
  )
end

---@param context SettingsContext
---@param list SchemaList
function M.save(context, list)
  local state = context.useList(list.name)
  state.errors = list.getErrors(state.items)
  if next(state.errors) then
    context.refresh()
    return
  end
  local groups = typeUtils.groupByImportSource(state.items)
  persist(context, list, vim.list_extend(groups["local"], groups.imported))
end

---@param schemas table[]
---@param id string
---@param fields table
function M.update(schemas, id, fields)
  local schema, index = lists.findById(schemas, id)
  if not schema then
    return
  end
  local updated = json.copy(schema)
  for key, value in pairs(fields) do
    updated[key] = value
  end
  schemas[index] = updated
end

---@param context SettingsContext
---@param list SchemaList
---@param params { id: string, key: string, value: unknown }
function M.change(context, list, params)
  M.update(
    context.useList(list.name).items,
    params.id,
    { [params.key] = params.value, modified = date.now() }
  )
end

---@param context SettingsContext
---@param list SchemaList
---@param id string
function M.remove(context, list, id)
  local state = context.useList(list.name)
  state.items = vim.tbl_filter(function(schema)
    return schema.id ~= id
  end, state.items)
  persist(context, list, state.items)
end

---@param schemas table[]
---@param id string
---@return boolean
function M.accept(schemas, id)
  local schema = lists.findById(schemas, id)
  if not schema or not typeUtils.isProvisionalSchema(schema) then
    return false
  end
  M.update(schemas, id, { status = ACCEPTED_STATUS })
  return true
end

---@param context SettingsContext
---@param list SchemaList
---@param id string
function M.acceptAndSave(context, list, id)
  local schemas = context.useList(list.name).items
  if M.accept(schemas, id) then
    persist(context, list, schemas)
  end
end

---@param rows ScratchRow[]
---@param text string
---@param activate fun()
function M.addButton(rows, text, activate)
  table.insert(rows, {
    text = string.format("  <%s>", text),
    highlight = scratchView.HIGHLIGHTS.accent,
    data = { activate = activate },
  })
  table.insert(rows, { text = "" })
end

---@param rows ScratchRow[]
---@param params { heading?: string, schemas: table[], addSchema: fun(schema: table) }
function M.addGroup(rows, params)
  if params.heading and #params.schemas > 0 then
    table.insert(rows, {
      text = "  " .. params.heading,
      highlight = scratchView.HIGHLIGHTS.heading,
    })
  end
  for _, schema in ipairs(params.schemas) do
    params.addSchema(schema)
  end
end

---@param rows ScratchRow[]
---@param params { context: SettingsContext, list: SchemaList, schema: table, data: table }
function M.addFooter(rows, params)
  local context, list, schema = params.context, params.list, params.schema
  local message = context.useList(list.name).errors[schema.id]
  if message then
    table.insert(rows, {
      text = "    " .. message,
      highlight = scratchView.HIGHLIGHTS.error,
      data = params.data,
    })
  end
  ImportedSchemaMeta.addRows(rows, {
    plugin = context.plugin,
    schema = schema,
    acceptText = list.acceptText,
    data = params.data,
  })
  table.insert(rows, { text = "" })
end

---@param context SettingsContext
---@param list SchemaList
---@param params { onAdd: fun(context: SettingsContext), addSchema: fun(rows: ScratchRow[], context: SettingsContext, schema: table) }
---@return ScratchRow[]
function M.getRows(context, list, params)
  local groups = typeUtils.groupByImportSource(context.useList(list.name).items)
  local rows = {}
  local addSchema = function(schema)
    params.addSchema(rows, context, schema)
  end
  M.addGroup(rows, {
    heading = groups.showLocalHeading and "Local" or nil,
    schemas = groups["local"],
    addSchema = addSchema,
  })
  M.addButton(rows, list.addText, function()
    params.onAdd(context)
  end)
  M.addGroup(rows, {
    heading = "Imported",
    schemas = groups.imported,
    addSchema = addSchema,
  })
  return rows
end

return M
