local jsString = require("discourse-graphs.utils.jsString")

local M = {}

---@class NodeTypeIdentity
---@field rid? string
---@field localId? string
---@field importedFromRid? string
---@field name? string

M.ROAM_DEFAULT_NODE_TYPE_IDS = {
  ["_CLM-node"] = true,
  ["_QUE-node"] = true,
  ["_EVD-node"] = true,
  ["_SRC-node"] = true,
}

local normalizeName = function(name)
  return jsString.toLowerCase(jsString.trim(name))
end

local sameValue = function(left, right)
  return left ~= nil and left == right
end

local countStrong = function(matches)
  local count = 0
  for _, match in ipairs(matches) do
    if match == "strong" then
      count = count + 1
    end
  end
  return count
end

---@param a NodeTypeIdentity
---@param b NodeTypeIdentity
---@return "strong" | "name" | nil
function M.matchNodeTypes(a, b)
  local hasSameLocalId = sameValue(a.localId, b.localId)
    and not M.ROAM_DEFAULT_NODE_TYPE_IDS[a.localId]
  local isStrong = sameValue(a.rid, b.rid)
    or hasSameLocalId
    or sameValue(a.importedFromRid, b.rid)
    or sameValue(a.rid, b.importedFromRid)
    or sameValue(a.importedFromRid, b.importedFromRid)
  if isStrong then
    return "strong"
  end
  local hasSameName = a.name ~= nil
    and b.name ~= nil
    and normalizeName(a.name) == normalizeName(b.name)
  if hasSameName then
    return "name"
  end
  return nil
end

---@generic T
---@param candidates { candidate: T, source: NodeTypeIdentity, destination: NodeTypeIdentity }[]
---@param ends { source: NodeTypeIdentity, destination: NodeTypeIdentity }
---@return T?
function M.pickTripleCandidate(candidates, ends)
  local best = -math.huge
  local scored = {}
  for _, entry in ipairs(candidates) do
    local sourceMatch = M.matchNodeTypes(ends.source, entry.source)
    local destinationMatch =
      M.matchNodeTypes(ends.destination, entry.destination)
    if sourceMatch and destinationMatch then
      local strongCount = countStrong({ sourceMatch, destinationMatch })
      best = math.max(best, strongCount)
      table.insert(
        scored,
        { candidate = entry.candidate, strongCount = strongCount }
      )
    end
  end

  local deciding = vim.tbl_filter(function(entry)
    return entry.strongCount == best
  end, scored)
  if #deciding ~= 1 then
    return nil
  end
  return deciding[1].candidate
end

---@param tripleName string
---@param label string
---@return { source: string, destination: string }?
function M.parseTripleEndNames(tripleName, label)
  local separator = string.format(" -%s-> ", label)
  local parts = vim.split(tripleName, separator, { plain = true })
  if #parts ~= 2 then
    return nil
  end
  return { source = parts[1], destination = parts[2] }
end

return M
