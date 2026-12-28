local helpers = dofile("tests/helpers.lua")
local fileManager = require("discourse-graphs.host.fileManager")
local metadataCache = require("discourse-graphs.host.metadataCache")
local workspace = require("discourse-graphs.host.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local CLAIM_NAME = "CLM - Swallows can carry coconuts"
local CLAIM_PATH = "DiscourseGraph/" .. CLAIM_NAME .. ".md"
local QUESTION_PATH = "DiscourseGraph/"
  .. "QUE - What is the airspeed of an unladen swallow.md"

local HUSKS_PATH = "DiscourseGraph/CLM - Husks.md"
local DISMISSED = 0
local ALWAYS_UPDATE = 1
local JUST_ONCE = 2

local makePlugin = function()
  local workspacePath = helpers.makeWorkspace()
  return helpers.getPlugin(workspacePath), workspacePath
end

local resolve = function(plugin, linkpath, sourcePath)
  local file = metadataCache.getFirstLinkpathDest(plugin, linkpath, sourcePath)
  return file and file.path or nil
end

local setOptions = function(options)
  require("discourse-graphs").setup(options)
end

T["getFirstLinkpathDest: a name resolves from any folder"] = function()
  local plugin = makePlugin()
  eq(resolve(plugin, CLAIM_NAME, ""), CLAIM_PATH)
  eq(resolve(plugin, CLAIM_NAME .. ".md", "Notes/Plain note.md"), CLAIM_PATH)
  eq(resolve(plugin, "clm - swallows CAN carry coconuts", ""), CLAIM_PATH)
end

T["getFirstLinkpathDest: a path matches by how it ends"] = function()
  local plugin = makePlugin()
  eq(resolve(plugin, "DiscourseGraph/" .. CLAIM_NAME, ""), CLAIM_PATH)
  eq(resolve(plugin, "Graph/" .. CLAIM_NAME, ""), CLAIM_PATH)
  eq(resolve(plugin, "Other/" .. CLAIM_NAME, ""), nil)
  eq(resolve(plugin, "../" .. CLAIM_PATH, "Notes/Plain note.md"), CLAIM_PATH)
  local plainNote = "Notes/Plain note.md"
  eq(resolve(plugin, "./Plain note", "Notes/Windows note.md"), plainNote)
  eq(resolve(plugin, "./Plain note", "Sources/x.md"), nil)
end

T["getFirstLinkpathDest: an unknown or empty link is nothing"] = function()
  local plugin = makePlugin()
  eq(resolve(plugin, "No such note", ""), nil)
  eq(resolve(plugin, "", ""), nil)
  eq(resolve(plugin, "#Heading only", "Notes/Plain note.md"), nil)
end

T["getFirstLinkpathDest: other file kinds need the extension"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.writeFile(workspacePath .. "/attachments/swallow.png", "png")
  eq(resolve(plugin, "swallow.png", ""), "attachments/swallow.png")
  eq(resolve(plugin, "swallow", ""), nil)
end

T["getFirstLinkpathDest: on a tie the file beside the source wins"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.writeFile(workspacePath .. "/A/Twin.md", "a")
  helpers.writeFile(workspacePath .. "/B/Deeper/Twin.md", "b")
  eq(resolve(plugin, "Twin", "B/Deeper/Source.md"), "B/Deeper/Twin.md")
  eq(resolve(plugin, "Twin", "Notes/Plain note.md"), "A/Twin.md")
  eq(resolve(plugin, "Deeper/Twin", ""), "B/Deeper/Twin.md")
end

T["fileToLinktext: a unique name is enough, a twin needs its path"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.writeFile(workspacePath .. "/A/Twin.md", "a")
  helpers.writeFile(workspacePath .. "/B/Twin.md", "b")
  helpers.writeFile(workspacePath .. "/attachments/swallow.png", "png")
  local toLinktext = function(path)
    return fileManager.fileToLinktext(
      plugin,
      workspace.getFileByPath(plugin, path),
      "Notes/Plain note.md"
    )
  end
  eq(toLinktext(CLAIM_PATH), CLAIM_NAME)
  eq(toLinktext("A/Twin.md"), "A/Twin")
  eq(toLinktext("attachments/swallow.png"), "swallow.png")
end

T["generateMarkdownLink: the default is a wikilink of the name"] = function()
  local plugin = makePlugin()
  eq(
    fileManager.generateMarkdownLink(
      plugin,
      workspace.getFileByPath(plugin, CLAIM_PATH),
      "Notes/Plain note.md"
    ),
    "[[" .. CLAIM_NAME .. "]]"
  )
end

T["generateMarkdownLink: other files keep their extension"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.writeFile(workspacePath .. "/attachments/swallow.png", "png")
  local image = workspace.getFileByPath(plugin, "attachments/swallow.png")
  eq(fileManager.generateMarkdownLink(plugin, image, ""), "[[swallow.png]]")
  setOptions({ useMarkdownLinks = true })
  eq(
    fileManager.generateMarkdownLink(plugin, image, ""),
    "[](attachments/swallow.png)"
  )
end

T["generateMarkdownLink: the config can ask for markdown links"] = function()
  local plugin, workspacePath = makePlugin()
  setOptions({ useMarkdownLinks = true })
  eq(
    fileManager.generateMarkdownLink(
      plugin,
      workspace.getFileByPath(plugin, CLAIM_PATH),
      "Notes/Plain note.md"
    ),
    "["
      .. CLAIM_NAME
      .. "](../DiscourseGraph/CLM%20-%20Swallows%20can%20carry%20coconuts.md)"
  )
end

T["generateMarkdownLink: the config sets the path format"] = function()
  local plugin, workspacePath = makePlugin()
  local claim = workspace.getFileByPath(plugin, CLAIM_PATH)
  local generate = function(sourcePath)
    return fileManager.generateMarkdownLink(plugin, claim, sourcePath)
  end
  setOptions({ newLinkFormat = "absolute" })
  eq(generate("Notes/Plain note.md"), "[[DiscourseGraph/" .. CLAIM_NAME .. "]]")
  setOptions({ newLinkFormat = "relative" })
  eq(
    generate("Notes/Plain note.md"),
    "[[../DiscourseGraph/" .. CLAIM_NAME .. "]]"
  )
  eq(generate(QUESTION_PATH), "[[" .. CLAIM_NAME .. "]]")
  eq(generate("Root note.md"), "[[DiscourseGraph/" .. CLAIM_NAME .. "]]")
  setOptions({ newLinkFormat = "shortest" })
  eq(generate("Notes/Plain note.md"), "[[" .. CLAIM_NAME .. "]]")
end

local renameClaim = function(plugin)
  return fileManager.renameFile(
    plugin,
    workspace.getFileByPath(plugin, CLAIM_PATH),
    HUSKS_PATH
  )
end

T["generateMarkdownLink: only spaces and backslashes are encoded"] = function()
  local plugin, workspacePath = makePlugin()
  setOptions({ useMarkdownLinks = true })
  helpers.writeFile(workspacePath .. "/Café [x].md", "")
  local file = workspace.getFileByPath(plugin, "Café [x].md")
  eq(
    fileManager.generateMarkdownLink(plugin, file, ""),
    "[Café [x]](Café%20[x].md)"
  )
end

T["generateMarkdownLink: a subpath and an alias are written"] = function()
  local plugin = makePlugin()
  local claim = workspace.getFileByPath(plugin, CLAIM_PATH)
  local generate = function(...)
    return fileManager.generateMarkdownLink(plugin, claim, ...)
  end
  eq(
    generate("", { subpath = "#Top", alias = "it" }),
    "[[" .. CLAIM_NAME .. "#Top|it]]"
  )
  eq(generate(CLAIM_PATH, { subpath = "#Top" }), "[[#Top]]")
  eq(
    generate("", { alias = CLAIM_NAME:upper() }),
    "[[" .. CLAIM_NAME:upper() .. "]]"
  )
end

T["renameFile: every kind of link to the file follows the rename"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.answerConfirmWith(JUST_ONCE)
  helpers.writeFile(
    workspacePath .. "/Notes/Links.md",
    table.concat({
      "---",
      'related: "[[' .. CLAIM_NAME .. ']]"',
      "---",
      "Plain [[" .. CLAIM_NAME .. "]], aliased [[" .. CLAIM_NAME .. "|it]],",
      "heading [[" .. CLAIM_NAME .. "#Top]], embed ![[" .. CLAIM_NAME .. "]],",
      "path [[DiscourseGraph/" .. CLAIM_NAME .. ".md]],",
      "markdown [the claim](../DiscourseGraph/CLM%20-%20Swallows%20can"
        .. "%20carry%20coconuts.md#Top) and [web](https://example.test/a.md).",
      "Other [[QUE - What is the airspeed of an unladen swallow]].",
      "Code `[[" .. CLAIM_NAME .. "]]` stays.",
      "```",
      "[[" .. CLAIM_NAME .. "]]",
      "```",
      "",
    }, "\n")
  )
  local renamed, err = fileManager.renameFile(
    plugin,
    workspace.getFileByPath(plugin, CLAIM_PATH),
    "Sources/CLM - Husks.md"
  )
  eq(err, nil)
  eq(renamed.path, "Sources/CLM - Husks.md")
  eq(workspace.exists(workspacePath .. "/" .. CLAIM_PATH), false)
  eq(
    helpers.readFile(workspacePath .. "/Notes/Links.md"),
    table.concat({
      "---",
      'related: "[[CLM - Husks]]"',
      "---",
      "Plain [[CLM - Husks]], aliased [[CLM - Husks|it]],",
      "heading [[CLM - Husks#Top]], embed ![[CLM - Husks]],",
      "path [[CLM - Husks]],",
      "markdown [the claim](../Sources/CLM%20-%20Husks.md#Top)"
        .. " and [web](https://example.test/a.md).",
      "Other [[QUE - What is the airspeed of an unladen swallow]].",
      "Code `[[" .. CLAIM_NAME .. "]]` stays.",
      "```",
      "[[" .. CLAIM_NAME .. "]]",
      "```",
      "",
    }, "\n")
  )
  local plainNote = helpers.readFile(workspacePath .. "/Notes/Plain note.md")
  eq(plainNote:match("to (%b[])"), "[[CLM - Husks]]")
end

T["renameFile: links inside the renamed file itself are rewritten"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.answerConfirmWith(JUST_ONCE)
  helpers.writeFile(workspacePath .. "/Notes/Self.md", "See [[Self#Part]].\r\n")
  fileManager.renameFile(
    plugin,
    workspace.getFileByPath(plugin, "Notes/Self.md"),
    "Notes/Own.md"
  )
  eq(
    helpers.readFile(workspacePath .. "/Notes/Own.md"),
    "See [[Own#Part]].\r\n"
  )
end

T["renameFile: links in a canvas file follow like any other"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.answerConfirmWith(JUST_ONCE)
  local canvasPath = workspacePath
    .. "/Discourse Canvas/Canvas-2026-12-24-1030.md"
  local canvas = helpers.readFile(canvasPath)
  helpers.writeFile(canvasPath, canvas .. "\n[[" .. CLAIM_NAME .. "]]\n")
  renameClaim(plugin)
  eq(helpers.readFile(canvasPath), canvas .. "\n[[CLM - Husks]]\n")
end

T["renameFile: the question names what changes and can be refused"] = function()
  local plugin, workspacePath = makePlugin()
  local question
  rawset(vim.fn, "confirm", function(message, choices)
    question = { message, choices }
    return DISMISSED
  end)
  local before = helpers.readFile(workspacePath .. "/Notes/Plain note.md")
  local messages = helpers.captureNotices(function()
    eq(renameClaim(plugin).path, HUSKS_PATH)
  end)
  eq(question, {
    "Update links\n"
      .. "Do you want to update internal links that link to this file?\n"
      .. "This will affect 1 link in 1 file.",
    "&Always update\nJust &once\n&Do not update",
  })
  eq(messages, {})
  eq(helpers.readFile(workspacePath .. "/Notes/Plain note.md"), before)
end

T["renameFile: always update is kept in the settings"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.answerConfirmWith(ALWAYS_UPDATE)
  renameClaim(plugin)
  eq(plugin.settings.alwaysUpdateLinks, true)
  rawset(vim.fn, "confirm", function()
    error("asked again")
  end)
  local messages = helpers.captureNotices(function()
    fileManager.renameFile(
      plugin,
      workspace.getFileByPath(plugin, HUSKS_PATH),
      "DiscourseGraph/CLM - Shells.md"
    )
  end)
  eq(messages, { "Updated 1 link in 1 file." })
end

T["renameFile: a move that breaks no link asks nothing"] = function()
  local plugin = makePlugin()
  rawset(vim.fn, "confirm", function()
    error("asked")
  end)
  local renamed = fileManager.renameFile(
    plugin,
    workspace.getFileByPath(plugin, "Notes/No frontmatter.md"),
    "Sources/No frontmatter.md"
  )
  eq(renamed.path, "Sources/No frontmatter.md")
end

T["renameFile: names shown in labels follow and others stay"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.answerConfirmWith(JUST_ONCE)
  helpers.writeFile(workspacePath .. "/Old one.md", "")
  helpers.writeFile(
    workspacePath .. "/Links.md",
    table.concat({
      "[Old one](Old%20one.md) [mine](<Old one.md>)",
      '[Old one](Old%20one.md "title") [[./Old one|Old one]] [[Old one|x]]',
    }, "\n")
  )
  fileManager.renameFile(
    plugin,
    workspace.getFileByPath(plugin, "Old one.md"),
    "New [1].md"
  )
  eq(
    helpers.readFile(workspacePath .. "/Links.md"),
    table.concat({
      "[New [1]](New%20[1].md) [mine](<New [1].md>)",
      '[New [1]](New%20[1].md "title") [[New [1]|New [1]]] [[New [1]|x]]',
    }, "\n")
  )
end

T["renameFile: relative links inside a moved file are repaired"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.answerConfirmWith(JUST_ONCE)
  helpers.writeFile(workspacePath .. "/A/Near.md", "")
  helpers.writeFile(workspacePath .. "/A/Moving.md", "[[./Near]] and [[Near]]")
  fileManager.renameFile(
    plugin,
    workspace.getFileByPath(plugin, "A/Moving.md"),
    "B/Moving.md"
  )
  eq(helpers.readFile(workspacePath .. "/B/Moving.md"), "[[Near]] and [[Near]]")
end

T["renameFile: an occupied destination moves nothing"] = function()
  local plugin, workspacePath = makePlugin()
  local before = helpers.readFile(workspacePath .. "/Notes/Plain note.md")
  local renamed, err = fileManager.renameFile(
    plugin,
    workspace.getFileByPath(plugin, CLAIM_PATH),
    QUESTION_PATH
  )
  eq(renamed, nil)
  eq(err.code, "fileExists")
  eq(workspace.exists(workspacePath .. "/" .. CLAIM_PATH), true)
  eq(helpers.readFile(workspacePath .. "/Notes/Plain note.md"), before)
end

T["renameFile: an open buffer follows the file"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.editFile(workspacePath .. "/" .. CLAIM_PATH)
  helpers.answerConfirmWith(DISMISSED)
  fileManager.renameFile(
    plugin,
    workspace.getFileByPath(plugin, CLAIM_PATH),
    "DiscourseGraph/CLM - Husks.md"
  )
  local current = vim.api.nvim_get_current_buf()
  eq(
    vim.fs.normalize(vim.api.nvim_buf_get_name(current)),
    workspacePath .. "/DiscourseGraph/CLM - Husks.md"
  )
  eq(vim.api.nvim_buf_get_lines(current, 0, 1, false), { "---" })
end

T["renameFile: an encoded link in decomposed letters is found"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.answerConfirmWith(JUST_ONCE)
  helpers.writeFile(workspacePath .. "/Caf\195\169 au lait.md", "")
  helpers.writeFile(workspacePath .. "/L.md", "[x](Cafe%CC%81%20au%20lait.md)")
  local cafe = workspace.getFileByPath(plugin, "Caf\195\169 au lait.md")
  fileManager.renameFile(plugin, cafe, "Tea.md")
  eq(helpers.readFile(workspacePath .. "/L.md"), "[x](Tea.md)")
end

return T
