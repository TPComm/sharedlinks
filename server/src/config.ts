import { resolve } from "node:path";

export type WalletPassConfig = {
  passTypeId: string;
  teamId: string;
  wwdrCertFile: string;
} & (
  | { certP12: string; certPassword: string }
  | { certFile: string; keyFile: string; keyPassphrase: string }
);

export interface Config {
  port: number;
  hostname: string;
  /** SQLite database and cached thumbnails live here. */
  dataDir: string;
  /** Where phones reach this server; AuthKit redirects to `${publicUrl}/auth/callback`. */
  publicUrl: string;
  /** The iOS app's URL scheme; /auth/callback bounces the code there. */
  appScheme: string;
  /** Sessions expire after this many days without use. */
  sessionDays: number;
  workosClientId: string;
  /** Optional: with PKCE the code exchange works without it. */
  workosApiKey: string;
  workosApi: string;
  adminEmails: string[];
  allowOpenSignup: boolean;
  allowChatInviteLinks: boolean;
  allowCommentPhotos: boolean;
  rateLimitMultiplier: number;
  /**
   * The old ALLOWED_EMAILS guest list (emails or "@domain.com"). Only the v7 migration reads it, to
   * decide who of those already signed up stays in.
   */
  legacyAllowedEmails: string[];
  /** Let preview fetches reach private/loopback addresses. Only for tests. */
  allowPrivateNetwork: boolean;
  /** Log one line per request. */
  logRequests: boolean;
  /** Shown on /support, the page the App Store listing's Support URL points at. SUPPORT_EMAIL overrides it. */
  supportEmail: string;
  /** `TEAMID.bundleid` of each app that may open this server's links (universal links). Empty = no apple-app-site-association. */
  appleAppIds: string[];
  /** The app's numeric App Store ID, for the Smart App Banner on the web pages. Empty = no banner. */
  appStoreId: string;
  minBuild: number;
  /** Pause between re-fetches of old links' previews after an upgrade; 0 turns that off. */
  previewBackfillMs: number;
  catchupIntervalMs: number;
  /** Push notifications (APNs). Without a key, push is off. */
  apnsTeamId: string;
  /** The app's bundle id (LINKS_BUNDLE_ID in ios/Config.xcconfig). */
  apnsTopic: string;
  /** One token-based (.p8) key, made for both Sandbox and Production. */
  apnsKey: { keyId: string; keyFile: string } | null;
  /** Overridable for tests, like workosApi. */
  apnsHosts: Record<ApnsEnv, string>;
  walletPass: WalletPassConfig | null;
}

export type ApnsEnv = "production" | "sandbox";

/** Same as LINKS_SUPPORT_URL in ios/Config.xcconfig. */
export const DEFAULT_SUPPORT_EMAIL = "support@tpcomm.co";

export function parseBuildNumber(value: string | null | undefined): number | null {
  if (value == null || !/^\d+$/.test(value)) return null;
  const build = Number(value);
  return Number.isSafeInteger(build) ? build : null;
}

const enabledByDefault = (value: string | undefined) => value !== "0" && value?.toLowerCase() !== "false";

export function configFromEnv(env: Record<string, string | undefined> = process.env): Config {
  const port = Number(env.PORT ?? 8000);
  const rateLimitMultiplier = Number(env.RATE_LIMIT_MULTIPLIER?.trim() || "1");
  const passTypeId = env.WALLET_PASS_TYPE_ID?.trim();
  const teamId = (env.WALLET_TEAM_ID ?? env.APNS_TEAM_ID)?.trim();
  const certFile = env.WALLET_PASS_CERT_FILE?.trim();
  const keyFile = env.WALLET_PASS_KEY_FILE?.trim();
  const certP12 = env.WALLET_PASS_CERT_P12?.trim();
  const signer = certP12
    ? { certP12, certPassword: env.WALLET_PASS_CERT_PASSWORD ?? "" }
    : certFile && keyFile
      ? { certFile: resolve(certFile), keyFile: resolve(keyFile), keyPassphrase: env.WALLET_PASS_KEY_PASSPHRASE ?? "" }
      : null;
  const wwdrCertFile = env.WALLET_WWDR_CERT_FILE?.trim();
  return {
    port,
    hostname: env.HOST ?? "0.0.0.0",
    dataDir: resolve(env.DATA_DIR ?? "data"),
    publicUrl: (env.PUBLIC_URL ?? `http://localhost:${port}`).replace(/\/+$/, ""),
    appScheme: env.APP_SCHEME ?? "sharedlinks",
    sessionDays: Number(env.SESSION_DAYS ?? 90),
    workosClientId: env.WORKOS_CLIENT_ID ?? "",
    workosApiKey: env.WORKOS_API_KEY ?? "",
    workosApi: (env.WORKOS_API ?? "https://api.workos.com").replace(/\/+$/, ""),
    adminEmails: (env.ADMIN_EMAILS ?? "").split(",").map((email) => email.trim().toLowerCase()).filter(Boolean),
    allowOpenSignup: enabledByDefault(env.ALLOW_OPEN_SIGNUP),
    allowChatInviteLinks: enabledByDefault(env.ALLOW_CHAT_INVITE_LINKS),
    allowCommentPhotos: enabledByDefault(env.ALLOW_COMMENT_PHOTOS),
    rateLimitMultiplier: Number.isFinite(rateLimitMultiplier) && rateLimitMultiplier >= 0 ? rateLimitMultiplier : 1,
    legacyAllowedEmails: (env.ALLOWED_EMAILS ?? "")
      .split(",")
      .map((e) => e.trim().toLowerCase())
      .filter(Boolean),
    allowPrivateNetwork: false,
    logRequests: true,
    supportEmail: env.SUPPORT_EMAIL?.trim() || DEFAULT_SUPPORT_EMAIL,
    previewBackfillMs: Number(env.PREVIEW_BACKFILL_MS ?? 5000),
    catchupIntervalMs: Number(env.CATCHUP_INTERVAL_MS ?? 60_000),
    // Not lowercased: team IDs are upper case.
    appleAppIds: (env.APPLE_APP_IDS ?? "")
      .split(",")
      .map((id) => id.trim())
      .filter(Boolean),
    appStoreId: env.APP_STORE_ID?.trim() ?? "",
    minBuild: parseBuildNumber(env.MIN_BUILD?.trim()) ?? 0,
    apnsTeamId: env.APNS_TEAM_ID?.trim() ?? "",
    apnsTopic: env.APNS_TOPIC?.trim() ?? "",
    apnsKey: env.APNS_KEY_ID?.trim() && env.APNS_KEY_FILE?.trim()
      ? { keyId: env.APNS_KEY_ID.trim(), keyFile: resolve(env.APNS_KEY_FILE.trim()) }
      : null,
    apnsHosts: {
      production: (env.APNS_HOST ?? "https://api.push.apple.com").replace(/\/+$/, ""),
      sandbox: (env.APNS_SANDBOX_HOST ?? "https://api.sandbox.push.apple.com").replace(/\/+$/, ""),
    },
    walletPass: passTypeId && teamId && wwdrCertFile && signer ? {
      passTypeId,
      teamId,
      wwdrCertFile: resolve(wwdrCertFile),
      ...signer,
    } : null,
  };
}
