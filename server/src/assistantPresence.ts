// Other assistants on the same AI Connector Session, and its write reservation, as the
// Bridge's VERSION reply reports them (bridge/writeReservation.lua's status()).

export interface AssistantInfo {
  id: string;
  name: string;
  /** The name without the AI Connector's " (2)" numbering; null from a Bridge that doesn't send it. */
  baseName: string | null;
  lastSeenSeconds: number;
  /** Seconds since its first request this Session; null from a Bridge that doesn't send it. */
  holdsReservation: boolean;
}

export interface ReservationInfo {
  id: string;
  name: string;
  /** The holder's name without the " (2)" numbering; null from a Bridge that doesn't send it. */
  baseName: string | null;
  job: string;
  /** HH:MM, the AI Connector's local time. */
  startedAt: string;
  /** An automatic hold, given to the assistant already mid-job when another joined. */
  automatic: boolean;
  /** Seconds until the reservation ends if its holder stays silent. */
  secondsLeft: number;
}

export interface Presence {
  assistants: AssistantInfo[];
  reservation: ReservationInfo | null;
}

/** What describe_project and write_reservation report about each other assistant. */
export interface OtherAssistant {
  name: string;
  lastSeenSeconds: number;
  holdsReservation: boolean;
  job: string | null;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function asAssistant(value: unknown): AssistantInfo | null {
  if (!isRecord(value) || typeof value.id !== "string" || typeof value.name !== "string") return null;
  return {
    id: value.id,
    name: value.name,
    baseName: typeof value.baseName === "string" ? value.baseName : null,
    lastSeenSeconds: typeof value.lastSeenSeconds === "number" ? value.lastSeenSeconds : 0,
    holdsReservation: value.holdsReservation === true,
  };
}

function asReservation(value: unknown): ReservationInfo | null {
  if (!isRecord(value) || typeof value.id !== "string" || typeof value.name !== "string") return null;
  return {
    id: value.id,
    name: value.name,
    baseName: typeof value.baseName === "string" ? value.baseName : null,
    job: typeof value.job === "string" ? value.job : "",
    startedAt: typeof value.startedAt === "string" ? value.startedAt : "",
    automatic: value.automatic === true,
    secondsLeft: typeof value.secondsLeft === "number" ? value.secondsLeft : 0,
  };
}

/**
 * The presence fields of a raw VERSION reply, or null when the Bridge doesn't track clients
 * (no `clients: true`). Lua encodes an empty list as `{}`, read here as no assistants.
 */
export function parsePresence(raw: string): Presence | null {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return null;
  }
  if (!isRecord(parsed) || parsed.clients !== true) return null;
  const list = Array.isArray(parsed.assistants) ? parsed.assistants : [];
  return {
    assistants: list.map(asAssistant).filter((a): a is AssistantInfo => a !== null),
    reservation: asReservation(parsed.reservation),
  };
}

/**
 * presence as client ownId should see it. The AI Connector already leaves out a restarted
 * assistant's old process once the new one has made a request (bridge/writeReservation.lua's
 * successor rule); before that, on ownId's first call, every client named ownName is taken to
 * be that old process and left out here, unless it holds the reservation: that stays its own
 * until a request carrying the reservation's token takes it over, so it stays listed.
 */
export function presenceFor(presence: Presence, ownId: string, ownName: string | null = null): Presence {
  const seen = presence.assistants.some((a) => a.id === ownId);
  const holderId = presence.reservation?.id ?? null;
  const isPredecessor = (a: AssistantInfo) =>
    !seen && ownName !== null && a.baseName === ownName && a.id !== holderId;
  return {
    assistants: presence.assistants.filter((a) => !isPredecessor(a)),
    reservation: presence.reservation,
  };
}

export function otherAssistants(presence: Presence, ownId: string, ownName: string | null = null): OtherAssistant[] {
  return presenceFor(presence, ownId, ownName).assistants
    .filter((a) => a.id !== ownId)
    .map((a) => ({
      name: a.name,
      lastSeenSeconds: a.lastSeenSeconds,
      holdsReservation: a.holdsReservation,
      job: a.holdsReservation && presence.reservation ? presence.reservation.job : null,
    }));
}

function joinNames(names: string[]): string {
  if (names.length <= 1) return names[0] ?? "";
  return `${names.slice(0, -1).join(", ")} and ${names[names.length - 1]}`;
}

function minutes(seconds: number): string {
  const n = Math.max(1, Math.ceil(seconds / 60));
  return `${n} minute${n === 1 ? "" : "s"}`;
}

/**
 * The line added to a tool result while other assistants are connected: who they are, who
 * holds writing, and what this assistant should do about it. Null with one assistant.
 */
export function presenceNote(
  seen: Presence,
  ownId: string,
  accessMode: string | null,
  ownName: string | null = null,
): string | null {
  const presence = presenceFor(seen, ownId, ownName);
  const others = presence.assistants.filter((a) => a.id !== ownId);
  const held = presence.reservation;
  // A holder the AI Connector no longer lists (an older AI Connector hid a predecessor) is still named.
  if (held && held.id !== ownId && !others.some((a) => a.id === held.id)) {
    others.push({ id: held.id, name: held.name, baseName: held.baseName, lastSeenSeconds: 0, holdsReservation: true });
  }
  if (others.length === 0) return null;
  const names = joinNames(others.map((a) => a.name));
  const verb = others.length === 1 ? "is" : "are";

  if (held && held.id === ownId) {
    const release = 'call write_reservation with action "release" as soon as this job is done, so the others can write.';
    return held.automatic
      ? `${names} has joined this project. You hold writing for your work in progress; ${release}`
      : `${names} ${verb} also connected to this project. Writing is reserved through your connection ("${held.job}"). If you reserved it, pass its "reservation" token on each write (without it your writes are refused), and ${release}`;
  }
  if (held) {
    const own = ownName !== null && (held.baseName ?? held.name) === ownName
      ? ` If you reserved it before a restart, pass its "reservation" token to take it back.`
      : "";
    return `${names} ${verb} also connected to this project. ${held.name} holds writing ("${held.job}", since ${held.startedAt}); it ends when ${held.name} releases it or within ${minutes(held.secondsLeft)} if ${held.name} goes quiet. You can still read; your writes and undo_commits are refused until then.${own}`;
  }
  if (accessMode !== "read-write") return `${names} ${verb} also connected to this project.`;
  return `${names} ${verb} also connected to this project. Writing needs the reservation: before writing, call write_reservation with action "reserve" and a short description of the job, and release it when done.`;
}
