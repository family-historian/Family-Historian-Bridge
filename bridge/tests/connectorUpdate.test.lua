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
check(cu.compareVersions("2.9.0", "2.9.0-beta.1") == 1 and cu.compareVersions("2.9.0-beta.1", "2.9.0") == -1,
  'a release is newer than its own pre-release, so a beta is offered the final version')
check(cu.compareVersions("2.8.0", "2.9.0-beta.1") == -1, 'an older release is older than a newer pre-release')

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

-- installedConnection, connectionLabel
local function fakeFs(files, folders, listings)
  return {
    listFolder = function(path) return listings[path] end,
    folderExists = function(path) return folders[path] == true end,
    fileExists = function(path) return files[path] ~= nil end,
    readFile = function(path) return files[path] end,
  }
end
local LAD, AD = "C:\\U\\AppData\\Local", "C:\\U\\AppData\\Roaming"
local store = LAD .. "\\Claude-Data\\claude_pzs8sxrjxfjjc"
local manifestPath = store .. "\\Claude Extensions\\" .. cu.EXTENSION_ID .. "\\manifest.json"
local listing = { [LAD .. "\\Claude-Data"] = { store, LAD .. "\\Claude-Data\\other" } }
check(cu.installedConnection({ localAppData = LAD, appData = AD },
  fakeFs({ [manifestPath] = '{"version": "2.4.0"}' }, { [store .. "\\Claude Extensions"] = true }, listing)) == "2.4.0",
  'installedConnection reads the Store install\'s manifest version')
check(cu.installedConnection({ localAppData = LAD, appData = AD },
  fakeFs({}, { [store .. "\\Claude Extensions"] = true }, listing)) == false,
  'installedConnection: extensions folder without this extension is "not installed"')
check(cu.installedConnection({ localAppData = LAD, appData = AD }, fakeFs({}, {}, {})) == nil,
  'installedConnection: no Claude Desktop data at all is unknown')
local legacy = AD .. "\\Claude\\Claude Extensions"
check(cu.installedConnection({ localAppData = LAD, appData = AD },
  fakeFs({ [legacy .. "\\" .. cu.EXTENSION_ID .. "\\manifest.json"] = '{"version": "2.6.0"}' }, { [legacy] = true }, {})) == "2.6.0",
  'installedConnection also finds an older install under %APPDATA%\\Claude')
check(cu.installedConnection({ localAppData = LAD, appData = AD },
  fakeFs({ [manifestPath] = 'garbage' }, { [store .. "\\Claude Extensions"] = true }, listing)) == nil,
  'installedConnection: an unreadable manifest is unknown')
local function manifestAt(root) return root .. "\\Claude Extensions\\" .. cu.EXTENSION_ID .. "\\manifest.json" end
local stale = LAD .. "\\Claude-Data\\claude_pzs8sxrjxfjjc"
local msstore = LAD .. "\\Claude-Data\\anthropicpbc.claude_fnn82j28hfe8t"
local bothListing = { [LAD .. "\\Claude-Data"] = { msstore, stale, LAD .. "\\Claude-Data\\README.txt" } }
local storeEnv = { localAppData = LAD, appData = AD, packageFamily = "AnthropicPBC.Claude_fnn82j28hfe8t" }
local function bothFs(storeVersion, staleVersion, storeHasExtensions)
  local files = { [manifestAt(stale)] = '{"version": "' .. staleVersion .. '"}' }
  local folders = { [msstore] = true, [stale] = true, [stale .. "\\Claude Extensions"] = true }
  if storeVersion then files[manifestAt(msstore)] = '{"version": "' .. storeVersion .. '"}' end
  if storeHasExtensions ~= false then folders[msstore .. "\\Claude Extensions"] = true end
  return fakeFs(files, folders, bothListing)
end
check(cu.installedConnection(storeEnv, bothFs("2.8.0", "2.2.0")) == "2.8.0",
  'installedConnection reads the installed package\'s folder, not a stale one left by an uninstalled build')
check(cu.installedConnection(storeEnv, bothFs("2.6.0", "2.8.0")) == "2.6.0",
  'installedConnection: the installed package\'s folder wins even over a newer stale copy')
check(cu.installedConnection(storeEnv, bothFs(nil, "2.8.0")) == false,
  'installedConnection: installed package without the Bridge is "not installed", whatever a stale folder holds')
check(cu.installedConnection(storeEnv, bothFs(nil, "2.8.0", false)) == false,
  'installedConnection: installed package with no extensions folder yet is "not installed"')
check(cu.installedConnection({ localAppData = LAD, appData = AD }, bothFs("2.8.0", "2.2.0")) == "2.8.0",
  'installedConnection without a package: highest version across Claude-Data folders, Store-named included')
check(cu.installedConnection({ localAppData = LAD, appData = AD, packageFamily = "Claude_gone" }, bothFs("2.2.0", "2.8.0")) == "2.8.0",
  'installedConnection: package folder missing falls back to the highest version')

-- findClaudeAlias
local APPS = "C:\\U\\AppData\\Local\\Microsoft\\WindowsApps"
local function aliasFs(names, family)
  local files, entries = {}, { APPS .. "\\Microsoft.Other_8wekyb3d8bbwe", APPS .. "\\python.exe" }
  for _, name in ipairs(names) do files[APPS .. "\\" .. name] = "" end
  if family then
    entries[#entries + 1] = APPS .. "\\" .. family
    for _, name in ipairs(names) do files[APPS .. "\\" .. family .. "\\" .. name] = "" end
  end
  return fakeFs(files, {}, { [APPS] = entries })
end
local alias = cu.findClaudeAlias(LAD, aliasFs({ "claude-desktop.exe" }, "Claude_pzs8sxrjxfjjc"))
check(alias and alias.name == "claude-desktop.exe" and alias.packageFamily == "Claude_pzs8sxrjxfjjc", 'findClaudeAlias: direct download')
alias = cu.findClaudeAlias(LAD, aliasFs({ "claude-desktop-msstore.exe" }, "AnthropicPBC.Claude_fnn82j28hfe8t"))
check(alias and alias.name == "claude-desktop-msstore.exe" and alias.packageFamily == "AnthropicPBC.Claude_fnn82j28hfe8t",
  'findClaudeAlias: Microsoft Store build')
alias = cu.findClaudeAlias(LAD, aliasFs({ "claude-desktop.exe" }))
check(alias and alias.name == "claude-desktop.exe" and alias.packageFamily == nil, 'findClaudeAlias: alias without its package folder')
check(cu.findClaudeAlias(LAD, aliasFs({})) == nil, 'findClaudeAlias: no Claude Desktop')
check(cu.connectionLabel("2.4.0") == "Family Historian Bridge 2.4.0 installed", 'label for an installed version')
check(cu.connectionLabel(false) == "Family Historian Bridge not installed", 'label when not installed')
check(cu.connectionLabel(nil) == "", 'no label when unknown')

-- updatesRow
local function never() error("installed() must not be called") end
local row, found = cu.updatesRow("claude", false, never)
check(row.hint == cu.CLAUDE_MISSING and row.hintLink == cu.CLAUDE_LINK_TITLE and row.status == "" and row.installLink == "" and found == false,
  'updatesRow: Claude Desktop missing shows the hint and keeps found = false')
row, found = cu.updatesRow("claude", true, function() return false end)
check(row.installLink == cu.INSTALL_BRIDGE_LINK and row.status == "" and row.hint == "" and found == true,
  'updatesRow: extension not installed shows the install link')
row = cu.updatesRow("claude", true, function() return "2.4.0" end)
check(row.status == "Family Historian Bridge 2.4.0 installed" and row.installLink == "", 'updatesRow: installed shows the version')
row = cu.updatesRow("claude", true, function() return nil end)
check(row.status == "" and row.installLink == "" and row.hint == "", 'updatesRow: unknown shows nothing')
row, found = cu.updatesRow("claude", nil, never)
check(row.status == "" and row.hint == "" and found == nil, 'updatesRow: Claude check unknown (Wine) shows nothing')
row, found = cu.updatesRow("other", false, never)
check(row.hint == "" and row.installLink == "" and found == nil, 'updatesRow: other client shows nothing and drops the Claude check')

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
    aiClient = opts.aiClient,
    downloadsPath = function(name) return "D:\\Downloads\\" .. name end,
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
check(contains(log.question, "Install the Family Historian Bridge (version 2.7.0) in Claude Desktop?"), 'same version: asks to install the Family Historian Bridge')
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

-- installedBridge
deps, log = fakeDeps({ ownVersion = "2.7.0" })
deps.installedBridge = "2.7.0"
r = cu.run(deps)
check(r.ok and contains(r.message, "Everything is up to date") and log.question == nil and log.opened == nil,
  'both current: says up to date without asking, downloading or opening Claude')
check(log.files["W:\\fh-mcp-bridge-2.7.0.mcpb"] == nil and log.files["W:\\AI Connector.fh_lua.download"] == nil, 'both current: downloads nothing but the version check')

deps, log = fakeDeps({})
deps.installedBridge = "2.7.0"
r = cu.run(deps)
check(r.ok and r.bridgeReplaced and log.replaced and log.opened == nil, 'Bridge current, connector old: replaces only the plugin')
check(contains(log.question, "already version 2.7.0") and contains(r.message, "the AI Connector closes"), 'Bridge current: says so and closes')
check(log.files["W:\\fh-mcp-bridge-2.7.0.mcpb"] == nil and log.files["W:\\AI Connector.fh_lua.download"] == nil, 'Bridge current: the .mcpb is not downloaded')

deps, log = fakeDeps({ ownVersion = "2.7.0" })
deps.installedBridge = "2.4.0"
r = cu.run(deps)
check(r.ok and log.opened ~= nil, 'older Bridge installed: still opens the .mcpb')

deps, log = fakeDeps({ ownVersion = "2.7.0", aiClient = "other" })
deps.installedBridge = "2.7.0"
r = cu.run(deps)
check(r.mcpbPath ~= nil, 'other client ignores installedBridge')

-- aiClient "other"
deps, log = fakeDeps({ aiClient = "other", claudeDesktopFound = false })
r = cu.run(deps)
check(r.ok and r.bridgeReplaced, 'other client: ignores a missing Claude Desktop and updates the Bridge')
check(contains(log.question, "Downloads folder") and contains(log.question, "AI client"), 'other client: asks about saving to Downloads')
check(r.mcpbPath == "D:\\Downloads\\fh-mcp-bridge-2.7.0.mcpb" and log.files[r.mcpbPath] ~= nil, 'other client: saves the .mcpb in Downloads')
check(log.opened == nil, 'other client: never opens Claude Desktop')
check(log.replaced and log.replaced.dest == deps.pluginPath, 'other client: still replaces this plugin')
check(contains(r.message, r.mcpbPath) and contains(r.message, "Install it in your AI client") and contains(r.message, "the AI Connector closes"), 'other client: names the file, asks to install it, says the plugin closes')

deps, log = fakeDeps({ aiClient = "other", ownVersion = "2.7.0" })
r = cu.run(deps)
check(r.ok and not r.bridgeReplaced and log.replaced == nil, 'other client, same version: only downloads the .mcpb')
check(contains(log.question, "up to date") and not contains(r.message, "closes"), 'other client, same version: says up to date and stays open')

deps, log = fakeDeps({ aiClient = "other", mcpbBytes = "tampered" })
r = cu.run(deps)
check(not r.ok and log.files["D:\\Downloads\\fh-mcp-bridge-2.7.0.mcpb"] == nil, 'other client: a bad checksum leaves nothing in Downloads')

deps, log = fakeDeps({ failOpen = true })
r = cu.run(deps)
check(not r.ok and r.bridgeReplaced and r.openUrl == cu.CLAUDE_DOWNLOAD_URL, 'Claude Desktop missing: links its download')
check(contains(r.message, "The AI Connector was updated") and contains(r.message, "the AI Connector closes"), 'and says the Bridge was already updated and the plugin closes')

t.report()
