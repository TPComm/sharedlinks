import { expect, test } from "bun:test";
import { startServer } from "../src/app.ts";
import { configFromEnv } from "../src/config.ts";
import { PNG, stubServer, tempDir } from "./unit/helpers.ts";

async function withServer(multiplier: string, run: (context: ReturnType<typeof startServer>) => Promise<void>, host = "127.0.0.1") {
  const dir = tempDir();
  const context = startServer({
    ...configFromEnv({ HOST: host, PORT: "0", DATA_DIR: dir.dir, RATE_LIMIT_MULTIPLIER: multiplier, WORKOS_CLIENT_ID: "client_TEST" }),
    allowPrivateNetwork: true,
    logRequests: false,
    previewBackfillMs: 0,
  });
  try {
    await run(context);
  } finally {
    context.server.stop(true);
    context.app.push.close();
    await context.app.idle();
    context.app.db.close();
    dir.cleanup();
  }
}

function client(port: number | undefined, token?: string, forwarded?: string) {
  if (port === undefined) throw new Error("Expected a TCP listener");
  return (path: string, body?: string | FormData | Uint8Array<ArrayBuffer>, method = body === undefined ? "GET" : "POST") =>
    fetch(`http://127.0.0.1:${port}${path}`, {
      method, body, redirect: "manual",
      headers: {
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
        ...(forwarded ? { "X-Forwarded-For": forwarded } : {}),
        ...(typeof body === "string" ? { "Content-Type": "application/json" } : {}),
      },
    });
}

async function expectLimited(res: Response, seconds = 600) {
  expect(res.status).toBe(429);
  expect(res.headers.get("Retry-After")).toMatch(/^[1-9]\d*$/);
  expect(Number(res.headers.get("Retry-After"))).toBeLessThanOrEqual(seconds);
  expect(await res.json()).toEqual({ error: "Too many requests. Please try again later." });
}

test("link sends are limited by account across IPs and by the rightmost proxy IP across accounts", async () => {
  const preview = stubServer({ "/link": () => new Response("<title>Link preview</title>") });
  try {
    await withServer("0.02", async ({ app, server }) => {
      const [sam, alex, pat] = ["sam", "alex", "pat"].map((name) => app.accounts.mintSession(`${name}@example.test`));
      const anotherSamSession = app.accounts.mintSession("sam@example.test");
      const send = JSON.stringify({ url: preview.origin + "/link", group_id: 1 });
      const first = await client(server.port, sam, "192.0.2.1")("/api/links", send);
      expect(first.status).toBe(201);
      const { link } = await first.json() as { link: { id: number } };
      await expectLimited(await client(server.port, anotherSamSession, "192.0.2.2")("/api/links", send));
      expect((await client(server.port, alex, "192.0.2.1")("/api/links", send)).status).toBe(200);
      await expectLimited(await client(server.port, pat, "192.0.2.2, 192.0.2.1")("/api/links", send));
      expect((await client(server.port, pat, "192.0.2.2")("/api/links", send)).status).toBe(200);

      const swipe = client(server.port, sam, "192.0.2.1");
      for (let i = 0; i < 3; i++) {
        expect((await swipe(`/api/links/${link.id}/seen`, "{}")).status).toBe(200);
        expect((await swipe(`/api/links/${link.id}/react`, '{"emoji":"🔥"}')).status).toBe(200);
      }
      expect((await swipe("/api/state")).status).toBe(200);
      expect(await (await swipe("/healthz")).text()).toBe("ok\n");
    });
  } finally {
    preview.stop();
  }
});

test("photos share a quota with profile uploads; text comments have their own quota", async () => {
  await withServer("0.02", async ({ app, server }) => {
    const token = app.accounts.mintSession("sam@example.test");
    app.db.run("INSERT INTO links (id, group_id, url, platform, added_by, added_at) VALUES (1, 1, 'https://example.test/', 'web', ?, 1)",
      [app.accounts.sessionUser(token)]);
    const request = client(server.port, token);
    expect((await request("/api/me/photo", PNG, "PUT")).status).toBe(200);
    const photo = new FormData();
    photo.set("photo", new File([PNG], "photo.png", { type: "image/png" }));
    await expectLimited(await request("/api/links/1/comments", photo));
    expect((await request("/api/links/1/comments", '{"body":"first"}')).status).toBe(201);
    expect((await request("/api/links/1/comments", '{"body":"second"}')).status).toBe(201);
    await expectLimited(await request("/api/links/1/comments", '{"body":"third"}'));
  });
});

test("invite writes share a quota and reports have a separate one-hour quota", async () => {
  await withServer("0.05", async ({ app, server }) => {
    const request = client(server.port, app.accounts.mintSession("sam@example.test"));
    expect((await request("/api/invites", '{"email":"alex@example.test"}')).status).toBe(201);
    for (const path of ["/api/invites/accept", "/api/groups/1/link", "/api/friend-requests", "/api/wallet/invite-pass/reset"]) {
      await expectLimited(await request(path, "{}"));
    }
    expect((await request("/api/reports", "{}")).status).toBe(400);
    await expectLimited(await request("/api/reports", "{}"), 3600);
  });
});

test("sign-in token exchange uses an IP quota and ignores invalid forwarded addresses", async () => {
  await withServer("0.05", async ({ server }) => {
    const direct = client(server.port);
    const authorize = `/auth/authorize?code_challenge=${"v".repeat(43)}`;
    expect((await direct(authorize)).status).toBe(302);
    expect((await direct("/auth/callback")).status).toBe(302);
    expect((await direct("/api/auth/token", "{}")).status).toBe(400);
    const request = client(server.port, undefined, "192.0.2.1, invalid");
    await expectLimited(await request("/api/auth/token", "{}"));
    expect((await direct(authorize)).status).toBe(302);
    expect((await direct("/auth/callback")).status).toBe(302);
    expect((await client(server.port, undefined, "192.0.2.2")("/api/auth/token", "{}")).status).toBe(400);
  });
});

test("a publicly bound server uses the socket address, not forwarded headers", async () => {
  await withServer("0.05", async ({ server }) => {
    expect((await client(server.port, undefined, "192.0.2.1")("/api/auth/token", "{}")).status).toBe(400);
    await expectLimited(await client(server.port, undefined, "192.0.2.2")("/api/auth/token", "{}"));
  }, "0.0.0.0");
});

test("RATE_LIMIT_MULTIPLIER=0 disables both public and authenticated limits", async () => {
  await withServer("0", async ({ app, server }) => {
    const request = client(server.port, app.accounts.mintSession("sam@example.test"));
    for (let i = 0; i < 31; i++) {
      expect((await request("/api/auth/token", "{}")).status).toBe(400);
      expect((await request("/api/wallet/invite-pass/reset", "{}")).status).toBe(200);
    }
  });
});
