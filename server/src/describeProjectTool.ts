import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import { runLuaOnBridge as defaultRunLuaOnBridge, type RunLuaOnBridgeOptions } from "./bridgeClient.js";
import {
  BridgeSelectionError,
  PROJECT_PARAM_DESCRIPTION,
  PROJECT_PARAM_SENTENCE,
  queryChosenBridgeVersion,
} from "./bridgeDiscovery.js";
import { interpretBridgeResponse, textResult } from "./bridgeResponse.js";
import { SERVER_VERSION } from "./serverVersion.js";
import { clientIdentity } from "./clientIdentity.js";
import { appendVersionNote, checkVersionThenRunScript, outdatedPluginMessage, type BridgeScriptDeps } from "./versionCheck.js";
import { getLatestVersion, updateAvailableNote, type UpdateCheckDeps } from "./updateCheck.js";

export type DescribeProjectDeps = BridgeScriptDeps;

// Forces the Bridge's Read-only sandbox regardless of the Session's own Access mode,
// because this script is fixed and known to never call a write function, so it
// runs at least privilege rather than inheriting whatever mode the Session happens to be
// in. See bridge/requestFraming.lua's LUA_RO form and CONTEXT.md's "describe_project" entry.
// Takes the underlying runLuaOnBridge/queryBridgeVersion as parameters (rather than
// hardcoding the imports) purely so tests can verify forceReadOnly is actually passed,
// without a live Bridge.
export function makeDescribeProjectDeps(
  runLuaOnBridge: (script: string, options?: RunLuaOnBridgeOptions) => Promise<string>,
  queryBridgeVersion: (project?: string) => Promise<string>,
): DescribeProjectDeps {
  return {
    runLuaOnBridge: (script, options) => runLuaOnBridge(script, { ...options, forceReadOnly: true }),
    queryBridgeVersion,
  };
}

const defaultDeps: DescribeProjectDeps = makeDescribeProjectDeps(
  defaultRunLuaOnBridge,
  (project) => queryChosenBridgeVersion(SERVER_VERSION, project),
);

// Steers Claude's own behavior when it uses this tool — see CONTEXT.md's "describe_project"
// entry and docs/adr/0002-describe-project-no-server-cache.md for why it recomputes every time.
export const DESCRIBE_PROJECT_DESCRIPTION = `Return a fixed census of the currently open FH project: record counts per record type, plus how often each distinct tag/field appears — so you know the project's actual shape (including any project-specific custom facts) before writing a run_lua script against it.

Requires an active Bridge Session (the user clicks Start in the AI Connector in Family Historian first), same as run_lua. If this tool reports that no Session is running, tell the user to click Start.

${PROJECT_PARAM_SENTENCE} With several running and no project given, this returns { "openProjects": [ { "project", "port", "accessMode" }, ... ], "note" } instead of a census: ask the user which one they mean if it isn't clear. Each project keeps its own Access mode and Privacy settings, so data read from one under its settings can be written into another.

Recomputes fully on every call — there is no caching, so calling it repeatedly in one conversation just repeats the same work for no benefit. Call it once, near the start of a conversation about a project you haven't already surveyed.

Returns JSON shaped as:
{
  "recordCounts": { "<record type tag, e.g. INDI/FAM/SOUR>": <count>, ... },
  "tagCensus": {
    "individualAndFamily": { "<tag, e.g. BIRT, _ATTR-REGIMENT>": <occurrence count>, ... },
    "source": { "<tag>": <occurrence count>, ... },
    "sourceTemplateFieldDefinitions": {
      "<_SRCT template's own NAME>": {
        "<field's own CODE, e.g. Page_no, Specific_Item>": { "citation": <true if this field is Citation-specific (its FDEF's own CITN child), false if it's record-level>, "type": "<field's own TYPE, e.g. Text, Date, Enum>" }, ...
      }, ...
    }
  },
  "flagCensus": {
    "<flag tag, e.g. __LIVING/__PRIVATE or a project-specific custom flag>": {
      "count": <occurrence count>,
      "label": "<human-readable flag name, e.g. \\"Living\\">"
    }, ...
  },
  "dataQuality": {
    "livingStatusAmbiguousCount": <count of Individuals with a resolved birth date, no
      DEAT/BURI/CREM fact, and no Living flag set — likely missing death data, not
      confirmed living; don't presume these are alive without checking further>
  },
  "contextInfo": {
    "CI_PROJECT_NAME": "<currently open project's name>",
    "CI_PROJECT_FILE": "<project file's path>",
    "CI_GEDCOM_FILE": "<GEDCOM file's path, \\"\\" in Gedcom Mode (new) — no name yet>",
    "CI_PROJECT_PUBLIC_FOLDER": "<project's public folder path>",
    "CI_PROJECT_DATA_FOLDER": "<project's data folder path>",
    "CI_PLUGIN_NAME": "<this plugin's name>",
    "CI_APP_DATA_FOLDER": "<FH's own application data folder path>",
    "CI_APP_MODE": "<\\"Project Mode\\" | \\"Gedcom Mode\\" | \\"Gedcom Mode (new)\\">",
    "CI_STRING_ENCODING": "<\\"ANSI\\" | \\"UTF-8\\">"
  },
  "fhAppVersion": "<Family Historian's own application version, e.g. \\"8.0.0\\", from fhGetAppVersion()>",
  "userModules": {
    "folder": "<the project's modules folder, searched first: CI_PROJECT_DATA_FOLDER\\\\Plugin Data\\\\AI Connector\\\\modules, or null with no project>",
    "userFolder": "<the user's own modules folder, shared by all their projects, searched second: FH's per-user Plugin Data\\\\AI Connector\\\\modules, or null if FH gives none>",
    "modules": [ { "name": "<the name to require()>", "scope": "<\\"project\\" | \\"user\\">", "shadowed": <true on a user-folder module that a same-named project module overrides, else false>, "size": <bytes, or null>, "modified": "<as FH reports it, or null>", "loaded": <true | false, or null on a shadowed module>, "loadError": "<why it didn't load, or null>", "exports": [ "<the module table's names, sorted>" ] | null, "doc": { "<name>": "<the module's own _DOC line for it>" } | null }, ... ],
    "error": "<why a folder couldn't be listed, or null>"
  },
  "bridgeState": {
    "bridgeVersion": "<the running Bridge plugin's own version, or null if it couldn't be determined>",
    "serverVersion": "<this server's own version>",
    "serverPath": "<the folder this server is running from — tells apart separate installs, e.g. a Claude Desktop extension and a Claude Code registration>",
    "versionStatus": "<\\"match\\" | \\"warn\\" | \\"block\\" | \\"unsupported\\" | \\"unparseable\\">",
    "accessMode": "<\\"read-only\\" | \\"read-write\\", the current Bridge Session's real Access mode, or null if the Bridge predates this field>",
    "privacySettings": {
      "private": "<\\"exclude\\" | \\"nameOnly\\" | \\"all\\", the current Privacy level for the Private Record Flag, or null if the Bridge predates this field>",
      "living": "<\\"exclude\\" | \\"nameOnly\\" | \\"all\\", the current Privacy level for the Living Record Flag, or null if the Bridge predates this field>"
    } | null,
    "readOnlyReason": "<why this Session is read-only whatever its toggle says: another AI Connector has the same file open. Don't ask the user to switch to Read-write. null otherwise>",
    "otherAssistants": [ { "name": "<another AI assistant using this AI Connector now>", "lastSeenSeconds": <seconds since its last request>, "holdsReservation": <true if it holds writing>, "job": "<its job while it holds writing, else null>" } ] | null,
    "writeReservation": { "holder": "<who holds writing>", "youHold": <true if you do>, "job": "<the job>", "startedAt": "<HH:MM>", "automatic": <true for the hold given to the assistant already working when another joined>, "secondsLeft": <seconds until it ends if the holder goes quiet> } | null
  }
}

flagCensus covers Individual record flags only (Living/Private plus any project-specific
custom ones) — Family record flags and Fact flags (Preferred/Tentative/Rejected/Private on
a specific fact) aren't covered here.

contextInfo carries every fhGetContextInfo() value that's actually usable here: the two
window-handle values (CI_APP_HWND/CI_PARENT_HWND) and the two report/book-only values
(CI_BOOK_CONTEXT/CI_BOOK_ITEM_HEADING, meaningless outside a report plugin's book context)
are omitted — see the script's own comment for why.

userModules lists the helper modules the user has installed, for this project and for all
their projects. A run_lua script loads one with require("<name>"): the project folder is searched
first, so a project module overrides a user one of the same name. It runs inside the
script's own sandbox. Every module that isn't shadowed is loaded, read-only, to fill in
loaded/exports/doc; one that fails says why in loadError.
Use an installed helper rather than re-writing what it does; search_gedcom_knowledge("user
project modules") explains how require behaves. null when the Bridge plugin predates user
project modules.

bridgeState describes the running Bridge plugin itself, not the FH project — accessMode is
the Session's real read-only/read-write toggle, distinct from the Read-only sandbox this
tool's own fixed script always executes under regardless of that toggle. privacySettings
reports the Session's current Privacy levels for the Private/Living Record Flags — a level other than "all" means fhBridge.* helpers filter or redact matching
Individuals. The values map to the Settings dialog's wording: "all" = Full access,
"nameOnly" = Name and sex only, "exclude" = Hidden completely; this section's own flagCensus/dataQuality counts above are never filtered.
otherAssistants lists the other AI assistants using this AI Connector (empty with just you; null when the AI Connector predates this). While any are listed, writing needs the write reservation: use write_reservation before a change and release it when done.`;

// Fixed, built-in script (not Claude-authored — see CONTEXT.md "describe_project"). Runs
// through the same sandbox/transport as run_lua, so it's limited to the same read-only
// allowlist (see bridge/sandbox.lua) and gets no server-side cache — see
// docs/adr/0002-describe-project-no-server-cache.md.
//
// Record-type enumeration (fhGetRecordTypeCount/fhGetRecordTypeTag) and the
// MoveToFirstRecord+MoveNext record-walk are both documented, standard patterns (FH8 API
// help). INDI/FAM/SOUR are GEDCOM 5.5.1 standard tags.
//
// sourceTemplateFieldDefinitions (ADR 0017 — supersedes the earlier
// sourceTemplateFields): that originally made this section tally *occurrence* counts
// — how many SOUR records have each field actually populated, resolved via
// fhBridge.getPopulatedTemplateFields (an extracted helper, still used by
// bridge/sourceHelper.lua's findSources). That approach only ever resolved record-level
// fields, though: a field flagged Citation-specific in its template (FDEF's own CITN child)
// is populated per-citation, not on the SOUR record itself (see gedcom-knowledge-corpus
// source-template-fields), so it silently tallied zero forever — a real project
// where a heavily-used citation-level field (Specific_Item, populated on 1,108 of 1,196
// citations) was therefore invisible in this census.
//
// Extending the walk to also scan every citation across every INDI/FAM record (the same
// shape of work as findSources/allCitationsBySourceId) would fix that, but describe_project
// recomputes on every call with no caching (ADR 0002) specifically because it's meant to be
// a cheap, look-once-at-the-start survey — paying for a full citation walk on every call,
// whether or not the conversation ever touches sources, isn't that.
//
// So this section is now structural only: walk the project's _SRCT template records and
// their FDEF children directly, reporting each field's own CODE/TYPE/CITN, nested per
// template name (two different templates can reuse the same field CODE with different
// meanings, so flattening across templates the way the old occurrence-count version did
// would be misleading here). This is cheap and bounded by template count, not record/
// citation count — FH only copies templates that have actually been used into the project,
// so recordCounts._SRCT stays small regardless of how large the rest of the project is.
// This alone closes that visibility gap: a citation-scoped field now shows up,
// correctly labeled, at no extra traversal cost.
//
// Actual occurrence counts — for record-level fields (what the old sourceTemplateFields
// gave) and citation-level fields (what the census was really missing) — move to the new
// opt-in fhBridge.getTemplateFieldCensus(templateNameOrId) helper (bridge/sourceHelper.lua),
// single-template scoped like findSources/getPopulatedTemplateFields, called only when a
// caller actually wants field-usage data for one template.
//
// flagCensus/dataQuality: a single combined walk over every INDI's own direct
// children, run separately from tallyChildTagsOf above (which tallies INDI+FAM together
// and doesn't look inside a _FLGS item) since both new pieces are Individual-only and both
// need a per-record view, not just an aggregate tag count:
//   - Record flags (FH help: "Record Flags can only be set on Individual records") live as
//     children of an INDI's own "_FLGS" item — a Fact's nested _FLGS (Preferred/Tentative/
//     Rejected/Private fact flags) is a separate mechanism, deliberately not walked here
//     (see fact-flag-vs-record-flag in the GEDCOM knowledge corpus). Each flag instance is
//     tallied by its own tag (e.g. "__LIVING"), with a human-readable label resolved via
//     fhGetTypeInfo(ptr, "label") the first time each tag is seen — there's no read-only
//     tag-name enumeration API (fhGetFlagTag only maps a known name to its tag, and even
//     after the later fix, only round-trips a name you already have), but
//     fhGetTypeInfo works on any item pointer, flag instances included, and returns the
//     same display label FH itself shows for that flag type.
//   - The "living status ambiguous" data-quality count targets a specific false-positive
//     in the common "no death record therefore presumed living" heuristic: an Individual
//     with a resolved birth date, no DEAT/BURI/CREM fact, and no Living flag set is exactly
//     the shape of a data gap (e.g. a 108-year-old with no death record and no Living flag
//     — almost certainly missing data, not a real living person). "~.BIRT.DATE:YEAR" is a
//     Data Reference qualifier (see data-reference-qualifiers-date in the GEDCOM knowledge
//     corpus) — it resolves to "" both when there's no BIRT fact at all and when there is
//     one but its date doesn't resolve to a value, so this only counts a *resolved* birth
//     date, not mere BIRT-tag presence.
export const DESCRIBE_PROJECT_SCRIPT = `
local recordCounts = {}
local walker = fhNewItemPtr()
local typeCount = fhGetRecordTypeCount()
for i = 1, typeCount do
  local tag = fhGetRecordTypeTag(i)
  local n = 0
  walker:MoveToFirstRecord(tag)
  while walker:IsNotNull() do
    n = n + 1
    walker:MoveNext()
  end
  recordCounts[tag] = n
end

local function tallyChildTagsOf(recordTag, tally)
  local record = fhNewItemPtr()
  local child = fhNewItemPtr()
  record:MoveToFirstRecord(recordTag)
  while record:IsNotNull() do
    child:MoveToFirstChildItem(record)
    while child:IsNotNull() do
      local tag = fhGetTag(child)
      tally[tag] = (tally[tag] or 0) + 1
      child:MoveNext()
    end
    record:MoveNext()
  end
end

local individualAndFamily = {}
tallyChildTagsOf("INDI", individualAndFamily)
tallyChildTagsOf("FAM", individualAndFamily)

local source = {}
tallyChildTagsOf("SOUR", source)

local sourceTemplateFieldDefinitions = {}
do
  local template = fhNewItemPtr()
  local child = fhNewItemPtr()
  local sub = fhNewItemPtr()
  template:MoveToFirstRecord("_SRCT")
  while template:IsNotNull() do
    local templateName = nil
    local fields = {}
    child:MoveToFirstChildItem(template)
    while child:IsNotNull() do
      local childTag = fhGetTag(child)
      if childTag == "NAME" then
        templateName = fhGetItemText(child, "~")
      elseif childTag == "FDEF" then
        local code, fieldType, citation = nil, nil, false
        sub:MoveToFirstChildItem(child)
        while sub:IsNotNull() do
          local subTag = fhGetTag(sub)
          if subTag == "CODE" then
            code = fhGetItemText(sub, "~")
          elseif subTag == "TYPE" then
            fieldType = fhGetItemText(sub, "~")
          elseif subTag == "CITN" then
            citation = fhGetItemText(sub, "~") == "Yes"
          end
          sub:MoveNext()
        end
        if code then
          fields[code] = { citation = citation, type = fieldType }
        end
      end
      child:MoveNext()
    end
    if templateName then
      sourceTemplateFieldDefinitions[templateName] = fields
    end
    template:MoveNext()
  end
end

local contextInfo = {}
do
  -- Of the 11
  -- documented CI_* keys (FH help: fhGetContextInfo), two are deliberately left out:
  --   - CI_APP_HWND / CI_PARENT_HWND return Lua light userdata (a window handle), not a
  --     string/number/bool — bridge/jsonEncode.lua has no case for "userdata" and
  --     errors ("cannot encode value of type userdata to JSON"), so including them
  --     verbatim would break this call entirely. They're also meaningless here anyway:
  --     both exist to parent a dialog you're about to show, and this script never does.
  --   - CI_BOOK_CONTEXT / CI_BOOK_ITEM_HEADING only mean anything for a report plugin
  --     running inside a book (return false/"" otherwise) — not applicable to
  --     describe_project's own fixed script, so left out rather than always-empty noise.
  local keys = {
    "CI_PROJECT_NAME",
    "CI_PROJECT_FILE",
    "CI_GEDCOM_FILE",
    "CI_PROJECT_PUBLIC_FOLDER",
    "CI_PROJECT_DATA_FOLDER",
    "CI_PLUGIN_NAME",
    "CI_APP_DATA_FOLDER",
    "CI_APP_MODE",
    "CI_STRING_ENCODING",
  }
  for _, key in ipairs(keys) do
    contextInfo[key] = fhGetContextInfo(key)
  end
end

-- fhGetAppVersion() returns the three version integers separately, not a
-- pre-joined string (FH help: fhGetAppVersion) — formatted here as a dotted "X.Y.Z"
-- string to match how BRIDGE_VERSION/SERVER_VERSION are already represented everywhere
-- else in this codebase (see bridge/versionCompare.lua), rather than shipping a
-- {major, minor, patch} table shape found nowhere else.
local major, minor, patch = fhGetAppVersion()
local fhAppVersion = string.format("%d.%d.%d", major, minor, patch)

local flagCensus = {}
local livingStatusAmbiguousCount = 0
do
  local record = fhNewItemPtr()
  local child = fhNewItemPtr()
  local flag = fhNewItemPtr()
  record:MoveToFirstRecord("INDI")
  while record:IsNotNull() do
    local livingFlagSeen = false
    local deathFactSeen = false
    child:MoveToFirstChildItem(record)
    while child:IsNotNull() do
      local childTag = fhGetTag(child)
      if childTag == "_FLGS" then
        flag:MoveToFirstChildItem(child)
        while flag:IsNotNull() do
          local flagTag = fhGetTag(flag)
          if flagTag == "__LIVING" then
            livingFlagSeen = true
          end
          local existing = flagCensus[flagTag]
          if existing then
            existing.count = existing.count + 1
          else
            flagCensus[flagTag] = { count = 1, label = fhGetTypeInfo(flag, "label") }
          end
          flag:MoveNext()
        end
      elseif childTag == "DEAT" or childTag == "BURI" or childTag == "CREM" then
        deathFactSeen = true
      end
      child:MoveNext()
    end

    if not deathFactSeen and not livingFlagSeen then
      local birthYear = fhGetItemText(record, "~.BIRT.DATE:YEAR")
      if birthYear ~= "" then
        livingStatusAmbiguousCount = livingStatusAmbiguousCount + 1
      end
    end

    record:MoveNext()
  end
end

-- nil when the Bridge plugin predates fhBridge.listModules; the server reports that as null.
local userModules = nil
if fhBridge and fhBridge.listModules then
  userModules = fhBridge.listModules()
end

return {
  recordCounts = recordCounts,
  tagCensus = {
    individualAndFamily = individualAndFamily,
    source = source,
    sourceTemplateFieldDefinitions = sourceTemplateFieldDefinitions,
  },
  flagCensus = flagCensus,
  dataQuality = {
    livingStatusAmbiguousCount = livingStatusAmbiguousCount,
  },
  contextInfo = contextInfo,
  fhAppVersion = fhAppVersion,
  userModules = userModules,
}
`;

// Shares checkVersionThenRunScript's version-check/run-script steps with run_lua
// (versionCheck.ts's runVersionCheckedScript) but not its final response-shaping step:
// run_lua ends with appendVersionNote, while describe_project (docs/adr/0026)
// folds the same verdict into the response body as structured bridgeState instead of a
// free-text note -- run_lua keeps the note unchanged, since its result has no fixed schema
// to merge structured data into.
export async function handleDescribeProject(
  deps: DescribeProjectDeps = defaultDeps,
  updateCheck: UpdateCheckDeps | null = null,
  input: { project?: string } = {},
  clientName?: string | null,
): Promise<CallToolResult> {
  // Started before the Bridge call so the fetch overlaps it; never rejects.
  const latest = updateCheck ? getLatestVersion(updateCheck) : Promise.resolve(null);

  // Several AI Connectors and no project named: answer with the list, not an error, so one
  // call tells the agent what's open.
  const projectNamed = input.project !== undefined && input.project !== "";
  let ambiguousChoice: BridgeSelectionError | null = null;
  const queryBridgeVersion = (project?: string): Promise<string> =>
    (project === undefined ? deps.queryBridgeVersion() : deps.queryBridgeVersion(project)).catch((err: unknown) => {
      if (!projectNamed && err instanceof BridgeSelectionError) ambiguousChoice = err;
      throw err;
    });

  const run = await checkVersionThenRunScript(
    {
      ...deps,
      queryBridgeVersion,
      tool: "describe_project",
      ...(input.project !== undefined ? { project: input.project } : {}),
    },
    SERVER_VERSION,
    DESCRIBE_PROJECT_SCRIPT,
    clientIdentity.forTool(clientName).name,
    { runDespiteOutdated: true },
  );
  // TS narrows ambiguousChoice to null here: it can't see the assignment inside the catch.
  const choice = ambiguousChoice as BridgeSelectionError | null;
  if (run.block && choice !== null) {
    const { message, instances } = choice;
    return textResult(
      JSON.stringify({
        openProjects: instances.map((f) => ({ project: f.project, port: f.port, accessMode: f.accessMode })),
        note: message,
      }),
    );
  }
  if (run.block) {
    return appendVersionNote(run.block, updateAvailableNote(await latest, SERVER_VERSION, null));
  }

  const result = interpretBridgeResponse(
    run.raw,
    { bridgeState: run.versionCheck.bridgeState },
    withUserModulesShape,
  );
  const state = run.versionCheck.bridgeState;
  const outdatedNote =
    state.versionStatus === "block" || state.versionStatus === "unsupported"
      ? `WARNING: ${outdatedPluginMessage(state.bridgeVersion, SERVER_VERSION, state.serverPath)} Other tools are refused until this is fixed.`
      : null;
  return appendVersionNote(
    appendVersionNote(appendVersionNote(result, outdatedNote), run.versionCheck.presenceNote),
    updateAvailableNote(await latest, SERVER_VERSION, state.bridgeVersion),
  );
}

function luaListOrNull(value: unknown): unknown[] | null {
  if (Array.isArray(value)) return value;
  return value === undefined || value === null ? null : [];
}

// The Bridge's JSON encoder can't say null (a Lua table can't hold nil) and writes an empty
// table as {}. So it leaves out what it doesn't know, and an empty list comes back as an
// object. This puts both right for userModules: unknown fields are null, never omitted, and
// modules and each module's exports are always arrays.
export function withUserModulesShape(result: Record<string, unknown>): Record<string, unknown> {
  const listing = result.userModules;
  if (typeof listing !== "object" || listing === null) {
    return { ...result, userModules: null };
  }
  const raw = listing as Record<string, unknown>;
  const modules = Array.isArray(raw.modules) ? raw.modules : [];
  return {
    ...result,
    userModules: {
      folder: null,
      userFolder: null,
      error: null,
      ...raw,
      modules: modules.map((entry: Record<string, unknown>) => ({
        size: null,
        modified: null,
        shadowed: false,
        loaded: null,
        loadError: null,
        doc: null,
        ...entry,
        exports: luaListOrNull(entry.exports),
      })),
    },
  };
}

export function registerDescribeProjectTool(
  server: McpServer,
  deps: DescribeProjectDeps = defaultDeps,
  updateCheck: UpdateCheckDeps | null = null,
): void {
  server.registerTool(
    "describe_project",
    {
      description: DESCRIBE_PROJECT_DESCRIPTION,
      inputSchema: {
        project: z.string().optional().describe(PROJECT_PARAM_DESCRIPTION),
      },
    },
    (input) => handleDescribeProject(deps, updateCheck, input, server.server.getClientVersion()?.name),
  );
}
