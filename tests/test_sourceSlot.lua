local helpers = dofile("tests/helpers.lua")
local sourceSlot = require("discourse-graphs.utils.sourceSlot")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local makeNode = function(id, nodeTypeId)
  return { nodeInstanceId = id, nodeTypeId = nodeTypeId, frontmatter = {} }
end

local makeRelation = function(id, sourceId, created)
  return {
    id = id,
    type = "supports",
    source = "claim-1",
    destination = sourceId,
    created = created,
  }
end

local indexWith = function(relations, typeName)
  return sourceSlot.indexSourceSlotValues({
    relations = relations,
    nodes = {
      makeNode("source-1", "type-source"),
      makeNode("source-2", "type-source"),
      makeNode("claim-1", "type-claim"),
    },
    localSpaceUri = "obsidian:a",
    nodeTypesById = { ["type-source"] = { name = typeName or "Source" } },
  })
end

T["source slot: a tie on the date is broken by the locale order"] = function()
  eq(
    indexWith({
      makeRelation("B", "source-1", 1),
      makeRelation("a", "source-2", 1),
    }),
    { ["claim-1"] = "source-2" }
  )
end

T["source slot: a relation without a date ties with every other"] = function()
  eq(
    indexWith({
      makeRelation("b", "source-1", 1),
      makeRelation("a", "source-2", nil),
    }),
    { ["claim-1"] = "source-2" }
  )
end

T["source slot: the type name is compared without its case"] = function()
  eq(
    indexWith({ makeRelation("a", "source-1", 1) }, "SOURCE"),
    { ["claim-1"] = "source-1" }
  )
end

return T
