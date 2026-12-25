local NodeSummonMenu = require("discourse-graphs.components.NodeSummonMenu")
local editorUtils = require("discourse-graphs.utils.editor")
local errors = require("discourse-graphs.utils.errors")
local fileManager = require("discourse-graphs.utils.fileManager")
local getTypedTriggerStart =
  require("discourse-graphs.utils.nodeSearchTrigger").getTypedTriggerStart
local metadataCache = require("discourse-graphs.utils.metadataCache")
local nonProse = require("discourse-graphs.utils.nonProse")
local typeUtils = require("discourse-graphs.utils.typeUtils")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

M.LSP_CLIENT_NAME = "discourse-graphs"

local CONTEXT = "Node search trigger"
local LINK_OPENER = "[["
local LINK_CLOSER = "]]"
local COMPLETION_ITEM_KIND_REFERENCE = 18
local INSERT_TEXT_FORMAT_SNIPPET = 2
local SNIPPET_SPECIAL_CHARACTERS = "[\\$}]"
local COMPLETION_METHOD = "textDocument/completion"
local EXIT_SIGNAL = 15
local AUGROUP_PREFIX = "discourse-graphs-node-summon-buffer-"

local MARKDOWN_EXTENSION = "md"

---@type table<integer, boolean>
local hasTypedByBuffer = {}

local findLast = function(text, delimiter)
  local last = nil
  local position = text:find(delimiter, 1, true)
  while position do
    last = position
    position = text:find(delimiter, position + 1, true)
  end
  return last
end

---@param bufnr integer
---@param position EditorPosition
---@return boolean
function M.isInNonProse(bufnr, position)
  return nonProse.isInNonProse({
    lines = vim.api.nvim_buf_get_lines(bufnr, 0, position.line + 1, false),
    line = position.line,
    ch = position.ch,
  })
end

local openOnTypedTrigger = function(plugin, bufnr)
  if not hasTypedByBuffer[bufnr] then
    return
  end
  hasTypedByBuffer[bufnr] = nil
  local activeMenu = NodeSummonMenu.getActiveNodeSummonMenu()
  if activeMenu and activeMenu.editor.bufnr == bufnr then
    return
  end

  local editor = editorUtils.getActiveEditor()
  if editor.bufnr ~= bufnr then
    return
  end
  local cursor = editorUtils.getCursor(editor)
  local lineText = editorUtils.getLine(editor, cursor.line)
  local trigger = plugin.settings.nodeSearchTrigger
  local start = getTypedTriggerStart({
    lineBeforeCursor = lineText:sub(1, cursor.ch),
    trigger = trigger,
  })
  local triggerFrom = start and { line = cursor.line, ch = start }
  if not triggerFrom or M.isInNonProse(bufnr, cursor) then
    return
  end

  NodeSummonMenu.openNodeSummonMenu({
    plugin = plugin,
    editor = editor,
    triggerFrom = triggerFrom,
    trigger = trigger,
  })
end

local findLinkStart = function(before)
  local opened = findLast(before, LINK_OPENER)
  if not opened then
    return nil
  end
  local typed = before:sub(opened + #LINK_OPENER)
  if typed:find(LINK_CLOSER, 1, true) or typed:find("[|#]") then
    return nil
  end
  return opened + #LINK_OPENER - 1
end

local escapeSnippet = function(text)
  return (text:gsub(SNIPPET_SPECIAL_CHARACTERS, "\\%0"))
end

local getNodeTypeName = function(plugin, file)
  if file.extension ~= MARKDOWN_EXTENSION then
    return nil
  end
  local frontmatter = metadataCache.getFrontmatter(plugin, file)
  local nodeTypeId = frontmatter and frontmatter.nodeTypeId
  local nodeType = nodeTypeId and typeUtils.getNodeTypeById(plugin, nodeTypeId)
  return nodeType and nodeType.name or nil
end

---@param plugin DiscourseGraphPlugin
---@param params lsp.CompletionParams
---@return lsp.CompletionList
function M.complete(plugin, params)
  local emptyList = { isIncomplete = false, items = {} }
  local bufnr = vim.uri_to_bufnr(params.textDocument.uri)
  local line = params.position.line
  local character = params.position.character
  local lineText = vim.api.nvim_buf_get_lines(bufnr, line, line + 1, false)[1]
    or ""
  local start = findLinkStart(lineText:sub(1, character))
  if not start then
    return emptyList
  end

  local linkMaker = fileManager.makeLinkMaker(plugin)
  local useMarkdownLinks = linkMaker.useMarkdownLinks
  local hasCloser = vim.startswith(lineText:sub(character + 1), LINK_CLOSER)
  local closer = hasCloser and "" or LINK_CLOSER
  local replacesCloser = useMarkdownLinks and hasCloser
  local range = {
    start = {
      line = line,
      character = useMarkdownLinks and start - #LINK_OPENER or start,
    },
    ["end"] = {
      line = line,
      character = replacesCloser and character + #LINK_CLOSER or character,
    },
  }
  local sourcePath =
    workspace.toWorkspaceRelativePath(plugin, vim.api.nvim_buf_get_name(bufnr))
  local items = {}
  for _, file in ipairs(workspace.getFiles(plugin)) do
    local linktext = linkMaker.fileToLinktext(file, sourcePath or "")
    local newText = useMarkdownLinks
        and linkMaker.generateMarkdownLink(file, sourcePath or "")
      or linktext .. closer
    table.insert(items, {
      label = linktext,
      kind = COMPLETION_ITEM_KIND_REFERENCE,
      detail = getNodeTypeName(plugin, file),
      filterText = useMarkdownLinks and LINK_OPENER .. linktext or linktext,
      insertTextFormat = INSERT_TEXT_FORMAT_SNIPPET,
      textEdit = { range = range, newText = escapeSnippet(newText) },
    })
  end
  return { isIncomplete = false, items = items }
end

local makeServer = function(plugin)
  local handlers = {
    initialize = function()
      return {
        capabilities = {
          positionEncoding = "utf-8",
          completionProvider = { triggerCharacters = { "[" } },
        },
        serverInfo = { name = M.LSP_CLIENT_NAME },
      }
    end,
    [COMPLETION_METHOD] = function(params)
      return M.complete(plugin, params)
    end,
  }

  return function(dispatchers)
    local isClosing = false
    local requestId = 0
    return {
      request = function(method, params, callback)
        requestId = requestId + 1
        local handler = handlers[method]
        local respond = errors.guard(CONTEXT, function()
          callback(nil, handler and handler(params) or vim.NIL)
        end)
        if method == COMPLETION_METHOD then
          vim.schedule(respond)
        else
          respond()
        end
        return true, requestId
      end,
      notify = function(method)
        if method == "exit" then
          isClosing = true
          dispatchers.on_exit(0, EXIT_SIGNAL)
        end
        return true
      end,
      is_closing = function()
        return isClosing
      end,
      terminate = function()
        isClosing = true
      end,
    }
  end
end

---@param plugin DiscourseGraphPlugin
---@param bufnr integer
---@return integer?
function M.startCompletionSource(plugin, bufnr)
  local clientId = vim.lsp.start({
    name = M.LSP_CLIENT_NAME,
    cmd = makeServer(plugin),
    root_dir = plugin.workspacePath,
  }, { bufnr = bufnr, silent = true })
  if clientId then
    vim.lsp.completion.enable(true, clientId, bufnr, { autotrigger = false })
  end
  return clientId
end

---@param plugin DiscourseGraphPlugin
---@param bufnr integer
function M.attach(plugin, bufnr)
  local group = vim.api.nvim_create_augroup(AUGROUP_PREFIX .. bufnr, {
    clear = true,
  })
  vim.api.nvim_create_autocmd("InsertCharPre", {
    group = group,
    buffer = bufnr,
    callback = function()
      hasTypedByBuffer[bufnr] = true
    end,
  })
  vim.api.nvim_create_autocmd({ "TextChangedI", "TextChangedP" }, {
    group = group,
    buffer = bufnr,
    callback = errors.guard(CONTEXT, function()
      openOnTypedTrigger(plugin, bufnr)
    end),
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = bufnr,
    callback = function()
      hasTypedByBuffer[bufnr] = nil
    end,
  })
  M.startCompletionSource(plugin, bufnr)
end

---@param plugin DiscourseGraphPlugin
function M.unload(plugin)
  NodeSummonMenu.closeNodeSummonMenu()
  local clients = vim.lsp.get_clients({ name = M.LSP_CLIENT_NAME })
  for _, client in ipairs(clients) do
    if client.root_dir == plugin.workspacePath then
      client:stop()
    end
  end
end

return M
