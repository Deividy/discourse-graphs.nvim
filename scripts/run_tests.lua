local uv = vim.uv

local DEFAULT_CASE_TIMEOUT_MS = 120000
local WATCH_INTERVAL_MS = 250
local NS_PER_MS = 1000000
local FAILURE_EXIT_CODE = 1
local TEST_LOCALE = "en_US.UTF-8"

vim.env.LC_ALL = TEST_LOCALE
os.setlocale("C", "time")

local caseTimeoutMs = tonumber(vim.env.DG_TEST_TIMEOUT_MS)
  or DEFAULT_CASE_TIMEOUT_MS
local deadlinePath = vim.fn.tempname() .. "-deadline"

local refuseToWait = function(name)
  return function(first, second)
    local options = type(second) == "table" and second or first
    local prompt = type(options) == "table" and options.prompt or first
    error(
      string.format(
        "%s would wait for input (%s): script the answer in the test",
        name,
        tostring(prompt)
      ),
      0
    )
  end
end

local writeDeadline = function(deadlineMs, name)
  local file = assert(io.open(deadlinePath, "w"))
  file:write(string.format("%d\n%s\n", deadlineMs, name))
  file:close()
end

local armWatchdog = function(name)
  writeDeadline(uv.hrtime() / NS_PER_MS + caseTimeoutMs, name)
end

local watchDeadline = function(path, intervalMs, timeoutMs, exitCode)
  local threadUv = vim.uv
  while true do
    threadUv.sleep(intervalMs)
    local file = io.open(path, "r")
    local deadlineMs = file and tonumber(file:read("*l")) or 0
    local name = file and file:read("*l") or ""
    if file then
      file:close()
    end
    if deadlineMs > 0 and threadUv.hrtime() / 1000000 > deadlineMs then
      io.stderr:write(
        string.format("\nTIMEOUT after %d ms in %s\n", timeoutMs, name)
      )
      os.exit(exitCode)
    end
  end
end

local guardCase = function(case)
  local name = table.concat(case.desc, " | ")
  local test = case.test
  case.test = function(...)
    armWatchdog(name)
    return test(...)
  end
end

local findFiles = function()
  local file = vim.env.DG_TEST_FILE
  if file and file ~= "" then
    return vim.split(file, "%s+", { trimempty = true })
  end
  return vim.fn.globpath("tests", "**/test_*.lua", true, true)
end

vim.ui.select = refuseToWait("vim.ui.select")
vim.ui.input = refuseToWait("vim.ui.input")
vim.ui.open = refuseToWait("vim.ui.open")
for _, name in ipairs({
  "input",
  "inputlist",
  "confirm",
  "getchar",
  "getcharstr",
}) do
  rawset(vim.fn, name, refuseToWait("vim.fn." .. name))
end

writeDeadline(0, "")
uv.new_thread(
  watchDeadline,
  deadlinePath,
  WATCH_INTERVAL_MS,
  caseTimeoutMs,
  FAILURE_EXIT_CODE
)

local isCollected, cases = pcall(MiniTest.collect, { find_files = findFiles })
if not isCollected then
  io.stderr:write(cases .. "\n")
  os.exit(FAILURE_EXIT_CODE)
end
for _, case in ipairs(cases) do
  guardCase(case)
end
MiniTest.execute(cases)
