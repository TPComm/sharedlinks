import { afterEach, describe, expect, test } from "bun:test";
import { isAbsolute, join } from "node:path";
import { configFromEnv } from "../../src/config.ts";

describe("configFromEnv", () => {
  test("defaults", () => {
    expect(configFromEnv({})).toEqual({
      port: 8000,
      hostname: "0.0.0.0",
      dataDir: join(process.cwd(), "data"),
      publicUrl: "http://localhost:8000",
      appScheme: "sharedlinks",
      sessionDays: 90,
      workosClientId: "",
      workosApiKey: "",
      workosApi: "https://api.workos.com",
      adminEmails: [],
      allowOpenSignup: true,
      allowChatInviteLinks: true,
      allowCommentPhotos: true,
      rateLimitMultiplier: 1,
      legacyAllowedEmails: [],
      allowPrivateNetwork: false,
      logRequests: true,
      supportEmail: "support@tpcomm.co",
      previewBackfillMs: 5000,
      catchupIntervalMs: 60000,
      appleAppIds: [],
      appStoreId: "",
      minBuild: 0,
      apnsTeamId: "",
      apnsTopic: "",
      apnsKey: null,
      apnsHosts: { production: "https://api.push.apple.com", sandbox: "https://api.sandbox.push.apple.com" },
      walletPass: null,
    });
  });

  test("MIN_BUILD accepts only non-negative safe integers", () => {
    expect(configFromEnv({ MIN_BUILD: " 25 " }).minBuild).toBe(25);
    for (const value of ["", "-1", "2.5", "2e1", "0x20", "invalid", "9007199254740992"]) {
      expect(configFromEnv({ MIN_BUILD: value }).minBuild).toBe(0);
    }
  });

  test("RATE_LIMIT_MULTIPLIER allows zero and positive fractions, and falls back to 1", () => {
    expect(configFromEnv({ RATE_LIMIT_MULTIPLIER: "0" }).rateLimitMultiplier).toBe(0);
    expect(configFromEnv({ RATE_LIMIT_MULTIPLIER: " 0.25 " }).rateLimitMultiplier).toBe(0.25);
    for (const value of ["", " ", "-1", "invalid", "Infinity"]) {
      expect(configFromEnv({ RATE_LIMIT_MULTIPLIER: value }).rateLimitMultiplier).toBe(1);
    }
  });

  test.each([
    ["0", false],
    ["false", false],
    ["FaLsE", false],
    ["1", true],
    ["true", true],
    ["", true],
  ])("kill switch setting %p allows features: %p", (value, allowed) => {
    expect(configFromEnv({
      ALLOW_OPEN_SIGNUP: value, ALLOW_CHAT_INVITE_LINKS: value, ALLOW_COMMENT_PHOTOS: value,
    })).toMatchObject({ allowOpenSignup: allowed, allowChatInviteLinks: allowed, allowCommentPhotos: allowed });
  });

  test("APNs key: one for both environments, only with both its id and file", () => {
    const c = configFromEnv({
      APNS_TEAM_ID: " TEAM ", APNS_TOPIC: "com.tpcomm.links", APNS_KEY_ID: "K1", APNS_KEY_FILE: "keys/apns.p8",
      APNS_HOST: "http://127.0.0.1:9/",
    });
    expect(c.apnsTeamId).toBe("TEAM");
    expect(c.apnsKey).toEqual({ keyId: "K1", keyFile: join(process.cwd(), "keys/apns.p8") });
    expect(configFromEnv({ APNS_KEY_ID: "K1" }).apnsKey).toBeNull();
    expect(c.apnsHosts).toEqual({ production: "http://127.0.0.1:9", sandbox: "https://api.sandbox.push.apple.com" });
  });

  test("passes strings through", () => {
    expect(configFromEnv({
      HOST: "127.0.0.1", APP_SCHEME: "links-dev", WORKOS_CLIENT_ID: "client_1", WORKOS_API_KEY: "sk_test_1",
    })).toMatchObject({ hostname: "127.0.0.1", appScheme: "links-dev", workosClientId: "client_1", workosApiKey: "sk_test_1" });
    expect(configFromEnv({ SUPPORT_EMAIL: " help@example.com " }).supportEmail).toBe("help@example.com");
    expect(configFromEnv({ SUPPORT_EMAIL: " " }).supportEmail).toBe("support@tpcomm.co");
  });

  test("PORT and SESSION_DAYS are numbers; the default PUBLIC_URL follows PORT", () => {
    expect(configFromEnv({ PORT: "9000", SESSION_DAYS: "7" })).toMatchObject({
      port: 9000, sessionDays: 7, publicUrl: "http://localhost:9000",
    });
    expect(configFromEnv({ SESSION_DAYS: "0.5" }).sessionDays).toBe(0.5);
  });

  test.each([
    ["https://links.example.com", "https://links.example.com"],
    ["https://links.example.com/", "https://links.example.com"],
    ["https://links.example.com///", "https://links.example.com"],
    ["https://example.com/links/", "https://example.com/links"],
  ])("PUBLIC_URL %p -> %p", (value, want) => {
    expect(configFromEnv({ PUBLIC_URL: value, PORT: "1234" }).publicUrl).toBe(want);
  });

  test.each([
    ["https://api.workos.com/", "https://api.workos.com"],
    ["http://127.0.0.1:9999//", "http://127.0.0.1:9999"],
  ])("WORKOS_API %p -> %p", (value, want) => {
    expect(configFromEnv({ WORKOS_API: value }).workosApi).toBe(want);
  });

  test.each([
    [" Friend@Example.com , ,@Team.Test,,  ", ["friend@example.com", "@team.test"]],
    ["one@x.com", ["one@x.com"]],
    ["", []],
    [" , , ", []],
  ])("ALLOWED_EMAILS %p -> %p", (value, want) => {
    expect(configFromEnv({ ALLOWED_EMAILS: value }).legacyAllowedEmails).toEqual(want);
  });

  test.each([
    [" ABCDE12345.com.yourname.links , ,FGHIJ67890.co.Example.Links,, ", ["ABCDE12345.com.yourname.links", "FGHIJ67890.co.Example.Links"]],
    ["ABCDE12345.com.yourname.links", ["ABCDE12345.com.yourname.links"]],
    ["", []],
    [" , ", []],
  ])("APPLE_APP_IDS %p -> %p (case kept)", (value, want) => {
    expect(configFromEnv({ APPLE_APP_IDS: value }).appleAppIds).toEqual(want);
  });

  test("APP_STORE_ID is trimmed", () => {
    expect(configFromEnv({ APP_STORE_ID: " 6700000000 " }).appStoreId).toBe("6700000000");
  });

  test.each([
    ["data", join(process.cwd(), "data")],
    ["rel/dir/", join(process.cwd(), "rel/dir")],
    ["/srv/links/", "/srv/links"],
    ["/srv/../var/links", "/var/links"],
  ])("DATA_DIR %p is resolved to %p", (value, want) => {
    const { dataDir } = configFromEnv({ DATA_DIR: value });
    expect(isAbsolute(dataDir)).toBe(true);
    expect(dataDir).toBe(want);
  });

  test("private-network fetches can't be turned on from the environment", () => {
    expect(configFromEnv({ ALLOW_PRIVATE_NETWORK: "1", allowPrivateNetwork: "true" }).allowPrivateNetwork).toBe(false);
  });

  describe("reads process.env by default", () => {
    const saved = process.env.APP_SCHEME;
    afterEach(() => {
      if (saved === undefined) delete process.env.APP_SCHEME;
      else process.env.APP_SCHEME = saved;
    });

    test("APP_SCHEME", () => {
      process.env.APP_SCHEME = "from-process-env";
      expect(configFromEnv().appScheme).toBe("from-process-env");
    });
  });
});
