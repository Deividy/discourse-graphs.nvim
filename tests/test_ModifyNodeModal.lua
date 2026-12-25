local helpers = dofile("tests/helpers.lua")
local ModifyNodeModal = require("discourse-graphs.components.ModifyNodeModal")
local nodeForm = dofile("tests/nodeForm.lua")
local pluginRegistry = require("discourse-graphs.plugin")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality

local QUESTION, CLAIM, EVIDENCE = 1, 2, 3
local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local QUESTION_PATH = "DiscourseGraph/"
  .. "QUE - What is the airspeed of an unladen swallow.md"
local EVIDENCE_PATH = "DiscourseGraph/"
  .. "EVD - A five ounce bird cannot carry a one pound coconut.md"

local T = MiniTest.new_set({
  hooks = {
    post_case = helpers.cleanup,
  },
})

local makePlugin = function()
  local workspacePath = helpers.makeWorkspace()
  return helpers.getPlugin(workspacePath), workspacePath
end

local open = function(plugin, params)
  local submitted = {}
  ModifyNodeModal.open(vim.tbl_extend("keep", params, {
    nodeTypes = plugin.settings.nodeTypes,
    plugin = plugin,
    onSubmit = function(submit)
      table.insert(submitted, submit)
    end,
  }))
  return submitted
end

T["modal: content and type are submitted, the title trimmed"] = function()
  local plugin = makePlugin()
  helpers.standInQueryEngine({})
  local submitted = open(plugin, {})
  eq(nodeForm.read(), {
    heading = "Create discourse node",
    content = "",
    placeholder = "Search for existing nodes or enter new content",
    rows = { "", "Type  Select node type", "", "[Cancel]  [Confirm]" },
  })
  nodeForm.write("  Swallows fly  ")
  nodeForm.selectType("Claim")
  nodeForm.press("<Tab><Tab><CR>")
  eq(#submitted, 1)
  eq(submitted[1].title, "Swallows fly")
  eq(submitted[1].nodeType.name, "Claim")
  eq(submitted[1].selectedExistingNode, nil)
  eq(submitted[1].relationshipId, nil)
  eq(submitted[1].relationshipTargetFile, nil)
  eq(nodeForm.findWindow(), nil)
end

T["modal: the initial type and title are prefilled"] = function()
  local plugin = makePlugin()
  helpers.standInQueryEngine({})
  local submitted = open(plugin, {
    initialTitle = "Seeded",
    initialNodeType = plugin.settings.nodeTypes[EVIDENCE],
  })
  eq(nodeForm.read().content, "Seeded")
  eq(nodeForm.hasRow("Type  Evidence"), true)
  nodeForm.press("<CR>")
  eq(submitted[1].title, "Seeded")
  eq(submitted[1].nodeType.name, "Evidence")
end

T["modal: the placeholder follows the mode and the type"] = function()
  local plugin = makePlugin()
  local readPlaceholder = function(params)
    open(plugin, params)
    local placeholder = nodeForm.read().placeholder
    nodeForm.press("<Esc>")
    return placeholder
  end
  local claim = plugin.settings.nodeTypes[CLAIM]
  eq(
    readPlaceholder({ initialNodeType = claim }),
    "Search for existing claim or enter new content"
  )
  eq(readPlaceholder({ disableExistingNodeSearch = true }), "Enter content")
  eq(
    readPlaceholder({
      disableExistingNodeSearch = true,
      initialNodeType = claim,
    }),
    "Enter claim content"
  )
end

T["modal: an incomplete form is not submitted and says nothing"] = function()
  local plugin = makePlugin()
  helpers.standInQueryEngine({})
  local submitted
  local notices = helpers.captureNotices(function()
    submitted = open(plugin, { initialTitle = "a" })
    nodeForm.press("<CR>")
    nodeForm.selectType("Claim")
    nodeForm.press("<S-Tab>")
    nodeForm.write("   ")
    nodeForm.press("<CR>")
  end)
  eq(submitted, {})
  eq(notices, {})
  eq(nodeForm.findWindow() ~= nil, true)
end

T["modal: escape and cancel close the form"] = function()
  local plugin = makePlugin()
  local sourceWinid = vim.api.nvim_get_current_win()
  local params = {
    initialTitle = "a",
    initialNodeType = plugin.settings.nodeTypes[CLAIM],
  }
  local first = open(plugin, params)
  nodeForm.press("<Esc>")
  eq(nodeForm.findWindow(), nil)
  eq(vim.api.nvim_get_current_win(), sourceWinid)
  local second = open(plugin, params)
  nodeForm.press("<Tab><Tab><CR>")
  eq(nodeForm.findWindow(), nil)
  eq({ first, second }, { {}, {} })
end

T["modal: existing nodes are searched from two characters on"] = function()
  local plugin = makePlugin()
  local claim = workspace.getFileByPath(plugin, CLAIM_PATH)
  local searches = helpers.standInQueryEngine({ claim })
  open(plugin, {})
  nodeForm.write("a")
  vim.wait(300)
  eq(searches, {})
  nodeForm.write("ab")
  nodeForm.write(" abc ")
  eq(nodeForm.waitForRow(claim.basename), true)
  eq(searches, { { query = "abc" } })
  nodeForm.selectType("Question")
  vim.wait(300)
  eq(searches[2], {
    query = "abc",
    nodeTypeId = "node_fX2kQ9wLr7TzN0aVbY3cD",
  })
end

T["modal: enter picks the first suggestion with its own type"] = function()
  local plugin = makePlugin()
  local claim = workspace.getFileByPath(plugin, CLAIM_PATH)
  local question = workspace.getFileByPath(plugin, QUESTION_PATH)
  helpers.standInQueryEngine({ claim, question })
  local submitted = open(plugin, { initialTitle = "swallow" })
  eq(nodeForm.waitForRow(question.basename), true)
  nodeForm.press("<CR>")
  eq(nodeForm.read().content, claim.basename)
  eq(nodeForm.hasRow("Type  Claim"), true)
  nodeForm.press("<CR>")
  eq(submitted[1].selectedExistingNode, claim)
  eq(submitted[1].title, claim.basename)
  eq(submitted[1].nodeType.name, "Claim")
end

T["modal: the arrows move through the suggestions"] = function()
  local plugin = makePlugin()
  local claim = workspace.getFileByPath(plugin, CLAIM_PATH)
  local question = workspace.getFileByPath(plugin, QUESTION_PATH)
  helpers.standInQueryEngine({ claim, question })
  local submitted = open(plugin, { initialTitle = "swallow" })
  eq(nodeForm.waitForRow(question.basename), true)
  nodeForm.press("<Down><Down><Up><Down><CR><CR>")
  eq(submitted[1].selectedExistingNode, question)
end

T["modal: confirming with suggestions open keeps the new content"] = function()
  local plugin = makePlugin()
  local claim = workspace.getFileByPath(plugin, CLAIM_PATH)
  helpers.standInQueryEngine({ claim })
  local submitted = open(plugin, {
    initialTitle = "swallow",
    initialNodeType = plugin.settings.nodeTypes[EVIDENCE],
  })
  eq(nodeForm.waitForRow(claim.basename), true)
  nodeForm.press("<S-Tab><CR>")
  eq(submitted[1].selectedExistingNode, nil)
  eq(submitted[1].title, "swallow")
  eq(submitted[1].nodeType.name, "Evidence")
end

T["modal: escape or another type clears the picked node"] = function()
  local plugin = makePlugin()
  local claim = workspace.getFileByPath(plugin, CLAIM_PATH)
  helpers.standInQueryEngine({ claim })
  open(plugin, { initialTitle = "swallow" })
  local pick = function()
    eq(nodeForm.waitForRow(claim.basename), true)
    nodeForm.press("<CR>")
    eq(nodeForm.read().content, claim.basename)
  end
  pick()
  nodeForm.press("<Esc>")
  eq(nodeForm.read().content, "")
  nodeForm.write("swallow")
  pick()
  nodeForm.press("<S-Tab><S-Tab><Down>")
  eq(nodeForm.read().content, "")
  eq(nodeForm.hasRow("Type  Evidence"), true)
end

T["modal: relationships list accepted triples, first by default"] = function()
  local plugin = makePlugin()
  local claim = workspace.getFileByPath(plugin, CLAIM_PATH)
  helpers.standInQueryEngine({})
  local label = 'Relationship with "CLM - Swallows can carry coconuts"  %s'
  local params = {
    initialTitle = "Birds are light",
    initialNodeType = plugin.settings.nodeTypes[EVIDENCE],
    currentFile = claim,
  }
  local first = open(plugin, params)
  eq(nodeForm.hasRow(label:format("is supported by")), true)
  nodeForm.press("<CR>")
  local last = open(plugin, params)
  nodeForm.press("<Tab><Tab><Down>")
  eq(nodeForm.hasRow(label:format("is opposed by")), true)
  nodeForm.press("<Down>")
  eq(nodeForm.hasRow(label:format("No relation")), true)
  nodeForm.press("<S-Tab><S-Tab><CR>")
  eq(first[1].relationshipId, "rel3_Fh3ZuN7wKj5YbQe0TkX4g")
  eq(first[1].relationshipTargetFile, claim)
  eq(last[1].relationshipId, nil)
  eq(last[1].relationshipTargetFile, claim)
end

T["modal: enter on a select offers its options in the picker"] = function()
  local plugin = makePlugin()
  helpers.standInQueryEngine({})
  local shown = helpers.answerSelectWith({ "Claim" })
  open(plugin, {})
  nodeForm.press("<Tab><CR>")
  eq(shown[1].labels, {
    "Select node type",
    "Question",
    "Claim",
    "Evidence",
    "Source",
    "Issue",
  })
  eq(nodeForm.hasRow("Type  Claim"), true)
end

T["modal: the label follows the direction of the triple"] = function()
  local plugin = makePlugin()
  helpers.standInQueryEngine({})
  local submitted = open(plugin, {
    initialTitle = "Why",
    initialNodeType = plugin.settings.nodeTypes[QUESTION],
    currentFile = workspace.getFileByPath(plugin, CLAIM_PATH),
  })
  eq(
    nodeForm.hasRow(
      'Relationship with "CLM - Swallows can carry coconuts"  informs'
    ),
    true
  )
  nodeForm.press("<CR>")
  eq(submitted[1].relationshipId, "rel3_Ik6CxQ0zNm8BeTh3WnA7j")
end

T["modal: provisional triples and relation types are not offered"] = function()
  local plugin = makePlugin()
  pluginRegistry.saveSettings(plugin, function(settings)
    settings.discourseRelations[2].importedFromRid = "orn:obsidian.schema:a/b"
    settings.discourseRelations[2].status = "provisional"
    settings.relationTypes[2].importedFromRid = "orn:obsidian.schema:a/c"
  end)
  helpers.standInQueryEngine({})
  local submitted = open(plugin, {
    initialTitle = "Birds are light",
    initialNodeType = plugin.settings.nodeTypes[EVIDENCE],
    currentFile = workspace.getFileByPath(plugin, CLAIM_PATH),
  })
  eq(
    nodeForm.hasRow(
      'Relationship with "CLM - Swallows can carry coconuts"  No relation'
    ),
    true
  )
  nodeForm.press("<CR>")
  eq(submitted[1].relationshipId, nil)
end

T["modal: no relationship is asked from a plain note"] = function()
  local plugin = makePlugin()
  local plain = workspace.getFileByPath(plugin, "Notes/Plain note.md")
  helpers.standInQueryEngine({})
  local submitted = open(plugin, {
    initialTitle = "Birds are light",
    initialNodeType = plugin.settings.nodeTypes[EVIDENCE],
    currentFile = plain,
  })
  eq(#nodeForm.read().rows, 4)
  nodeForm.press("<CR>")
  eq(submitted[1].relationshipId, nil)
  eq(submitted[1].relationshipTargetFile, plain)
end

T["modal: edit mode starts from the file name and keeps its type"] = function()
  local plugin = makePlugin()
  local evidence = workspace.getFileByPath(plugin, EVIDENCE_PATH)
  local searches = helpers.standInQueryEngine({})
  local submitted = open(plugin, {
    initialFile = evidence,
    initialNodeType = plugin.settings.nodeTypes[EVIDENCE],
    currentFile = workspace.getFileByPath(plugin, CLAIM_PATH),
  })
  eq(nodeForm.read(), {
    heading = "Modify discourse node",
    content = evidence.basename,
    rows = { "", "Type  Evidence", "", "[Cancel]  [Confirm]" },
  })
  nodeForm.write("EVD - Lighter birds")
  nodeForm.press("<Tab><S-Tab><Down><CR>")
  eq(searches, {})
  eq(submitted[1].initialFile, evidence)
  eq(submitted[1].title, "EVD - Lighter birds")
  eq(submitted[1].nodeType.name, "Evidence")
  eq(submitted[1].relationshipId, nil)
end

T["modal: the title is cut so the file name fits 255 bytes"] = function()
  local plugin = makePlugin()
  helpers.standInQueryEngine({})
  local submitted = open(plugin, {
    initialNodeType = plugin.settings.nodeTypes[CLAIM],
  })
  nodeForm.write(string.rep("a", 244) .. "éé" .. string.rep("b", 20))
  eq(nodeForm.hasRow("Character limit reached"), true)
  nodeForm.press("<CR>")
  eq(submitted[1].title, string.rep("a", 244) .. "é")
  eq(#("CLM - " .. submitted[1].title .. ".md"), 255)
end

T["modal: an error of the submit handler keeps the form open"] = function()
  local plugin = makePlugin()
  helpers.standInQueryEngine({})
  local fail = function()
    error("disk full", 0)
  end
  local notices = helpers.captureNotices(function()
    open(plugin, {
      initialTitle = "Title",
      initialNodeType = plugin.settings.nodeTypes[CLAIM],
      onSubmit = fail,
    })
    nodeForm.press("<CR>")
    eq(nodeForm.read().content, "Title")
    nodeForm.press("<Esc>")
    open(plugin, {
      initialFile = workspace.getFileByPath(plugin, EVIDENCE_PATH),
      initialNodeType = plugin.settings.nodeTypes[EVIDENCE],
      onSubmit = fail,
    })
    nodeForm.press("<CR>")
  end)
  eq(notices, {
    "Error creating node: disk full",
    "Error modifying node: disk full",
  })
end

return T
