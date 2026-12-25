local generateUid = require("discourse-graphs.utils.generateUid")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set()

local UUID_V7 = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-7%x%x%x%-[89ab]%x%x%x%-"
  .. string.rep("%x", 12)
  .. "$"
local NANOID_SIZE = 21
local MS_PER_SECOND = 1000
local CLOCK_TOLERANCE_MS = 5000

T["ids: nanoid is 21 characters of the url alphabet"] = function()
  for _ = 1, 200 do
    local id = generateUid.nanoid()
    eq(id:match("^[A-Za-z0-9_-]+$") ~= nil, true)
    eq(#id, NANOID_SIZE)
  end
  eq(#generateUid.nanoid(8), 8)
end

T["ids: generateUid puts the prefix before a nanoid"] = function()
  for _, prefix in ipairs({ "node", "relation", "rel", "rel3" }) do
    local id = generateUid.generateUid(prefix)
    eq(id:match("^" .. prefix .. "_[A-Za-z0-9_-]+$") ~= nil, true)
    eq(#id, #prefix + 1 + NANOID_SIZE)
  end
  eq(vim.startswith(generateUid.generateUid(), "dg_"), true)
end

T["ids: uuidv7 is lowercase, versioned and carries the time"] = function()
  local id = generateUid.uuidv7()
  eq(id:match(UUID_V7) ~= nil, true)
  eq(id, id:lower())
  local timestamp = tonumber(id:sub(1, 8) .. id:sub(10, 13), 16)
  local now = os.time() * MS_PER_SECOND
  eq(math.abs(timestamp - now) < CLOCK_TOLERANCE_MS, true)
end

T["ids: uuidv7 values made in a row are unique and sorted"] = function()
  local ids = {}
  local seen = {}
  for index = 1, 2000 do
    ids[index] = generateUid.uuidv7()
    eq(seen[ids[index]], nil)
    seen[ids[index]] = true
  end
  local sorted = vim.deepcopy(ids)
  table.sort(sorted)
  eq(sorted, ids)
end

return T
