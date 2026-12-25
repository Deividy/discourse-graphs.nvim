local helpers = dofile("tests/helpers.lua")
local config = require("discourse-graphs.config")
local FeedbackModal = require("discourse-graphs.components.FeedbackModal")
local helpMenu = require("discourse-graphs.utils.helpMenu")
local json = require("discourse-graphs.utils.json")
local pluginRegistry = require("discourse-graphs.plugin")
local templateSettingsSync =
  require("discourse-graphs.utils.templateSettingsSync")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({
  hooks = {
    post_case = helpers.cleanup,
  },
})

local WAIT_MS = 5000
local POLL_MS = 10
local CLAIM_ID = "node_Hq8-mPz4RtUe1WsXoK6Jv"
local REFUSAL =
  "Set nextApiRoot in the discourse-graphs config to send feedback"

local findBy = function(items, key, value)
  for _, item in ipairs(items) do
    if item[key] == value then
      return item
    end
  end
  return nil
end

local captureNoticesUntil = function(count, run)
  return helpers.captureNotices(function()
    local messages = {}
    local notify = vim.notify
    vim.notify = function(message, ...)
      table.insert(messages, message)
      notify(message, ...)
    end
    run()
    vim.wait(WAIT_MS, function()
      return #messages >= count
    end, POLL_MS)
    vim.notify = notify
  end)
end

T["feedback: without nextApiRoot nothing is asked or sent"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local shown = helpers.answerInputWith({ "ada@example.org", "Title" })
  local notices = helpers.captureNotices(function()
    FeedbackModal.open(plugin)
  end)
  eq(config.get().nextApiRoot, nil)
  eq(FeedbackModal.getFeedbackEndpoint(), nil)
  eq(shown, {})
  eq(notices, { REFUSAL })

  local isSubmitted
  notices = helpers.captureNotices(function()
    FeedbackModal.submit({
      email = "ada@example.org",
      title = "Title",
      type = "bugReport",
    }, function(result)
      isSubmitted = result
    end)
  end)
  eq(isSubmitted, false)
  eq(notices, { REFUSAL })
end

T["feedback: the payload has upstream's fields and the version"] = function()
  eq(
    json.encode(FeedbackModal.buildPayload({
      email = " ada@example.org ",
      title = "  Search is slow ",
      description = "   ",
      type = "featureRequest",
    })),
    '{"email":"ada@example.org","title":"Search is slow",'
      .. '"type":"featureRequest","pluginVersion":"neovim-0.1.0"}'
  )
  eq(FeedbackModal.FEEDBACK_TYPE_LABELS, {
    feedback = "Feedback",
    bugReport = "Bug report",
    featureRequest = "Feature request",
  })
end

T["feedback: an email needs a name, a domain and no spaces"] = function()
  eq(FeedbackModal.isValidEmail("ada@example.org"), true)
  eq(FeedbackModal.isValidEmail("ada@example"), false)
  eq(FeedbackModal.isValidEmail("ada example@x.org"), false)
  eq(
    FeedbackModal.isSubmittable({
      email = "ada@example.org",
      title = " ",
      type = "bugReport",
    }),
    false
  )
end

T["feedback: a wrong email is asked again with the message"] = function()
  vim.g.discourse_graphs = { nextApiRoot = "http://127.0.0.1:9/api" }
  config.setup({})
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local shown = helpers.answerInputWith({ "", "not-an-email" })
  local notices = helpers.captureNotices(function()
    FeedbackModal.open(plugin)
  end)
  eq(shown, {
    { prompt = "Take screenshot (image path, empty for none): " },
    { prompt = "Email * (your@email.com): " },
    { prompt = "Email * (your@email.com): ", default = "not-an-email" },
  })
  eq(notices, { "Please enter a valid email address." })
end

T["feedback: the answers are posted as JSON to the feedback route"] = function()
  local capture = helpers.startServer("200 OK")
  vim.g.discourse_graphs = { nextApiRoot = capture.url .. "/api/" }
  config.setup({})
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local answers = { "", "ada@example.org", "", "Search is slow", "It takes 3s" }
  helpers.answerInputWith(answers)
  local shown = helpers.answerSelectWith({ "Feature request" })

  local notices = captureNoticesUntil(1, function()
    FeedbackModal.open(plugin)
  end)
  eq(shown[1].labels, { "Bug report", "Feedback", "Feature request" })
  eq(notices, { "Feedback submitted — thank you!" })
  eq(capture.request:match("^POST /api/feedback HTTP") ~= nil, true)
  eq(
    capture.request:lower():find("content-type: application/json", 1, true)
      ~= nil,
    true
  )
  eq(
    capture.request:match("\r\n\r\n(.*)$"),
    '{"email":"ada@example.org","title":"Search is slow",'
      .. '"description":"It takes 3s","type":"featureRequest",'
      .. '"pluginVersion":"neovim-0.1.0"}'
  )
end

T["feedback: an image goes with the answers as base64"] = function()
  local capture = helpers.startServer("200 OK")
  vim.g.discourse_graphs = { nextApiRoot = capture.url }
  config.setup({})
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local imagePath = plugin.workspacePath .. "/shot one.PNG"
  helpers.writeFile(imagePath, "\137PNG\0\1")
  helpers.answerInputWith({ imagePath, "ada@example.org", "Broken", "" })
  helpers.answerSelectWith({ "Bug report" })
  local notices = captureNoticesUntil(1, function()
    FeedbackModal.open(plugin)
  end)
  eq(notices, { "Feedback submitted — thank you!" })
  eq(
    capture.request:match("\r\n\r\n(.*)$"),
    '{"email":"ada@example.org","title":"Broken","type":"bugReport",'
      .. '"pluginVersion":"neovim-0.1.0","screenshot":{"data":"iVBORwAB",'
      .. '"mimeType":"image/png","name":"shot one.PNG"}}'
  )
end

T["feedback: an image over 3 MB is refused, 3 MB is not"] = function()
  vim.g.discourse_graphs = { nextApiRoot = "http://127.0.0.1:9/api" }
  config.setup({})
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local limit = 3 * 1024 * 1024
  local largePath = plugin.workspacePath .. "/large.png"
  local allowedPath = plugin.workspacePath .. "/allowed.png"
  helpers.writeFile(largePath, string.rep("x", limit + 1))
  helpers.writeFile(allowedPath, string.rep("x", limit))
  local shown = helpers.answerInputWith({ largePath, allowedPath })
  local notices = helpers.captureNotices(function()
    FeedbackModal.open(plugin)
  end)
  eq(notices, { "Image is too large. Please use an image under 3 MB." })
  eq(shown[2].default, largePath)
  eq(shown[3].prompt, "Email * (your@email.com): ")
end

T["feedback: a refusal from the server asks to try again"] = function()
  local capture = helpers.startServer("500 Internal Server Error")
  vim.g.discourse_graphs = { nextApiRoot = capture.url }
  config.setup({})
  local notices = captureNoticesUntil(1, function()
    FeedbackModal.submit({
      email = "ada@example.org",
      title = "Title",
      type = "bugReport",
    })
  end)
  eq(notices, { "Failed to submit feedback. Please try again." })
end

T["feedback: an unreachable server asks to check the connection"] = function()
  local server = assert(vim.uv.new_tcp())
  assert(server:bind("127.0.0.1", 0))
  local port = server:getsockname().port
  server:close()
  vim.g.discourse_graphs = { nextApiRoot = "http://127.0.0.1:" .. port }
  config.setup({})
  local notices = captureNoticesUntil(1, function()
    FeedbackModal.submit({
      email = "ada@example.org",
      title = "Title",
      type = "bugReport",
    })
  end)
  eq(notices, { "Failed to submit feedback. Please check your connection." })
end

T["help menu: the entries are upstream's, settings opens"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local shown = helpers.answerSelectWith({ "Settings" })
  helpMenu.showHelpMenu(plugin)
  eq(shown, {
    {
      prompt = "Discourse Graph help menu",
      labels = { "Send feedback", "Docs", "Community", "Settings" },
    },
  })
  eq(vim.api.nvim_buf_get_name(0), "discourse-graphs://settings")
end

T["help menu: the statusline text follows the status bar setting"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  helpers.editFile(
    plugin.workspacePath .. "/Claims/CLM - Sleep consolidates memory.md"
  )
  eq(helpMenu.statusline(), "")
  pluginRegistry.saveSettings(plugin, function(settings)
    settings.showHelpMenuStatusBarIcon = true
  end)
  eq(helpMenu.statusline(), "DG")
end

T["template sync: the list of node types reads like a sentence"] = function()
  eq(templateSettingsSync.formatNodeTypeList({ "Claim" }), "Claim")
  eq(
    templateSettingsSync.formatNodeTypeList({ "Claim", "Question" }),
    "Claim and Question"
  )
  eq(
    templateSettingsSync.formatNodeTypeList({ "Claim", "Question", "Issue" }),
    "Claim, Question, and Issue"
  )
end

T["template sync: a renamed template is followed"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local folder = plugin.workspacePath .. "/templates"
  assert(vim.uv.fs_rename(folder .. "/Claim.md", folder .. "/Assertion.md"))

  local notices = helpers.captureNotices(function()
    templateSettingsSync.applyTemplateSettingsSync({
      plugin = plugin,
      oldPath = "templates/Claim.md",
      newFile = workspace.makeFile(plugin, "templates/Assertion.md"),
    })
  end)
  eq(notices, { "Updated template for Claim" })
  local saved = json.decode(
    helpers.readFile(workspace.getDataFilePath(plugin.workspacePath))
  )
  eq(findBy(saved.nodeTypes, "id", CLAIM_ID).template, "Assertion")
  eq(saved.spacePassword, nil)
end

T["template sync: a deleted template is cleared"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  vim.fn.delete(plugin.workspacePath .. "/templates/Claim.md")
  local notices = helpers.captureNotices(function()
    templateSettingsSync.applyTemplateSettingsSync({
      plugin = plugin,
      oldPath = "templates/Claim.md",
    })
  end)
  eq(notices, { "Cleared template for Claim" })
  eq(findBy(plugin.settings.nodeTypes, "id", CLAIM_ID).template, nil)
end

T["template sync: a note outside the folder changes nothing"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local dataFilePath = workspace.getDataFilePath(plugin.workspacePath)
  local before = helpers.readFile(dataFilePath)
  local notices = helpers.captureNotices(function()
    templateSettingsSync.applyTemplateSettingsSync({
      plugin = plugin,
      oldPath = "Claims/Claim.md",
    })
  end)
  eq(notices, {})
  eq(helpers.readFile(dataFilePath), before)
end

T["template sync: a rename on disk reaches the settings"] = function()
  local fileChangeListener =
    require("discourse-graphs.utils.fileChangeListener")
  local debounceDelay = fileChangeListener.LOCAL_DEBOUNCE_DELAY_MS
  fileChangeListener.LOCAL_DEBOUNCE_DELAY_MS = 20
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  templateSettingsSync.initialize(plugin)
  fileChangeListener.initialize(plugin)
  vim.wait(fileChangeListener.WATCH_SETTLE_DELAY_MS + POLL_MS, function()
    return false
  end, POLL_MS)

  local folder = plugin.workspacePath .. "/templates"
  local notices = captureNoticesUntil(1, function()
    assert(vim.uv.fs_rename(folder .. "/Claim.md", folder .. "/Assertion.md"))
  end)
  templateSettingsSync.unload(plugin)
  fileChangeListener.unload(plugin)
  fileChangeListener.LOCAL_DEBOUNCE_DELAY_MS = debounceDelay

  eq(notices, { "Updated template for Claim" })
  eq(findBy(plugin.settings.nodeTypes, "id", CLAIM_ID).template, "Assertion")
end

return T
