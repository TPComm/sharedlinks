import type { Database } from "bun:sqlite";
import { existsSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, setSystemTime, spyOn, test } from "bun:test";
import { Accounts, AuthError, cleanName, MAX_PENDING_INVITES, publicUser } from "../../src/accounts.ts";
import { configFromEnv, type Config } from "../../src/config.ts";
import { openDatabase } from "../../src/db.ts";
import { BadRequest } from "../../src/links.ts";
import { closedPort, stubServer, tempDir } from "./helpers.ts";

const sha256 = (s: string) => new Bun.CryptoHasher("sha256").update(s).digest("hex");
const T0 = 1_700_000_000;
const DAY = 86400;
const TOKEN_RE = /^[A-Za-z0-9_-]{43}$/;

let tmp: ReturnType<typeof tempDir>;
let db: Database;
beforeEach(() => {
  tmp = tempDir();
  db = openDatabase(tmp.dir);
});
afterEach(() => {
  setSystemTime();
  db.close();
  tmp.cleanup();
});

const accounts = (over: Partial<Config> = {}) => new Accounts(db, { ...configFromEnv({}), ...over });
const at = (seconds: number) => setSystemTime(new Date(seconds * 1000));
const addUser = (id: string, email: string | null = null, name = "N", createdAt = 1, member = 1) =>
  db.run("INSERT INTO users (id, email, name, created_at, member) VALUES (?, ?, ?, ?, ?)", [id, email, name, createdAt, member]);
const rows = (sql: string) => db.query(sql).all();
const count = (table: string) => (db.query(`SELECT COUNT(*) AS n FROM ${table}`).get() as { n: number }).n;

describe("names", () => {
  test.each([
    ["  Sammy   J  ", "Sammy J"],
    ["x".repeat(40), "x".repeat(30)],
    [123, "123"],
  ])("cleanName(%p) = %p", (name, want) => {
    expect(cleanName(name)).toBe(want);
  });

  test.each([[""], ["   "], [null], [undefined]])("cleanName(%p) is refused", (name) => {
    expect(() => cleanName(name)).toThrow(BadRequest);
  });

  test("publicUser leaves out the email", () => {
    expect(publicUser({ id: "u", email: "a@x.com", name: "A", avatar: null, created_at: 1, member: 0, claimable_by: null, push_watched: 1, push_reactions: 1, email_verified: 0, photo: null, catchup_minute: null, catchup_tz: null, catchup_sent_on: null })).toEqual({ id: "u", name: "A", avatar: null });
  });

  test("upsertUser creates once, then keeps the chosen name and refreshes email and avatar", () => {
    const a = accounts();
    const user = () => db.query("SELECT email, name, avatar FROM users WHERE id = 'u1'").get();
    a.upsertUser("u1", "a@x.com", "  Riley   R ", "https://cdn/1.png");
    expect(user()).toEqual({ email: "a@x.com", name: "Riley R", avatar: "https://cdn/1.png" });
    a.rename("u1", " Rye ");
    a.upsertUser("u1", "new@x.com", "Riley", null);
    expect(user()).toEqual({ email: "new@x.com", name: "Rye", avatar: "https://cdn/1.png" }); // no picture: keep the old one
    a.upsertUser("u1", "new@x.com", "Riley", "https://cdn/2.png");
    expect(user()).toMatchObject({ avatar: "https://cdn/2.png" });
    expect(() => a.rename("u1", "   ")).toThrow(BadRequest);
    expect(user()).toMatchObject({ name: "Rye" });
  });
});

describe("sessions", () => {
  test("the token is returned once; only its SHA-256 is stored", () => {
    addUser("u1");
    const a = accounts();
    const token = a.newSession("u1");
    expect(token).toMatch(TOKEN_RE);
    const stored = rows("SELECT * FROM sessions") as { token_hash: string }[];
    expect(stored).toHaveLength(1);
    expect(stored[0]!.token_hash).toBe(sha256(token));
    expect(JSON.stringify(stored)).not.toContain(token);
    expect(a.sessionUser(token)).toBe("u1");
    expect(a.sessionUser(stored[0]!.token_hash)).toBeNull(); // the hash itself is not a token
  });

  test("every session gets its own token", () => {
    addUser("u1");
    const a = accounts();
    expect(new Set(Array.from({ length: 20 }, () => a.newSession("u1"))).size).toBe(20);
  });

  test.each([[null], [""], ["nope"]])("no user for token %p", (token) => {
    expect(accounts().sessionUser(token)).toBeNull();
  });

  test.each([[90], [7]])("expires after sessionDays (%p) without use, and is deleted", (days) => {
    addUser("u1");
    const a = accounts({ sessionDays: days });
    at(T0);
    const kept = a.newSession("u1");
    const lost = a.newSession("u1");
    at(T0 + days * DAY);
    expect(a.sessionUser(kept)).toBe("u1");
    at(T0 + days * DAY + 1);
    expect(a.sessionUser(lost)).toBeNull();
    expect(db.query("SELECT 1 FROM sessions WHERE token_hash = ?").get(sha256(lost))).toBeNull();
    expect(a.sessionUser(kept)).toBe("u1"); // used a second ago
  });

  test("the default is 90 days", () => {
    addUser("u1");
    at(T0);
    const token = accounts().newSession("u1");
    at(T0 + 89 * DAY);
    expect(accounts().sessionUser(token)).toBe("u1");
    at(T0 + 89 * DAY + 90 * DAY + 1);
    expect(accounts().sessionUser(token)).toBeNull();
  });

  test("use slides the expiry, writing last_used at most once an hour", () => {
    addUser("u1");
    const a = accounts({ sessionDays: 7 });
    const lastUsed = () => (db.query("SELECT last_used FROM sessions").get() as { last_used: number }).last_used;
    at(T0);
    const token = a.newSession("u1");
    at(T0 + 3600);
    expect(a.sessionUser(token)).toBe("u1");
    expect(lastUsed()).toBe(T0);
    at(T0 + 3601);
    expect(a.sessionUser(token)).toBe("u1");
    expect(lastUsed()).toBe(T0 + 3601);
    at(T0 + 3601 + 7 * DAY); // more than 7 days after sign-in, but not after the last use
    expect(a.sessionUser(token)).toBe("u1");
  });

  test("a session only works for a member", () => {
    addUser("u1", "friend@example.com", "N", 1, 0);
    const a = accounts();
    const token = a.newSession("u1");
    expect(a.sessionUser(token)).toBeNull();
    expect(count("sessions")).toBe(1); // not deleted: they're back in once they're a member
    db.run("UPDATE users SET member = 1 WHERE id = 'u1'");
    expect(a.sessionUser(token)).toBe("u1");
  });

  test("endSession ends only that session", () => {
    addUser("u1");
    const a = accounts();
    const [one, two] = [a.newSession("u1"), a.newSession("u1")];
    a.endSession(one);
    expect(a.sessionUser(one)).toBeNull();
    expect(a.sessionUser(two)).toBe("u1");
    expect(count("sessions")).toBe(1);
  });
});

describe("claimLegacy", () => {
  function setup() {
    addUser("user_A", "a@x.com", "sam rivers", 5);
    addUser("user_B", "b@x.com", "Bo", 6);
    addUser("legacy:Sam", null, "Sam", 1);
    addUser("legacy:Alex", null, "Alex", 2);
    db.run("UPDATE users SET claimable_by = 'user_A' WHERE id = 'legacy:Sam'"); // `links-server claim a@x.com Sam`
    db.exec(`
      INSERT INTO links (group_id, id, url, platform, added_by, added_at) VALUES
        (1, 1, 'https://a.com/1', 'web', 'legacy:Sam', 1), (1, 2, 'https://a.com/2', 'web', 'legacy:Alex', 1),
        (1, 3, 'https://a.com/3', 'web', 'user_A', 1);
      INSERT INTO group_members (group_id, user_id, joined_at) VALUES (1, 'user_A', 1), (1, 'user_B', 1);
      INSERT INTO seen VALUES (1, 'legacy:Sam', 5), (2, 'legacy:Sam', 6), (2, 'user_A', 7), (2, 'legacy:Alex', 8);
      INSERT INTO reactions (link_id, person, emoji) VALUES (1, 'legacy:Sam', '🔥'), (3, 'legacy:Sam', '😂'), (3, 'user_A', '❤️'), (1, 'legacy:Alex', '😮');
    `);
    return accounts();
  }

  test("moves links, receipts, reactions and comments to the account, which takes the name", () => {
    const a = setup();
    db.exec("INSERT INTO comments (link_id, person, body, created_at) VALUES (2, 'legacy:Sam', 'Legacy reply', 1), (2, 'user_A', 'My reply', 2)");
    a.claimLegacy("user_A", "legacy:Sam");
    expect(rows("SELECT person, body FROM comments ORDER BY id")).toEqual([
      { person: "user_A", body: "Legacy reply" }, { person: "user_A", body: "My reply" },
    ]);
    expect(rows("SELECT id, added_by FROM links ORDER BY id")).toEqual([
      { id: 1, added_by: "user_A" }, { id: 2, added_by: "legacy:Alex" }, { id: 3, added_by: "user_A" },
    ]);
    // Where both had seen or reacted to a link, the account's own mark wins.
    expect(rows("SELECT * FROM seen ORDER BY link_id, person")).toEqual([
      { link_id: 1, person: "user_A", seen_at: 5 },
      { link_id: 2, person: "legacy:Alex", seen_at: 8 },
      { link_id: 2, person: "user_A", seen_at: 7 },
    ]);
    expect(rows("SELECT link_id, person, emoji FROM reactions ORDER BY link_id, person")).toEqual([
      { link_id: 1, person: "legacy:Alex", emoji: "😮" },
      { link_id: 1, person: "user_A", emoji: "🔥" },
      { link_id: 3, person: "user_A", emoji: "❤️" },
    ]);
    expect(rows("SELECT id, name FROM users ORDER BY id")).toEqual([
      { id: "legacy:Alex", name: "Alex" }, { id: "user_A", name: "Sam" }, { id: "user_B", name: "Bo" },
    ]);
  });

  test("moves mentions of the legacy person without keeping self-mentions or duplicates", () => {
    const a = setup();
    db.exec(`
      INSERT INTO comments (id, link_id, person, body, created_at) VALUES
        (1, 2, 'user_B', '@Sam', 1), (2, 2, 'user_A', '@Sam', 2), (3, 2, 'user_B', '@Sam', 3);
      INSERT INTO comment_mentions (comment_id, user_id) VALUES
        (1, 'legacy:Sam'), (2, 'legacy:Sam'), (3, 'legacy:Sam'), (3, 'user_A');
    `);
    a.claimLegacy("user_A", "legacy:Sam");
    expect(rows("SELECT * FROM comment_mentions ORDER BY comment_id")).toEqual([
      { comment_id: 1, user_id: "user_A" }, { comment_id: 3, user_id: "user_A" },
    ]);
  });

  test("keeps the blocks and reports on the legacy person, skipping a block of themselves", () => {
    const a = setup();
    db.exec(`
      INSERT INTO blocks VALUES ('user_B', 'legacy:Sam', 1), ('legacy:Sam', 'user_A', 2), ('user_A', 'legacy:Sam', 3);
      INSERT INTO reports (reporter, user_id, reason, snapshot, created_at) VALUES ('user_B', 'legacy:Sam', 'spam', '{}', 1);
      INSERT INTO reports (reporter, link_id, reason, snapshot, created_at) VALUES ('legacy:Sam', 2, 'other', '{}', 2);
    `);
    a.claimLegacy("user_A", "legacy:Sam");
    expect(rows("SELECT blocker, blocked FROM blocks ORDER BY created_at")).toEqual([{ blocker: "user_B", blocked: "user_A" }]);
    expect(rows("SELECT reporter, link_id, user_id FROM reports ORDER BY created_at")).toEqual([
      { reporter: "user_B", link_id: null, user_id: "user_A" },
      { reporter: "user_A", link_id: 2, user_id: null },
    ]);
  });

  test("a name with a listed word is refused when renaming, not at sign-in", () => {
    addUser("user_A");
    const a = accounts();
    expect(() => a.rename("user_A", "the faggot")).toThrow(BadRequest);
    a.upsertUser("user_C", "c@x.com", "Faggot", null); // sign-in keeps WorkOS's name rather than failing
    a.rename("user_A", "Scunthorpe Fan");
    expect(rows("SELECT name FROM users WHERE id = 'user_A'")).toEqual([{ name: "Scunthorpe Fan" }]);
  });

  test("refuses a second claim, a real account, or nobody", () => {
    const a = setup();
    a.claimLegacy("user_A", "legacy:Sam");
    for (const id of ["legacy:Sam", "legacy:Alex", "user_B", "legacy:Nobody", ""]) {
      expect(() => a.claimLegacy("user_A", id)).toThrow(BadRequest);
    }
    expect(rows("SELECT id, name FROM users WHERE id = 'user_B'")).toEqual([{ id: "user_B", name: "Bo" }]);
    expect(rows("SELECT name FROM users WHERE id = 'user_A'")).toEqual([{ name: "Sam" }]);
  });

  test("mePayload: the account with its email, and who an admin let it claim, oldest first", () => {
    const a = setup();
    expect(a.mePayload("user_A")).toEqual({
      user: { id: "user_A", name: "sam rivers", avatar: null, email: "a@x.com" },
      claimable: [{ id: "legacy:Sam", name: "Sam", avatar: null }],
      notifications: { watched: true, reactions: true, catchup: null },
    });
    // Renaming yourself to someone's name doesn't make them yours.
    a.rename("user_B", "Alex");
    expect(a.mePayload("user_B").claimable).toEqual([]);
    expect(() => a.claimLegacy("user_B", "legacy:Alex")).toThrow(BadRequest);
    a.approveClaim("B@X.com", "alex");
    expect(a.mePayload("user_B").claimable).toEqual([{ id: "legacy:Alex", name: "Alex", avatar: null }]);
    db.run("DELETE FROM group_members WHERE user_id = 'user_B'");
    expect(a.mePayload("user_B").claimable).toEqual([]);
    a.claimLegacy("user_A", "legacy:Sam");
    expect(a.mePayload("user_A").claimable).toEqual([]);
  });

  test("approveClaim: one account in the default chat, one unclaimed legacy person", () => {
    const a = setup();
    addUser("legacy:sam", null, "sam", 3);
    addUser("user_C", "c@x.com", "Cy", 7);
    addUser("user_D", "b@x.com", "Bo too", 8);
    const refused = (email: string, name: string) => {
      try {
        a.approveClaim(email, name);
      } catch (e) {
        expect(e).toBeInstanceOf(BadRequest);
        return (e as Error).message;
      }
      throw new Error("approved");
    };
    expect(refused("nobody@x.com", "Alex")).toBe("no account with the email nobody@x.com");
    expect(refused("b@x.com", "Alex")).toBe("more than one account has the email b@x.com");
    expect(refused("c@x.com", "Alex")).toBe("Cy isn't in the default chat, where legacy history is");
    db.run("INSERT INTO group_members (group_id, user_id, joined_at) VALUES (1, 'user_C', 1)");
    expect(refused("c@x.com", "Nobody")).toBe("no unclaimed legacy person called Nobody");
    expect(refused("c@x.com", "SAM")).toBe("more than one legacy person is called SAM; give the exact name");
    expect(a.approveClaim("C@x.com", " sam ").legacy.id).toBe("legacy:sam");
    // A second approval moves it; the first account no longer sees it.
    a.approveClaim("c@x.com", "Sam");
    expect(a.mePayload("user_A").claimable).toEqual([]);
    expect(a.mePayload("user_C").claimable.map((p) => p.id)).toEqual(["legacy:Sam", "legacy:sam"]);
    expect(a.legacyPeople().map((p) => [p.id, p.links, p.claimer])).toEqual([
      ["legacy:Sam", 1, "c@x.com"], ["legacy:Alex", 1, null], ["legacy:sam", 0, "c@x.com"],
    ]);
  });

  test("an approval stays with the account, not its email", () => {
    const a = setup();
    // The approved account moves to another email, and a new account signs in with the old one.
    a.upsertUser("user_A", "new@x.com", "sam rivers", null);
    addUser("user_E", "a@x.com", "Eve", 9);
    db.run("INSERT INTO group_members (group_id, user_id, joined_at) VALUES (1, 'user_E', 1)");
    expect(a.mePayload("user_E").claimable).toEqual([]);
    expect(() => a.claimLegacy("user_E", "legacy:Sam")).toThrow(BadRequest);
    expect(a.mePayload("user_A").claimable.map((p) => p.id)).toEqual(["legacy:Sam"]);
    // Deleting the approved account withdraws the approval.
    db.run("DELETE FROM users WHERE id = 'user_A'");
    expect(rows("SELECT claimable_by FROM users WHERE id = 'legacy:Sam'")).toEqual([{ claimable_by: null }]);
    expect(a.mePayload("user_E").claimable).toEqual([]);
  });
});

describe("mintSession", () => {
  test("reuses an account by email, in any case, and keeps its name", () => {
    addUser("user_A", "Friend@Example.com", "Riley");
    const a = accounts();
    expect(a.sessionUser(a.mintSession("friend@example.COM", "Ignored"))).toBe("user_A");
    expect(rows("SELECT name FROM users WHERE id = 'user_A'")).toEqual([{ name: "Riley" }]);
  });

  test("makes them a member: the admin minting it vouches for them", () => {
    addUser("user_A", "friend@example.com", "Riley", 1, 0);
    const a = accounts();
    expect(a.sessionUser(a.mintSession("friend@example.com"))).toBe("user_A");
  });

  test("creates a local account named after the email or the given name", () => {
    const a = accounts();
    const id = a.sessionUser(a.mintSession("sam@x.com"));
    expect(id).toMatch(/^local_[0-9a-f]{16}$/);
    expect(rows("SELECT email, name FROM users")).toEqual([{ email: "sam@x.com", name: "Sam" }]);
    expect(a.sessionUser(a.mintSession("sam@x.com", "Other"))).toBe(id!);
    const named = a.sessionUser(a.mintSession("jo@x.com", "Jo Jo"));
    expect(rows(`SELECT name FROM users WHERE id = '${named}'`)).toEqual([{ name: "Jo Jo" }]);
  });

  test("never signs in as a legacy person", () => {
    addUser("legacy:Sam", "sam@x.com", "Sam");
    const a = accounts();
    expect(a.sessionUser(a.mintSession("sam@x.com"))).toMatch(/^local_/);
  });
});

describe("deleteUser", () => {
  const workosCalls: { method: string; path: string; auth: string | null }[] = [];
  let workosStatus = 200;
  // Not stubServer, which routes by exact path: this one's path carries the user id.
  const deletes = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    fetch(req) {
      workosCalls.push({ method: req.method, path: new URL(req.url).pathname, auth: req.headers.get("authorization") });
      return new Response(workosStatus < 300 ? null : "nope", { status: workosStatus });
    },
  });
  let consoleError: ReturnType<typeof spyOn>;
  beforeAll(() => {
    consoleError = spyOn(console, "error").mockImplementation(() => {});
  });
  beforeEach(() => {
    workosCalls.length = 0;
    workosStatus = 200;
  });
  afterAll(() => {
    consoleError.mockRestore();
    deletes.stop(true);
  });

  const thumb = (id: number) => join(tmp.dir, "thumbs", String(id));

  function setup(over: Partial<Config> = {}) {
    addUser("user_A", "a@x.com", "Riley");
    addUser("user_B", "b@x.com", "Bo");
    db.exec(`
      INSERT INTO links (group_id, id, url, platform, thumb_type, added_by, added_at) VALUES
        (1, 1, 'https://a.com/1', 'web', 'image/png', 'user_A', 1), (1, 2, 'https://a.com/2', 'web', NULL, 'user_A', 1),
        (1, 3, 'https://a.com/3', 'web', 'image/png', 'user_B', 1);
      INSERT INTO seen VALUES (1, 'user_B', 5), (3, 'user_A', 6), (3, 'user_B', 7);
      INSERT INTO reactions (link_id, person, emoji) VALUES (1, 'user_B', '🔥'), (3, 'user_A', '😂'), (3, 'user_B', '❤️');
    `);
    for (const id of [1, 3]) writeFileSync(thumb(id), "png");
    const a = accounts({ workosApi: `http://127.0.0.1:${deletes.port}`, dataDir: tmp.dir, ...over });
    for (const user of ["user_A", "user_A", "user_B"]) a.newSession(user);
    return a;
  }

  test("deletes the account, its sessions, marks, reactions, and the links it sent with their thumbnails", async () => {
    const a = setup();
    db.exec(`INSERT INTO comments (link_id, person, body, created_at) VALUES
      (1, 'user_B', 'On a deleted link', 1), (3, 'user_A', 'Deleted author', 2), (3, 'user_B', 'Keep this', 3)`);
    expect(await a.deleteUser("user_A")).toEqual({ links: 2, workos: "skipped" });
    expect(rows("SELECT link_id, person, body FROM comments")).toEqual([{ link_id: 3, person: "user_B", body: "Keep this" }]);
    expect(rows("SELECT id FROM users")).toEqual([{ id: "user_B" }]);
    expect(rows("SELECT user_id FROM sessions")).toEqual([{ user_id: "user_B" }]);
    expect(rows("SELECT id, added_by FROM links ORDER BY id")).toEqual([{ id: 3, added_by: "user_B" }]);
    expect([existsSync(thumb(1)), existsSync(thumb(3))]).toEqual([false, true]);
    // Everyone else's marks and reactions on her links went with them; on other links they stay.
    expect(rows("SELECT link_id, person FROM seen ORDER BY link_id")).toEqual([{ link_id: 3, person: "user_B" }]);
    expect(rows("SELECT link_id, person FROM reactions ORDER BY link_id")).toEqual([{ link_id: 3, person: "user_B" }]);
    expect(workosCalls).toEqual([]); // no API key
  });

  test("an account made later with the same id starts empty", async () => {
    const a = setup();
    await a.deleteUser("user_A");
    a.upsertUser("user_A", "a@x.com", "Riley", null); // signing in again with the same WorkOS user
    expect(rows("SELECT id FROM links WHERE added_by = 'user_A'")).toEqual([]);
    expect(a.mePayload("user_A").claimable).toEqual([]);
  });

  test("withdraws the legacy people an admin let the account claim", async () => {
    const a = setup();
    addUser("legacy:Kim", null, "Kim", 0);
    db.run("UPDATE users SET claimable_by = 'user_A' WHERE id = 'legacy:Kim'");
    await a.deleteUser("user_A");
    expect(rows("SELECT claimable_by FROM users WHERE id = 'legacy:Kim'")).toEqual([{ claimable_by: null }]);
    // A new account with the same email gets nothing.
    addUser("user_N", "a@x.com", "New", 9);
    db.run("INSERT OR IGNORE INTO group_members (group_id, user_id, joined_at) VALUES (1, 'user_N', 9)");
    expect(a.mePayload("user_N").claimable).toEqual([]);
  });

  test("deleting everyone leaves nothing behind", async () => {
    const a = setup();
    await a.deleteUser("user_A");
    await a.deleteUser("user_B");
    expect([count("users"), count("sessions"), count("links"), count("seen"), count("reactions")]).toEqual([0, 0, 0, 0, 0]);
    expect(existsSync(thumb(3))).toBe(false);
  });

  test("an id with nothing tied to it is a no-op", async () => {
    const a = setup();
    expect(await a.deleteUser("user_Nobody")).toEqual({ links: 0, workos: "skipped" });
    expect([count("users"), count("sessions"), count("links"), count("seen"), count("reactions")]).toEqual([2, 3, 3, 3, 3]);
  });

  test("with an API key, deletes the WorkOS user too", async () => {
    expect((await setup({ workosApiKey: "sk_test_1" }).deleteUser("user_A")).workos).toBe("deleted");
    expect(workosCalls).toEqual([{ method: "DELETE", path: "/user_management/users/user_A", auth: "Bearer sk_test_1" }]);
  });

  test("a WorkOS user that's already gone counts as deleted", async () => {
    workosStatus = 404;
    expect((await setup({ workosApiKey: "sk_test_1" }).deleteUser("user_A")).workos).toBe("deleted");
  });

  test("a WorkOS failure is logged, and the Links account is gone anyway", async () => {
    workosStatus = 500;
    expect(await setup({ workosApiKey: "sk_test_1" }).deleteUser("user_A")).toEqual({ links: 2, workos: "failed" });
    expect(rows("SELECT id FROM users")).toEqual([{ id: "user_B" }]);
    expect(consoleError).toHaveBeenLastCalledWith(expect.stringContaining("WorkOS delete user user_A failed (500): nope"));

    const unreachable = accounts({ workosApiKey: "sk_test_1", workosApi: `http://127.0.0.1:${closedPort()}` });
    expect((await unreachable.deleteUser("user_B")).workos).toBe("failed");
    expect(count("users")).toBe(0);
  });

  test("never calls WorkOS for people it didn't sign in (mint-session's local_ ids)", async () => {
    const a = setup({ workosApiKey: "sk_test_1" });
    const local = a.sessionUser(a.mintSession("local@x.com"))!;
    expect((await a.deleteUser(local)).workos).toBe("skipped");
    expect(workosCalls).toEqual([]);
  });

  test("usersWithEmail: any case, oldest first, never legacy people", () => {
    addUser("user_A", "Sam@X.com", "Sam", 2);
    addUser("local_1", "sam@x.com", "Sam L", 1);
    addUser("legacy:Sam", "sam@x.com", "Sam", 0);
    addUser("user_B", "other@x.com", "Bo", 3);
    expect(accounts().usersWithEmail("SAM@x.com").map((u) => u.id)).toEqual(["local_1", "user_A"]);
    expect(accounts().usersWithEmail("nobody@x.com")).toEqual([]);
  });
});

describe("authorizeUrl", () => {
  const CHALLENGE = "c".repeat(43);
  const setUp = { workosClientId: "client_1", workosApi: "https://auth.example.com", publicUrl: "https://links.example.com" };

  test("sends the PKCE challenge to AuthKit", () => {
    const url = new URL(accounts(setUp).authorizeUrl(CHALLENGE, "st", "sign-up"));
    expect(url.origin + url.pathname).toBe("https://auth.example.com/user_management/authorize");
    expect(Object.fromEntries(url.searchParams)).toEqual({
      client_id: "client_1", response_type: "code", provider: "authkit",
      redirect_uri: "https://links.example.com/auth/callback", code_challenge: CHALLENGE,
      code_challenge_method: "S256", state: "st", screen_hint: "sign-up",
    });
  });

  test.each([["sign-in", "sign-in"], ["sign-up", "sign-up"], ["signup", null], ["", null], [null, null], [undefined, null]])(
    "screen_hint %p -> %p", (hint, want) => {
      expect(new URL(accounts(setUp).authorizeUrl(CHALLENGE, "", hint)).searchParams.get("screen_hint")).toBe(want);
    });

  test.each([["A".repeat(43)], ["a-_0".repeat(16)], ["x".repeat(128)]])("accepts challenge %p", (challenge) => {
    expect(() => accounts(setUp).authorizeUrl(challenge, "")).not.toThrow();
  });

  test.each([["c".repeat(42)], ["c".repeat(129)], [`${"c".repeat(42)}=`], [`${"c".repeat(42)}/`], [`${"c".repeat(42)}+`], [""]])(
    "rejects challenge %p", (challenge) => {
      expect(() => accounts(setUp).authorizeUrl(challenge, "")).toThrow(BadRequest);
    });

  test("state is capped at 200 characters", () => {
    expect(() => accounts(setUp).authorizeUrl(CHALLENGE, "s".repeat(200))).not.toThrow();
    expect(() => accounts(setUp).authorizeUrl(CHALLENGE, "s".repeat(201))).toThrow(BadRequest);
  });

  test("503 when sign-in isn't set up", () => {
    const e = (() => {
      try {
        accounts().authorizeUrl(CHALLENGE, "");
      } catch (e) {
        return e;
      }
    })();
    expect(e).toBeInstanceOf(AuthError);
    expect((e as AuthError).status).toBe(503);
  });
});

describe("signIn (WorkOS stub)", () => {
  const VERIFIER = "v".repeat(43);
  const requests: { body: Record<string, any>; headers: Headers }[] = [];
  const USERS: Record<string, object> = {
    good: { id: "user_01", email: "Friend@Example.com", email_verified: true, first_name: "Riley", profile_picture_url: "https://cdn/r.png" },
    team: { id: "user_02", email: "jane.doe@team.test", email_verified: true, first_name: "", profile_picture_url: null },
    upper: { id: "user_03", email: "BOB.SMITH@team.test", email_verified: true },
    stranger: { id: "user_04", email: "stranger@evil.test", email_verified: true },
    unverified: { id: "user_05", email: "friend2@team.test", email_verified: false },
    noemail: { id: "user_06" },
    relay: { id: "user_07", email: "x7k2@privaterelay.appleid.com", email_verified: true },
    relayUnverified: { id: "user_08", email: "q9p1@privaterelay.appleid.com", email_verified: false },
  };
  const workos = stubServer({
    "/user_management/authenticate": async (req) => {
      const body = await req.json() as Record<string, any>;
      requests.push({ body, headers: req.headers });
      if (body.code === "message") return Response.json({ message: "Too many requests." }, { status: 429 });
      if (body.code === "html") return new Response("<html>Bad gateway</html>", { status: 502 });
      if (body.code_verifier !== VERIFIER) {
        return Response.json({ error: "invalid_grant", error_description: "Invalid code verifier." }, { status: 400 });
      }
      const user = USERS[body.code];
      if (!user) return Response.json({ error: "invalid_grant", error_description: "Invalid authorization code." }, { status: 400 });
      return Response.json({ user, access_token: "jwt", refresh_token: "refresh" });
    },
  });
  let consoleError: ReturnType<typeof spyOn>;
  beforeAll(() => {
    consoleError = spyOn(console, "error").mockImplementation(() => {});
  });
  afterAll(() => {
    consoleError.mockRestore();
    workos.stop();
  });

  const signer = (over: Partial<Config> = {}) => accounts({ workosClientId: "client_1", workosApi: workos.origin, ...over });
  // Good, team and upper have admin invites sent to their email addresses.
  beforeEach(() => {
    for (const email of ["friend@example.com", "jane.doe@team.test", "bob.smith@team.test"]) signer().createInvite(null, email);
  });
  const authError = async (p: Promise<unknown>) => {
    const e = await p.then(() => null, (e) => e);
    expect(e).toBeInstanceOf(AuthError);
    return e as AuthError;
  };

  test("exchanges the code and starts a session", async () => {
    const res = await signer().signIn("good", VERIFIER, "Links/1 CFNetwork");
    expect(res.token).toMatch(TOKEN_RE);
    expect(res.user).toEqual({ id: "user_01", name: "Riley", avatar: "https://cdn/r.png", email: "Friend@Example.com" });
    expect(res.claimable).toEqual([]);
    expect(signer().sessionUser(res.token)).toBe("user_01");
    const { body, headers } = requests.at(-1)!;
    expect(body).toEqual({
      client_id: "client_1", grant_type: "authorization_code", code: "good", code_verifier: VERIFIER, user_agent: "Links/1 CFNetwork",
    });
    expect(headers.get("content-type")).toBe("application/json");
  });

  test("sends the API key as client_secret only when set, and caps user_agent", async () => {
    await signer({ workosApiKey: "sk_test_x" }).signIn("good", VERIFIER, "u".repeat(500));
    expect(requests.at(-1)!.body.client_secret).toBe("sk_test_x");
    expect(requests.at(-1)!.body.user_agent).toBe("u".repeat(300));
  });

  test.each([
    ["bad verifier", "good", "w".repeat(43), "Invalid code verifier."],
    ["unknown code", "nope", VERIFIER, "Invalid authorization code."],
    ["message only", "message", VERIFIER, "Too many requests."],
    ["not JSON", "html", VERIFIER, "Sign-in failed. Try again."],
  ])("a WorkOS error (%s) is a 400 with its message", async (_, code, verifier, message) => {
    const e = await authError(signer().signIn(code, verifier, ""));
    expect(e.status).toBe(400); // not 401, which the app reads as "your session ended"
    expect(e.message).toBe(message);
    expect(count("sessions")).toBe(0);
  });

  test("no invite or unknown invite: open an account and session without any chats", async () => {
    const a = signer();
    const stranger = await a.signIn("stranger", VERIFIER, "");
    expect(stranger.group_id).toBeNull();
    expect(a.sessionUser(stranger.token)).toBe("user_04");
    const missingEmail = await a.signIn("noemail", VERIFIER, "", "x".repeat(43));
    expect(missingEmail.group_id).toBeNull();
    expect(a.sessionUser(missingEmail.token)).toBe("user_06");
    expect([count("users"), count("sessions"), count("group_members")]).toEqual([2, 2, 0]);
  });

  test("an invite lets someone in, once, and they stay a member", async () => {
    const a = signer();
    a.upsertUser("host", "host@example.com", "Riley", null);
    db.run("UPDATE users SET member = 1 WHERE id = 'host'");
    const { invite, token } = a.createInvite("host", undefined);
    const res = await a.signIn("stranger", VERIFIER, "", token);
    expect(a.sessionUser(res.token)).toBe("user_04");
    expect(rows("SELECT used_by FROM invites WHERE used_at IS NOT NULL ORDER BY id")).toEqual([{ used_by: "user_04" }]);
    expect(a.pendingInvites("host")).toEqual([]);
    expect(a.revokeInvite("host", invite.id)).toBe(false); // used, so not revocable
    expect((await a.signIn("stranger", VERIFIER, "")).user.id).toBe("user_04"); // no link needed now
    // The used link doesn't connect anyone else to the inviter.
    expect((await a.signIn("noemail", VERIFIER, "", token)).group_id).toBeNull();
    expect(rows("SELECT group_id FROM group_members WHERE user_id = 'user_06'")).toEqual([]);
  });

  test("an invite sent to an email needs that email verified", async () => {
    const a = signer();
    const { token } = a.createInvite(null, "friend2@team.test");
    expect((await a.signIn("unverified", VERIFIER, "", token)).group_id).toBeNull();
    expect(a.pendingInvite(token)).not.toBeNull();
    expect((await a.signIn("unverified", VERIFIER, "")).group_id).toBeNull();
    // Nor can someone else redeem an email-bound invite, even with its link.
    expect((await a.signIn("stranger", VERIFIER, "", token)).group_id).toBeNull();
    expect(a.pendingInvite(token)).not.toBeNull();
    expect(count("group_members")).toBe(0);
  });

  test("a verified email and its invite link open only the inviter's chat on first sign-in", async () => {
    const a = signer();
    a.upsertUser("host", "host@example.com", "Host", null);
    db.run("UPDATE users SET member = 1 WHERE id = 'host'");
    const { token } = a.createInvite("host", "stranger@evil.test");
    const signed = await a.signIn("stranger", VERIFIER, "", token);
    expect(signed.group_id).toBeNumber();
    expect(db.query("SELECT user_id FROM group_members WHERE group_id = ? ORDER BY user_id").all(signed.group_id))
      .toEqual([{ user_id: "host" }, { user_id: signed.user.id }]);
    expect(count("group_members")).toBe(2);
    expect(a.pendingInvite(token)).toBeNull();
  });

  test("Hide My Email: the email invite link still works with a verified relay", async () => {
    const a = signer();
    const { token } = a.createInvite(null, "friend2@team.test");
    expect((await a.signIn("relayUnverified", VERIFIER, "", token)).group_id).toBeNull();
    expect(a.pendingInvite(token)).not.toBeNull();
    expect((await a.signIn("relay", VERIFIER, "", token)).user.id).toBe("user_07");
    expect(a.pendingInvite(token)).toBeNull();
  });

  test("an admin's invite (links-server invite) has no inviter and lets in whoever uses it", async () => {
    const a = signer();
    const { token } = a.createInvite(null, null);
    expect(a.pendingInvite(token)).toMatchObject({ invited_by: null, inviter: null });
    expect(await a.signIn("stranger", VERIFIER, "", token)).toMatchObject({ user: { id: "user_04" }, group_id: null });
    expect(rows("SELECT group_id FROM group_members WHERE user_id = 'user_04'")).toEqual([]);
    expect(a.pendingInvite(token)).toBeNull();
  });

  test("invite limits: a bad email, too many pending", () => {
    const a = signer();
    a.upsertUser("host", "friend@example.com", "Riley", null);
    expect(() => a.createInvite("host", "not an email")).toThrow("doesn't look like an email");
    for (let i = 0; i < MAX_PENDING_INVITES; i++) a.createInvite("host", null);
    expect(() => a.createInvite("host", null)).toThrow("Cancel some first");
  });

  test("invites hidden for verified existing direct partners do not count toward the limit", () => {
    const a = signer();
    a.mintSession("host@example.com", "Host");
    a.mintSession("recipient@example.com", "Recipient");
    const host = a.usersWithEmail("host@example.com")[0]!;
    for (let i = 0; i < MAX_PENDING_INVITES; i++) a.createInvite(host.id, "recipient@example.com");
    expect(a.pendingInvites(host.id)).toEqual([]);
    expect(() => a.createInvite(host.id, "new@example.com")).not.toThrow();
    expect(a.pendingInvites(host.id)).toHaveLength(1);
  });

  test.each([["team", "Jane Doe"], ["upper", "Bob Smith"]])("with no first name, %s is named from the email: %p", async (code, name) => {
    expect((await signer().signIn(code, VERIFIER, "")).user.name).toBe(name);
  });

  test("with no name or email, 'Someone'", async () => {
    const { token } = signer().createInvite(null, null);
    expect((await signer().signIn("noemail", VERIFIER, "", token)).user).toMatchObject({ name: "Someone", email: "" });
  });

  test("signing in again keeps the name chosen in the app", async () => {
    const a = signer();
    await a.signIn("good", VERIFIER, "");
    a.rename("user_01", "Rye");
    expect((await a.signIn("good", VERIFIER, "")).user.name).toBe("Rye");
    expect([count("users"), count("sessions")]).toEqual([1, 2]);
  });

  test("missing set-up or input fails before calling WorkOS", async () => {
    const before = requests.length;
    expect((await authError(signer({ workosClientId: "" }).signIn("good", VERIFIER, ""))).status).toBe(503);
    expect((await authError(signer().signIn("", VERIFIER, ""))).status).toBe(400);
    expect((await authError(signer().signIn("good", "", ""))).status).toBe(400);
    expect(requests.length).toBe(before);
  });

  test("WorkOS unreachable: fails without starting a session", async () => {
    await expect(signer({ workosApi: `http://127.0.0.1:${closedPort()}` }).signIn("good", VERIFIER, "")).rejects.toThrow();
    expect([count("users"), count("sessions")]).toEqual([0, 0]);
  });
});
