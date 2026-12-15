-- Standalone tests for connectorUpdate.lua. Run with: lua bridge/tests/connectorUpdate.test.lua
-- The flow runs against fakes; replaceFile and the hashes use real temporary files.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua;' .. arg[0]:match("(.*[/\\])") .. '?.lua'
local cu = require('connectorUpdate')
local sha256 = require('sha256')
local t = require('testHelpers').new()
local check, contains = t.check, t.contains

-- compareVersions
check(cu.compareVersions("2.4.0", "2.4.0") == 0, 'equal versions')
check(cu.compareVersions("2.10.0", "2.9.9") == 1, 'numeric, not string, comparison')
check(cu.compareVersions("2.4.0", "2.4.1") == -1, 'patch older')
check(cu.compareVersions("2.4", "2.4.0") == nil, 'unparseable gives nil')

-- parseLatest
local BRIDGE_BYTES, MCPB_BYTES = "-- new bridge\n", "PK fake mcpb bytes"
local function body(overrides)
  local v = overrides and overrides.version or "2.7.0"
  local bridgeSha = overrides and overrides.bridgeSha or sha256.hex(BRIDGE_BYTES)
  local versionJson = v == "null" and "null" or ('"' .. v .. '"')
  return '{"version": ' .. versionJson .. ', "page": "' .. cu.PAGE_URL .. '", "downloads": {' ..
    '"mcpb": {"version": "' .. v .. '", "filename": "fh-mcp-bridge.mcpb", "url": "https://www.family-historian.co.uk/download/mcpb/?tmstv=1", "sha256": "' .. sha256.hex(MCPB_BYTES):upper() .. '"},' ..
    '"bridge": {"version": "' .. v .. '", "filename": "AI Connector.fh_lua", "url": "https://www.family-historian.co.uk/download/bridge/?tmstv=1", "sha256": "' .. bridgeSha .. '"}}}'
end

local latest = cu.parseLatest(body())
check(latest and latest.version == "2.7.0", 'parses the version')
check(latest and latest.mcpb.url:find("download/mcpb", 1, true) ~= nil, 'parses the mcpb url')
check(latest and latest.mcpb.sha256 == sha256.hex(MCPB_BYTES), 'lowercases the sha256')
check(cu.parseLatest(body({ version = "null" })) == nil, 'version null (downloads disagree) is rejected')
check(cu.parseLatest('{"version":"2.7.0"}') == nil, 'missing downloads are rejected')
check(cu.parseLatest(body({ bridgeSha = "abc" })) == nil, 'a malformed sha256 is rejected')
check(cu.parseLatest(body():gsub("https://www", "http://www")) == nil, 'a non-https url is rejected')
check(cu.parseLatest(body():gsub('"bridge": {"version": "2.7.0"', '"bridge": {"version": "2.6.0"')) == nil, 'a download for another version is rejected')
check(select(2, cu.parseLatest("<html>")):find("unreadable", 1, true) ~= nil, 'non-JSON is reported as unreadable')

-- ownPluginPath, curlCommand
check(cu.ownPluginPath("C:\\ProgramData\\Calico Pie\\Family Historian 8", "test")
  == "C:\\ProgramData\\Calico Pie\\Family Historian 8\\Plugins\\test.fh_lua", 'own plugin path')
check(cu.curlCommand("https://x/y?a=1&b=2", "C:\\d\\f.mcpb") == 'curl.exe -sSL --fail --max-time 300 -o "C:\\d\\f.mcpb" "https://x/y?a=1&b=2"', 'curl command quotes both')
check(cu.curlCommand("https://x/%20y", "C:\\f") == nil, 'a % is refused (cmd.exe expands it inside quotes)')
check(cu.curlCommand("https://x/y", 'C:\\"f') == nil, 'a quote is refused')

-- wrap
check(cu.wrap("aaa bbb ccc", 7) == "aaa bbb\nccc", 'wraps at the width')
check(cu.wrap("one two\n\nthree", 60) == "one two\n\nthree", 'keeps line breaks and blank lines')
check(cu.wrap("see https://example.com/a/very/long/path now", 10) == "see\nhttps://example.com/a/very/long/path\nnow", 'never splits a long word')

-- replaceFile
local function writeFile(path, data) local f = assert(io.open(path, "wb")); f:write(data); f:close() end
local function readFile(path) local f = io.open(path, "rb"); if not f then return nil end local d = f:read("a"); f:close(); return d end
local dest, src = os.tmpname(), os.tmpname()
writeFile(dest, "old"); writeFile(src, "new bytes")
check(cu.replaceFile(src, dest) == true, 'replaceFile succeeds')
check(readFile(dest) == "new bytes", 'replaceFile writes the new bytes')
check(readFile(dest .. ".bak") == nil and readFile(dest .. ".new") == nil, 'replaceFile leaves no .bak or .new')
os.remove(src)
local ok, reason = cu.replaceFile(src, dest)
check(ok == nil and contains(reason, "can't read"), 'replaceFile reports an unreadable source')
check(readFile(dest) == "new bytes", 'and leaves dest unchanged')
os.remove(dest)

-- run()
local function fakeDeps(opts)
  opts = opts or {}
  local log = { downloads = {}, statuses = {}, removed = {}, files = {} }
  local deps = {
    ownVersion = opts.ownVersion or "2.6.0",
    pluginPath = "C:\\Plugins\\AI Connector.fh_lua",
    isWine = opts.isWine,
    claudeDesktopFound = opts.claudeDesktopFound,
    workPath = function(name) return "W:\\" .. name end,
    download = function(url, path)
      log.downloads[#log.downloads + 1] = url
      if opts.failDownload and url:find(opts.failDownload, 1, true) then return nil, "curl exit code 22" end
      if url == cu.VERSION_CHECK_URL then log.files[path] = opts.checkBody or body()
      elseif url:find("mcpb", 1, true) then log.files[path] = opts.mcpbBytes or MCPB_BYTES
      else log.files[path] = BRIDGE_BYTES end
      return true
    end,
    readFile = function(path) return log.files[path] end,
    hashFile = function(path) return log.files[path] and sha256.hex(log.files[path]) end,
    replaceFile = function(src, dest)
      if opts.failReplace then return nil, "Permission denied" end
      log.replaced = { src = src, dest = dest }
      return true
    end,
    removeFile = function(path) log.removed[path] = true; log.files[path] = nil end,
    confirm = function(q) log.question = q; return not opts.decline end,
    openMcpb = function(path)
      log.opened = path
      if opts.failOpen then return nil, "error 2" end
      return true
    end,
    status = function(s) log.statuses[#log.statuses + 1] = s end,
  }
  return deps, log
end

check(cu.claudeAliasPath("C:\\Users\\u\\AppData\\Local") == "C:\\Users\\u\\AppData\\Local\\Microsoft\\WindowsApps\\claude-desktop.exe", 'Claude Desktop alias path')

local deps, log
local r = cu.run((fakeDeps({ isWine = true })))
check(r.ok == false and r.openUrl == cu.PAGE_URL and contains(r.message, "Windows"), 'Wine: opens the page')

local deps
deps, log = fakeDeps({ claudeDesktopFound = false })
r = cu.run(deps)
check(not r.ok and r.openUrl == cu.CLAUDE_DOWNLOAD_URL and #log.downloads == 0, 'Claude Desktop missing: stops before downloading and links its download')
r = cu.run((fakeDeps({ claudeDesktopFound = true })))
check(r.ok, 'Claude Desktop found: carries on')

deps, log = fakeDeps()
r = cu.run(deps)
check(r.ok and r.bridgeReplaced, 'newer published version: replaces the Bridge')
check(contains(log.question, "Update to AI Connector 2.7.0"), 'asks before updating')
check(log.replaced and log.replaced.dest == deps.pluginPath and log.replaced.src == "W:\\AI Connector.fh_lua.download", 'replaces this plugin file')
check(log.opened == "W:\\fh-mcp-bridge-2.7.0.mcpb", 'opens the downloaded .mcpb')
check(log.files["W:\\fh-mcp-bridge-2.7.0.mcpb"] ~= nil, 'keeps the .mcpb for Claude Desktop to read')
check(log.removed["W:\\AI Connector.fh_lua.download"] and log.removed["W:\\latest.json"], 'removes the Bridge download and the version check')
check(contains(r.message, "click Install or Update") and contains(r.message, "the AI Connector closes"), 'tells the user what to do next, and that the plugin closes')

deps, log = fakeDeps({ ownVersion = "2.7.0" })
r = cu.run(deps)
check(r.ok and not r.bridgeReplaced and log.replaced == nil, 'same version: installs the .mcpb only')
check(#log.downloads == 2, 'same version: downloads only the check and the .mcpb')
check(contains(log.question, "up to date"), 'same version: says the AI Connector is up to date')
check(contains(r.message, "already installed") and not contains(r.message, "closes"), 'same version: explains an installed connection just shows its page, and stays open')

deps, log = fakeDeps({ ownVersion = "2.8.0" })
r = cu.run(deps)
check(not r.ok and r.openUrl == nil and contains(r.message, "newer than the published"), 'never downgrades')
check(log.question == nil, 'does not ask when there is nothing to install')

deps, log = fakeDeps({ decline = true })
r = cu.run(deps)
check(not r.ok and r.message == nil and #log.downloads == 1, 'declining stops before downloading')

deps, log = fakeDeps({ failDownload = "wp-json" })
r = cu.run(deps)
check(not r.ok and r.openUrl == cu.PAGE_URL and contains(r.message, "Couldn't check"), 'version check failure opens the page')

deps, log = fakeDeps({ checkBody = body({ version = "null" }) })
r = cu.run(deps)
check(not r.ok and contains(r.message, "no version is published"), 'unpublished version is reported')

deps, log = fakeDeps({ failDownload = "download/bridge" })
r = cu.run(deps)
check(not r.ok and contains(r.message, "Downloading the AI Connector failed") and log.replaced == nil and log.opened == nil, 'Bridge download failure installs nothing')
check(log.removed["W:\\fh-mcp-bridge-2.7.0.mcpb"], 'and cleans up the .mcpb download')

deps, log = fakeDeps({ mcpbBytes = "tampered" })
r = cu.run(deps)
check(not r.ok and contains(r.message, "checksum") and log.replaced == nil and log.opened == nil, 'checksum mismatch installs nothing')

deps, log = fakeDeps({ failReplace = true })
r = cu.run(deps)
check(not r.ok and contains(r.message, "Permission denied") and log.opened == nil, 'replace failure does not open the .mcpb')

deps, log = fakeDeps({ failOpen = true })
r = cu.run(deps)
check(not r.ok and r.bridgeReplaced and r.openUrl == cu.CLAUDE_DOWNLOAD_URL, 'Claude Desktop missing: links its download')
check(contains(r.message, "The AI Connector was updated") and contains(r.message, "the AI Connector closes"), 'and says the Bridge was already updated and the plugin closes')

t.report()
