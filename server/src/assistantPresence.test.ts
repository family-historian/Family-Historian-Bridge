import { describe, expect, it } from "vitest";
import { otherAssistants, parsePresence, presenceFor, presenceNote } from "./assistantPresence.js";

const ME = "me-1";

function reply(fields: Record<string, unknown>): string {
  return JSON.stringify({ version: "2.9.0", accessMode: "read-write", clients: true, ...fields });
}

const me = { id: ME, name: "Claude", lastSeenSeconds: 0, holdsReservation: false };
const codex = { id: "codex-1", name: "Codex", lastSeenSeconds: 12, holdsReservation: false };

describe("parsePresence", () => {
  it("is null for a Bridge that does not track clients", () => {
    expect(parsePresence(JSON.stringify({ version: "2.8.0" }))).toBeNull();
    expect(parsePresence("not json")).toBeNull();
  });

  it("reads the assistants and reservation, treating Lua's empty {} as no assistants", () => {
    expect(parsePresence(reply({ assistants: {} }))).toEqual({ assistants: [], reservation: null });
    const reservation = { id: "codex-1", name: "Codex", job: "fix places", startedAt: "14:02", automatic: false, secondsLeft: 280 };
    expect(parsePresence(reply({ assistants: [me, codex], reservation }))).toEqual({
      assistants: [me, codex].map((a) => ({ ...a, baseName: null, firstSeenSeconds: null })),
      reservation,
    });
  });
});

describe("otherAssistants", () => {
  it("lists every active assistant but this one, with the job of the one holding writing", () => {
    const presence = parsePresence(
      reply({
        assistants: [me, { ...codex, holdsReservation: true }],
        reservation: { id: "codex-1", name: "Codex", job: "fix places", startedAt: "14:02", automatic: false, secondsLeft: 200 },
      }),
    )!;
    expect(otherAssistants(presence, ME)).toEqual([
      { name: "Codex", lastSeenSeconds: 12, holdsReservation: true, job: "fix places" },
    ]);
  });
});

describe("a restarted assistant's silent predecessor (same name, no request since)", () => {
  const meNew = { id: ME, name: "Claude (2)", baseName: "Claude", lastSeenSeconds: 0, firstSeenSeconds: 30, holdsReservation: false };
  const oldMe = { id: "old", name: "Claude", baseName: "Claude", lastSeenSeconds: 45, firstSeenSeconds: 300, holdsReservation: true };
  const presence = parsePresence(
    reply({
      assistants: [oldMe, meNew],
      reservation: { id: "old", name: "Claude", job: "work in progress", startedAt: "14:00", automatic: true, secondsLeft: 75 },
    }),
  )!;

  it("is not listed or mentioned", () => {
    expect(otherAssistants(presence, ME)).toEqual([]);
    expect(presenceNote(presence, ME, "read-write")).toBeNull();
  });

  it("on this client's first call, before the AI Connector has seen it, a client with its own name is left out", () => {
    const first = parsePresence(reply({ assistants: [oldMe, codex] }))!;
    expect(otherAssistants(first, ME, "Claude").map((a) => a.name)).toEqual(["Codex"]);
    expect(presenceNote(first, ME, "read-write", "Claude")).toContain("Codex is also connected");
    expect(presenceNote(first, ME, "read-write", "Claude")).not.toContain("Claude is");
  });

  it("a reservation it holds counts as this client's: the AI Connector hands it over on this client's next request", () => {
    const first = parsePresence(
      reply({
        assistants: [{ ...oldMe, holdsReservation: true }, codex],
        reservation: { id: oldMe.id, name: "Claude", job: "fix places", startedAt: "14:02", automatic: false, secondsLeft: 250 },
      }),
    )!;
    expect(presenceFor(first, ME, "Claude").reservation).toMatchObject({ id: ME, job: "fix places" });
    expect(presenceNote(first, ME, "read-write", "Claude")).toContain('You hold writing ("fix places"');
  });

  it("is listed again once it has made a request since this one joined", () => {
    const back = parsePresence(reply({ assistants: [{ ...oldMe, lastSeenSeconds: 5, holdsReservation: false }, meNew] }))!;
    expect(otherAssistants(back, ME).map((a) => a.name)).toEqual(["Claude"]);
  });
});

describe("presenceNote", () => {
  it("says nothing with one assistant", () => {
    expect(presenceNote(parsePresence(reply({ assistants: [me] }))!, ME, "read-write")).toBeNull();
  });

  it("with nobody holding, tells the assistant to reserve before writing", () => {
    const note = presenceNote(parsePresence(reply({ assistants: [me, codex] }))!, ME, "read-write")!;
    expect(note).toContain("Codex is also connected to this project");
    expect(note).toContain("write_reservation");
  });

  it("in a read-only Session only says who else is connected", () => {
    const note = presenceNote(parsePresence(reply({ assistants: [me, codex] }))!, ME, "read-only")!;
    expect(note).toContain("Codex is also connected");
    expect(note).not.toContain("write_reservation");
  });

  it("tells the automatic holder another has joined and to release when done", () => {
    const presence = parsePresence(
      reply({
        assistants: [{ ...me, holdsReservation: true }, codex],
        reservation: { id: ME, name: "Claude", job: "work in progress", startedAt: "14:00", automatic: true, secondsLeft: 120 },
      }),
    )!;
    const note = presenceNote(presence, ME, "read-write")!;
    expect(note).toContain("Codex has joined");
    expect(note).toContain("You hold writing");
    expect(note).toContain('"release"');
  });

  it("tells a non-holder who holds writing, for what, and that it can still read", () => {
    const presence = parsePresence(
      reply({
        assistants: [me, { ...codex, holdsReservation: true }],
        reservation: { id: "codex-1", name: "Codex", job: "fix places", startedAt: "14:02", automatic: false, secondsLeft: 200 },
      }),
    )!;
    const note = presenceNote(presence, ME, "read-write")!;
    expect(note).toContain("Codex holds writing");
    expect(note).toContain("fix places");
    expect(note).toContain("14:02");
    expect(note).toContain("4 minutes");
    expect(note).toContain("can still read");
  });
});
