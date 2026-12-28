local helpers = dofile("tests/helpers.lua")
local date = require("discourse-graphs.lib.date")
local GeneralSettings = require("discourse-graphs.settings.GeneralSettings")
local json = require("discourse-graphs.lib.json")
local NodeTypeSettings = require("discourse-graphs.settings.NodeTypeSettings")
local pluginRegistry = require("discourse-graphs.plugin")
local Settings = require("discourse-graphs.settings.Settings")
local workspace = require("discourse-graphs.host.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      vim.g.discourse_graphs = { picker = "select" }
    end,
    post_case = helpers.cleanup,
  },
})

local CLAIM_ID = "node_Hq8-mPz4RtUe1WsXoK6Jv"
local ISSUE_ID = "node_Tg4Rb2Ne_9WxLd7ZkF0Hs"
local SUPPORTS_ID = "relation_Av7QpX2mKe9TzLw4NcR0b"
local IMPORTED_RID = "orn:obsidian.schema:otherworkspace/remote"
local CONFIRM = 1
local CANCEL = 2

local readData = function(plugin)
  local data =
    assert(workspace.readJson(workspace.getDataFilePath(plugin.workspacePath)))
  local own =
    workspace.readJson(workspace.getLocalDataFilePath(plugin.workspacePath))
  for _, key in ipairs(json.keys(own)) do
    data[key] = own[key]
  end
  return data
end

local findBy = function(items, key, value)
  for _, item in ipairs(items) do
    if item[key] == value then
      return item
    end
  end
  return nil
end

local getChangedKeys = function(before, after)
  local changed = {}
  for _, key in ipairs(json.keys(after)) do
    if json.encode(before[key]) ~= json.encode(after[key]) then
      table.insert(changed, key)
    end
  end
  return changed
end

local activate = function(pattern)
  helpers.gotoLine(pattern)
  helpers.press("<CR>")
end

local readText = function(plugin)
  return helpers.readFile(workspace.getDataFilePath(plugin.workspacePath))
end

local waitForNextMillisecond = function()
  local now = date.now()
  vim.wait(20, function()
    return date.now() > now
  end, 1)
end

local addImportedSchema = function(plugin)
  pluginRegistry.saveSettings(plugin, function(settings)
    table.insert(
      settings.relationTypes,
      json.object({
        id = "relation_remote",
        label = "refines",
        complement = "is refined by",
        color = "blue",
        created = 1,
        modified = 1,
        importedFromRid = IMPORTED_RID,
        status = "provisional",
      })
    )
    table.insert(
      settings.discourseRelations,
      json.object({
        id = "rel3_remote",
        sourceId = CLAIM_ID,
        destinationId = CLAIM_ID,
        relationshipTypeId = "relation_remote",
        created = 1,
        modified = 1,
        importedFromRid = IMPORTED_RID,
        status = "provisional",
      })
    )
  end)
end

T["settings view: general settings have upstream's names"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  Settings.open(plugin)
  eq(vim.api.nvim_buf_get_name(0), "discourse-graphs://settings")
  eq(vim.bo.modifiable, false)
  eq(helpers.getLines()[1], "Discourse Graphs settings  0.2.3")
  eq(
    helpers.getLines()[2],
    "[General]   Node types    Relation types    Discourse relations "
  )
  for _, name in ipairs({
    "Show IDs in frontmatter",
    "Default discourse nodes folder path",
    "Canvas folder path",
    "Node tag hotkey",
    "Node search trigger",
    "Export discourse graph schema",
    "Show discourse context overlay",
    "Show help menu icon in status bar",
    "(BETA) Sync mode",
  }) do
    eq({ name, helpers.hasLine("  " .. name) }, { name, true })
  end
  eq(helpers.hasLine("Key to press in insert mode"), true)
  eq(helpers.hasLine("Username"), false)
  eq(helpers.hasLine("Group management"), false)
end

T["settings view: a toggle is saved at once, silently"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  pluginRegistry.saveSettings(plugin, function(settings)
    settings.username = "Ada"
  end)
  local before = readData(plugin)
  Settings.open(plugin)
  local notices = helpers.captureNotices(function()
    activate("Show help menu icon in status bar")
  end)

  eq(notices, {})
  eq(vim.bo.buftype, "nofile")
  eq(vim.bo.modified, false)
  eq(helpers.hasLine("  Show help menu icon in status bar       [x]"), true)
  local after = readData(plugin)
  eq(getChangedKeys(before, after), { "showHelpMenuStatusBarIcon" })
  eq(after.showHelpMenuStatusBarIcon, true)
  eq(after.spacePassword, nil)
  eq(after.futureSetting.ratio, 0.25)
end

T["settings view: a folder is trimmed, a hotkey is one key"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  Settings.open(plugin)
  local shown =
    helpers.answerInputWith({ "  Nodes/Inbox  ", "\\#", "", "a😀", "😀" })
  activate("Default discourse nodes folder path")
  eq(shown[1], {
    prompt = "Default discourse nodes folder path: ",
    default = "DiscourseGraph",
  })
  eq(readData(plugin).nodesFolderPath, "Nodes/Inbox")

  local notices = helpers.captureNotices(function()
    activate("Node tag hotkey")
    eq(readData(plugin).nodeTagHotkey, "#")
    activate("Node tag hotkey")
    eq(readData(plugin).nodeTagHotkey, "")
    activate("Node tag hotkey")
    activate("Node tag hotkey")
  end)
  eq(readData(plugin).nodeTagHotkey, "a")
  eq(notices, {})
end

T["settings view: an invalid search trigger is not saved"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  Settings.open(plugin)
  helpers.answerInputWith({ "a b", "@@" })
  local before = readText(plugin)
  local notices = helpers.captureNotices(function()
    activate("Node search trigger")
  end)
  eq(#notices, 1)
  eq(readText(plugin), before)
  activate("Node search trigger")
  eq(readData(plugin).nodeSearchTrigger, "@@")
end

T["settings view: ten folders are suggested, or those that match"] = function()
  local plugin = helpers.getPlugin(helpers.makeEmptyWorkspace())
  for index = 0, 11 do
    vim.fn.mkdir(
      string.format("%s/Zone %02d/Sub", plugin.workspacePath, index),
      "p"
    )
  end
  vim.fn.mkdir(plugin.workspacePath .. "/ACHADOS É", "p")
  local all = GeneralSettings.getFilteredFolders(plugin, " ")
  eq(#all, 10)
  eq({ all[1], all[2], all[3] }, { "ACHADOS É", "Zone 00", "Zone 00/Sub" })
  eq(GeneralSettings.getFilteredFolders(plugin, "dos é"), { "ACHADOS É" })
  eq(#GeneralSettings.getFilteredFolders(plugin, "SUB"), 10)

  helpers.answerInputWith({ false })
  GeneralSettings.askFolder(
    { plugin = plugin, prompt = "Folder: ", value = "" },
    function() end
  )
  eq(
    vim.fn.getcompletion(
      "zone 11",
      "customlist,v:lua.require'discourse-graphs.settings"
        .. ".GeneralSettings'.completeFolder"
    ),
    { "Zone 11", "Zone 11/Sub" }
  )
end

T["settings view: sync mode starts at once, a username is sent"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local started, usernames = 0, {}
  helpers.standIn("sync.syncDgNodesToSupabase", {
    initializeSupabaseSync = function(startedPlugin, callback)
      eq(readData(startedPlugin).syncModeEnabled, true)
      started = started + 1
      callback(nil)
    end,
  })
  helpers.standIn("sync.syncMode", { unload = function() end })
  helpers.standIn("sync.supabaseContext", {
    updateUsername = function(_, username, callback)
      table.insert(usernames, username)
      callback("offline")
    end,
    unload = function() end,
  })
  Settings.open(plugin)
  eq(
    helpers.captureNotices(function()
      activate("(BETA) Sync mode")
    end),
    {
      "Set supabaseUrl, supabasePublishableKey, nextApiRoot in the discourse-graphs config to use sync features",
    }
  )
  eq(readData(plugin).syncModeEnabled, false)
  vim.g.discourse_graphs = {
    supabaseUrl = "http://127.0.0.1:1",
    supabasePublishableKey = "local",
    nextApiRoot = "http://127.0.0.1:1/api",
  }
  require("discourse-graphs.config").setup({})
  eq(
    helpers.captureNotices(function()
      activate("(BETA) Sync mode")
    end),
    { "Sync mode initialized successfully" }
  )
  eq(started, 1)
  local groupRow = "  Group management                        <Manage groups>"
  eq(helpers.hasLine(groupRow), true)

  helpers.answerInputWith({ "Ada", true })
  local notices = helpers.captureNotices(function()
    activate("  Username")
    activate("  Username")
  end)
  eq(notices, {})
  eq(usernames, { "Ada", "Ada" })
  eq(readData(plugin).username, "Ada")

  activate("(BETA) Sync mode")
  eq(helpers.hasLine("  Username"), false)
  eq(started, 1)
end

T["settings view: the tabs are reached by number and by tab"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  Settings.open(plugin)
  helpers.press("2")
  eq(helpers.hasLine("[Node types]"), true)
  helpers.press("<Tab>")
  eq(helpers.hasLine("[Relation types]"), true)
  helpers.press("<Tab>")
  helpers.press("<Tab>")
  eq(helpers.hasLine("[General]"), true)
  helpers.press("<S-Tab>")
  eq(helpers.hasLine("[Discourse relations]"), true)
end

T["settings view: a node type is added with upstream's shape"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  Settings.open(plugin, "nodeTypes")
  local countWhenAsked = {}
  local answers = { "Hypothesis", "HYP - {content}" }
  local prompts = {}
  vim.ui.input = function(options, onSubmit)
    waitForNextMillisecond()
    table.insert(prompts, options.prompt)
    table.insert(countWhenAsked, #readData(plugin).nodeTypes)
    onSubmit(table.remove(answers, 1))
  end
  helpers.press("a")
  eq(prompts, { "Name: ", "Format (e.g., CLM - {content}): " })
  eq(countWhenAsked, { 5, 5 })
  eq(helpers.hasLine("▾ Hypothesis"), true)

  local saved = readData(plugin).nodeTypes
  eq(#saved, 6)
  eq(json.keys(saved[6]), {
    "id",
    "name",
    "format",
    "template",
    "tag",
    "color",
    "created",
    "modified",
  })
  eq(saved[6].id:match("^node_") ~= nil, true)
  eq({ saved[6].name, saved[6].format, saved[6].color }, {
    "Hypothesis",
    "HYP - {content}",
    "#808080",
  })
  eq(saved[6].modified > saved[6].created, true)
end

T["settings view: an invalid node type is shown, not saved"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local before = readText(plugin)
  Settings.open(plugin, "nodeTypes")
  helpers.answerInputWith({ "", "FRS - content", "Claim", "has space", "ç" })
  local notices = helpers.captureNotices(function()
    helpers.press("a")
    eq(helpers.hasLine("Name is required"), true)
    eq(helpers.hasLine('Format must include the placeholder "{content}"'), true)
    activate("      Name")
    eq(helpers.hasLine("Name must be unique"), true)

    activate("▸ Claim")
    eq(helpers.hasLine("Name must be unique"), false)
    eq(helpers.hasLine("      Edit node type"), true)
    activate("Node tag")
    eq(helpers.hasLine("Tag cannot contain spaces"), true)
    activate("Node tag")
    eq(helpers.hasLine("Tag contains invalid character: ç."), true)
  end)
  eq(notices, {})
  eq(readText(plugin), before)
end

T["settings view: one invalid field keeps the others unsaved"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  pluginRegistry.saveSettings(plugin, function(settings)
    findBy(settings.nodeTypes, "id", CLAIM_ID).format = "CLM"
  end)
  local before = readText(plugin)
  Settings.open(plugin, "nodeTypes")
  activate("▸ Claim")
  activate("Key image")
  eq(readText(plugin), before)
  eq(helpers.hasLine('Format must include the placeholder "{content}"'), true)

  helpers.answerInputWith({ "CLM - {content}" })
  activate("      Format")
  local claim = findBy(readData(plugin).nodeTypes, "id", CLAIM_ID)
  eq({ claim.format, claim.keyImage }, { "CLM - {content}", true })
end

T["settings view: a node type field is saved, its date moves"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local before = readData(plugin)
  local getClaim = function()
    return findBy(readData(plugin).nodeTypes, "id", CLAIM_ID)
  end
  Settings.open(plugin, "nodeTypes")
  activate("▸ Claim")
  helpers.answerInputWith({ "An assertion", "#12", "#12AB34", " Nodes " })
  local shown = helpers.answerSelectWith({ "Question" })
  activate("      Description")
  eq(getClaim().description, "An assertion")
  activate("      Color")
  eq(getClaim().color, "#12ab34")
  eq(helpers.hasLine("Color               ● #12ab34"), true)
  activate("      Template")
  eq(getClaim().template, "Question")
  activate("Folder path")
  eq(getClaim().folderPath, " Nodes ")
  activate("Key image")
  eq(getClaim().keyImage, true)
  eq(shown[1].labels, {
    "No template",
    "Claim",
    "Question",
    "Import template from groups...",
  })

  local after = readData(plugin)
  eq(getChangedKeys(before, after), { "nodeTypes" })
  local modified = findBy(before.nodeTypes, "id", CLAIM_ID).modified
  eq(getClaim().modified > modified, true)
  eq(
    json.encode(findBy(after.nodeTypes, "id", ISSUE_ID)),
    json.encode(findBy(before.nodeTypes, "id", ISSUE_ID))
  )

  helpers.answerInputWith({ true })
  local unchanged = readText(plugin)
  waitForNextMillisecond()
  activate("      Name")
  eq(readText(plugin), unchanged)
end

T["settings view: an edit keeps what another writer saved"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  Settings.open(plugin, "nodeTypes")
  activate("▸ Claim")
  pluginRegistry.saveSettings(plugin, function(settings)
    findBy(settings.nodeTypes, "id", CLAIM_ID).template = "Question"
  end)
  activate("Key image")
  local claim = findBy(readData(plugin).nodeTypes, "id", CLAIM_ID)
  eq({ claim.template, claim.keyImage }, { "Question", true })
end

T["settings view: an imported node type is read only"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  pluginRegistry.saveSettings(plugin, function(settings)
    local issue = findBy(settings.nodeTypes, "id", ISSUE_ID)
    issue.importedFromRid = IMPORTED_RID
  end)
  local before = readText(plugin)
  Settings.open(plugin, "nodeTypes")
  helpers.answerConfirmWith(CONFIRM)
  local notices = helpers.captureNotices(function()
    helpers.gotoLine("▸ Issue")
    helpers.press("d")
    activate("▸ Issue")
    activate("Key image")
    helpers.press("d")
  end)
  eq(helpers.hasLine("[Read only] Imported from "), true)
  eq(notices, {})
  eq(readText(plugin), before)
end

T["settings view: a shared template is previewed, then imported"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  plugin.settings.syncModeEnabled = true
  local deliver
  helpers.standIn("templates.templateImport", {
    fetchTemplateImportCandidates = function(params, callback)
      eq(params.nodeTypeName, "Claim")
      deliver = callback
    end,
  })
  Settings.open(plugin, "nodeTypes")
  activate("▸ Claim")
  helpers.answerSelectWith({ "Import template from groups..." })
  activate("      Template")
  eq(helpers.hasLine("Loading shared templates..."), true)
  eq(helpers.hasLine("Select a shared template to preview its content."), true)
  deliver(nil, {
    {
      id = 1,
      templateName = "Blank",
      templateContent = " \n",
      spaceName = "Lab",
      authorName = "Ada",
    },
    {
      id = 2,
      templateName = "Rich",
      templateContent = "## Evidence\n\n- one\n",
      spaceName = "Lab",
    },
  })
  eq(helpers.hasLine("  (x) Blank.md"), true)
  eq(helpers.hasLine("This template is empty."), true)
  eq(helpers.hasLine("      Lab - unknown"), true)
  activate("( ) Rich.md")
  eq(helpers.hasLine("## Evidence"), true)
  eq(helpers.hasLine("Imports a copy to templates and auto-renames"), true)
  local notices = helpers.captureNotices(function()
    activate("<Import & use>")
  end)
  local template = findBy(readData(plugin).nodeTypes, "id", CLAIM_ID).template
  eq(notices, { string.format('Imported and selected "%s.md"', template) })
  eq(
    helpers.readFile(
      string.format("%s/templates/%s.md", plugin.workspacePath, template)
    ),
    "## Evidence\n\n- one\n"
  )
  eq(vim.api.nvim_buf_get_name(0), "discourse-graphs://settings")
end

T["settings view: a failed template import says why"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  plugin.settings.syncModeEnabled = true
  local templates = require("discourse-graphs.templates.templates")
  local original = templates.createTemplateFileWithUniqueName
  MiniTest.finally(function()
    templates.createTemplateFileWithUniqueName = original
  end)
  templates.createTemplateFileWithUniqueName = function()
    error("disk full", 0)
  end
  helpers.standIn("templates.templateImport", {
    fetchTemplateImportCandidates = function(_, callback)
      callback(nil, {
        { id = 1, templateName = "A", templateContent = "", spaceName = "Lab" },
      })
    end,
  })
  Settings.open(plugin, "nodeTypes")
  activate("▸ Claim")
  helpers.answerSelectWith({ "Import template from groups..." })
  activate("      Template")
  local notices = helpers.captureNotices(function()
    activate("<Import & use>")
  end)
  eq(notices, { "Template import failed: disk full" })
end

T["settings view: a node type in a relation cannot be deleted"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  Settings.open(plugin, "nodeTypes")
  helpers.answerConfirmWith(CANCEL)
  helpers.gotoLine("▸ Issue")
  eq(
    helpers.captureNotices(function()
      helpers.press("d")
    end),
    {}
  )
  eq(#readData(plugin).nodeTypes, 5)

  helpers.answerConfirmWith(CONFIRM)
  helpers.gotoLine("▸ Claim")
  local notices = helpers.captureNotices(function()
    helpers.press("d")
  end)
  eq(notices, {
    "Cannot delete this node type as it is used in one or more relations.",
  })

  helpers.gotoLine("▸ Issue")
  notices = helpers.captureNotices(function()
    helpers.press("d")
  end)
  eq(notices, { "Node type deleted successfully" })
  eq(#readData(plugin).nodeTypes, 4)
  eq(findBy(readData(plugin).nodeTypes, "id", ISSUE_ID), nil)
  eq(helpers.hasLine("Issue"), false)
end

T["settings view: the tag placeholder follows the format"] = function()
  eq(
    NodeTypeSettings.generateTagPlaceholder("CLM - {content}", "Claim"),
    "Enter tag (e.g., clm-candidate)"
  )
  eq(
    NodeTypeSettings.generateTagPlaceholder("CLM - {CONTENT}", "Source"),
    "Enter tag (e.g., clm-candidate)"
  )
  eq(
    NodeTypeSettings.generateTagPlaceholder("@{content}", "Source"),
    "Enter tag (e.g., sou-candidate)"
  )
  eq(
    NodeTypeSettings.generateTagPlaceholder("", "Source"),
    "Enter tag (e.g., clm-candidate)"
  )
end

T["settings view: a relation type is saved once it is complete"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  Settings.open(plugin, "relationTypes")
  helpers.answerInputWith({ "extends", false, "is extended by" })
  helpers.press("a")
  eq(helpers.hasLine("  extends                     / "), true)
  eq(#readData(plugin).relationTypes, 4)

  helpers.gotoLine("  extends ")
  vim.cmd("normal! 2j")
  helpers.press("<CR>")
  eq(#readData(plugin).relationTypes, 5)
  local shown = helpers.answerSelectWith({ "Violet" })
  helpers.gotoLine("/ is extended by")
  vim.cmd("normal! 3j")
  helpers.press("<CR>")
  eq(#shown[1].labels, 13)
  eq(helpers.hasLine("Color               ● Violet"), true)

  local saved = readData(plugin).relationTypes
  eq(json.keys(saved[5]), {
    "id",
    "label",
    "complement",
    "color",
    "created",
    "modified",
  })
  eq(saved[5].id:match("^rel_") ~= nil, true)
  eq({ saved[5].label, saved[5].complement, saved[5].color }, {
    "extends",
    "is extended by",
    "violet",
  })
end

T["settings view: a duplicate label blocks every save of the tab"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  Settings.open(plugin, "relationTypes")
  local before = readText(plugin)
  helpers.answerInputWith({ "supports", "backs" })
  helpers.answerSelectWith({ "Violet" })
  local notices = helpers.captureNotices(function()
    helpers.press("a")
    helpers.gotoLine("  supports ")
    vim.cmd("normal! 3j")
    helpers.press("<CR>")
  end)
  eq(notices, {})
  local shown = vim.tbl_filter(function(line)
    return line == '    Duplicate label "supports"'
  end, helpers.getLines())
  eq(#shown, 2)
  eq(readText(plugin), before)
end

T["settings view: a relation type without a label is dropped"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  Settings.open(plugin, "relationTypes")
  helpers.answerInputWith({ "", " " })
  local editLabel = function(line)
    vim.api.nvim_win_set_cursor(0, { line + 1, 0 })
    helpers.press("<CR>")
  end
  local line = helpers.gotoLine("  supports ")
  editLabel(line)
  eq(findBy(readData(plugin).relationTypes, "id", SUPPORTS_ID), nil)
  eq(helpers.hasLine("/ is supported by"), true)

  editLabel(line)
  eq(findBy(readData(plugin).relationTypes, "id", SUPPORTS_ID).label, " ")

  helpers.answerInputWith({ "" })
  editLabel(line)
  helpers.press("<Tab>")
  helpers.press("3")
  eq(helpers.hasLine("/ is supported by"), false)
end

T["settings view: a relation type in a relation cannot be deleted"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  pluginRegistry.saveSettings(plugin, function(settings)
    table.insert(
      settings.relationTypes,
      json.object({
        id = "relation_unused",
        label = "extends",
        complement = "is extended by",
        color = "blue",
        created = 1,
        modified = 1,
      })
    )
  end)
  Settings.open(plugin, "relationTypes")
  helpers.answerConfirmWith(CONFIRM)
  helpers.gotoLine("supports  ")
  local notices = helpers.captureNotices(function()
    helpers.press("d")
  end)
  eq(notices, {
    "Cannot delete this relation type as it is used in one or more relations.",
  })
  helpers.gotoLine("extends  ")
  notices = helpers.captureNotices(function()
    helpers.press("d")
  end)
  eq(notices, { "Relation type deleted successfully" })
  eq(findBy(readData(plugin).relationTypes, "id", "relation_unused"), nil)
  eq(helpers.hasLine("extends  "), false)
  eq(
    findBy(readData(plugin).relationTypes, "id", SUPPORTS_ID).label,
    "supports"
  )
end

T["settings view: a relation is added once, then deleted"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  Settings.open(plugin, "relations")
  local shown = helpers.answerSelectWith({
    "Question",
    "supports / is supported by",
    "Claim",
  })
  helpers.press("a")
  eq({ shown[1].prompt, shown[2].prompt, shown[3].prompt }, {
    "Source Node Type",
    "Relation Type",
    "Target Node Type",
  })
  eq({ shown[1].labels[1], shown[2].labels[1], shown[3].labels[1] }, {
    "Source Node Type",
    "Relation Type",
    "Target Node Type",
  })
  local title = "Question  →  supports / is supported by  →  Claim"
  eq(helpers.hasLine("  " .. title), true)
  local saved = readData(plugin).discourseRelations
  eq(#saved, 6)
  eq(json.keys(saved[6]), {
    "id",
    "sourceId",
    "destinationId",
    "relationshipTypeId",
    "created",
    "modified",
  })
  eq(saved[6].id:match("^rel3_") ~= nil, true)
  eq(saved[6].relationshipTypeId, SUPPORTS_ID)

  local question
  rawset(vim.fn, "confirm", function(message)
    question = message
    return CONFIRM
  end)
  helpers.gotoLine(title)
  local notices = helpers.captureNotices(function()
    helpers.press("d")
  end)
  eq(
    question,
    "Delete relation\nAre you sure you want to delete the relation between "
      .. '"Question" and "Claim" (supports)?'
  )
  eq(notices, { "Relation deleted" })
  eq(#readData(plugin).discourseRelations, 5)
end

T["settings view: a repeated relation is marked, not saved"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  Settings.open(plugin, "relations")
  local before = readText(plugin)
  helpers.answerSelectWith({
    "Evidence",
    "supports / is supported by",
    "Claim",
  })
  local notices = helpers.captureNotices(function()
    helpers.press("a")
  end)
  eq(notices, {})
  eq(helpers.hasLine("    Duplicate relation"), true)
  eq(#readData(plugin).discourseRelations, 5)
  eq(readText(plugin), before)
end

T["settings view: an emptied relation field drops the relation"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  Settings.open(plugin, "relations")
  local title = "Evidence  →  supports / is supported by  →  Claim"
  helpers.answerSelectWith({ "Source Node Type" })
  helpers.gotoLine(title)
  vim.cmd("normal! j")
  helpers.press("<CR>")
  eq(#readData(plugin).discourseRelations, 4)
  eq(
    helpers.hasLine(
      "Source Node Type  →  supports / is supported by  →  Claim"
    ),
    true
  )
end

T["settings view: imported schemas are read only until accepted"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  addImportedSchema(plugin)
  Settings.open(plugin, "relations")
  eq(helpers.hasLine("  Local"), true)
  eq(helpers.hasLine("  Imported"), true)
  eq(helpers.hasLine("Accept this relation triplet from"), true)

  eq(helpers.hasLine("    Provisional  from Workspace otherwor..."), true)
  helpers.gotoLine("Claim  →  refines / is refined by  →  Claim")
  vim.cmd("normal! j")
  local notices = helpers.captureNotices(function()
    helpers.press("<CR>")
  end)
  eq(notices, {})

  helpers.press("A")
  local saved = readData(plugin)
  eq(findBy(saved.discourseRelations, "id", "rel3_remote").status, "accepted")
  eq(findBy(saved.relationTypes, "id", "relation_remote").status, "accepted")
  eq(helpers.hasLine("Accept this relation triplet from"), false)
  eq(helpers.hasLine("Provisional"), false)
end

T["settings view: a relation type is accepted on its own"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  addImportedSchema(plugin)
  Settings.open(plugin, "relationTypes")
  eq(helpers.hasLine("Accept this relation type from"), true)
  helpers.gotoLine("refines  ")
  helpers.press("A")
  local saved = readData(plugin)
  eq(findBy(saved.relationTypes, "id", "relation_remote").status, "accepted")
  eq(
    findBy(saved.discourseRelations, "id", "rel3_remote").status,
    "provisional"
  )
end

T["settings view: relations need node types first"] = function()
  local workspacePath = helpers.makeEmptyWorkspace()
  helpers.writeFile(
    workspace.getDataFilePath(workspacePath),
    '{ "nodeTypes": [], "relationTypes": [], "discourseRelations": [] }'
  )
  Settings.open(helpers.getPlugin(workspacePath), "relations")
  eq(helpers.hasLine("  You need to create some node types first."), true)
end

T["settings view: q closes without asking"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  Settings.open(plugin)
  activate("Show IDs in frontmatter")
  helpers.press("q")
  eq(vim.fn.bufnr("discourse-graphs://settings"), -1)
  eq(readData(plugin).showIdsInFrontmatter, false)
end

T["settings view: accepting keeps what another program just saved"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  addImportedSchema(plugin)
  Settings.open(plugin, "relations")
  local path = workspace.getDataFilePath(plugin.workspacePath)
  local data = assert(workspace.readJson(path))
  local added = vim.tbl_extend("force", {}, data.relationTypes[1])
  added.id = "relation_other"
  table.insert(data.relationTypes, added)
  assert(workspace.modify(path, json.encode(data, 2)))

  helpers.gotoLine("refines")
  helpers.press("A")
  local saved = readData(plugin)
  eq(findBy(saved.discourseRelations, "id", "rel3_remote").status, "accepted")
  eq(findBy(saved.relationTypes, "id", "relation_remote").status, "accepted")
  eq(type(findBy(saved.relationTypes, "id", "relation_other")), "table")
end

return T
