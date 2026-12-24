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
      assistants: [me, codex].map((a) => ({ ...a, baseName: null })),
      reservation: { ...reservation, baseName: null },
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

// The AI Connector leaves a restarted assistant's old process (same name) out of its status
// once the new one has made a request; only this process's first call needs the server's rule.
describe("this client's first call, before the AI Connector has seen it", () => {
  const oldMe = { id: "old", name: "Claude", baseName: "Claude", lastSeenSeconds: 45, holdsReservation: false };

  it("leaves out a client with this one's own name, its predecessor", () => {
    const first = parsePresence(reply({ assistants: [oldMe, codex] }))!;
    expect(otherAssistants(first, ME, "Claude").map((a) => a.name)).toEqual(["Codex"]);
    expect(presenceNote(first, ME, "read-write", "Claude")).toContain("Codex is also connected");
    expect(presenceNote(first, ME, "read-write", "Claude")).not.toContain("Claude is");
  });

  it("does not count a reservation the same-name client holds as this one's: only its token hands it over", () => {
    const first = parsePresence(
      reply({
        assistants: [{ ...oldMe, holdsReservation: true }, codex],
        reservation: { id: oldMe.id, name: "Claude", job: "fix places", startedAt: "14:02", automatic: false, secondsLeft: 250 },
      }),
    )!;
    expect(presenceFor(first, ME, "Claude").reservation).toMatchObject({ id: oldMe.id, job: "fix places" });
    expect(otherAssistants(first, ME, "Claude").map((a) => a.name)).toEqual(["Claude", "Codex"]);
    const note = presenceNote(first, ME, "read-write", "Claude")!;
    expect(note).toContain("Claude holds writing");
    expect(note).toContain('"reservation" token');
  });

  it("tells a restarted assistant who holds writing even when the holder is the only other client", () => {
    const first = parsePresence(
      reply({
        assistants: [{ ...oldMe, name: "Claude (2)", holdsReservation: true }],
        reservation: {
          id: oldMe.id, name: "Claude (2)", baseName: "Claude", job: "fix places", startedAt: "14:02", automatic: false, secondsLeft: 250,
        },
      }),
    )!;
    const note = presenceNote(first, ME, "read-write", "Claude")!;
    expect(note).toContain("Claude (2) holds writing");
    expect(note).toContain('"reservation" token');
  });

  it("once the AI Connector lists this client, takes its list as it is", () => {
    const later = parsePresence(reply({ assistants: [oldMe, { ...me, baseName: "Claude", firstSeenSeconds: 30 }, codex] }))!;
    expect(otherAssistants(later, ME, "Claude").map((a) => a.name)).toEqual(["Claude", "Codex"]);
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
