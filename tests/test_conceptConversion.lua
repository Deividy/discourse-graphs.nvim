local helpers = dofile("tests/helpers.lua")
local support = dofile("tests/fixtures/sync/support.lua")
local conceptConversion = require("discourse-graphs.sync.conceptConversion")
local httpRequest = require("discourse-graphs.lib.httpRequest")
local json = require("discourse-graphs.lib.json")
local sourceSlot = require("discourse-graphs.sync.sourceSlot")
local typeUtils = require("discourse-graphs.schema.typeUtils")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({
  hooks = { post_case = support.cleanup },
})

local FIXTURE_FOLDER = helpers.ROOT .. "/tests/fixtures/sync/"
local LOCAL_SPACE_URI = "obsidian:0123456789abcdef"

local readInput = function()
  return assert(
    json.decode(helpers.readFile(FIXTURE_FOLDER .. "conversionInput.json"))
  )
end

local readExpected = function()
  return vim.json.decode(
    helpers.readFile(FIXTURE_FOLDER .. "conversionExpected.json")
  )
end

local toPlain = function(value)
  return vim.json.decode(httpRequest.encodeBody(value))
end

local indexById = function(items)
  local byId = {}
  for _, item in ipairs(items) do
    byId[item.id] = item
  end
  return byId
end

local listValues = function(object)
  return vim.tbl_map(function(key)
    return object[key]
  end, json.keys(object))
end

local toNodes = function(input)
  return vim.tbl_map(function(node)
    return {
      file = { path = node.path, basename = node.basename },
      frontmatter = node.frontmatter,
      nodeTypeId = node.nodeTypeId,
      nodeInstanceId = node.nodeInstanceId,
      created = node.created,
      last_modified = node.last_modified,
      changeTypes = node.changeTypes,
      sourceDocument = node.sourceDocument,
      titleEmbedding = node.titleEmbedding,
      fullText = node.fullText,
    }
  end, input.nodes)
end

local convert = function(input)
  local shared =
    { accountLocalId = input.accountLocalId, userId = input.userId }
  local with = function(fields)
    return vim.tbl_extend("force", {}, shared, fields)
  end
  local relationTypes =
    vim.tbl_filter(typeUtils.isAcceptedSchema, input.relationTypes)
  local triples =
    vim.tbl_filter(typeUtils.isAcceptedSchema, input.discourseRelations)
  local nodeTypesById = indexById(input.nodeTypes)
  local relationTypesById = indexById(relationTypes)
  local nodes = toNodes(input)
  local allNodesById = {}
  for _, node in ipairs(nodes) do
    allNodesById[node.nodeInstanceId] = node
  end

  local converted = {
    nodeSchemas = vim.tbl_map(function(node)
      return conceptConversion.discourseNodeSchemaToLocalConcept(with({
        node = node,
        templateContent = input.templateContentByNodeTypeId[node.id],
      }))
    end, input.nodeTypes),
    relationTypeSchemas = vim.tbl_map(function(relationType)
      return conceptConversion.discourseRelationTypeToLocalConcept(
        with({ relationType = relationType })
      )
    end, relationTypes),
    tripleSchemas = vim.tbl_map(function(relation)
      return conceptConversion.discourseRelationTripleSchemaToLocalConcept(
        with({
          relation = relation,
          nodeTypesById = nodeTypesById,
          relationTypesById = relationTypesById,
        })
      )
    end, triples),
    nodeInstances = vim.tbl_map(function(nodeData)
      local hasContent = vim.list_contains(nodeData.changeTypes, "content")
      return conceptConversion.discourseNodeInstanceToLocalConcept(with({
        nodeData = nodeData,
        nodeTypesById = nodeTypesById,
        changedContent = {
          fullText = hasContent and nodeData.fullText or nil,
          titleEmbedding = nodeData.titleEmbedding,
        },
      }))
    end, nodes),
    relationInstances = {},
  }
  for _, relationInstanceData in ipairs(listValues(input.relations)) do
    local concept = conceptConversion.relationInstanceToLocalConcept(with({
      relationTypesById = relationTypesById,
      allNodesById = allNodesById,
      relationInstanceData = relationInstanceData,
    }))
    table.insert(converted.relationInstances, concept or vim.NIL)
  end
  return converted, nodes, nodeTypesById
end

local listAll = function(converted)
  local all = {}
  for _, kind in ipairs({
    "nodeSchemas",
    "relationTypeSchemas",
    "tripleSchemas",
    "nodeInstances",
    "relationInstances",
  }) do
    for _, concept in ipairs(converted[kind]) do
      if concept ~= vim.NIL then
        table.insert(all, concept)
      end
    end
  end
  return all
end

for _, kind in ipairs({
  "nodeSchemas",
  "relationTypeSchemas",
  "tripleSchemas",
  "nodeInstances",
  "relationInstances",
}) do
  T["conversion: " .. kind .. " equal upstream's output"] = function()
    local converted = convert(readInput())
    eq(toPlain(converted[kind]), readExpected()[kind])
  end
end

T["conversion: concepts follow their dependencies, as upstream"] = function()
  local converted = convert(readInput())
  local result = conceptConversion.orderConceptsByDependency(listAll(converted))
  local orderedIds = vim.tbl_map(function(concept)
    return concept.source_local_id
  end, result.ordered)
  eq(orderedIds, readExpected().orderedIds)
  eq(result.missing, readExpected().missing)
end

T["conversion: the source slot index equals upstream's"] = function()
  local input = readInput()
  local _, nodes, nodeTypesById = convert(input)
  eq(
    sourceSlot.indexSourceSlotValues({
      relations = listValues(input.relations),
      nodes = nodes,
      localSpaceUri = LOCAL_SPACE_URI,
      nodeTypesById = nodeTypesById,
    }),
    readExpected().sourceSlotByNodeId
  )
end

T["conversion: a tentative relation never fills the source slot"] = function()
  local source = {
    nodeInstanceId = "source-1",
    nodeTypeId = "type-source",
    frontmatter = {},
  }
  local claim =
    { nodeInstanceId = "claim-1", nodeTypeId = "type-claim", frontmatter = {} }
  local relation = {
    id = "relation-1",
    type = "supports",
    source = "claim-1",
    destination = "source-1",
    created = 1,
    tentative = false,
  }
  eq(
    sourceSlot.indexSourceSlotValues({
      relations = { relation },
      nodes = { source, claim },
      localSpaceUri = LOCAL_SPACE_URI,
      nodeTypesById = { ["type-source"] = { name = "Source" } },
    }),
    {}
  )
end

T["conversion: a stored slot pointing elsewhere is stale"] = function()
  local rows = {
    {
      source_local_id = "claim-1",
      reference_content = { sourceDocument = 7 },
      concepts_of_relation = {
        { id = 7, space_id = 1, source_local_id = "source-old" },
      },
    },
    {
      source_local_id = "claim-2",
      reference_content = {},
      concepts_of_relation = {},
    },
  }
  eq(
    sourceSlot.findStaleSourceSlotNodeIds({
      rows = rows,
      sourceSlotByNodeId = { ["claim-1"] = "source-new" },
      spaceId = 1,
    }),
    { ["claim-1"] = true }
  )
end

T["concepts: the missing ids keep the order they are found in"] = function()
  local sorted = conceptConversion.orderConceptsByDependency({
    {
      source_local_id = "first",
      schema_represented_by_local_id = "z-schema",
      local_reference_content = { source = "second", destination = "y" },
    },
    { source_local_id = "second", schema_represented_by_local_id = "a-schema" },
  })
  eq(sorted.missing, { "a-schema", "y", "z-schema" })
end

T["concepts: a relation with a null author gets the account's"] = function()
  local node = { file = { path = "a.md", basename = "a" }, frontmatter = {} }
  local relationTypes = { supports = { id = "supports", label = "supports" } }
  local convertWith = function(authorId)
    return conceptConversion.relationInstanceToLocalConcept({
      accountLocalId = "account",
      userId = 7,
      relationTypesById = relationTypes,
      allNodesById = { a = node, b = node },
      relationInstanceData = {
        id = "relation",
        type = "supports",
        source = "a",
        destination = "b",
        created = 0,
        authorId = authorId,
      },
    }).author_id
  end
  eq(convertWith(vim.NIL), 7)
  eq(convertWith(nil), 7)
  eq(convertWith(9), 9)
end

return T
