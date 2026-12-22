import fs from "node:fs/promises";

// Site plugin `fh-ai-connector-latest` (family-historian-8-wordpress repo) reading Download
// Monitor, so it only reports a release once both downloads are on the AI Connector page.
export const UPDATE_CHECK_URL =
  "https://www.family-historian.co.uk/wp-json/fh-ai-connector/v1/latest";
export const AI_CONNECTOR_PAGE = "https://www.family-historian.co.uk/ai-connector";
// The AI Connector's own update button. Older plugins don't have it, so every message
// using this also keeps the manual download route.
export const UPDATE_BUTTON_STEPS =
  "In Family Historian, open the AI Connector, click Stop, then click Check for updates (under Updates)";

// `.mcpb` user_config `check_for_updates` arrives here as the string "false" when unticked.
export const UPDATE_CHECK_ENV = "FH_AI_CONNECTOR_UPDATE_CHECK";

const CHECK_INTERVAL_MS = 24 * 60 * 60 * 1000;
const FETCH_TIMEOUT_MS = 3000;

export interface UpdateCheckState {
  checkedAt: number;
  // null when the last check failed or the site reported no consistent version.
  latestVersion: string | null;
}

export interface UpdateCheckDeps {
  enabled: boolean;
  now: () => number;
  // Resolves to the parsed JSON body; rejects on network error, timeout or non-200.
  fetchLatest: () => Promise<unknown>;
  readState: () => Promise<UpdateCheckState | undefined>;
  writeState: (state: UpdateCheckState) => Promise<void>;
}

export function updateCheckEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  const value = env[UPDATE_CHECK_ENV]?.trim().toLowerCase();
  return !(value === "false" || value === "0" || value === "no" || value === "off");
}

export function makeDefaultUpdateCheckDeps(stateFilePath: string, userAgent: string): UpdateCheckDeps {
  return {
    enabled: updateCheckEnabled(),
    now: () => Date.now(),
    fetchLatest: async () => {
      const response = await fetch(UPDATE_CHECK_URL, {
        headers: { Accept: "application/json", "User-Agent": userAgent },
        signal: AbortSignal.timeout(FETCH_TIMEOUT_MS),
      });
      if (response.status !== 200) throw new Error(`HTTP ${response.status}`);
      return (await response.json()) as unknown;
    },
    readState: async () => {
      try {
        return JSON.parse(await fs.readFile(stateFilePath, "utf8")) as UpdateCheckState;
      } catch {
        return undefined;
      }
    },
    writeState: async (state) => {
      await fs.writeFile(stateFilePath, JSON.stringify(state, null, 2));
    },
  };
}

const VERSION_PATTERN = /^\d+\.\d+\.\d+$/;

/** `version` from the site's response, or null if absent, null (downloads disagree) or malformed. */
export function parseLatestVersion(body: unknown): string | null {
  if (typeof body !== "object" || body === null) return null;
  const version = (body as { version?: unknown }).version;
  return typeof version === "string" && VERSION_PATTERN.test(version) ? version : null;
}

const RELEASE_OR_PRE_RELEASE = /^(\d+)\.(\d+)\.(\d+)(-[0-9A-Za-z.-]+)?$/;

/**
 * True if `a` is a strictly newer x.y.z than `b`; false if either is malformed. Either may
 * carry a pre-release suffix ("2.9.0-beta.1"): a release is newer than its own pre-releases,
 * which aren't ordered among themselves.
 */
export function isNewerVersion(a: string, b: string): boolean {
  const ma = RELEASE_OR_PRE_RELEASE.exec(a);
  const mb = RELEASE_OR_PRE_RELEASE.exec(b);
  if (!ma || !mb) return false;
  for (let i = 1; i <= 3; i++) {
    if (Number(ma[i]) !== Number(mb[i])) return Number(ma[i]) > Number(mb[i]);
  }
  return ma[4] === undefined && mb[4] !== undefined;
}

/**
 * Latest released version, fetched at most once per 24h (a failed fetch also waits 24h, so
 * an offline machine doesn't pay the timeout on every call). Never throws.
 */
export async function getLatestVersion(deps: UpdateCheckDeps): Promise<string | null> {
  if (!deps.enabled) return null;
  try {
    const state = await deps.readState();
    const now = deps.now();
    if (state && now - state.checkedAt >= 0 && now - state.checkedAt < CHECK_INTERVAL_MS) {
      return state.latestVersion;
    }

    let latestVersion: string | null = null;
    try {
      latestVersion = parseLatestVersion(await deps.fetchLatest());
    } catch {
      latestVersion = null;
    }
    await deps.writeState({ checkedAt: now, latestVersion }).catch(() => undefined);
    return latestVersion;
  } catch {
    return null;
  }
}

/**
 * Note for describe_project when `latest` is newer than the server or the Bridge
 * (`bridgeVersion` null when unknown). Null when up to date or `latest` is null.
 */
export function updateAvailableNote(
  latest: string | null,
  serverVersion: string,
  bridgeVersion: string | null,
): string | null {
  if (!latest) return null;

  const serverOld = isNewerVersion(latest, serverVersion);
  const bridgeOld = bridgeVersion !== null && isNewerVersion(latest, bridgeVersion);
  if (!serverOld && !bridgeOld) return null;

  const installed =
    bridgeVersion && bridgeVersion !== serverVersion
      ? `Family Historian Bridge ${serverVersion}, AI Connector ${bridgeVersion}`
      : `version ${serverVersion}`;
  return (
    `Update available: AI Connector ${latest} is on ${AI_CONNECTOR_PAGE} ` +
    `(installed: ${installed}). ${UPDATE_BUTTON_STEPS}: it installs both parts. ` +
    `If that button isn't there, take both downloads from that page: the AI Connector ` +
    `(.fh_lua) for Family Historian and the Family Historian Bridge (.mcpb) for Claude Desktop. ` +
    `After installing both, restart Claude Desktop and reopen the AI Connector in Family Historian.`
  );
}
