local validateNodeType = require("discourse-graphs.utils.validateNodeType")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set()

local CLAIM = { id = "node_claim", name = "Claim", format = "CLM - {content}" }
local QUESTION =
  { id = "node_question", name = "Question", format = "QUE - {content}" }
local ALL_NODES = { CLAIM, QUESTION }

local validateFormat = function(format)
  return validateNodeType.validateNodeFormat({
    format = format,
    currentNode = CLAIM,
    allNodes = ALL_NODES,
  })
end

local validateName = function(name)
  return validateNodeType.validateNodeName({
    name = name,
    currentNode = CLAIM,
    allNodes = ALL_NODES,
  })
end

T["checkInvalidChars: a plain name is valid"] = function()
  eq(validateNodeType.checkInvalidChars("CLM - Swallows fly"), {
    isValid = true,
  })
end

T["checkInvalidChars: each forbidden character is named"] = function()
  for _, char in ipairs({ "#", "^", "[", "]", "|", "/", "\\" }) do
    eq(validateNodeType.checkInvalidChars("a" .. char .. "b"), {
      isValid = false,
      error = "Node contains invalid character: "
        .. char
        .. ". Characters #, ^, [, ], |, /, \\ cannot be used in filenames.",
    })
  end
end

T["checkInvalidChars: colons are not checked"] = function()
  eq(validateNodeType.checkInvalidChars("c:d").isValid, true)
end

T["validateNodeFormat: an empty format is refused"] = function()
  eq(validateFormat(""), {
    isValid = false,
    error = "Format cannot be empty",
  })
end

T["validateNodeFormat: double brackets are refused"] = function()
  local message = "Format should not contain double brackets [[ or ]]"
  eq(validateFormat("[[CLM]] - {content}").error, message)
  eq(validateFormat("CLM]] - {content}").error, message)
end

T["validateNodeFormat: the content placeholder is required"] = function()
  eq(
    validateFormat("CLM - {Content}").error,
    'Format must include the placeholder "{content}"'
  )
end

T["validateNodeFormat: other placeholders are listed once each"] = function()
  eq(
    validateFormat("{content} - {Source}").error,
    "Format contains unsupported placeholder: {Source}. "
      .. "Only {content} is supported."
  )
  eq(
    validateFormat("{content} {Source} {year} {Source}").error,
    "Format contains unsupported placeholders: {Source}, {year}. "
      .. "Only {content} is supported."
  )
end

T["validateNodeFormat: invalid file name characters are refused"] = function()
  eq(
    validateFormat("CLM | {content}").error,
    "Node contains invalid character: |. "
      .. "Characters #, ^, [, ], |, /, \\ cannot be used in filenames."
  )
end

T["validateNodeFormat: another node type's format is refused"] = function()
  eq(
    validateFormat("QUE - {content}").error,
    "Format must be unique across all node types"
  )
end

T["validateNodeFormat: a node type keeps its own format"] = function()
  eq(validateFormat("CLM - {content}"), { isValid = true })
end

T["normalizeImportedNodeFormat: a valid format is untouched"] = function()
  eq(
    validateNodeType.normalizeImportedNodeFormat("CLM  -  {content}"),
    "CLM  -  {content}"
  )
end

T["normalizeImportedNodeFormat: invalid characters are removed"] = function()
  eq(
    validateNodeType.normalizeImportedNodeFormat(" [[CLM]] | {content} "),
    "CLM {content}"
  )
end

T["validateNodeName: a blank name is refused"] = function()
  eq(validateName(""), { isValid = false, error = "Name is required" })
  eq(validateName("   ").error, "Name is required")
end

T["validateNodeName: a no-break space alone is blank"] = function()
  eq(
    validateNodeType.validateNodeName({
      name = "\194\160",
      currentNode = {},
      allNodes = {},
    }),
    { isValid = false, error = "Name is required" }
  )
end

T["validateNodeName: a name used by another node type is refused"] = function()
  eq(validateName("Question"), {
    isValid = false,
    error = "Name must be unique",
  })
end

T["validateNodeName: a node type keeps its own name"] = function()
  eq(validateName("Claim"), { isValid = true })
end

return T
