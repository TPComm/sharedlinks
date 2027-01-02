import { Database } from "bun:sqlite";
import { afterEach, beforeEach, describe, expect, setSystemTime, test } from "bun:test";
import { existsSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { directChat, ensureDirectChat, openDatabase, VISIBLE_LINK } from "../../src/db.ts";
import { tempDir } from "./helpers.ts";

const ID = "7506136711311772958";
const ID2 = "7400000000000000001";
const POST = `https://www.tiktok.com/@/video/${ID}`;

// Schemas as earlier versions created them: the Python server's links table had no AUTOINCREMENT.
const LINKS_V0 = `CREATE TABLE links (id INTEGER PRIMARY KEY, url TEXT NOT NULL UNIQUE, platform TEXT NOT NULL, title TEXT,
  author TEXT, thumb_type TEXT, meta TEXT NOT NULL DEFAULT 'pending', note TEXT NOT NULL DEFAULT '', added_by TEXT NOT NULL,
  added_at REAL NOT NULL);`;
const LINKS_V2 = LINKS_V0.replace("id INTEGER PRIMARY KEY", "id INTEGER PRIMARY KEY AUTOINCREMENT");
const SEEN_REACTIONS = `
  CREATE TABLE seen (link_id INTEGER NOT NULL REFERENCES links(id) ON DELETE CASCADE, person TEXT NOT NULL,
    seen_at REAL NOT NULL, PRIMARY KEY (link_id, person));
  CREATE TABLE reactions (link_id INTEGER NOT NULL REFERENCES links(id) ON DELETE CASCADE, person TEXT NOT NULL,
    emoji TEXT NOT NULL, PRIMARY KEY (link_id, person));`;
const USERS_SESSIONS = `
  CREATE TABLE users (id TEXT PRIMARY KEY, email TEXT, name TEXT NOT NULL, avatar TEXT, created_at REAL NOT NULL);
  CREATE TABLE sessions (token_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at REAL NOT NULL, last_used REAL NOT NULL);`;

let tmp: ReturnType<typeof tempDir>;
beforeEach(() => {
  tmp = tempDir();
});
afterEach(() => {
  setSystemTime();
  tmp.cleanup();
});

function seed(sql: string) {
  const db = new Database(join(tmp.dir, "links.db"), { create: true });
  db.exec(`PRAGMA foreign_keys = OFF; ${sql}`);
  db.close();
}

const pragma = (db: Database, name: string) => Object.values(db.query(`PRAGMA ${name}`).get() as object)[0];
const linksSql = (db: Database) =>
  (db.query("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'links'").get() as { sql: string }).sql;
const urls = (db: Database) => (db.query("SELECT id, url FROM links ORDER BY id").all() as { id: number; url: string }[])
  .map((r) => [r.id, r.url]);
const addLink = (db: Database, url: string) =>
  Number(db.run("INSERT INTO links (group_id, url, platform, added_by, added_at) VALUES (1, ?, 'web', 'u', 1)", [url]).lastInsertRowid);

describe("openDatabase", () => {
  test("v30 adds an unknown build to existing sessions and preserves reported builds", () => {
    const previous = openDatabase(tmp.dir);
    previous.exec(`
      INSERT INTO users (id, name, created_at) VALUES ('u', 'Tester', 1);
      INSERT INTO sessions (token_hash, user_id, created_at, last_used) VALUES ('hash', 'u', 1, 1);
      ALTER TABLE sessions DROP COLUMN last_build;
      PRAGMA user_version = 29;
    `);
    previous.close();
    const db = openDatabase(tmp.dir);
    expect(pragma(db, "user_version")).toBe(31);
    expect(db.query("SELECT last_build FROM sessions WHERE token_hash = 'hash'").get()).toEqual({ last_build: null });
    db.exec("UPDATE sessions SET last_build = 12");
    db.close();
    const reopened = openDatabase(tmp.dir);
    expect(reopened.query("SELECT last_build FROM sessions WHERE token_hash = 'hash'").get()).toEqual({ last_build: 12 });
    reopened.close();
  });

  test("v23 leaves legacy reaction timestamps null and tolerates an existing column", () => {
    const db = openDatabase(tmp.dir);
    db.run("INSERT INTO users (id, name, created_at) VALUES ('u', 'U', 1)");
    const id = addLink(db, "https://example.com/reaction");
    db.run("INSERT INTO reactions (link_id, person, emoji) VALUES (?, 'u', '😂')", [id]);
    db.exec("ALTER TABLE reactions DROP COLUMN reacted_at; PRAGMA user_version = 22");
    db.close();
    const migrated = openDatabase(tmp.dir);
    expect(migrated.query("SELECT reacted_at FROM reactions").all()).toEqual([{ reacted_at: null }]);
    expect(pragma(migrated, "user_version")).toBe(31);
    migrated.exec("PRAGMA user_version = 22");
    migrated.close();
    const reopened = openDatabase(tmp.dir);
    expect(pragma(reopened, "user_version")).toBe(31);
    expect(reopened.query("SELECT reacted_at FROM reactions").all()).toEqual([{ reacted_at: null }]);
    reopened.close();
  });

  test("fills tokens after an old binary inserts into a v16 database without changing existing tokens", () => {
    const db = openDatabase(tmp.dir);
    db.run("INSERT INTO users (id, name, created_at) VALUES ('u', 'U', 1)");
    const existing = addLink(db, "https://example.com/existing");
    const token = "a".repeat(32);
    db.run("UPDATE links SET share_token = ? WHERE id = ?", [token, existing]);
    const missing = addLink(db, "https://example.com/rollback");
    expect(pragma(db, "user_version")).toBe(31);
    expect(db.query("SELECT share_token FROM links WHERE id = ?").get(missing)).toEqual({ share_token: null });
    db.close();
    const reopened = openDatabase(tmp.dir);
    expect(reopened.query("SELECT share_token FROM links WHERE id = ?").get(existing)).toEqual({ share_token: token });
    const repaired = reopened.query("SELECT share_token FROM links WHERE id = ?").get(missing) as { share_token: string };
    expect(repaired.share_token).toMatch(/^[A-Za-z0-9_-]{32}$/);
    expect(repaired.share_token).not.toBe(token);
    reopened.close();
  });

  test("backfills stable unique share tokens for existing links", () => {
    seed(`${LINKS_V0}
      INSERT INTO links (url, platform, added_by, added_at) VALUES
      ('https://example.com/1', 'web', 'Sam', 1), ('https://example.com/2', 'web', 'Sam', 2);`);
    const db = openDatabase(tmp.dir);
    const rows = db.query("SELECT id, share_token FROM links ORDER BY id").all() as { id: number; share_token: string }[];
    expect(rows).toHaveLength(2);
    expect(new Set(rows.map((r) => r.share_token)).size).toBe(2);
    for (const row of rows) expect(row.share_token).toMatch(/^[A-Za-z0-9_-]{32}$/);
    expect(() => db.run("UPDATE links SET share_token = ? WHERE id = ?", [rows[0]!.share_token, rows[1]!.id])).toThrow();
    db.close();
    const reopened = openDatabase(tmp.dir);
    expect(reopened.query("SELECT id, share_token FROM links ORDER BY id").all()).toEqual(rows);
    reopened.close();
  });

  test("creates the current database (and its folders) in an empty directory", () => {
    const dir = join(tmp.dir, "nested", "data");
    const db = openDatabase(dir);
    expect(existsSync(join(dir, "thumbs"))).toBe(true);
    expect(existsSync(join(dir, "links.db"))).toBe(true);
    expect(pragma(db, "user_version")).toBe(31);
    expect(pragma(db, "foreign_keys")).toBe(1);
    expect(pragma(db, "journal_mode")).toBe("wal");
    expect(db.query("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name").all().map((r: any) => r.name))
      .toEqual(["blocks", "chat_invite_links", "comment_mentions", "comment_photos", "comments", "device_tokens", "favorites", "friend_requests", "group_events", "group_members", "groups", "invites", "links", "nudges", "reactions", "removed_friends", "reports", "seen", "sender_catchups", "sessions", "sqlite_sequence", "users", "wallet_invite_links"]);
    expect(linksSql(db)).toContain("AUTOINCREMENT");
    db.close();
  });

  test("adds favorites to a v19 database and removes a person's stars when their account is deleted", () => {
    const db = openDatabase(tmp.dir);
    db.exec("DROP TABLE favorites; PRAGMA user_version = 19;");
    const id = addLink(db, "https://a.com/favorite");
    db.run("INSERT INTO users (id, name, created_at) VALUES ('u', 'U', 1), ('friend', 'Friend', 1)");
    db.close();
    const upgraded = openDatabase(tmp.dir);
    expect(pragma(upgraded, "user_version")).toBe(31);
    upgraded.run("INSERT INTO favorites VALUES ('u', ?, 1), ('friend', ?, 2)", [id, id]);
    upgraded.run("DELETE FROM users WHERE id = 'friend'");
    expect(upgraded.query("SELECT person FROM favorites").all()).toEqual([{ person: "u" }]);
    upgraded.close();
  });

  test("a deleted link's id is never handed out again", () => {
    const db = openDatabase(tmp.dir);
    expect([addLink(db, "https://a.com/1"), addLink(db, "https://a.com/2")]).toEqual([1, 2]);
    db.run("DELETE FROM links WHERE id = 2");
    expect(addLink(db, "https://a.com/3")).toBe(3);
    db.run("DELETE FROM links");
    expect(addLink(db, "https://a.com/4")).toBe(4);
    db.close();
  });

  test("foreign keys are on: deleting a link or user cascades", () => {
    const db = openDatabase(tmp.dir);
    db.run("INSERT INTO users (id, name, created_at) VALUES ('u', 'U', 1)");
    const id = addLink(db, "https://a.com/1");
    db.run("INSERT INTO seen VALUES (?, 'u', 1)", [id]);
    db.run("INSERT INTO reactions (link_id, person, emoji) VALUES (?, 'u', '🔥')", [id]);
    db.run("INSERT INTO sessions (token_hash, user_id, created_at, last_used) VALUES ('h', 'u', 1, 1)");
    db.run("DELETE FROM links WHERE id = ?", [id]);
    expect(db.query("SELECT COUNT(*) AS n FROM seen").get()).toEqual({ n: 0 });
    expect(db.query("SELECT COUNT(*) AS n FROM reactions").get()).toEqual({ n: 0 });
    db.run("DELETE FROM users WHERE id = 'u'");
    expect(db.query("SELECT COUNT(*) AS n FROM sessions").get()).toEqual({ n: 0 });
    db.close();
  });

  test("reopening a v12 database changes nothing (re-spelling only runs on upgrade)", () => {
    let db = openDatabase(tmp.dir);
    addLink(db, "https://youtube.com/watch?v=1&si=x"); // not today's spelling, on purpose
    db.close();
    db = openDatabase(tmp.dir);
    expect(urls(db)).toEqual([[1, "https://youtube.com/watch?v=1&si=x"]]);
    expect(pragma(db, "user_version")).toBe(31);
    db.close();
  });
});

describe("migrations", () => {
  test("v0: people identified by typed names become legacy users", () => {
    setSystemTime(new Date(1_700_000_000_000));
    seed(`
      CREATE TABLE people (name TEXT PRIMARY KEY COLLATE NOCASE, created_at REAL NOT NULL);
      ${LINKS_V0} ${SEEN_REACTIONS}
      INSERT INTO people VALUES ('Sam', 1), ('Alex', 2);
      INSERT INTO links (id, url, platform, title, meta, added_by, added_at) VALUES
        (1, 'https://www.youtube.com/watch?v=old', 'youtube', 'Old', 'done', 'Sam', 10),
        (2, 'https://de.wikipedia.org/wiki/München', 'web', 'München', 'done', 'Jo', 9),
        (3, 'https://www.tiktok.com/@old_handle/video/${ID}', 'tiktok', 'A TikTok', 'done', 'Alex', 8);
      INSERT INTO seen VALUES (1, 'Alex', 11), (3, 'Jo', 12);
      INSERT INTO reactions VALUES (1, 'Alex', '🔥');
    `);
    const db = openDatabase(tmp.dir);
    expect(db.query("SELECT 1 FROM sqlite_master WHERE name = 'people'").get()).toBeNull();
    // People keep their join date; names only seen on links ("Jo") join now.
    expect(db.query("SELECT * FROM users ORDER BY id").all()).toEqual([
      { id: "legacy:Alex", email: null, name: "Alex", avatar: null, created_at: 2, member: 0, claimable_by: null, push_watched: 1, push_reactions: 1, email_verified: 0, photo: null, catchup_minute: null, catchup_tz: null, catchup_sent_on: null },
      { id: "legacy:Jo", email: null, name: "Jo", avatar: null, created_at: 1_700_000_000, member: 0, claimable_by: null, push_watched: 1, push_reactions: 1, email_verified: 0, photo: null, catchup_minute: null, catchup_tz: null, catchup_sent_on: null },
      { id: "legacy:Sam", email: null, name: "Sam", avatar: null, created_at: 1, member: 0, claimable_by: null, push_watched: 1, push_reactions: 1, email_verified: 0, photo: null, catchup_minute: null, catchup_tz: null, catchup_sent_on: null },
    ]);
    expect(db.query("SELECT id, added_by FROM links ORDER BY id").all())
      .toEqual([{ id: 1, added_by: "legacy:Sam" }, { id: 2, added_by: "legacy:Jo" }, { id: 3, added_by: "legacy:Alex" }]);
    expect(db.query("SELECT * FROM seen ORDER BY link_id").all())
      .toEqual([{ link_id: 1, person: "legacy:Alex", seen_at: 11 }, { link_id: 3, person: "legacy:Jo", seen_at: 12 }]);
    expect(db.query("SELECT * FROM reactions").all()).toEqual([{ link_id: 1, person: "legacy:Alex", emoji: "🔥", reacted_at: null }]);
    // ...and the later migrations ran too.
    expect(linksSql(db)).toContain("AUTOINCREMENT");
    expect(urls(db)).toEqual([
      [1, "https://www.youtube.com/watch?v=old"],
      [2, "https://de.wikipedia.org/wiki/M%C3%BCnchen"],
      [3, POST],
    ]);
    expect(pragma(db, "user_version")).toBe(31);
    db.close();
  });

  test("v1: links is rebuilt with AUTOINCREMENT; rows, receipts, reactions and foreign keys survive", () => {
    seed(`
      ${LINKS_V0} ${SEEN_REACTIONS} ${USERS_SESSIONS}
      INSERT INTO users VALUES ('user_A', 'a@x.com', 'A', NULL, 1), ('legacy:Sam', NULL, 'Sam', NULL, 1);
      INSERT INTO sessions VALUES ('hash', 'user_A', 1, 1);
      INSERT INTO links VALUES
        (1, 'https://example.com/1', 'web', 'One', 'Ann', 'image/png', 'done', 'a note', 'user_A', 10),
        (2, 'https://example.com/2', 'web', NULL, NULL, NULL, 'pending', '', 'legacy:Sam', 11),
        (5, 'https://example.com/5', 'web', NULL, NULL, NULL, 'failed', '', 'user_A', 12);
      INSERT INTO seen VALUES (1, 'user_A', 3), (5, 'legacy:Sam', 4);
      INSERT INTO reactions VALUES (5, 'user_A', '😂');
      PRAGMA user_version = 1;
    `);
    const db = openDatabase(tmp.dir);
    expect(linksSql(db)).toContain("AUTOINCREMENT");
    expect(db.query("SELECT 1 FROM sqlite_master WHERE name = 'links_v2'").get()).toBeNull();
    expect(db.query("SELECT id, url, platform, title, author, thumb_type, meta, note, added_by, added_at FROM links ORDER BY id").all()).toEqual([
      { id: 1, url: "https://example.com/1", platform: "web", title: "One", author: "Ann", thumb_type: "image/png", meta: "done", note: "a note", added_by: "user_A", added_at: 10 },
      { id: 2, url: "https://example.com/2", platform: "web", title: null, author: null, thumb_type: null, meta: "pending", note: "", added_by: "legacy:Sam", added_at: 11 },
      { id: 5, url: "https://example.com/5", platform: "web", title: null, author: null, thumb_type: null, meta: "failed", note: "", added_by: "user_A", added_at: 12 },
    ]);
    expect(db.query("SELECT * FROM seen ORDER BY link_id").all())
      .toEqual([{ link_id: 1, person: "user_A", seen_at: 3 }, { link_id: 5, person: "legacy:Sam", seen_at: 4 }]);
    expect(db.query("SELECT * FROM reactions").all()).toEqual([{ link_id: 5, person: "user_A", emoji: "😂", reacted_at: null }]);
    expect(db.query("SELECT user_id FROM sessions").all()).toEqual([{ user_id: "user_A" }]);
    expect(pragma(db, "foreign_keys")).toBe(1);
    expect(db.query("PRAGMA foreign_key_check").all()).toEqual([]);
    expect(pragma(db, "user_version")).toBe(31);

    // The rebuilt table is still the one seen/reactions cascade from.
    db.run("DELETE FROM links WHERE id = 5");
    expect(db.query("SELECT link_id FROM seen").all()).toEqual([{ link_id: 1 }]);
    expect(db.query("SELECT COUNT(*) AS n FROM reactions").get()).toEqual({ n: 0 });
    // The old table would have handed out 5 again (or 3); AUTOINCREMENT continues after the highest.
    expect(addLink(db, "https://example.com/new")).toBe(6);
    db.close();
  });

  test("v1: a rebuild that would break foreign keys is rolled back", () => {
    seed(`
      ${LINKS_V0} ${SEEN_REACTIONS} ${USERS_SESSIONS}
      INSERT INTO links VALUES (1, 'https://example.com/1', 'web', NULL, NULL, NULL, 'done', '', 'u', 1);
      INSERT INTO seen VALUES (99, 'u', 1);
      PRAGMA user_version = 1;
    `);
    expect(() => openDatabase(tmp.dir)).toThrow("foreign key check failed");
    const db = new Database(join(tmp.dir, "links.db"));
    expect(linksSql(db)).not.toContain("AUTOINCREMENT");
    expect(db.query("SELECT 1 FROM sqlite_master WHERE name = 'links_v2'").get()).toBeNull();
    expect(urls(db)).toEqual([[1, "https://example.com/1"]]);
    expect(pragma(db, "user_version")).toBe(1);
    db.close();
  });

  test("v2: stored links are re-spelled without rebuilding the table", () => {
    seed(`
      ${LINKS_V2} ${SEEN_REACTIONS} ${USERS_SESSIONS}
      INSERT INTO links (id, url, platform, added_by, added_at) VALUES
        (1, 'https://www.tiktok.com/@zed/video/${ID}', 'tiktok', 'u', 1),
        (2, 'https://www.tiktok.com/@abe/video/${ID}', 'tiktok', 'u', 2),
        (3, 'https://www.tiktok.com/@old/video/${ID2}', 'tiktok', 'u', 3),
        (4, 'https://www.tiktok.com/@/video/${ID2}', 'tiktok', 'u', 4),
        (5, 'not a url', 'web', 'u', 5),
        (6, 'ftp://example.com/x', 'web', 'u', 6),
        (7, 'https://youtube.com/watch?v=1&si=x', 'youtube', 'u', 7);
      UPDATE sqlite_sequence SET seq = 20 WHERE name = 'links';
      PRAGMA user_version = 2;
    `);
    const db = openDatabase(tmp.dir);
    expect(urls(db)).toEqual([
      [1, POST], // the lowest id gets the new spelling...
      [2, `https://www.tiktok.com/@abe/video/${ID}`], // ...and a later duplicate keeps its own
      [3, `https://www.tiktok.com/@old/video/${ID2}`], // a later row already has the new spelling
      [4, `https://www.tiktok.com/@/video/${ID2}`],
      [5, "not a url"], // unparseable: left alone
      [6, "ftp://example.com/x"],
      [7, "https://www.youtube.com/watch?v=1"],
    ]);
    expect(pragma(db, "user_version")).toBe(31);
    expect(addLink(db, "https://example.com/new")).toBe(21); // sqlite_sequence kept: no rebuild
    db.close();
  });

  test("v3: X links lose their share token; s= and t= elsewhere stay", () => {
    seed(`
      ${LINKS_V2} ${SEEN_REACTIONS} ${USERS_SESSIONS}
      INSERT INTO links (id, url, platform, added_by, added_at) VALUES
        (1, 'https://x.com/a/status/1?t=AAAA', 'x', 'u', 1),
        (2, 'https://x.com/a/status/1?t=BBBB', 'x', 'u', 2),
        (3, 'https://youtu.be/abc?t=10', 'youtube', 'u', 3),
        (4, 'https://blog.example.com/?s=pasta', 'web', 'u', 4);
      PRAGMA user_version = 3;
    `);
    const db = openDatabase(tmp.dir);
    expect(urls(db)).toEqual([
      [1, "https://x.com/a/status/1"],
      [2, "https://x.com/a/status/1?t=BBBB"], // the new spelling is taken, so this one keeps its own
      [3, "https://youtu.be/abc?t=10"],
      [4, "https://blog.example.com/?s=pasta"],
    ]);
    expect(pragma(db, "user_version")).toBe(31);
    db.close();
  });

  test("v4: links gain the rich preview columns, left empty for the backfill", () => {
    seed(`
      ${LINKS_V2} ${SEEN_REACTIONS} ${USERS_SESSIONS}
      INSERT INTO links (id, url, platform, title, thumb_type, meta, added_by, added_at) VALUES
        (1, 'https://example.com/a', 'web', 'A', 'image/png', 'done', 'u', 1),
        (2, 'https://www.instagram.com/reel/abc/', 'instagram', NULL, NULL, 'failed', 'u', 2);
      PRAGMA user_version = 4;
    `);
    const db = openDatabase(tmp.dir);
    expect(db.query("SELECT id, title, meta, description, site_name, thumb_w, thumb_h, preview_v, thumb_v FROM links ORDER BY id").all())
      .toEqual([
        { id: 1, title: "A", meta: "done", description: null, site_name: null, thumb_w: null, thumb_h: null, preview_v: 0, thumb_v: 0 },
        { id: 2, title: null, meta: "failed", description: null, site_name: null, thumb_w: null, thumb_h: null, preview_v: 0, thumb_v: 0 },
      ]);
    expect(pragma(db, "user_version")).toBe(31);
    db.close();
    // Reopening runs nothing again.
    openDatabase(tmp.dir).close();
  });

  test("v5: Instagram links with the login wall's logo and \"Instagram\" byline are cleared for the backfill", () => {
    let db = openDatabase(tmp.dir);
    db.exec(`
      INSERT INTO links (group_id, id, url, platform, title, author, thumb_type, thumb_w, thumb_h, thumb_v, preview_v, meta, added_by, added_at) VALUES
        (1, 1, 'https://www.instagram.com/reel/a/', 'instagram', 'beach day', 'Instagram', 'image/png', 150, 150, 2, 1, 'done', 'u', 1),
        (1, 2, 'https://www.instagram.com/reel/b/', 'instagram', 'hike', '@samlee', 'image/jpeg', 640, 1136, 1, 1, 'done', 'u', 2),
        (1, 3, 'https://example.com/instagram', 'web', 'About Instagram', 'Instagram', 'image/png', 10, 10, 1, 1, 'done', 'u', 3);
      PRAGMA user_version = 5;
      ALTER TABLE group_members DROP COLUMN muted;
      ALTER TABLE group_members DROP COLUMN muted_until; DROP INDEX links_share_token; ALTER TABLE links DROP COLUMN share_token;
    `);
    db.close();
    for (const id of [1, 2, 3]) writeFileSync(join(tmp.dir, "thumbs", String(id)), "img");
    db = openDatabase(tmp.dir);
    expect(db.query("SELECT id, title, author, thumb_type, thumb_w, thumb_h, thumb_v, preview_v FROM links ORDER BY id").all())
      .toEqual([
        { id: 1, title: "beach day", author: null, thumb_type: null, thumb_w: null, thumb_h: null, thumb_v: 3, preview_v: 0 },
        { id: 2, title: "hike", author: "@samlee", thumb_type: "image/jpeg", thumb_w: 640, thumb_h: 1136, thumb_v: 1, preview_v: 1 },
        { id: 3, title: "About Instagram", author: "Instagram", thumb_type: "image/png", thumb_w: 10, thumb_h: 10, thumb_v: 1, preview_v: 1 },
      ]);
    expect([1, 2, 3].map((id) => existsSync(join(tmp.dir, "thumbs", String(id))))).toEqual([false, true, true]);
    expect(pragma(db, "user_version")).toBe(31);
    db.close();
  });

  describe("v7: invites; everyone already signed up stays in", () => {
    const v6 = () => {
      const db = openDatabase(tmp.dir);
      db.exec(`
        DROP TABLE invites;
        ALTER TABLE group_members DROP COLUMN muted;
        ALTER TABLE group_members DROP COLUMN muted_until; DROP INDEX links_share_token; ALTER TABLE links DROP COLUMN share_token;
        ALTER TABLE users DROP COLUMN member;
        INSERT INTO users (id, email, name, created_at) VALUES
          ('user_a', 'Friend@Example.com', 'A', 1), ('user_b', 'jo@team.test', 'B', 1),
          ('user_c', 'gone@else.test', 'C', 1), ('user_d', NULL, 'D', 1), ('local_e', 'e@else.test', 'E', 1),
          ('legacy:Sam', NULL, 'Sam', 1), ('deleted', NULL, 'Deleted', 1);
        PRAGMA user_version = 6;
      `);
      db.close();
    };
    const members = (db: Database) =>
      (db.query("SELECT id FROM users WHERE member = 1 ORDER BY id").all() as { id: string }[]).map((r) => r.id);

    test("with no ALLOWED_EMAILS, every signed-up account (not legacy or deleted people) is a member", () => {
      v6();
      const db = openDatabase(tmp.dir);
      expect(members(db)).toEqual(["local_e", "user_a", "user_b", "user_c", "user_d"]);
      expect(pragma(db, "user_version")).toBe(31);
      db.close();
    });

    test("with ALLOWED_EMAILS still set, only those on it: someone taken off it stays out", () => {
      v6();
      let db = openDatabase(tmp.dir, ["friend@example.com", "@team.test"]);
      expect(members(db)).toEqual(["user_a", "user_b"]);
      db.close();
      db = openDatabase(tmp.dir); // read once: the list going later changes nothing
      expect(members(db)).toEqual(["user_a", "user_b"]);
      db.close();
    });

    test("someone it left out isn't in the default chat (v8 put everyone there; v12 takes them out)", () => {
      v6();
      const db = openDatabase(tmp.dir, ["friend@example.com", "@team.test"]);
      const inChat = (db.query("SELECT user_id FROM group_members WHERE group_id = 1 ORDER BY user_id").all() as { user_id: string }[])
        .map((m) => m.user_id);
      expect(inChat).toEqual(["legacy:Sam", "user_a", "user_b"]);
      db.close();
    });
  });
});

describe("v9: people who came in on a friend's invite move to a chat with that friend", () => {
  test("the default chat keeps people from before invites and admin invites; links stay where they were", () => {
    setSystemTime(new Date(1_700_000_000_000));
    const db = openDatabase(tmp.dir);
    db.exec(`
      INSERT INTO users (id, email, name, created_at, member) VALUES
        ('old', NULL, 'Old', 1, 1), ('alice', NULL, 'Alice', 1, 1), ('admin_in', NULL, 'A', 2, 1),
        ('bob', NULL, 'Bob', 3, 1), ('cara', NULL, 'Cara', 4, 1), ('dan', NULL, 'Dan', 5, 1), ('out', NULL, 'Out', 6, 0);
      INSERT INTO group_members (group_id, user_id, joined_at)
        SELECT 1, id, created_at FROM users WHERE member = 1;
      INSERT INTO invites (token_hash, invited_by, created_at, expires_at, used_by, used_at) VALUES
        ('h1', NULL, 1, 99, 'admin_in', 2), ('h2', 'alice', 1, 99, 'bob', 3), ('h3', 'bob', 1, 99, 'cara', 4),
        ('h4', 'alice', 1, 99, 'dan', 5), ('h5', 'alice', 1, 99, NULL, NULL);
      INSERT INTO links (url, platform, meta, added_by, added_at, group_id) VALUES ('https://x.com/a/status/1', 'x', 'done', 'bob', 3, 1);
      PRAGMA user_version = 8;
      ALTER TABLE group_members DROP COLUMN muted;
      ALTER TABLE group_members DROP COLUMN muted_until; DROP INDEX links_share_token; ALTER TABLE links DROP COLUMN share_token;
    `);
    db.close();
    const after = openDatabase(tmp.dir);
    expect(pragma(after, "user_version")).toBe(31);
    const membersOf = (id: number) => (after.query("SELECT user_id FROM group_members WHERE group_id = ? ORDER BY user_id")
      .all(id) as { user_id: string }[]).map((m) => m.user_id);
    expect(membersOf(1)).toEqual(["admin_in", "alice", "old"]);
    const chats = (after.query("SELECT id, name, created_by, created_at FROM groups WHERE is_default = 0 AND is_direct = 1 ORDER BY id")
      .all() as { id: number; name: string; created_by: string; created_at: number }[]);
    expect(chats.map((c) => [c.name, c.created_by, c.created_at, membersOf(c.id)])).toEqual([
      ["", "admin_in", 1_700_000_000, ["admin_in", "alice"]],
      ["", "admin_in", 1_700_000_000, ["admin_in", "old"]],
      ["", "alice", 1_700_000_000, ["alice", "bob"]],
      ["", "alice", 1_700_000_000, ["alice", "dan"]],
      ["", "alice", 1_700_000_000, ["alice", "old"]],
      ["", "bob", 1_700_000_000, ["bob", "cara"]],
    ]);
    expect(after.query("SELECT added_by, group_id FROM links").all()).toEqual([{ added_by: "bob", group_id: 1 }]);
    expect((after.query("SELECT group_id FROM invites").all() as { group_id: null }[]).every((i) => i.group_id === null)).toBe(true);
    after.close();
    // Opening it again moves nobody.
    const again = openDatabase(tmp.dir);
    expect((again.query("SELECT COUNT(*) AS n FROM groups WHERE is_direct = 0").get() as { n: number }).n).toBe(1);
    again.close();
  });
});

describe("v22: daily catch-up", () => {
  for (const version of [20, 21]) {
    for (const partial of [false, true]) {
      test(`upgrades v${version} with ${partial ? "an existing catch-up column" : "no catch-up columns"} and preserves direct chats and favorites`, () => {
        const db = openDatabase(tmp.dir);
        db.exec(`ALTER TABLE users DROP COLUMN catchup_sent_on;
          ALTER TABLE users DROP COLUMN catchup_tz;
          ${partial ? "" : "ALTER TABLE users DROP COLUMN catchup_minute;"}
          PRAGMA user_version = ${version};
          INSERT INTO users (id, name, created_at, member) VALUES ('a', 'A', 1, 1), ('b', 'B', 1, 1);
          INSERT INTO groups (id, name, created_by, created_at, is_direct) VALUES (2, '', 'a', 1, 1);`);
        const link = addLink(db, "https://example.com/favorite");
        db.run("INSERT INTO favorites VALUES ('a', ?, 1)", [link]);
        if (version === 21) {
          db.run("INSERT INTO chat_invite_links VALUES (2, 'invite', 'a', 1)");
        } else {
          db.run("DROP TABLE chat_invite_links");
          expect(db.query("SELECT name FROM sqlite_master WHERE name = 'chat_invite_links'").get()).toBeNull();
        }
        db.close();
        const upgraded = openDatabase(tmp.dir);
        expect(pragma(upgraded, "user_version")).toBe(31);
        expect(upgraded.query("SELECT catchup_minute, catchup_tz, catchup_sent_on FROM users WHERE id = 'a'").get())
          .toEqual({ catchup_minute: null, catchup_tz: null, catchup_sent_on: null });
        expect(upgraded.query("SELECT is_direct FROM groups WHERE id = 2").get()).toEqual({ is_direct: 1 });
        expect(upgraded.query("SELECT person, link_id FROM favorites").all()).toEqual([{ person: "a", link_id: link }]);
        if (version === 21) {
          expect(upgraded.query("SELECT token FROM chat_invite_links WHERE group_id = 2").get()).toEqual({ token: "invite" });
        } else {
          expect(upgraded.query("SELECT * FROM chat_invite_links").all()).toEqual([]);
        }
        upgraded.run("UPDATE users SET catchup_minute = 480, catchup_tz = 'UTC', catchup_sent_on = '2026-03-08' WHERE id = 'a'");
        upgraded.close();
        const reopened = openDatabase(tmp.dir);
        expect(reopened.query("SELECT catchup_minute, catchup_tz, catchup_sent_on FROM users WHERE id = 'a'").get())
          .toEqual({ catchup_minute: 480, catchup_tz: "UTC", catchup_sent_on: "2026-03-08" });
        reopened.close();
      });
    }
  }
});

describe("v18: direct chats", () => {
  test("backfills one chat per pair for v29 to fold the old groups into", () => {
    const db = openDatabase(tmp.dir);
    db.exec(`DROP TRIGGER direct_members_fixed;
      ALTER TABLE groups DROP COLUMN is_direct;
      PRAGMA user_version = 17;
      INSERT INTO users (id, name, created_at, member) VALUES
        ('a', 'A', 1, 1), ('b', 'B', 1, 1), ('c', 'C', 1, 1), ('d', 'D', 1, 1),
        ('legacy:Old', 'Old', 1, 0), ('out', 'Out', 1, 0);
      INSERT INTO groups (id, name, created_by, created_at) VALUES
        (2, '', 'a', 2), (3, 'Movie night', 'a', 3), (4, '', 'a', 4), (5, '', 'b', 5);
      INSERT INTO group_members (group_id, user_id, joined_at) VALUES
        (1, 'a', 1), (1, 'b', 1), (1, 'c', 1), (1, 'legacy:Old', 1), (1, 'out', 1),
        (2, 'a', 2), (2, 'b', 2), (3, 'a', 3), (3, 'c', 3),
        (4, 'a', 4), (4, 'b', 4), (5, 'b', 5), (5, 'c', 5);
      INSERT INTO invites (token_hash, invited_by, created_at, expires_at, group_id) VALUES ('pending', 'b', 5, 9999999999, 5);
      INSERT INTO links (url, platform, meta, added_by, added_at, group_id) VALUES
        ('https://example.com/old-private-link', 'web', 'done', 'a', 2, 2);
    `);
    db.close();

    const pairs = (db: Database) => db.query(`SELECT g.id, a.user_id AS a, b.user_id AS b FROM groups g
      JOIN group_members a ON a.group_id = g.id JOIN group_members b ON b.group_id = g.id AND a.user_id < b.user_id
      WHERE g.is_direct = 1 ORDER BY g.id`).all();
    const upgrade = openDatabase(tmp.dir);
    const direct = pairs(upgrade);
    expect(direct).toEqual([{ id: 6, a: "a", b: "b" }, { id: 7, a: "a", b: "c" }, { id: 8, a: "b", b: "c" }]);
    expect(upgrade.query("SELECT group_id FROM links").all()).toEqual([{ group_id: 6 }]);
    expect(upgrade.query("SELECT id FROM groups WHERE is_direct = 0 ORDER BY id").all())
      .toEqual([{ id: 1 }]);
    expect(upgrade.query("SELECT group_id FROM invites").all()).toEqual([{ group_id: 8 }]);
    upgrade.close();

    const reopened = openDatabase(tmp.dir);
    expect(pairs(reopened)).toEqual(direct);
    // Even a rolled-back server can't add a third party or replace a participant who left.
    const add = () => reopened.run("INSERT OR IGNORE INTO group_members (group_id, user_id, joined_at) VALUES (6, 'd', 6)");
    expect(add).toThrow("Direct chats cannot add members");
    reopened.run("DELETE FROM group_members WHERE group_id = 6 AND user_id = 'b'");
    expect(add).toThrow("Direct chats cannot add members");
    reopened.close();
  });
});

describe("v29: fold legacy two-person groups into direct chats", () => {
  function group(db: Database, ...members: string[]): number {
    const id = Number(db.run("INSERT INTO groups (name, created_at) VALUES ('Old chat', 50)").lastInsertRowid);
    for (const member of members) {
      db.run("INSERT INTO group_members (group_id, user_id, joined_at) VALUES (?, ?, 50)", [id, member]);
    }
    return id;
  }

  function link(db: Database, groupId: number, path: string, note = ""): number {
    return Number(db.run(`INSERT INTO links (group_id, url, platform, added_by, added_at, note, share_token, thumb_type)
      VALUES (?, ?, 'web', 'a', 51, ?, ?, 'image/jpeg')`,
    [groupId, `https://example.com/${path}`, note, `${groupId}:${path}`]).lastInsertRowid);
  }

  function upgraded(db: Database): Database {
    db.exec("PRAGMA user_version = 28");
    db.close();
    const after = openDatabase(tmp.dir);
    expect(pragma(after, "user_version")).toBe(31);
    expect(after.query("PRAGMA foreign_key_check").all()).toEqual([]);
    return after;
  }

  function withUsers(): Database {
    const db = openDatabase(tmp.dir);
    db.exec(`INSERT INTO users (id, name, created_at, member) VALUES
      ('a', 'A', 1, 1), ('b', 'B', 1, 1), ('c', 'C', 1, 1), ('d', 'D', 1, 1),
      ('legacy:Old', 'Old', 1, 1), ('out', 'Out', 1, 0)`);
    return db;
  }

  test("moves links intact, re-points invites and removes the folded group and its reusable invite", () => {
    const db = withUsers();
    const old = group(db, "a", "b");
    const direct = db.transaction(() => ensureDirectChat(db, "a", "b", 60)).immediate();
    const empty = group(db, "a", "b");
    const id = link(db, old, "history", "Original note");
    const thumbnail = join(tmp.dir, "thumbs", String(id));
    writeFileSync(thumbnail, "thumbnail");
    db.exec(`
      INSERT INTO comments (id, link_id, person, body, created_at, edited_at) VALUES (1, ${id}, 'b', 'Hello', 52, 53);
      INSERT INTO comment_photos VALUES (1, 'image/jpeg', X'4243');
      INSERT INTO reactions (link_id, person, emoji, reacted_at) VALUES (${id}, 'b', '🔥', 54);
      INSERT INTO seen VALUES (${id}, 'b', 55);
      INSERT INTO favorites VALUES ('b', ${id}, 56);
      INSERT INTO nudges VALUES (${id}, 'b', 57);
      INSERT INTO reports (reporter, link_id, reason, snapshot, created_at) VALUES ('b', ${id}, 'other', '{}', 58);
      INSERT INTO sender_catchups VALUES ('b', 'a', ${id});
      INSERT INTO invites (token_hash, invited_by, created_at, expires_at, used_by, used_at, group_id)
        VALUES ('used-invite', 'a', 59, 99, 'b', 60, ${old});
      INSERT INTO chat_invite_links VALUES (${old}, 'reusable-invite', 'a', 59);
    `);
    const tables = ["comments", "comment_photos", "reactions", "seen", "favorites", "nudges", "reports", "sender_catchups"];
    const original = tables.map((table) => db.query(`SELECT * FROM ${table}`).all());
    const originalLink = db.query("SELECT * FROM links WHERE id = ?").get(id) as Record<string, unknown>;
    const originalInvite = db.query("SELECT * FROM invites").get() as Record<string, unknown>;
    const after = upgraded(db);
    expect(after.query("SELECT * FROM links").all()).toEqual([{ ...originalLink, group_id: direct }]);
    expect(tables.map((table) => after.query(`SELECT * FROM ${table}`).all())).toEqual(original);
    expect(after.query("SELECT * FROM invites").all()).toEqual([{ ...originalInvite, group_id: direct }]);
    expect(after.query("SELECT * FROM chat_invite_links").all()).toEqual([]);
    expect(after.query("SELECT id FROM groups WHERE id IN (?, ?)").all(old, empty)).toEqual([]);
    expect(after.query("SELECT * FROM group_members WHERE group_id IN (?, ?)").all(old, empty)).toEqual([]);
    expect(directChat(after, "a", "b")).toBe(direct);
    expect(existsSync(thumbnail)).toBe(true);
    after.close();
  });

  test("combines URL collisions and keeps destination values where both rows have the same activity or a note", () => {
    const db = withUsers();
    const old = group(db, "a", "b");
    const direct = db.transaction(() => ensureDirectChat(db, "a", "b", 60)).immediate();
    const src = link(db, old, "same", "Source note");
    const dst = link(db, direct, "same");
    link(db, old, "has-note", "Discarded note");
    const existing = link(db, direct, "has-note", "Destination note");
    db.exec(`
      INSERT INTO comments (id, link_id, person, body, created_at)
        VALUES (1, ${src}, 'b', 'Source comment', 52), (2, ${dst}, 'a', 'Destination comment', 53);
      INSERT INTO comment_photos VALUES (1, 'image/jpeg', X'1234');
      INSERT INTO reactions (link_id, person, emoji, reacted_at)
        VALUES (${src}, 'a', '😂', 52), (${src}, 'b', '🔥', 53), (${dst}, 'a', '❤️', 54);
      INSERT INTO seen VALUES (${src}, 'a', 52), (${src}, 'b', 53), (${dst}, 'a', 54);
      INSERT INTO favorites VALUES ('a', ${src}, 52), ('b', ${src}, 53), ('a', ${dst}, 54);
      INSERT INTO nudges VALUES (${src}, 'a', 52), (${src}, 'b', 53), (${dst}, 'a', 54);
    `);
    const after = upgraded(db);
    expect(after.query("SELECT id, group_id, note FROM links ORDER BY id").all()).toEqual([
      { id: dst, group_id: direct, note: "Source note" }, { id: existing, group_id: direct, note: "Destination note" },
    ]);
    expect(after.query("SELECT id, link_id, body FROM comments ORDER BY id").all()).toEqual([
      { id: 1, link_id: dst, body: "Source comment" }, { id: 2, link_id: dst, body: "Destination comment" },
    ]);
    expect(after.query("SELECT comment_id, hex(bytes) AS bytes FROM comment_photos").all())
      .toEqual([{ comment_id: 1, bytes: "1234" }]);
    expect(after.query("SELECT link_id, person, emoji, reacted_at FROM reactions ORDER BY person").all()).toEqual([
      { link_id: dst, person: "a", emoji: "❤️", reacted_at: 54 },
      { link_id: dst, person: "b", emoji: "🔥", reacted_at: 53 },
    ]);
    for (const [table, timestamp] of [["seen", "seen_at"], ["favorites", "created_at"], ["nudges", "nudged_at"]]) {
      expect(after.query(`SELECT link_id, person, ${timestamp} AS at FROM ${table} ORDER BY person`).all())
        .toEqual([{ link_id: dst, person: "a", at: 54 }, { link_id: dst, person: "b", at: 53 }]);
    }
    expect(after.query("SELECT id FROM groups WHERE id = ?").get(old)).toBeNull();
    after.close();
  });

  test("does not copy a note from a different sender onto a colliding link", () => {
    const db = withUsers();
    const old = group(db, "a", "b");
    const direct = db.transaction(() => ensureDirectChat(db, "a", "b", 60)).immediate();
    const src = link(db, old, "same", "Source note");
    const dst = link(db, direct, "same");
    db.run("UPDATE links SET added_by = 'b' WHERE id = ?", [src]);
    const after = upgraded(db);
    expect(after.query("SELECT id, added_by, note FROM links").all()).toEqual([{ id: dst, added_by: "a", note: "" }]);
    after.close();
  });

  test("carries over reports for colliding links unless the reporter already reported the destination", () => {
    const db = withUsers();
    const old = group(db, "a", "b");
    const direct = db.transaction(() => ensureDirectChat(db, "a", "b", 60)).immediate();
    const src = link(db, old, "reported-source");
    const dst = link(db, direct, "reported-source");
    const srcBoth = link(db, old, "both-reported");
    const dstBoth = link(db, direct, "both-reported");
    db.exec(`INSERT INTO reports (id, reporter, link_id, reason, snapshot, created_at) VALUES
      (1, 'b', ${src}, 'other', '{}', 52), (2, 'b', ${srcBoth}, 'other', '{}', 53),
      (3, 'b', ${dstBoth}, 'other', '{}', 54)`);
    const after = upgraded(db);
    expect(after.query("SELECT id, link_id FROM reports ORDER BY id").all()).toEqual([
      { id: 1, link_id: dst }, { id: 2, link_id: srcBoth }, { id: 3, link_id: dstBoth },
    ]);
    const visible = after.query(`SELECT id FROM links WHERE ${VISIBLE_LINK} ORDER BY id`);
    expect(visible.all("b")).toEqual([]);
    expect(visible.all("a")).toEqual([{ id: dst }, { id: dstBoth }]);
    after.close();
  });

  test("leaves the default group, larger groups, removed friends and ineligible members alone", () => {
    const db = withUsers();
    db.exec(`INSERT INTO group_members (group_id, user_id, joined_at) VALUES (1, 'a', 1), (1, 'b', 1);
      INSERT INTO removed_friends VALUES ('a', 'c', 40)`);
    const larger = group(db, "a", "b", "c");
    const mixed = group(db, "a", "b", "out");
    const removed = group(db, "c", "a");
    const unclaimed = group(db, "a", "legacy:Old");
    const nonmember = group(db, "a", "out");
    const ids = [1, larger, mixed, removed, unclaimed, nonmember];
    for (const id of ids) link(db, id, "untouched");
    const after = upgraded(db);
    expect(after.query("SELECT id, is_direct FROM groups ORDER BY id").all())
      .toEqual(ids.map((id) => ({ id, is_direct: 0 })));
    expect(after.query("SELECT group_id FROM links ORDER BY id").all()).toEqual(ids.map((group_id) => ({ group_id })));
    expect(after.query("SELECT * FROM removed_friends").all()).toEqual([{ user_a: "a", user_b: "c", created_at: 40 }]);
    after.close();
  });

  test("creates one direct chat dated to the first group and does not fold newly eligible groups at v29", () => {
    const db = withUsers();
    const newer = group(db, "b", "a");
    const older = group(db, "a", "b");
    db.run("UPDATE groups SET created_at = 40 WHERE id = ?", [older]);
    const first = link(db, older, "first");
    const second = link(db, newer, "second");
    const after = upgraded(db);
    const direct = directChat(after, "a", "b");
    expect(direct).not.toBeNull();
    expect(after.query("SELECT id, created_at FROM groups WHERE is_direct = 1").all())
      .toEqual([{ id: direct, created_at: 40 }]);
    expect(after.query("SELECT id FROM groups WHERE is_direct = 0").all()).toEqual([{ id: 1 }]);
    expect(after.query("SELECT id, group_id FROM links ORDER BY id").all())
      .toEqual([{ id: first, group_id: direct }, { id: second, group_id: direct }]);
    const late = group(after, "a", "b");
    link(after, late, "after-upgrade");
    const state = (db: Database) => ["groups", "group_members", "links"].map((table) => db.query(`SELECT * FROM ${table}`).all());
    const before = state(after);
    after.close();
    const reopened = openDatabase(tmp.dir);
    expect(pragma(reopened, "user_version")).toBe(31);
    expect(state(reopened)).toEqual(before);
    reopened.close();
  });

  test("rolls back the whole migration and retains v28 if a merge fails", () => {
    const db = withUsers();
    const first = group(db, "a", "b");
    const last = group(db, "a", "c");
    const linkId = link(db, first, "rollback");
    db.exec(`CREATE TRIGGER fail_fold BEFORE DELETE ON groups WHEN OLD.id = ${last}
      BEGIN SELECT RAISE(ABORT, 'Cannot delete test group'); END;
      PRAGMA user_version = 28`);
    db.close();
    expect(() => openDatabase(tmp.dir)).toThrow("Cannot delete test group");
    const after = new Database(join(tmp.dir, "links.db"), { readonly: true });
    expect(pragma(after, "user_version")).toBe(28);
    expect(after.query("SELECT id, is_direct FROM groups ORDER BY id").all())
      .toEqual([1, first, last].map((id) => ({ id, is_direct: 0 })));
    expect(after.query("SELECT id, group_id FROM links").all()).toEqual([{ id: linkId, group_id: first }]);
    after.close();
  });
});

describe("v10: a legacy person names the account an admin let claim them", () => {
  test("legacy people gain claimable_by, which deleting that account clears", () => {
    const db = openDatabase(tmp.dir);
    db.exec(`
      ALTER TABLE users DROP COLUMN claimable_by;
      ALTER TABLE group_members DROP COLUMN muted;
      ALTER TABLE group_members DROP COLUMN muted_until; DROP INDEX links_share_token; ALTER TABLE links DROP COLUMN share_token;
      INSERT INTO users (id, email, name, created_at, member) VALUES ('legacy:Sam', 'sam@x.com', 'Sam', 1, 0), ('u', 'u@x.com', 'U', 2, 1);
      PRAGMA user_version = 9;
    `);
    db.close();
    const after = openDatabase(tmp.dir);
    expect(pragma(after, "user_version")).toBe(31);
    expect(after.query("SELECT id, claimable_by FROM users ORDER BY id").all())
      .toEqual([{ id: "legacy:Sam", claimable_by: null }, { id: "u", claimable_by: null }]);
    after.run("UPDATE users SET claimable_by = 'u' WHERE id = 'legacy:Sam'");
    after.run("DELETE FROM users WHERE id = 'u'");
    expect(after.query("SELECT claimable_by FROM users").all()).toEqual([{ claimable_by: null }]);
  });
});

describe("v11: notification settings for activity on the links you sent", () => {
  test("everyone gains push_watched and push_reactions, both on", () => {
    const db = openDatabase(tmp.dir);
    db.exec(`
      ALTER TABLE users DROP COLUMN push_watched;
      ALTER TABLE group_members DROP COLUMN muted;
      ALTER TABLE group_members DROP COLUMN muted_until; DROP INDEX links_share_token; ALTER TABLE links DROP COLUMN share_token;
      ALTER TABLE users DROP COLUMN push_reactions;
      INSERT INTO users (id, email, name, created_at, member) VALUES ('u', 'u@x.com', 'U', 2, 1);
      PRAGMA user_version = 10;
    `);
    db.close();
    const after = openDatabase(tmp.dir);
    expect(pragma(after, "user_version")).toBe(31);
    expect(after.query("SELECT push_watched, push_reactions FROM users").all()).toEqual([{ push_watched: 1, push_reactions: 1 }]);
  });
});

describe("v14: comment threads", () => {
  test("upgrades v13 without losing history, cascades and preserves comment IDs on reopen", () => {
    const db = openDatabase(tmp.dir);
    db.exec("DROP TABLE comments; ALTER TABLE group_members DROP COLUMN muted; ALTER TABLE group_members DROP COLUMN muted_until; DROP INDEX links_share_token; ALTER TABLE links DROP COLUMN share_token; PRAGMA user_version = 13;");
    db.run("INSERT INTO users (id, name, created_at) VALUES ('u', 'U', 1)");
    const link = addLink(db, "https://a.com/commented");
    db.close();
    const after = openDatabase(tmp.dir);
    expect(pragma(after, "user_version")).toBe(31);
    expect(after.query("SELECT id FROM links").all()).toEqual([{ id: link }]);
    const insert = () => after.run("INSERT INTO comments (link_id, person, body, created_at) VALUES (?, 'u', 'Hi', 1)", [link]);
    expect(() => after.run("INSERT INTO comments (link_id, person, body, created_at) VALUES (999, 'u', 'Hi', 1)")).toThrow();
    expect(() => after.run("INSERT INTO comments (link_id, person, body, created_at) VALUES (?, 'missing', 'Hi', 1)", [link])).toThrow();
    expect(Number(insert().lastInsertRowid)).toBe(1);
    after.close();
    const reopened = openDatabase(tmp.dir);
    expect(reopened.query("SELECT body FROM comments").all()).toEqual([{ body: "Hi" }]);
    reopened.run("DELETE FROM comments");
    expect(Number(reopened.run("INSERT INTO comments (link_id, person, body, created_at) VALUES (?, 'u', 'Again', 2)", [link]).lastInsertRowid)).toBe(2);
    reopened.run("DELETE FROM links WHERE id = ?", [link]);
    expect(reopened.query("SELECT * FROM comments").all()).toEqual([]);
    reopened.close();
  });
});

describe("v13: whether each person's email is verified", () => {
  test("those an email-bound invite let in have shown theirs; everyone else hasn't yet", () => {
    const db = openDatabase(tmp.dir);
    db.exec(`
      ALTER TABLE users DROP COLUMN email_verified;
      ALTER TABLE group_members DROP COLUMN muted;
      ALTER TABLE group_members DROP COLUMN muted_until; DROP INDEX links_share_token; ALTER TABLE links DROP COLUMN share_token;
      INSERT INTO users (id, email, name, created_at, member) VALUES ('a', 'a@x.com', 'A', 1, 1), ('b', 'B@x.com', 'B', 2, 1), ('c', 'c@x.com', 'C', 3, 1);
      INSERT INTO invites (token_hash, email, invited_by, created_at, expires_at, used_by, used_at)
        VALUES ('h1', 'b@x.com', 'a', 1, 9, 'b', 2), ('h2', NULL, 'a', 1, 9, 'c', 3);
      PRAGMA user_version = 12;
    `);
    db.close();
    const after = openDatabase(tmp.dir);
    expect(pragma(after, "user_version")).toBe(31);
    expect(after.query("SELECT id, email_verified FROM users ORDER BY id").all())
      .toEqual([{ id: "a", email_verified: 0 }, { id: "b", email_verified: 1 }, { id: "c", email_verified: 0 }]);
  });
});
