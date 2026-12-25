---@class DiscourseNode
---@field id string
---@field name string
---@field format string
---@field template? string
---@field description? string
---@field shortcut? string
---@field color? string
---@field tag? string
---@field keyImage? boolean
---@field folderPath? string
---@field created integer
---@field modified integer
---@field importedFromRid? string
---@field authorId? integer

---@alias ImportStatus "provisional" | "accepted"

---@class DiscourseRelationType
---@field id string
---@field label string
---@field complement string
---@field color string
---@field created integer
---@field modified integer
---@field importedFromRid? string
---@field status? ImportStatus
---@field authorId? integer

---@class DiscourseRelation
---@field id string
---@field sourceId string
---@field destinationId string
---@field relationshipTypeId string
---@field created integer
---@field modified integer
---@field importedFromRid? string
---@field status? ImportStatus
---@field authorId? integer

---@class RelationInstance
---@field id string
---@field type string
---@field source string
---@field destination string
---@field created integer
---@field lastModified? integer
---@field publishedToGroupId? string[]
---@field importedFromRid? string
---@field tentative? boolean
---@field authorId? integer

---@class Settings
---@field nodeTypes DiscourseNode[]
---@field discourseRelations DiscourseRelation[]
---@field relationTypes DiscourseRelationType[]
---@field showIdsInFrontmatter boolean
---@field nodesFolderPath string
---@field canvasFolderPath string
---@field nodeTagHotkey string
---@field nodeSearchTrigger string
---@field showHelpMenuStatusBarIcon boolean
---@field showDiscourseContextOverlay boolean
---@field alwaysUpdateLinks? boolean
---@field spaceLocalId? string
---@field accountLocalId? string
---@field syncModeEnabled? boolean
---@field spaceNames? table<string, string>
---@field username? string
---@field userNames? table<string, string>

---@class BulkImportCandidate
---@field file TFile
---@field matchedNodeType DiscourseNode
---@field alternativePattern string
---@field extractedContent string
---@field selected boolean

---@class BulkImportPattern
---@field nodeTypeId string
---@field alternativePattern string
---@field enabled boolean

---@class ImportableNode
---@field nodeInstanceId string
---@field title string
---@field spaceId integer
---@field spaceName string
---@field groupId string
---@field createdAt? integer
---@field modifiedAt? integer
---@field authorId? string

---@class GroupWithNodes
---@field groupId string
---@field nodes ImportableNode[]
---@field authorIds table<string, boolean>
---@field spacePlatform string

---@class ImportFolderMetadata
---@field spaceUri string
---@field spaceName string
---@field userName? string

---@class DiscourseSchemaTemplate
---@field name string
---@field content string

---@class DiscourseSchemaFile
---@field version integer
---@field exportedAt string
---@field pluginVersion string
---@field vaultName string
---@field vaultId string
---@field nodeTypes DiscourseNode[]
---@field relationTypes DiscourseRelationType[]
---@field discourseRelations DiscourseRelation[]
---@field templates DiscourseSchemaTemplate[]

---@class SchemaSelection
---@field nodeTypeIds string[]
---@field relationTypeIds string[]
---@field discourseRelationIds string[]
---@field templateNames string[]

local M = {}

M.VIEW_TYPE_DISCOURSE_CONTEXT = "discourse-context-view"

M.DISCOURSE_RELATION_TYPE_KEYS = {
  "id",
  "label",
  "complement",
  "color",
  "created",
  "modified",
  "importedFromRid",
  "status",
  "authorId",
}

M.DISCOURSE_RELATION_KEYS = {
  "id",
  "sourceId",
  "destinationId",
  "relationshipTypeId",
  "created",
  "modified",
  "importedFromRid",
  "status",
  "authorId",
}

M.RELATION_INSTANCE_KEYS = {
  "id",
  "type",
  "source",
  "destination",
  "created",
  "lastModified",
  "authorId",
  "importedFromRid",
  "publishedToGroupId",
  "tentative",
}

M.RELATIONS_FILE_KEYS = { "version", "lastModified", "relations" }

return M
