local helpers = dofile("tests/helpers.lua")
local createNode = require("discourse-graphs.utils.createNode")
local decorateTitle = require("discourse-graphs.utils.decorateTitle")
local editorUtils = require("discourse-graphs.utils.editor")
local extractContentFromTitle = require(
  "discourse-graphs.utils.extractContentFromTitle"
).extractContentFromTitle
local fileManager = require("discourse-graphs.utils.fileManager")
local formatExpression =
  require("discourse-graphs.utils.getDiscourseNodeFormatExpression")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local nodeInstanceId = require("discourse-graphs.utils.nodeInstanceId")
local pluginRegistry = require("discourse-graphs.plugin")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality

local QUESTION, CLAIM, EVIDENCE, SOURCE = 1, 2, 3, 4
local ALWAYS_UPDATE_LINKS = 1
local CLAIM_ID = "node_Hq8-mPz4RtUe1WsXoK6Jv"
local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local CLAIM_INSTANCE_ID = "019d7372-cace-7db2-ae9a-112f98f64454"
local EVIDENCE_PATH = "DiscourseGraph/"
  .. "EVD - A five ounce bird cannot carry a one pound coconut.md"
local UUID_V7 = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-7%x%x%x%-%x%x%x%x%-"

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      require("discourse-graphs").setup({ attach = false })
    end,
    post_case = helpers.cleanup,
  },
})

local makePlugin = function()
  local workspacePath = helpers.makeWorkspace()
  return helpers.getPlugin(workspacePath), workspacePath
end

local changeSettings = function(plugin, fn)
  eq(pluginRegistry.saveSettings(plugin, fn).outcome, "written")
end

local readRaw = function(workspacePath, path)
  return helpers.readFile(workspacePath .. "/" .. path)
end

local read = function(workspacePath, path)
  local content = readRaw(workspacePath, path)
  return (content:gsub("\nnodeInstanceId: %x[%x-]+", ""))
end

T["formatNodeName: the text fills the content placeholder"] = function()
  local claim = { format = "CLM - {content}" }
  eq(createNode.formatNodeName("foo", claim), "CLM - foo")
  eq(createNode.formatNodeName("Klein", { format = "@{content}" }), "@Klein")
end

T["formatNodeName: line breaks collapse to one space"] = function()
  eq(
    createNode.formatNodeName("  a  \n\n  b\nc ", { format = "{content}" }),
    "a b c"
  )
end

T["formatNodeName: the spaces of JavaScript are trimmed"] = function()
  eq(
    createNode.formatNodeName("\194\160a\226\128\168\nb", {
      format = "{content}",
    }),
    "a b"
  )
end

T["formatNodeName: other placeholders are dropped"] = function()
  eq(
    createNode.formatNodeName("Grail", { format = "@{content} {Author}" }),
    "@Grail "
  )
end

T["formatNodeName: the placeholder matches in any letter case"] = function()
  local mixedCase = { format = "A {Content} {CONTENT}" }
  eq(createNode.formatNodeName("x", mixedCase), "A x x")
end

T["formatNodeName: a format without a placeholder gives nil"] = function()
  eq(createNode.formatNodeName("x", { format = "CLM - " }), nil)
  eq(createNode.formatNodeName("x", { format = "{Source}" }), nil)
end

T["formatNodeName: percent signs in the text stay literal"] = function()
  local bare = { format = "{content}" }
  eq(createNode.formatNodeName("100%1 sure", bare), "100%1 sure")
end

T["decorateTitle: any placeholder other than content gives nil"] = function()
  eq(decorateTitle.decorateTitle("{content} {Source}", "x"), nil)
  eq(decorateTitle.decorateTitle("", "x"), nil)
  eq(decorateTitle.decorateTitle("QUE - {content}", "x"), "QUE - x")
end

T["format expression: an empty format matches only nothing"] = function()
  local expression = formatExpression.getDiscourseNodeFormatExpression("")
  eq(("").match("", expression), "")
  eq(("a"):match(expression), nil)
end

T["format expression: format text is matched literally"] = function()
  local expression =
    formatExpression.getDiscourseNodeFormatExpression("(Q.) {content}?")
  eq(("(Q.) why?"):match(expression), "why")
  eq(("(Qx) why?"):match(expression), nil)
  eq(
    formatExpression.getDiscourseNodeFormatInnerExpression("a-{x}+{content}"),
    "a%-(.-)%+(.-)"
  )
end

T["extractContentFromTitle: the content capture is trimmed"] = function()
  eq(extractContentFromTitle("CLM - {content}", "CLM -  foo "), "foo")
  eq(extractContentFromTitle("CLM - {content}", "CLM - "), "")
end

T["extractContentFromTitle: a title without a match is returned"] = function()
  eq(extractContentFromTitle("CLM - {content}", "QUE - foo"), "QUE - foo")
  eq(extractContentFromTitle("CLM - {Source}", "CLM - foo"), "CLM - foo")
end

T["extractContentFromTitle: content is found among placeholders"] = function()
  eq(extractContentFromTitle("{Source} - {content}", "Klein - foo"), "foo")
end

T["extractNodeContent: a supported format is extracted plainly"] = function()
  eq(createNode.extractNodeContent("CLM - {content}", "CLM - foo"), "foo")
  eq(createNode.extractNodeContent("CLM - {content}", "other"), "other")
end

T["extractNodeContent: dropped placeholders still match"] = function()
  eq(createNode.extractNodeContent("{content} by {Author}", "foo by"), "foo")
  eq(
    createNode.extractNodeContent("SRC  {content} - {Author}", " SRC foo  -  "),
    "foo"
  )
end

T["extractNodeContent: no match falls back to the full format"] = function()
  eq(
    createNode.extractNodeContent("{content} by {Author}", "foo by Klein"),
    "foo"
  )
  eq(createNode.extractNodeContent("{content} by {Author}", "foo"), "foo")
end

T["create: a claim gets its format, its folder and its template"] = function()
  local plugin, workspacePath = makePlugin()
  local file
  local notices = helpers.captureNotices(function()
    file = createNode.createDiscourseNode({
      plugin = plugin,
      nodeType = plugin.settings.nodeTypes[CLAIM],
      text = "Swallows fly",
    })
  end)
  eq(file.path, "DiscourseGraph/CLM - Swallows fly.md")
  eq(
    read(workspacePath, file.path),
    "---\nnodeTypeId: "
      .. CLAIM_ID
      .. "\nstatus: draft\ntags:\n  - dg/claim\n---\n"
      .. "## Reasoning\n\n## Evidence\n"
  )
  eq(notices, { "Created discourse node: CLM - Swallows fly" })
end

T["create: a template without frontmatter only adds its body"] = function()
  local plugin, workspacePath = makePlugin()
  local file = createNode.createDiscourseNode({
    plugin = plugin,
    nodeType = plugin.settings.nodeTypes[QUESTION],
    text = "Why",
  })
  eq(
    read(workspacePath, file.path),
    "---\nnodeTypeId: node_fX2kQ9wLr7TzN0aVbY3cD\n---\n## Why it matters\n"
  )
end

T["create: a template never replaces the ids of the new node"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.writeFile(
    workspacePath .. "/templates/Claim.md",
    "---\nnodeTypeId: other\nnodeInstanceId: same\nstatus: new\n---\nBody\n"
  )
  local file = createNode.createDiscourseNode({
    plugin = plugin,
    nodeType = plugin.settings.nodeTypes[CLAIM],
    text = "Typed by its own type",
  })
  local frontmatter = frontmatterUtils.getFrontmatter(file)
  eq(frontmatter.nodeTypeId, plugin.settings.nodeTypes[CLAIM].id)
  eq(frontmatter.nodeInstanceId ~= "same", true)
  eq(frontmatter.status, "new")
end

T["create: without a template the file is only its frontmatter"] = function()
  local plugin, workspacePath = makePlugin()
  local file = createNode.createDiscourseNode({
    plugin = plugin,
    nodeType = plugin.settings.nodeTypes[EVIDENCE],
    text = "Swallows weigh little",
  })
  eq(file.path, "DiscourseGraph/EVD - Swallows weigh little.md")
  eq(
    read(workspacePath, file.path),
    "---\nnodeTypeId: node_Zc5Lw_0yBnG7dTfAqE2Ri\n---\n"
  )
end

T["create: the folder of the node type wins and is created"] = function()
  local plugin, workspacePath = makePlugin()
  eq(
    createNode.createDiscourseNode({
      plugin = plugin,
      nodeType = plugin.settings.nodeTypes[SOURCE],
      text = "klein2020",
    }).path,
    "Sources/@klein2020.md"
  )

  changeSettings(plugin, function(settings)
    settings.nodeTypes[SOURCE].folderPath = " Library/Deep "
  end)
  local file = createNode.createDiscourseNode({
    plugin = plugin,
    nodeType = plugin.settings.nodeTypes[SOURCE],
    text = "ada1843",
  })
  eq(file.path, "Library/Deep/@ada1843.md")
  eq(vim.fn.isdirectory(workspacePath .. "/Library/Deep"), 1)
end

T["create: with no folder the node goes to the workspace root"] = function()
  local plugin = makePlugin()
  changeSettings(plugin, function(settings)
    settings.nodesFolderPath = ""
  end)
  local file = createNode.createDiscourseNode({
    plugin = plugin,
    nodeType = plugin.settings.nodeTypes[EVIDENCE],
    text = "At the root",
  })
  eq(file.path, "EVD - At the root.md")
end

T["create: a missing template warns and keeps the node"] = function()
  local plugin, workspacePath = makePlugin()
  changeSettings(plugin, function(settings)
    settings.nodeTypes[EVIDENCE].template = "Missing"
  end)
  local file
  local notices = helpers.captureNotices(function()
    file = createNode.createDiscourseNode({
      plugin = plugin,
      nodeType = plugin.settings.nodeTypes[EVIDENCE],
      text = "No template",
    })
  end)
  eq(notices, {
    'Warning: Could not apply template "Missing"',
    "Created discourse node: EVD - No template",
  })
  eq(
    read(workspacePath, file.path),
    "---\nnodeTypeId: node_Zc5Lw_0yBnG7dTfAqE2Ri\n---\n"
  )
end

T["create: an existing name in any folder is returned as is"] = function()
  local plugin, workspacePath = makePlugin()
  local before = read(workspacePath, CLAIM_PATH)
  local file
  local notices = helpers.captureNotices(function()
    file = createNode.createDiscourseNode({
      plugin = plugin,
      nodeType = plugin.settings.nodeTypes[SOURCE],
      text = "python1975Grail",
    })
    eq(file.path, "Sources/@python1975Grail.md")
    file = createNode.createDiscourseNodeFile({
      plugin = plugin,
      formattedNodeName = "CLM - Swallows can carry coconuts",
      nodeType = plugin.settings.nodeTypes[SOURCE],
    })
  end)
  eq(file.path, CLAIM_PATH)
  eq(read(workspacePath, CLAIM_PATH), before)
  eq(notices, {
    "File @python1975Grail already exists at Sources/@python1975Grail.md",
    "File CLM - Swallows can carry coconuts already exists at " .. CLAIM_PATH,
  })
end

T["create: creating the same node twice returns the first file"] = function()
  local plugin = makePlugin()
  local params = {
    plugin = plugin,
    nodeType = plugin.settings.nodeTypes[EVIDENCE],
    text = "Twice",
  }
  local first = createNode.createDiscourseNode(params)
  local second
  local notices = helpers.captureNotices(function()
    second = createNode.createDiscourseNode(params)
  end)
  eq(second.path, first.path)
  eq(notices, {
    "File EVD - Twice already exists at DiscourseGraph/EVD - Twice.md",
  })
end

T["create: a character invalid in file names stops the creation"] = function()
  local plugin, workspacePath = makePlugin()
  local file
  local notices = helpers.captureNotices(function()
    file = createNode.createDiscourseNode({
      plugin = plugin,
      nodeType = plugin.settings.nodeTypes[CLAIM],
      text = "Swallows #1",
    })
  end)
  eq(file, nil)
  eq(notices, {
    "Node contains invalid character: #. "
      .. "Characters #, ^, [, ], |, /, \\ cannot be used in filenames.",
  })
  eq(
    workspace.exists(workspacePath .. "/DiscourseGraph/CLM - Swallows #1.md"),
    false
  )
end

T["create: a format without a placeholder creates nothing"] = function()
  local plugin = makePlugin()
  local file
  local notices = helpers.captureNotices(function()
    file = createNode.createDiscourseNode({
      plugin = plugin,
      nodeType = { id = "node_x", name = "X", format = "no placeholder" },
      text = "anything",
    })
  end)
  eq(file, nil)
  eq(notices, {})
end

T["create: a slash in the title is refused with its reason"] = function()
  local plugin, workspacePath = makePlugin()
  local file
  local notices = helpers.captureNotices(function()
    file = createNode.createDiscourseNode({
      plugin = plugin,
      nodeType = plugin.settings.nodeTypes[EVIDENCE],
      text = "a/b",
    })
  end)
  eq(file, nil)
  eq(#notices, 1)
  eq(notices[1]:find("invalid character: /", 1, true) ~= nil, true)
  eq(vim.fn.isdirectory(workspacePath .. "/DiscourseGraph/EVD - a"), 0)
end

T["create: the selection becomes a link to the new node"] = function()
  local plugin, workspacePath = makePlugin()
  local bufnr = helpers.editFile(workspacePath .. "/Notes/No frontmatter.md")
  local editor = editorUtils.getActiveEditor()
  editor.selection = { from = { line = 0, ch = 5 }, to = { line = 0, ch = 11 } }
  createNode.createDiscourseNode({
    plugin = plugin,
    nodeType = plugin.settings.nodeTypes[CLAIM],
    text = "a body",
    editor = editor,
  })
  eq(
    vim.api.nvim_buf_get_lines(bufnr, 0, 1, false),
    { "Just [[CLM - a body]]." }
  )
end

T["create: without a selection the buffer is left alone"] = function()
  local plugin, workspacePath = makePlugin()
  local bufnr = helpers.editFile(workspacePath .. "/Notes/No frontmatter.md")
  createNode.createDiscourseNode({
    plugin = plugin,
    nodeType = plugin.settings.nodeTypes[CLAIM],
    text = "a body",
    editor = editorUtils.getActiveEditor(),
  })
  eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { "Just a body." })
  eq(vim.bo[bufnr].modified, false)
end

T["create: without data.json the default types are saved"] = function()
  local workspacePath = helpers.makeEmptyWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local nodeType = plugin.settings.nodeTypes[1]
  local file = createNode.createDiscourseNode({
    plugin = plugin,
    nodeType = nodeType,
    text = "First",
  })
  local saved =
    vim.json.decode(helpers.readFile(workspace.getDataFilePath(workspacePath)))
  eq(saved.nodeTypes[1].id, nodeType.id)
  eq(
    read(workspacePath, file.path),
    string.format("---\nnodeTypeId: %s\n---\n", nodeType.id)
  )
end

T["convert: the page moves, is renamed and links follow"] = function()
  helpers.answerConfirmWith(ALWAYS_UPDATE_LINKS)
  local plugin, workspacePath = makePlugin()
  helpers.writeFile(
    workspacePath .. "/Notes/Linker.md",
    "See [[Plain note]] and [[Plain note#Top|top]].\n"
  )
  local notices = helpers.captureNotices(function()
    createNode.convertPageToDiscourseNode({
      plugin = plugin,
      file = workspace.getFileByPath(plugin, "Notes/Plain note.md"),
      nodeType = plugin.settings.nodeTypes[CLAIM],
    })
  end)
  eq(notices[#notices], "Converted page to discourse node")
  eq(workspace.exists(workspacePath .. "/Notes/Plain note.md"), false)
  eq(
    read(workspacePath, "DiscourseGraph/CLM - Plain note.md"),
    "---\ntitle: Plain note\ntags:\n  - misc\nnodeTypeId: "
      .. CLAIM_ID
      .. "\n---\nLinks to [[CLM - Swallows can carry coconuts]] and "
      .. "[[QUE - What is the airspeed of an unladen swallow|the question]].\n"
  )
  eq(
    read(workspacePath, "Notes/Linker.md"),
    "See [[CLM - Plain note]] and [[CLM - Plain note#Top|top]].\n"
  )
end

T["convert: the title given replaces the file name"] = function()
  local plugin, workspacePath = makePlugin()
  createNode.convertPageToDiscourseNode({
    plugin = plugin,
    file = workspace.getFileByPath(plugin, "Notes/No frontmatter.md"),
    nodeType = plugin.settings.nodeTypes[SOURCE],
    title = "rule1975",
  })
  eq(
    read(workspacePath, "Sources/@rule1975.md"),
    "---\nnodeTypeId: node_M3vKj8Sx-QhP1uYbN6oCt\n---\n"
      .. "Just a body.\n\n---\n\nWith a horizontal rule.\n"
  )
end

T["convert: with no folder configured the page stays where it is"] = function()
  local plugin, workspacePath = makePlugin()
  changeSettings(plugin, function(settings)
    settings.nodesFolderPath = ""
  end)
  createNode.convertPageToDiscourseNode({
    plugin = plugin,
    file = workspace.getFileByPath(plugin, "Notes/Windows note.md"),
    nodeType = plugin.settings.nodeTypes[EVIDENCE],
  })
  local converted =
    assert(workspace.getFileByPath(plugin, "Notes/EVD - Windows note.md"))
  eq(frontmatterUtils.getFrontmatter(converted), {
    title = "Windows note",
    tags = { "crlf" },
    nodeTypeId = "node_Zc5Lw_0yBnG7dTfAqE2Ri",
    nodeInstanceId = frontmatterUtils.getFrontmatter(converted).nodeInstanceId,
  })
  eq(workspace.exists(workspacePath .. "/Notes/Windows note.md"), false)
end

T["convert: a page already named after the format is only typed"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.writeFile(workspacePath .. "/DiscourseGraph/EVD - Ready.md", "Body\n")
  createNode.convertPageToDiscourseNode({
    plugin = plugin,
    file = workspace.getFileByPath(plugin, "DiscourseGraph/EVD - Ready.md"),
    nodeType = plugin.settings.nodeTypes[EVIDENCE],
    title = "Ready",
  })
  eq(
    read(workspacePath, "DiscourseGraph/EVD - Ready.md"),
    "---\nnodeTypeId: node_Zc5Lw_0yBnG7dTfAqE2Ri\n---\nBody\n"
  )
end

T["convert: a page can change only the letter case of its name"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.writeFile(
    workspacePath .. "/DiscourseGraph/clm - low case.md",
    "Body\n"
  )
  local notices = helpers.captureNotices(function()
    createNode.convertPageToDiscourseNode({
      plugin = plugin,
      file = workspace.getFileByPath(
        plugin,
        "DiscourseGraph/clm - low case.md"
      ),
      nodeType = plugin.settings.nodeTypes[CLAIM],
      title = "low case",
    })
  end)
  eq(notices, { "Converted page to discourse node" })
  local names = {}
  for name in vim.fs.dir(workspacePath .. "/DiscourseGraph") do
    names[name] = true
  end
  eq(names["CLM - low case.md"], true)
  eq(names["clm - low case.md"], nil)
end

T["convert: an occupied destination stops the conversion"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.writeFile(
    workspacePath .. "/DiscourseGraph/CLM - Plain note.md",
    "x\n"
  )
  local before = read(workspacePath, "Notes/Plain note.md")
  local notices = helpers.captureNotices(function()
    createNode.convertPageToDiscourseNode({
      plugin = plugin,
      file = workspace.getFileByPath(plugin, "Notes/Plain note.md"),
      nodeType = plugin.settings.nodeTypes[CLAIM],
    })
  end)
  eq(notices, {
    "Destination file already exists at DiscourseGraph/CLM - Plain note.md",
  })
  eq(read(workspacePath, "Notes/Plain note.md"), before)
end

T["convert: an unusable name or format is reported"] = function()
  local plugin = makePlugin()
  local file = workspace.getFileByPath(plugin, "Notes/Plain note.md")
  local notices = helpers.captureNotices(function()
    createNode.convertPageToDiscourseNode({
      plugin = plugin,
      file = file,
      nodeType = { id = "node_x", name = "X", format = "fixed" },
    })
    createNode.convertPageToDiscourseNode({
      plugin = plugin,
      file = file,
      nodeType = plugin.settings.nodeTypes[CLAIM],
      title = "a | b",
    })
  end)
  eq(notices, {
    "Failed to format node name",
    "Node contains invalid character: |. "
      .. "Characters #, ^, [, ], |, /, \\ cannot be used in filenames.",
  })
  eq(workspace.exists(file), true)
end

T["modify: the node is renamed, links follow, the type is set"] = function()
  helpers.answerConfirmWith(ALWAYS_UPDATE_LINKS)
  local plugin, workspacePath = makePlugin()
  createNode.modifyDiscourseNode({
    plugin = plugin,
    file = workspace.getFileByPath(plugin, CLAIM_PATH),
    nodeType = plugin.settings.nodeTypes[EVIDENCE],
    title = " EVD - Swallows grip husks ",
  })
  eq(workspace.exists(workspacePath .. "/" .. CLAIM_PATH), false)
  local content =
    readRaw(workspacePath, "DiscourseGraph/EVD - Swallows grip husks.md")
  eq(
    content:match("^%-%-%-\nnodeTypeId: ([^\n]+)\n"),
    "node_Zc5Lw_0yBnG7dTfAqE2Ri"
  )
  eq(content:match("nodeInstanceId: ([^\n]+)"), CLAIM_INSTANCE_ID)
  eq(
    read(workspacePath, "Notes/Plain note.md"):match("Links to (%b[])"),
    "[[EVD - Swallows grip husks]]"
  )
end

T["modify: a blank title changes nothing"] = function()
  local plugin, workspacePath = makePlugin()
  local before = read(workspacePath, CLAIM_PATH)
  createNode.modifyDiscourseNode({
    plugin = plugin,
    file = workspace.getFileByPath(plugin, CLAIM_PATH),
    nodeType = plugin.settings.nodeTypes[EVIDENCE],
    title = "  ",
  })
  eq(read(workspacePath, CLAIM_PATH), before)
end

T["modify: an occupied destination is reported"] = function()
  local plugin, workspacePath = makePlugin()
  local before = read(workspacePath, CLAIM_PATH)
  local notices = helpers.captureNotices(function()
    createNode.modifyDiscourseNode({
      plugin = plugin,
      file = workspace.getFileByPath(plugin, CLAIM_PATH),
      nodeType = plugin.settings.nodeTypes[CLAIM],
      title = "QUE - What is the airspeed of an unladen swallow",
    })
  end)
  eq(notices, { "Error modifying node: Destination file already exists!" })
  eq(read(workspacePath, CLAIM_PATH), before)
end

T["ensureNodeInstanceId: an existing id is returned and kept"] = function()
  local plugin, workspacePath = makePlugin()
  local file = workspace.getFileByPath(plugin, CLAIM_PATH)
  local before = read(workspacePath, CLAIM_PATH)
  eq(
    nodeInstanceId.ensureNodeInstanceId(plugin, file, {
      nodeInstanceId = CLAIM_INSTANCE_ID,
    }),
    CLAIM_INSTANCE_ID
  )
  eq(read(workspacePath, CLAIM_PATH), before)
end

T["ensureNodeInstanceId: a missing id is generated and written"] = function()
  local plugin, workspacePath = makePlugin()
  local file = workspace.getFileByPath(plugin, EVIDENCE_PATH)
  local id = nodeInstanceId.ensureNodeInstanceId(plugin, file, {})
  eq(id:match(UUID_V7) ~= nil, true)
  eq(id, id:lower())
  eq(
    readRaw(workspacePath, EVIDENCE_PATH),
    "---\nnodeTypeId: node_Zc5Lw_0yBnG7dTfAqE2Ri\nnodeInstanceId: "
      .. id
      .. "\n---\n"
  )
end

T["ensureNodeInstanceId: stale frontmatter gets a new id"] = function()
  local plugin, workspacePath = makePlugin()
  local file = workspace.getFileByPath(plugin, CLAIM_PATH)
  local id = nodeInstanceId.ensureNodeInstanceId(plugin, file, {})
  eq(id ~= CLAIM_INSTANCE_ID, true)
  eq(readRaw(workspacePath, CLAIM_PATH):match("nodeInstanceId: ([^\n]+)"), id)
end

T["ensureNodeInstanceId: broken frontmatter is an error"] = function()
  local plugin, workspacePath = makePlugin()
  local content = "---\nkey: [unclosed\n---\nBody\n"
  helpers.writeFile(workspacePath .. "/Notes/Broken.md", content)
  local file = workspace.getFileByPath(plugin, "Notes/Broken.md")
  local id, err = nodeInstanceId.ensureNodeInstanceId(plugin, file, {})
  eq(id, nil)
  eq(err.code, "malformedFrontmatter")
  eq(read(workspacePath, "Notes/Broken.md"), content)
end

return T
