local date = require("discourse-graphs.utils.date")
local generateUid = require("discourse-graphs.utils.generateUid").generateUid
local json = require("discourse-graphs.utils.json")
local types = require("discourse-graphs.types")

local M = {}

local DEFAULT_NODE_TYPE_KEYS =
  { "id", "name", "format", "color", "tag", "created", "modified" }

local now = date.now()

local makeNodeType = function(fields)
  fields.id = generateUid("node")
  fields.created = now
  fields.modified = now
  return json.object(fields, DEFAULT_NODE_TYPE_KEYS)
end

local makeRelationType = function(fields)
  fields.id = generateUid("relation")
  fields.created = now
  fields.modified = now
  return json.object(fields, types.DISCOURSE_RELATION_TYPE_KEYS)
end

local makeDiscourseRelation = function(source, relationType, destination)
  return json.object({
    id = generateUid("rel3"),
    sourceId = source.id,
    destinationId = destination.id,
    relationshipTypeId = relationType.id,
    created = now,
    modified = now,
  }, types.DISCOURSE_RELATION_KEYS)
end

M.SPACE_PASSWORD_KEY_PREFIX = "space-password-"
M.PLUGIN_VERSION = "0.2.2"
M.FORMAT_VERSION = "1.5.2"

---@type table<string, DiscourseNode>
M.DEFAULT_NODE_TYPES = {
  question = makeNodeType({
    name = "Question",
    format = "QUE - {content}",
    color = "#99890e",
  }),
  claim = makeNodeType({
    name = "Claim",
    format = "CLM - {content}",
    color = "#7DA13E",
    tag = "clm-candidate",
  }),
  evidence = makeNodeType({
    name = "Evidence",
    format = "EVD - {content}",
    color = "#DB134A",
    tag = "evd-candidate",
  }),
  source = makeNodeType({
    name = "Source",
    format = "@{content}",
    color = "#9E9E9E",
    tag = "src-candidate",
  }),
}

---@type table<string, DiscourseRelationType>
M.DEFAULT_RELATION_TYPES = {
  supports = makeRelationType({
    label = "supports",
    complement = "is supported by",
    color = "green",
  }),
  opposes = makeRelationType({
    label = "opposes",
    complement = "is opposed by",
    color = "red",
  }),
  informs = makeRelationType({
    label = "informs",
    complement = "is informed by",
    color = "grey",
  }),
  derivedFrom = makeRelationType({
    label = "derived from",
    complement = "has derivation",
    color = "blue",
  }),
}

M.SHARED_SETTINGS_KEYS = {
  "nodeTypes",
  "relationTypes",
  "discourseRelations",
  "nodesFolderPath",
  "canvasFolderPath",
}

M.LOCAL_SETTINGS_KEYS = {
  "showIdsInFrontmatter",
  "nodeTagHotkey",
  "nodeSearchTrigger",
  "showHelpMenuStatusBarIcon",
  "showDiscourseContextOverlay",
  "alwaysUpdateLinks",
  "syncModeEnabled",
  "username",
  "spaceLocalId",
  "accountLocalId",
  "spaceNames",
  "userNames",
}
M.PASSWORD_SETTING_KEY = "spacePassword"

---@type Settings
M.DEFAULT_SETTINGS = json.object({
  nodeTypes = {
    M.DEFAULT_NODE_TYPES.question,
    M.DEFAULT_NODE_TYPES.claim,
    M.DEFAULT_NODE_TYPES.evidence,
    M.DEFAULT_NODE_TYPES.source,
  },
  relationTypes = {
    M.DEFAULT_RELATION_TYPES.supports,
    M.DEFAULT_RELATION_TYPES.opposes,
    M.DEFAULT_RELATION_TYPES.informs,
    M.DEFAULT_RELATION_TYPES.derivedFrom,
  },
  discourseRelations = {
    makeDiscourseRelation(
      M.DEFAULT_NODE_TYPES.evidence,
      M.DEFAULT_RELATION_TYPES.informs,
      M.DEFAULT_NODE_TYPES.question
    ),
    makeDiscourseRelation(
      M.DEFAULT_NODE_TYPES.evidence,
      M.DEFAULT_RELATION_TYPES.supports,
      M.DEFAULT_NODE_TYPES.claim
    ),
    makeDiscourseRelation(
      M.DEFAULT_NODE_TYPES.evidence,
      M.DEFAULT_RELATION_TYPES.opposes,
      M.DEFAULT_NODE_TYPES.claim
    ),
    makeDiscourseRelation(
      M.DEFAULT_NODE_TYPES.evidence,
      M.DEFAULT_RELATION_TYPES.derivedFrom,
      M.DEFAULT_NODE_TYPES.source
    ),
  },
  showIdsInFrontmatter = false,
  nodesFolderPath = "",
  canvasFolderPath = "",
  nodeTagHotkey = "\\",
  nodeSearchTrigger = "@",
  showHelpMenuStatusBarIcon = false,
  showDiscourseContextOverlay = true,
  syncModeEnabled = false,
  spaceNames = json.object({}),
})

M.DOCS_URL = "https://github.com/Deividy/discourse-graphs.nvim#readme"
M.COMMUNITY_URL =
  "https://join.slack.com/t/discoursegraphs/shared_invite/zt-37xklatti-cpEjgPQC0YyKYQWPNgAkEg"

M.FRONTMATTER_KEY = "tldr-dg"
M.TLDATA_DELIMITER_START =
  "!!!_START_OF_TLDRAW_DG_DATA__DO_NOT_CHANGE_THIS_PHRASE_!!!"
M.TLDATA_DELIMITER_END =
  "!!!_END_OF_TLDRAW_DG_DATA__DO_NOT_CHANGE_THIS_PHRASE_!!!"

M.VIEW_TYPE_MARKDOWN = "markdown"
M.VIEW_TYPE_TLDRAW_DG_PREVIEW = "tldraw-dg-preview"

M.TLDRAW_VERSION = "3.14.2"
M.DEFAULT_SAVE_DELAY = 500
M.CANVAS_FILE_SYNC_DEBOUNCE_MS = 150

M.SOURCE_SLOT = "sourceDocument"

return M
