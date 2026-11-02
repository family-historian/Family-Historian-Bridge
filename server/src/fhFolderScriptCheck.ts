// Holds a hand-written smart folder script to what run_lua's Read-only sandbox lets a script
// use (bridge/sandbox.lua): basic Lua plus the read-side fh* functions. An allowlist, so
// anything not listed -- including names added to FH later -- is refused.

// Copy of READ_ONLY_FH_GLOBAL_NAMES in bridge/sandbox.lua, less fhGetFactTag/fhGetFlagTag:
// the sandbox only guards their lookup branch, and a folder script has no use for either.
// fhFolderScriptCheck.test.ts fails if the two drift apart.
export const READ_ONLY_FH_GLOBALS: readonly string[] = [
  "fhNewItemPtr", "fhGetItemText", "fhGetDisplayText", "fhGetContextInfo", "fhGetAppVersion",
  "fhGetTag", "fhCallBuiltInFunction", "fhGetValueAsLink",
  "fhNewAge", "fhNewDate", "fhNewDatePt", "fhNewRichText", "fhNewSection",
  "fhGetCurrentRecordSel", "fhGetCurrentPropertyBoxRecord", "fhGetDataClass", "fhGetDataList",
  "fhGetFactTypeInfo", "fhGetGedcomInfo", "fhGetItemPtr", "fhGetLabelledText",
  "fhGetQualifiedRecordId", "fhGetRecordId", "fhGetRecordTypeCount", "fhGetRecordTypeTag",
  "fhGetTypeInfo", "fhGetValueAsAge", "fhGetValueAsDate", "fhGetValueAsInteger",
  "fhGetValueAsRichText", "fhGetValueAsText", "fhGetValueType", "fhGetMetafieldDefinition",
  "fhGetMetafieldShortcut", "fhGetMetafieldType",
  "fhHasChildItem", "fhHasNextSibItem", "fhHasParentItem", "fhHasPrevSibItem", "fhIsAttribute",
  "fhIsEvent", "fhIsFact", "fhIsHidden", "fhIsUDF", "fhIsValidDataRef",
  "fhConvertANSItoUTF8", "fhConvertUTF8toANSI", "fhGetStringEncoding", "fhIsConversionLossFlagSet",
  "fhIndGetFactList", "fhIndGetName", "fhSrcIsAutoTitleEnabled",
  "fhGetNarrSentence", "fhGetNarrSentenceTemplate",
  "fhFtfEncode", "fhFtfParamEncode",
  "fhGetNamedList", "fhGetNamedListByIndex", "fhGetNamedListCount",
  "fhBeginsWithVowel",
  "fhGetRecordLinks",
];

// Not in run_lua's sandbox but required of every FH plugin.
const ALLOWED_FH = new Set([...READ_ONLY_FH_GLOBALS, "fhInitialise"]);

// The sandbox's non-fh globals; os is further limited to os.date.
const ALLOWED_LUA = new Set(["string", "table", "math", "pairs", "ipairs", "tostring", "tonumber", "pcall", "error", "type", "os"]);

const KEYWORDS = new Set([
  "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "if", "in",
  "local", "nil", "not", "or", "repeat", "return", "then", "true", "until", "while",
]);

// Names a script must never mention, even if it also declares a local of that name: the
// declaration could come after an earlier use of the real global.
const NEVER = new Set([
  "io", "debug", "package", "require", "load", "loadstring", "loadfile", "dofile", "_G", "_ENV",
  "getfenv", "setfenv", "rawget", "rawset", "setmetatable", "getmetatable", "collectgarbage",
  "coroutine", "module", "newproxy", "fhu", "iup",
]);

function blank(match: string): string {
  return match.replace(/[^\n]/g, " ");
}

// Comments and string contents are replaced with spaces so their words are never read as code.
function stripCommentsAndStrings(source: string): string {
  return source
    .replace(/--\[(=*)\[[\s\S]*?\]\1\]/g, blank)
    .replace(/--[^\n]*/g, blank)
    .replace(/\[(=*)\[[\s\S]*?\]\1\]/g, blank)
    .replace(/"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'/g, blank);
}

function names(list: string): string[] {
  return list.split(",").map((name) => name.trim()).filter((name) => /^[A-Za-z_]\w*$/.test(name));
}

function declaredNames(code: string): Set<string> {
  const declared = new Set<string>();
  const add = (list: string) => names(list).forEach((name) => declared.add(name));
  for (const m of code.matchAll(/\blocal\s+(?:function\s+)?([A-Za-z_]\w*(?:\s*,\s*[A-Za-z_]\w*)*)/g)) add(m[1]);
  for (const m of code.matchAll(/\bfunction\s+([A-Za-z_]\w*)/g)) add(m[1]);
  for (const m of code.matchAll(/\bfunction\s*[\w.:]*\s*\(([^)]*)\)/g)) add(m[1]);
  for (const m of code.matchAll(/\bfor\s+([A-Za-z_]\w*(?:\s*,\s*[A-Za-z_]\w*)*)\s*(?:=|\bin\b)/g)) add(m[1]);
  return declared;
}

/** Names the script uses that run_lua's Read-only sandbox does not offer, each once. */
export function findDisallowedLuaNames(script: string): string[] {
  const code = stripCommentsAndStrings(script);
  const declared = declaredNames(code);
  const found = new Set<string>();
  for (const match of code.matchAll(/[A-Za-z_]\w*/g)) {
    const name = match[0];
    const before = code.slice(0, match.index).trimEnd();
    const after = code.slice(match.index + name.length);
    // A field or method (`a.b`, `a:b`), but not the right-hand side of a `..` concatenation.
    if (/(?<!\.)[.:]$/.test(before)) continue;
    // An assignment target or table key, not a use.
    if (/^\s*=(?!=)/.test(after)) continue;
    if (KEYWORDS.has(name)) continue;
    if (name === "os") {
      if (!/^\s*\.\s*date\b/.test(after)) found.add(name);
      continue;
    }
    const allowed = ALLOWED_FH.has(name) || (ALLOWED_LUA.has(name) && !name.startsWith("fh"));
    const isFh = name.startsWith("fh") && /^fh[A-Z]/.test(name);
    if (NEVER.has(name) || isFh) {
      if (!allowed) found.add(name);
    } else if (!allowed && !declared.has(name)) {
      found.add(name);
    }
  }
  return [...found];
}
