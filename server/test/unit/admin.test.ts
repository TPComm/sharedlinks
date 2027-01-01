import { expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { startServer } from "../../src/app.ts";
import { configFromEnv } from "../../src/config.ts";
import { defaultGroup } from "../../src/db.ts";
import { fakeApns } from "../apns-fixture.ts";
import { stubServer, tempDir } from "./helpers.ts";

type App = ReturnType<typeof startServer>["app"];
async function withAdminServer(env: Record<string, string>, run: (app: App, url: URL) => Promise<void>) {
  const tmp = tempDir();
  const config = configFromEnv({
    HOST: "127.0.0.1", PORT: "0", DATA_DIR: tmp.dir, PREVIEW_BACKFILL_MS: "0", CATCHUP_INTERVAL_MS: "0", ...env,
  });
  const { app, server } = startServer({ ...config, logRequests: false });
  try {
    await run(app, server.url);
  } finally {
    server.stop(true);
    await app.idle();
    app.push.close();
    app.db.close();
    tmp.cleanup();
  }
}

const headersFor = (token: string, build?: string) => ({
  Authorization: `Bearer ${token}`, ...(build === undefined ? {} : { "X-Links-Build": build }),
});
const notification = { title: "Update available", body: "Get the new version." };
const sendJson = (body: unknown, headers: Record<string, string> = {}) => ({
  method: "POST", headers: { "Content-Type": "application/json", ...headers }, body: JSON.stringify(body),
});
const cookiePair = (setCookie: string) => setCookie.split(";")[0]!;

test("an unset allowlist disables all admin paths", async () => {
  await withAdminServer({}, async (_app, url) => {
    for (const [method, path] of [
      ["GET", "/admin"], ["GET", "/admin/"], ["GET", "/admin/login"], ["POST", "/admin/logout"],
      ["GET", "/admin/api/push/preview"], ["POST", "/admin/api/push"], ["GET", "/admin/not-a-route"],
    ] as const) {
      expect((await fetch(new URL(path, url), { method })).status).toBe(403);
    }
  });
});

test("admin WorkOS sign-in verifies PKCE, the browser state and the verified email; iOS still redirects", async () => {
  const admin = { id: "user_admin", email: "Matt@Example.com", email_verified: true };
  const exchanges: Record<string, string>[] = [];
  const workos = stubServer({
    "/user_management/authenticate": async (req) => {
      const data = await req.json() as Record<string, string>;
      exchanges.push(data);
      return Response.json({ user: data.code === "admin" ? admin : data.code === "unverified"
        ? { ...admin, id: "user_unverified", email_verified: false }
        : { ...admin, id: "user_other", email: "other@example.com" } });
    },
  });
  try {
    await withAdminServer({
      ADMIN_EMAILS: " , MATT@EXAMPLE.COM ,", WORKOS_API: workos.origin, WORKOS_CLIENT_ID: "client_test",
      PUBLIC_URL: "https://links.example.com",
    }, async (app, url) => {
      const get = (path: string, cookie?: string) => fetch(new URL(path, url), {
        redirect: "manual", headers: cookie ? { Cookie: cookie } : undefined,
      });
      const beginLogin = async (code: string) => {
        const response = await get("/admin/login");
        expect(response.status).toBe(302);
        const params = new URL(response.headers.get("location")!).searchParams;
        expect(params.get("redirect_uri")).toBe("https://links.example.com/auth/callback");
        expect(params.get("screen_hint")).toBe("sign-in");
        expect(params.get("code_challenge_method")).toBe("S256");
        const state = response.headers.getSetCookie()[0]!;
        expect(state).toContain("HttpOnly; SameSite=Lax; Secure");
        expect(cookiePair(state)).toEndWith("=" + params.get("state"));
        return { callback: `/auth/callback?code=${code}&state=${params.get("state")}`, cookie: cookiePair(state), params };
      };

      expect(await (await get("/admin")).text()).toContain('href="/admin/login"');
      expect((await get("/admin/api/push/preview")).status).toBe(401);
      expect((await fetch(new URL("/admin/api/push", url), sendJson(notification))).status).toBe(401);
      const ios = await get("/auth/callback?code=ios-code&state=ios-state");
      expect(ios.headers.get("location")).toBe("sharedlinks://auth/callback?code=ios-code&state=ios-state");
      const login = await beginLogin("admin");
      expect((await get(login.callback, "links_admin_state=wrong")).status).toBe(400);
      expect(exchanges).toHaveLength(0);
      const callback = await get(login.callback, login.cookie);
      expect(callback.status).toBe(302);
      expect(callback.headers.get("location")).toBe("/admin");
      expect(exchanges).toHaveLength(1);
      const challenge = createHash("sha256").update(exchanges[0]!.code_verifier!).digest("base64url");
      expect(challenge).toBe(login.params.get("code_challenge")!);
      const [state, session] = callback.headers.getSetCookie();
      expect(state).toContain("Max-Age=0");
      expect(session).toContain("Path=/admin; HttpOnly; SameSite=Lax; Secure");
      expect((await get(login.callback, login.cookie)).status).toBe(400);
      const cookie = cookiePair(session!);
      expect(await (await get("/admin", cookie)).text()).toContain("Send an update push");
      expect((await get("/admin/api/push/preview", cookie)).status).toBe(200);
      const logout = () => fetch(new URL("/admin/logout", url), {
        method: "POST", redirect: "manual", headers: { Cookie: cookie, Origin: "https://links.example.com" },
      });
      expect((await logout()).headers.getSetCookie()[0]).toContain("Max-Age=0");
      expect((await get("/admin/api/push/preview", cookie)).status).toBe(401);

      for (const code of ["other", "unverified"]) {
        const denied = await beginLogin(code);
        const response = await get(denied.callback, denied.cookie);
        expect(response.status).toBe(403);
        expect(response.headers.getSetCookie()).toHaveLength(1);
      }
      expect(app.db.query("SELECT count(*) AS n FROM sessions").get()).toEqual({ n: 0 });
      const member = app.accounts.mintSession("member@example.com");
      const unauthorized = await fetch(new URL("/admin/api/push/preview", url), { headers: headersFor(member) });
      expect(unauthorized.status).toBe(403);
    });
  } finally {
    workos.stop();
  }
});

async function register(url: URL, session: string, token: string, build?: string) {
  expect((await fetch(new URL("/api/devices", url), sendJson({ token, env: "production" }, headersFor(session, build)))).status).toBe(200);
}

test("targets live app sessions by their last reported build, keeps queue badges, and counts APNs failures", async () => {
  const tmp = tempDir();
  const tokens = Array.from({ length: 7 }, (_, index) => String(index + 1).repeat(64));
  const apns = await fakeApns(tmp.dir, tokens[1]);
  try {
    await withAdminServer({ ADMIN_EMAILS: "admin@example.com", ...apns.env }, async (app, url) => {
      const auth = headersFor(app.accounts.mintSession("admin@example.com"));
      const preview = async (query = "") => (await fetch(new URL("/admin/api/push/preview" + query, url), { headers: auth })).json();
      expect(await preview()).toEqual({ devices: 0, users: 0, pushEnabled: true, olderThanBuild: null });
      const [old, unknown, equal, newer, stale, nonmember, widget] = tokens.map((token, i) => ({
        token, session: app.accounts.mintSession(i < 2 ? "reader@example.com" : `reader${i}@example.com`),
      }));
      for (const [device, build] of [[old!, "2"], [unknown!, undefined], [equal!, "5"], [newer!, "6"],
        [stale!, "2"], [nonmember!, "2"], [widget!, "2"]] as const) {
        await register(url, device.session, device.token, build);
      }
      const hash = app.accounts.sessionHash(old!.session);
      for (const build of ["3", "invalid", undefined]) {
        expect((await fetch(new URL("/api/me", url), { headers: headersFor(old!.session, build) })).status).toBe(200);
        expect(app.db.query("SELECT last_build FROM sessions WHERE token_hash = ?").get(hash)).toEqual({ last_build: 3 });
      }
      app.db.run("UPDATE sessions SET last_used = 0 WHERE token_hash = ?", [app.accounts.sessionHash(stale!.session)]);
      app.db.run("UPDATE users SET member = 0 WHERE id = ?", [app.accounts.sessionUser(nonmember!.session)!]);
      app.db.run("UPDATE device_tokens SET kind = 'widgets' WHERE token = ?", [widget!.token]);
      app.db.run("INSERT INTO links (group_id, url, platform, added_by, added_at) VALUES (?, 'https://ex.test/', 'web', ?, 1)",
        [defaultGroup(app.db), app.accounts.sessionUser(equal!.session)!]);
      expect(await preview()).toEqual({ devices: 4, users: 3, pushEnabled: true, olderThanBuild: null });
      expect(await preview("?olderThanBuild=5")).toEqual({ devices: 2, users: 1, pushEnabled: true, olderThanBuild: 5 });

      const sent = await fetch(new URL("/admin/api/push", url), sendJson({ ...notification, olderThanBuild: 5 }, auth));
      expect(sent.status).toBe(200);
      expect(await sent.json()).toEqual({ matched: 2, users: 1, sent: 1, failed: 1, pushEnabled: true });
      expect(apns.received.sort((a, b) => a.path.localeCompare(b.path))).toEqual([old!, unknown!].map(({ token }) => ({
        path: `/3/device/${token}`, type: "alert", priority: "10",
        payload: { aps: { alert: notification, badge: 1, sound: "default" } },
      })));
      expect(app.db.query("SELECT 1 FROM device_tokens WHERE token = ?").get(unknown!.token)).toBeNull();
    });
  } finally {
    apns.stop();
    tmp.cleanup();
  }
});

test("validates inputs and origin and counts devices without sending when APNs is off", async () => {
  await withAdminServer({ ADMIN_EMAILS: "admin@example.com", PUBLIC_URL: "http://links.test" }, async (app, url) => {
    const session = app.accounts.mintSession("admin@example.com");
    const auth = headersFor(session);
    const endpoint = new URL("/admin/api/push", url);
    const preview = new URL("/admin/api/push/preview", url);
    for (const value of ["", "-1", "0", "3.5", "2e1", "9007199254740992"]) {
      preview.searchParams.set("olderThanBuild", value);
      expect((await fetch(preview, { headers: auth })).status).toBe(400);
    }
    for (const invalid of [
      { ...notification, title: "  " }, { ...notification, body: 42 }, { ...notification, body: "🔥".repeat(1024) },
      ...[0, -1, 2.1, "8", Number.MAX_SAFE_INTEGER + 1].map((olderThanBuild) => ({ ...notification, olderThanBuild })),
    ]) {
      expect((await fetch(endpoint, sendJson(invalid, auth))).status).toBe(400);
    }
    expect((await fetch(endpoint, sendJson(notification, { ...auth, Origin: "http://other.test" }))).status).toBe(403);
    const nonJson = { method: "POST", headers: auth, body: JSON.stringify(notification) };
    expect((await fetch(endpoint, nonJson)).status).toBe(400);
    await register(url, session, "a".repeat(64));
    const disabled = await fetch(endpoint, sendJson(notification, auth));
    expect(disabled.status).toBe(200);
    expect(await disabled.json()).toEqual({ matched: 1, users: 1, sent: 0, failed: 0, pushEnabled: false });
  });
});
