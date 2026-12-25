local helpers = dofile("tests/helpers.lua")
local RelationshipSection =
  require("discourse-graphs.components.RelationshipSection")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local json = require("discourse-graphs.utils.json")
local relationJsonUtils =
  require("discourse-graphs.components.canvas.utils.relationJsonUtils")
local relationsStore = require("discourse-graphs.utils.relationsStore")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality

local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local CLAIM_TYPE = "node_Hq8-mPz4RtUe1WsXoK6Jv"
local QUESTION_TYPE = "node_fX2kQ9wLr7TzN0aVbY3cD"
local EVIDENCE_TYPE = "node_Zc5Lw_0yBnG7dTfAqE2Ri"
local CLAIM_ID = "019d7372-cace-7db2-ae9a-112f98f64454"
local QUESTION_ID = "019d7372-cabd-7711-9949-64e7118e47ba"
local SOURCE_ID = "019d7372-cae0-7c15-8f3e-5b2d9a40c7e1"
local TENTATIVE_RELATION_ID = "019d7380-2a3b-7c4d-8e5f-1b2c3d4e5f60"
local SUPPORTS = "relation_Av7QpX2mKe9TzLw4NcR0b"
local OPPOSES = "relation_Bd3WnY8sJf1UxMv6PgT5c"
local INFORMS = "relation_Ce9ZrK4tHg2VyNb7QhU1d"
local CONSISTENT_WITH = "rel_Df1XsL5uIh3WzOc8RiV2e"
local EVIDENCE_SUPPORTS_CLAIM = "rel3_Fh3ZuN7wKj5YbQe0TkX4g"
local CLAIM_CONSISTENT_WITH_CLAIM = "rel3_Hj5BwP9yMl7AdSg2VmZ6i"
local EVIDENCE_INFORMS_QUESTION = "rel3_Eg2YtM6vJi4XaPd9SjW3f"
local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local QUESTION_PATH =
  "DiscourseGraph/QUE - What is the airspeed of an unladen swallow.md"
local EVIDENCE_PATH =
  "DiscourseGraph/EVD - A five ounce bird cannot carry a one pound coconut.md"
local IMPORTED_PATH = "import/Other Vault/CLM - Imported claim.md"
local PLAIN_PATH = "Notes/Plain note.md"
local HINT = "💡 You can link with: "
local NODE_PROMPT =
  "Node to link with: Search nodes (type at least 2 characters)... "

local getFile = function(plugin, path)
  return assert(workspace.getFileByPath(plugin, path))
end

local readRelations = function(plugin)
  return assert(
    json.decode(
      helpers.readFile(
        plugin.workspacePath .. "/.discourse-graphs/relations.json"
      )
    )
  ).relations
end

local listRelationsOfType = function(plugin, relationTypeId)
  local relations = readRelations(plugin)
  local matches = {}
  for _, id in ipairs(json.keys(relations)) do
    if relations[id].type == relationTypeId then
      table.insert(matches, relations[id])
    end
  end
  return matches
end

local getInstanceId = function(plugin, path)
  return frontmatterUtils.getFrontmatter(getFile(plugin, path)).nodeInstanceId
end

local answerUiWith = function(answers)
  local shown = {}
  vim.ui.select = function(items, options, onChoice)
    table.insert(shown, {
      prompt = options.prompt,
      labels = vim.tbl_map(options.format_item or tostring, items),
    })
    local answer = table.remove(answers.select, 1)
    onChoice(answer and items[answer], answer)
  end
  vim.ui.input = function(options, onSubmit)
    table.insert(shown, { prompt = options.prompt })
    onSubmit(table.remove(answers.input, 1))
  end
  return shown
end

T["relation types: a claim lists each type once per direction"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(RelationshipSection.getAvailableRelationTypes(plugin, CLAIM_TYPE), {
    { id = SUPPORTS, label = "is supported by", isSource = false },
    { id = OPPOSES, label = "is opposed by", isSource = false },
    { id = CONSISTENT_WITH, label = "consistent with", isSource = true },
    { id = INFORMS, label = "informs", isSource = true },
  })
end

T["relation types: a file without a node type has none"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(RelationshipSection.getAvailableRelationTypes(plugin, nil), {})
end

T["relation types: a provisional triple is not offered"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  for _, relation in ipairs(plugin.settings.discourseRelations) do
    relation.importedFromRid = "orn:obsidian.schema:a1b2c3d4e5f60718/x"
    relation.status = "provisional"
  end
  eq(RelationshipSection.getAvailableRelationTypes(plugin, CLAIM_TYPE), {})
end

T["relation types: the compatible node types are the other side"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local listNames = function(selectedRelationType, activeNodeTypeId)
    return vim.tbl_map(
      function(nodeType)
        return nodeType.name
      end,
      RelationshipSection.getCompatibleNodeTypes({
        plugin = plugin,
        selectedRelationType = selectedRelationType,
        activeNodeTypeId = activeNodeTypeId,
      })
    )
  end
  eq(listNames({ id = SUPPORTS, isSource = false }, CLAIM_TYPE), { "Evidence" })
  eq(listNames({ id = INFORMS, isSource = false }, QUESTION_TYPE), {
    "Evidence",
    "Claim",
  })
  eq(listNames({ id = SUPPORTS, isSource = true }, CLAIM_TYPE), {})
  eq(listNames(nil, CLAIM_TYPE), {})
end

T["grouping: groups follow type and direction, first seen first"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local current = RelationshipSection.loadCurrentRelationships(
    plugin,
    getFile(plugin, CLAIM_PATH)
  )
  local describe = function(groups)
    return vim.tbl_map(function(group)
      return {
        group.relationTypeOptions.label,
        group.relationTypeOptions.isSource,
        vim.tbl_map(function(entry)
          return entry.file.basename
        end, group.linkedEntries),
      }
    end, groups)
  end
  eq(describe(current.acceptedGroups), {
    {
      "informs",
      true,
      { "QUE - What is the airspeed of an unladen swallow" },
    },
    { "is supported by", false, { "@python1975Grail" } },
    { "is opposed by", false, {} },
    { "consistent with", true, { "@python1975Grail" } },
  })
  eq(describe(current.tentativeGroups), {
    { "is supported by", false, { "CLM - Imported claim" } },
  })
end

T["grouping: a relation of an unconfigured type is skipped"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local groups = RelationshipSection.buildGroupedRelations({
    {
      id = "a",
      type = "deleted",
      source = CLAIM_ID,
      destination = SOURCE_ID,
    },
  }, { [CLAIM_ID] = true }, plugin)
  eq(groups, {})
end

T["grouping: a file that is not a node has no groups"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(
    RelationshipSection.loadCurrentRelationships(
      plugin,
      getFile(plugin, PLAIN_PATH)
    ),
    { acceptedGroups = {}, tentativeGroups = {} }
  )
end

T["render: the section lists accepted, tentative and add"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local rendered = RelationshipSection.render({
    plugin = plugin,
    activeFile = getFile(plugin, CLAIM_PATH),
    showTentative = true,
  })
  eq(rendered.lines, {
    "Current Relationships",
    "→ informs",
    "    QUE - What is the airspeed of an unladen swallow  ×",
    "← is supported by",
    "    @python1975Grail  ×",
    "→ consistent with",
    "    @python1975Grail  ×",
    "",
    "Hide (1) tentative relation",
    "← is supported by",
    "    CLM - Imported claim  (Relation by Ada, imported from space Workspace a1b2c3d4...)  ✓",
    "",
    "[Add a new relation]",
  })
  eq(rendered.rows[3].kind, "entry")
  eq(rendered.rows[3].isTentative, false)
  eq(rendered.rows[9].kind, "toggleTentative")
  eq(rendered.rows[11].isTentative, true)
  eq(rendered.rows[13].kind, "add")
end

T["render: hidden tentative relations leave only the toggle"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local rendered = RelationshipSection.render({
    plugin = plugin,
    activeFile = getFile(plugin, IMPORTED_PATH),
    showTentative = false,
  })
  eq(rendered.lines, {
    "Show (1) tentative relation",
    "",
    "[Add a new relation]",
  })
end

T["render: a node without relations shows only the add button"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local rendered = RelationshipSection.render({
    plugin = plugin,
    activeFile = getFile(plugin, EVIDENCE_PATH),
    showTentative = true,
  })
  eq(rendered.lines, { "[Add a new relation]" })
end

T["render: the info text names the author or the space alone"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  relationsStore.addRelationNoCheck(plugin, {
    type = INFORMS,
    source = SOURCE_ID,
    destination = QUESTION_ID,
    authorId = 3,
  })
  relationsStore.addRelationNoCheck(plugin, {
    type = OPPOSES,
    source = SOURCE_ID,
    destination = QUESTION_ID,
    importedFromRid = "orn:obsidian.relation:a1b2c3d4e5f60718/r",
  })
  local rendered = RelationshipSection.render({
    plugin = plugin,
    activeFile = getFile(plugin, QUESTION_PATH),
    showTentative = true,
  })
  eq(rendered.lines[4], "    @python1975Grail  (Relation by Grace)  ×")
  eq(
    rendered.lines[6],
    "    @python1975Grail  (Imported from space Workspace a1b2c3d4...)  ×"
  )
end

local captureAddNotices = function(count, run)
  local notices = {}
  local notify = vim.notify
  vim.notify = function(message)
    table.insert(notices, message)
  end
  local ok, err = pcall(run)
  vim.wait(5000, function()
    return #notices >= count
  end, 5)
  vim.notify = notify
  assert(ok, err)
  return notices
end

T["add: the active node is the source when the option says so"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local notices = captureAddNotices(1, function()
    RelationshipSection.addRelationship({
      plugin = plugin,
      activeFile = getFile(plugin, CLAIM_PATH),
      selectedRelationType = { id = OPPOSES, label = "x", isSource = true },
      selectedNode = getFile(plugin, QUESTION_PATH),
    })
  end)
  local added = listRelationsOfType(plugin, OPPOSES)[2]
  eq(added.source, CLAIM_ID)
  eq(added.destination, QUESTION_ID)
  eq(notices, {
    "Successfully added opposes with QUE - What is the airspeed of an unladen swallow",
  })
end

T["add: the selected node is the source for a complement option"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  helpers.captureNotices(function()
    RelationshipSection.addRelationship({
      plugin = plugin,
      activeFile = getFile(plugin, CLAIM_PATH),
      selectedRelationType = { id = SUPPORTS, label = "x", isSource = false },
      selectedNode = getFile(plugin, EVIDENCE_PATH),
    })
  end)
  local added = listRelationsOfType(plugin, SUPPORTS)[3]
  eq(added.source, getInstanceId(plugin, EVIDENCE_PATH))
  eq(added.destination, CLAIM_ID)
end

T["add: an existing relation in either direction is reported"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local before = helpers.readFile(
    plugin.workspacePath .. "/.discourse-graphs/relations.json"
  )
  local notices = helpers.captureNotices(function()
    RelationshipSection.addRelationship({
      plugin = plugin,
      activeFile = getFile(plugin, QUESTION_PATH),
      selectedRelationType = { id = INFORMS, label = "x", isSource = true },
      selectedNode = getFile(plugin, CLAIM_PATH),
    })
  end)
  eq(notices, {
    "This informs relation already exists between these nodes.",
  })
  eq(
    helpers.readFile(
      plugin.workspacePath .. "/.discourse-graphs/relations.json"
    ),
    before
  )
end

T["add: a file that is not a node cannot be linked"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local notices = helpers.captureNotices(function()
    RelationshipSection.addRelationship({
      plugin = plugin,
      activeFile = getFile(plugin, CLAIM_PATH),
      selectedRelationType = { id = INFORMS, label = "x", isSource = true },
      selectedNode = getFile(plugin, PLAIN_PATH),
    })
  end)
  eq(notices, {
    "Could not resolve node instance IDs for the selected files.",
  })
end

T["add: without a node or a known type nothing happens"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local before = helpers.readFile(
    plugin.workspacePath .. "/.discourse-graphs/relations.json"
  )
  local notices = helpers.captureNotices(function()
    RelationshipSection.addRelationship({
      plugin = plugin,
      activeFile = getFile(plugin, CLAIM_PATH),
      selectedRelationType = { id = INFORMS, label = "x", isSource = true },
    })
    RelationshipSection.addRelationship({
      plugin = plugin,
      activeFile = getFile(plugin, CLAIM_PATH),
      selectedRelationType = { id = "deleted", label = "x", isSource = true },
      selectedNode = getFile(plugin, QUESTION_PATH),
    })
  end)
  eq(notices, {})
  eq(
    helpers.readFile(
      plugin.workspacePath .. "/.discourse-graphs/relations.json"
    ),
    before
  )
end

T["search: compatible nodes are found by title"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local results, searchError = RelationshipSection.searchNodes({
    plugin = plugin,
    activeFile = getFile(plugin, EVIDENCE_PATH),
    selectedRelationType = { id = INFORMS, label = "informs", isSource = true },
    query = "airspeed",
  })
  eq(searchError, nil)
  eq(
    vim.tbl_map(function(file)
      return file.path
    end, results),
    { QUESTION_PATH }
  )
end

T["search: a node linked by a legacy frontmatter key is left out"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local results = RelationshipSection.searchNodes({
    plugin = plugin,
    activeFile = getFile(plugin, CLAIM_PATH),
    selectedRelationType = { id = INFORMS, label = "informs", isSource = true },
    query = "airspeed",
  })
  eq(results, {})
end

T["search: each refusal has upstream's message"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local search = function(path, selectedRelationType, query)
    local _, searchError = RelationshipSection.searchNodes({
      plugin = plugin,
      activeFile = getFile(plugin, path),
      selectedRelationType = selectedRelationType,
      query = query,
    })
    return searchError
  end
  local informs = { id = INFORMS, label = "informs", isSource = true }
  eq(
    search(PLAIN_PATH, informs, "air"),
    "Active file does not have a node type"
  )
  eq(search(CLAIM_PATH, nil, "air"), "Please select a relationship type first")
  eq(
    search(CLAIM_PATH, { id = SUPPORTS, isSource = true }, "air"),
    "No compatible node types available for the selected relation type"
  )
  eq(
    search(CLAIM_PATH, informs, "zzzz"),
    "No matching nodes found. Try a different search term."
  )
  eq(search(CLAIM_PATH, informs, "z"), nil)
end

T["delete: the relation goes by source, destination and type"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local claim = getFile(plugin, CLAIM_PATH)
  local current = RelationshipSection.loadCurrentRelationships(plugin, claim)
  local group = current.acceptedGroups[1]
  local notices = helpers.captureNotices(function()
    RelationshipSection.deleteRelationship(
      plugin,
      group.linkedEntries[1],
      group.relationTypeOptions.id
    )
  end)
  eq(notices, {
    "Successfully removed informs with QUE - What is the airspeed of an unladen swallow",
  })
  eq(listRelationsOfType(plugin, INFORMS), {})
  eq(#json.keys(readRelations(plugin)), 4)
end

T["accept: a tentative relation is accepted and keeps its RID"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  RelationshipSection.acceptRelation(plugin, TENTATIVE_RELATION_ID)
  local relation = readRelations(plugin)[TENTATIVE_RELATION_ID]
  eq(relation.tentative, true)
  eq(
    relation.importedFromRid,
    "orn:obsidian.relation:a1b2c3d4e5f60718/" .. TENTATIVE_RELATION_ID
  )
end

T["add flow: cancelling the relation type picker adds nothing"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local shown = answerUiWith({ select = { 4, 1 }, input = { "airspeed" } })
  local notices = helpers.captureNotices(function()
    RelationshipSection.openAddRelationship({
      plugin = plugin,
      file = getFile(plugin, EVIDENCE_PATH),
    })
  end)
  eq(shown, {
    {
      prompt = "Relationship Type: Select relation type",
      labels = { "informs", "supports", "opposes" },
    },
  })
  eq(notices, {})
end

T["add flow: a type, a query, a node and confirm add the relation"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local shown = answerUiWith({ select = { 1, 1, 1 }, input = { " airspeed " } })
  local notices = captureAddNotices(1, function()
    RelationshipSection.openAddRelationship({
      plugin = plugin,
      file = getFile(plugin, EVIDENCE_PATH),
    })
  end)
  eq(shown[2], { prompt = HINT .. "Question " .. NODE_PROMPT })
  eq(shown[3], {
    prompt = "Node to link with:",
    labels = { "QUE - What is the airspeed of an unladen swallow" },
  })
  eq(shown[4].labels, { "Confirm", "Cancel" })
  eq(notices, {
    "Successfully added informs with QUE - What is the airspeed of an unladen swallow",
  })
  local added = listRelationsOfType(plugin, INFORMS)[2]
  eq(added.source, getInstanceId(plugin, EVIDENCE_PATH))
  eq(added.destination, QUESTION_ID)
end

T["add flow: cancel after picking a node adds nothing"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  answerUiWith({ select = { 1, 1, 2 }, input = { "airspeed" } })
  local endCount = 0
  RelationshipSection.openAddRelationship({
    plugin = plugin,
    file = getFile(plugin, EVIDENCE_PATH),
    onEnd = function()
      endCount = endCount + 1
    end,
  })
  eq(#listRelationsOfType(plugin, INFORMS), 1)
  eq(endCount, 1)
end

T["search: one character outside the basic plane has two units"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local _, searchError = RelationshipSection.searchNodes({
    plugin = plugin,
    activeFile = getFile(plugin, EVIDENCE_PATH),
    selectedRelationType = { id = INFORMS, label = "x", isSource = true },
    query = "é",
  })
  eq(searchError, nil)
  _, searchError = RelationshipSection.searchNodes({
    plugin = plugin,
    activeFile = getFile(plugin, EVIDENCE_PATH),
    selectedRelationType = { id = INFORMS, label = "x", isSource = true },
    query = "🦜",
  })
  eq(searchError, "No matching nodes found. Try a different search term.")
end

T["search: a query engine that throws becomes the search error"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  helpers.standIn("services.QueryEngine", {
    new = function()
      error("Search broke", 0)
    end,
  })
  local results, searchError = RelationshipSection.searchNodes({
    plugin = plugin,
    activeFile = getFile(plugin, EVIDENCE_PATH),
    selectedRelationType = { id = INFORMS, label = "x", isSource = true },
    query = "swallow",
  })
  eq(results, {})
  eq(searchError, "Search broke")
end

T["add flow: a single relation type is selected by itself"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local shown = answerUiWith({ select = {}, input = {} })
  helpers.captureNotices(function()
    RelationshipSection.openAddRelationship({
      plugin = plugin,
      file = getFile(plugin, QUESTION_PATH),
    })
  end)
  eq(shown, {
    { prompt = HINT .. "Evidence Claim " .. NODE_PROMPT },
  })
end

T["add flow: a search without results says so"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  answerUiWith({ select = { 1 }, input = { "zzzz" } })
  local notices = helpers.captureNotices(function()
    RelationshipSection.openAddRelationship({
      plugin = plugin,
      file = getFile(plugin, EVIDENCE_PATH),
    })
  end)
  eq(
    notices[1],
    "Search error: No matching nodes found. Try a different search term."
  )
end

T["relation json: missing ends are named in the notice"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local result
  local notices = helpers.captureNotices(function()
    result = relationJsonUtils.addRelationToRelationsJson({
      plugin = plugin,
      sourceFile = getFile(plugin, PLAIN_PATH),
      targetFile = getFile(plugin, "Notes/No frontmatter.md"),
      relationTypeId = SUPPORTS,
    })
  end)
  eq(result, { alreadyExisted = false })
  eq(notices, {
    "Could not create relation: source (Plain note) and target (No frontmatter) could not be resolved as discourse nodes.",
  })
end

T["relation json: two nodes get a relation with its instance id"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local result = relationJsonUtils.addRelationToRelationsJson({
    plugin = plugin,
    sourceFile = getFile(plugin, EVIDENCE_PATH),
    targetFile = getFile(plugin, CLAIM_PATH),
    relationTypeId = SUPPORTS,
  })
  eq(result.alreadyExisted, false)
  eq(readRelations(plugin)[result.relationInstanceId].destination, CLAIM_ID)
  local again = relationJsonUtils.addRelationToRelationsJson({
    plugin = plugin,
    sourceFile = getFile(plugin, CLAIM_PATH),
    targetFile = getFile(plugin, EVIDENCE_PATH),
    relationTypeId = SUPPORTS,
  })
  eq(again, {
    alreadyExisted = true,
    relationInstanceId = result.relationInstanceId,
  })
end

T["if requested: the new file is the source of a forward triple"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  relationJsonUtils.addRelationIfRequested(
    plugin,
    getFile(plugin, EVIDENCE_PATH),
    {
      relationshipId = EVIDENCE_SUPPORTS_CLAIM,
      relationshipTargetFile = getFile(plugin, CLAIM_PATH),
    }
  )
  local added = listRelationsOfType(plugin, SUPPORTS)[3]
  eq(added.source, getInstanceId(plugin, EVIDENCE_PATH))
  eq(added.destination, CLAIM_ID)
end

T["if requested: the context file is the source when reversed"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  relationJsonUtils.addRelationIfRequested(
    plugin,
    getFile(plugin, QUESTION_PATH),
    {
      relationshipId = EVIDENCE_INFORMS_QUESTION,
      relationshipTargetFile = getFile(plugin, EVIDENCE_PATH),
    }
  )
  local added = listRelationsOfType(plugin, INFORMS)[2]
  eq(added.source, getInstanceId(plugin, EVIDENCE_PATH))
  eq(added.destination, QUESTION_ID)
end

T["if requested: a same type triple keeps the new file as source"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  relationJsonUtils.addRelationIfRequested(
    plugin,
    getFile(plugin, IMPORTED_PATH),
    {
      relationshipId = CLAIM_CONSISTENT_WITH_CLAIM,
      relationshipTargetFile = getFile(plugin, CLAIM_PATH),
    }
  )
  local added = listRelationsOfType(plugin, CONSISTENT_WITH)[2]
  eq(added.source, "019d7380-1f2a-7b3c-9d4e-0a1b2c3d4e5f")
  eq(added.destination, CLAIM_ID)
end

T["if requested: nothing is added without a matching request"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local before = helpers.readFile(
    plugin.workspacePath .. "/.discourse-graphs/relations.json"
  )
  local claim = getFile(plugin, CLAIM_PATH)
  local question = getFile(plugin, QUESTION_PATH)
  local requests = {
    { file = claim, params = {} },
    { file = claim, params = { relationshipId = EVIDENCE_SUPPORTS_CLAIM } },
    {
      file = claim,
      params = {
        relationshipId = EVIDENCE_SUPPORTS_CLAIM,
        relationshipTargetFile = claim,
      },
    },
    {
      file = claim,
      params = {
        relationshipId = "missing",
        relationshipTargetFile = question,
      },
    },
    {
      file = claim,
      params = {
        relationshipId = EVIDENCE_SUPPORTS_CLAIM,
        relationshipTargetFile = question,
      },
    },
    {
      file = getFile(plugin, PLAIN_PATH),
      params = {
        relationshipId = EVIDENCE_SUPPORTS_CLAIM,
        relationshipTargetFile = claim,
      },
    },
  }
  for _, request in ipairs(requests) do
    relationJsonUtils.addRelationIfRequested(
      plugin,
      request.file,
      request.params
    )
  end
  eq(
    helpers.readFile(
      plugin.workspacePath .. "/.discourse-graphs/relations.json"
    ),
    before
  )
  eq(EVIDENCE_TYPE, "node_Zc5Lw_0yBnG7dTfAqE2Ri")
end

return T
