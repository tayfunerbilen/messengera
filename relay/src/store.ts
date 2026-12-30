import { Database } from "bun:sqlite";
import { createHash, randomBytes, randomUUID, timingSafeEqual } from "node:crypto";
import { existsSync, mkdirSync, readdirSync, renameSync, rmSync } from "node:fs";
import { open } from "node:fs/promises";
import { join } from "node:path";
import type { Limits } from "./relay";

export type Role = "mac" | "phone";

export interface Envelope {
  id: string;
  from: Role;
  expiresAt: number;
}

interface Room {
  mac_hash: Uint8Array;
  phone_hash: Uint8Array | null;
  code_hash: Uint8Array | null;
  code_expires: number;
}

export const newToken = () => randomBytes(32).toString("base64url");
export const sha256 = (s: string) => createHash("sha256").update(s).digest();
export const sameHash = (a: Uint8Array | null | undefined, b: Uint8Array) =>
  !!a && a.length === b.length && timingSafeEqual(a, b);

/** Everything that must survive a restart. Callers validate room and blob ids: they become file names. */
export class Store {
  private db: Database;
  private blobRoot: string;
  /** Blobs being written now, so that two uploads of one id cannot both succeed. */
  private uploading = new Set<string>();
  private isClosed = false;

  constructor(dataDir: string, private limits: Limits, private now: () => number) {
    this.blobRoot = join(dataDir, "blobs");
    mkdirSync(this.blobRoot, { recursive: true, mode: 0o700 });
    this.db = new Database(join(dataDir, "relay.sqlite"), { create: true, strict: true });
    this.db.run("PRAGMA busy_timeout = 5000");
    // Live sockets exist only in this process, so a second one on the same data would lose messages. Keep it out.
    this.db.run("PRAGMA locking_mode = EXCLUSIVE");
    this.db.run("PRAGMA auto_vacuum = INCREMENTAL");
    this.db.run("PRAGMA journal_mode = WAL");
    // `sent` promises that the envelope is on disk, also after a power cut.
    this.db.run("PRAGMA synchronous = FULL");
    this.db.run(`
      CREATE TABLE IF NOT EXISTS rooms (
        id TEXT PRIMARY KEY,
        mac_hash BLOB NOT NULL,
        phone_hash BLOB,
        code_hash BLOB,
        code_expires INTEGER NOT NULL
      );
      -- AUTOINCREMENT: a cursor is never reused, also after a restart.
      CREATE TABLE IF NOT EXISTS envelopes (
        cursor INTEGER PRIMARY KEY AUTOINCREMENT,
        room TEXT NOT NULL,
        recipient TEXT NOT NULL,
        expires INTEGER NOT NULL,
        json TEXT NOT NULL
      );
      CREATE INDEX IF NOT EXISTS envelopes_queue ON envelopes (room, recipient, cursor);
      CREATE INDEX IF NOT EXISTS envelopes_expiry ON envelopes (expires);
      CREATE TABLE IF NOT EXISTS seen (
        room TEXT NOT NULL,
        sender TEXT NOT NULL,
        id TEXT NOT NULL,
        at INTEGER NOT NULL,
        PRIMARY KEY (room, sender, id)
      ) WITHOUT ROWID;
      CREATE INDEX IF NOT EXISTS seen_age ON seen (at);
      CREATE TABLE IF NOT EXISTS blobs (
        room TEXT NOT NULL,
        id TEXT NOT NULL,
        size INTEGER NOT NULL,
        expires INTEGER NOT NULL,
        PRIMARY KEY (room, id)
      ) WITHOUT ROWID;
      CREATE INDEX IF NOT EXISTS blobs_expiry ON blobs (expires);
    `);
    this.removeOrphanFiles();
    this.cleanup();
  }

  isHealthy(): boolean {
    return !!this.db.query("SELECT 1").get();
  }

  // Rooms and tokens

  createRoom() {
    const room = randomUUID(), macToken = newToken(), code = newToken();
    this.db.query("INSERT INTO rooms (id, mac_hash, code_hash, code_expires) VALUES (?, ?, ?, ?)")
      .run(room, sha256(macToken), sha256(code), this.now() + this.limits.codeTtlMs);
    return { room, macToken, code };
  }

  private room(id: string) {
    return this.db.query<Room, [string]>("SELECT mac_hash, phone_hash, code_hash, code_expires FROM rooms WHERE id = ?").get(id);
  }

  /** Everything of a room, for good. */
  deleteRoom(room: string) {
    rmSync(join(this.blobRoot, room), { recursive: true, force: true });
    this.db.transaction(() => {
      for (const table of ["envelopes", "seen", "blobs"]) this.db.query(`DELETE FROM ${table} WHERE room = ?`).run(room);
      this.db.query("DELETE FROM rooms WHERE id = ?").run(room);
    }).immediate();
  }

  roleOf(roomId: string, token: string): Role | null {
    const room = this.room(roomId);
    if (!room) return null;
    const hash = sha256(token);
    if (sameHash(room.mac_hash, hash)) return "mac";
    return sameHash(room.phone_hash, hash) ? "phone" : null;
  }

  isToken(roomId: string, role: Role, hash: Uint8Array): boolean {
    const room = this.room(roomId);
    return sameHash(role === "mac" ? room?.mac_hash : room?.phone_hash, hash);
  }

  newCode(room: string): string {
    const code = newToken();
    this.db.query("UPDATE rooms SET code_hash = ?, code_expires = ? WHERE id = ?")
      .run(sha256(code), this.now() + this.limits.codeTtlMs, room);
    return code;
  }

  /** Spends the code and hands the phone's place in the room to a new token. Null when the code is wrong or old. */
  claim(roomId: string, code: string): string | null {
    return this.db.transaction(() => {
      const room = this.room(roomId);
      if (!room || room.code_expires <= this.now() || !sameHash(room.code_hash, sha256(code))) return null;
      const phoneToken = newToken();
      this.db.query("UPDATE rooms SET phone_hash = ?, code_hash = NULL WHERE id = ?").run(sha256(phoneToken), roomId);
      this.db.query("DELETE FROM envelopes WHERE room = ?").run(roomId);
      return phoneToken;
    }).immediate();
  }

  // Envelopes

  /** `json` is the envelope exactly as it will be delivered. */
  addEnvelope(room: string, env: Envelope, json: string): "stored" | "known" | "full" {
    return this.db.transaction(() => {
      const now = this.now();
      if (this.db.query("SELECT 1 FROM seen WHERE room = ? AND sender = ? AND id = ?").get(room, env.from, env.id)) return "known";
      const expires = Math.min(env.expiresAt, now + this.limits.envelopeTtlMs);
      if (expires > now) {
        const { n } = this.db.query<{ n: number }, [string, number]>(
          "SELECT COUNT(*) AS n FROM envelopes WHERE room = ? AND expires > ?").get(room, now)!;
        if (n >= this.limits.queuedEnvelopes) return "full";
        this.db.query("INSERT INTO envelopes (room, recipient, expires, json) VALUES (?, ?, ?, ?)")
          .run(room, env.from === "mac" ? "phone" : "mac", expires, json);
      }
      this.db.query("INSERT INTO seen (room, sender, id, at) VALUES (?, ?, ?, ?)").run(room, env.from, env.id, now);
      return "stored";
    }).immediate();
  }

  nextEnvelopes(room: string, recipient: Role, after: number, count: number) {
    return this.db.query<{ cursor: number; json: string }, [string, string, number, number, number]>(
      "SELECT cursor, json FROM envelopes WHERE room = ? AND recipient = ? AND cursor > ? AND expires > ? ORDER BY cursor LIMIT ?")
      .all(room, recipient, after, this.now(), count);
  }

  acknowledge(room: string, recipient: Role, upTo: number) {
    this.db.query("DELETE FROM envelopes WHERE room = ? AND recipient = ? AND cursor <= ?").run(room, recipient, upTo);
  }

  // Blobs

  private blobPath(room: string, id: string) {
    return join(this.blobRoot, room, id);
  }

  /** Removes the oldest blobs of the room until `size` more bytes fit. All blobs live equally long, so `expires` is their age. */
  private makeSpace(room: string, size: number) {
    let { used } = this.db.query<{ used: number }, [string]>(
      "SELECT COALESCE(SUM(size), 0) AS used FROM blobs WHERE room = ?").get(room)!;
    while (used + size > this.limits.roomBlobBytes) {
      const oldest = this.db.query<{ id: string; size: number }, [string]>(
        "SELECT id, size FROM blobs WHERE room = ? ORDER BY expires LIMIT 1").get(room);
      if (!oldest) return;
      this.deleteBlob(room, oldest.id);
      used -= oldest.size;
    }
  }

  /** `read` is called only when the blob is welcome. The blob exists only once it is complete on disk. */
  async putBlob(room: string, id: string, declaredSize: number, read: () => Promise<Uint8Array>): Promise<"stored" | "exists" | "full"> {
    const key = `${room}/${id}`;
    if (this.uploading.has(key) || this.db.query("SELECT 1 FROM blobs WHERE room = ? AND id = ?").get(room, id)) return "exists";
    if (declaredSize > this.limits.roomBlobBytes) return "full";

    this.uploading.add(key);
    const path = this.blobPath(room, id), partial = `${path}.part`;
    try {
      const bytes = await read();
      mkdirSync(join(this.blobRoot, room), { recursive: true, mode: 0o700 });
      const file = await open(partial, "w", 0o600);
      try {
        await file.writeFile(bytes);
        await file.sync();
      } finally {
        await file.close();
      }
      // No await from here to the insert: parallel uploads cannot exceed the limit together.
      if (this.isClosed) throw new Error("shutting down");
      if (!this.room(room)) throw new Error("room was deleted");
      this.makeSpace(room, bytes.byteLength);
      renameSync(partial, path);
      this.db.query("INSERT INTO blobs (room, id, size, expires) VALUES (?, ?, ?, ?)")
        .run(room, id, bytes.byteLength, this.now() + this.limits.blobTtlMs);
      return "stored";
    } finally {
      rmSync(partial, { force: true });
      this.uploading.delete(key);
    }
  }

  /** Path of a complete, unexpired blob. */
  findBlob(room: string, id: string): string | null {
    const row = this.db.query("SELECT 1 FROM blobs WHERE room = ? AND id = ? AND expires > ?").get(room, id, this.now());
    const path = this.blobPath(room, id);
    return row && existsSync(path) ? path : null;
  }

  deleteBlob(room: string, id: string) {
    // File first: if we stop in between, the row still leads the cleanup here.
    rmSync(this.blobPath(room, id), { force: true });
    this.db.query("DELETE FROM blobs WHERE room = ? AND id = ?").run(room, id);
  }

  // Housekeeping

  cleanup() {
    const now = this.now();
    this.db.query("DELETE FROM envelopes WHERE expires <= ?").run(now);
    this.db.query("DELETE FROM seen WHERE at <= ?").run(now - this.limits.envelopeTtlMs);
    this.db.query("UPDATE rooms SET code_hash = NULL WHERE code_hash IS NOT NULL AND code_expires <= ?").run(now);
    for (const b of this.db.query<{ room: string; id: string }, [number]>("SELECT room, id FROM blobs WHERE expires <= ?").all(now)) {
      this.deleteBlob(b.room, b.id);
    }
    this.db.run("PRAGMA incremental_vacuum");
  }

  /** Files left by an upload that a crash interrupted. */
  private removeOrphanFiles() {
    const row = this.db.query("SELECT 1 FROM blobs WHERE room = ? AND id = ?");
    for (const room of readdirSync(this.blobRoot, { withFileTypes: true })) {
      if (!room.isDirectory()) continue;
      for (const id of readdirSync(join(this.blobRoot, room.name))) {
        if (!row.get(room.name, id)) rmSync(join(this.blobRoot, room.name, id), { force: true });
      }
    }
  }

  close() {
    if (this.isClosed) return;
    this.isClosed = true;
    this.db.run("PRAGMA wal_checkpoint(TRUNCATE)");
    this.db.close();
  }
}
