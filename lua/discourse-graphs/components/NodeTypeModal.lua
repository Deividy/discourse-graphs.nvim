local picker = require("discourse-graphs.components.picker")

local M = {}

---@param plugin DiscourseGraphPlugin
---@param onSelect fun(nodeType: DiscourseNode)
function M.open(plugin, onSelect)
  picker.select(plugin.settings.nodeTypes, {
    formatItem = function(nodeType)
      return nodeType.name
    end,
  }, function(nodeType)
    if nodeType then
      onSelect(nodeType)
    end
  end)
end

return M
