local errors = require("discourse-graphs.utils.errors")
local jsString = require("discourse-graphs.utils.jsString")
local json = require("discourse-graphs.utils.json")
local toTldrawColor =
  require("discourse-graphs.utils.tldrawColors").toTldrawColor

local M = {}

M.DG_SCHEMA_EXPORT_VERSION = 1

local FALLBACK_WORKSPACE_NAME = "workspace"
local IMPORT_STATUSES = { "provisional", "accepted" }

---@class SchemaFieldRule
---@field key string
---@field type "string" | "number" | "boolean" | "status" | "color"
---@field isOptional? boolean

---@type SchemaFieldRule[]
local DISCOURSE_NODE_RULES = {
  { key = "id", type = "string" },
  { key = "name", type = "string" },
  { key = "format", type = "string" },
  { key = "template", type = "string", isOptional = true },
  { key = "description", type = "string", isOptional = true },
  { key = "shortcut", type = "string", isOptional = true },
  { key = "color", type = "string", isOptional = true },
  { key = "tag", type = "string", isOptional = true },
  { key = "keyImage", type = "boolean", isOptional = true },
  { key = "folderPath", type = "string", isOptional = true },
  { key = "created", type = "number" },
  { key = "modified", type = "number" },
  { key = "importedFromRid", type = "string", isOptional = true },
  { key = "authorId", type = "number", isOptional = true },
}

---@type SchemaFieldRule[]
local DISCOURSE_RELATION_TYPE_RULES = {
  { key = "id", type = "string" },
  { key = "label", type = "string" },
  { key = "complement", type = "string" },
  { key = "color", type = "color" },
  { key = "created", type = "number" },
  { key = "modified", type = "number" },
  { key = "importedFromRid", type = "string", isOptional = true },
  { key = "status", type = "status", isOptional = true },
  { key = "authorId", type = "number", isOptional = true },
}

---@type SchemaFieldRule[]
local DISCOURSE_RELATION_RULES = {
  { key = "id", type = "string" },
  { key = "sourceId", type = "string" },
  { key = "destinationId", type = "string" },
  { key = "relationshipTypeId", type = "string" },
  { key = "created", type = "number" },
  { key = "modified", type = "number" },
  { key = "importedFromRid", type = "string", isOptional = true },
  { key = "status", type = "status", isOptional = true },
  { key = "authorId", type = "number", isOptional = true },
}

---@type SchemaFieldRule[]
local TEMPLATE_RULES = {
  { key = "name", type = "string" },
  { key = "content", type = "string" },
}

---@type SchemaFieldRule[]
local SCHEMA_FILE_RULES = {
  { key = "exportedAt", type = "string" },
  { key = "pluginVersion", type = "string" },
  { key = "vaultName", type = "string" },
  { key = "vaultId", type = "string" },
}

local SCHEMA_FILE_LISTS = {
  { key = "nodeTypes", rules = DISCOURSE_NODE_RULES },
  { key = "relationTypes", rules = DISCOURSE_RELATION_TYPE_RULES },
  { key = "discourseRelations", rules = DISCOURSE_RELATION_RULES },
  { key = "templates", rules = TEMPLATE_RULES },
}

local SCHEMA_FILE_KEYS = {
  "version",
  "exportedAt",
  "pluginVersion",
  "vaultName",
  "vaultId",
  "nodeTypes",
  "relationTypes",
  "discourseRelations",
  "templates",
}

local VALUE_CHECKS = {
  string = function(value)
    return type(value) == "string"
  end,
  number = function(value)
    return type(value) == "number"
  end,
  boolean = function(value)
    return type(value) == "boolean"
  end,
  status = function(value)
    return vim.list_contains(IMPORT_STATUSES, value)
  end,
  color = function()
    return true
  end,
}

local joinPath = function(path, key)
  if path == "" then
    return tostring(key)
  end
  return string.format("%s.%s", path, key)
end

local checkObject = function(value, rules, path, issues)
  if not json.isObject(value) then
    table.insert(issues, path)
    return
  end
  for _, rule in ipairs(rules) do
    local fieldValue = value[rule.key]
    local isAbsent = fieldValue == nil
    local isAllowedAbsence = isAbsent and rule.isOptional
    if not isAllowedAbsence and not VALUE_CHECKS[rule.type](fieldValue) then
      table.insert(issues, joinPath(path, rule.key))
    end
  end
end

local isList = function(value)
  return type(value) == "table"
    and not json.isObject(value)
    and vim.islist(value)
end

local checkList = function(value, rules, path, issues)
  if not isList(value) then
    table.insert(issues, path)
    return
  end
  for index, item in ipairs(value) do
    checkObject(item, rules, joinPath(path, index - 1), issues)
  end
end

local rebuildObject = function(value, knownKeys)
  local keys = vim.tbl_filter(function(key)
    return value[key] ~= nil
  end, knownKeys)
  for _, key in ipairs(json.keys(value)) do
    if not vim.list_contains(knownKeys, key) then
      table.insert(keys, key)
    end
  end
  local rebuilt = {}
  for _, key in ipairs(keys) do
    rebuilt[key] = value[key]
  end
  return json.object(rebuilt, keys)
end

local getRuleKeys = function(rules)
  return vim.tbl_map(function(rule)
    return rule.key
  end, rules)
end

local coerceColor = function(relationType)
  local color = relationType.color
  local coerced = json.copy(relationType)
  coerced.color = toTldrawColor(type(color) == "string" and color or nil)
  return coerced
end

local rebuildSchemaFile = function(value)
  local schemaFile = rebuildObject(value, SCHEMA_FILE_KEYS)
  for _, list in ipairs(SCHEMA_FILE_LISTS) do
    local ruleKeys = getRuleKeys(list.rules)
    schemaFile[list.key] = vim.tbl_map(function(item)
      local isRelationType = list.key == "relationTypes"
      return rebuildObject(
        isRelationType and coerceColor(item) or item,
        ruleKeys
      )
    end, value[list.key])
  end
  return schemaFile
end

local normalizeToKebabCase = function(value)
  local kebab =
    jsString.toLowerCase(jsString.trim(value)):gsub("[^a-z0-9]+", "-")
  kebab = kebab:gsub("^%-+", ""):gsub("%-+$", "")
  return (kebab:gsub("%-%-+", "-"))
end

---@param vaultName? string
---@return string
function M.getDgSchemaFileName(vaultName)
  local normalizedWorkspaceName = vaultName and normalizeToKebabCase(vaultName)
    or ""
  local safeWorkspaceName = normalizedWorkspaceName ~= ""
      and normalizedWorkspaceName
    or FALLBACK_WORKSPACE_NAME
  return string.format("dg-schema-%s.json", safeWorkspaceName)
end

---@param value unknown
---@return string[]
function M.findSchemaFileIssues(value)
  if not json.isObject(value) then
    return { "" }
  end

  local issues = {}
  if value.version ~= M.DG_SCHEMA_EXPORT_VERSION then
    table.insert(issues, "version")
  end
  checkObject(value, SCHEMA_FILE_RULES, "", issues)
  for _, list in ipairs(SCHEMA_FILE_LISTS) do
    checkList(value[list.key], list.rules, list.key, issues)
  end
  return issues
end

---@param value unknown
---@return DiscourseSchemaFile?
---@return DgError?
function M.parseDgSchemaFile(value)
  local issues = M.findSchemaFileIssues(value)
  if #issues > 0 then
    return nil,
      errors.new(
        "invalidArgument",
        string.format(
          "Schema file is incompatible with this version of the plugin. "
            .. "Invalid or missing fields: %s",
          table.concat(issues, ", ")
        ),
        issues
      )
  end
  return rebuildSchemaFile(value), nil
end

return M
