local helpers = dofile("tests/helpers.lua")
local assetStore = require("discourse-graphs.canvas.document.assetStore")
local canvasOperations =
  require("discourse-graphs.canvas.document.canvasOperations")
local canvasRecords = require("discourse-graphs.canvas.document.canvasRecords")
local createCanvas = require("discourse-graphs.canvas.document.createCanvas")
local discourseNodeShapeUtils =
  require("discourse-graphs.canvas.shapes.discourseNodeShapeUtils")
local indexKey = require("discourse-graphs.canvas.document.indexKey")
local json = require("discourse-graphs.lib.json")
local relationTypeUtils =
  require("discourse-graphs.canvas.actions.relationTypeUtils")
local tldraw = require("discourse-graphs.canvas.document.tldraw")
local typeUtils = require("discourse-graphs.schema.typeUtils")
local workspace = require("discourse-graphs.host.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local EMPTY_CANVAS_PATH = "Discourse Canvas/Canvas-2026-12-24-1030.md"
local UPSTREAM_CANVAS_PATH = "Discourse Canvas/Upstream canvas.md"
local UPSTREAM_FIXTURE = helpers.ROOT
  .. "/tests/fixtures/canvas/Upstream canvas.md"
local SCENE_CANVAS_PATH = "Discourse Canvas/Scene canvas.md"
local SCENE_FIXTURE = helpers.ROOT .. "/tests/fixtures/canvas/Scene canvas.md"
local DROPPED_KEYS = {
  "x",
  "y",
  "rotation",
  "isLocked",
  "opacity",
  "meta",
  "id",
  "typeName",
  "type",
  "index",
  "parentId",
  "props",
}
local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local EVIDENCE_PATH =
  "DiscourseGraph/EVD - A five ounce bird cannot carry a one pound coconut.md"
local EVIDENCE_TITLE =
  "EVD - A five ounce bird cannot carry a one pound coconut"
local DOCUMENT_RECORD =
  '{"gridSize":10,"name":"","meta":{},"id":"document:document","typeName":"document"}'
local PAGE_RECORD =
  '{"meta":{},"id":"page:page","name":"Page 1","index":"a1","typeName":"page"}'
local UPSTREAM_CLAIM_ID = "shape:Claim0000000000000001"
local UPSTREAM_QUESTION_ID = "shape:Question0000000000002"
local UPSTREAM_RELATION_ID = "shape:Relation0000000000003"
local INFORMS_ID = "relation_Ce9ZrK4tHg2VyNb7QhU1d"
local SUPPORTS_ID = "relation_Av7QpX2mKe9TzLw4NcR0b"
local CLAIM_TYPE_ID = "node_Hq8-mPz4RtUe1WsXoK6Jv"
local QUESTION_TYPE_ID = "node_fX2kQ9wLr7TzN0aVbY3cD"
local EVIDENCE_TYPE_ID = "node_Zc5Lw_0yBnG7dTfAqE2Ri"
local UUID_PATTERN = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-4%x%x%x%-[89ab]%x%x%x%-"
  .. string.rep("%x", 12)
  .. "$"

local makeWorkspace = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(
    workspacePath .. "/" .. UPSTREAM_CANVAS_PATH,
    helpers.readFile(UPSTREAM_FIXTURE)
  )
  helpers.writeFile(
    workspacePath .. "/" .. SCENE_CANVAS_PATH,
    helpers.readFile(SCENE_FIXTURE)
  )
  return helpers.getPlugin(workspacePath)
end

local getFile = function(plugin, path)
  return assert(workspace.getFileByPath(plugin, path))
end

local readData = function(file)
  local content = helpers.readFile(file.absolutePath)
  return assert(tldraw.parseCanvasFileState(content)).data, content
end

local findRecord = function(file, id)
  local data = readData(file)
  return canvasRecords.makeModel(data).recordsById[id]
end

local toTypes = function(object)
  local types = {}
  for _, key in ipairs(json.keys(object)) do
    table.insert(types, string.format("%s:%s", key, type(object[key])))
  end
  return types
end

local toSortedTypes = function(object)
  local types = toTypes(object)
  table.sort(types)
  return types
end

local addNode = function(plugin, canvasPath, nodePath, options)
  return canvasOperations.addDiscourseNodeShape(vim.tbl_extend("force", {
    plugin = plugin,
    canvasFile = getFile(plugin, canvasPath),
    nodeFile = getFile(plugin, nodePath),
  }, options or {}))
end

local overlaps = function(left, right)
  return left.x < right.x + right.w
    and right.x < left.x + left.w
    and left.y < right.y + right.h
    and right.y < left.y + left.h
end

T["canvas: a new canvas has upstream's fence and store"] = function()
  local plugin = makeWorkspace()
  local file = assert(createCanvas.createCanvas(plugin))
  local content = helpers.readFile(file.absolutePath)
  local state = assert(tldraw.parseCanvasFileState(content))

  eq(
    file.path:match("^Discourse Canvas/Canvas%-%d+%-%d%d%-%d%d%-%d%d%d%d%.md$")
      ~= nil,
    true
  )
  eq(state.data.meta.uuid:match(UUID_PATTERN) ~= nil, true)
  eq(json.keys(state.data.meta), { "uuid", "plugin-version", "tldraw-version" })
  eq(state.data.meta["plugin-version"], "1.5.2")
  eq(state.data.meta["tldraw-version"], "3.14.2")
  eq(state.data.raw.records, {})
  eq(state.data.raw.schema.sequences["com.tldraw.shape.arrow"], 6)
  eq(#json.keys(state.data.raw.schema.sequences), 27)
  eq(
    content,
    table.concat({
      "---\ntldr-dg: true\n---\n\n\n",
      "```json !!!_START_OF_TLDRAW_DG_DATA__DO_NOT_CHANGE_THIS_PHRASE_!!!\n",
      state.text,
      "\n!!!_END_OF_TLDRAW_DG_DATA__DO_NOT_CHANGE_THIS_PHRASE_!!!\n```",
    })
  )
  eq(workspace.exists(plugin.workspacePath .. "/attachments"), false)
end

T["canvas: a second canvas in the same minute is numbered"] = function()
  local plugin = makeWorkspace()
  local first = assert(createCanvas.createCanvas(plugin))
  local second = assert(createCanvas.createCanvas(plugin))
  eq(second.path, (first.path:gsub("%.md$", " 1.md")))
end

T["canvas: fixture canvases round trip byte for byte"] = function()
  local plugin = makeWorkspace()
  for _, path in ipairs({ EMPTY_CANVAS_PATH, UPSTREAM_CANVAS_PATH }) do
    local data, content = readData(getFile(plugin, path))
    local written =
      tldraw.getUpdatedMdContent(content, tldraw.stringifyData(data))
    eq(written, content)
  end
end

T["canvas: only the block is replaced, data is literal"] = function()
  local content = table.concat({
    "---\ntldr-dg: true\n---\n[[Note]]\n^abc\n\n```json ",
    "!!!_START_OF_TLDRAW_DG_DATA__DO_NOT_CHANGE_THIS_PHRASE_!!!\n",
    '{"raw":{}}',
    "\n!!!_END_OF_TLDRAW_DG_DATA__DO_NOT_CHANGE_THIS_PHRASE_!!!\n```",
    "\ntail %1\n",
  })
  local updated = tldraw.getUpdatedMdContent(content, '{"raw":"$& %1 $1"}')
  eq(updated, (content:gsub('{"raw":{}}', '{"raw":"$& %%1 $1"}', 1)))
  eq(tldraw.getUpdatedMdContent("no block", "{}"), "no block")
end

T["canvas: a node added from Neovim has upstream's keys and types"] = function()
  local plugin = makeWorkspace()
  local result = addNode(plugin, UPSTREAM_CANVAS_PATH, EVIDENCE_PATH)
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local added = findRecord(canvasFile, result.shapeId)
  local upstream = findRecord(canvasFile, UPSTREAM_QUESTION_ID)

  eq(result.outcome, "written")
  eq(result.shapeId:match("^shape:[%w_%-]+$") ~= nil, true)
  eq(#result.shapeId, #UPSTREAM_QUESTION_ID)
  eq(json.keys(added), DROPPED_KEYS)
  eq(toSortedTypes(added), toSortedTypes(upstream))
  eq(toTypes(added.props), toTypes(upstream.props))
  eq(added.typeName, "shape")
  eq(added.type, "discourse-node")
  eq(added.parentId, "page:page")
  eq(added.rotation, 0)
  eq(added.isLocked, false)
  eq(added.opacity, 1)
  eq(json.keys(added.meta), {})
  eq(added.props.title, EVIDENCE_TITLE)
  eq(added.props.nodeTypeId, EVIDENCE_TYPE_ID)
  eq(added.props.size, "m")
  eq(added.props.fontFamily, "sans")
  eq(added.props.w >= 160 and added.props.w <= 400, true)
end

T["canvas: an added node gets a block reference at the end"] = function()
  local plugin = makeWorkspace()
  local before = helpers.readFile(UPSTREAM_FIXTURE)
  local result = addNode(plugin, UPSTREAM_CANVAS_PATH, EVIDENCE_PATH)
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local content = helpers.readFile(canvasFile.absolutePath)
  local added = findRecord(canvasFile, result.shapeId)
  local blockRefId = assetStore.extractBlockRefId(added.props.src)

  eq(blockRefId:match(UUID_PATTERN) ~= nil, true)
  eq(added.props.src, "asset:obsidian.blockref." .. blockRefId)
  eq(
    vim.endswith(
      content,
      string.format(
        "\n[[EVD - A five ounce bird cannot carry a one pound coconut]]\n^%s\n",
        blockRefId
      )
    ),
    true
  )
  eq(content:sub(1, 120), before:sub(1, 120))
  eq(
    assetStore.resolveLinkedFileFromSrc({
      plugin = plugin,
      canvasFile = canvasFile,
      content = content,
      src = added.props.src,
    }).path,
    EVIDENCE_PATH
  )
end

T["canvas: the index of a new shape is above every sibling"] = function()
  local plugin = makeWorkspace()
  local result = addNode(plugin, UPSTREAM_CANVAS_PATH, EVIDENCE_PATH)
  local added =
    findRecord(getFile(plugin, UPSTREAM_CANVAS_PATH), result.shapeId)
  eq(indexKey.isBelow("a8", added.index), true)
  eq(indexKey.isValidIndex(added.index), true)
end

T["canvas: index keys grow the way tldraw orders them"] = function()
  eq(indexKey.generateKeyBetween("a1", nil), "a2")
  eq(indexKey.generateKeyBetween("a9", nil), "aA")
  eq(indexKey.generateKeyBetween("az", nil), "b00")
  eq(indexKey.generateKeyBetween("Zz", nil), "a0")
  eq(indexKey.generateKeyBetween("bzz", nil), "c000")
  eq(indexKey.generateKeyBetween("a1", "a2"), "a1V")
  eq(indexKey.isBelow("aOAmH", "aP"), true)
  eq(indexKey.isBelow("a2", "a1V"), false)
end

T["canvas: two shapes added above the same sibling differ"] = function()
  local seen = {}
  for _ = 1, 50 do
    local index = indexKey.getIndexAbove("a1")
    eq(indexKey.isBelow("a1", index), true)
    eq(indexKey.isValidIndex(index), true)
    seen[index] = true
  end
  eq(vim.tbl_count(seen) > 40, true)
  eq(indexKey.getIndexAbove(nil), "a1")
end

T["canvas: two sessions do not repeat the same index"] = function()
  local indexes = {}
  for number = 1, 2 do
    math.randomseed(1)
    indexes[number] = {}
    for _ = 1, 5 do
      table.insert(indexes[number], indexKey.getIndexAbove("a1"))
    end
  end
  eq(vim.deep_equal(indexes[1], indexes[2]), false)
end

T["canvas: the first shape creates the document and the page"] = function()
  local plugin = makeWorkspace()
  local result = addNode(plugin, EMPTY_CANVAS_PATH, CLAIM_PATH)
  local data = readData(getFile(plugin, EMPTY_CANVAS_PATH))
  local records = data.raw.records

  eq(#records, 3)
  eq(json.encode(records[1]), DOCUMENT_RECORD)
  eq(json.encode(records[2]), PAGE_RECORD)
  eq(records[3].id, result.shapeId)
  eq(records[3].index, "a1")
  eq({ records[3].x, records[3].y }, { 0, 0 })
  eq(records[3].props.nodeTypeId, CLAIM_TYPE_ID)
end

T["canvas: adding the same node twice keeps one shape"] = function()
  local plugin = makeWorkspace()
  local first = addNode(plugin, EMPTY_CANVAS_PATH, CLAIM_PATH)
  local canvasFile = getFile(plugin, EMPTY_CANVAS_PATH)
  local content = helpers.readFile(canvasFile.absolutePath)
  local second = addNode(plugin, EMPTY_CANVAS_PATH, CLAIM_PATH)

  eq(second.outcome, "unchanged")
  eq(second.existingShapeId, first.shapeId)
  eq(helpers.readFile(canvasFile.absolutePath), content)

  local existing = addNode(plugin, UPSTREAM_CANVAS_PATH, CLAIM_PATH)
  eq(existing.existingShapeId, UPSTREAM_CLAIM_ID)
end

T["canvas: new shapes never overlap the shapes already there"] = function()
  local plugin = makeWorkspace()
  addNode(plugin, UPSTREAM_CANVAS_PATH, EVIDENCE_PATH)
  addNode(plugin, UPSTREAM_CANVAS_PATH, "Sources/@python1975Grail.md")
  addNode(plugin, UPSTREAM_CANVAS_PATH, "Notes/Plain note.md")

  local data = readData(getFile(plugin, UPSTREAM_CANVAS_PATH))
  local model = canvasRecords.makeModel(data)
  local boxes = {}
  for _, shape in ipairs(canvasRecords.getDescendants(model, "page:page")) do
    if not canvasRecords.ARROW_SHAPE_TYPES[shape.type] then
      table.insert(boxes, canvasRecords.getPageBounds(model, shape))
    end
  end
  local collisions = 0
  for left = 1, #boxes do
    for right = left + 1, #boxes do
      collisions = collisions + (overlaps(boxes[left], boxes[right]) and 1 or 0)
    end
  end
  eq(#boxes, 8)
  eq(collisions, 0)
end

T["canvas: placement is the same for the same canvas"] = function()
  local first, second = makeWorkspace(), makeWorkspace()
  local toPosition = function(plugin)
    local result = addNode(plugin, UPSTREAM_CANVAS_PATH, EVIDENCE_PATH)
    local added =
      findRecord(getFile(plugin, UPSTREAM_CANVAS_PATH), result.shapeId)
    return { added.x, added.y, added.props.w, added.props.h }
  end
  eq(toPosition(first), toPosition(second))
end

T["canvas: a relation arrow has upstream's keys and two bindings"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local evidence = addNode(plugin, UPSTREAM_CANVAS_PATH, EVIDENCE_PATH)
  local result = canvasOperations.addDiscourseRelationShape({
    plugin = plugin,
    canvasFile = canvasFile,
    sourceShapeId = evidence.shapeId,
    targetShapeId = UPSTREAM_CLAIM_ID,
    relationTypeId = SUPPORTS_ID,
    relationInstanceId = "relation-instance-1",
  })
  local data = readData(canvasFile)
  local model = canvasRecords.makeModel(data)
  local added = model.recordsById[result.shapeId]
  local upstream = model.recordsById[UPSTREAM_RELATION_ID]
  local bindings = model.bindingsByFromId[result.shapeId]
  local upstreamBinding = model.bindingsByFromId[UPSTREAM_RELATION_ID][1]

  eq(result.outcome, "written")
  eq(json.keys(added), DROPPED_KEYS)
  eq(toSortedTypes(added), toSortedTypes(upstream))
  eq(toTypes(added.props), toTypes(upstream.props))
  eq(toTypes(added.props.start), toTypes(upstream.props.start))
  eq(toTypes(added.props["end"]), toTypes(upstream.props["end"]))
  eq(json.encode(added.meta), '{"relationInstanceId":"relation-instance-1"}')
  eq(added.type, "discourse-relation")
  eq(added.parentId, "page:page")
  eq(added.props.text, "supports")
  eq(added.props.color, "green")
  eq(added.props.relationTypeId, SUPPORTS_ID)
  eq(added.props.arrowheadEnd, "arrow")
  eq(json.encode(added.props.start), '{"x":0,"y":0}')
  eq(json.encode(added.props["end"]), '{"x":100,"y":0}')

  eq(#bindings, 2)
  eq(toTypes(bindings[1]), toTypes(upstreamBinding))
  eq(toTypes(bindings[1].props), toTypes(upstreamBinding.props))
  eq(bindings[1].id:match("^binding:[%w_%-]+$") ~= nil, true)
  eq(bindings[1].type, "discourse-relation")
  eq(bindings[1].toId, evidence.shapeId)
  eq(bindings[1].props.terminal, "start")
  eq(bindings[2].toId, UPSTREAM_CLAIM_ID)
  eq(bindings[2].props.terminal, "end")
  eq(json.encode(bindings[1].props.normalizedAnchor), '{"x":1,"y":0.5}')
  eq(json.encode(bindings[2].props.normalizedAnchor), '{"x":0,"y":0.5}')
  eq(bindings[1].props.snap, "none")
end

T["canvas: a relation against the schema shows the complement"] = function()
  local plugin = makeWorkspace()
  local label = function(sourceNodeTypeId, targetNodeTypeId)
    return relationTypeUtils.getRelationLabelForDirection({
      discourseRelations = plugin.settings.discourseRelations,
      relationType = plugin.settings.relationTypes[1],
      sourceNodeTypeId = sourceNodeTypeId,
      targetNodeTypeId = targetNodeTypeId,
    })
  end
  eq(label(EVIDENCE_TYPE_ID, CLAIM_TYPE_ID), "supports")
  eq(label(CLAIM_TYPE_ID, EVIDENCE_TYPE_ID), "is supported by")

  local validTypes = relationTypeUtils.getValidRelationTypesForNodePair({
    settings = plugin.settings,
    sourceNodeTypeId = CLAIM_TYPE_ID,
    targetNodeTypeId = QUESTION_TYPE_ID,
  })
  eq(#validTypes, 1)
  eq({ validTypes[1].id, validTypes[1].label }, { INFORMS_ID, "informs" })
end

T["canvas: a relation needs both nodes on the canvas"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local before = helpers.readFile(canvasFile.absolutePath)
  local result = canvasOperations.addDiscourseRelationShape({
    plugin = plugin,
    canvasFile = canvasFile,
    sourceShapeId = UPSTREAM_CLAIM_ID,
    targetShapeId = "shape:gone",
    relationTypeId = INFORMS_ID,
  })
  eq(result.outcome, "unreadable")
  eq(result.error.message, "The node is no longer on the canvas")
  eq(helpers.readFile(canvasFile.absolutePath), before)
end

T["canvas: removing a node removes its arrows and their bindings"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local result = canvasOperations.removeShape({
    plugin = plugin,
    canvasFile = canvasFile,
    shapeId = UPSTREAM_QUESTION_ID,
  })
  local removed = vim.tbl_keys(result.removedIds)
  table.sort(removed)
  local model = canvasRecords.makeModel(readData(canvasFile))

  eq(result.outcome, "written")
  eq(removed, {
    "binding:End00000000000000006",
    "binding:Start000000000000005",
    UPSTREAM_QUESTION_ID,
    UPSTREAM_RELATION_ID,
  })
  eq(model.recordsById[UPSTREAM_RELATION_ID], nil)
  eq(model.recordsById[UPSTREAM_CLAIM_ID] ~= nil, true)
  eq(#canvasRecords.listRecords(readData(canvasFile)), 10)
end

T["canvas: a locked shape is not removed"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local content = helpers.readFile(canvasFile.absolutePath)
  local locked = content:gsub('"isLocked":%s*false', '"isLocked": true')
  helpers.writeFile(canvasFile.absolutePath, locked)
  local result = canvasOperations.removeShape({
    plugin = plugin,
    canvasFile = canvasFile,
    shapeId = UPSTREAM_CLAIM_ID,
  })
  eq(result.error.message, canvasOperations.LOCKED_SHAPE_MESSAGE)
  eq(helpers.readFile(canvasFile.absolutePath), locked)
end

T["canvas: a related node is added to the page of its node"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  tldraw.updateCanvasFile({
    file = canvasFile,
    update = function(data)
      local page = vim.json.decode(PAGE_RECORD)
      page.id, page.index = "page:first", "a0"
      canvasRecords.addRecord(data, page)
      local model = canvasRecords.makeModel(data)
      for _, record in pairs(model.recordsById) do
        if record.currentPageId then
          record.currentPageId = "page:first"
        end
      end
    end,
  })
  local result = canvasOperations.addRelatedNodeShape({
    plugin = plugin,
    canvasFile = canvasFile,
    nodeShapeId = UPSTREAM_CLAIM_ID,
    targetFile = getFile(plugin, EVIDENCE_PATH),
    relationTypeId = SUPPORTS_ID,
    isSource = false,
  })
  local model = canvasRecords.makeModel(readData(canvasFile))
  local arrow = model.recordsById[result.shapeId]
  for _, terminal in ipairs({ "start", "end" }) do
    local nodeId = canvasRecords.findBinding(model, arrow, terminal).toId
    local node = model.recordsById[nodeId]
    eq(canvasRecords.getPageId(model, node), "page:page")
  end
end

T["canvas: unknown records and props are written back untouched"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local before = helpers.readFile(canvasFile.absolutePath)
  local result = addNode(plugin, UPSTREAM_CANVAS_PATH, EVIDENCE_PATH)
  canvasOperations.removeShape({
    plugin = plugin,
    canvasFile = canvasFile,
    shapeId = result.shapeId,
  })
  local after = helpers.readFile(canvasFile.absolutePath)

  eq(after:sub(1, #before), before)
  eq(after:find('"futureProp": {', 1, true) ~= nil, true)
  eq(after:find('"typeName": "future-record"', 1, true) ~= nil, true)
  eq(after:find('"ratio": 1e-7', 1, true) ~= nil, true)
  eq(after:find("A line the user wrote by hand.", 1, true) ~= nil, true)
end

T["canvas: an edit keeps what another writer added before it"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local fromUpstream = addNode(plugin, UPSTREAM_CANVAS_PATH, EVIDENCE_PATH)
  local result = addNode(plugin, UPSTREAM_CANVAS_PATH, "Notes/Plain note.md")
  local model = canvasRecords.makeModel(readData(canvasFile))

  eq(result.outcome, "written")
  eq(model.recordsById[fromUpstream.shapeId] ~= nil, true)
  eq(model.recordsById[result.shapeId].props.title, "Plain note")
  eq(
    indexKey.isBelow(
      model.recordsById[fromUpstream.shapeId].index,
      model.recordsById[result.shapeId].index
    ),
    true
  )
end

T["canvas: every write refreshes the versions and keeps the uuid"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, EMPTY_CANVAS_PATH)
  local older = helpers
    .readFile(canvasFile.absolutePath)
    :gsub('"plugin%-version": "[^"]+"', '"plugin-version": "1.0.0"')
    :gsub('"tldraw%-version": "[^"]+"', '"tldraw-version": "3.0.0"')
  helpers.writeFile(canvasFile.absolutePath, older)
  addNode(plugin, EMPTY_CANVAS_PATH, CLAIM_PATH)
  eq(
    json.encode(readData(canvasFile).meta),
    '{"uuid":"5a6b7c8d-9e0f-4a1b-8c2d-3e4f5a6b7c8d",'
      .. '"plugin-version":"1.5.2","tldraw-version":"3.14.2"}'
  )

  helpers.writeFile(
    canvasFile.absolutePath,
    (older:gsub('"uuid": "[^"]+",%s*', ""))
  )
  addNode(plugin, EMPTY_CANVAS_PATH, CLAIM_PATH)
  eq(readData(canvasFile).meta.uuid:match(UUID_PATTERN) ~= nil, true)
end

T["canvas: a half written block is unreadable and never replaced"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local broken =
    helpers.readFile(canvasFile.absolutePath):gsub('"raw": {', '"raw": ', 1)
  helpers.writeFile(canvasFile.absolutePath, broken)

  local result = addNode(plugin, UPSTREAM_CANVAS_PATH, EVIDENCE_PATH)
  eq(result.outcome, "unreadable")
  eq(
    result.error.message,
    "Canvas file contains invalid data; your latest changes were not saved."
  )
  eq(helpers.readFile(canvasFile.absolutePath), broken)
  eq(tldraw.parseCanvasFileState(broken), nil)
  eq(tldraw.hasCanvasBlock(broken), true)
end

T["canvas: a block that is completed in time takes the edit"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local complete = helpers.readFile(canvasFile.absolutePath)
  helpers.writeFile(
    canvasFile.absolutePath,
    (complete:gsub('"raw": {', '"raw": ', 1))
  )
  vim.defer_fn(function()
    helpers.writeFile(canvasFile.absolutePath, complete)
  end, 200)
  local result = addNode(plugin, UPSTREAM_CANVAS_PATH, EVIDENCE_PATH)
  eq(result.outcome, "written")
  eq(findRecord(canvasFile, result.shapeId) ~= nil, true)
end

T["canvas: a file without a data block stays as it is"] = function()
  local plugin = makeWorkspace()
  local file = getFile(plugin, "Notes/Plain note.md")
  local before = helpers.readFile(file.absolutePath)
  local result = canvasOperations.addDiscourseNodeShape({
    plugin = plugin,
    canvasFile = file,
    nodeFile = getFile(plugin, CLAIM_PATH),
  })
  eq(result.outcome, "unchanged")
  eq(result.error, nil)
  eq(helpers.readFile(file.absolutePath), before)
end

T["canvas: an unsaved canvas buffer takes the edit"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local onDisk = helpers.readFile(canvasFile.absolutePath)
  local bufnr = helpers.editFile(canvasFile.absolutePath)
  vim.api.nvim_buf_set_lines(bufnr, 6, 7, false, { "An unsaved line." })

  local result = addNode(plugin, UPSTREAM_CANVAS_PATH, EVIDENCE_PATH)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)

  eq(result.outcome, "written")
  eq(result.target, "buffer")
  eq(helpers.readFile(canvasFile.absolutePath), onDisk)
  eq(lines[7], "An unsaved line.")
  eq(table.concat(lines, "\n"):find(result.shapeId, 1, true) ~= nil, true)
end

T["canvas: block references are read outside the data block only"] = function()
  local content = table.concat({
    "---",
    "tldr-dg: true",
    "---",
    "[[Folder/First note|alias]]",
    "^first",
    "",
    "Text with [[Second]] inline ^second",
    "```json",
    "[[Inside a fence]]",
    "^fenced",
    "```",
    "[[Third]]",
    "^third",
    "",
    "^orphan",
  }, "\n")
  eq(assetStore.getBlockLinkPaths(content), {
    first = "Folder/First note",
    second = "Second",
    third = "Third",
  })
  eq(assetStore.extractBlockRefId("asset:obsidian.blockref.abc"), "abc")
  eq(assetStore.extractBlockRefId("obsidian.blockref.abc"), "abc")
  eq(assetStore.extractBlockRefId("asset:other.abc"), nil)
  eq(assetStore.extractBlockRefId(vim.NIL), nil)
end

T["canvas: the description lists nodes, relations and others"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local description = assert(canvasOperations.describeCanvas({
    plugin = plugin,
    file = canvasFile,
    content = helpers.readFile(canvasFile.absolutePath),
  }))
  local page = description.pages[1]
  local toSummary = function(item)
    return { item.type, item.title }
  end

  eq(#description.pages, 1)
  eq(page.name, "Page 1")
  eq(vim.tbl_map(toSummary, page.nodes), {
    { "discourse-node", "CLM - Swallows can carry coconuts" },
    { "discourse-node", "QUE - What is the airspeed of an unladen swallow" },
  })
  eq(page.nodes[1].file.path, CLAIM_PATH)
  eq(page.nodes[2].nodeType.name, "Question")
  eq(vim.tbl_map(toSummary, page.relations), {
    { "discourse-relation", "informs" },
  })
  eq(page.relations[1].sourceId, UPSTREAM_CLAIM_ID)
  eq(page.relations[1].targetId, UPSTREAM_QUESTION_ID)
  eq(page.relations[1].relationType.label, "informs")
  eq(vim.tbl_map(toSummary, page.others), {
    { "note", "African or European?" },
    { "draw", "" },
    { "text", "Is it a question of weight ratios?" },
  })
end

local removeFromScene = function(shapeId)
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, SCENE_CANVAS_PATH)
  canvasOperations.removeShape({
    plugin = plugin,
    canvasFile = canvasFile,
    shapeId = shapeId,
  })
  return canvasRecords.makeModel(readData(canvasFile))
end

local toRounded = function(point)
  return {
    x = tonumber(string.format("%.6f", point.x)),
    y = tonumber(string.format("%.6f", point.y)),
  }
end

T["canvas: an arrow keeps its end where its node was"] = function()
  local model = removeFromScene("shape:claim")
  local arrow = model.recordsById["shape:arrow1"]
  eq(toRounded(arrow.props.start), { x = 233.75, y = 80 })
  eq(json.encode(arrow.props["end"]), '{"x":2,"y":0}')
  eq(arrow.index, "a2V")
  eq(canvasRecords.findBinding(model, arrow, "start"), nil)
  eq(canvasRecords.findBinding(model, arrow, "end").toId, "shape:evidence")
  local large = model.recordsById["shape:arrow6"]
  eq(toRounded(large.props["end"]), { x = 140, y = 94.25 })

  model = removeFromScene("shape:evidence")
  eq(
    toRounded(model.recordsById["shape:arrow1"].props["end"]),
    { x = 577.056225, y = 181.720363 }
  )
end

T["canvas: an arrow leaves a rotated frame where it was"] = function()
  local model = removeFromScene("shape:frame")
  local arrow = model.recordsById["shape:arrow3"]
  eq(model.recordsById["shape:geo"], nil)
  eq(toRounded(arrow.props.start), { x = 960.960086, y = 124.829067 })
  eq(indexKey.isBelow("a2", arrow.index), true)
  eq(indexKey.isBelow(arrow.index, "a2F"), true)
end

T["canvas: a group with one shape left is dissolved"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, SCENE_CANVAS_PATH)
  for _, shapeId in ipairs({ "shape:arrow4", "shape:geo3" }) do
    canvasOperations.removeShape({
      plugin = plugin,
      canvasFile = canvasFile,
      shapeId = shapeId,
    })
  end
  local model = canvasRecords.makeModel(readData(canvasFile))
  local left = model.recordsById["shape:geo2"]
  eq(model.recordsById["shape:group"], nil)
  eq({ left.parentId, left.x, left.y }, { "page:page", 0, 900 })
end

T["canvas: a relation inside a group belongs to the group"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, SCENE_CANVAS_PATH)
  local content = helpers.readFile(canvasFile.absolutePath)
  local data = assert(tldraw.parseCanvasFileState(content)).data
  local group = canvasRecords.makeModel(data).recordsById["shape:group"]
  canvasRecords.reparentShape(data, "shape:claim", group.id)
  canvasRecords.reparentShape(data, "shape:evidence", group.id)
  helpers.writeFile(
    canvasFile.absolutePath,
    tldraw.getUpdatedMdContent(content, tldraw.stringifyData(data))
  )

  local result = canvasOperations.addDiscourseRelationShape({
    plugin = plugin,
    canvasFile = canvasFile,
    sourceShapeId = "shape:evidence",
    targetShapeId = "shape:claim",
    relationTypeId = SUPPORTS_ID,
  })
  local model = canvasRecords.makeModel(readData(canvasFile))
  local relation = model.recordsById[result.shapeId]
  local siblings = model.childrenByParentId[group.id]
  eq(relation.parentId, group.id)
  eq(siblings[#siblings].id, relation.id)
end

T["canvas: the first block reference in the file is the one used"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local content = helpers.readFile(canvasFile.absolutePath)
    .. "\n[[Plain note]]\n^ffff\n\n[[Plain note]]\n^0000\n"
  eq(
    assetStore.findBlockRefForFile({
      plugin = plugin,
      canvasFile = canvasFile,
      targetFile = getFile(plugin, "Notes/Plain note.md"),
      content = content,
    }),
    "ffff"
  )
end

local getImageSrc = function(plugin, content)
  local file = getFile(plugin, "Notes/Plain note.md")
  helpers.writeFile(file.absolutePath, content)
  return discourseNodeShapeUtils.getFirstImageSrcForFile(plugin, file)
end

T["canvas: the first image of a note is its key image"] = function()
  local plugin = makeWorkspace()
  local url = "https://example.com/a.png"
  eq(getImageSrc(plugin, "No image [link](https://example.com)"), nil)
  eq(getImageSrc(plugin, "![a](missing.png) ![b]( " .. url .. " )"), url)
  eq(
    getImageSrc(plugin, "![[Plain note]]\n![](HTTPS://X.test/b)"),
    "HTTPS://X.test/b"
  )

  helpers.writeFile(plugin.workspacePath .. "/pic one.png", "png")
  eq(getImageSrc(plugin, '![x](<pic one.png> "t") ![b](' .. url .. ")"), nil)
end

T["canvas: a key image is written only for types that show it"] = function()
  local plugin = makeWorkspace()
  local claim = getFile(plugin, CLAIM_PATH)
  local url = "https://example.com/a.png"
  helpers.writeFile(
    claim.absolutePath,
    helpers.readFile(claim.absolutePath) .. "\n![](" .. url .. ")\n"
  )
  local plain = addNode(plugin, EMPTY_CANVAS_PATH, CLAIM_PATH)
  local canvasFile = getFile(plugin, EMPTY_CANVAS_PATH)
  local withoutImage = findRecord(canvasFile, plain.shapeId)
  eq(withoutImage.props.imageSrc, nil)

  canvasOperations.removeShape({
    plugin = plugin,
    canvasFile = canvasFile,
    shapeId = plain.shapeId,
  })
  typeUtils.getNodeTypeById(plugin, CLAIM_TYPE_ID).keyImage = true
  local result = addNode(plugin, EMPTY_CANVAS_PATH, CLAIM_PATH)
  local withImage = findRecord(canvasFile, result.shapeId)
  eq(withImage.props.imageSrc, url)
  eq(withImage.props.h, withoutImage.props.h - 12)
end

T["canvas: a created node has its own reference and draw font"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, SCENE_CANVAS_PATH)
  local result = canvasOperations.createDiscourseNodeShape({
    plugin = plugin,
    canvasFile = canvasFile,
    nodeFile = getFile(plugin, CLAIM_PATH),
    nodeType = typeUtils.getNodeTypeById(plugin, QUESTION_TYPE_ID),
  })
  local model = canvasRecords.makeModel(readData(canvasFile))
  local created = model.recordsById[result.shapeId]
  eq(vim.list_slice(json.keys(created), 7), {
    "id",
    "type",
    "props",
    "parentId",
    "index",
    "typeName",
  })
  eq({ created.props.size, created.props.fontFamily }, { "m", "draw" })
  eq(created.props.nodeTypeId, QUESTION_TYPE_ID)
  eq(created.props.src ~= model.recordsById["shape:claim"].props.src, true)
end

T["canvas: a word that is partly bold stays one word"] = function()
  local content = vim.tbl_map(function(text)
    return { type = "text", text = text }
  end, { "un", "believ", "able" })
  local richText =
    { type = "doc", content = { { type = "paragraph", content = content } } }
  eq(
    canvasRecords.getShapeText({ props = { richText = richText } }),
    "unbelievable"
  )
end

T["canvas: a new relation keeps what another program just saved"] = function()
  local plugin = makeWorkspace()
  local path = workspace.getDataFilePath(plugin.workspacePath)
  local data = assert(workspace.readJson(path))
  data.nodesFolderPath = "Moved"
  assert(workspace.modify(path, json.encode(data, 2)))
  eq(
    relationTypeUtils.associateRelationTypeWithNodePair({
      plugin = plugin,
      relationTypeId = SUPPORTS_ID,
      sourceNodeTypeId = QUESTION_TYPE_ID,
      targetNodeTypeId = QUESTION_TYPE_ID,
    }),
    true
  )
  local saved = assert(workspace.readJson(path))
  eq(saved.nodesFolderPath, "Moved")
  eq(#saved.discourseRelations, #data.discourseRelations + 1)
end

return T
