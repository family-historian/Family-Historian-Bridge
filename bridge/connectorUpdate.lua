-- The AI Connector's "Check for updates..." button: fetch the site's
-- version check, download the published Bridge (.fh_lua) and Claude Desktop extension
-- (.mcpb), verify both against the published sha256, replace this plugin's own file, then
-- hand the .mcpb to Claude Desktop, which shows its own install dialog.
--
-- run(deps) holds the whole flow with every side effect injected, so it is testable
-- standalone; bridgeSession.lua supplies the real FH/Windows deps.
--
-- Gotchas:
--   * Claude's MSIX package registers no .mcpb file type, so fhShellExecute(file) fails
--     with error 5. Opening via its execution alias (findClaudeAlias) works.
--   * Download is curl.exe (ships with Windows 10/11) via os.execute: WinHTTP over luacom
--     can't pass the response bytes through, and FH's Lua has no HTTPS. The site's links
--     are Download Monitor redirects, hence -L.
--   * cmd.exe expands %VAR% even inside quotes, so curlCommand refuses % and ".

local sha256 = require("sha256")
local jsonDecode = require("jsonDecode")

local M = {}

M.VERSION_CHECK_URL = "https://www.family-historian.co.uk/wp-json/fh-ai-connector/v1/latest"
M.PAGE_URL = "https://www.family-historian.co.uk/ai-connector"
M.CLAUDE_DOWNLOAD_URL = "https://claude.ai/download"

local SHA256_PATTERN = "^" .. string.rep("%x", 64) .. "$"

local function parseVersion(v)
  local a, b, c = tostring(v):match("^(%d+)%.(%d+)%.(%d+)$")
  if not a then return nil end
  return { tonumber(a), tonumber(b), tonumber(c) }
end

-- "x.y.z" or "x.y.z-pre" (a beta's own version) as { x, y, z, preRelease = true|nil }.
local function parseOwnVersion(v)
  local core, pre = tostring(v):match("^(%d+%.%d+%.%d+)(%-?[%w.-]*)$")
  local parsed = core and (pre == "" or pre:sub(1, 1) == "-") and parseVersion(core)
  if not parsed then return nil end
  parsed.preRelease = pre ~= "" or nil
  return parsed
end

-- -1, 0 or 1 as a is older than, equal to or newer than b ("x.y.z", either may be a
-- pre-release "x.y.z-beta.1"); nil if either doesn't parse. A release is newer than its own
-- pre-releases, which aren't ordered among themselves.
function M.compareVersions(a, b)
  local pa, pb = parseOwnVersion(a), parseOwnVersion(b)
  if not pa or not pb then return nil end
  for i = 1, 3 do
    if pa[i] ~= pb[i] then return pa[i] < pb[i] and -1 or 1 end
  end
  if pa.preRelease == pb.preRelease then return 0 end
  return pa.preRelease and -1 or 1
end

local function validDownload(d, version)
  if type(d) ~= "table" or type(d.url) ~= "string" or type(d.sha256) ~= "string" then return nil end
  if not d.url:match('^https://[^%s"%%]+$') or not d.sha256:match(SHA256_PATTERN) then return nil end
  if d.version ~= nil and d.version ~= version then return nil end
  return { url = d.url, sha256 = d.sha256:lower() }
end

-- The version check's body as { version, bridge = {url, sha256}, mcpb = {url, sha256} },
-- or nil and a reason. The site reports version null while its two downloads disagree.
function M.parseLatest(text)
  local body, reason = jsonDecode.decode(text)
  if type(body) ~= "table" then return nil, "unreadable response (" .. tostring(reason or "not an object") .. ")" end
  if not parseVersion(body.version) then return nil, "no version is published right now" end
  local downloads = type(body.downloads) == "table" and body.downloads or {}
  local bridge = validDownload(downloads.bridge, body.version)
  local mcpb = validDownload(downloads.mcpb, body.version)
  if not bridge or not mcpb then return nil, "the published downloads are incomplete" end
  return { version = body.version, bridge = bridge, mcpb = mcpb }
end

-- Full path of the running plugin's own file. CI_PLUGIN_NAME is the file name without
-- .fh_lua.
function M.ownPluginPath(appDataFolder, pluginName)
  return appDataFolder .. "\\Plugins\\" .. pluginName .. ".fh_lua"
end

-- Claude Desktop's execution aliases, in preference order: the direct download's, then the
-- Microsoft Store build's.
M.CLAUDE_ALIASES = { "claude-desktop.exe", "claude-desktop-msstore.exe" }

-- Finds Claude Desktop's execution alias, the one openMcpb runs. Returns { name, packageFamily }
-- or nil when none is installed. packageFamily is the WindowsApps subfolder holding the same
-- alias (e.g. "AnthropicPBC.Claude_fnn82j28hfe8t"), nil if none does. Aliases are zero-byte
-- reparse points: only fhFileUtils.fileExists (or lfs) sees them, io.open can't open them.
--   fs: { listFolder(path) -> {paths} | nil, fileExists(path) }
function M.findClaudeAlias(localAppData, fs)
  local apps = localAppData .. "\\Microsoft\\WindowsApps"
  for _, name in ipairs(M.CLAUDE_ALIASES) do
    if fs.fileExists(apps .. "\\" .. name) then
      for _, path in ipairs(fs.listFolder(apps) or {}) do
        if fs.fileExists(path .. "\\" .. name) then
          return { name = name, packageFamily = path:match("[^\\/]+$") }
        end
      end
      return { name = name }
    end
  end
  return nil
end

M.CLAUDE_MISSING = "Claude Desktop not found."
M.CLAUDE_LINK_TITLE = "Get Claude Desktop"

-- Claude Desktop's id for this extension: "local.mcpb.<author>.<manifest name>".
M.EXTENSION_ID = "local.mcpb.calico-pie-limited.fh-mcp-bridge"

-- The installed Claude Desktop extension's version, read from Claude Desktop's own files:
-- <data>\Claude Extensions\<EXTENSION_ID>\manifest.json. <data> is the installed package's own
-- %LOCALAPPDATA%\Claude-Data\<packageFamily, lowercased> when that exists, since an uninstalled
-- build's data folder stays behind with a stale copy. Otherwise every Claude-Data folder whose
-- name contains "claude_" plus %APPDATA%\Claude (older installs), highest version winning.
-- Undocumented layout, so only a hint. Returns the version string; false when Claude
-- Desktop's extensions folder exists without this extension; nil when unknown.
--   env: { localAppData, appData, packageFamily }   (any may be nil; packageFamily from findClaudeAlias)
--   fs:  { listFolder(path) -> {paths} | nil, folderExists(path), fileExists(path), readFile(path) }
function M.installedConnection(env, fs)
  -- version | false (extensions folder, no Bridge) | nil (unreadable manifest); then whether
  -- root has an extensions folder at all.
  local function manifestIn(root)
    local extensions = root .. "\\Claude Extensions"
    if not fs.folderExists(extensions) then return nil, false end
    local manifest = extensions .. "\\" .. M.EXTENSION_ID .. "\\manifest.json"
    if not fs.fileExists(manifest) then return false, true end
    local body = jsonDecode.decode(fs.readFile(manifest) or "")
    return type(body) == "table" and type(body.version) == "string" and body.version or nil, true
  end

  local dataFolder = env.localAppData and env.localAppData .. "\\Claude-Data"
  if dataFolder and env.packageFamily then
    local own = dataFolder .. "\\" .. env.packageFamily:lower()
    if fs.folderExists(own) then
      -- No extensions folder yet: this Claude Desktop has never had one installed.
      local version, hasFolder = manifestIn(own)
      if not hasFolder then return false end
      return version
    end
  end

  local roots = {}
  for _, path in ipairs(dataFolder and fs.listFolder(dataFolder) or {}) do
    if path:match("[\\/][^\\/]*claude_[^\\/]+$") then roots[#roots + 1] = path end
  end
  if env.appData then roots[#roots + 1] = env.appData .. "\\Claude" end

  local best, sawExtensionsFolder, sawUnreadable = nil, false, false
  for _, root in ipairs(roots) do
    local version, hasFolder = manifestIn(root)
    sawExtensionsFolder = sawExtensionsFolder or hasFolder
    if version == nil and hasFolder then sawUnreadable = true end
    if type(version) == "string" and (not best or (M.compareVersions(version, best) or 0) > 0) then
      best = version
    end
  end
  if best then return best end
  if sawUnreadable then return nil end
  if sawExtensionsFolder then return false end
  return nil
end

-- Shown instead of connectionLabel(false), as a link that runs Check for updates...
M.INSTALL_BRIDGE_LINK = "Family Historian Bridge not installed: click to install"

-- The Updates frame's line for installedConnection's result, or "" when unknown.
function M.connectionLabel(installed)
  if installed == false then return "Family Historian Bridge not installed" end
  if type(installed) == "string" then return "Family Historian Bridge " .. installed .. " installed" end
  return ""
end

-- What the Updates frame's second row shows. claudeFound is claudeDesktopFound()'s
-- true/false/nil; installed() is only called when Claude Desktop is there, and returns
-- installedConnection()'s version/false/nil. Returns { hint, hintLink, status, installLink }
-- titles ("" hides one) and found (the Claude Desktop check to hand to run(): nil for
-- another AI client).
function M.updatesRow(aiClient, claudeFound, installed)
  local row = { hint = "", hintLink = "", status = "", installLink = "" }
  if aiClient == "other" then return row, nil end
  if claudeFound == false then
    row.hint, row.hintLink = M.CLAUDE_MISSING, M.CLAUDE_LINK_TITLE
  elseif claudeFound == true then
    local version = installed()
    if version == false then
      row.installLink = M.INSTALL_BRIDGE_LINK
    else
      row.status = M.connectionLabel(version)
    end
  end
  return row, claudeFound
end

-- The curl.exe command line that downloads url to outPath, or nil and a reason.
function M.curlCommand(url, outPath)
  for _, s in ipairs({ url, outPath }) do
    if s:find('["%%]') then return nil, "the path or address contains \" or %" end
  end
  return 'curl.exe -sSL --fail --max-time 300 -o "' .. outPath .. '" "' .. url .. '"'
end

-- Replaces dest with src's bytes: writes dest.new, swaps the old file to dest.bak, renames
-- dest.new into place, then drops dest.bak. Puts the old file back if the swap fails.
-- Returns true, or nil and a reason with dest unchanged.
function M.replaceFile(src, dest)
  local input, err = io.open(src, "rb")
  if not input then return nil, "can't read the download: " .. tostring(err) end
  local data = input:read("a")
  input:close()

  local newPath, bakPath = dest .. ".new", dest .. ".bak"
  local output
  output, err = io.open(newPath, "wb")
  if not output then return nil, tostring(err) end
  local wrote
  wrote, err = output:write(data)
  output:close()
  if not wrote then os.remove(newPath) return nil, tostring(err) end

  os.remove(bakPath)
  local ok
  ok, err = os.rename(dest, bakPath)
  if not ok then os.remove(newPath) return nil, tostring(err) end
  ok, err = os.rename(newPath, dest)
  if not ok then
    os.rename(bakPath, dest)
    os.remove(newPath)
    return nil, tostring(err)
  end
  os.remove(bakPath)
  return true
end

-- Word-wraps text at width characters for IUP message boxes, which otherwise size to the
-- longest line. Keeps existing line breaks; never splits a word (a long URL stays whole).
function M.wrap(text, width)
  width = width or 60
  local out = {}
  for paragraph in (text .. "\n"):gmatch("(.-)\n") do
    local line = ""
    for word in paragraph:gmatch("%S+") do
      if line == "" then
        line = word
      elseif #line + 1 + #word <= width then
        line = line .. " " .. word
      else
        out[#out + 1] = line
        line = word
      end
    end
    out[#out + 1] = line
  end
  return table.concat(out, "\n")
end

local function fail(message, openUrl)
  return { ok = false, message = message, openUrl = openUrl }
end

local INSTEAD = " You can download it from the AI Connector page instead."

-- Runs the whole update. deps:
--   ownVersion, pluginPath   this plugin's version and file
--   workPath(name)           a path in the plugin's data folder
--   isWine                   true under Wine/CrossOver: no automatic install there
--   aiClient                 "claude" (default): open the .mcpb in Claude Desktop.
--                            "other": save it to downloadsPath(name) for the user's own client
--   downloadsPath(name)      a path in the user's Downloads folder (aiClient "other" only)
--   claudeDesktopFound       false stops before any download; nil (unknown) carries on.
--                            Ignored for aiClient "other"
--   installedBridge          installedConnection()'s result (version/false/nil). A version at
--                            least the published one skips the .mcpb. Ignored for "other"
--   download(url, path)      true, or nil and a reason
--   readFile(path)           text or nil
--   confirm(message)         true to go ahead
--   openMcpb(path)           true, or nil and a reason
--   status(text)             progress, shown in the dialog
--   hashFile, replaceFile, removeFile   default to sha256.file, M.replaceFile, os.remove
-- Returns { ok, message, openUrl (nil, or a page to open after showing message),
-- bridgeReplaced (the caller then closes the plugin: the running code is out of date),
-- mcpbPath (aiClient "other": where the .mcpb was saved) }.
function M.run(deps)
  local hashFile = deps.hashFile or sha256.file
  local replaceFile = deps.replaceFile or M.replaceFile
  local removeFile = deps.removeFile or os.remove

  if deps.isWine then
    return fail("Automatic installation needs Family Historian running on Windows. Download both parts from the AI Connector page instead.", M.PAGE_URL)
  end

  local otherClient = deps.aiClient == "other"
  if not otherClient and deps.claudeDesktopFound == false then
    return fail("Claude Desktop isn't installed, so the Family Historian Bridge can't be installed. Install it from " .. M.CLAUDE_DOWNLOAD_URL .. ", then click this button again.", M.CLAUDE_DOWNLOAD_URL)
  end

  deps.status("Checking for the latest version...")
  local checkPath = deps.workPath("latest.json")
  local ok, reason = deps.download(M.VERSION_CHECK_URL, checkPath)
  local latest
  if ok then latest, reason = M.parseLatest(deps.readFile(checkPath)) end
  removeFile(checkPath)
  if not latest then
    return fail("Couldn't check for the latest version: " .. tostring(reason) .. "." .. INSTEAD, M.PAGE_URL)
  end

  local order = M.compareVersions(latest.version, deps.ownVersion)
  if order == nil then
    return fail("Couldn't compare this AI Connector's version (" .. tostring(deps.ownVersion) .. ") with the published one (" .. latest.version .. ").", M.PAGE_URL)
  end
  if order < 0 then
    return fail("This AI Connector (v" .. deps.ownVersion .. ") is newer than the published version (v" .. latest.version .. "), so there is nothing to install.")
  end
  local replaceBridge = order > 0
  local installedOrder = (not otherClient) and type(deps.installedBridge) == "string"
    and M.compareVersions(deps.installedBridge, latest.version) or nil
  local needMcpb = not (installedOrder and installedOrder >= 0)

  if not replaceBridge and not needMcpb then
    return { ok = true, message = "Everything is up to date: the AI Connector and the Family Historian Bridge in Claude Desktop are both version " ..
      latest.version .. ", the latest." }
  end

  local question
  if not needMcpb then
    question = "Update to AI Connector " .. latest.version .. "?\n\nThe Family Historian Bridge in Claude Desktop is already version " ..
      deps.installedBridge .. ". This downloads the new AI Connector and replaces this one."
  elseif otherClient then
    question = replaceBridge
      and ("Update to AI Connector " .. latest.version .. "?\n\nThis downloads version " .. latest.version ..
        " of the AI Connector and of the Family Historian Bridge (.mcpb), replaces this AI Connector, and saves the Family Historian Bridge in your Downloads folder for you to install in your AI client.")
      or ("Download the Family Historian Bridge (version " .. latest.version ..
        ")?\n\nThis AI Connector is up to date. This saves the matching Family Historian Bridge (.mcpb) in your Downloads folder for you to install in your AI client.")
  else
    question = replaceBridge
    and ("Update to AI Connector " .. latest.version .. "?\n\nThis downloads version " .. latest.version ..
      " of the AI Connector and of the Family Historian Bridge, replaces this AI Connector, and opens the Family Historian Bridge in Claude Desktop, which asks you to confirm the install or update.\n\nAfterwards, close and reopen the AI Connector.")
    or ("Install the Family Historian Bridge (version " .. latest.version ..
      ") in Claude Desktop?\n\nClaude Desktop will be opened in another window. You will need to click 'Install' within the Claude Desktop window. Proceed?")
  end
  if not deps.confirm(question) then
    return { ok = false, message = nil }
  end

  local mcpbName = "fh-mcp-bridge-" .. latest.version .. ".mcpb"
  local wanted, mcpbItem, bridgeItem = {}, nil, nil
  if needMcpb then
    mcpbItem = otherClient
      and { key = "mcpb", path = deps.downloadsPath(mcpbName), label = "Family Historian Bridge" }
      or { key = "mcpb", path = deps.workPath(mcpbName), label = "Family Historian Bridge" }
    wanted[#wanted + 1] = mcpbItem
  end
  if replaceBridge then
    bridgeItem = { key = "bridge", path = deps.workPath("AI Connector.fh_lua.download"), label = "AI Connector" }
    wanted[#wanted + 1] = bridgeItem
  end
  local function cleanUp()
    for _, item in ipairs(wanted) do removeFile(item.path) end
  end

  for _, item in ipairs(wanted) do
    deps.status("Downloading the " .. item.label .. "...")
    ok, reason = deps.download(latest[item.key].url, item.path)
    if not ok then
      cleanUp()
      return fail("Downloading the " .. item.label .. " failed: " .. tostring(reason) .. ". Nothing was installed." .. INSTEAD, M.PAGE_URL)
    end
    deps.status("Checking the " .. item.label .. "...")
    if hashFile(item.path) ~= latest[item.key].sha256 then
      cleanUp()
      return fail("The downloaded " .. item.label .. " didn't match its published checksum, so nothing was installed." .. INSTEAD, M.PAGE_URL)
    end
  end

  if replaceBridge then
    deps.status("Replacing the AI Connector...")
    ok, reason = replaceFile(bridgeItem.path, deps.pluginPath)
    removeFile(bridgeItem.path)
    if not ok then
      cleanUp()
      return fail("Couldn't replace the AI Connector file: " .. tostring(reason) .. ". Nothing was installed." .. INSTEAD, M.PAGE_URL)
    end
  end

  local reopen = "\n\nWhen you click OK, the AI Connector closes. Reopen it from Tools > Plugins to start version " .. latest.version .. "."

  if not needMcpb then
    return { ok = true, bridgeReplaced = true, message = "The AI Connector was updated." .. reopen }
  end

  if otherClient then
    local message = "The Family Historian Bridge is in your Downloads folder:\n" .. mcpbItem.path ..
      "\n\nInstall it in your AI client to update the Family Historian Bridge."
    if replaceBridge then message = message .. reopen end
    return { ok = true, bridgeReplaced = replaceBridge, mcpbPath = mcpbItem.path, message = message }
  end

  deps.status("Opening Claude Desktop...")
  ok, reason = deps.openMcpb(mcpbItem.path)
  if not ok then
    local done = replaceBridge and "The AI Connector was updated, but Claude Desktop" or "Claude Desktop"
    local retry = replaceBridge and "reopen the AI Connector and click this button again. When you click OK, the AI Connector closes." or "click this button again."
    return { ok = false, bridgeReplaced = replaceBridge, openUrl = M.CLAUDE_DOWNLOAD_URL,
      message = done .. " couldn't be opened: " .. tostring(reason) .. ". If it isn't installed, install it from " .. M.CLAUDE_DOWNLOAD_URL .. ", then " .. retry }
  end

  if not replaceBridge then
    return { ok = true, bridgeReplaced = false, message = "In the Claude Desktop window, you should see \"Family Historian Bridge\". If there is an 'Install' button, click it. Otherwise, if Family Historian Bridge is already installed, there is nothing more to do." }
  end
  return { ok = true, bridgeReplaced = true,
    message = "Claude Desktop is showing the new Family Historian Bridge: click Install or Update." .. reopen }
end

return M
