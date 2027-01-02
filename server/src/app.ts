import type { Database } from "bun:sqlite";
import { createHash, randomBytes } from "node:crypto";
import { readdirSync, rmSync } from "node:fs";
import { isIP } from "node:net";
import { join } from "node:path";
import { Accounts, AuthError, INVITE_TOKEN_RE, MAX_GROUP_MEMBERS, MAX_PHOTO_BYTES, photoType, publicUser, reportPhoto, validatePhoto } from "./accounts.ts";
import { adminPage } from "./admin.ts";
import { parseBuildNumber, type Config } from "./config.ts";
import { clearPendingRequestsBetween, defaultGroup, deleteEmptyGroups, deleteLink, ensureDirectChatsFor, LEGACY, now, openDatabase, removeDirectChat, sharesGroupWithDirectPeer, SHARED_SENDER_LINK, UNSEEN_LINK, VISIBLE_LINK as VISIBLE, type CommentRow, type GroupRow, type LinkRow, type UserRow } from "./db.ts";
import { BadRequest, canonical, clipText, extractUrl } from "./links.ts";
import { changelogPage, landingPage } from "./landing.ts";
import { REPORT_REASONS } from "./moderation.ts";
import { fetchMetadata, PREVIEW_VERSION } from "./previews.ts";
import { Pusher, type PushOptions } from "./push.ts";
import { createRateLimiter, type RateLimitPolicy } from "./rate-limit.ts";
import { generateInvitePass } from "./wallet.ts";
// Embedded in the compiled binary (bun build --compile), for invite pages and their link previews.
import iconPath from "../../assets/icon/previews/B/default-256.png" with { type: "file" };
import appPreviewPath from "../../assets/landing/inbox.png" with { type: "file" };
import shareSheetPath from "../../assets/landing/share-sheet.webp" with { type: "file" };
import linkReactionsPath from "../../assets/landing/link-reactions.webp" with { type: "file" };
import queueWidgetPath from "../../assets/landing/queue-widget.webp" with { type: "file" };
import { BUILD_COMMIT } from "./version.ts";

// The Unicode RGI set matches whole emoji sequences, not individual emoji code points.
const REACTION_EMOJI = /^\p{RGI_Emoji}$/v;
const MAX_REACTION_BYTES = 64;
const COMMENT_UPLOAD = /^multipart\/form-data(?:\s*;|$)/i;

class NotFound extends Error {}
/** 413, which Bun itself sent before PUT /api/me/photo raised its body limit. */
class TooLarge extends Error {}

const MAX_GROUP_NAME = 60;
const json = (body: unknown, status = 200) =>
  Response.json(body, { status, headers: { "Cache-Control": "no-store" } });

const redirect = (location: string, cookies: string[] = []) => {
  const headers = new Headers({ Location: location, "Cache-Control": "no-store" });
  for (const cookie of cookies) headers.append("Set-Cookie", cookie);
  return new Response(null, { status: 302, headers });
};

async function readJson(req: Request): Promise<Record<string, any>> {
  // Bytes, not characters: the server-wide cap is the photo's, so this is JSON's only one.
  const body = new Uint8Array(await req.arrayBuffer());
  if (body.length > 65536) throw new TooLarge("Request too large.");
  const text = new TextDecoder().decode(body);
  if (!text.trim()) return {};
  try {
    const value = JSON.parse(text);
    return value && typeof value === "object" ? value : {};
  } catch {
    throw new BadRequest("Invalid JSON.");
  }
}

const escapeHtml = (s: string) =>
  s.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

/** The page the App Store listing's Support URL points at (guideline 1.2: published contact information). */
function supportPage(email: string): string {
  const contact = email
    ? `<p>Email <a href="mailto:${escapeHtml(email)}">${escapeHtml(email)}</a>. We read every message.</p>`
    : "<p>Ask the person who runs this Links server.</p>";
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Links Support</title><style>body{font:17px/1.5 -apple-system,system-ui,sans-serif;max-width:36em;margin:3em auto;padding:0 1em}</style></head>
<body><h1>Links Support</h1>${contact}
<p>To report a link or a person, long-press the link in the app and choose <b>Report…</b> or <b>Block…</b>. Reported links are hidden for you straight away.</p>
</body></html>
`;
}

/** Paths that open the app (universal links), claimed before the features that use them ship,
 *  since phones only recheck the file about once a week. */
export const APP_PATHS = ["/l/", "/invite/", "/g/"] as const;

/** The apple-app-site-association file: which apps may open which paths on this host. */
export function appSiteAssociation(appIds: string[]) {
  return {
    applinks: {
      details: [{
        appIDs: appIds,
        // The first match wins, so the excludes go first.
        components: [
          { "/": "/api/*", exclude: true, comment: "JSON API" },
          { "/": "/auth/*", exclude: true, comment: "sign-in redirects" },
          { "/": "/thumbs/*", exclude: true, comment: "thumbnails" },
          { "/": "/l/*", comment: "a link's page" },
          { "/": "/invite/*", comment: "invites" },
          { "/": "/g/*", comment: "chats" },
        ],
      }],
    },
    webcredentials: { apps: appIds },
  };
}

const TOKEN = /^[A-Za-z0-9_-]{1,64}$/;

/** Shown in a browser for a universal link when the app isn't installed (or Safari kept it). */
function openInAppPage(pageUrl: string, appStoreId: string): string {
  const banner = appStoreId
    ? `<meta name="apple-itunes-app" content="app-id=${escapeHtml(appStoreId)}, app-argument=${escapeHtml(pageUrl)}">`
    : "";
  const store = appStoreId
    ? `<p><a href="https://apps.apple.com/app/id${escapeHtml(appStoreId)}">Get Links on the App Store</a>, then open this link again.</p>`
    : "<p>Ask whoever sent it how to get the app, then open this link again.</p>";
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
${banner}<title>Open in Links</title><style>body{font:17px/1.5 -apple-system,system-ui,sans-serif;max-width:36em;margin:3em auto;padding:0 1em}</style></head>
<body><h1>Open this in the Links app</h1><p>This link opens in Links on an iPhone that has the app.</p>${store}
</body></html>
`;
}

/**
 * What an invite link shows in a browser and in Messages' preview: who sent it and how to get in,
 * nothing from the inbox. Loading it never uses the invite up; only signing in does.
 */
function invitePage(config: Config, token: string, invite: { inviter: string | null; group_id?: number | null; open?: boolean } | null): string {
  const appLink = `${config.appScheme}://invite/${token}`;
  const store = config.appStoreId ? `https://apps.apple.com/app/id${encodeURIComponent(config.appStoreId)}` : "";
  const title = !invite ? "This invite doesn't work anymore" : invite.open ? `${invite.inviter ?? "Someone"} invited you to a chat on Links` : invite.inviter ? `${invite.inviter} invited you to Links` : "You're invited to Links";
  const description = invite
    ? invite.open ? "Open this link in Links, then sign in or create an account to join the chat." : "Share articles, videos, recipes, gift ideas and more, and see who's seen them."
    : "It was already used, cancelled, or it expired. Ask for a new one.";
  const banner = invite && config.appStoreId
    ? `<meta name="apple-itunes-app" content="app-id=${escapeHtml(config.appStoreId)}, app-argument=${escapeHtml(`${config.publicUrl}/invite/${token}`)}">`
    : "";
  const steps = invite?.open ? `<p><a class="button" href="${escapeHtml(appLink)}">Open in Links</a></p>` : invite
    ? `<ol><li>${store ? `<a href="${escapeHtml(store)}">Get Links</a>` : "Install Links"} on your iPhone.</li>
<li>Come back here and tap <b>Open in Links</b>. Sign in or create an account if asked.</li></ol>
<p><a class="button" href="${escapeHtml(appLink)}">Open in Links</a></p>`
    : "";
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>${escapeHtml(title)}</title>${banner}
<meta property="og:title" content="${escapeHtml(title)}"><meta property="og:description" content="${escapeHtml(description)}">
<meta property="og:site_name" content="Links"><meta property="og:image" content="${escapeHtml(`${config.publicUrl}/icon.png`)}">
<style>body{font:17px/1.5 -apple-system,system-ui,sans-serif;max-width:30em;margin:3em auto;padding:0 1em}
.button{display:inline-block;background:#1f9d55;color:#fff;padding:.6em 1.4em;border-radius:2em;text-decoration:none;font-weight:600}</style></head>
<body><img src="/icon.png" width="72" height="72" alt="" style="border-radius:16px"><h1>${escapeHtml(title)}</h1><p>${escapeHtml(description)}</p>${steps}
</body></html>
`;
}

function isVideoDestination({ platform, url }: LinkRow): boolean {
  const destination = URL.parse(url);
  if (!destination) return false;
  const { hostname, pathname, searchParams } = destination;
  switch (platform) {
    case "tiktok": return /^\/@[^/]*\/video\/\d+\/?$/.test(pathname);
    case "instagram": return /^\/(?:share\/)?reels?\/[^/]+\/?$/.test(pathname);
    case "youtube": return (pathname === "/watch" && !!searchParams.get("v"))
      || /^\/(?:shorts|live|embed)\/[^/]+\/?$/.test(pathname)
      || (hostname === "youtu.be" && /^\/[^/]+\/?$/.test(pathname));
    default: return false;
  }
}

function linkPage(config: Config, link: LinkRow | null): string {
  const platform = link ? ({ tiktok: "TikTok", instagram: "Instagram", youtube: "YouTube", x: "X", reddit: "Reddit", facebook: "Facebook" }[link.platform] ?? "") : "";
  const title = link ? link.title || (platform ? `${/^(Instagram|X)$/.test(platform) ? "An" : "A"} ${platform} shared on Links` : "A link shared on Links") : "This link isn't available";
  const button = link && platform ? `${isVideoDestination(link) ? "Watch" : "Open"} on ${platform}` : "Open the link";
  const store = config.appStoreId ? `https://apps.apple.com/app/id${encodeURIComponent(config.appStoreId)}` : "/";
  const url = link ? `${config.publicUrl}/l/${link.share_token}` : "";
  const image = `${config.publicUrl}${link?.thumb_type ? `/l/${link.share_token}/image` : "/icon.png"}`;
  const banner = link && config.appStoreId ? `<meta name="apple-itunes-app" content="app-id=${escapeHtml(config.appStoreId)}, app-argument=${escapeHtml(url)}">` : "";
  const og = link ? `<meta property="og:title" content="${escapeHtml(title)}">
<meta property="og:image" content="${escapeHtml(image)}"><meta property="og:site_name" content="Links"><meta property="og:url" content="${escapeHtml(url)}">
${link.thumb_type ? `<meta name="twitter:card" content="summary_large_image">${link.thumb_w ? `<meta property="og:image:width" content="${link.thumb_w}">` : ""}${link.thumb_h ? `<meta property="og:image:height" content="${link.thumb_h}">` : ""}` : ""}` : "";
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex"><title>${escapeHtml(title)}</title>${banner}${og}
<style>
:root{color-scheme:light;--paper:#f6f7f2;--ink:#202c27;--muted:#58655c;--green:#2d6246;--line:#dce2d7;--button-text:#fff}
@media (prefers-color-scheme: dark){:root{color-scheme:dark;--paper:#171f1a;--ink:#e8eee9;--muted:#acbaaf;--green:#a1d4b0;--line:#37463b;--button-text:#171f1a}}
body{background:var(--paper);color:var(--ink);font:17px/1.5 -apple-system,system-ui,sans-serif;max-width:30em;margin:3em auto;padding:0 1em}
img{max-width:100%;border-radius:16px}
a{color:var(--green);text-underline-offset:3px}
a:focus-visible{outline:3px solid var(--green);outline-offset:4px}
.button{display:inline-block;background:var(--green);color:var(--button-text);padding:.6em 1.4em;border-radius:2em;text-decoration:none;font-weight:600}
footer{border-top:1px solid var(--line);margin-top:2em;padding-top:1em;font-size:14px;color:var(--muted)}
</style></head>
<body><main><h1>${escapeHtml(title)}</h1>${link?.thumb_type ? `<img src="${escapeHtml(image)}" alt="">` : ""}${link ? `<p><a class="button" href="${escapeHtml(link.url)}">${escapeHtml(button)}</a></p>` : ""}</main>
${link ? `<footer>Shared with you on Links · <a href="${escapeHtml(store)}">Get the app</a></footer>` : ""}</body></html>`;
}

/**
 * The privacy policy (guideline 5.1.1(i)): the App Store listing's Privacy Policy URL, and the app's
 * account menu and sign-in screen. Keep it in step with ios/Links/PrivacyInfo.xcprivacy.
 */
function privacyPage(email: string, sessionDays: number): string {
  const contact = email
    ? `<a href="mailto:${escapeHtml(email)}">${escapeHtml(email)}</a>`
    : "the person who runs this Links server";
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Links Privacy Policy</title><style>body{font:17px/1.5 -apple-system,system-ui,sans-serif;max-width:36em;margin:3em auto;padding:0 1em}h2{font-size:1.1em;margin-top:1.6em}</style></head>
<body><h1>Links Privacy Policy</h1>
<p>Last updated 23 November 2026.</p>
<p>Links is a private inbox for the links a few friends send each other. This policy covers the Links app and this server, which keeps what the app shows. Questions or requests: ${contact}.</p>

<h2>What Links keeps, and why</h2>
<ul>
<li><b>Your account:</b> your email address, display name and profile photo. They come from WorkOS, our sign-in provider, when you first sign in, and you can change your name and photo in the app; a photo you choose is stored on our server. They sign you in, match invites sent to you, and show your friends who sent what.</li>
<li><b>What you do in Links:</b> the links you send and their notes, your comments and any photos you attach, which links you've seen, your reactions, your private favorites, the reports you make and the people you block. For each link the server also fetches its title, author and thumbnail from the link's page.</li>
<li><b>Invites you send:</b> the email address you invite, if you type one, when the invite expires, and who used it. They start a private chat with your friend; cancelling an invite deletes it. Chat invite links let people already on Links join a chat; their token, creator and creation time are stored until someone in the chat turns the link off or resets it (or the chat is deleted).</li>
<li><b>Signed-in devices:</b> a scrambled (hashed) copy of each device's sign-in token, with when it was created and last used, and the push notification token Apple gives the app on that device, which the server uses to send it notifications.</li>
<li><b>Server logs:</b> request logs show what was asked for (for example, "mark link 12 seen"), whether it worked, how long it took and, when sent, the Links app build number. The server also logs errors and events, which can include a link's address or an account's ID. These logs are used to fix problems.</li>
<li><b>Server health:</b> the server computer's CPU, memory, disk and network use, once a minute. It's about the server, not about you.</li>
<li><b>Backups:</b> a copy of the server's database, made every day.</li>
</ul>
<p>Links uses this only to run the app. There are no ads, no analytics and no tracking, and nothing is sold or shared for marketing.</p>

<h2>Who else sees it</h2>
<ul>
<li><b>The people in your chats</b> see your name and photo. People only lists people you share a chat with. Anyone with a link's share URL can see its title, thumbnail and original URL. Notes, who sent it, comments, reactions and activity stay private to the chat. Favorites are visible only in your account and don't send notifications. Your name and photo can still appear on links in a chat you've left, or under Blocked People for someone who blocked you. Reports and blocks are private: only the person who runs the server reads reports.</li>
<li><b>Comment photos</b> are available only to signed-in members of that chat. They aren't included in public share pages or push notifications. Deleting a comment deletes its photo. If a comment is reported, the report records whether it had a photo, not the image itself.</li>
<li><b>WorkOS</b> runs sign-in. It keeps your email, your sign-in details and the sign-ins you make, and gets the app's name and version and your iOS version when you sign in, plus, like any website, your IP address and browser details while you sign in. See the <a href="https://workos.com/legal/privacy">WorkOS privacy policy</a>.</li>
<li><b>Apple</b> delivers push notifications. For each one, the server sends Apple your device's push token and what the notification shows: who sent a link, nudged you, reacted or commented, the chat's name, the link's title and note (shortened if long), the reaction or shortened comment text, and how many links are in your Queue tab, along with a link to the sender's profile photo for a new link (anyone holding that link can open the photo), and Links' own numbers for the link, its sender, its chat and the comment. See the <a href="https://www.apple.com/legal/privacy/">Apple privacy policy</a>.</li>
<li><b>Grafana Cloud</b> (Grafana Labs) keeps a copy of the server logs, the web server's and the daily backup's own messages, and the server health figures, so problems can be spotted and fixed. See the <a href="https://grafana.com/legal/privacy-policy/">Grafana Labs privacy policy</a>.</li>
<li><b>The company that hosts this server</b> stores it on its computers.</li>
</ul>
<p>Links only uses services like these that protect your data the way this policy describes. When the server fetches a link's preview, the site sees the server, not you. When you open a link, it opens in its own app (such as TikTok or Instagram) or in Safari, and their privacy policies apply there.</p>

<h2>How long it's kept</h2>
<ul>
<li>Your account and what you do in Links: until you delete them, or your account.</li>
<li>A device's sign-in: until you sign out on it, or ${sessionDays} days after it was last used.</li>
<li>A device's push token: until you sign out on it, or Apple tells the server the token no longer works.</li>
<li>Server logs: until the server's system log replaces them with newer ones, usually within a few weeks. Grafana Cloud's copy of the logs and server health figures is kept for up to 31 days.</li>
<li>Backups: the newest 14 days are kept, so anything deleted is gone from the backups within two weeks.</li>
</ul>

<h2>Your choices</h2>
<ul>
<li>Change your display name in the app's account menu. Delete a link you sent, or change its note, from the link's long-press menu.</li>
<li>To delete your account, open the account menu in the app and choose <b>Delete Account</b>. That deletes your account, your sign-ins on every device, the links you sent with their notes and thumbnails (for your friends too), your comments, seen marks, reactions and private favorites, and your WorkOS account.</li>
<li>You can also email ${contact} to ask what Links keeps about you, to correct it, or to delete it.</li>
</ul>

<h2>Changes</h2>
<p>If this policy changes, this page shows the new version and its date.</p>
</body></html>
`;
}

function bearer(req: Request): string | null {
  const auth = req.headers.get("authorization") ?? "";
  return auth.slice(0, 7).toLowerCase() === "bearer " ? auth.slice(7).trim() || null : null;
}

const ADMIN_STATE = "links_admin_state";
const ADMIN_SESSION = "links_admin_session";
const ADMIN_STATE_PREFIX = "admin.";
const ADMIN_LOGIN_SECONDS = 600;
const isAdminPath = (path: string) => path === "/admin" || path.startsWith("/admin/");

function requestCookie(req: Request, name: string): string | null {
  return (req.headers.get("cookie") ?? "").split(";").map((part) => part.trim())
    .find((part) => part.startsWith(name + "="))?.slice(name.length + 1) || null;
}

function olderThanBuild(value: unknown): number | null {
  if (value == null) return null;
  const number = typeof value === "number" ? value : null;
  if (number === null || !Number.isSafeInteger(number) || number < 1) {
    throw new BadRequest("Enter a positive whole build number.");
  }
  return number;
}

export interface AppOptions extends PushOptions {
  /** How long a new link's push waits for its preview (title) before going out without it. */
  previewWaitMs?: number;
  previewNow?: () => number;
}

export function createApp(config: Config, opts: AppOptions = {}) {
  const db = openDatabase(config.dataDir, config.legacyAllowedEmails);
  const accounts = new Accounts(db, config);
  const rateLimit = createRateLimiter(config.rateLimitMultiplier);
  const fetchOpts = { allowPrivateNetwork: config.allowPrivateNetwork };
  const pending = new Set<Promise<void>>();
  function track(task: Promise<void>) {
    const settled: Promise<void> = task.catch((e) => console.error(`push: ${e}`)).finally(() => pending.delete(settled));
    pending.add(settled);
  }
  const push = new Pusher(db, config, accounts, track, opts);
  const adminLogins = new Map<string, { verifier: string; expiresAt: number }>();

  // One fetch per link at a time (a retry during the backfill, an edit mid-fetch): the next waits its turn.
  const latest = new Map<number, Promise<void>>();
  const retries = new Map<number, { attempts: number; after: number }>();
  const retryDelays = [60_000, 300_000, 1_800_000, 7_200_000, 43_200_000];
  const previewNow = opts.previewNow ?? Date.now;
  function failedAttempt(id: number) {
    const attempts = (retries.get(id)?.attempts ?? 0) + 1;
    retries.set(id, { attempts, after: previewNow() + retryDelays[Math.min(attempts - 1, retryDelays.length - 1)]! });
  }
  function queueFetch(id: number, url: string, platform: string): Promise<void> {
    const run = (latest.get(id) ?? Promise.resolve()).then(async () => {
      const result = await fetchMetadata(db, config.dataDir, id, url, platform, fetchOpts).catch((e) => {
        failedAttempt(id);
        try {
          db.run("UPDATE links SET meta = 'failed', preview_v = ? WHERE id = ? AND meta = 'pending'", [PREVIEW_VERSION, id]);
        } catch {}
        throw e;
      });
      const row = db.query("SELECT meta FROM links WHERE id = ?").get(id) as { meta: string } | null;
      if (row?.meta === "failed" || result?.retryThumbnail) failedAttempt(id);
      else retries.delete(id);
    });
    const settled = run.catch(() => {});
    latest.set(id, settled);
    void settled.then(() => { if (latest.get(id) === settled) latest.delete(id); });
    return run;
  }

  function startMetadataFetch(id: number, url: string, platform: string): Promise<void> {
    const task = queueFetch(id, url, platform)
      .catch((e) => console.error(`metadata ${id}: ${e}`))
      .finally(() => pending.delete(task));
    pending.add(task);
    return task;
  }

  // Previews that were mid-fetch when the server last stopped get retried.
  for (const row of db.query("SELECT id, url, platform FROM links WHERE meta = 'pending'").all() as LinkRow[]) {
    startMetadataFetch(row.id, row.url, row.platform);
  }

  // Backfill old previews and retry failures or missing thumbnails with backoff, one at a time.
  function backfillNext() {
    let row: LinkRow | null;
    try {
      const rows = db.query("SELECT id, url, platform, preview_v, meta FROM links WHERE (preview_v < ? OR meta = 'failed' OR (meta = 'done' AND thumb_type IS NULL)) AND meta != 'pending' ORDER BY added_at DESC")
        .all(PREVIEW_VERSION) as LinkRow[];
      row = rows.find((candidate) => {
        if (latest.has(candidate.id)) return false;
        if (candidate.preview_v < PREVIEW_VERSION) return true;
        if (candidate.meta === "done" && !retries.has(candidate.id)) return false;
        if (!retries.has(candidate.id)) failedAttempt(candidate.id);
        return retries.get(candidate.id)!.after <= previewNow();
      }) ?? null;
    } catch (e) {
      return console.error(`backfill stopped: ${e}`); // the database closed under us (shutdown)
    }
    if (!row) {
      setTimeout(backfillNext, config.previewBackfillMs).unref();
      return;
    }
    const task = queueFetch(row.id, row.url, row.platform)
      .catch((e) => {
        console.error(`backfill ${row.id}: ${e}`);
        db.run("UPDATE links SET preview_v = ? WHERE id = ?", [PREVIEW_VERSION, row.id]);
      })
      .finally(() => {
        pending.delete(task);
        setTimeout(backfillNext, config.previewBackfillMs).unref();
      });
    pending.add(task);
  }
  if (config.previewBackfillMs > 0) setTimeout(backfillNext, config.previewBackfillMs).unref();

  const isVisible = (id: number, me: string) =>
    !!db.query(`SELECT 1 FROM links WHERE ${VISIBLE} AND id = ?2`).get(me, id);

  /** The people `me` has blocked. */
  function blockedBy(me: string): Set<string> {
    const rows = db.query("SELECT blocked FROM blocks WHERE blocker = ? ORDER BY created_at").all(me) as { blocked: string }[];
    return new Set(rows.map((r) => r.blocked));
  }

  const hasBlocked = (blocker: string, blocked: string) =>
    !!db.query("SELECT 1 FROM blocks WHERE blocker = ? AND blocked = ?").get(blocker, blocked);

  const inGroup = (groupId: number, me: string) =>
    !!db.query("SELECT 1 FROM group_members WHERE group_id = ? AND user_id = ?").get(groupId, me);

  /** A chat `me` is in, from a request; any other is a 404, as if it were gone. */
  function groupOf(id: unknown, me: string): number {
    const n = typeof id === "string" && /^\d+$/.test(id) ? Number(id) : id;
    if (!Number.isSafeInteger(n) || !inGroup(n as number, me)) throw new NotFound("That chat isn't there anymore.");
    return n as number;
  }

  function linkGroup(id: unknown, me: string): number {
    const n = groupOf(id, me);
    if ((db.query("SELECT is_default FROM groups WHERE id = ?").get(n) as { is_default: number }).is_default) {
      throw new BadRequest("The default chat can't have an invite link.");
    }
    if (getGroup(n, me).direct) throw new BadRequest("Start a group chat to invite more people.");
    return n;
  }

  /** A chat as the app sees it: `members` are user ids, oldest first; `default` is the one everyone started in. */
  function toGroup(r: GroupRow, me: string) {
    const members = (db.query("SELECT user_id FROM group_members WHERE group_id = ? ORDER BY joined_at, user_id")
      .all(r.id) as { user_id: string }[]).map((m) => m.user_id);
    const settings = db.query("SELECT muted, muted_until FROM group_members WHERE group_id = ? AND user_id = ?")
      .get(r.id, me) as { muted: number; muted_until: number | null };
    const muted = !!settings.muted && (settings.muted_until === null || settings.muted_until > now());
    return { id: r.id, name: r.name, icon: r.icon, created_by: r.created_by, created_at: r.created_at, default: !!r.is_default, direct: !!r.is_direct, members,
      muted, muted_until: muted ? settings.muted_until : null };
  }

  const getGroup = (id: number, me: string) => toGroup(db.query("SELECT * FROM groups WHERE id = ?").get(id) as GroupRow, me);

  function groupsOf(me: string) {
    return (db.query(`SELECT g.* FROM groups g JOIN group_members m ON m.group_id = g.id AND m.user_id = ?
        ORDER BY g.is_default DESC, g.created_at, g.id`).all(me) as GroupRow[]).map((r) => toGroup(r, me));
  }

  /**
   * `me`'s view: the chats they're in and those chats' links (just one chat's with `groupId`), with no
   * hidden links, and no seen marks or reactions from people they blocked.
   */
  /**
   * Who `me` may see (#75): people they share a chat with, plus anyone named in their chats'
   * links or history (including people who have since left) and people they blocked, so the
   * app can still name them under Blocked People. Takes `me` as ?1.
   */
  const PEOPLE = `SELECT ?1
    UNION SELECT b.user_id FROM group_members a JOIN group_members b ON b.group_id = a.group_id WHERE a.user_id = ?1
    UNION SELECT l.added_by FROM links l JOIN group_members m ON m.group_id = l.group_id AND m.user_id = ?1
    UNION SELECT s.person FROM seen s JOIN links l ON l.id = s.link_id JOIN group_members m ON m.group_id = l.group_id AND m.user_id = ?1
    UNION SELECT r.person FROM reactions r JOIN links l ON l.id = r.link_id JOIN group_members m ON m.group_id = l.group_id AND m.user_id = ?1
    UNION SELECT c.person FROM comments c JOIN links l ON l.id = c.link_id JOIN group_members m ON m.group_id = l.group_id AND m.user_id = ?1
    UNION SELECT cm.user_id FROM comment_mentions cm JOIN comments c ON c.id = cm.comment_id
      JOIN links l ON l.id = c.link_id JOIN group_members m ON m.group_id = l.group_id AND m.user_id = ?1
    UNION SELECT e.actor FROM group_events e JOIN group_members m ON m.group_id = e.group_id AND m.user_id = ?1
    UNION SELECT blocked FROM blocks WHERE blocker = ?1`;

  const sees = (me: string, id: string) =>
    !!db.query(`SELECT 1 WHERE ?2 IN (${PEOPLE})`).get(me, id);

  const MY_FAVORITE = "(SELECT created_at FROM favorites WHERE person = ?1 AND link_id = links.id) AS favorited_at";
  type LinkWithFavorite = LinkRow & { favorited_at?: number | null };

  function getState(me: string, groupId?: number) {
    const blocked = blockedBy(me);
    const links = new Map<number, ReturnType<typeof toLink>>();
    const only = groupId === undefined ? "" : " AND group_id = ?2";
    const scope = groupId === undefined ? [me] : [me, groupId];
    const rows = db.query(`SELECT links.*, ${MY_FAVORITE} FROM links WHERE ${VISIBLE}${only} ORDER BY added_at DESC`)
      .all(...scope) as LinkWithFavorite[];
    for (const r of rows) {
      links.set(r.id, toLink(r, me));
    }
    for (const r of db.query("SELECT * FROM seen").all() as { link_id: number; person: string; seen_at: number }[]) {
      const link = links.get(r.link_id);
      if (link && !blocked.has(r.person)) link.seen[r.person] = r.seen_at;
    }
    for (const r of db.query("SELECT * FROM reactions").all() as { link_id: number; person: string; emoji: string }[]) {
      const link = links.get(r.link_id);
      if (link && !blocked.has(r.person)) link.reactions[r.person] = r.emoji;
    }
    for (const summary of commentSummaries(me, "group_id", groupId)) {
      const link = links.get(summary.link_id);
      if (link) applyCommentSummary(link, summary);
    }
    const users = (db.query(`SELECT * FROM users WHERE id IN (${PEOPLE}) ORDER BY created_at`).all(me) as UserRow[]).map((u) => publicUser(u, config.publicUrl));
    const group_events = db.query(`SELECT id, group_id, actor, kind, value, created_at FROM group_events
      WHERE group_id IN (SELECT group_id FROM group_members WHERE user_id = ?1)
        AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?1 AND blocked = group_events.actor)
        ${only} ORDER BY created_at DESC, id DESC`).all(...scope);
    return { me, users, groups: groupsOf(me), links: [...links.values()], blocked: [...blocked], group_events };
  }

  function toLink(r: LinkWithFavorite, me: string) {
    return {
      token: r.share_token, share_url: `${config.publicUrl}/l/${r.share_token}`,
      id: r.id, group_id: r.group_id, url: r.url, platform: r.platform, title: r.title, author: r.author, note: r.note,
      description: r.description, site_name: r.site_name,
      thumb: r.thumb_type ? `/thumbs/${r.id}${r.thumb_v ? `/${r.thumb_v}` : ""}` : null, thumb_w: r.thumb_w, thumb_h: r.thumb_h, meta: r.meta, added_by: r.added_by, added_at: r.added_at,
      seen: {} as Record<string, number>, reactions: {} as Record<string, string>,
      ...(r.added_by === me ? { nudged: Object.fromEntries((db.query("SELECT person, nudged_at FROM nudges WHERE link_id = ?").all(r.id) as { person: string; nudged_at: number }[]).map((n) => [n.person, n.nudged_at])) } : {}),
      favorited_at: r.favorited_at ?? undefined,
      comment_count: 0, last_comment: null as { person: string; snippet: string; at: number } | null,
    };
  }

  function commentSummaries(me: string, field: "group_id" | "id", id?: number) {
    const only = id === undefined ? "" : ` AND links.${field} = ?2`;
    return db.query(`SELECT link_id, comment_count, person, snippet, at FROM (
      SELECT c.link_id, c.person, COALESCE(NULLIF(substr(c.body, 1, 120), ''), 'Photo') AS snippet, c.created_at AS at,
        count(*) OVER (PARTITION BY c.link_id) AS comment_count,
        row_number() OVER (PARTITION BY c.link_id ORDER BY c.created_at DESC, c.id DESC) AS rank
      FROM comments c JOIN links ON links.id = c.link_id
      WHERE ${VISIBLE}${only}
        AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?1 AND blocked = c.person)
        AND NOT EXISTS (SELECT 1 FROM reports WHERE reporter = ?1 AND comment_id = c.id)
    ) WHERE rank = 1`).all(...(id === undefined ? [me] : [me, id])) as {
      link_id: number; comment_count: number; person: string; snippet: string; at: number;
    }[];
  }

  function applyCommentSummary(link: ReturnType<typeof toLink>, summary: ReturnType<typeof commentSummaries>[number]) {
    link.comment_count = summary.comment_count;
    link.last_comment = { person: summary.person, snippet: summary.snippet, at: summary.at };
  }

  const commentFields = `comments.*, EXISTS (SELECT 1 FROM comment_photos WHERE comment_id = comments.id) AS photo_present,
    (SELECT json_group_array(user_id) FROM comment_mentions WHERE comment_id = comments.id) AS mention_ids`;
  type CommentResult = CommentRow & { photo_present: number; mention_ids: string };
  function commentPayload({ photo_present, mention_ids, ...comment }: CommentResult): CommentRow {
    const mentions = JSON.parse(mention_ids) as string[];
    return { ...comment, ...(photo_present ? { has_photo: true } : {}), ...(mentions.length ? { mentions } : {}) };
  }

  function commentsFor(id: number, me: string): CommentRow[] {
    const rows = db.query(`SELECT ${commentFields} FROM comments WHERE link_id = ?2
      AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?1 AND blocked = comments.person)
      AND NOT EXISTS (SELECT 1 FROM reports WHERE reporter = ?1 AND comment_id = comments.id)
      ORDER BY created_at, id`).all(me, id) as CommentResult[];
    return rows.map(commentPayload);
  }

  function commentOf(id: string, me: string, includeReported = false): CommentRow {
    const number = /^\d+$/.test(id) ? Number(id) : NaN;
    const row = Number.isSafeInteger(number)
      ? db.query(`SELECT ${commentFields} FROM comments WHERE id = ?`).get(number) as CommentResult | null
      : null;
    if (!row || !isVisible(row.link_id, me) || hasBlocked(me, row.person)
        || (!includeReported && db.query("SELECT 1 FROM reports WHERE reporter = ? AND comment_id = ?").get(me, row.id))) {
      throw new NotFound("That comment was deleted.");
    }
    return commentPayload(row);
  }

  function commentBody(body: unknown, hasPhoto = false): string {
    if (typeof body !== "string") throw new BadRequest("Write a comment first.");
    const clean = clipText(body, 1000);
    if (!clean && !hasPhoto) throw new BadRequest("Write a comment first.");
    if (clean) accounts.screen(clean, "comment");
    return clean;
  }

  function commentMentionIds(value: unknown): string[] {
    if (value === undefined) return [];
    if (!Array.isArray(value) || value.some((id) => typeof id !== "string")) {
      throw new BadRequest("Mentions must be a list of user IDs.");
    }
    return value;
  }

  function formMentionIds(values: unknown[]): string[] {
    const [first] = values;
    if (values.length === 1 && typeof first === "string" && first.trimStart().startsWith("[")) {
      let decoded: unknown;
      try { decoded = JSON.parse(first); } catch { throw new BadRequest("Mentions must be a list of user IDs."); }
      return commentMentionIds(decoded);
    }
    return commentMentionIds(values);
  }

  function replaceCommentMentions(commentId: number, linkId: number, me: string, body: string, explicit: string[]): string[] {
    const members = db.query(`SELECT u.id, u.name FROM links l
      JOIN group_members m ON m.group_id = l.group_id JOIN users u ON u.id = m.user_id
      WHERE l.id = ?`).all(linkId) as Pick<UserRow, "id" | "name">[];
    const requested = new Set(explicit);
    const byName = new Map<string, string[]>();
    for (const { id, name } of members) {
      if (!name) continue;
      const key = name.toLowerCase();
      const ids = byName.get(key) ?? [];
      ids.push(id);
      byName.set(key, ids);
    }
    if (body.includes("@") && byName.size) {
      const names = [...byName.keys()].sort((a, b) => b.length - a.length)
        .map((name) => name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"));
      const pattern = new RegExp(`(?<![^\\s\\p{Ps}\\p{Pi}"'])@(${names.join("|")})(?![\\p{L}\\p{M}\\p{N}_])`, "gu");
      for (const [, name] of body.toLowerCase().matchAll(pattern)) {
        const ids = byName.get(name!)!;
        if (ids.length === 1) requested.add(ids[0]!);
      }
    }
    const mentions = members.filter(({ id }) => id !== me && requested.has(id)).map(({ id }) => id).sort();
    db.run("DELETE FROM comment_mentions WHERE comment_id = ?", [commentId]);
    const insert = db.query("INSERT INTO comment_mentions (comment_id, user_id) VALUES (?, ?)");
    for (const id of mentions) insert.run(commentId, id);
    return mentions;
  }

  async function readComment(req: Request) {
    if (!COMMENT_UPLOAD.test(req.headers.get("content-type") ?? "")) {
      const { body, mentions } = await readJson(req);
      return { body: commentBody(body), mentions: commentMentionIds(mentions) };
    }
    const form = await req.formData().catch(() => { throw new BadRequest("Couldn't read the photo upload."); });
    const photo = form.get("photo");
    if (photo !== null && !config.allowCommentPhotos) throw new AuthError("Comment photos are currently disabled.", 403);
    if (!(photo instanceof File) || form.getAll("photo").length !== 1 || form.getAll("body").length > 1) {
      throw new BadRequest("Attach one photo.");
    }
    if (photo.size > MAX_PHOTO_BYTES) throw new TooLarge("That photo is too big.");
    const body = commentBody(form.get("body") ?? "", true);
    const bytes = new Uint8Array(await photo.arrayBuffer());
    return { body, mentions: formMentionIds(form.getAll("mentions")), photo: { bytes, type: validatePhoto(bytes) } };
  }

  /** One link as `me` sees it (see getState). Callers check it's visible to them first. */
  function getLink(id: number, me: string) {
    const row = db.query(`SELECT links.*, ${MY_FAVORITE} FROM links WHERE id = ?2`).get(me, id) as LinkWithFavorite | null;
    if (!row) return null;
    const blocked = blockedBy(me);
    const link = toLink(row, me);
    for (const r of db.query("SELECT person, seen_at FROM seen WHERE link_id = ?").all(id) as { person: string; seen_at: number }[]) {
      if (!blocked.has(r.person)) link.seen[r.person] = r.seen_at;
    }
    for (const r of db.query("SELECT person, emoji FROM reactions WHERE link_id = ?").all(id) as { person: string; emoji: string }[]) {
      if (!blocked.has(r.person)) link.reactions[r.person] = r.emoji;
    }
    const [summary] = commentSummaries(me, "id", id);
    if (summary) applyCommentSummary(link, summary);
    return link;
  }

  function setFavorite(req: WithId, me: string, starred: boolean) {
    return asUser(me, () => {
      const id = linkId(req, me);
      if (starred) {
        db.run("INSERT OR IGNORE INTO favorites (person, link_id, created_at) VALUES (?, ?, ?)", [me, id, now()]);
      } else {
        db.run("DELETE FROM favorites WHERE person = ? AND link_id = ?", [me, id]);
      }
      return json({ link: getLink(id, me) });
    });
  }

  /**
   * A write on `me`'s behalf, if their account still exists. A request can outlive it: DELETE /api/me
   * (or `links-server delete-user`) can land while it awaits its body or a short link, and rows
   * written after that would stay under the deleted id instead of going with the account.
   */
  function asUser<T>(me: string, write: () => T): T {
    return db.transaction(() => {
      if (!db.query("SELECT 1 FROM users WHERE id = ?").get(me)) throw new AuthError("Sign in to continue.");
      return write();
    }).immediate();
  }

  /**
   * Where a link goes: the chat asked for, or for apps from before groups, the default chat (or
   * their only one, if they left it).
   */
  function targetGroup(requested: unknown, by: string): number {
    if (requested !== undefined && requested !== null) return groupOf(requested, by);
    const mine = db.query(`SELECT g.id FROM groups g JOIN group_members m ON m.group_id = g.id AND m.user_id = ?
        ORDER BY g.is_default DESC LIMIT 2`).all(by) as { id: number }[];
    const everyone = defaultGroup(db);
    if (mine[0]?.id === everyone || mine.length === 1) return mine[0]!.id;
    throw new BadRequest(mine.length ? "Pick a chat to send it to." : "Start a chat to send links.");
  }

  async function addLink(text: unknown, note: unknown, requestedGroup: unknown, by: string) {
    let raw = extractUrl(text);
    if (!raw) throw new BadRequest("That doesn't look like a link.");
    let page: URL;
    try { page = new URL(raw); } catch { throw new BadRequest("That doesn't look like a link."); }
    if (page.origin === new URL(config.publicUrl).origin) {
      const token = page.pathname.match(/^\/l\/([^/]+)\/?$/)?.[1];
      if (token) raw = publicLink(token)?.url ?? raw;
    }
    const cleanNote = clipText(note, 500);
    accounts.screen(cleanNote, "note");
    const { url, platform } = await canonical(raw, fetchOpts);
    if (!new URL(url).hostname) throw new BadRequest("That doesn't look like a link.");
    const groupId = asUser(by, () => targetGroup(requestedGroup, by));
    const existing = db.query("SELECT id FROM links WHERE group_id = ? AND url = ?").get(groupId, url) as { id: number } | null;
    if (existing) {
      // Hidden for them (reported, or from someone they blocked): don't hand it back.
      if (!isVisible(existing.id, by)) throw new BadRequest("That link was already shared.");
      return { link: getLink(existing.id, by)!, duplicate: true };
    }
    const { lastInsertRowid } = asUser(by, () => {
      // They may have left while the short link resolved.
      if (!inGroup(groupId, by)) throw new NotFound("That chat isn't there anymore.");
      return db.run(
        "INSERT INTO links (group_id, url, platform, note, added_by, added_at, share_token) VALUES (?, ?, ?, ?, ?, ?, ?)",
        [groupId, url, platform, cleanNote, by, now(), randomBytes(24).toString("base64url")],
      );
    });
    const id = Number(lastInsertRowid);
    const preview = startMetadataFetch(id, url, platform);
    // Wait (briefly) for the preview, so the notification can show the link's title.
    if (push.enabled) track(Promise.race([preview, Bun.sleep(opts.previewWaitMs ?? 5000)]).then(() => push.newLink(id)));
    return { link: getLink(id, by)!, duplicate: false };
  }

  /** The link in the path, if `me` can see it; a hidden one is a 404, as if it were gone. */
  function linkId(req: Request & { params: { id: string } }, me: string): number {
    if (!/^\d+$/.test(req.params.id)) throw new NotFound("Not found");
    const id = Number(req.params.id);
    if (!isVisible(id, me)) throw new NotFound("That link was deleted.");
    return id;
  }

  /** Again inside a write, once the body is in: they may have left its chat while it uploaded. */
  function stillSees(id: number, me: string) {
    if (!isVisible(id, me)) throw new NotFound("That link was deleted.");
  }

  const sender = (id: number) => (db.query("SELECT added_by FROM links WHERE id = ?").get(id) as { added_by: string }).added_by;

  function recordSenderCatchUp(id: number, me: string): boolean {
    const by = sender(id);
    if (by === me) return false;
    // Use the insertion high-water mark so joining another chat can't make old links new again.
    return db.query(`
      INSERT INTO sender_catchups (reader, sender, through_link_id)
      SELECT ?1, ?2, seq FROM sqlite_sequence WHERE name = 'links'
        AND EXISTS (SELECT 1 FROM links WHERE ${SHARED_SENDER_LINK} AND links.id = ?3)
        AND EXISTS (SELECT 1 FROM links WHERE ${SHARED_SENDER_LINK} AND links.id > COALESCE(
          (SELECT through_link_id FROM sender_catchups WHERE reader = ?1 AND sender = ?2), 0))
        AND NOT EXISTS (SELECT 1 FROM links WHERE ${SHARED_SENDER_LINK} AND ${UNSEEN_LINK})
      ON CONFLICT (reader, sender) DO UPDATE SET through_link_id = excluded.through_link_id
      RETURNING through_link_id
    `).get(me, by, id) !== null;
  }

  /** A report snapshot: what was reported as it was, since it can be edited or deleted later. */
  function reportTarget(data: Record<string, any>, me: string) {
    const given = (["link_id", "comment_id", "user_id"] as const).filter((k) => data[k] !== undefined && data[k] !== null);
    if (given.length !== 1) throw new BadRequest("Report one link, comment or person.");
    if (given[0] === "link_id") {
      const id = data.link_id;
      const row = Number.isSafeInteger(id) ? db.query("SELECT * FROM links WHERE id = ?").get(id) as LinkRow | null : null;
      if (!row || !inGroup(row.group_id, me)) throw new NotFound("That link was deleted.");
      if (row.added_by === me) throw new BadRequest("That's your own link. Delete it instead.");
      const from = db.query("SELECT name, email FROM users WHERE id = ?").get(row.added_by) as { name: string; email: string | null } | null;
      return {
        link_id: row.id as number, comment_id: null, user_id: null, label: `link ${row.id}`,
        snapshot: { url: row.url, title: row.title, author: row.author, note: row.note, sender: row.added_by,
                    sender_name: from?.name ?? null, sender_email: from?.email ?? null },
      };
    }
    if (given[0] === "user_id") {
      const id = String(data.user_id);
      if (id === me) throw new BadRequest("You can't report yourself.");
      const user = db.query("SELECT * FROM users WHERE id = ?").get(id) as UserRow | null;
      if (!user || !sees(me, id)) throw new NotFound("That person isn't in Links anymore.");
      return {
        link_id: null, comment_id: null, user_id: id, label: `person ${id}`, photo: user.photo || null,
        snapshot: { name: user.name, avatar: publicUser(user, config.publicUrl).avatar, email: user.email,
                    ...(user.photo ? { photo_copy: reportPhoto(user.photo) } : {}) },
      };
    }
    if (!Number.isSafeInteger(data.comment_id)) throw new NotFound("That comment was deleted.");
    const comment = commentOf(String(data.comment_id), me, true);
    if (comment.person === me) throw new BadRequest("That's your own comment. Delete it instead.");
    return {
      link_id: null, comment_id: comment.id, user_id: null, label: `comment ${comment.id}`,
      snapshot: { ...comment },
    };
  }

  function groupName(name: unknown): string {
    const clean = clipText(name, MAX_GROUP_NAME).replace(/\s+/g, " ");
    accounts.screen(clean, "name");
    return clean;
  }

  function isSingleEmoji(value: unknown): value is string {
    return typeof value === "string" && Buffer.byteLength(value) <= MAX_REACTION_BYTES && REACTION_EMOJI.test(value);
  }

  function groupIcon(value: unknown): string | null {
    if (value === null || value === "") return null;
    if (!isSingleEmoji(value)) throw new BadRequest("Choose a single emoji.");
    return value;
  }

  function writeGroupIcon(id: number, actor: string, icon: string | null, at: number) {
    db.run("UPDATE groups SET icon = ? WHERE id = ?", [icon, id]);
    db.run("INSERT INTO group_events (group_id, actor, kind, value, created_at) VALUES (?, ?, 'icon', ?, ?)", [id, actor, icon, at]);
  }

  /**
   * People to add to a chat that already has `have`: user ids of members of Links (not legacy or
   * deleted people) whom `me` can see. Unknown ids are an error, so the app doesn't think it added someone it didn't.
   */
  function newMembers(ids: unknown, me: string, have: string[]): string[] {
    if (ids === undefined || ids === null) ids = [];
    if (!Array.isArray(ids) || !ids.every((id) => typeof id === "string")) throw new BadRequest("Pick the people to add.");
    const add = [...new Set(ids as string[])].filter((id) => id !== me && !have.includes(id));
    for (const id of add) {
      if (!accounts.isMember(id) || !sees(me, id)) throw new BadRequest("Someone you picked isn't in Links anymore.");
    }
    if (Math.max(have.length, 1) + add.length > MAX_GROUP_MEMBERS) {
      throw new BadRequest(`A chat can have up to ${MAX_GROUP_MEMBERS} people.`);
    }
    return add;
  }

  type Handler<R extends Request> = (req: R, me: string) => Response | Promise<Response>;

  function clientIP(req: Request, server: Bun.Server<unknown>): string {
    const peer = server.requestIP(req)?.address;
    // The Caddy deployment binds Bun to IPv4 loopback; public listeners must not trust this header.
    if (config.hostname === "127.0.0.1" && peer === "127.0.0.1") {
      const forwarded = req.headers.get("X-Forwarded-For");
      const last = forwarded?.slice(forwarded.lastIndexOf(",") + 1).trim();
      if (last && isIP(last)) return last;
    }
    return peer ?? "unknown";
  }

  /** Wrap a route: map errors to JSON, log, and (unless public) require a session. */
  function route<R extends Request>(handler: Handler<R>, opts: {
    public?: boolean;
    logPath?: string;
    allowOutdated?: boolean;
    limits?: readonly RateLimitPolicy[] | ((req: R) => readonly RateLimitPolicy[]);
  } = {}) {
    return async (req: R, server: Bun.Server<unknown>): Promise<Response> => {
      const started = performance.now();
      const pathname = new URL(req.url).pathname;
      const path = opts.logPath ?? pathname;
      const build = parseBuildNumber(req.headers.get("X-Links-Build"));
      let res: Response;
      try {
        if (isAdminPath(pathname) && !config.adminEmails.length) {
          res = json({ error: "The admin panel is disabled." }, 403);
        } else if (pathname.startsWith("/api/") && !opts.allowOutdated && config.minBuild > 0 && (build ?? 0) < config.minBuild) {
          res = json({
            error: "Update Links to continue.",
            code: "update_required",
            minBuild: config.minBuild,
            storeUrl: config.appStoreId ? `https://apps.apple.com/app/id${encodeURIComponent(config.appStoreId)}` : null,
          }, 426);
        } else {
          const token = isAdminPath(pathname) ? null : bearer(req);
          const me = accounts.sessionUser(token);
          if (me && token && build !== null) {
            db.run("UPDATE sessions SET last_build = ?1 WHERE token_hash = ?2 AND last_build IS NOT ?1",
              [build, accounts.sessionHash(token)]);
          }
          if (!me && !opts.public) {
            res = json({ error: "Sign in to continue." }, 401);
          } else {
            const policies = typeof opts.limits === "function" ? opts.limits(req) : opts.limits;
            const retryAfter = policies && config.rateLimitMultiplier > 0
              ? rateLimit(policies, clientIP(req, server), me ?? "") : null;
            if (retryAfter === null) {
              res = await handler(req, me ?? "");
            } else {
              res = json({ error: "Too many requests. Please try again later." }, 429);
              res.headers.set("Retry-After", String(retryAfter));
            }
          }
        }
      } catch (e) {
        if (e instanceof AuthError) res = json({ error: e.message }, e.status);
        else if (e instanceof BadRequest) res = json({ error: e.message }, 400);
        else if (e instanceof NotFound) res = json({ error: e.message }, 404);
        else if (e instanceof TooLarge) res = json({ error: e.message }, 413);
        else {
          console.error(`error handling ${req.method} ${path}:`, e);
          res = json({ error: "Something went wrong." }, 500);
        }
      }
      if (res.status === 429 || (config.logRequests && (path !== "/api/state" || res.status === 426 || res.status >= 500))) {
        const ms = Math.round(performance.now() - started);
        console.log(`${req.method} ${path} ${res.status} ${ms}ms${build && build > 0 ? ` build=${build}` : ""}`);
      }
      return res;
    };
  }

  const pub = { public: true };
  const inviteWrite = { limits: ["invites"] as const };
  type WithId = Request & { params: { id: string } };

  function adminCookie(name: string, value: string, path: string, maxAge?: number) {
    return `${name}=${value}; Path=${path}; HttpOnly; SameSite=Lax`
      + (config.publicUrl.startsWith("https://") ? "; Secure" : "")
      + (maxAge === undefined ? "" : `; Max-Age=${maxAge}`);
  }

  const clearAdminSession = () => adminCookie(ADMIN_SESSION, "", "/admin", 0);

  function requireAdmin(req: Request) {
    const me = accounts.sessionUser(bearer(req) ?? requestCookie(req, ADMIN_SESSION));
    if (!me) throw new AuthError("Sign in to continue.", 401);
    if (!accounts.isAdmin(me)) throw new AuthError("This account doesn't have admin access.", 403);
  }

  function checkAdminOrigin(req: Request) {
    const origin = req.headers.get("Origin");
    if (origin !== null && origin !== new URL(config.publicUrl).origin) {
      throw new AuthError("This request must come from the admin panel.", 403);
    }
  }

  const react = route<WithId>(async (req, me) => {
    const id = linkId(req, me);
    const emoji = (await readJson(req)).emoji;
    const changed = asUser(me, () => {
      stillSees(id, me);
      if (emoji === null) {
        db.run("DELETE FROM reactions WHERE link_id = ? AND person = ?", [id, me]);
        return false;
      }
      if (!isSingleEmoji(emoji)) {
        throw new BadRequest("Choose a single emoji.");
      }
      const before = db.query("SELECT emoji FROM reactions WHERE link_id = ? AND person = ?").get(id, me) as { emoji: string } | null;
      if (before?.emoji !== emoji) {
        db.run("INSERT OR REPLACE INTO reactions (link_id, person, emoji, reacted_at) VALUES (?, ?, ?, ?)", [id, me, emoji, now()]);
      }
      return before?.emoji !== emoji;
    });
    if (changed) push.activity(id, me, "reacted");
    return json({ link: getLink(id, me) });
  });

  // Absent when unset, so the fallback 404s it.
  const appSiteRoute: Record<string, Response> = config.appleAppIds.length
    ? { "/.well-known/apple-app-site-association": Response.json(appSiteAssociation(config.appleAppIds)) }
    : {};
  const routes = {
    "/": new Response(landingPage(config), { headers: { "Content-Type": "text/html; charset=utf-8" } }),
    "/changelog": new Response(changelogPage(), { headers: { "Content-Type": "text/html; charset=utf-8" } }),
    "/healthz": new Response("ok\n"),
    // What's deployed: the nightly check compares `commit` with origin/main.
    "/version": Response.json({ commit: BUILD_COMMIT }),

    "/admin": {
      GET: route((req) => {
        const me = accounts.sessionUser(requestCookie(req, ADMIN_SESSION));
        const signedIn = !!me && accounts.isAdmin(me);
        const response = adminPage(signedIn);
        if (me && !signedIn) response.headers.append("Set-Cookie", clearAdminSession());
        return response;
      }, pub),
    },
    "/admin/login": {
      GET: route(() => {
        const verifier = randomBytes(32).toString("base64url");
        const challenge = createHash("sha256").update(verifier).digest("base64url");
        const state = ADMIN_STATE_PREFIX + randomBytes(32).toString("base64url");
        const location = accounts.authorizeUrl(challenge, state, "sign-in");
        const time = Date.now();
        for (const [key, login] of adminLogins) {
          if (login.expiresAt <= time) adminLogins.delete(key);
        }
        if (adminLogins.size >= 1024) throw new AuthError("Too many pending sign-ins. Try again shortly.", 503);
        adminLogins.set(state, { verifier, expiresAt: time + ADMIN_LOGIN_SECONDS * 1000 });
        return redirect(location, [adminCookie(ADMIN_STATE, state, "/auth/callback", ADMIN_LOGIN_SECONDS)]);
      }, pub),
    },
    "/admin/logout": {
      POST: route((req) => {
        checkAdminOrigin(req);
        const token = requestCookie(req, ADMIN_SESSION);
        if (token) accounts.endSession(token);
        return redirect("/admin", [clearAdminSession()]);
      }, pub),
    },
    "/admin/api/push/preview": {
      GET: route((req) => {
        requireAdmin(req);
        const value = new URL(req.url).searchParams.get("olderThanBuild");
        const build = olderThanBuild(value === null ? null : parseBuildNumber(value) ?? NaN);
        return json({ ...push.previewBroadcast(build), olderThanBuild: build });
      }, pub),
    },
    "/admin/api/push": {
      POST: route(async (req) => {
        requireAdmin(req);
        checkAdminOrigin(req);
        if (req.headers.get("content-type")?.split(";")[0]?.trim().toLowerCase() !== "application/json") {
          throw new BadRequest("Send the notification as JSON.");
        }
        const data = await readJson(req);
        const title = typeof data.title === "string" ? data.title.trim() : "";
        const body = typeof data.body === "string" ? data.body.trim() : "";
        if (!title || !body) throw new BadRequest("Enter a title and body.");
        const sending = push.broadcast({ title, body, olderThanBuild: olderThanBuild(data.olderThanBuild) });
        track(sending.then(() => {}, () => {}));
        return json(await sending);
      }, pub),
    },

    // -- sign-in (AuthKit authorization code + PKCE)
    // 1. The app opens /auth/authorize in ASWebAuthenticationSession with its PKCE challenge.
    "/auth/authorize": {
      GET: route((req) => {
        const q = new URL(req.url).searchParams;
        return redirect(accounts.authorizeUrl(q.get("code_challenge") ?? "", q.get("state") ?? "", q.get("screen_hint")));
      }, pub),
    },
    // 2. AuthKit redirects here. Browser admin logins stay on the web; app logins bounce to iOS.
    "/auth/callback": {
      GET: route(async (req) => {
        const url = new URL(req.url);
        const state = url.searchParams.get("state");
        if (!state?.startsWith(ADMIN_STATE_PREFIX)) return redirect(`${config.appScheme}://auth/callback${url.search}`);
        const login = adminLogins.get(state);
        if (!config.adminEmails.length) throw new AuthError("The admin panel is disabled.", 403);
        if (!login || login.expiresAt <= Date.now() || state !== requestCookie(req, ADMIN_STATE)) {
          throw new BadRequest("This sign-in attempt is no longer valid. Start again at /admin.");
        }
        adminLogins.delete(state);
        const clear = adminCookie(ADMIN_STATE, "", "/auth/callback", 0);
        try {
          const signed = await accounts.signIn(url.searchParams.get("code") ?? "", login.verifier,
            req.headers.get("user-agent") ?? "", "", true);
          return redirect("/admin", [clear, adminCookie(ADMIN_SESSION, signed.token, "/admin")]);
        } catch (error) {
          if (!(error instanceof AuthError)) throw error;
          const response = json({ error: error.message }, error.status);
          response.headers.append("Set-Cookie", clear);
          return response;
        }
      }, pub),
    },
    // 3. The app sends the code and its PKCE verifier; we exchange them and start a session.
    "/api/auth/token": {
      POST: route(async (req) => {
        const data = await readJson(req);
        const signed = await accounts.signIn(String(data.code ?? ""), String(data.code_verifier ?? ""),
                                          req.headers.get("user-agent") ?? "", String(data.invite ?? ""));
        if (signed.group_id !== null) push.badges([signed.user.id]);
        return json(signed);
      }, { ...pub, limits: ["signIn"] }),
    },
    "/api/auth/logout": {
      POST: route((req) => {
        accounts.endSession(bearer(req)!);
        return json({ ok: true });
      }, { allowOutdated: true }),
    },

    // The app's APNs token for this session. Signing out (which ends the session) removes it, and
    // registering it again (another account signing in on that phone) moves it.
    "/api/devices": {
      POST: route(async (req, me) => {
        const data = await readJson(req);
        const token = typeof data.token === "string" ? data.token.trim().toLowerCase() : "";
        if (!/^[0-9a-f]{16,400}$/.test(token) || token.length % 2) throw new BadRequest("That isn't a device token.");
        if (data.env !== "sandbox" && data.env !== "production") throw new BadRequest("env must be sandbox or production.");
        const session = accounts.sessionHash(bearer(req)!);
        const t = now();
        asUser(me, () => db.run(
          `INSERT INTO device_tokens (token, user_id, session_hash, env, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)
             ON CONFLICT (token) DO UPDATE SET user_id = excluded.user_id, session_hash = excluded.session_hash,
               env = excluded.env, updated_at = excluded.updated_at`,
          [token, me, session, data.env, t, t],
        ));
        // `push`: whether this server sends any, so the app knows it can poll less often.
        return json({ ok: true, push: push.enabled });
      }),
    },
    "/api/devices/:token": {
      DELETE: route<Request & { params: { token: string } }>((req, me) => {
        db.run("DELETE FROM device_tokens WHERE token = ? AND user_id = ?", [decodeURIComponent(req.params.token).toLowerCase(), me]);
        return json({ ok: true });
      }),
    },

    "/api/me": {
      GET: route((_req, me) => json(accounts.mePayload(me))),
      PATCH: route(async (req, me) => {
        const { name, notifications } = await readJson(req);
        return json(asUser(me, () => {
          if (name !== undefined || notifications === undefined) accounts.rename(me, name);
          if (notifications !== undefined) accounts.setNotifications(me, notifications);
          return accounts.mePayload(me);
        }));
      }),
      // Delete the account and the links it sent, with their notes (see Accounts.deleteUser).
      DELETE: route(async (_req, me) => {
        const badgesChange = push.enabled ? push.unwatchedFrom(me) : [];
        await accounts.deleteUser(me);
        push.badges(badgesChange);
        return json({ ok: true });
      }),
    },
    // The body is the photo itself (a JPEG or PNG; the app sends a 512px JPEG), not JSON.
    "/api/me/photo": {
      PUT: route(async (req, me) => {
        if (Number(req.headers.get("content-length") ?? 0) > MAX_PHOTO_BYTES) throw new TooLarge("That photo is too big.");
        const bytes = new Uint8Array(await req.arrayBuffer());
        accounts.setPhoto(me, bytes, (change) => asUser(me, change));
        return json(accounts.mePayload(me));
      }, { limits: ["photos"] }),
      DELETE: route((_req, me) => {
        accounts.removePhoto(me, (change) => asUser(me, change));
        return json(accounts.mePayload(me));
      }),
    },
    "/api/me/claim": {
      POST: route(async (req, me) => {
        const id = String((await readJson(req)).id ?? "");
        return json(asUser(me, () => {
          accounts.claimLegacy(me, id);
          // Their links leave your To Watch, and blocks of them now hide your links too.
          const blockers = db.query("SELECT blocker FROM blocks WHERE blocked = ?").all(me) as { blocker: string }[];
          push.badges([me, ...blockers.map((b) => b.blocker)]);
          return accounts.mePayload(me);
        }));
      }),
    },

    ...appSiteRoute,
    // Invites have their own page, below.
    ...Object.fromEntries(APP_PATHS.filter((prefix) => prefix === "/g/").map((prefix) => [`${prefix}:token`, {
      GET: route<Request & { params: { token: string } }>((req) => {
        if (!TOKEN.test(req.params.token)) throw new NotFound("Not found");
        return new Response(openInAppPage(`${config.publicUrl}${prefix}${req.params.token}`, config.appStoreId),
                            { headers: { "Content-Type": "text/html; charset=utf-8" } });
      }, pub),
    }])),
    ...Object.fromEntries(["/l/:token", "/l/:token/"].map((path) => [path, {
      GET: route<Request & { params: { token: string } }>((req) => {
        const link = publicLink(req.params.token);
        return new Response(linkPage(config, link), { status: link ? 200 : 404, headers: { "Content-Type": "text/html; charset=utf-8" } });
      }, pub),
    }])),
    "/l/:token/image": {
      GET: route<Request & { params: { token: string } }>(async (req) => {
        const link = publicLink(req.params.token);
        if (!link?.thumb_type) throw new NotFound("Not found");
        const file = Bun.file(join(config.dataDir, "thumbs", String(link.id)));
        if (!await file.exists()) throw new NotFound("Not found");
        return new Response(file, { headers: { "Content-Type": link.thumb_type, "Cache-Control": "public, max-age=300",
          "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; sandbox", "X-Content-Type-Options": "nosniff" } });
      }, pub),
    },
    "/support": new Response(supportPage(config.supportEmail), { headers: { "Content-Type": "text/html; charset=utf-8" } }),
    "/privacy": new Response(privacyPage(config.supportEmail, config.sessionDays), { headers: { "Content-Type": "text/html; charset=utf-8" } }),

    "/api/wrapped": {
      GET: route((req, me) => {
        const params = new URL(req.url).searchParams;
        const parse = (key: string) => {
          const value = params.get(key);
          if (value === null || !/^-?\d+$/.test(value) || !Number.isSafeInteger(Number(value))) throw new BadRequest("Choose a valid date range.");
          return Number(value);
        };
        const start = parse("start"), end = parse("end");
        if (start >= end || end - start >= 367 * 86400) throw new BadRequest("Choose a range shorter than 367 days.");
        const group = params.get("group_id");
        const groupId = group === null ? null : groupOf(group, me);
        const scope = `${VISIBLE} AND added_at >= ?2 AND added_at < ?3 AND (?4 IS NULL OR group_id = ?4)`;
        const rows = db.query(`WITH scoped AS (SELECT links.*, ${MY_FAVORITE} FROM links WHERE ${scope}),
          reaction_counts AS (SELECT r.link_id, count(*) AS total FROM reactions r
            JOIN scoped ON scoped.id = r.link_id WHERE r.emoji NOT GLOB '👎*'
              AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?1 AND blocked = r.person)
            GROUP BY r.link_id)
          SELECT scoped.*, coalesce(reaction_counts.total, 0) AS reaction_count, seen.person IS NOT NULL AS watched
          FROM scoped LEFT JOIN reaction_counts ON reaction_counts.link_id = scoped.id
          LEFT JOIN seen ON seen.link_id = scoped.id AND seen.person = ?1
          ORDER BY scoped.added_at DESC, scoped.id DESC`).all(me, start, end, groupId) as (LinkWithFavorite & { reaction_count: number; watched: number })[];
        const received = rows.filter(r => r.added_by !== me);
        const counts = (values: string[]) => {
          const result = new Map<string, number>();
          for (const value of values) result.set(value, (result.get(value) ?? 0) + 1);
          return [...result];
        };
        const compare = (a: string, b: string) => a < b ? -1 : a > b ? 1 : 0;
        const senders = db.query(`SELECT links.added_by AS id, coalesce(users.name, 'Deleted user') AS name, count(*) AS count
          FROM links LEFT JOIN users ON users.id = links.added_by WHERE ${scope} AND links.added_by != ?1
          GROUP BY links.added_by`)
          .all(me, start, end, groupId) as { id: string; name: string; count: number }[];
        const topSender = senders.sort((a, b) => b.count - a.count || compare(a.name, b.name) || compare(a.id, b.id))[0];
        const platform = counts(received.map(r => r.platform)).sort((a, b) => b[1] - a[1] || compare(a[0], b[0]))[0];
        const ranked = rows.map(r => ({ row: r, count: r.reaction_count })).sort((a, b) => b.count - a.count);
        const best = ranked[0];
        const bestSender = best && best.count > 0
          ? db.query("SELECT name FROM users WHERE id = ?").get(best.row.added_by) as { name: string } | null : null;
        return json({ start, end, received: received.length, sent: rows.length - received.length,
          watched: received.filter(r => r.watched).length,
          top_sender: topSender ?? null,
          top_platform: platform ? { platform: platform[0], count: platform[1] } : null,
          most_reacted: best && best.count > 0 ? { ...toLink(best.row, me), sender_name: bestSender?.name ?? "Deleted user", reactions: best.count } : null });
      }),
    },
    "/api/activity": {
      GET: route((req, me) => {
        const params = new URL(req.url).searchParams;
        const before = params.get("before");
        const cursor = params.get("cursor");
        let after: [number, string, number, string] | null = null;
        if (cursor !== null) {
          try {
            const value = JSON.parse(Buffer.from(cursor, "base64url").toString());
            if (!Array.isArray(value) || value.length !== 4 || !Number.isFinite(value[0])
                || !["comment", "reaction", "seen"].includes(value[1])
                || !Number.isSafeInteger(value[2]) || value[2] < 1 || typeof value[3] !== "string") throw new Error();
            after = value as [number, string, number, string];
          } catch {
            throw new BadRequest("Use the next cursor from an activity page.");
          }
        }
        const limit = Number(params.get("limit") ?? 50);
        if (!Number.isInteger(limit) || limit < 1 || limit > 100
            || (before !== null && (!before.trim() || !Number.isFinite(Number(before))))) {
          throw new BadRequest("Use a finite before timestamp and a limit from 1 to 100.");
        }
        const rows = db.query(`SELECT * FROM (
          SELECT 'comment' AS kind, c.link_id, c.person, c.created_at AS at,
            c.id AS comment_id, COALESCE(NULLIF(substr(c.body, 1, 120), ''), 'Photo') AS snippet, NULL AS emoji, c.id AS sort_id
          FROM comments c JOIN links ON links.id = c.link_id
          WHERE ${VISIBLE} AND c.person != ?1
            AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?1 AND blocked = c.person)
            AND NOT EXISTS (SELECT 1 FROM reports WHERE reporter = ?1 AND comment_id = c.id)
          UNION ALL
          SELECT 'reaction', r.link_id, r.person, r.reacted_at, NULL, NULL, r.emoji, r.link_id
          FROM reactions r JOIN links ON links.id = r.link_id
          WHERE ${VISIBLE} AND links.added_by = ?1 AND r.person != ?1 AND r.reacted_at IS NOT NULL
            AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?1 AND blocked = r.person)
          UNION ALL
          SELECT 'seen', s.link_id, s.person, s.seen_at, NULL, NULL, NULL, s.link_id
          FROM seen s JOIN links ON links.id = s.link_id
          WHERE ${VISIBLE} AND links.added_by = ?1 AND s.person != ?1
            AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?1 AND blocked = s.person)
        ) WHERE (?2 IS NULL OR at < ?2)
          AND (?3 IS NULL OR at < ?3
            OR (at = ?3 AND kind > ?4)
            OR (at = ?3 AND kind = ?4 AND sort_id < ?5)
            OR (at = ?3 AND kind = ?4 AND sort_id = ?5 AND person > ?6))
        ORDER BY at DESC, kind, sort_id DESC, person LIMIT ?7`).all(me, before === null ? null : Number(before),
          ...(after ?? [null, null, null, null]), limit + 1) as {
          kind: "comment" | "reaction" | "seen"; link_id: number; person: string; at: number;
          comment_id: number | null; snippet: string | null; emoji: string | null; sort_id: number;
        }[];
        const last = rows[Math.min(limit, rows.length) - 1];
        const next = rows.length > limit && last
          ? Buffer.from(JSON.stringify([last.at, last.kind, last.sort_id, last.person])).toString("base64url") : null;
        return json({ items: rows.slice(0, limit).map((r) => ({
          kind: r.kind, link_id: r.link_id, person: r.person, at: r.at,
          ...(r.kind === "comment" ? { comment_id: r.comment_id, snippet: r.snippet } : {}),
          ...(r.kind === "reaction" ? { emoji: r.emoji } : {}),
        })), has_more: rows.length > limit, next });
      }),
    },
    "/api/state": {
      GET: route((req, me) => {
        const groupId = new URL(req.url).searchParams.get("group_id");
        return json(getState(me, groupId === null ? undefined : groupOf(groupId, me)));
      }),
    },

    // Group chats (#12). Anyone in a chat can rename it and add people who are in Links; nobody
    // removes anyone else. Leaving keeps the links you sent there; the last one out deletes it.
    "/api/groups": {
      POST: route(async (req, me) => {
        const data = await readJson(req);
        const name = groupName(data.name);
        const icon = data.icon === undefined ? null : groupIcon(data.icon);
        const id = asUser(me, () => {
          const members = newMembers(data.members, me, []);
          const at = now();
          const id = Number(db.run("INSERT INTO groups (name, created_by, created_at) VALUES (?, ?, ?)", [name, me, at]).lastInsertRowid);
          for (const user of [me, ...members]) {
            db.run("INSERT INTO group_members (group_id, user_id, joined_at) VALUES (?, ?, ?)", [id, user, at]);
          }
          for (const user of members) ensureDirectChatsFor(db, user, id);
          if (icon !== null) writeGroupIcon(id, me, icon, at);
          return id;
        });
        return json({ group: getGroup(id, me) }, 201);
      }),
    },
    "/api/groups/:id": {
      PATCH: route<WithId>(async (req, me) => {
        const id = groupOf(req.params.id, me);
        const data = await readJson(req);
        if (data.name === undefined && data.icon === undefined && data.muted === undefined && data.muted_until === undefined) {
          throw new BadRequest("Choose a name, icon or mute setting.");
        }
        const name = data.name === undefined ? undefined : groupName(data.name);
        const icon = data.icon === undefined ? undefined : groupIcon(data.icon);
        if (data.muted !== undefined && typeof data.muted !== "boolean") throw new BadRequest("muted must be a boolean.");
        if (data.muted_until !== undefined && data.muted_until !== null &&
            (typeof data.muted_until !== "number" || !Number.isFinite(data.muted_until) || data.muted_until <= now())) {
          throw new BadRequest("muted_until must be a future timestamp.");
        }
        // Again once the body is in: they may have left while it uploaded.
        asUser(me, () => {
          groupOf(id, me);
          if (icon !== undefined) {
            const group = getGroup(id, me);
            if (group.direct) throw new BadRequest("Only group chats can have an emoji icon.");
            if (group.icon !== icon) writeGroupIcon(id, me, icon, now());
          }
          if (name !== undefined) {
            if (getGroup(id, me).direct) throw new BadRequest("Direct chats use the other person's name.");
            db.run("UPDATE groups SET name = ? WHERE id = ?", [name, id]);
          }
          if (data.muted !== undefined) {
            db.run("UPDATE group_members SET muted = ?, muted_until = ? WHERE group_id = ? AND user_id = ?",
              [data.muted ? 1 : 0, data.muted ? data.muted_until ?? null : null, id, me]);
          } else if (data.muted_until !== undefined) {
            db.run("UPDATE group_members SET muted_until = ? WHERE group_id = ? AND user_id = ?", [data.muted_until, id, me]);
          }
        });
        return json({ group: getGroup(id, me) });
      }),
      // Leave the chat.
      DELETE: route<WithId>((req, me) => {
        const id = groupOf(req.params.id, me);
        const orphaned = asUser(me, () => {
          if (getGroup(id, me).direct && sharesGroupWithDirectPeer(db, id, me)) {
            throw new BadRequest("Leave your shared group chats before leaving this direct chat.");
          }
          db.run("DELETE FROM group_members WHERE group_id = ? AND user_id = ?", [id, me]);
          db.run("DELETE FROM favorites WHERE person = ? AND link_id IN (SELECT id FROM links WHERE group_id = ?)", [me, id]);
          return deleteEmptyGroups(db);
        });
        for (const link of orphaned) rmSync(join(config.dataDir, "thumbs", String(link)), { force: true });
        push.badges([me]); // the chat's links leave their To Watch; nobody else's change
        return json({ ok: true });
      }),
    },
    "/api/groups/:id/members": {
      POST: route<WithId>(async (req, me) => {
        const id = groupOf(req.params.id, me);
        const data = await readJson(req);
        const added = asUser(me, () => {
          groupOf(id, me); // still in it now the body is in
          const group = getGroup(id, me);
          if (group.direct) throw new BadRequest("Start a group chat to add more people.");
          if (group.default) throw new BadRequest("Start a new group chat to add people. Everyone's history is private to its existing members.");
          const added = newMembers(data.members, me, group.members);
          return accounts.addGroupMembers(id, added);
        });
        push.badges(added); // the chat's links land in their To Watch
        return json({ group: getGroup(id, me) });
      }),
    },

    "/api/groups/:id/members/:userId": {
      DELETE: route<Request & { params: { id: string; userId: string } }>((req, me) => {
        const target = req.params.userId;
        const group = asUser(me, () => {
          const id = groupOf(req.params.id, me);
          const group = getGroup(id, me);
          if (group.direct || group.default) throw new BadRequest("You can't remove members from this chat.");
          if (group.created_by !== me) throw new AuthError("Only the chat creator can remove members.", 403);
          if (target === me) throw new BadRequest("You can't remove yourself.");
          if (!group.members.includes(target)) throw new NotFound("That person isn't in this chat.");
          db.run("DELETE FROM group_members WHERE group_id = ? AND user_id = ?", [id, target]);
          db.run("DELETE FROM favorites WHERE person = ? AND link_id IN (SELECT id FROM links WHERE group_id = ?)", [target, id]);
          if (!config.allowChatInviteLinks) {
            db.run("DELETE FROM chat_invite_links WHERE group_id = ?", [id]);
          } else if (db.query("SELECT 1 FROM chat_invite_links WHERE group_id = ?").get(id)) {
            accounts.resetChatLink(id, me);
          }
          return getGroup(id, me);
        });
        push.badges([target]);
        return json({ group });
      }),
    },

    "/api/groups/:id/link": {
      GET: route<WithId>((req, me) => json({ link: accounts.chatLink(linkGroup(req.params.id, me)) })),
      POST: route<WithId>(async (req, me) => {
        linkGroup(req.params.id, me);
        if (!config.allowChatInviteLinks) throw new AuthError("Chat invite links are currently disabled.", 403);
        const { reset } = await readJson(req);
        if (reset !== undefined && typeof reset !== "boolean") throw new BadRequest("reset must be a boolean.");
        const link = asUser(me, () => {
          const id = linkGroup(req.params.id, me);
          return (!reset && accounts.chatLink(id)) || accounts.resetChatLink(id, me);
        });
        return json({ link }, 201);
      }, inviteWrite),
      DELETE: route<WithId>((req, me) => {
        db.run("DELETE FROM chat_invite_links WHERE group_id = ?", [linkGroup(req.params.id, me)]);
        return json({ link: null });
      }),
    },

    // Personal invites connect two people. The link (with its token) is only in the
    // POST's reply; the server keeps its hash. Only POST /api/auth/token and /api/invites/accept use an invite up.
    "/api/invites": {
      GET: route((_req, me) => json({ invites: accounts.pendingInvites(me) })),
      POST: route(async (req, me) => {
        const { email } = await readJson(req);
        const { invite, token } = asUser(me, () => accounts.createInvite(me, email));
        return json({ invite: { ...invite, url: `${config.publicUrl}/invite/${token}` } }, 201);
      }, inviteWrite),
    },
    // Someone who's already in opens an invite link: connect them with the inviter.
    "/api/invites/accept": {
      POST: route(async (req, me) => {
        const { token } = await readJson(req);
        const id = asUser(me, () => accounts.joinWithInvite(me, String(token ?? "")));
        if (id !== null) push.badges([me]); // the chat's links land in their To Watch
        return json({ group: id === null ? null : getGroup(id, me) });
      }, inviteWrite),
    },
    "/api/invites/kind/:token": {
      GET: route<Request & { params: { token: string } }>((req) => json({ open: !!accounts.openInvite(req.params.token) }),
        { ...pub, logPath: "/api/invites/kind/:token" }),
    },
    "/api/invites/:id": {
      DELETE: route<WithId>((req, me) => {
        if (!/^\d+$/.test(req.params.id) || !accounts.revokeInvite(me, Number(req.params.id))) {
          throw new NotFound("That invite was already used or cancelled.");
        }
        return json({ invites: accounts.pendingInvites(me) });
      }),
    },

    // Friend requests by email for existing users. POST always returns the same pending payload
    // whether or not an account exists, so it cannot be used to probe accounts.
    "/api/friend-requests": {
      GET: route((_req, me) => json(accounts.friendRequests(me))),
      POST: route(async (req, me) => {
        const { email } = await readJson(req);
        const { request, notifyUserId } = asUser(me, () => accounts.createFriendRequest(me, email));
        if (notifyUserId && push.enabled) track(push.friendRequest(me, notifyUserId));
        return json({ request }, 201);
      }, inviteWrite),
    },
    "/api/friend-requests/:id": {
      DELETE: route<WithId>((req, me) => {
        if (!/^\d+$/.test(req.params.id) || !accounts.cancelFriendRequest(me, Number(req.params.id))) {
          throw new NotFound("That friend request is no longer pending.");
        }
        return json(accounts.friendRequests(me));
      }),
    },
    "/api/friend-requests/:id/accept": {
      POST: route<WithId>((req, me) => {
        if (!/^\d+$/.test(req.params.id)) throw new NotFound("That friend request is no longer pending.");
        const { groupId, requesterId } = asUser(me, () => accounts.acceptFriendRequest(me, Number(req.params.id)));
        if (push.enabled) track(push.friendRequestAccepted(me, requesterId, groupId));
        return json({ group: getGroup(groupId, me), ...accounts.friendRequests(me) });
      }),
    },
    "/api/friend-requests/:id/decline": {
      POST: route<WithId>((req, me) => {
        if (!/^\d+$/.test(req.params.id) || !accounts.declineFriendRequest(me, Number(req.params.id))) {
          throw new NotFound("That friend request is no longer pending.");
        }
        return json(accounts.friendRequests(me));
      }),
    },

    // Remove Friend: ends the 1-on-1 chat for both sides without blocking or leaving shared groups.
    "/api/friends/:user_id": {
      DELETE: route<Request & { params: { user_id: string } }>((req, me) => {
        const peer = req.params.user_id;
        if (peer === me) throw new BadRequest("You can't remove yourself.");
        const removed = asUser(me, () => {
          const result = removeDirectChat(db, me, peer);
          if (!result) throw new NotFound("You don't have a 1-on-1 chat with that person.");
          clearPendingRequestsBetween(db, me, peer);
          return result;
        });
        for (const link of removed.orphaned) rmSync(join(config.dataDir, "thumbs", String(link)), { force: true });
        push.badges([me, peer]);
        return json({ ok: true, group_id: removed.id });
      }),
    },
    "/api/wallet/invite-pass": {
      GET: route(async (_req, me) => {
        if (!config.walletPass) return json({ error: "Apple Wallet passes aren't set up on this server." }, 503);
        const { token, name } = asUser(me, () => ({
          token: accounts.walletInviteToken(me),
          name: accounts.mePayload(me).user.name,
        }));
        const pass = await generateInvitePass(config.walletPass, {
          userId: me,
          userName: name,
          inviteUrl: `${config.publicUrl}/invite/${token}`,
          iconPng: new Uint8Array(await Bun.file(iconPath).arrayBuffer()),
        });
        return new Response(pass, { headers: {
          "Content-Type": "application/vnd.apple.pkpass",
          "Content-Disposition": 'attachment; filename="links-invite.pkpass"',
          "Cache-Control": "no-store",
        } });
      }),
    },
    "/api/wallet/invite-pass/reset": {
      POST: route((_req, me) => {
        asUser(me, () => accounts.resetWalletInviteToken(me));
        return json({ ok: true });
      }, inviteWrite),
    },
    "/invite/:token": {
      GET: (req: Request & { params: { token: string } }) => {
        const { token } = req.params;
        if (!INVITE_TOKEN_RE.test(token)) return new Response("Not found\n", { status: 404 });
        const open = accounts.openInvite(token);
        const invite = open ? { ...open, open: true } : accounts.pendingInvite(token) ?? accounts.walletInvite(token);
        return new Response(invitePage(config, token, invite), {
          status: invite ? 200 : 404,
          headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" },
        });
      },
    },
    "/icon.png": new Response(Bun.file(iconPath), {
      headers: { "Content-Type": "image/png", "Cache-Control": "public, max-age=86400" },
    }),
    "/app-preview.png": new Response(Bun.file(appPreviewPath), {
      headers: { "Content-Type": "image/png", "Cache-Control": "public, max-age=86400" },
    }),
    "/share-sheet.webp": new Response(Bun.file(shareSheetPath), {
      headers: { "Content-Type": "image/webp", "Cache-Control": "public, max-age=86400" },
    }),
    "/link-reactions.webp": new Response(Bun.file(linkReactionsPath), {
      headers: { "Content-Type": "image/webp", "Cache-Control": "public, max-age=86400" },
    }),
    "/queue-widget.webp": new Response(Bun.file(queueWidgetPath), {
      headers: { "Content-Type": "image/webp", "Cache-Control": "public, max-age=86400" },
    }),

    // Report a link, comment or person. Links and comments are hidden for the reporter at once.
    // The owner reads reports with `links-server reports` (and in the log).
    "/api/reports": {
      POST: route(async (req, me) => {
        const data = await readJson(req);
        if (!REPORT_REASONS.includes(data.reason)) throw new BadRequest("Pick a reason for the report.");
        const details = clipText(data.details, 1000);
        const { id, label, linkId } = asUser(me, () => {
          const target = reportTarget(data, me);
          const { changes, lastInsertRowid } = db.run(
            "INSERT OR IGNORE INTO reports (reporter, link_id, comment_id, user_id, reason, details, snapshot, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            [me, target.link_id, target.comment_id, target.user_id, data.reason, details, JSON.stringify(target.snapshot), now()],
          );
          // Copied only for a report that was saved, so a repeat (ignored) leaves no stray copy.
          const photo = "photo" in target ? target.photo : null;
          if (changes && photo && !accounts.keepPhotoForReport(photo)) {
            db.run("UPDATE reports SET snapshot = json_set(snapshot, '$.photo_copy', NULL) WHERE id = ?", [lastInsertRowid]);
          }
          return { id: changes ? Number(lastInsertRowid) : null, label: target.label, linkId: target.link_id };
        });
        if (id !== null) {
          console.log(`report ${id}: ${data.reason}, ${label}, by ${me}`);
          if (linkId !== null) push.badges([me]); // a reported link leaves To Watch
        }
        return json({ ok: true }, 201);
      }, { limits: ["reports"] }),
    },

    // One-way: the blocker stops seeing the blocked person's links, marks and reactions. The
    // blocked person isn't told, and sees no change.
    "/api/blocks": {
      POST: route(async (req, me) => {
        const id = String((await readJson(req)).user_id ?? "");
        if (id === me) throw new BadRequest("You can't block yourself.");
        asUser(me, () => {
          // Only someone I can see: a block is how blocked people stay in my `users`.
          if (!db.query("SELECT 1 FROM users WHERE id = ?").get(id) || !sees(me, id)) throw new NotFound("That person isn't in Links anymore.");
          db.run("INSERT OR IGNORE INTO blocks (blocker, blocked, created_at) VALUES (?, ?, ?)", [me, id, now()]);
        });
        push.badges([me]);
        return json({ blocked: [...blockedBy(me)] });
      }),
    },
    // The id is URL-encoded (legacy ones look like legacy:<name>); Bun has already decoded the param.
    "/api/blocks/:user_id": {
      DELETE: route<Request & { params: { user_id: string } }>((req, me) => {
        db.run("DELETE FROM blocks WHERE blocker = ? AND blocked = ?", [me, req.params.user_id]);
        push.badges([me]);
        return json({ blocked: [...blockedBy(me)] });
      }),
    },

    "/api/links": {
      POST: route(async (req, me) => {
        const data = await readJson(req);
        const { link, duplicate } = await addLink(data.url ?? data.text, data.note, data.group_id, me);
        return json({ link, duplicate }, duplicate ? 200 : 201);
      }, { limits: ["links"] }),
    },
    "/api/links/:id": {
      // Only the sender writes a link's note, so nobody someone blocked can put words under it.
      PATCH: route<WithId>(async (req, me) => {
        const id = linkId(req, me);
        const note = clipText((await readJson(req)).note, 500);
        if (sender(id) !== me) throw new AuthError("Only the person who sent a link can change its note.", 403);
        accounts.screen(note, "note");
        asUser(me, () => {
          stillSees(id, me);
          db.run("UPDATE links SET note = ? WHERE id = ?", [note, id]);
        });
        return json({ link: getLink(id, me) });
      }),
      DELETE: route<WithId>((req, me) => {
        const id = linkId(req, me);
        if (hasBlocked(sender(id), me)) throw new AuthError("You can't delete this link.", 403);
        const badgesChange = push.enabled ? push.unwatchedBy(id) : [];
        deleteLink(db, config.dataDir, id);
        push.badges(badgesChange);
        return json({ ok: true });
      }),
    },
    "/api/links/:id/comments": {
      GET: route<WithId>((req, me) => json({ comments: commentsFor(linkId(req, me), me) })),
      POST: route<WithId>(async (req, me) => {
        const id = linkId(req, me);
        const { body, photo, mentions: explicit } = await readComment(req);
        const comment = asUser(me, () => {
          stillSees(id, me);
          const at = now();
          const { lastInsertRowid } = db.run("INSERT INTO comments (link_id, person, body, created_at) VALUES (?, ?, ?, ?)", [id, me, body, at]);
          if (photo) db.run("INSERT INTO comment_photos (comment_id, type, bytes) VALUES (?, ?, ?)", [lastInsertRowid, photo.type, photo.bytes]);
          // Replying means they've seen it. No "saw your link" push: the comment alert covers it.
          const nowSeen = db.run("INSERT OR IGNORE INTO seen (link_id, person, seen_at) VALUES (?, ?, ?)", [id, me, at]).changes > 0;
          if (nowSeen) recordSenderCatchUp(id, me);
          const mentions = replaceCommentMentions(Number(lastInsertRowid), id, me, body, explicit);
          const row: CommentRow = { id: Number(lastInsertRowid), link_id: id, person: me, body, created_at: at, edited_at: null,
            ...(photo ? { has_photo: true } : {}), ...(mentions.length ? { mentions } : {}) };
          return { row, leftToWatch: nowSeen && (db.query("SELECT added_by FROM links WHERE id = ?").get(id) as { added_by: string }).added_by !== me };
        });
        if (comment.leftToWatch) push.badges([me]);
        if (push.enabled) track(Promise.resolve().then(() => push.newComment(comment.row.id)));
        return json({ comment: comment.row }, 201);
      }, { limits: (req) => COMMENT_UPLOAD.test(req.headers.get("content-type") ?? "")
        ? ["comments", "photos"] : ["comments"] }),
    },
    "/api/comments/:id": {
      PATCH: route<WithId>(async (req, me) => {
        const { body, mentions } = await readJson(req);
        const comment = asUser(me, () => {
          const row = commentOf(req.params.id, me);
          if (row.person !== me) throw new AuthError("Only the author can change a comment.", 403);
          const clean = commentBody(body, row.has_photo);
          db.run("UPDATE comments SET body = ?, edited_at = ? WHERE id = ?", [clean, now(), row.id]);
          replaceCommentMentions(row.id, row.link_id, me, clean, commentMentionIds(mentions));
          return commentOf(req.params.id, me);
        });
        return json({ comment });
      }),
      DELETE: route<WithId>((req, me) => {
        const row = commentOf(req.params.id, me);
        if (row.person !== me) throw new AuthError("Only the author can delete a comment.", 403);
        db.run("DELETE FROM comments WHERE id = ?", [row.id]);
        return json({ ok: true });
      }),
    },
    "/api/comments/:id/photo": {
      GET: route<WithId>((req, me) => {
        const comment = commentOf(req.params.id, me);
        const photo = db.query("SELECT type, bytes FROM comment_photos WHERE comment_id = ?").get(comment.id) as
          { type: string; bytes: Uint8Array<ArrayBuffer> } | null;
        if (!photo) throw new NotFound("No photo on that comment.");
        return new Response(photo.bytes, { headers: { "Content-Type": photo.type, "Cache-Control": "private, no-store",
          "Content-Security-Policy": "default-src 'none'; sandbox", "X-Content-Type-Options": "nosniff" } });
      }),
    },
    "/api/links/:id/favorite": {
      PUT: route<WithId>((req, me) => setFavorite(req, me, true)),
      DELETE: route<WithId>((req, me) => setFavorite(req, me, false)),
    },
    "/api/links/:id/refresh": {
      POST: route<WithId>((req, me) => {
        const id = linkId(req, me);
        const row = db.query("SELECT * FROM links WHERE id = ?").get(id) as LinkRow;
        if (row.meta !== "pending") {
          db.run("UPDATE links SET meta = 'pending' WHERE id = ?", [id]);
          startMetadataFetch(id, row.url, row.platform);
        }
        return json({ link: getLink(id, me) });
      }),
    },
    "/api/links/:id/nudge": {
      POST: route<WithId>(async (req, me) => {
        const id = linkId(req, me);
        const { people } = await readJson(req);
        if (people !== undefined && (!Array.isArray(people) || people.some((p) => typeof p !== "string"))) {
          throw new BadRequest("Choose people to nudge.");
        }
        const nudged = asUser(me, () => {
          stillSees(id, me);
          if (sender(id) !== me) throw new AuthError("Only the person who sent a link can nudge someone.", 403);
          const link = db.query("SELECT group_id FROM links WHERE id = ?").get(id) as { group_id: number };
          const candidates = db.query(`SELECT m.user_id, n.nudged_at FROM group_members m
            LEFT JOIN nudges n ON n.link_id = ?1 AND n.person = m.user_id
            WHERE m.group_id = ?2 AND m.user_id != ?3 AND m.user_id NOT LIKE ?4
              AND NOT EXISTS (SELECT 1 FROM seen WHERE link_id = ?1 AND person = m.user_id)
              AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?3 AND blocked = m.user_id)`)
            .all(id, link.group_id, me, `${LEGACY}%`) as { user_id: string; nudged_at: number | null }[];
          const requested = candidates.filter((p) => !people?.length || people.includes(p.user_id));
          const at = now();
          const eligible = requested.filter((p) => p.nudged_at === null || p.nudged_at <= at - 86400);
          if (!eligible.length) {
            if (requested.length) throw new AuthError("You've already nudged them. Try again after 24 hours.", 429);
            throw new BadRequest("There's nobody to nudge right now.");
          }
          for (const p of eligible) db.run(`INSERT INTO nudges (link_id, person, nudged_at) VALUES (?, ?, ?)
            ON CONFLICT(link_id, person) DO UPDATE SET nudged_at = excluded.nudged_at`, [id, p.user_id, at]);
          return eligible.map((p) => p.user_id);
        });
        if (push.enabled) track(Promise.resolve().then(() => push.nudge(id, nudged)));
        return json({ nudged, link: getLink(id, me) });
      }),
    },
    "/api/links/:id/seen": {
      POST: route<WithId>(async (req, me) => {
        const id = linkId(req, me);
        const seen = (await readJson(req)).seen ?? true;
        const { newlySeen, caughtUp } = asUser(me, () => {
          stillSees(id, me);
          if (seen) {
            const newlySeen = db.run("INSERT OR IGNORE INTO seen (link_id, person, seen_at) VALUES (?, ?, ?)", [id, me, now()]).changes > 0;
            return { newlySeen, caughtUp: newlySeen && recordSenderCatchUp(id, me) };
          }
          db.run("DELETE FROM seen WHERE link_id = ? AND person = ?", [id, me]);
          return { newlySeen: false, caughtUp: false };
        });
        push.badges([me]);
        if (newlySeen) push.activity(id, me, "watched", caughtUp);
        return json({ link: getLink(id, me) });
      }),
    },
    "/api/links/:id/react": {
      POST: react,
      PUT: react,
    },

    // Public like /l/:token/image: only people shown the photo's random address can load it, and
    // AsyncImage sends no session. A new photo gets a new address, so this one never changes.
    "/photos/:token": {
      GET: route<Request & { params: { token: string } }>(async (req) => {
        const token = req.params.token;
        if (!TOKEN.test(token) || !accounts.photoOwner(token)) throw new NotFound("Not found");
        const file = Bun.file(accounts.photoPath(token));
        if (!(await file.exists())) throw new NotFound("Not found");
        const bytes = await file.bytes();
        return new Response(bytes, { headers: { "Content-Type": photoType(bytes) ?? "application/octet-stream",
          "Cache-Control": "public, max-age=31536000, immutable",
          "Content-Security-Policy": "default-src 'none'; sandbox", "X-Content-Type-Options": "nosniff" } });
      }, pub),
    },
    "/thumbs/:id": { GET: route<WithId>(serveThumb) },
    // The version only changes the URL, so phones re-download a replaced thumbnail.
    "/thumbs/:id/:v": { GET: route<WithId>(serveThumb) },
  };

  function serveThumb(req: WithId, me: string) {
    const id = linkId(req, me);
    const row = db.query("SELECT thumb_type FROM links WHERE id = ?").get(id) as { thumb_type: string | null };
    const file = Bun.file(join(config.dataDir, "thumbs", String(id)));
    if (!row.thumb_type) throw new NotFound("Not found");
    return file.exists().then((exists) => {
      if (!exists) throw new NotFound("Not found");
      return new Response(file, { headers: { "Content-Type": row.thumb_type!, "Cache-Control": "private, max-age=2592000",
        "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; sandbox", "X-Content-Type-Options": "nosniff" } });
    });
  }

  function publicLink(token: string): LinkRow | null {
    if (!TOKEN.test(token)) return null;
    return db.query("SELECT * FROM links WHERE share_token = ?").get(token) as LinkRow | null;
  }

  /** Resolves once in-flight preview fetches and pushes finish (tests use this). */
  const idle = async () => { while (pending.size) await Promise.all([...pending]); };

  return {
    db,
    accounts,
    routes,
    push,
    idle,
    /** Shutting down: sends the pushes still waiting, then waits for in-flight work, up to `timeoutMs`. */
    drain: async (timeoutMs: number) => {
      push.flush();
      await Promise.race([idle(), Bun.sleep(timeoutMs)]);
    },
    fallback: route(() => { throw new NotFound("Not found"); }, pub),
  };
}

export function startServer(config: Config, opts: AppOptions = {}) {
  const app = createApp(config, opts);
  const named = new Set((app.db.query("SELECT photo FROM users WHERE photo <> ''").all() as { photo: string }[]).map((r) => r.photo));
  const evidence = new Set((app.db.query("SELECT json_extract(snapshot, '$.photo_copy') AS copy FROM reports WHERE json_extract(snapshot, '$.photo_copy') IS NOT NULL")
    .all() as { copy: string }[]).map((r) => r.copy));
  const photos = readdirSync(join(config.dataDir, "photos"), { withFileTypes: true })
    .filter((f) => f.isFile() && (f.name.endsWith(".part") || !named.has(f.name))).map((f) => f.name);
  const reported = readdirSync(join(config.dataDir, "report-photos"), { withFileTypes: true })
    .filter((f) => f.isFile() && !evidence.has(join("report-photos", f.name))).map((f) => f.name);
  for (const f of photos) rmSync(join(config.dataDir, "photos", f));
  for (const f of reported) rmSync(join(config.dataDir, "report-photos", f));
  if (photos.length || reported.length) console.log(`removed ${photos.length} orphaned profile photo(s) and ${reported.length} report photo(s)`);
  const server = Bun.serve({
    port: config.port,
    hostname: config.hostname,
    // Outlast Caddy's 2m upstream keep-alive and URLSession reuse: an expired connection
    // loses non-idempotent requests (502 through Caddy, "connection lost" directly).
    idleTimeout: 255,
    // JSON bodies stop at readJson's 64 KB; photo uploads can take more.
    maxRequestBodySize: MAX_PHOTO_BYTES + 65536,
    routes: app.routes,
    fetch: app.fallback,
  });
  return { app, server };
}
