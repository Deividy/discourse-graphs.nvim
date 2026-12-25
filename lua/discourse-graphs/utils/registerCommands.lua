local console = require("discourse-graphs.utils.console")
local constants = require("discourse-graphs.constants")
local editorUtils = require("discourse-graphs.utils.editor")
local errors = require("discourse-graphs.utils.errors")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local jsString = require("discourse-graphs.utils.jsString")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local NodeTypeModal = require("discourse-graphs.components.NodeTypeModal")
local notice = require("discourse-graphs.utils.notice").notice
local pluginRegistry = require("discourse-graphs.plugin")
local picker = require("discourse-graphs.components.picker")
local typeUtils = require("discourse-graphs.utils.typeUtils")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local INFO_NOTICE_MS = 3000
local ERROR_NOTICE_MS = 5000
local MENU_PROMPT = "Discourse Graphs"
local MANIFEST_NAME = "Discourse Graph"
local MARKDOWN_EXTENSION = "md"
local CONVERT_INTO_ID = "convert-into"

---@class ModifyNodeSubmitParams
---@field nodeType DiscourseNode
---@field title string
---@field initialFile? TFile
---@field selectedExistingNode? TFile
---@field relationshipId? string
---@field relationshipTargetFile? TFile

---@class ModifyNodeModalParams
---@field nodeTypes DiscourseNode[]
---@field plugin DiscourseGraphPlugin
---@field onSubmit fun(params: ModifyNodeSubmitParams)
---@field initialTitle? string
---@field initialNodeType? DiscourseNode
---@field initialFile? TFile
---@field currentFile? TFile
---@field disableExistingNodeSearch? boolean
---@field codeContext? CodeContext

---@class DiscourseGraphsCommand
---@field id string
---@field name string
---@field callback fun(plugin: DiscourseGraphPlugin, editor: Editor, argument: string)

local readFrontmatter = function(file)
  return frontmatterUtils.getFrontmatter(file) or {}
end

local toNonEmptyString = function(value)
  if type(value) == "string" and value ~= "" then
    return value
  end
  return nil
end

local isTruthy = function(value)
  local isNotANumber = value ~= value
  return value ~= nil
    and value ~= vim.NIL
    and value ~= false
    and value ~= 0
    and value ~= ""
    and not isNotANumber
end

local needActiveFile = function(plugin, editor)
  local file = workspace.getActiveFile(plugin, editor.bufnr)
  if not file then
    notice("No file is open", INFO_NOTICE_MS)
  end
  return file
end

local isSyncModeEnabled = function(plugin)
  if plugin.settings.syncModeEnabled == true then
    return true
  end
  notice("Sync mode is not enabled", INFO_NOTICE_MS)
  return false
end

---@param plugin DiscourseGraphPlugin
---@param editor? Editor
---@return fun(params: ModifyNodeSubmitParams): boolean
function M.createModifyNodeModalSubmitHandler(plugin, editor)
  return function(params)
    local addRelationIfRequested = lazyRequire.need(
      "components.canvas.utils.relationJsonUtils"
    ).addRelationIfRequested
    local relationParams = {
      relationshipId = params.relationshipId,
      relationshipTargetFile = params.relationshipTargetFile,
    }

    local selectedExistingNode = params.selectedExistingNode
    if selectedExistingNode then
      if editor and editorUtils.canReplaceSelection(editor) then
        editorUtils.replaceSelection(
          editor,
          string.format("[[%s]]", selectedExistingNode.basename)
        )
      end
      addRelationIfRequested(plugin, selectedExistingNode, relationParams)
      return true
    end

    local createNode = lazyRequire.need("utils.createNode")
    local newFile = createNode.createDiscourseNode({
      plugin = plugin,
      nodeType = params.nodeType,
      text = params.title,
      editor = editor,
    })
    if not newFile then
      return false
    end
    addRelationIfRequested(plugin, newFile, relationParams)
    return true
  end
end

local openModifyNodeModal = function(params)
  lazyRequire.need("components.ModifyNodeModal").open(params)
end

local getCodeFile = function(plugin, editor)
  local file = workspace.getActiveFile(plugin, editor.bufnr)
  local isCode = file
    and vim.bo[editor.bufnr].buftype == ""
    and lazyRequire.need("utils.codeReferences").isCodeFile(file)
  return isCode and file or nil
end

local openConvertCodeToNodeModal = function(params)
  lazyRequire.need("utils.codeReferences").openConvertCodeToNodeModal(params)
end

local needActiveNodeFile = function(plugin, editor)
  local codeFile = getCodeFile(plugin, editor)
  local note = codeFile
    and lazyRequire
      .need("utils.codeReferences")
      .getNodeAtCursor(plugin, editor, codeFile)
  return note or needActiveFile(plugin, editor)
end

local createDiscourseNode = function(plugin, editor)
  local codeFile = getCodeFile(plugin, editor)
  if codeFile then
    openConvertCodeToNodeModal({
      plugin = plugin,
      editor = editor,
      file = codeFile,
    })
    return
  end
  local selectedText =
    toNonEmptyString(jsString.trim(editorUtils.getSelection(editor)))
  openModifyNodeModal({
    nodeTypes = plugin.settings.nodeTypes,
    plugin = plugin,
    currentFile = workspace.getActiveFile(plugin, editor.bufnr),
    initialTitle = selectedText,
    onSubmit = M.createModifyNodeModalSubmitHandler(plugin, editor),
  })
end

local isAlreadyDiscourseNode = function(plugin, file)
  local fileNodeTypeId = toNonEmptyString(readFrontmatter(file).nodeTypeId)
  return fileNodeTypeId ~= nil
    and typeUtils.getNodeTypeById(plugin, fileNodeTypeId) ~= nil
end

local openConvertPageModal = function(plugin, file, initialNodeType)
  openModifyNodeModal({
    nodeTypes = plugin.settings.nodeTypes,
    plugin = plugin,
    initialTitle = file.basename,
    initialNodeType = initialNodeType,
    disableExistingNodeSearch = true,
    describeResult = function(nodeType, title)
      return lazyRequire.need("utils.createNode").describeConversion({
        plugin = plugin,
        file = file,
        nodeType = nodeType,
        title = title,
      })
    end,
    onSubmit = function(params)
      return lazyRequire.need("utils.createNode").convertPageToDiscourseNode({
        plugin = plugin,
        file = file,
        nodeType = params.nodeType,
        title = params.title,
      })
    end,
  })
end

local convertCurrentPageToDiscourseNode = function(plugin, editor)
  local file = needActiveFile(plugin, editor)
  if not file then
    return
  end
  if file.extension:lower() ~= MARKDOWN_EXTENSION then
    openConvertCodeToNodeModal({
      plugin = plugin,
      editor = editor,
      file = file,
      initialTitle = file.basename,
      isWholeFile = true,
    })
    return
  end
  if isAlreadyDiscourseNode(plugin, file) then
    notice("Current page is already a discourse node", INFO_NOTICE_MS)
    return
  end

  openConvertPageModal(plugin, file)
end

local toArgumentFile = function(plugin, editor, argument)
  if argument == "" then
    return workspace.getActiveFile(plugin, editor.bufnr)
  end
  local path = vim.fn.fnamemodify(vim.fn.expand(argument), ":p")
  return workspace.getFileByPath(plugin, path)
    or workspace.getFileByPath(plugin, argument)
end

local convertInto = function(plugin, editor, argument)
  local file = toArgumentFile(plugin, editor, argument)
  if not file then
    return
  end
  local editorMenuUtils = lazyRequire.need("utils.editorMenuUtils")
  local isImage = editorMenuUtils.isImageFile(file)
  if not isImage and isAlreadyDiscourseNode(plugin, file) then
    return
  end
  local isCode = not isImage and file.extension:lower() ~= MARKDOWN_EXTENSION
  NodeTypeModal.open(plugin, function(nodeType)
    if isCode then
      openConvertCodeToNodeModal({
        plugin = plugin,
        editor = editor,
        file = file,
        initialTitle = file.basename,
        initialNodeType = nodeType,
        isWholeFile = true,
      })
      return
    end
    if not isImage then
      openConvertPageModal(plugin, file, nodeType)
      return
    end
    editorMenuUtils.openConvertImageToNodeModal({
      plugin = plugin,
      imageFile = file,
      initialNodeType = nodeType,
      disableExistingNodeSearch = true,
    })
  end)
end

local turnIntoDiscourseNode = function(plugin, editor)
  local selection = editorUtils.getSelection(editor)
  if selection == "" then
    notice("Select some text first", INFO_NOTICE_MS)
    return
  end
  local codeFile = getCodeFile(plugin, editor)
  NodeTypeModal.open(plugin, function(nodeType)
    if codeFile then
      openConvertCodeToNodeModal({
        plugin = plugin,
        editor = editor,
        file = codeFile,
        initialNodeType = nodeType,
      })
      return
    end
    openModifyNodeModal({
      nodeTypes = plugin.settings.nodeTypes,
      plugin = plugin,
      initialTitle = jsString.trim(selection),
      initialNodeType = nodeType,
      currentFile = workspace.getActiveFile(plugin, editor.bufnr),
      onSubmit = M.createModifyNodeModalSubmitHandler(plugin, editor),
    })
  end)
end

local modifyDiscourseNode = function(plugin, editor)
  local file = needActiveNodeFile(plugin, editor)
  if not file then
    return
  end
  local nodeTypeId = toNonEmptyString(readFrontmatter(file).nodeTypeId)
  if not nodeTypeId then
    notice("Not a discourse node (no nodeTypeId)", INFO_NOTICE_MS)
    return
  end

  openModifyNodeModal({
    nodeTypes = plugin.settings.nodeTypes,
    plugin = plugin,
    initialFile = file,
    initialNodeType = typeUtils.getNodeTypeById(plugin, nodeTypeId),
    disableExistingNodeSearch = true,
    onSubmit = function(params)
      return lazyRequire.need("utils.createNode").modifyDiscourseNode({
        plugin = plugin,
        file = file,
        nodeType = params.nodeType,
        title = params.title,
      })
    end,
  })
end

local refreshImportedNodes = function(plugin)
  if not isSyncModeEnabled(plugin) then
    return
  end
  local importNodes = lazyRequire.need("utils.importNodes")
  importNodes.refreshAllImportedFiles(plugin, function(err, result)
    if err then
      notice(
        string.format("Refresh failed: %s", errors.message(err)),
        ERROR_NOTICE_MS,
        vim.log.levels.ERROR
      )
      console.error("Refresh failed:", err)
      return
    end
    if result.failed > 0 then
      notice(
        string.format(
          "Refresh completed with some issues:\n"
            .. "%d file(s) refreshed successfully\n%d file(s) failed",
          result.success,
          result.failed
        ),
        ERROR_NOTICE_MS,
        vim.log.levels.WARN
      )
      if #(result.errors or {}) > 0 then
        console.error("Refresh errors:", result.errors)
      end
      return
    end
    if result.success > 0 then
      notice(
        string.format(
          "Successfully refreshed %d imported node(s)",
          result.success
        ),
        INFO_NOTICE_MS
      )
      return
    end
    notice("No imported files found to refresh", INFO_NOTICE_MS)
  end)
end

local syncNodes = function(plugin, deletesOrphans)
  local sync = lazyRequire.need("utils.syncDgNodesToSupabase")
  local options = { deletesOrphans = deletesOrphans }
  sync.syncAllNodesAndRelations(plugin, options, function(err)
    if err then
      notice(
        string.format("Sync failed: %s", errors.message(err)),
        ERROR_NOTICE_MS,
        vim.log.levels.ERROR
      )
      console.error("Manual sync failed:", err)
      return
    end
    notice("Discourse nodes synced successfully", INFO_NOTICE_MS)
  end)
end

local cleanupAndSyncNodes = function(plugin)
  local sync = lazyRequire.need("utils.syncDgNodesToSupabase")
  sync.cleanupOrphanedNodes(plugin, function(err)
    if err then
      notice(
        string.format("Sync failed: %s", errors.message(err)),
        ERROR_NOTICE_MS,
        vim.log.levels.ERROR
      )
      return
    end
    syncNodes(plugin, true)
  end)
end

local syncDiscourseNodesToSupabase = function(plugin)
  if not isSyncModeEnabled(plugin) then
    return
  end
  local sync = lazyRequire.need("utils.syncDgNodesToSupabase")
  sync.findOrphanedNodes(plugin, function(err, orphanedNodeIds)
    if err or #orphanedNodeIds == 0 then
      syncNodes(plugin, false)
      return
    end
    picker.confirm({
      title = "Sync discourse nodes to Supabase",
      message = string.format(
        "%d node(s) in the database are not in this folder. "
          .. "Delete them, and the relations and types that are gone, "
          .. "from the database?",
        #orphanedNodeIds
      ),
      confirmLabel = "Delete",
      cancelLabel = "Keep",
    }, function()
      cleanupAndSyncNodes(plugin)
    end, function()
      syncNodes(plugin, false)
    end)
  end)
end

local publishDiscourseNode = function(plugin, editor)
  if not isSyncModeEnabled(plugin) then
    return
  end
  local file = needActiveNodeFile(plugin, editor)
  if not file then
    return
  end

  local frontmatter = readFrontmatter(file)
  if not isTruthy(frontmatter.nodeTypeId) then
    notice("Not a discourse node (no nodeTypeId)", INFO_NOTICE_MS)
    return
  end
  if isTruthy(frontmatter.importedFromRid) then
    notice("Imported nodes cannot be published", INFO_NOTICE_MS)
    return
  end
  if not isTruthy(frontmatter.nodeInstanceId) then
    notice("Please sync the node first")
    return
  end
  lazyRequire
    .need("utils.publishGroupSelection")
    .openPublishGroupPicker({ plugin = plugin, file = file })
end

local setTldrawViewState = function(viewType)
  return function(plugin, editor)
    local file = needActiveFile(plugin, editor)
    if not file then
      return
    end
    local TldrawView = lazyRequire.need("components.canvas.TldrawView")
    if not TldrawView.isCanvasFile(file) then
      notice(
        lazyRequire.need("components.canvas.utils.tldraw").NOT_A_CANVAS_MESSAGE,
        INFO_NOTICE_MS
      )
      return
    end
    TldrawView.setViewState({
      plugin = plugin,
      file = file,
      type = viewType,
    })
  end
end

local callWithPlugin = function(moduleName, functionName)
  return function(plugin)
    lazyRequire.need(moduleName)[functionName](plugin)
  end
end

local callWithEditor = function(moduleName, functionName)
  return function(plugin, editor)
    lazyRequire.need(moduleName)[functionName]({
      plugin = plugin,
      editor = editor,
      file = workspace.getActiveFile(plugin, editor.bufnr),
    })
  end
end

local callWithWritableEditor = function(moduleName, functionName)
  local call = callWithEditor(moduleName, functionName)
  return function(plugin, editor)
    if not vim.bo[editor.bufnr].modifiable then
      notice("This buffer cannot be changed", INFO_NOTICE_MS)
      return
    end
    call(plugin, editor)
  end
end

local addRelation = function(plugin, editor)
  local codeFile = getCodeFile(plugin, editor)
  local note = codeFile and needActiveNodeFile(plugin, editor)
  lazyRequire.need("components.RelationshipSection").openAddRelationship({
    plugin = plugin,
    editor = editor,
    file = note or workspace.getActiveFile(plugin, editor.bufnr),
  })
end

local createBaseForNodeType = function(plugin)
  local baseForNodeType = lazyRequire.need("utils.baseForNodeType")
  baseForNodeType.selectNodeType(plugin, function(nodeType)
    baseForNodeType.createBaseForNodeType(plugin, nodeType)
  end)
end

---@type DiscourseGraphsCommand[]
M.COMMANDS = {
  {
    id = "create-discourse-node",
    name = "Create discourse node",
    callback = createDiscourseNode,
  },
  {
    id = "convert-current-page-to-discourse-node",
    name = "Convert current page to discourse node",
    callback = convertCurrentPageToDiscourseNode,
  },
  {
    id = "bulk-identify-discourse-nodes",
    name = "Bulk identify discourse nodes",
    callback = callWithPlugin(
      "components.BulkIdentifyDiscourseNodesModal",
      "open"
    ),
  },
  {
    id = "open-node-search",
    name = "Open node search",
    callback = callWithEditor("components.NodeSearchModal", "open"),
  },
  {
    id = "import-nodes-from-another-space",
    name = "Import nodes from another space",
    callback = function(plugin)
      if not isSyncModeEnabled(plugin) then
        return
      end
      lazyRequire.need("components.ImportNodesModal").open(plugin)
    end,
  },
  {
    id = "refresh-imported-nodes",
    name = "Fetch latest content from imported nodes",
    callback = refreshImportedNodes,
  },
  {
    id = "export-dg-schema",
    name = "Export discourse graph schema",
    callback = callWithPlugin(
      "components.ExportSpecsModal",
      "openExportSpecsModal"
    ),
  },
  {
    id = "import-dg-schema",
    name = "Import discourse graph schema",
    callback = callWithPlugin(
      "components.ImportSpecsModal",
      "openImportSpecsModal"
    ),
  },
  {
    id = "toggle-discourse-context",
    name = "Toggle discourse context",
    callback = callWithPlugin(
      "components.DiscourseContextView",
      "toggleDiscourseContextView"
    ),
  },
  {
    id = "send-feedback",
    name = "Send feedback",
    callback = callWithPlugin("components.FeedbackModal", "open"),
  },
  {
    id = "open-discourse-graph-settings",
    name = "Open Discourse Graphs settings",
    callback = callWithPlugin("components.Settings", "open"),
  },
  {
    id = "switch-to-tldraw-edit",
    name = "Switch to discourse markdown edit",
    callback = setTldrawViewState(constants.VIEW_TYPE_MARKDOWN),
  },
  {
    id = "switch-to-tldraw-preview",
    name = "Switch to Discourse Graph canvas view",
    callback = setTldrawViewState(constants.VIEW_TYPE_TLDRAW_DG_PREVIEW),
  },
  {
    id = "create-discourse-graph-canvas",
    name = "Create new Discourse Graph canvas",
    callback = callWithPlugin("components.canvas.utils.tldraw", "createCanvas"),
  },
  {
    id = "sync-discourse-nodes-to-supabase",
    name = "Sync discourse nodes to Supabase",
    callback = syncDiscourseNodesToSupabase,
  },
  {
    id = "create-base-for-node-type",
    name = "Create Base view for node type",
    callback = createBaseForNodeType,
  },
  {
    id = "publish-discourse-node",
    name = "Publish current node to lab space",
    callback = publishDiscourseNode,
  },
  {
    id = CONVERT_INTO_ID,
    name = "Convert into",
    callback = convertInto,
  },
  {
    id = "turn-into-discourse-node",
    name = "Turn into discourse node",
    callback = turnIntoDiscourseNode,
  },
  {
    id = "convert-to-node",
    name = "Convert to node",
    callback = callWithEditor(
      "utils.editorMenuUtils",
      "convertImageEmbedAtCursor"
    ),
  },
  {
    id = "modify-discourse-node",
    name = "Modify discourse node",
    callback = modifyDiscourseNode,
  },
  {
    id = "create-node-from-tag",
    name = "Create discourse node from tagged line",
    callback = callWithEditor(
      "utils.tagNodeHandler",
      "createNodeFromTagAtCursor"
    ),
  },
  {
    id = "insert-node-tag",
    name = "Insert node tag",
    callback = callWithWritableEditor("components.NodeTagSuggestModal", "open"),
  },
  {
    id = "insert-node-link",
    name = "Search for a node and insert a link to it",
    callback = callWithWritableEditor("components.NodeSummonMenu", "open"),
  },
  {
    id = "add-relation",
    name = "Add a new relation",
    callback = addRelation,
  },
  {
    id = "open-discourse-context-popover",
    name = "Open discourse context for the link under the cursor",
    callback = callWithEditor("components.DiscourseContextPopover", "open"),
  },
  {
    id = "show-help-menu",
    name = "Discourse Graph help menu",
    callback = callWithPlugin("utils.helpMenu", "showHelpMenu"),
  },
  {
    id = "add-discourse-node-to-canvas",
    name = "Add discourse node to canvas",
    callback = callWithEditor(
      "components.canvas.TldrawView",
      "addDiscourseNode"
    ),
  },
  {
    id = "add-discourse-relation-to-canvas",
    name = "Add discourse relation to canvas",
    callback = callWithEditor(
      "components.canvas.TldrawView",
      "addDiscourseRelation"
    ),
  },
  {
    id = "open-canvas-visual-view",
    name = "Open canvas visual view",
    callback = callWithEditor("components.canvas.TldrawView", "openVisualView"),
  },
  {
    id = "open-graph-view",
    name = "Open graph view",
    callback = callWithPlugin("components.graphView", "open"),
  },
  {
    id = "export-json-ld",
    name = "Export JSON-LD (Experimental)",
    callback = callWithPlugin("utils.jsonld", "exportJsonLd"),
  },
}

---@param id string
---@return DiscourseGraphsCommand?
function M.findCommand(id)
  for _, command in ipairs(M.COMMANDS) do
    if command.id == id then
      return command
    end
  end
  return nil
end

local runWithPlugin = function(command, commandOptions, argument)
  local editor = editorUtils.fromCommand(commandOptions)
  local plugin, pluginError = pluginRegistry.getPlugin(editor.bufnr)
  if not plugin then
    error(pluginError, 0)
  end
  require("discourse-graphs").enable(plugin)
  command.callback(plugin, editor, argument or "")
end

local printCommands = function()
  local lines = {}
  for _, command in ipairs(M.COMMANDS) do
    table.insert(lines, string.format("%s\t%s", command.id, command.name))
  end
  print(table.concat(lines, "\n"))
end

local showCommandMenu = function(commandOptions)
  local hasUi = #vim.api.nvim_list_uis() > 0
  if not hasUi then
    printCommands()
    return
  end
  vim.ui.select(M.COMMANDS, {
    prompt = MENU_PROMPT,
    format_item = function(command)
      return string.format("%s: %s", MANIFEST_NAME, command.name)
    end,
  }, function(command)
    if command then
      errors.guard(command.name, runWithPlugin)(command, commandOptions)
    end
  end)
end

---@param commandOptions vim.api.keyset.create_user_command.command_args
function M.runCommand(commandOptions)
  local arguments = vim.trim(commandOptions.args or "")
  local id, argument = arguments:match("^(%S*)%s*(.*)$")
  if id == "" then
    showCommandMenu(commandOptions)
    return
  end

  local command = M.findCommand(id)
  if not command then
    notice(
      string.format("Unknown Discourse Graphs command: %s", id),
      ERROR_NOTICE_MS,
      vim.log.levels.ERROR
    )
    return
  end
  errors.guard(command.name, runWithPlugin)(command, commandOptions, argument)
end

---@param argLead string
---@param commandLine? string
---@return string[]
function M.complete(argLead, commandLine)
  if (commandLine or ""):match("%s" .. vim.pesc(CONVERT_INTO_ID) .. "%s") then
    return vim.fn.getcompletion(argLead, "file")
  end
  local ids = {}
  for _, command in ipairs(M.COMMANDS) do
    if vim.startswith(command.id, argLead) then
      table.insert(ids, command.id)
    end
  end
  return ids
end

return M
