local scratchView = require("discourse-graphs.components.scratchView")
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

local INDENT = 4
local PROVISIONAL_LABEL = "Provisional"
local UNKNOWN_SPACE_NAME = "imported space"

---@param plugin DiscourseGraphPlugin
---@param importInfo ImportInfo
---@return string
function M.getSpaceName(plugin, importInfo)
  if not importInfo.spaceUri then
    return UNKNOWN_SPACE_NAME
  end
  return typeUtils.formatImportSource(
    importInfo.spaceUri,
    plugin.settings.spaceNames
  )
end

---@param plugin DiscourseGraphPlugin
---@param schema { importedFromRid?: string, authorId?: integer }
---@return string?
function M.formatAttribution(plugin, schema)
  local importInfo = typeUtils.getImportInfo(schema.importedFromRid)
  if not importInfo.spaceUri then
    return nil
  end
  local hasAuthor = schema.authorId and schema.authorId ~= 0
  local author = hasAuthor
      and string.format(
        "by %s ",
        typeUtils.getUserNameById(plugin, schema.authorId)
      )
    or ""
  return string.format("%sfrom %s", author, M.getSpaceName(plugin, importInfo))
end

---@param rows ScratchRow[]
---@param params { plugin: DiscourseGraphPlugin, schema: table, acceptText: string, data: table }
function M.addRows(rows, params)
  local plugin, schema, data = params.plugin, params.schema, params.data
  local importInfo = typeUtils.getImportInfo(schema.importedFromRid)
  if not importInfo.isImported then
    return
  end

  local isProvisional = typeUtils.isProvisionalSchema(schema)
  local parts = {}
  if isProvisional then
    table.insert(parts, PROVISIONAL_LABEL)
  end
  table.insert(parts, M.formatAttribution(plugin, schema))
  if #parts > 0 then
    table.insert(rows, {
      text = string.rep(" ", INDENT) .. table.concat(parts, "  "),
      highlight = isProvisional and scratchView.HIGHLIGHTS.warning
        or scratchView.HIGHLIGHTS.muted,
      data = data,
    })
  end
  if isProvisional then
    scratchView.addText(
      rows,
      string.format(params.acceptText, M.getSpaceName(plugin, importInfo)),
      {
        indent = INDENT,
        highlight = scratchView.HIGHLIGHTS.muted,
        data = vim.tbl_extend("force", data, { activate = data.accept }),
      }
    )
  end
end

return M
