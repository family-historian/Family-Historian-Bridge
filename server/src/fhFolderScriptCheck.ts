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

// fhUtils methods the sandbox's fhu proxy withholds: the ones that write tree data, plus the
// ones that open a dialog or touch the disk. Copy of FHU_WRITE_METHOD_NAMES and the keys of
// FHU_UNSUPPORTED_REASONS in bridge/sandbox.lua; the test checks them. Every other fhu method
// is available, as it is there. stripCommas is refused only with its prompt arguments.
export const FHU_REFUSED_METHODS: readonly string[] = [
  "addFamilyAsChild", "addFamilyAsSpouse", "addWitness", "createFact", "createFamilyAsChild",
  "createFamilyAsSpouse", "createIndi", "createUpdateFact", "createUpdateItem", "createTextFromSource",
  "getParam", "pickIndividualPrompt", "yes", "saveOptions", "loadOptions", "resetOptions",
];

// Not in run_lua's sandbox but required of every FH plugin.
const ALLOWED_FH = new Set([...READ_ONLY_FH_GLOBALS, "fhInitialise"]);

// The sandbox's non-fh globals; os is further limited to os.date.
const ALLOWED_LUA = new Set(["string", "table", "math", "pairs", "ipairs", "tostring", "tonumber", "pcall", "error", "assert", "type", "os", "fhu"]);

const KEYWORDS = new Set([
  "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "if", "in",
  "local", "nil", "not", "or", "repeat", "return", "then", "true", "until", "while",
]);

// Names a script must never mention, even if it also declares a local of that name: the
// declaration could come after an earlier use of the real global.
const NEVER = new Set([
  "io", "debug", "package", "require", "load", "loadstring", "loadfile", "dofile", "_G", "_ENV",
  "getfenv", "setfenv", "rawget", "rawset", "setmetatable", "getmetatable", "collectgarbage",
  "coroutine", "module", "newproxy", "iup",
]);

// The one require a folder script may make: it is how a plugin gets fhUtils, which the
// sandbox pre-loads as `fhu`. Swapped for a marker before strings are blanked.
const FHU_REQUIRE = /\brequire\s*(?:\(\s*(["'])fhUtils\1\s*\)|(["'])fhUtils\2)/g;
const FHU_REQUIRE_MARKER = "__FHU_REQUIRE__";

function blank(match: string): string {
  return match.replace(/[^\n]/g, " ");
}

// Comments and string contents are replaced with spaces so their words are never read as code.
function stripCommentsAndStrings(source: string): string {
  return source
    .replace(/--\[(=*)\[[\s\S]*?\]\1\]/g, blank)
    .replace(/--[^\n]*/g, blank)
    .replace(FHU_REQUIRE, FHU_REQUIRE_MARKER)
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

// True when a call's argument list, opening at `code[open]`, has more than one argument.
function hasSecondArgument(code: string, open: number): boolean {
  let depth = 0;
  for (let i = open; i < code.length; i++) {
    const ch = code[i];
    if ("([{".includes(ch)) depth++;
    else if (")]}".includes(ch)) {
      depth--;
      if (depth === 0) return false;
    } else if (ch === "," && depth === 1) return true;
  }
  return false;
}

/** Names the script uses that run_lua's Read-only sandbox does not offer, each once. */
export function findDisallowedLuaNames(script: string): string[] {
  const code = stripCommentsAndStrings(script);
  const declared = declaredNames(code);
  const fhuAliases = fhuAliasNames(code);
  const found = new Set<string>();
  for (const match of code.matchAll(/[A-Za-z_]\w*/g)) {
    const name = match[0];
    const index = match.index;
    const after = code.slice(index + name.length);
    if (!isUse(code, index, name, after)) continue;
    const bad = fhuAliases.has(name)
      ? disallowedFhuUse(code, index + name.length, name, after)
      : disallowedPlainName(name, after, declared);
    if (bad) found.add(bad);
  }
  return [...found];
}

// Names bound to fhu: `fhu` itself plus any `x = <require of fhUtils>` alias.
function fhuAliasNames(code: string): Set<string> {
  const aliases = new Set(["fhu"]);
  for (const m of code.matchAll(new RegExp(`([A-Za-z_]\\w*)\\s*=\\s*${FHU_REQUIRE_MARKER}`, "g"))) aliases.add(m[1]);
  return aliases;
}

// False for a field or method name (`a.b`, `a:b`, but not the right-hand side of `..`), an
// assignment target or table key, a keyword, or the fhUtils require marker.
function isUse(code: string, index: number, name: string, after: string): boolean {
  const before = code.slice(0, index).trimEnd();
  if (/(?<!\.)[.:]$/.test(before)) return false;
  if (/^\s*=(?!=)/.test(after)) return false;
  return !KEYWORDS.has(name) && name !== FHU_REQUIRE_MARKER;
}

// The disallowed name an fhu alias use amounts to, or null: a bare alias (passed around
// whole), a refused method, or stripCommas with a second argument.
function disallowedFhuUse(code: string, end: number, name: string, after: string): string | null {
  const use = /^\s*[.:]\s*([A-Za-z_]\w*)/.exec(after);
  if (!use) return name;
  const method = use[1];
  if (FHU_REFUSED_METHODS.includes(method)) return `fhu.${method}`;
  if (method !== "stripCommas") return null;
  const callStart = end + use[0].length;
  const open = code.indexOf("(", callStart);
  const isCall = open !== -1 && /^\s*$/.test(code.slice(callStart, open));
  return isCall && hasSecondArgument(code, open) ? "fhu.stripCommas" : null;
}

// name itself when a plain (non-fhu) use of it is disallowed, else null. os is allowed only
// as os.date; fh* globals and NEVER names must be allowlisted; any other name must be
// allowlisted or declared in the script.
function disallowedPlainName(name: string, after: string, declared: Set<string>): string | null {
  if (name === "os") return /^\s*\.\s*date\b/.test(after) ? null : name;
  const allowed = ALLOWED_FH.has(name) || (ALLOWED_LUA.has(name) && !name.startsWith("fh"));
  if (allowed) return null;
  const isFh = /^fh[A-Z]/.test(name);
  return NEVER.has(name) || isFh || !declared.has(name) ? name : null;
}
