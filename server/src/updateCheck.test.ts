import { describe, expect, it } from "vitest";
import {
  AI_CONNECTOR_PAGE,
  getLatestVersion,
  isNewerVersion,
  parseLatestVersion,
  updateAvailableNote,
  updateCheckEnabled,
  UPDATE_CHECK_ENV,
  type UpdateCheckDeps,
  type UpdateCheckState,
} from "./updateCheck.js";

const DAY = 24 * 60 * 60 * 1000;

function fakeDeps(overrides: Partial<UpdateCheckDeps> & { state?: UpdateCheckState } = {}) {
  let state = overrides.state;
  let fetches = 0;
  const deps: UpdateCheckDeps = {
    enabled: true,
    now: () => 10 * DAY,
    fetchLatest: async () => ({ version: "2.5.0" }),
    readState: async () => state,
    writeState: async (s) => {
      state = s;
    },
    ...overrides,
  };
  const wrappedFetch = deps.fetchLatest;
  deps.fetchLatest = () => {
    fetches++;
    return wrappedFetch();
  };
  return { deps, fetchCount: () => fetches, state: () => state };
}

describe("isNewerVersion", () => {
  it("compares each part numerically", () => {
    expect(isNewerVersion("2.10.0", "2.9.9")).toBe(true);
    expect(isNewerVersion("3.0.0", "2.99.99")).toBe(true);
    expect(isNewerVersion("2.4.1", "2.4.0")).toBe(true);
  });
  it("is false for equal or older versions", () => {
    expect(isNewerVersion("2.4.0", "2.4.0")).toBe(false);
    expect(isNewerVersion("2.3.9", "2.4.0")).toBe(false);
  });
  it("treats a pre-release as older than its release, so a beta is told about the final version", () => {
    expect(isNewerVersion("2.9.0", "2.9.0-beta.1")).toBe(true);
    expect(isNewerVersion("2.9.1", "2.9.0-beta.1")).toBe(true);
    expect(isNewerVersion("2.8.0", "2.9.0-beta.1")).toBe(false);
    expect(isNewerVersion("2.9.0-beta.1", "2.9.0")).toBe(false);
    expect(isNewerVersion("2.9.0-beta.2", "2.9.0-beta.1")).toBe(false);
  });
  it("is false when either side is malformed", () => {
    expect(isNewerVersion("2.5", "2.4.0")).toBe(false);
    expect(isNewerVersion("2.5.0", "dev")).toBe(false);
  });
});

describe("parseLatestVersion", () => {
  it("reads the site's top-level version", () => {
    expect(parseLatestVersion({ version: "2.4.0", downloads: {} })).toBe("2.4.0");
  });
  it("is null when the downloads disagree (version null) or the body is malformed", () => {
    expect(parseLatestVersion({ version: null })).toBeNull();
    expect(parseLatestVersion({ version: "<b>2.4</b>" })).toBeNull();
    expect(parseLatestVersion("2.4.0")).toBeNull();
    expect(parseLatestVersion(null)).toBeNull();
  });
});

describe("updateCheckEnabled", () => {
  it("is on unless the setting is explicitly off", () => {
    expect(updateCheckEnabled({})).toBe(true);
    expect(updateCheckEnabled({ [UPDATE_CHECK_ENV]: "true" })).toBe(true);
    // Unsubstituted placeholder (setting missing) leaves the check on.
    expect(updateCheckEnabled({ [UPDATE_CHECK_ENV]: "${user_config.check_for_updates}" })).toBe(true);
    for (const off of ["false", "FALSE", "0", "no", "off"]) {
      expect(updateCheckEnabled({ [UPDATE_CHECK_ENV]: off })).toBe(false);
    }
  });
});

describe("getLatestVersion", () => {
  it("fetches and records the result when there is no earlier check", async () => {
    const f = fakeDeps();
    expect(await getLatestVersion(f.deps)).toBe("2.5.0");
    expect(f.fetchCount()).toBe(1);
    expect(f.state()).toEqual({ checkedAt: 10 * DAY, latestVersion: "2.5.0" });
  });

  it("uses the recorded result within 24 hours without fetching", async () => {
    const f = fakeDeps({ state: { checkedAt: 10 * DAY - (DAY - 1), latestVersion: "2.4.9" } });
    expect(await getLatestVersion(f.deps)).toBe("2.4.9");
    expect(f.fetchCount()).toBe(0);
  });

  it("fetches again once 24 hours have passed", async () => {
    const f = fakeDeps({ state: { checkedAt: 9 * DAY, latestVersion: "2.4.9" } });
    expect(await getLatestVersion(f.deps)).toBe("2.5.0");
    expect(f.fetchCount()).toBe(1);
  });

  it("fetches again if the recorded time is in the future (clock changed)", async () => {
    const f = fakeDeps({ state: { checkedAt: 11 * DAY, latestVersion: "2.4.9" } });
    expect(await getLatestVersion(f.deps)).toBe("2.5.0");
    expect(f.fetchCount()).toBe(1);
  });

  it("returns null on a failed fetch and waits a day before trying again", async () => {
    const f = fakeDeps({
      fetchLatest: async () => {
        throw new Error("offline");
      },
    });
    expect(await getLatestVersion(f.deps)).toBeNull();
    expect(f.state()).toEqual({ checkedAt: 10 * DAY, latestVersion: null });
    expect(await getLatestVersion(f.deps)).toBeNull();
    expect(f.fetchCount()).toBe(1);
  });

  it("does nothing when disabled", async () => {
    const f = fakeDeps({ enabled: false });
    expect(await getLatestVersion(f.deps)).toBeNull();
    expect(f.fetchCount()).toBe(0);
    expect(f.state()).toBeUndefined();
  });

  it("never throws, even if the state file can't be read or written", async () => {
    const f = fakeDeps({
      readState: async () => {
        throw new Error("EACCES");
      },
    });
    expect(await getLatestVersion(f.deps)).toBeNull();

    const g = fakeDeps({
      writeState: async () => {
        throw new Error("EROFS");
      },
    });
    expect(await getLatestVersion(g.deps)).toBe("2.5.0");
  });
});

describe("updateAvailableNote", () => {
  it("is null when nothing newer is known", () => {
    expect(updateAvailableNote(null, "2.4.0", "2.4.0")).toBeNull();
    expect(updateAvailableNote("2.4.0", "2.4.0", "2.4.0")).toBeNull();
    expect(updateAvailableNote("2.4.0", "2.4.0", null)).toBeNull();
  });

  it("names the new version, the page, and both downloads", () => {
    const note = updateAvailableNote("2.5.0", "2.4.0", "2.4.0");
    expect(note).toContain("2.5.0");
    expect(note).toContain("installed: version 2.4.0");
    expect(note).toContain(AI_CONNECTOR_PAGE);
    expect(note).toContain(".fh_lua");
    expect(note).toContain(".mcpb");
    expect(note).toContain("Check for updates");
  });

  it("fires when only the Bridge is behind, naming both installed versions", () => {
    const note = updateAvailableNote("2.5.0", "2.5.0", "2.4.0");
    expect(note).toContain("Family Historian Bridge 2.5.0, AI Connector 2.4.0");
  });
});
