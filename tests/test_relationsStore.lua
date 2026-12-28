local helpers = dofile("tests/helpers.lua")
local frontmatterUtils = require("discourse-graphs.host.frontmatter")
local json = require("discourse-graphs.lib.json")
local relationsFile = require("discourse-graphs.relations.relationsFile")
local relationsStore = require("discourse-graphs.relations.relationsStore")
local storeNewRelation = require("discourse-graphs.relations.storeNewRelation")
local workspace = require("discourse-graphs.host.workspace")

local eq = MiniTest.expect.equality

local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local CLAIM_ID = "019d7372-cace-7db2-ae9a-112f98f64454"
local QUESTION_ID = "019d7372-cabd-7711-9949-64e7118e47ba"
local SOURCE_ID = "019d7372-cae0-7c15-8f3e-5b2d9a40c7e1"
local IMPORTED_ID = "019d7380-1f2a-7b3c-9d4e-0a1b2c3d4e5f"
local IMPORTED_RID = "orn:obsidian.note:a1b2c3d4e5f60718/" .. IMPORTED_ID
local INFORMS_RELATION_ID = "019d7372-cae5-7f83-a4dd-9394fac7757a"
local TENTATIVE_RELATION_ID = "019d7380-2a3b-7c4d-8e5f-1b2c3d4e5f60"
local SUPPORTS = "relation_Av7QpX2mKe9TzLw4NcR0b"
local OPPOSES = "relation_Bd3WnY8sJf1UxMv6PgT5c"
local INFORMS = "relation_Ce9ZrK4tHg2VyNb7QhU1d"
local CONSISTENT_WITH = "rel_Df1XsL5uIh3WzOc8RiV2e"
local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local EVIDENCE_PATH =
  "DiscourseGraph/EVD - A five ounce bird cannot carry a one pound coconut.md"
local IMPORTED_PATH = "import/Other Vault/CLM - Imported claim.md"
local SOURCE_PATH = "Sources/@python1975Grail.md"
local FIXTURE_LAST_MODIFIED = '"lastModified": 1782377302638'
local UUID_PATTERN = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-7%x%x%x%-%x%x%x%x%-%x+$"

local relationsPath = function(workspacePath)
  return workspacePath .. "/.discourse-graphs/relations.json"
end

local readRelationsFile = function(workspacePath)
  return helpers.readFile(relationsPath(workspacePath))
end

local decodeRelationsFile = function(workspacePath)
  return assert(json.decode(readRelationsFile(workspacePath)))
end

local listIds = function(relations)
  return vim.tbl_map(function(relation)
    return relation.id
  end, relations)
end

local getFile = function(plugin, path)
  return assert(workspace.getFileByPath(plugin, path))
end

T["relationsStore: loading keeps relations and unknown fields"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local data = relationsFile.loadRelations(plugin)
  eq(data.version, 1)
  eq(data.lastModified, 1782377302638)
  eq(#json.keys(data.relations), 5)
  eq(
    data.relations["019d7373-0a10-7c22-b1aa-2f4e6d8c0b13"].author,
    "9f8e7d6c5b4a3921"
  )
  eq(data.relations[TENTATIVE_RELATION_ID].tentative, false)
end

T["relationsStore: a missing file loads as the default file"] = function()
  local plugin = helpers.getPlugin(helpers.makeEmptyWorkspace())
  local data = relationsFile.loadRelations(plugin)
  eq(json.encode(data), '{"version":1,"lastModified":0,"relations":{}}')
end

T["relationsStore: an unparseable file loads as the default"] = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(relationsPath(workspacePath), '{ "version": 1, ')
  local data = relationsFile.loadRelations(helpers.getPlugin(workspacePath))
  eq(json.encode(data), '{"version":1,"lastModified":0,"relations":{}}')
end

T["relationsStore: a wrongly shaped file loads as the default"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local wrongShapes = {
    '{"version":"1","lastModified":5,"relations":{"a":{"id":"a"}}}',
    '{"version":1,"relations":{"a":{"id":"a"}}}',
    '{"version":1,"lastModified":5,"relations":null}',
    '{"version":1,"lastModified":5,"relations":"none"}',
    "null",
    "5",
  }
  for _, content in ipairs(wrongShapes) do
    helpers.writeFile(relationsPath(workspacePath), content)
    local data, loadError = relationsFile.loadRelations(plugin)
    eq(loadError.code, "malformedJson")
    eq(json.encode(data), '{"version":1,"lastModified":0,"relations":{}}')
  end
end

T["relationsStore: loading accepts any version number"] = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(
    relationsPath(workspacePath),
    '{"version":7,"lastModified":5,"relations":{}}'
  )
  eq(relationsFile.loadRelations(helpers.getPlugin(workspacePath)).version, 7)
end

T["relationsStore: loading drops unknown top level keys"] = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(
    relationsPath(workspacePath),
    '{"extra":true,"version":1,"lastModified":5,"relations":{}}'
  )
  local data = relationsFile.loadRelations(helpers.getPlugin(workspacePath))
  eq(json.keys(data), { "version", "lastModified", "relations" })
end

T["relationsStore: saving writes JSON with a new lastModified"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local before = readRelationsFile(workspacePath)
  local data = relationsFile.loadRelations(plugin)
  eq(relationsStore.saveRelations(plugin, data), true)

  local after = readRelationsFile(workspacePath)
  local written = decodeRelationsFile(workspacePath)
  eq(written.lastModified > 1782377302638, true)
  eq(
    after,
    (
      before:gsub(
        FIXTURE_LAST_MODIFIED,
        string.format('"lastModified": %d', written.lastModified)
      )
    )
  )
  eq(after:sub(-1), "}")
end

T["relationsStore: saving creates the file when it is missing"] = function()
  local workspacePath = helpers.makeEmptyWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  relationsStore.saveRelations(plugin, relationsFile.loadRelations(plugin))
  local written = decodeRelationsFile(workspacePath)
  eq(
    readRelationsFile(workspacePath),
    string.format(
      '{\n  "version": 1,\n  "lastModified": %d,\n  "relations": {}\n}',
      written.lastModified
    )
  )
end

T["relationsStore: a new relation is appended byte for byte"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local before = readRelationsFile(workspacePath)
  local id = storeNewRelation.addRelationNoCheck(plugin, {
    type = OPPOSES,
    source = QUESTION_ID,
    destination = SOURCE_ID,
  })

  eq(id:match(UUID_PATTERN) ~= nil, true)
  local written = decodeRelationsFile(workspacePath)
  local created = written.relations[id].created
  local record = table.concat({
    ",",
    string.format('    "%s": {', id),
    string.format('      "id": "%s",', id),
    string.format('      "type": "%s",', OPPOSES),
    string.format('      "source": "%s",', QUESTION_ID),
    string.format('      "destination": "%s",', SOURCE_ID),
    string.format('      "created": %d', created),
    "    }",
    "  }",
    "}",
  }, "\n")
  local expected = before
    :gsub(
      FIXTURE_LAST_MODIFIED,
      string.format('"lastModified": %d', written.lastModified)
    )
    :gsub("\n  }\n}$", function()
      return record
    end)
  eq(readRelationsFile(workspacePath), expected)
end

T["relationsStore: optional fields keep upstream's order"] = function()
  local workspacePath = helpers.makeEmptyWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local id = storeNewRelation.addRelationNoCheck(plugin, {
    type = SUPPORTS,
    source = IMPORTED_RID,
    destination = CLAIM_ID,
    tentative = false,
    publishedToGroupId = {},
    importedFromRid = "orn:obsidian.relation:a1b2c3d4e5f60718/x",
    authorId = 12,
  })
  eq(json.keys(decodeRelationsFile(workspacePath).relations[id]), {
    "id",
    "type",
    "source",
    "destination",
    "created",
    "authorId",
    "importedFromRid",
    "publishedToGroupId",
    "tentative",
  })
  local content = readRelationsFile(workspacePath)
  eq(content:find('"publishedToGroupId": []', 1, true) ~= nil, true)
  eq(content:find('"tentative": false', 1, true) ~= nil, true)
end

T["relationsStore: a malformed file is never written over"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  helpers.writeFile(relationsPath(workspacePath), "{ not json")
  local id, err = storeNewRelation.addRelationNoCheck(plugin, {
    type = SUPPORTS,
    source = SOURCE_ID,
    destination = CLAIM_ID,
  })
  eq(id, nil)
  eq(err.code, "malformedJson")
  eq(readRelationsFile(workspacePath), "{ not json")
end

T["relationsStore: the next write drops unknown top level keys"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  helpers.writeFile(
    relationsPath(workspacePath),
    '{"extra":true,"version":1,"lastModified":5,"relations":{}}'
  )
  storeNewRelation.addRelationNoCheck(plugin, {
    type = SUPPORTS,
    source = SOURCE_ID,
    destination = CLAIM_ID,
  })
  eq(
    json.keys(decodeRelationsFile(workspacePath)),
    { "version", "lastModified", "relations" }
  )
end

T["relationsStore: a change between load and save is lost"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local data = relationsFile.loadRelations(plugin)
  helpers.writeFile(
    relationsPath(workspacePath),
    '{"version":1,"lastModified":9,"relations":{"other":{"id":"other"}}}'
  )
  relationsStore.saveRelations(plugin, data)
  local written = decodeRelationsFile(workspacePath)
  eq(written.relations.other, nil)
  eq(#json.keys(written.relations), 5)
end

T["relationsStore: publishing a new relation saves a second time"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  plugin.settings.syncModeEnabled = true
  helpers.stub("sync.publishNewRelation", {
    publishNewRelation = function(_, relation, callback)
      relation.publishedToGroupId = { "group-1" }
      callback(nil, true)
    end,
  })
  local id = storeNewRelation.addRelationNoCheck(plugin, {
    type = OPPOSES,
    source = QUESTION_ID,
    destination = SOURCE_ID,
  })
  eq(
    decodeRelationsFile(workspacePath).relations[id].publishedToGroupId,
    { "group-1" }
  )
end

T["relationsStore: a failed publication keeps the relation"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  plugin.settings.syncModeEnabled = true
  helpers.stub("sync.publishNewRelation", {
    publishNewRelation = function(_, _, callback)
      callback({ code = "network", message = "Cannot get client" }, nil)
    end,
  })
  local notices = helpers.captureNotices(function()
    local id = storeNewRelation.addRelationNoCheck(plugin, {
      type = OPPOSES,
      source = QUESTION_ID,
      destination = SOURCE_ID,
    })
    eq(decodeRelationsFile(workspacePath).relations[id].type, OPPOSES)
  end)
  eq(notices, {})
end

T["relationsStore: a new relation stays local with sync mode off"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local published = {}
  helpers.stub("sync.publishNewRelation", {
    publishNewRelation = function(_, relation, callback)
      table.insert(published, relation.id)
      callback(nil, false)
    end,
  })
  local id = storeNewRelation.addRelationNoCheck(plugin, {
    type = OPPOSES,
    source = QUESTION_ID,
    destination = SOURCE_ID,
  })
  eq(published, {})
  eq(type(id), "string")
end

T["relationsStore: the callback waits for the publication"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  plugin.settings.syncModeEnabled = true
  local finishPublishing
  helpers.stub("sync.publishNewRelation", {
    publishNewRelation = function(_, _, callback)
      finishPublishing = callback
    end,
  })
  local received = {}
  local result = storeNewRelation.addRelation(plugin, {
    type = OPPOSES,
    source = QUESTION_ID,
    destination = SOURCE_ID,
  }, function(err, added)
    table.insert(received, { err = err, added = added })
  end)
  eq(received, {})
  finishPublishing({ code = "network", message = "Cannot get client" })
  eq(received, { { added = result } })
end

T["relationsStore: a publication that throws keeps the relation"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  helpers.stub("sync.publishNewRelation", {
    publishNewRelation = function()
      error("no client", 0)
    end,
  })
  local received
  storeNewRelation.addRelationNoCheck(plugin, {
    type = OPPOSES,
    source = QUESTION_ID,
    destination = SOURCE_ID,
  }, function(err, id)
    received = { err = err, id = id }
  end)
  eq(received.err, nil)
  eq(decodeRelationsFile(workspacePath).relations[received.id].type, OPPOSES)
end

T["relationsStore: addRelation refuses a duplicate either way"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local before = readRelationsFile(workspacePath)
  local forward = storeNewRelation.addRelation(plugin, {
    type = INFORMS,
    source = CLAIM_ID,
    destination = QUESTION_ID,
  })
  local reverse = storeNewRelation.addRelation(plugin, {
    type = INFORMS,
    source = QUESTION_ID,
    destination = CLAIM_ID,
  })
  eq(forward, { id = INFORMS_RELATION_ID, alreadyExisted = true })
  eq(reverse, { id = INFORMS_RELATION_ID, alreadyExisted = true })
  eq(readRelationsFile(workspacePath), before)
end

T["relationsStore: addRelation adds when the type differs"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local result = storeNewRelation.addRelation(plugin, {
    type = OPPOSES,
    source = CLAIM_ID,
    destination = QUESTION_ID,
  })
  eq(result.alreadyExisted, false)
  eq(decodeRelationsFile(workspacePath).relations[result.id].source, CLAIM_ID)
end

T["relationsStore: removing by id deletes only that relation"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  eq(relationsStore.removeRelationById(plugin, INFORMS_RELATION_ID), true)
  local written = decodeRelationsFile(workspacePath)
  eq(written.relations[INFORMS_RELATION_ID], nil)
  eq(#json.keys(written.relations), 4)
end

T["relationsStore: removing an unknown id writes nothing"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local before = readRelationsFile(workspacePath)
  eq(relationsStore.removeRelationById(plugin, "missing"), false)
  eq(readRelationsFile(workspacePath), before)
end

T["relationsStore: updating merges the patch into the relation"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  relationsStore.updateRelation(
    plugin,
    TENTATIVE_RELATION_ID,
    { tentative = true }
  )
  local relations = decodeRelationsFile(workspacePath).relations
  local relation = relations[TENTATIVE_RELATION_ID]
  eq(relation.tentative, true)
  eq(relation.authorId, 12)
  eq(json.keys(relation), {
    "id",
    "type",
    "source",
    "destination",
    "created",
    "authorId",
    "importedFromRid",
    "tentative",
  })
end

T["relationsStore: updating an unknown id writes nothing"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local before = readRelationsFile(workspacePath)
  relationsStore.updateRelation(plugin, "missing", { tentative = true })
  eq(readRelationsFile(workspacePath), before)
end

T["relationsStore: relations of an id match either end"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local relations =
    relationsStore.getRelationsForNodeInstanceId(plugin, SOURCE_ID)
  eq(listIds(relations), {
    "019d7373-0a10-7c22-b1aa-2f4e6d8c0b13",
    "019d7381-3b4c-7d5e-9f60-2c3d4e5f6071",
  })
end

T["relationsStore: relations of an id read the data given"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local data = {
    relations = json.object({
      a = { id = "a", source = "x", destination = "y" },
      b = { id = "b", source = "z", destination = "x" },
      c = { id = "c", source = "y", destination = "z" },
    }, { "a", "b", "c" }),
  }
  eq(
    listIds(relationsStore.getRelationsForNodeInstanceId(plugin, "x", data)),
    { "a", "b" }
  )
end

T["relationsStore: a file's relations match its instance id"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local relations =
    relationsStore.getRelationsForFile(plugin, getFile(plugin, CLAIM_PATH))
  eq(#relations, 5)
end

T["relationsStore: an imported file's relations match its RID"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local relations =
    relationsStore.getRelationsForFile(plugin, getFile(plugin, IMPORTED_PATH))
  eq(listIds(relations), { TENTATIVE_RELATION_ID })
end

T["relationsStore: a file that is not a node has no relations"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = getFile(plugin, "Notes/Plain note.md")
  eq(relationsStore.getRelationsForFile(plugin, file), {})
end

T["relationsStore: a node instance id is read from frontmatter"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = getFile(plugin, CLAIM_PATH)
  eq(relationsStore.getNodeInstanceIdForFile(plugin, file), CLAIM_ID)
end

T["relationsStore: a node without an instance id gets one written"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = getFile(plugin, EVIDENCE_PATH)
  local id = relationsStore.getNodeInstanceIdForFile(plugin, file)
  eq(id:match(UUID_PATTERN) ~= nil, true)
  eq(frontmatterUtils.getFrontmatter(file).nodeInstanceId, id)
  eq(relationsStore.getNodeInstanceIdForFile(plugin, file), id)
end

T["relationsStore: a file without nodeTypeId has no instance id"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = getFile(plugin, "Notes/Plain note.md")
  local before = helpers.readFile(file.absolutePath)
  eq(relationsStore.getNodeInstanceIdForFile(plugin, file), nil)
  eq(helpers.readFile(file.absolutePath), before)
end

T["relationsStore: the node type id comes from frontmatter"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(
    relationsStore.getNodeTypeIdForFile(plugin, getFile(plugin, CLAIM_PATH)),
    "node_Hq8-mPz4RtUe1WsXoK6Jv"
  )
  eq(
    relationsStore.getNodeTypeIdForFile(
      plugin,
      getFile(plugin, "Notes/No frontmatter.md")
    ),
    nil
  )
end

T["relationsStore: an id with orn: or a path looks like a RID"] = function()
  eq(relationsStore.looksLikeRid(IMPORTED_RID), true)
  eq(relationsStore.looksLikeRid("https://example.org/space/abc"), true)
  eq(relationsStore.looksLikeRid(CLAIM_ID), false)
  eq(relationsStore.looksLikeRid("a.b+c_d-e"), false)
  eq(relationsStore.looksLikeRid("a/b"), true)
end

T["relationsStore: an imported file is found by its RID"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(
    relationsStore.getFileForImportedFromRid(plugin, IMPORTED_RID).path,
    IMPORTED_PATH
  )
  eq(relationsStore.getFileForImportedFromRid(plugin, "orn:x.note:y/z"), nil)
end

T["relationsStore: an endpoint resolves by instance id or by RID"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(relationsStore.resolveEndpointToFile(plugin, CLAIM_ID).path, CLAIM_PATH)
  eq(
    relationsStore.resolveEndpointToFile(plugin, IMPORTED_RID).path,
    IMPORTED_PATH
  )
  eq(
    relationsStore.resolveEndpointToFile(
      plugin,
      "019d7372-ffff-7000-8000-000000000001"
    ),
    nil
  )
  eq(
    relationsStore.getFileForNodeInstanceId(plugin, SOURCE_ID).path,
    SOURCE_PATH
  )
end

T["relationsStore: a RID of this space resolves by its local id"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  plugin.settings.spaceLocalId = "feedc0de"
  plugin.settings.accountLocalId = "lab"
  eq(
    relationsStore.resolveEndpointToFile(
      plugin,
      "orn:obsidian.note:feedc0de/" .. CLAIM_ID
    ).path,
    CLAIM_PATH
  )
  eq(
    relationsStore.resolveEndpointToFile(
      plugin,
      "orn:obsidian.note:0ther/" .. CLAIM_ID
    ),
    nil
  )
end

T["relationsStore: an endpoint in the map given skips the lookup"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = getFile(plugin, SOURCE_PATH)
  local map = { anything = file }
  eq(relationsStore.resolveEndpointToFile(plugin, "anything", map), file)
end

T["relationsStore: local node keys map to local RIDs"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  plugin.settings.spaceLocalId = "feedc0de"
  plugin.settings.accountLocalId = "lab"
  local map = relationsStore.getLocalNodeKeyToEndpointId(plugin, 42)
  eq(map["42:" .. CLAIM_ID], "orn:obsidian.note:feedc0de/" .. CLAIM_ID)
  eq(map["42:" .. QUESTION_ID], "orn:obsidian.note:feedc0de/" .. QUESTION_ID)
end

T["relationsStore: imported nodes resolve to keys by space id"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local askedFor
  helpers.stub("sync.spaceFromRid", {
    getSpaceIdsBySpaceUris = function(_, spaceUris, callback)
      askedFor = spaceUris
      callback(nil, { ["obsidian:a1b2c3d4e5f60718"] = 7 })
    end,
  })
  local info
  relationsStore.getImportedNodesInfo(
    { plugin = plugin, client = {} },
    function(_, result)
      info = result
    end
  )
  eq(askedFor, { "obsidian:a1b2c3d4e5f60718" })
  eq(info.nodeKeys, { ["7:" .. IMPORTED_ID] = true })
  eq(info.keyToRid, { ["7:" .. IMPORTED_ID] = IMPORTED_RID })
end

T["relationsStore: imported nodes of unknown spaces are left out"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  helpers.stub("sync.spaceFromRid", {
    getSpaceIdsBySpaceUris = function(_, _, callback)
      callback(nil, {})
    end,
  })
  local info
  relationsStore.getImportedNodesInfo(
    { plugin = plugin, client = {} },
    function(_, result)
      info = result
    end
  )
  eq(info, { nodeKeys = {}, keyToRid = {} })
end

T["relationsStore: finding by source and type is directional"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local data = relationsFile.loadRelations(plugin)
  local find = function(source, destination, type)
    return relationsStore.findRelationBySourceDestinationType(
      data,
      { source = source, destination = destination, type = type }
    )
  end
  eq(find(CLAIM_ID, QUESTION_ID, INFORMS).id, INFORMS_RELATION_ID)
  eq(find(QUESTION_ID, CLAIM_ID, INFORMS), nil)
  eq(find(CLAIM_ID, QUESTION_ID, SUPPORTS), nil)
end

T["relationsStore: a relation exists between nodes either way"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local exists = function(source, destination, relationTypeId)
    return relationsStore.relationExistsBetweenNodes({
      plugin = plugin,
      sourceNodeInstanceId = source,
      destNodeInstanceId = destination,
      relationTypeId = relationTypeId,
    })
  end
  eq(exists(CLAIM_ID, QUESTION_ID, INFORMS), INFORMS_RELATION_ID)
  eq(exists(QUESTION_ID, CLAIM_ID, INFORMS), INFORMS_RELATION_ID)
  eq(exists(QUESTION_ID, CLAIM_ID, OPPOSES), nil)
end

T["relationsStore: removing by source and destination counts"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local removed = relationsStore.removeRelationBySourceDestinationType(
    plugin,
    { source = CLAIM_ID, destination = SOURCE_ID, type = CONSISTENT_WITH }
  )
  eq(removed, 1)
  eq(#json.keys(decodeRelationsFile(workspacePath).relations), 4)
end

T["relationsStore: removing the reverse direction writes nothing"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local before = readRelationsFile(workspacePath)
  local removed = relationsStore.removeRelationBySourceDestinationType(
    plugin,
    { source = SOURCE_ID, destination = CLAIM_ID, type = CONSISTENT_WITH }
  )
  eq(removed, 0)
  eq(readRelationsFile(workspacePath), before)
end

T["relationsStore: publishing keeps what changed meanwhile"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  plugin.settings.syncModeEnabled = true
  local finishPublishing
  helpers.stub("sync.publishNewRelation", {
    publishNewRelation = function(_, relation, callback)
      finishPublishing = function()
        relation.publishedToGroupId = { "group-1" }
        callback(nil, true)
      end
    end,
  })
  local id = storeNewRelation.addRelationNoCheck(plugin, {
    type = OPPOSES,
    source = QUESTION_ID,
    destination = SOURCE_ID,
  })
  relationsStore.updateRelation(
    plugin,
    TENTATIVE_RELATION_ID,
    { tentative = true }
  )
  relationsStore.removeRelationById(plugin, INFORMS_RELATION_ID)
  finishPublishing()

  local relations = relationsFile.loadRelations(plugin).relations
  eq(relations[id].publishedToGroupId, { "group-1" })
  eq(relations[TENTATIVE_RELATION_ID].tentative, true)
  eq(relations[INFORMS_RELATION_ID], nil)
end

T["relationsStore: removing from a malformed file is an error"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  helpers.writeFile(relationsPath(workspacePath), "{ not json")
  local removed, err =
    relationsStore.removeRelationById(plugin, INFORMS_RELATION_ID)
  eq(removed, nil)
  eq(err.code, "malformedJson")
end

return T
