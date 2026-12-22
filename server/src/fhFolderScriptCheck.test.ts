import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { findDisallowedLuaNames, FHU_REFUSED_METHODS, READ_ONLY_FH_GLOBALS } from "./fhFolderScriptCheck.js";

const wrap = (body: string) => `fhInitialise(8)\nfunction FH_GetSmartFolderData(tblRecs)\n${body}\nreturn {}\nend`;

describe("findDisallowedLuaNames", () => {
  it("accepts a script that uses only run_lua's read-only sandbox", () => {
    const script = wrap(`
      local pi = fhNewItemPtr();
      local tblWork = {};
      for i, rec in ipairs(tblRecs) do
        pi:MoveTo(rec, "~.OCCU");
        local s = string.lower(fhGetValueAsText(pi)) .. os.date("%Y");
        table.insert(tblWork, { name = s, rec:Clone() });
      end
      table.sort(tblWork, function(a, b) return a.name < b.name end)`);
    expect(findDisallowedLuaNames(script)).toEqual([]);
  });

  it("accepts assert, as run_lua's sandbox does", () => {
    expect(findDisallowedLuaNames(wrap("assert(#tblRecs > 0, 'no records')"))).toEqual([]);
  });

  it.each([
    "fhSetValueAsText(p, 'x')",
    "fhCreateItem('INDI')",
    "fhShellExecute('calc')",
    "fhMessageBox('hi')",
    "fhLoadTextFile('x')",
    "fhGetIniFileValue('a','b','c')",
    "fhGetFactTag('BIRT', true)",
    "fhNotARealFunction()",
    "os.execute('x')",
    "os.remove('x')",
    "io.open('x')",
    "require('iuplua')",
    "loadstring('x')()",
    "local f = _G['os']",
    "debug.getinfo(1)",
    "setmetatable({}, {})",
  ])("rejects %s", (body) => {
    expect(findDisallowedLuaNames(wrap(body)).length).toBeGreaterThan(0);
  });

  it("names each offender once", () => {
    expect(findDisallowedLuaNames(wrap("fhShellExecute('a'); fhShellExecute('b'); io.open('c')"))).toEqual([
      "fhShellExecute",
      "io",
    ]);
  });

  it("cannot be dodged by declaring a local with a dangerous name later in the script", () => {
    expect(findDisallowedLuaNames(wrap("os.execute('x'); local os = 1"))).toContain("os");
  });

  it("ignores names inside comments and strings", () => {
    const script = wrap(`-- fhShellExecute is bad\n--[[ io.open ]]\nlocal s = "os.execute and fhMessageBox"; local t = [[require]]`);
    expect(findDisallowedLuaNames(script)).toEqual([]);
  });

  it("treats a table key that looks like a global as a key, not a use", () => {
    expect(findDisallowedLuaNames(wrap("local t = { io = 1, require = 2 }"))).toEqual([]);
  });
});

describe("READ_ONLY_FH_GLOBALS", () => {
  // The allowlist is a copy of the Bridge's: if this fails, sandbox.lua changed and the list
  // in fhFolderScriptCheck.ts must follow.
  it("matches READ_ONLY_FH_GLOBAL_NAMES in bridge/sandbox.lua, less the guarded tag lookups", () => {
    const lua = readFileSync(new URL("../../bridge/sandbox.lua", import.meta.url), "utf8");
    const block = /READ_ONLY_FH_GLOBAL_NAMES = \{([\s\S]*?)\n\}/.exec(lua)?.[1] ?? "";
    const inLua = [...block.replace(/--.*$/gm, "").matchAll(/'(fh\w+)'/g)].map((m) => m[1]);
    const expected = inLua.filter((name) => name !== "fhGetFactTag" && name !== "fhGetFlagTag");

    expect([...READ_ONLY_FH_GLOBALS].sort()).toEqual([...new Set(expected)].sort());
  });
});

describe("findDisallowedLuaNames: fhu", () => {
  const withFhu = (body: string) =>
    `fhInitialise(8)\nlocal fhu = require("fhUtils")\nfunction FH_GetSmartFolderData(tblRecs)\n${body}\nreturn {}\nend`;

  it("allows require('fhUtils') and the fhu methods run_lua's sandbox passes through", () => {
    const script = withFhu(`local n = fhu.stripCommas("a, b"); local x = fhu.getFamilyGroup and 1; local m = fhu:anyOtherMethod(1, 2)`);
    expect(findDisallowedLuaNames(script)).toEqual([]);
  });

  it("allows the module under another local name", () => {
    const script = `fhInitialise(8)\nlocal U = require 'fhUtils'\nfunction FH_GetSmartFolderData(t) return U.someReader(t) end`;
    expect(findDisallowedLuaNames(script)).toEqual([]);
  });

  it.each(["createIndi", "addWitness", "createUpdateItem", "getParam", "pickIndividualPrompt", "yes", "saveOptions", "loadOptions"])(
    "refuses fhu.%s, as the sandbox does",
    (method) => {
      expect(findDisallowedLuaNames(withFhu(`fhu.${method}(1)`))).toEqual([`fhu.${method}`]);
    },
  );

  it("refuses fhu.stripCommas only when given its prompt arguments", () => {
    expect(findDisallowedLuaNames(withFhu(`fhu.stripCommas("a", "Sure?")`))).toEqual(["fhu.stripCommas"]);
    expect(findDisallowedLuaNames(withFhu(`local p = fhNewItemPtr(); fhu.stripCommas(fhGetValueAsText(p))`))).toEqual([]);
  });

  it("refuses other ways of reaching a refused method", () => {
    expect(findDisallowedLuaNames(withFhu(`local f = fhu["createIndi"]`)).length).toBeGreaterThan(0);
    expect(findDisallowedLuaNames(withFhu(`local g = fhu; g.createIndi()`)).length).toBeGreaterThan(0);
    expect(findDisallowedLuaNames(withFhu(`local U = require("fhUtils"); U.createIndi()`))).toEqual(["fhu.createIndi"]);
  });

  it("still refuses requiring any other module", () => {
    expect(findDisallowedLuaNames(withFhu(`local i = require("iuplua")`))).toEqual(["require"]);
  });
});

describe("FHU_REFUSED_METHODS", () => {
  it("matches the write and unsupported methods in bridge/sandbox.lua", () => {
    const lua = readFileSync(new URL("../../bridge/sandbox.lua", import.meta.url), "utf8");
    const writes = /FHU_WRITE_METHOD_NAMES = \{([\s\S]*?)\n\}/.exec(lua)?.[1] ?? "";
    const unsupported = /FHU_UNSUPPORTED_REASONS = \{([\s\S]*?)\n\}/.exec(lua)?.[1] ?? "";
    const expected = [
      ...writes.matchAll(/'(\w+)'/g),
      ...unsupported.matchAll(/^\s*(\w+)\s*=\s*'/gm),
    ].map((m) => m[1]);

    expect([...FHU_REFUSED_METHODS].sort()).toEqual([...new Set(expected)].sort());
  });
});
