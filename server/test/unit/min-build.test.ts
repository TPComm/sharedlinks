import { expect, spyOn, test } from "bun:test";
import { startServer } from "../../src/app.ts";
import { configFromEnv } from "../../src/config.ts";
import { tempDir } from "./helpers.ts";

async function withServer(env: Record<string, string>, run: (url: URL, token: string) => Promise<void>) {
  const dir = tempDir();
  const { app, server } = startServer(configFromEnv({
    HOST: "127.0.0.1", PORT: "0", DATA_DIR: dir.dir, PREVIEW_BACKFILL_MS: "0", ...env,
  }));
  try {
    await run(server.url, app.accounts.mintSession("build@example.test", "Tester"));
  } finally {
    server.stop(true);
    app.push.close();
    await app.idle();
    app.db.close();
    dir.cleanup();
  }
}

test("by default, authenticated requests don't need a build header", async () => {
  await withServer({}, async (url, token) => {
    expect((await fetch(new URL("/api/me", url), { headers: { Authorization: `Bearer ${token}` } })).status).toBe(200);
  });
});

test.each([null, "24"])("logout revokes the session even on outdated builds (%j)", async (build) => {
  await withServer({ MIN_BUILD: "25" }, async (url, token) => {
    const logout = new URL("/api/auth/logout", url);
    const me = new URL("/api/me", url);
    const auth = { Authorization: `Bearer ${token}`, "X-Links-Build": "25" };
    const headers = new Headers(build === null ? {} : { "X-Links-Build": build });
    expect((await fetch(me, { headers: auth })).status).toBe(200);
    expect((await fetch(logout, { method: "POST", headers })).status).toBe(401);
    headers.set("Authorization", auth.Authorization);
    const res = await fetch(logout, { method: "POST", headers });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: true });
    expect((await fetch(me, { headers: auth })).status).toBe(401);
  });
});

test("the build floor runs before authentication and leaves public pages alone", async () => {
  const log = spyOn(console, "log").mockImplementation(() => {});
  try {
    await withServer({ MIN_BUILD: "25", APP_STORE_ID: "123456789" }, async (url, token) => {
      const me = new URL("/api/me", url);
      for (const build of [null, "24", "0", "-1", "25.1", "3e1", "new", "25, 26", "9007199254740992"]) {
        const res = await fetch(me, { headers: build === null ? {} : { "X-Links-Build": build } });
        expect(res.status).toBe(426);
        expect(await res.json()).toEqual({
          error: "Update Links to continue.", code: "update_required", minBuild: 25,
          storeUrl: "https://apps.apple.com/app/id123456789",
        });
      }
      for (const build of ["25", "26"]) {
        expect((await fetch(me, { headers: { "X-Links-Build": build, Authorization: `Bearer ${token}` } })).status).toBe(200);
      }
      expect((await fetch(me, { headers: { "X-Links-Build": "25" } })).status).toBe(401);
      expect((await fetch(new URL("/api/auth/token", url), { method: "POST" })).status).toBe(426);
      expect((await fetch(new URL("/api/unknown", url))).status).toBe(426);
      for (const path of ["/", "/healthz", "/version", "/privacy", "/support", "/changelog"]) {
        expect((await fetch(new URL(path, url))).status).toBe(200);
      }
      const lines = log.mock.calls.map(([message]) => message);
      expect(lines).toContainEqual(expect.stringMatching(/^GET \/api\/me 426 \d+ms build=24$/));
      expect(lines).toContainEqual(expect.stringMatching(/^GET \/api\/me 426 \d+ms$/));
      expect(lines).toContainEqual(expect.stringMatching(/^GET \/api\/me 200 \d+ms build=25$/));
      expect(lines.filter((line) => line.startsWith("GET /api/me 426") && line.includes("build="))).toHaveLength(1);
    });
  } finally {
    log.mockRestore();
  }
});
