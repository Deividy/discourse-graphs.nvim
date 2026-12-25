local codeContext = require("discourse-graphs.utils.codeContext")
local createNode = require("discourse-graphs.utils.createNode")
local editorUtils = require("discourse-graphs.utils.editor")
local errors = require("discourse-graphs.utils.errors")
local fileChangeListener = require("discourse-graphs.utils.fileChangeListener")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local metadataCache = require("discourse-graphs.utils.metadataCache")
local relationJsonUtils =
  require("discourse-graphs.components.canvas.utils.relationJsonUtils")
local typeUtils = require("discourse-graphs.utils.typeUtils")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local MARKDOWN_EXTENSION = "md"
local MIN_FENCE_LENGTH = 3

---@type table<string, TFile[]>
local notesByWorkspacePath = {}

---@type table<string, fun()>
local unsubscribeByWorkspacePath = {}

---@class CodeReference
---@field id string
---@field path string
---@field firstLine? integer
---@field lastLine? integer
---@field node TFile
---@field nodeType DiscourseNode
---@field isChanged? boolean

---@param file TFile
---@return boolean
function M.isCodeFile(file)
  return file.extension:lower() ~= MARKDOWN_EXTENSION
end

local makeId = function(context)
  if not context.firstLine then
    return context.path
  end
  return string.format(
    "%s#L%d-L%d",
    context.path,
    context.firstLine,
    context.lastLine
  )
end

local parseId = function(id)
  local path, firstLine, lastLine = id:match("^(.*)#L(%d+)%-L(%d+)$")
  if not path then
    return { id = id, path = id }
  end
  return {
    id = id,
    path = path,
    firstLine = tonumber(firstLine),
    lastLine = tonumber(lastLine),
  }
end

local makeFence = function(lines)
  local length = MIN_FENCE_LENGTH
  for _, line in ipairs(lines) do
    for ticks in line:gmatch("`+") do
      length = math.max(length, #ticks + 1)
    end
  end
  return ("`"):rep(length)
end

local formatReference = function(context)
  local parts = { string.format("`%s`", makeId(context)) }
  if context.symbol then
    table.insert(parts, string.format("`%s`", context.symbol))
  end
  if context.commit then
    table.insert(
      parts,
      context.url and string.format("[%s](%s)", context.commit, context.url)
        or context.commit
    )
  end
  local lines = { "", table.concat(parts, " ") }
  if context.lines then
    local fence = makeFence(context.lines)
    vim.list_extend(lines, { "", fence .. (context.language or "") })
    vim.list_extend(lines, context.lines)
    table.insert(lines, fence)
  end
  table.insert(lines, "")
  return table.concat(lines, "\n")
end

local readSnippet = function(noteLines, id)
  local heading = string.format("`%s`", id)
  local fence, snippet
  for _, line in ipairs(noteLines) do
    if snippet then
      if line == fence then
        return snippet
      end
      table.insert(snippet, line)
    elseif fence then
      local opening = line:match("^```+")
      if opening then
        fence, snippet = opening, {}
      elseif vim.trim(line) ~= "" then
        return nil
      end
    elseif vim.startswith(line, heading) then
      fence = ""
    end
  end
  return nil
end

local readLines = function(file)
  local bufnr = workspace.findBuffer(file)
  if bufnr and vim.api.nvim_buf_is_loaded(bufnr) then
    return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  end
  local content = workspace.read(file)
  return content and vim.split(content, "\r?\n") or {}
end

local isMatchAt = function(lines, snippet, start)
  for offset, text in ipairs(snippet) do
    local line = lines[start + offset - 1]
    if not line or vim.trim(line) ~= vim.trim(text) then
      return false
    end
  end
  return true
end

---@param lines string[]
---@param snippet string[]
---@param firstLine integer
---@return integer?
function M.findNearestMatch(lines, snippet, firstLine)
  local lastStart = #lines - #snippet + 1
  local maxDistance = math.max(firstLine - 1, lastStart - firstLine)
  for distance = 0, maxDistance do
    for _, start in ipairs({ firstLine - distance, firstLine + distance }) do
      local isInFile = start >= 1 and start <= lastStart
      if isInFile and isMatchAt(lines, snippet, start) then
        return start
      end
    end
  end
  return nil
end

local moveTo = function(reference, firstLine)
  reference.lastLine = firstLine + reference.lastLine - reference.firstLine
  reference.firstLine = firstLine
end

local locate = function(reference, lines, snippet)
  if not reference.firstLine or not snippet or #snippet == 0 then
    return
  end
  local match = M.findNearestMatch(lines, snippet, reference.firstLine)
  if match then
    moveTo(reference, match)
    return
  end
  reference.isChanged = true
  local start = M.findNearestMatch(lines, { snippet[1] }, reference.firstLine)
  if start and vim.trim(snippet[1]) ~= "" then
    moveTo(reference, start)
  end
end

---@param plugin DiscourseGraphPlugin
---@param path string
---@return TFile?
function M.findCodeFile(plugin, path)
  local file = workspace.makeFile(plugin, path)
  return file and workspace.exists(file) and file or nil
end

local listReferences = function(plugin, note, isWanted)
  local frontmatter = metadataCache.getFrontmatter(plugin, note) or {}
  local ids = frontmatter.codeReferences
  local nodeType = type(ids) == "table"
    and typeUtils.getNodeTypeById(plugin, frontmatter.nodeTypeId)
  if not nodeType then
    return {}
  end

  local references = {}
  local noteLines
  for _, id in ipairs(ids) do
    local reference = type(id) == "string" and parseId(id)
    if reference and isWanted(reference) then
      reference.node, reference.nodeType = note, nodeType
      noteLines = noteLines or readLines(note)
      local file = M.findCodeFile(plugin, reference.path)
      if file and reference.firstLine then
        locate(reference, readLines(file), readSnippet(noteLines, id))
      end
      reference.isChanged = reference.isChanged or file == nil
      table.insert(references, reference)
    end
  end
  return references
end

local getReferencingNotes = function(plugin)
  local cached = notesByWorkspacePath[plugin.workspacePath]
  if cached then
    return cached
  end
  local notes = vim.tbl_filter(function(note)
    local frontmatter = metadataCache.getFrontmatter(plugin, note) or {}
    return type(frontmatter.codeReferences) == "table"
  end, workspace.getMarkdownFiles(plugin))
  if fileChangeListener.isWatching(plugin) then
    notesByWorkspacePath[plugin.workspacePath] = notes
  end
  return notes
end

---@param plugin DiscourseGraphPlugin
function M.initialize(plugin)
  local workspacePath = plugin.workspacePath
  unsubscribeByWorkspacePath[workspacePath] = fileChangeListener.onChange(
    plugin,
    function()
      notesByWorkspacePath[workspacePath] = nil
    end
  )
end

---@param plugin DiscourseGraphPlugin
function M.unload(plugin)
  local unsubscribe = unsubscribeByWorkspacePath[plugin.workspacePath]
  if unsubscribe then
    unsubscribe()
  end
  unsubscribeByWorkspacePath[plugin.workspacePath] = nil
  notesByWorkspacePath[plugin.workspacePath] = nil
end

---@param plugin DiscourseGraphPlugin
---@param note TFile
---@return CodeReference[]
function M.getReferencesOfNode(plugin, note)
  return listReferences(plugin, note, function()
    return true
  end)
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return CodeReference[]
function M.getReferencesToFile(plugin, file)
  local references = {}
  for _, note in ipairs(getReferencingNotes(plugin)) do
    vim.list_extend(
      references,
      listReferences(plugin, note, function(reference)
        return reference.path == file.path
      end)
    )
  end
  table.sort(references, function(left, right)
    local leftLine, rightLine = left.firstLine or 0, right.firstLine or 0
    if leftLine ~= rightLine then
      return leftLine < rightLine
    end
    return left.node.path < right.node.path
  end)
  return references
end

---@param plugin DiscourseGraphPlugin
---@param editor Editor
---@param file TFile
---@return TFile?
function M.getNodeAtCursor(plugin, editor, file)
  local position = editor.selection and editor.selection.from
    or editorUtils.getCursor(editor)
  local line = position.line + 1
  local found
  for _, reference in ipairs(M.getReferencesToFile(plugin, file)) do
    local isUnderCursor = not reference.firstLine
      or reference.firstLine <= line and line <= reference.lastLine
    if isUnderCursor then
      found = reference.node
    end
  end
  return found
end

local needWritten = function(result, file)
  if result.outcome ~= "written" then
    local message = string.format("Could not write %s", file.path)
    error(result.error or errors.new("unreadable", message), 0)
  end
end

---@param note TFile
---@param context CodeContext
function M.addCodeReference(note, context)
  local id = makeId(context)
  local frontmatter = frontmatterUtils.getFrontmatter(note) or {}
  local ids = type(frontmatter.codeReferences) == "table"
      and frontmatter.codeReferences
    or {}
  if vim.list_contains(ids, id) then
    return
  end
  needWritten(workspace.append(note, formatReference(context)), note)
  needWritten(
    frontmatterUtils.processFrontMatter(note, function(fm)
      fm.codeReferences = vim.list_extend(vim.list_extend({}, ids), { id })
    end),
    note
  )
end

---@param reference CodeReference
---@return string
function M.formatLocation(reference)
  local location = reference.path
  if reference.firstLine then
    location = string.format("%s:%d", location, reference.firstLine)
  end
  if reference.lastLine ~= reference.firstLine then
    location = string.format("%s-%d", location, reference.lastLine)
  end
  return reference.isChanged and location .. "  (changed)" or location
end

local refresh = function(plugin, file)
  lazyRequire.need("components.codeReferenceOverlay").refresh(plugin, file)
  lazyRequire.need("components.DiscourseContextView").refresh()
end

local isOnBlankLine = function(editor)
  local cursor = editorUtils.getCursor(editor)
  return not editorUtils.somethingSelected(editor)
    and vim.trim(editorUtils.getLine(editor, cursor.line)) == ""
end

---@param params { plugin: DiscourseGraphPlugin, editor: Editor, file: TFile, initialTitle?: string, initialNodeType?: DiscourseNode, isWholeFile?: boolean }
function M.openConvertCodeToNodeModal(params)
  local plugin, file = params.plugin, params.file
  local context = codeContext.getCodeContext(params.editor, file, {
    isWholeFile = params.isWholeFile or isOnBlankLine(params.editor),
  })
  lazyRequire.need("components.ModifyNodeModal").open({
    nodeTypes = plugin.settings.nodeTypes,
    plugin = plugin,
    initialTitle = params.initialTitle or "",
    initialNodeType = params.initialNodeType,
    currentFile = M.getNodeAtCursor(plugin, params.editor, file),
    codeContext = context,
    onSubmit = function(submitted)
      local note = submitted.selectedExistingNode
        or createNode.createDiscourseNode({
          plugin = plugin,
          nodeType = submitted.nodeType,
          text = submitted.title,
        })
      if not note then
        return false
      end
      M.addCodeReference(note, context)
      notesByWorkspacePath[plugin.workspacePath] = nil
      relationJsonUtils.addRelationIfRequested(plugin, note, {
        relationshipId = submitted.relationshipId,
        relationshipTargetFile = submitted.relationshipTargetFile,
      })
      refresh(plugin, file)
      return true
    end,
  })
end

return M
