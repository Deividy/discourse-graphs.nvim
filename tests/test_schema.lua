local helpers = dofile("tests/helpers.lua")
local ExportSpecsModal = require("discourse-graphs.components.ExportSpecsModal")
local ImportSpecsModal = require("discourse-graphs.components.ImportSpecsModal")
local json = require("discourse-graphs.utils.json")
local nativeJsonFileDialogs =
  require("discourse-graphs.utils.nativeJsonFileDialogs")
local SchemaConflictResolutionStep =
  require("discourse-graphs.components.SchemaConflictResolutionStep")
local schemaFieldDiff = require("discourse-graphs.utils.schemaFieldDiff")
local schemaMatching = require("discourse-graphs.utils.schemaMatching")
local schemaReconciliation =
  require("discourse-graphs.utils.schemaReconciliation")
local specExport = require("discourse-graphs.utils.specExport")
local specImport = require("discourse-graphs.utils.specImport")
local specValidation = require("discourse-graphs.utils.specValidation")
local tldrawColors = require("discourse-graphs.utils.tldrawColors")
local useSchemaMergePlan =
  require("discourse-graphs.components.useSchemaMergePlan")
local useSchemaSelection =
  require("discourse-graphs.components.useSchemaSelection")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      vim.g.discourse_graphs = { picker = "select" }
    end,
    post_case = helpers.cleanup,
  },
})

local QUESTION_ID = "node_fX2kQ9wLr7TzN0aVbY3cD"
local CLAIM_ID = "node_Hq8-mPz4RtUe1WsXoK6Jv"
local EVIDENCE_ID = "node_Zc5Lw_0yBnG7dTfAqE2Ri"
local SUPPORTS_ID = "relation_Av7QpX2mKe9TzLw4NcR0b"
local SUPPORTS_TRIPLE_ID = "rel3_Fh3ZuN7wKj5YbQe0TkX4g"
local SOURCE_WORKSPACE_ID = "abc123def4567890"

local selectEverything = function(plugin)
  local source = ExportSpecsModal.getSource(plugin)
  return useSchemaSelection
    .useSchemaSelection({ source = source })
    .asSelectionPayload()
end

local exportTo = function(plugin, filePath)
  local schemaFile = specExport.buildSchemaFile({
    plugin = plugin,
    selection = selectEverything(plugin),
  })
  assert(nativeJsonFileDialogs.writeFile(filePath, json.encode(schemaFile, 2)))
  return schemaFile
end

local previewFrom = function(plugin, filePath)
  return assert(specImport.previewSchemaImport({
    plugin = plugin,
    sourcePath = filePath,
    content = helpers.readFile(filePath),
  }))
end

local makeSchemaFile = function(overrides)
  local schemaFile = json.object({
    version = 1,
    exportedAt = "2026-12-24T10:30:00.000Z",
    pluginVersion = "1.5.2",
    vaultName = "Other workspace",
    vaultId = SOURCE_WORKSPACE_ID,
    nodeTypes = {},
    relationTypes = {},
    discourseRelations = {},
    templates = {},
  }, {
    "version",
    "exportedAt",
    "pluginVersion",
    "vaultName",
    "vaultId",
    "nodeTypes",
    "relationTypes",
    "discourseRelations",
    "templates",
  })
  for key, value in pairs(overrides or {}) do
    schemaFile[key] = value
  end
  return schemaFile
end

local findBy = function(items, key, value)
  for _, item in ipairs(items) do
    if item[key] == value then
      return item
    end
  end
  return nil
end

T["schema: the file name is the kebab-case workspace name"] = function()
  eq(
    specValidation.getDgSchemaFileName("My Lab Workspace"),
    "dg-schema-my-lab-workspace.json"
  )
  eq(
    specValidation.getDgSchemaFileName("  Été -- 2026!  "),
    "dg-schema-t-2026.json"
  )
  eq(specValidation.getDgSchemaFileName("***"), "dg-schema-workspace.json")
  eq(specValidation.getDgSchemaFileName(nil), "dg-schema-workspace.json")
end

T["schema: a hex colour becomes its tldraw name or black"] = function()
  eq(tldrawColors.toTldrawColor("green"), "green")
  eq(tldrawColors.toTldrawColor("#4DABF7"), "light-blue")
  eq(tldrawColors.toTldrawColor("#123456"), "black")
  eq(tldrawColors.toTldrawColor(nil), "black")
end

T["schema: an exported file has upstream's keys in order"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  plugin.settings.spaceLocalId = SOURCE_WORKSPACE_ID
  plugin.settings.accountLocalId = "lab"
  local warnings = {}
  local schemaFile = specExport.buildSchemaFile({
    plugin = plugin,
    selection = selectEverything(plugin),
    onWarning = function(message)
      table.insert(warnings, message)
    end,
  })
  eq(json.keys(schemaFile), {
    "version",
    "exportedAt",
    "pluginVersion",
    "vaultName",
    "vaultId",
    "nodeTypes",
    "relationTypes",
    "discourseRelations",
    "templates",
  })
  eq(schemaFile.version, 1)
  eq(schemaFile.pluginVersion, "1.5.2")
  eq(schemaFile.vaultName, vim.fs.basename(plugin.workspacePath))
  eq(schemaFile.vaultId, SOURCE_WORKSPACE_ID)
  eq(
    schemaFile.exportedAt:match(
      "^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d%.%d%d%dZ$"
    ) ~= nil,
    true
  )
  eq(#schemaFile.nodeTypes, 5)
  eq(#schemaFile.relationTypes, 4)
  eq(#schemaFile.discourseRelations, 5)
  eq(warnings, {})

  local templateNames = vim.tbl_map(function(template)
    return template.name
  end, schemaFile.templates)
  eq(templateNames, { "Claim", "Question" })
  eq(
    schemaFile.templates[1].content,
    helpers.readFile(plugin.workspacePath .. "/templates/Claim.md")
  )
end

T["schema: only the selected items are exported"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local warnings = {}
  local schemaFile = specExport.buildSchemaFile({
    plugin = plugin,
    selection = {
      nodeTypeIds = { CLAIM_ID, EVIDENCE_ID },
      relationTypeIds = { SUPPORTS_ID },
      discourseRelationIds = { SUPPORTS_TRIPLE_ID },
      templateNames = { "Claim", "Missing" },
    },
    onWarning = function(message)
      table.insert(warnings, message)
    end,
  })
  eq(#schemaFile.nodeTypes, 2)
  eq(schemaFile.nodeTypes[1].name, "Claim")
  eq(schemaFile.relationTypes[1].label, "supports")
  eq(schemaFile.discourseRelations[1].id, SUPPORTS_TRIPLE_ID)
  eq(#schemaFile.templates, 1)
  eq(warnings, { "Template file not found: Missing.md" })
end

T["schema: an exported file keeps its values when validated"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local filePath = helpers.makeTemporaryFolder() .. "/schema.json"
  exportTo(plugin, filePath)
  local content = helpers.readFile(filePath)
  local parsed = assert(specValidation.parseDgSchemaFile(json.decode(content)))
  eq(vim.deep_equal(parsed, json.decode(content)), true)
end

T["schema: validated items list the known keys, then the others"] = function()
  local parsed = assert(specValidation.parseDgSchemaFile(json.decode([[{
    "extra": 1, "templates": [{ "note": "x", "content": "c", "name": "n" }],
    "vaultId": "id", "vaultName": "v", "pluginVersion": "1", "exportedAt": "e",
    "version": 1,
    "nodeTypes": [{ "future": true, "modified": 2, "created": 1, "tag": "t",
      "color": "#fff", "template": "n", "format": "f", "name": "a",
      "id": "i" }],
    "relationTypes": [{ "authorId": 3, "status": "accepted", "modified": 2,
      "created": 1, "complement": "b", "label": "a", "id": "r" }],
    "discourseRelations": [{ "modified": 2, "created": 1, "zeta": 0,
      "relationshipTypeId": "r", "destinationId": "i", "sourceId": "i",
      "id": "t" }]
  }]])))
  eq(json.keys(parsed), {
    "version",
    "exportedAt",
    "pluginVersion",
    "vaultName",
    "vaultId",
    "nodeTypes",
    "relationTypes",
    "discourseRelations",
    "templates",
    "extra",
  })
  eq(json.keys(parsed.nodeTypes[1]), {
    "id",
    "name",
    "format",
    "template",
    "color",
    "tag",
    "created",
    "modified",
    "future",
  })
  eq(json.keys(parsed.relationTypes[1]), {
    "id",
    "label",
    "complement",
    "color",
    "created",
    "modified",
    "status",
    "authorId",
  })
  eq(json.keys(parsed.discourseRelations[1]), {
    "id",
    "sourceId",
    "destinationId",
    "relationshipTypeId",
    "created",
    "modified",
    "zeta",
  })
  eq(json.keys(parsed.templates[1]), { "name", "content", "note" })
end

T["schema: an incompatible file names its invalid fields"] = function()
  local schemaFile = makeSchemaFile({
    version = 2,
    nodeTypes = {
      json.object({ id = "node_a", name = "Claim", created = 1 }),
    },
    relationTypes = {
      json.object({
        id = "rel_a",
        label = "supports",
        complement = "is supported by",
        status = "pending",
        created = 1,
        modified = 1,
      }),
    },
  })
  schemaFile.templates = nil
  local parsed, err = specValidation.parseDgSchemaFile(schemaFile)
  eq(parsed, nil)
  eq(err.code, "invalidArgument")
  eq(
    err.message,
    "Schema file is incompatible with this version of the plugin. "
      .. "Invalid or missing fields: version, nodeTypes.0.format, "
      .. "nodeTypes.0.modified, relationTypes.0.status, templates"
  )
end

T["schema: a relation type colour in hex is coerced on import"] = function()
  local schemaFile = makeSchemaFile({
    relationTypes = {
      json.object({
        id = "rel_a",
        label = "supports",
        complement = "is supported by",
        color = "#E03131",
        created = 1,
        modified = 1,
      }),
      json.object({
        id = "rel_b",
        label = "extends",
        complement = "is extended by",
        created = 1,
        modified = 1,
      }),
    },
  })
  local parsed = assert(specValidation.parseDgSchemaFile(schemaFile))
  eq(parsed.relationTypes[1].color, "red")
  eq(parsed.relationTypes[2].color, "black")
end

T["schema: matching prefers the id, then the name without case"] = function()
  local localNodeTypes = {
    { id = "node_a", name = "Claim" },
    { id = "node_b", name = "Evidence" },
  }
  eq(
    schemaMatching.findLocalNodeTypeMatch({
      localNodeTypes = localNodeTypes,
      id = "node_b",
      name = "claim",
    }).id,
    "node_b"
  )
  eq(
    schemaMatching.findLocalNodeTypeMatch({
      localNodeTypes = localNodeTypes,
      id = "node_z",
      name = "  CLAIM ",
    }).id,
    "node_a"
  )
  eq(
    schemaMatching.buildSchemaRid({
      spaceUri = "obsidian:" .. SOURCE_WORKSPACE_ID,
      localId = "node_a",
    }),
    "orn:obsidian.schema:abc123def4567890/node_a"
  )
end

T["schema: the database and local ids are diffed both ways"] = function()
  local diff = schemaReconciliation.diffSchemaIds({
    databaseSchemaIds = { "a", "b" },
    localSchemaIds = { "b", "c" },
  })
  eq(diff, { staleSchemaIds = { a = true }, missingSchemaIds = { c = true } })
  eq(
    schemaReconciliation.findIdsMissingSchema({
      rows = {
        { source_local_id = "one", schema_id = vim.NIL },
        { source_local_id = "two", schema_id = 7 },
        { source_local_id = "three" },
      },
      items = {
        { id = "one", typeId = "claim" },
        { id = "two", typeId = "claim" },
        { id = "three", typeId = "other" },
      },
      typeIds = { claim = true },
    }),
    { one = true }
  )
end

T["schema: a selected triple keeps its types selected"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local selection = useSchemaSelection.useSchemaSelection({
    source = ExportSpecsModal.getSource(plugin),
  })
  eq(selection.toggleNodeType(CLAIM_ID, false), {
    ok = false,
    reason = "This node type is required by a selected relation triple. "
      .. "Remove the triple first.",
  })
  eq(selection.toggleRelationType(SUPPORTS_ID, false).ok, false)

  selection.deselectAllRelationTriples()
  eq(selection.toggleNodeType(CLAIM_ID, false), { ok = true })
  eq(selection.selectedNodeTypeIds[CLAIM_ID], nil)

  selection.toggleRelationTriple(SUPPORTS_TRIPLE_ID, true)
  eq(selection.selectedNodeTypeIds[CLAIM_ID], true)
  eq(selection.selectedNodeTypeIds[EVIDENCE_ID], true)
  eq(selection.selectedRelationTypeIds[SUPPORTS_ID], true)

  selection.deselectOptionalNodeTypes()
  eq(selection.asSelectionPayload().nodeTypeIds, { EVIDENCE_ID, CLAIM_ID })
  selection.deselectOptionalRelationTypes()
  eq(selection.asSelectionPayload().relationTypeIds, { SUPPORTS_ID })
end

T["schema: a selection keeps the order in which items were added"] = function()
  local selection = useSchemaSelection.useSchemaSelection({
    source = {
      nodeTypes = {
        { id = "a", name = "A", template = "two" },
        { id = "b", name = "B" },
        { id = "c", name = "C", template = "one" },
      },
      relationTypes = { { id = "r", label = "r" } },
      relationTriples = {
        {
          id = "t",
          sourceId = "c",
          destinationId = "absent",
          relationshipTypeId = "r",
        },
      },
      templateNames = { "one", "two" },
    },
  })
  local getIds = function()
    return selection.asSelectionPayload().nodeTypeIds
  end
  eq(getIds(), { "a", "b", "c", "absent" })
  selection.toggleNodeType("a", false)
  selection.toggleNodeType("a", true)
  selection.toggleNodeType("a", true)
  eq(getIds(), { "b", "c", "absent", "a" })
  selection.deselectOptionalNodeTypes()
  eq(getIds(), { "c", "absent" })
  selection.selectAllNodeTypes()
  eq(getIds(), { "a", "b", "c" })
  selection.toggleTemplate("one", false)
  selection.toggleTemplate("one", true)
  eq(selection.asSelectionPayload().templateNames, { "two", "one" })
end

T["schema: the export starts with the templates node types use"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  helpers.writeFile(plugin.workspacePath .. "/templates/Unused.md", "Body\n")
  local source = ExportSpecsModal.getSource(plugin)
  eq(source.templateNames, { "Claim", "Question", "Unused" })
  local selection = ExportSpecsModal.getSelection(source)
  eq(selection.asSelectionPayload().templateNames, { "Question", "Claim" })
end

T["schema: an import into an empty workspace creates everything"] = function()
  local sourcePlugin = helpers.getPlugin(helpers.makeWorkspace())
  sourcePlugin.settings.spaceLocalId = SOURCE_WORKSPACE_ID
  sourcePlugin.settings.accountLocalId = "lab"
  local filePath = helpers.makeTemporaryFolder() .. "/schema.json"
  exportTo(sourcePlugin, filePath)

  local targetWorkspace = helpers.makeEmptyWorkspace()
  helpers.writeFile(
    workspace.getDataFilePath(targetWorkspace),
    json.encode(
      json.object({
        nodeTypes = {},
        relationTypes = {},
        discourseRelations = {},
        laterSetting = "kept",
        syncModeEnabled = true,
        spaceNames = json.object({ ["obsidian:x"] = "Lab" }),
        futureSetting = json.object({ ratio = 0.25 }),
      }),
      2
    )
  )
  local plugin = helpers.getPlugin(targetWorkspace)
  local preview = previewFrom(plugin, filePath)
  eq(preview.previewStats.nodeTypes, { total = 5, new = 5, existing = 0 })
  eq(
    preview.previewStats.discourseRelations,
    { total = 5, new = 5, existing = 0 }
  )
  eq(preview.conflicts, {})

  local warnings = {}
  local result = assert(specImport.applySchemaImportSelection({
    plugin = plugin,
    loadedSchemaFile = preview.loadedSchemaFile,
    selection = selectEverything(sourcePlugin),
    onWarning = function(message)
      table.insert(warnings, message)
    end,
  }))
  eq(result.created.nodeTypes, 5)
  eq(result.created.relationTypes, 4)
  eq(result.created.discourseRelations, 5)
  eq(result.merged, { nodeTypes = 0, relationTypes = 0, templates = 0 })

  local saved =
    json.decode(helpers.readFile(workspace.getDataFilePath(targetWorkspace)))
  eq(saved.laterSetting, "kept")
  eq(saved.syncModeEnabled, nil)
  eq(plugin.settings.syncModeEnabled, false)
  eq(saved.futureSetting.ratio, 0.25)

  local claim = findBy(saved.nodeTypes, "id", CLAIM_ID)
  eq(claim.name, "Claim")
  eq(claim.importedFromRid, "orn:obsidian.schema:abc123def4567890/" .. CLAIM_ID)
  local supports = findBy(saved.relationTypes, "id", SUPPORTS_ID)
  eq(supports.status, "accepted")
  eq(
    supports.importedFromRid,
    "orn:obsidian.schema:abc123def4567890/" .. SUPPORTS_ID
  )

  local triple = findBy(
    saved.discourseRelations,
    "importedFromRid",
    "orn:obsidian.schema:abc123def4567890/" .. SUPPORTS_TRIPLE_ID
  )
  eq(triple.sourceId, EVIDENCE_ID)
  eq(triple.destinationId, CLAIM_ID)
  eq(triple.relationshipTypeId, SUPPORTS_ID)
  eq(triple.status, "accepted")
  eq(triple.id:match("^%x+%-%x+%-7%x+%-%x+%-%x+$") ~= nil, true)
end

T["schema: importing a workspace's own export changes nothing"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local filePath = helpers.makeTemporaryFolder() .. "/schema.json"
  exportTo(plugin, filePath)
  plugin = helpers.getPlugin(plugin.workspacePath)
  local dataFilePath = workspace.getDataFilePath(plugin.workspacePath)
  local before = json.decode(helpers.readFile(dataFilePath))

  local preview = previewFrom(plugin, filePath)
  eq(preview.previewStats.nodeTypes, { total = 5, new = 0, existing = 5 })
  eq(preview.previewStats.templates, { total = 2, new = 0, existing = 2 })
  eq(preview.conflicts, {})

  local result = assert(specImport.applySchemaImportSelection({
    plugin = plugin,
    loadedSchemaFile = preview.loadedSchemaFile,
    selection = selectEverything(plugin),
  }))
  eq(result.created, {
    nodeTypes = 0,
    relationTypes = 0,
    discourseRelations = 0,
    templates = 0,
  })
  local after = json.decode(helpers.readFile(dataFilePath))
  eq(json.encode(after.nodeTypes), json.encode(before.nodeTypes))
  eq(json.encode(after.relationTypes), json.encode(before.relationTypes))
  eq(
    json.encode(after.discourseRelations),
    json.encode(before.discourseRelations)
  )
end

local makeConflictingFile = function(plugin)
  local filePath = helpers.makeTemporaryFolder() .. "/schema.json"
  local schemaFile = exportTo(plugin, filePath)
  local copy = json.decode(json.encode(schemaFile))
  local claim = findBy(copy.nodeTypes, "id", CLAIM_ID)
  claim.id = "node_from_elsewhere"
  claim.name = "claim"
  claim.format = "CLAIM - {content}"
  claim.color = "#000000"
  claim.description = ""
  local supports = findBy(copy.relationTypes, "id", SUPPORTS_ID)
  supports.complement = "backs"
  supports.color = "#099268"
  findBy(copy.templates, "name", "Claim").content = "Imported body\n"
  for _, relation in ipairs(copy.discourseRelations) do
    for _, key in ipairs({ "sourceId", "destinationId" }) do
      if relation[key] == CLAIM_ID then
        relation[key] = "node_from_elsewhere"
      end
    end
  end
  assert(nativeJsonFileDialogs.writeFile(filePath, json.encode(copy, 2)))
  return filePath
end

T["schema: fields that differ are listed, names are not"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local preview = previewFrom(plugin, makeConflictingFile(plugin))
  eq(preview.previewStats.nodeTypes.existing, 5)
  eq(preview.previewStats.discourseRelations.existing, 5)

  local summary = vim.tbl_map(function(conflict)
    return {
      conflict.category,
      conflict.schemaId,
      conflict.label,
      vim.tbl_map(function(change)
        return change.field
      end, conflict.changes),
    }
  end, preview.conflicts)
  eq(summary, {
    { "nodeType", "node_from_elsewhere", "Claim", { "format", "color" } },
    { "relationType", SUPPORTS_ID, "supports", { "complement" } },
    { "template", "Claim", "Claim.md", { "content" } },
  })
  eq(preview.conflicts[1].changes[1], {
    field = "format",
    localValue = "CLM - {content}",
    importedValue = "CLAIM - {content}",
  })
end

T["schema: only the chosen fields are merged"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local preview = previewFrom(plugin, makeConflictingFile(plugin))
  local selection = useSchemaSelection.useSchemaSelection({
    source = {
      nodeTypes = preview.loadedSchemaFile.schemaFile.nodeTypes,
      relationTypes = preview.loadedSchemaFile.schemaFile.relationTypes,
      relationTriples = preview.loadedSchemaFile.schemaFile.discourseRelations,
      templateNames = { "Claim", "Question" },
    },
  })
  local mergePlan = useSchemaMergePlan.useSchemaMergePlan()
  mergePlan.toggleField({
    category = "nodeType",
    schemaId = "node_from_elsewhere",
    field = "format",
    shouldSelect = true,
  })
  mergePlan.setAllFields({
    conflict = preview.conflicts[2],
    shouldSelect = true,
  })
  mergePlan.setAllFields({
    conflict = preview.conflicts[3],
    shouldSelect = true,
  })
  eq(mergePlan.countSelectedFields(preview.conflicts[1]), 1)

  local modifiedBefore =
    findBy(plugin.settings.nodeTypes, "id", CLAIM_ID).modified
  local result = assert(specImport.applySchemaImportSelection({
    plugin = plugin,
    loadedSchemaFile = preview.loadedSchemaFile,
    selection = selection.asSelectionPayload(),
    mergePlan = mergePlan.asMergePlan(),
  }))
  eq(result.merged, { nodeTypes = 1, relationTypes = 1, templates = 1 })
  eq(result.created, {
    nodeTypes = 0,
    relationTypes = 0,
    discourseRelations = 0,
    templates = 0,
  })

  local saved = json.decode(
    helpers.readFile(workspace.getDataFilePath(plugin.workspacePath))
  )
  eq(#saved.nodeTypes, 5)
  eq(#saved.discourseRelations, 5)
  local claim = findBy(saved.nodeTypes, "id", CLAIM_ID)
  eq(claim.name, "Claim")
  eq(claim.format, "CLAIM - {content}")
  eq(claim.color, "#7DA13E")
  eq(claim.importedFromRid, nil)
  eq(claim.modified > modifiedBefore, true)
  eq(
    claim.template,
    "Claim (from " .. vim.fs.basename(plugin.workspacePath) .. ")"
  )
  eq(
    helpers.readFile(
      string.format("%s/templates/%s.md", plugin.workspacePath, claim.template)
    ),
    "Imported body\n"
  )
  eq(
    helpers.readFile(plugin.workspacePath .. "/templates/Claim.md")
      ~= "Imported body\n",
    true
  )
  local supports = findBy(saved.relationTypes, "id", SUPPORTS_ID)
  eq(supports.complement, "backs")
  eq(supports.color, "green")
end

T["schema: a triple without its types is skipped with a warning"] = function()
  local sourcePlugin = helpers.getPlugin(helpers.makeWorkspace())
  local filePath = helpers.makeTemporaryFolder() .. "/schema.json"
  exportTo(sourcePlugin, filePath)
  local targetWorkspace = helpers.makeEmptyWorkspace()
  helpers.writeFile(
    workspace.getDataFilePath(targetWorkspace),
    '{ "nodeTypes": [], "relationTypes": [], "discourseRelations": [] }'
  )
  local plugin = helpers.getPlugin(targetWorkspace)
  local preview = previewFrom(plugin, filePath)

  local warnings = {}
  local result = assert(specImport.applySchemaImportSelection({
    plugin = plugin,
    loadedSchemaFile = preview.loadedSchemaFile,
    selection = {
      nodeTypeIds = { "node_missing" },
      relationTypeIds = {},
      discourseRelationIds = { SUPPORTS_TRIPLE_ID },
      templateNames = {},
    },
    onWarning = function(message)
      table.insert(warnings, message)
    end,
  }))
  eq(result.created.discourseRelations, 0)
  eq(plugin.settings.nodeTypes, {})
  eq(warnings, {
    'Node type "node_missing" was selected but missing from schema file.',
    'Relation "Evidence supports Claim" skipped: '
      .. "it references a type that is not in this workspace.",
  })
end

T["schema: the import messages follow upstream's wording"] = function()
  eq(
    ImportSpecsModal.buildImportCompleteMessage({
      created = {
        nodeTypes = 1,
        relationTypes = 2,
        discourseRelations = 3,
        templates = 4,
      },
      merged = { nodeTypes = 0, relationTypes = 0, templates = 0 },
    }),
    "Import complete: 1 node type(s), 2 relation type(s), "
      .. "3 relation triple(s), and 4 template(s) created."
  )
  eq(
    ImportSpecsModal.buildImportCompleteMessage({
      created = {
        nodeTypes = 0,
        relationTypes = 0,
        discourseRelations = 0,
        templates = 0,
      },
      merged = { nodeTypes = 1, relationTypes = 2, templates = 3 },
    }),
    "Import complete: 0 node type(s), 0 relation type(s), "
      .. "0 relation triple(s), and 0 template(s) created. "
      .. "Updated 1 node type(s) and 2 relation type(s), "
      .. "and added 3 template copy(ies)."
  )
  eq(
    ImportSpecsModal.buildExistingItemNotes({
      existingSchemaIds = { a = true, b = true },
      conflicts = {
        { category = "nodeType", schemaId = "a", changes = { {}, {} } },
        { category = "relationType", schemaId = "b", changes = { {} } },
      },
      category = "nodeType",
    }),
    { a = "in workspace, 2 field(s) differ", b = "in workspace, identical" }
  )
  eq(schemaFieldDiff.TEMPLATE_CONTENT_FIELD, "content")
end

T["schema: the export view writes the chosen file"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local filePath = helpers.makeTemporaryFolder() .. "/out.json"
  local shown = helpers.answerInputWith({ filePath })

  ExportSpecsModal.openExportSpecsModal(plugin)
  eq(vim.api.nvim_buf_get_name(0), "discourse-graphs://export-schema")
  eq(helpers.getLines()[1], "Export discourse graph schema")
  eq(helpers.hasLine("  [x] Claim  required by selected triple"), true)
  eq(helpers.hasLine("  [x] Evidence  supports  Claim"), true)
  eq(helpers.hasLine("  [x] Claim.md  (used by Claim)"), true)

  helpers.gotoLine("[x] Issue")
  helpers.press("<Space>")
  eq(helpers.hasLine("  [ ] Issue"), true)
  helpers.gotoLine("[x] Claim  required")
  local notices = helpers.captureNotices(function()
    helpers.press("<Space>")
  end)
  eq(notices, {})
  eq(helpers.hasLine("  [x] Claim  required by selected triple"), true)

  notices = helpers.captureNotices(function()
    vim.cmd("write")
  end)
  eq(shown[1].prompt, "Export discourse graph schema: ")
  eq(
    vim.fs.basename(shown[1].default),
    specValidation.getDgSchemaFileName(vim.fs.basename(plugin.workspacePath))
  )
  eq(notices, { string.format("Exported schema to %s.", filePath) })

  local exported = json.decode(helpers.readFile(filePath))
  eq(#exported.nodeTypes, 4)
  eq(findBy(exported.nodeTypes, "name", "Issue"), nil)
  eq(vim.fn.bufnr("discourse-graphs://export-schema"), -1)
end

local openPreviewOf = function(plugin)
  ImportSpecsModal.openImportSpecsModal(plugin)
  helpers.press("<CR>")
end

T["schema: the import starts on a screen that asks for the file"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local filePath = makeConflictingFile(plugin)
  helpers.answerInputWith({ false, filePath })
  ImportSpecsModal.openImportSpecsModal(plugin)
  eq(helpers.getLines()[1], "Import discourse graph schema")
  eq(
    helpers.hasLine(
      "Same dependency rules as export apply here during selection."
    ),
    true
  )
  helpers.press("<CR>")
  eq(helpers.getLines()[1], "Import discourse graph schema")
  helpers.press("<CR>")
  eq(helpers.getLines()[1], "Import schema preview")
  helpers.press("f")
  eq(helpers.getLines()[1], "Import discourse graph schema")
  helpers.press("q")
  eq(vim.fn.bufnr("discourse-graphs://import-schema"), -1)
end

T["schema: back from the conflicts keeps the selection"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  helpers.answerInputWith({ makeConflictingFile(plugin) })
  openPreviewOf(plugin)
  helpers.gotoLine("[x] Issue")
  helpers.press("<Space>")
  vim.cmd("write")
  helpers.press("b")
  eq(helpers.getLines()[1], "Import schema preview")
  eq(helpers.hasLine("  [ ] Issue"), true)
  eq(vim.fn.bufnr("discourse-graphs://import-schema-conflicts"), -1)
end

T["schema: long conflict values wrap instead of being cut"] = function()
  local long = "one two three four five six seven eight " .. ("x"):rep(30)
  local rows = SchemaConflictResolutionStep.getRows({
    conflicts = {
      {
        category = "nodeType",
        schemaId = "a",
        label = "Claim",
        changes = {
          { field = "description", localValue = long, importedValue = "é" },
          { field = "color", localValue = "#ff0000", importedValue = "" },
        },
      },
    },
    mergePlan = useSchemaMergePlan.useSchemaMergePlan(),
    sourceWorkspaceName = "Lab",
    sourcePath = "/x.json",
  })
  local shown = {}
  local swatches = {}
  for _, row in ipairs(rows) do
    local change = row.data and row.data.change
    if change and change.field == "description" then
      table.insert(shown, (row.text:sub(19, 46):gsub("^%(x%)", "")))
    end
    if change and change.field == "color" then
      swatches = row.marks
      eq(row.text:sub(swatches[1].first + 1, swatches[1].last), "●")
    end
  end
  eq((table.concat(shown):gsub("%s", "")), (long:gsub("%s", "")))
  eq(#swatches, 1)
end

T["schema: a failed import says why and leaves the file alone"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local before =
    helpers.readFile(workspace.getDataFilePath(plugin.workspacePath))
  local filePath = helpers.makeTemporaryFolder() .. "/schema.json"
  helpers.writeFile(
    filePath,
    json.encode(makeSchemaFile({
      templates = { json.object({ name = "New", content = "x" }) },
    }))
  )
  local templates = require("discourse-graphs.utils.templates")
  helpers.standIn(
    "utils.templates",
    vim.tbl_extend("force", templates, {
      createTemplateFile = function()
        error("disk full", 0)
      end,
    })
  )
  helpers.answerInputWith({ filePath })
  openPreviewOf(plugin)
  eq(
    helpers.captureNotices(function()
      vim.cmd("write")
    end),
    { "Failed to import schema: disk full" }
  )
  eq(helpers.getLines()[1], "Import schema preview")
  eq(helpers.readFile(workspace.getDataFilePath(plugin.workspacePath)), before)
end

T["schema: a template is exported as it is on disk"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local path = plugin.workspacePath .. "/templates/Claim.md"
  local onDisk = helpers.readFile(path)
  helpers.editFile(path)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "not saved" })
  local schemaFile = specExport.buildSchemaFile({
    plugin = plugin,
    selection = selectEverything(plugin),
  })
  eq(findBy(schemaFile.templates, "name", "Claim").content, onDisk)
end

T["schema: the export path gets a json extension"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local filePath = helpers.makeTemporaryFolder() .. "/out"
  helpers.answerInputWith({ filePath })
  ExportSpecsModal.openExportSpecsModal(plugin)
  eq(
    helpers.captureNotices(function()
      vim.cmd("write")
    end),
    { string.format("Exported schema to %s.json.", filePath) }
  )
  eq(vim.uv.fs_stat(filePath), nil)
end

T["schema: the import view previews, resolves and applies"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local filePath = makeConflictingFile(plugin)
  helpers.answerInputWith({ filePath })

  openPreviewOf(plugin)
  eq(helpers.getLines()[1], "Import schema preview")
  eq(helpers.hasLine("Source file: " .. filePath), true)
  eq(helpers.hasLine("  Node types: 5 total (0 new, 5 existing)"), true)
  eq(helpers.hasLine("  [x] claim  (in workspace, 2 field(s) differ)"), true)
  eq(helpers.hasLine(":w Choose what to keep (3)"), true)

  vim.cmd("write")
  eq(vim.api.nvim_buf_get_name(0), "discourse-graphs://import-schema-conflicts")
  eq(vim.fn.bufnr("discourse-graphs://import-schema$"), -1)
  eq(helpers.hasLine("3 item(s) already in this workspace"), true)
  eq(helpers.hasLine("0 of 4 field(s) will come from the file"), true)
  helpers.gotoLine("Format  ")
  helpers.press("<Space>")
  eq(helpers.hasLine("1 of 4 field(s) will come from the file"), true)

  local notices = helpers.captureNotices(function()
    vim.cmd("write")
  end)
  eq(notices, {
    "Import complete: 0 node type(s), 0 relation type(s), "
      .. "0 relation triple(s), and 0 template(s) created. "
      .. "Updated 1 node type(s) and 0 relation type(s), "
      .. "and added 0 template copy(ies).",
  })
  eq(
    findBy(plugin.settings.nodeTypes, "id", CLAIM_ID).format,
    "CLAIM - {content}"
  )
  eq(vim.fn.bufnr("discourse-graphs://import-schema"), -1)
end

T["schema: a file that is not a schema is refused with a notice"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local folder = helpers.makeTemporaryFolder()
  helpers.writeFile(folder .. "/broken.json", "{ not json")
  helpers.writeFile(folder .. "/other.json", '{ "version": 1 }')

  helpers.writeFile(folder .. "/marked.json", "\239\187\191{}")
  helpers.writeFile(folder .. "/notes.txt", "{}")

  helpers.answerInputWith({
    folder .. "/broken.json",
    folder .. "/other.json",
    folder .. "/marked.json",
    folder .. "/notes.txt",
  })
  local notices = helpers.captureNotices(function()
    openPreviewOf(plugin)
    for _ = 1, 3 do
      helpers.press("<CR>")
    end
  end)
  eq(helpers.getLines()[1], "Import discourse graph schema")
  eq(
    notices[3],
    "Failed to load schema file: Unexpected token '\239\187\191', "
      .. '"\239\187\191{}" is not valid JSON'
  )
  eq(
    notices[4],
    string.format(
      "Failed to load schema file: %s/notes.txt is not a JSON file",
      folder
    )
  )
  eq(vim.startswith(notices[1], "Failed to load schema file: "), true)
  eq(
    notices[2],
    "Schema file is incompatible with this version of the plugin. "
      .. "Invalid or missing fields: exportedAt, pluginVersion, vaultName, "
      .. "vaultId, nodeTypes, relationTypes, discourseRelations, templates"
  )
end

return T
