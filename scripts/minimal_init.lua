local root = vim.fn.getcwd()
local miniTestPath = root .. "/deps/mini.test"

vim.opt.runtimepath:prepend(root)
vim.opt.swapfile = false
vim.opt.shadafile = "NONE"
vim.env.XDG_STATE_HOME = vim.fn.tempname() .. "-state"

vim.cmd("runtime plugin/discourse-graphs.lua")

if vim.uv.fs_stat(miniTestPath) then
  vim.opt.runtimepath:append(miniTestPath)
  require("mini.test").setup()
end
