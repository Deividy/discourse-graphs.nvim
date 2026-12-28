local helpers = dofile("tests/helpers.lua")
local registerCommands = require("discourse-graphs.commands.registerCommands")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set()

local MAX_COLUMNS = 80
local SOURCE_FOLDERS = { "lua", "plugin", "scripts", "tests" }
local SKIPPED_FOLDERS = {
  fixtures = true,
  deps = true,
  ["local"] = true,
  [".git"] = true,
  [".claude"] = true,
  [".worktrees"] = true,
}
local ANNOTATION_STARTS = { "^%s*%-%-%-@%a+", "^%s*%-%-%-| " }
local MARKDOWN_FILES = { "AGENTS.md", "CLAUDE.md", "README.md" }
local SKILLS_FOLDER = ".agents/skills"

local listFiles
listFiles = function(folder, extension, files)
  for name, kind in vim.fs.dir(folder) do
    local path = vim.fs.joinpath(folder, name)
    if kind == "directory" and not SKIPPED_FOLDERS[name] then
      listFiles(path, extension, files)
    elseif kind == "file" and vim.endswith(name, extension) then
      table.insert(files, path)
    end
  end
  return files
end

local listSourceFiles = function()
  local files = {}
  for _, folder in ipairs(SOURCE_FOLDERS) do
    listFiles(vim.fs.joinpath(helpers.ROOT, folder), ".lua", files)
  end
  return files
end

local readLines = function(path)
  return vim.split(helpers.readFile(path), "\n", { plain = true })
end

local removeStrings = function(line)
  local withoutLongStrings = line:gsub("%[=*%[.-%]=*%]", "")
  local withoutEscapes = withoutLongStrings:gsub("\\.", "")
  local withoutDoubleQuoted = withoutEscapes:gsub('"[^"]*"', "")
  return (withoutDoubleQuoted:gsub("'[^']*'", ""))
end

local isAnnotation = function(line)
  for _, pattern in ipairs(ANNOTATION_STARTS) do
    if line:match(pattern) then
      return true
    end
  end
  return false
end

local isOnlyAString = function(line)
  return line:match("^%s*[%.]*%s*[\"'].*[\"'],?$") ~= nil
end

local collectOffences = function(isOffence)
  local offences = {}
  for _, path in ipairs(listSourceFiles()) do
    for number, line in ipairs(readLines(path)) do
      if isOffence(line) then
        local relativePath = path:sub(#helpers.ROOT + 2)
        table.insert(offences, string.format("%s:%d", relativePath, number))
      end
    end
  end
  return offences
end

T["style: no line passes 80 columns, save a lone string"] = function()
  eq(
    collectOffences(function(line)
      return vim.fn.strdisplaywidth(line) > MAX_COLUMNS
        and not isOnlyAString(line)
        and not isAnnotation(line)
    end),
    {}
  )
end

T["style: the only comments are type annotations"] = function()
  eq(
    collectOffences(function(line)
      if isAnnotation(line) then
        return false
      end
      return removeStrings(line):find("--", 1, true) ~= nil
    end),
    {}
  )
end

T["style: no tabs and no trailing spaces"] = function()
  eq(
    collectOffences(function(line)
      return line:find("\t", 1, true) ~= nil or line:match("%s$") ~= nil
    end),
    {}
  )
end

T["style: only the known markdown files are outside the skills"] = function()
  local skillsFolder = vim.fs.joinpath(helpers.ROOT, SKILLS_FOLDER) .. "/"
  local files = vim.tbl_filter(function(path)
    return not vim.startswith(path, skillsFolder)
  end, listFiles(helpers.ROOT, ".md", {}))
  local names = vim.tbl_map(function(path)
    return path:sub(#helpers.ROOT + 2)
  end, files)
  table.sort(names)
  eq(names, MARKDOWN_FILES)
end

T["style: the plug mappings list every command id"] = function()
  local source =
    helpers.readFile(helpers.ROOT .. "/plugin/discourse-graphs.lua")
  local listed = {}
  local list = source:match("local COMMAND_IDS = (%b{})")
  for id in list:gmatch('"([%w-]+)"') do
    table.insert(listed, id)
  end
  local ids = vim.tbl_map(function(command)
    return command.id
  end, registerCommands.COMMANDS)
  eq(listed, ids)
end

return T
