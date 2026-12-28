local helpers = dofile("tests/helpers.lua")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set()

local MODULES_FOLDER = helpers.ROOT .. "/lua/discourse-graphs"
local MAX_FUNCTION_LINES = 70
local MAX_FILE_LINES = 800
local MAX_PARAMETERS = 4
local LONG_FILES = { "lib/yamlParser.lua" }
local ROOT_LAYER = "root"
local ALLOWED_LAYERS = {
  lib = { "lib" },
  host = { "host", "lib", ROOT_LAYER },
  ui = { "ui", "host", "lib", ROOT_LAYER },
}
local COMMANDS_USERS = { "commands", ROOT_LAYER }
local VAGUE_FOLDERS = { "utils", "helpers", "common", "misc", "shared" }
local REQUIRE = 'require%(%s*"discourse%-graphs%.([%w_%.]+)"'
local KNOWN_GLOBALS = vim.split(
  "assert bit dofile error getmetatable io ipairs jit math next os pairs "
    .. "pcall rawget rawset require select setmetatable string table "
    .. "tonumber tostring type unpack vim xpcall coroutine print debug package _G",
  " "
)

local listFiles = function(folder)
  return vim.fs.find(function(name)
    return vim.endswith(name, ".lua")
  end, { path = folder, type = "file", limit = math.huge })
end

local readModules = function()
  local modules = {}
  for _, path in ipairs(listFiles(MODULES_FOLDER)) do
    local file = path:sub(#MODULES_FOLDER + 2)
    local source = helpers.readFile(path)
    modules[file] = {
      name = (file:gsub("%.lua$", ""):gsub("/", ".")),
      source = source,
      lines = vim.split(vim.trim(source), "\n", { plain = true }),
    }
  end
  return modules
end

local collect = function(findOffences)
  local offences = {}
  for file, module in pairs(readModules()) do
    for _, offence in ipairs(findOffences(module, file)) do
      table.insert(offences, string.format("%s: %s", file, offence))
    end
  end
  table.sort(offences)
  return offences
end

local getLayer = function(name)
  return name:match("^(%w+)%.") or ROOT_LAYER
end

local listRequires = function(source)
  return vim.iter(source:gmatch(REQUIRE)):totable()
end

local listFunctions = function(lines)
  local functions = {}
  for first, line in ipairs(lines) do
    local indent = line:match("^(%s*).*%f[%w_]function%f[^%w_][^\"']*%(")
    local isOneLine = line:match("%f[%w_]end%f[^%w_][%s%),]*$")
    if indent and not isOneLine then
      local last = first + 1
      while lines[last] and not lines[last]:match("^" .. indent .. "end") do
        last = last + 1
      end
      local text = table.concat(vim.list_slice(lines, first, last), " ")
      local parameters = text:match("%f[%w_]function[^%(]*%((.-)%)")
      table.insert(functions, {
        line = first,
        length = last - first + 1,
        parameterCount = select(2, parameters:gsub("[%w_%.]+", "")),
      })
    end
  end
  return functions
end

local findCycle = function(requiresByName)
  local states = {}
  local visit
  visit = function(name, path)
    if states[name] == "done" then
      return nil
    end
    local trail = vim.list_extend(vim.list_slice(path), { name })
    if states[name] == "open" then
      return trail
    end
    states[name] = "open"
    for _, required in ipairs(requiresByName[name] or {}) do
      local cycle = visit(required, trail)
      if cycle then
        return cycle
      end
    end
    states[name] = "done"
    return nil
  end
  for name in pairs(requiresByName) do
    local cycle = visit(name, {})
    if cycle then
      return cycle
    end
  end
  return nil
end

local getOpcode = function(jitUtil, source, position)
  return bit.band(jitUtil.funcbc(loadstring(source), position), 0xff)
end

local listGlobals = function(jitUtil, chunk)
  local isGlobalAccess = {
    [getOpcode(jitUtil, "return x", 1)] = true,
    [getOpcode(jitUtil, "x = nil", 2)] = true,
  }
  local names = {}
  local visit
  visit = function(prototype)
    local position = 1
    local instruction = jitUtil.funcbc(prototype, position)
    while instruction do
      if isGlobalAccess[bit.band(instruction, 0xff)] then
        local constant = bit.rshift(instruction, 16)
        names[jitUtil.funck(prototype, -constant - 1)] = true
      end
      position = position + 1
      instruction = jitUtil.funcbc(prototype, position)
    end
    local index = -1
    local constant = jitUtil.funck(prototype, index)
    while constant ~= nil do
      if type(constant) == "proto" then
        visit(constant)
      end
      index = index - 1
      constant = jitUtil.funck(prototype, index)
    end
  end
  visit(chunk)
  return vim.tbl_keys(names)
end

T["standards: shared code never requires a subject"] = function()
  eq(
    collect(function(module)
      local layer = getLayer(module.name)
      return vim.tbl_filter(function(required)
        local requiredLayer = getLayer(required)
        local allowed = ALLOWED_LAYERS[layer]
        if requiredLayer == "commands" then
          return not vim.list_contains(COMMANDS_USERS, layer)
        end
        return allowed ~= nil and not vim.list_contains(allowed, requiredLayer)
      end, listRequires(module.source))
    end),
    {}
  )
end

T["standards: no module requires itself through others"] = function()
  local requiresByName = {}
  for _, module in pairs(readModules()) do
    requiresByName[module.name] = listRequires(module.source)
  end
  eq(findCycle(requiresByName), nil)
end

T["standards: a cycle is found"] = function()
  eq(findCycle({ a = { "b" }, b = { "c" }, c = {} }), nil)
  eq(#findCycle({ a = { "b" }, b = { "a" } }), 3)
end

T["standards: functions are short"] = function()
  eq(
    collect(function(module)
      local long = vim.tbl_filter(function(found)
        return found.length > MAX_FUNCTION_LINES
      end, listFunctions(module.lines))
      return vim.tbl_map(function(found)
        return string.format("%d has %d lines", found.line, found.length)
      end, long)
    end),
    {}
  )
end

T["standards: functions take few parameters"] = function()
  eq(
    collect(function(module)
      local wide = vim.tbl_filter(function(found)
        return found.parameterCount > MAX_PARAMETERS
      end, listFunctions(module.lines))
      return vim.tbl_map(function(found)
        return string.format("%d takes %d", found.line, found.parameterCount)
      end, wide)
    end),
    {}
  )
end

T["standards: files are about one thing"] = function()
  eq(
    collect(function(module, file)
      local isLong = #module.lines > MAX_FILE_LINES
        and not vim.list_contains(LONG_FILES, file)
      return isLong and { #module.lines .. " lines" } or {}
    end),
    {}
  )
end

T["standards: every folder has a subject and more than one file"] = function()
  local offences = {}
  for name, kind in vim.fs.dir(MODULES_FOLDER, { depth = math.huge }) do
    if kind == "directory" then
      local isVague = vim.list_contains(VAGUE_FOLDERS, vim.fs.basename(name))
      local fileCount = #listFiles(vim.fs.joinpath(MODULES_FOLDER, name))
      if isVague or fileCount < 2 then
        table.insert(offences, name)
      end
    end
  end
  eq(offences, {})
end

T["standards: every local at the top of a file is used"] = function()
  eq(
    collect(function(module)
      local code = module.source:gsub('"[^"\n]*"', "")
      return vim
        .iter(("\n" .. code):gmatch("\nlocal ([%w_]+)"))
        :filter(function(name)
          local pattern = "%f[%w_]" .. name .. "%f[^%w_]"
          return select(2, code:gsub(pattern, "")) < 2
        end)
        :totable()
    end),
    {}
  )
end

T["standards: no undefined global is read or written"] = function()
  local hasJitUtil, jitUtil = pcall(require, "jit.util")
  if not hasJitUtil then
    MiniTest.skip("This Neovim has no jit.util")
  end
  local unknown = listGlobals(
    jitUtil,
    assert(loadstring("return function() dgMissing = dgOther end"))
  )
  table.sort(unknown)
  eq(unknown, { "dgMissing", "dgOther" })
  eq(
    collect(function(module)
      local chunk = assert(loadstring(module.source))
      return vim.tbl_filter(function(name)
        return not vim.list_contains(KNOWN_GLOBALS, name)
      end, listGlobals(jitUtil, chunk))
    end),
    {}
  )
end

return T
