import { describe, expect, it } from "vitest";
import { CLIENT_ID } from "./clientIdentity.js";
import { SERVER_VERSION } from "./serverVersion.js";
import { handleWriteReservation, type WriteReservationDeps } from "./writeReservationTool.js";

function versionReply(fields: Record<string, unknown> = {}): string {
  return JSON.stringify({
    version: SERVER_VERSION,
    accessMode: "read-write",
    handshake: true,
    clients: true,
    assistants: [
      { id: CLIENT_ID, name: "Claude", lastSeenSeconds: 0, holdsReservation: false },
      { id: "other", name: "Codex", lastSeenSeconds: 8, holdsReservation: false },
    ],
    ...fields,
  });
}

function deps(reply: string, bridgeAnswer = '{"reserved":true,"job":"fix places","leaseSeconds":300}') {
  const sent: { verb: string; job?: string; options: unknown }[] = [];
  const d: WriteReservationDeps = {
    queryBridgeVersion: async () => reply,
    reserveOnBridge: async (job, options) => {
      sent.push({ verb: "reserve", job, options });
      return bridgeAnswer;
    },
    releaseOnBridge: async (options) => {
      sent.push({ verb: "release", options });
      return bridgeAnswer;
    },
  };
  return { d, sent };
}

const text = (r: { content: unknown[] }) => (r.content[0] as { text: string }).text;

describe("write_reservation", () => {
  it("reserve sends the job with this client's id and name, and reports the reservation", async () => {
    const { d, sent } = deps(versionReply());
    const result = await handleWriteReservation({ action: "reserve", job: "fix places" }, d, "Claude");
    expect(sent).toEqual([
      { verb: "reserve", job: "fix places", options: { handshake: true, client: { id: CLIENT_ID, name: "Claude" } } },
    ]);
    expect(result.isError).toBeFalsy();
    expect(JSON.parse(text(result))).toMatchObject({ reserved: true, job: "fix places" });
    expect(text(result)).not.toContain("Writing needs the reservation");
  });

  it("reserve without a job is refused before reaching the AI Connector", async () => {
    const { d, sent } = deps(versionReply());
    const result = await handleWriteReservation({ action: "reserve" }, d, "Claude");
    expect(result.isError).toBe(true);
    expect(text(result)).toContain("job");
    expect(sent).toEqual([]);
  });

  it("passes on the AI Connector's refusal, naming the holder", async () => {
    const { d } = deps(versionReply(), '{"error":"Writing is reserved by Codex for \\"x\\" (since 14:02)."}');
    const result = await handleWriteReservation({ action: "reserve", job: "fix places" }, d, "Claude");
    expect(result.isError).toBe(true);
    expect(text(result)).toContain("Writing is reserved by Codex");
  });

  it("release sends RELEASE for this client", async () => {
    const { d, sent } = deps(versionReply(), '{"released":true,"job":"fix places"}');
    const result = await handleWriteReservation({ action: "release" }, d, "Claude");
    expect(sent.map((s) => s.verb)).toEqual(["release"]);
    expect(JSON.parse(text(result))).toMatchObject({ released: true });
  });

  it("status reports the other assistants and who holds writing, without a request of its own", async () => {
    const reply = versionReply({
      assistants: [
        { id: CLIENT_ID, name: "Claude", lastSeenSeconds: 0, holdsReservation: false },
        { id: "other", name: "Codex", lastSeenSeconds: 8, holdsReservation: true },
      ],
      reservation: { id: "other", name: "Codex", job: "fix places", startedAt: "14:02", automatic: false, secondsLeft: 250 },
    });
    const { d, sent } = deps(reply);
    const result = await handleWriteReservation({ action: "status" }, d, "Claude");
    expect(sent).toEqual([]);
    expect(JSON.parse(text(result).split("\n\n")[0])).toEqual({
      accessMode: "read-write",
      otherAssistants: [{ name: "Codex", lastSeenSeconds: 8, holdsReservation: true, job: "fix places" }],
      writeReservation: { holder: "Codex", youHold: false, job: "fix places", startedAt: "14:02", automatic: false, secondsLeft: 250 },
    });
    expect(text(result)).toContain("Codex holds writing");
  });

  describe("with an AI Connector that takes reservation tokens", () => {
    const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

    it("reserve sends a new token, returns the one the AI Connector stored, and says to pass it", async () => {
      const { d, sent } = deps(
        versionReply({ reservationTokens: true }),
        '{"reserved":true,"job":"fix places","leaseSeconds":300,"reservation":"stored-tok"}',
      );
      const result = await handleWriteReservation({ action: "reserve", job: "fix places" }, d, "Claude");
      expect((sent[0]!.options as { reservation?: string }).reservation).toMatch(UUID);
      expect(JSON.parse(text(result).split("\n\n")[0]!)).toMatchObject({ reserved: true, reservation: "stored-tok" });
      expect(text(result)).toContain('"reservation": "stored-tok"');
      expect(text(result)).toContain("run_lua");
    });

    it("reserve again with the token sends that token", async () => {
      const { d, sent } = deps(versionReply({ reservationTokens: true }));
      await handleWriteReservation({ action: "reserve", job: "fix places", reservation: "my-tok" }, d, "Claude");
      expect((sent[0]!.options as { reservation?: string }).reservation).toBe("my-tok");
    });

    it("release sends the token", async () => {
      const { d, sent } = deps(versionReply({ reservationTokens: true }), '{"released":true,"job":"fix places"}');
      await handleWriteReservation({ action: "release", reservation: "my-tok" }, d, "Claude");
      expect((sent[0]!.options as { reservation?: string }).reservation).toBe("my-tok");
    });

    it("reserve and release both say to keep the token for undo_commits", async () => {
      const reserved = deps(versionReply({ reservationTokens: true }),
        '{"reserved":true,"job":"fix places","leaseSeconds":300,"reservation":"stored-tok"}');
      const r1 = await handleWriteReservation({ action: "reserve", job: "fix places" }, reserved.d, "Claude");
      expect(text(r1)).toMatch(/after releasing.*undo_commits/s);
      const released = deps(versionReply({ reservationTokens: true }), '{"released":true,"job":"fix places"}');
      const r2 = await handleWriteReservation({ action: "release", reservation: "my-tok" }, released.d, "Claude");
      expect(JSON.parse(text(r2).split("\n\n")[0]!)).toMatchObject({ released: true });
      expect(text(r2)).toContain('"reservation": "my-tok"');
      expect(text(r2)).toContain("undo_commits");
    });
  });

  it("sends no token to an AI Connector that does not take them", async () => {
    const { d, sent } = deps(versionReply());
    await handleWriteReservation({ action: "release", reservation: "my-tok" }, d, "Claude");
    expect((sent[0]!.options as { reservation?: string }).reservation).toBeUndefined();
  });

  it("tells the agent when the AI Connector predates write reservations", async () => {
    const { d, sent } = deps(JSON.stringify({ version: SERVER_VERSION, handshake: true }));
    const result = await handleWriteReservation({ action: "reserve", job: "x" }, d, "Claude");
    expect(result.isError).toBe(true);
    expect(text(result)).toContain("does not support write reservations");
    expect(sent).toEqual([]);
  });
});
