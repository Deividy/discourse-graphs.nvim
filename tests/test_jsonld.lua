local helpers = dofile("tests/helpers.lua")
local collectGraph = require("discourse-graphs.views.collectGraph").collectGraph
local json = require("discourse-graphs.lib.json")
local jsonld = require("discourse-graphs.views.jsonld")
local relationsFile = require("discourse-graphs.relations.relationsFile")
local relationsStore = require("discourse-graphs.relations.relationsStore")
local supabaseContext = require("discourse-graphs.sync.supabaseContext")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local CLAIM = "CLM - Swallows can carry coconuts"

local getData = function(plugin)
  return jsonld.getJsonLdData(plugin, collectGraph(plugin))
end

local listRecords = function(data, key, value)
  return vim.tbl_filter(function(record)
    return record[key] == value
  end, data["@graph"])
end

T["json-ld: every end of a relation is a node with a known type"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local graph = collectGraph(plugin)
  local data = getData(plugin)
  eq(data["@id"], supabaseContext.getLocalSpaceUri(plugin))

  local typesById = {}
  for _, record in ipairs(data["@graph"]) do
    if record["@id"] then
      eq(typesById[record["@id"]], nil)
      typesById[record["@id"]] = record["@type"]
    end
  end
  local relations = listRecords(data, "@type", "relationInstance")
  local accepted = vim.tbl_filter(function(relation)
    return not relation.isTentative
  end, graph.relations)
  eq(#relations, #accepted)
  for _, relation in ipairs(relations) do
    eq(typesById[relation.predicate], "relationDef")
    eq(typesById[typesById[relation.source]], "nodeSchema")
    eq(typesById[typesById[relation.destination]], "nodeSchema")
  end
end

T["json-ld: node types and both directions of a relation"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local data = getData(plugin)
  local claim = listRecords(data, "label", "Claim")[1]
  eq({ claim["@type"], claim.prefix }, { "nodeSchema", "CLM" })
  eq(claim.subClassOf, "dg:Claim")

  local relationType = plugin.settings.relationTypes[1]
  local relation = listRecords(data, "label", relationType.label)[1]
  local inverse = listRecords(data, "inverseOf", relation["@id"])[1]
  eq(inverse.label, relationType.complement)
  eq(inverse.domain, relation.range)
  eq(inverse.range, relation.domain)
end

T["json-ld: links lead to nodes, code and other links stay"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local nodeTypeId = plugin.settings.nodeTypes[1].id
  local lines = {
    "---",
    "nodeTypeId: " .. nodeTypeId,
    "nodeInstanceId: 019d7399-0000-7000-8000-0000000000aa",
    "---",
    string.format("[[%s]] and [[%s|it]], [[Nothing]]", CLAIM, CLAIM),
    string.format("`[[%s]]` ![[%s]]", CLAIM, CLAIM),
    "```",
    string.format("[[%s]]", CLAIM),
    "```",
  }
  helpers.writeFile(workspacePath .. "/QUE - a.md", table.concat(lines, "\n"))
  local data = getData(plugin)
  local claimId = listRecords(data, "title", CLAIM)[1]["@id"]
  local question = listRecords(data, "title", "QUE - a")[1]
  eq(
    question.content,
    table.concat({
      string.format(
        "[%s](%s) and [it](%s), [[Nothing]]",
        CLAIM,
        claimId,
        claimId
      ),
      string.format("`[[%s]]` ![[%s]]", CLAIM, CLAIM),
      "```",
      string.format("[[%s]]", CLAIM),
      "```",
    }, "\n")
  )
  eq(
    vim.endswith(question["@id"], "/019d7399-0000-7000-8000-0000000000aa"),
    true
  )
end

T["json-ld: only accepted relations are exported"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local data = relationsFile.loadRelations(plugin)
  local count = #collectGraph(plugin).relations
  local countExported = function(tentative)
    for id in pairs(data.relations) do
      relationsStore.updateRelation(plugin, id, { tentative = tentative })
    end
    return #listRecords(getData(plugin), "@type", "relationInstance")
  end
  eq({ countExported(false), countExported(true) }, { 0, count })
end

T["json-ld: the context declares every key of the records"] = function()
  local data = getData(helpers.getPlugin(helpers.makeWorkspace()))
  for _, record in ipairs(data["@graph"]) do
    for key in pairs(record) do
      local isKeyword = vim.startswith(key, "@")
      eq({ key, isKeyword or data["@context"][key] ~= nil }, { key, true })
    end
  end
end

T["json-ld: an imported node keeps the id of its own space"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local importedFromRid = "orn:obsidian.note:other/n1"
  helpers.writeFile(
    workspacePath .. "/import/Other/n.md",
    string.format(
      '---\nnodeTypeId: %s\nnodeInstanceId: n1\nimportedFromRid: "%s"\n---\n',
      plugin.settings.nodeTypes[1].id,
      importedFromRid
    )
  )
  eq(#listRecords(getData(plugin), "@id", importedFromRid), 1)
end

T["json-ld: the command writes the file and says where"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local path = workspacePath .. "/out.json"
  helpers.answerInputWith({ path })
  local notices = helpers.captureNotices(function()
    jsonld.exportJsonLd(plugin)
  end)
  local count = #collectGraph(plugin).nodes
  eq(notices, { string.format("Exported %d nodes to %s.", count, path) })
  eq(json.decode(helpers.readFile(path))["@id"], getData(plugin)["@id"])

  local empty = helpers.getPlugin(helpers.makeEmptyWorkspace())
  eq(
    helpers.captureNotices(function()
      jsonld.exportJsonLd(empty)
    end),
    { "No discourse nodes yet" }
  )
end

return T
