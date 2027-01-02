/**
 * Push notifications through APNs: token-based (.p8) auth over one HTTP/2 connection per host.
 * https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns
 *
 * Sends never block an API response; each is handed to `track` so tests can await them.
 */
import type { Database } from "bun:sqlite";
import { readFileSync } from "node:fs";
import http2 from "node:http2";
import { type Accounts, publicUser } from "./accounts.ts";
import type { ApnsEnv, Config } from "./config.ts";
import { localClock } from "./catchup.ts";
import { now, SHARED_SENDER_LINK, UNSEEN_LINK, type UserRow } from "./db.ts";
import { BadRequest, clip, clipText } from "./links.ts";

/** Same nouns as `Platform.noun` in ios/LinksKit/Sources/LinksKit/Models.swift, mid-sentence. */
const NOUNS: Record<string, string> = {
  tiktok: "TikTok", instagram: "Instagram post", youtube: "YouTube link", x: "post on X",
  reddit: "Reddit post", facebook: "Facebook post", web: "link",
};
const article = (noun: string) => (/^[aeiou]/i.test(noun) ? "an" : "a");
const nounOf = (platform: string) => NOUNS[platform] ?? NOUNS.web!;

/**
 * `ShareSuggestions.conversationID(for:)`, so each chat's notifications group with its share
 * suggestion. The default chat keeps the id from before groups.
 */
const threadId = (groupId: number, isDefault: number) => (isDefault ? "links-inbox" : `links-group-${groupId}`);
/** `r` (a user id expression) is in link `l`'s chat. */
const IN_CHAT = (r: string, l: string) =>
  `EXISTS (SELECT 1 FROM group_members WHERE group_id = ${l}.group_id AND user_id = ${r})`;
const MAX_PAYLOAD = 4096;
const MAX_AVATAR_URL = 1024;
/** Provider tokens must be refreshed every 20–60 minutes. */
const JWT_TTL_S = 50 * 60;
const IDLE_PING_MS = 60 * 60 * 1000;
const REQUEST_TIMEOUT_MS = 15_000;

export type PushType = "alert" | "badge";

/** What someone did to a link that its sender can get a push about. */
export type Activity = "watched" | "reacted";
interface PendingActivity { linkId: number; actor: string; kinds: Set<Activity>; caughtUp: boolean; timer: Timer; done: () => void }
const wants = (sender: { push_watched: number; push_reactions: number }, kind: Activity) =>
  !!(kind === "watched" ? sender.push_watched : sender.push_reactions);

export interface Device { token: string; env: ApnsEnv; updated_at: number; user_id: string }

export interface PushOptions {
  /** How long badge updates for one person wait for more changes before one push goes out. */
  badgeDelayMs?: number;
  /** How long someone's watched mark or reaction waits for the other, to go out as one push. */
  activityDelayMs?: number;
  /** Wait before retrying a 429. */
  retryDelayMs?: number;
}

export const pushEnabled = (c: Config) => !!(c.apnsTeamId && c.apnsTopic && c.apnsKey);

const b64url = (data: string | ArrayBuffer) =>
  Buffer.from(typeof data === "string" ? Buffer.from(data) : new Uint8Array(data)).toString("base64url");

export function pemToDer(pem: string): Uint8Array<ArrayBuffer> {
  const der = Buffer.from(pem.replace(/-----[^-]+-----/g, "").replace(/\s+/g, ""), "base64");
  return new Uint8Array(der).slice();
}

/** Measure as APNs does: UTF-8 bytes of the JSON body. */
const size = (payload: unknown) => Buffer.byteLength(JSON.stringify(payload));

export class Pusher {
  readonly enabled: boolean;
  private signingKey: Promise<CryptoKey> | null = null;
  private jwt: { jwt: string; iat: number } | null = null;
  private minting: Promise<string> | null = null;
  private conns = new Map<string, { session: http2.ClientHttp2Session; lastUsed: number; timer: Timer }>();
  private badgeTimers = new Map<string, { timer: Timer; done: () => void }>();
  private pendingActivity = new Map<string, PendingActivity>();
  private friendRequestSent = new Map<string, number>();
  private badgeDelayMs: number;
  private activityDelayMs: number;
  private retryDelayMs: number;
  private catchupTimer?: Timer;

  constructor(
    private db: Database,
    private config: Config,
    private accounts: Accounts,
    private track: (task: Promise<void>) => void,
    opts: PushOptions = {},
  ) {
    this.enabled = pushEnabled(config);
    this.badgeDelayMs = opts.badgeDelayMs ?? 2000;
    this.activityDelayMs = opts.activityDelayMs ?? 60_000;
    this.retryDelayMs = opts.retryDelayMs ?? 1000;
    if (this.enabled && config.catchupIntervalMs > 0) {
      this.catchupTimer = setInterval(() => this.track(this.catchUp(new Date())), config.catchupIntervalMs);
      this.catchupTimer.unref();
    }
  }

  // MARK: Events

  /** A new link: alert everyone who can see it except its sender. Skipped if it's gone by now. */
  async newLink(linkId: number) {
    const link = this.db.query(
      `SELECT l.title, l.note, l.platform, l.added_by, l.group_id, l.thumb_type, l.thumb_v, u.name,
              g.name AS chat, g.is_default
         FROM links l JOIN users u ON u.id = l.added_by JOIN groups g ON g.id = l.group_id WHERE l.id = ?`,
    ).get(linkId) as { title: string | null; note: string; platform: string; added_by: string; group_id: number;
                       thumb_type: string | null; thumb_v: number | null; name: string;
                       chat: string; is_default: number } | null;
    if (!link) return;
    const recipients = this.db.query(
      `SELECT DISTINCT d.user_id FROM device_tokens d WHERE d.user_id != ?1
         AND EXISTS (SELECT 1 FROM group_members WHERE group_id = ?3 AND user_id = d.user_id)
         AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = d.user_id AND blocked = ?1)
         AND NOT EXISTS (SELECT 1 FROM reports WHERE reporter = d.user_id AND link_id = ?2)`,
    ).all(link.added_by, linkId, link.group_id) as { user_id: string }[];
    const noun = nounOf(link.platform);
    const lead = `sent ${article(noun)} ${noun}`;
    // A named chat other than the default one says where it was sent, as Messages does.
    const named = !link.is_default && !!link.chat;
    const title = named ? `${link.name} in ${link.chat}` : link.name;
    // For the app's Notification Service Extension, which shows the sender's photo (as Messages
    // does) and attaches the thumbnail, fetched with the phone's own session.
    // A photo URL too long to leave room for the alert in 4 KB is left out (the push still goes).
    // Their uploaded photo, else their WorkOS picture, as the app shows them.
    const sender = this.db.query("SELECT * FROM users WHERE id = ?").get(link.added_by) as UserRow;
    const avatar = publicUser(sender, this.config.publicUrl).avatar;
    const rich = {
      sender_name: link.name,
      ...(avatar && avatar.length <= MAX_AVATAR_URL ? { sender_avatar: avatar } : {}),
      ...(named ? { chat: link.chat } : {}),
      ...(link.thumb_type ? { thumb: `/thumbs/${linkId}${link.thumb_v ? `/${link.thumb_v}` : ""}` } : {}),
    };
    const quiet = (user: string) => this.isMuted(link.group_id, user) ||
      (this.config.catchupIntervalMs > 0 &&
        (this.db.query("SELECT catchup_minute FROM users WHERE id = ?").get(user) as UserRow).catchup_minute !== null);
    const muted = recipients.filter(({ user_id }) => quiet(user_id));
    this.badges(muted.map(({ user_id }) => user_id));
    await Promise.all(recipients.filter(({ user_id }) => !quiet(user_id)).map(({ user_id }) => this.toPerson(user_id, "alert", (badge) => this.fit({
      aps: {
        alert: { title, body: [lead, link.title, link.note] as const },
        badge, sound: "default", "thread-id": threadId(link.group_id, link.is_default), category: "NEW_LINK", "mutable-content": 1,
      },
      link_id: linkId, sender_id: link.added_by, group_id: link.group_id, ...rich,
    }))));
  }

  async nudge(linkId: number, people: string[]) {
    if (!this.enabled) return;
    const link = this.db.query(`SELECT l.title, l.platform, l.added_by, l.group_id, u.name, g.is_default
      FROM links l JOIN users u ON u.id = l.added_by JOIN groups g ON g.id = l.group_id WHERE l.id = ?`)
      .get(linkId) as { title: string | null; platform: string; added_by: string; group_id: number; name: string; is_default: number } | null;
    if (!link) return;
    const recipients = people.filter((person) => !this.isMuted(link.group_id, person)
      && this.db.query(`SELECT 1 FROM group_members WHERE group_id = ?1 AND user_id = ?2
        AND NOT EXISTS (SELECT 1 FROM blocks WHERE (blocker = ?2 AND blocked = ?3) OR (blocker = ?3 AND blocked = ?2))
        AND NOT EXISTS (SELECT 1 FROM reports WHERE reporter = ?2 AND link_id = ?4)`)
        .get(link.group_id, person, link.added_by, linkId));
    await Promise.all(recipients.map((person) => this.toPerson(person, "alert", (badge) => this.fit({
      aps: {
        alert: { title: `${link.name} nudged you`, body: ["", link.title || nounOf(link.platform), ""] as const },
        badge, sound: "default", "thread-id": threadId(link.group_id, link.is_default), category: "NUDGE",
      },
      link_id: linkId, group_id: link.group_id, sender_id: link.added_by,
    }))));
  }

  async newComment(commentId: number) {
    if (!this.enabled) return;
    const comment = this.db.query(`SELECT c.body, c.person, c.link_id, l.added_by, l.group_id,
      u.name, g.name AS chat, g.is_default FROM comments c
      JOIN links l ON l.id = c.link_id JOIN users u ON u.id = c.person
      JOIN groups g ON g.id = l.group_id WHERE c.id = ?`).get(commentId) as {
        body: string; person: string; link_id: number; added_by: string; group_id: number;
        name: string; chat: string; is_default: number;
      } | null;
    if (!comment) return;
    const recipients = this.db.query(`SELECT m.user_id,
      EXISTS (SELECT 1 FROM comment_mentions WHERE comment_id = ?5 AND user_id = m.user_id) AS mentioned
      FROM group_members m WHERE m.group_id = ?1 AND m.user_id != ?2
      AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = m.user_id AND blocked IN (?2, ?3))
      AND NOT EXISTS (SELECT 1 FROM reports WHERE reporter = m.user_id AND (link_id = ?4 OR comment_id = ?5))`)
      .all(comment.group_id, comment.person, comment.added_by, comment.link_id, commentId) as { user_id: string; mentioned: number }[];
    const title = !comment.is_default && comment.chat ? `${comment.name} in ${comment.chat}` : comment.name;
    await Promise.all(recipients.filter(({ user_id }) => !this.isMuted(comment.group_id, user_id))
      .map(({ user_id, mentioned }) => this.toPerson(user_id, "alert", (badge) => this.fit({
        aps: {
          alert: { title, body: [mentioned ? "mentioned you" : "commented", null, comment.body || "Photo"] as const },
          badge, sound: "default", "thread-id": threadId(comment.group_id, comment.is_default), category: "COMMENT",
        },
        link_id: comment.link_id, group_id: comment.group_id, comment_id: commentId,
      }))));
  }

  /** Someone sent a friend request by email (at most one alert per requester/recipient pair per 24h). */
  async friendRequest(requesterId: string, recipientId: string) {
    const at = now();
    const key = `${requesterId}\0${recipientId}`;
    const last = this.friendRequestSent.get(key);
    if (last !== undefined && at - last < 86_400) return;
    if (this.friendRequestSent.size > 1000) {
      for (const [k, t] of this.friendRequestSent) if (at - t >= 86_400) this.friendRequestSent.delete(k);
    }
    const requester = this.db.query("SELECT name FROM users WHERE id = ?").get(requesterId) as { name: string } | null;
    if (!requester) return;
    this.friendRequestSent.set(key, at);
    await this.toPerson(recipientId, "alert", (badge) => this.fit({
      aps: {
        alert: { title: requester.name, body: ["sent you a friend request", null, ""] as const },
        badge, sound: "default", "thread-id": "links-friends",
      },
    }));
  }

  /** Someone accepted a friend request: opens their new 1-on-1 chat on tap. */
  async friendRequestAccepted(accepterId: string, requesterId: string, groupId: number) {
    const accepter = this.db.query("SELECT name FROM users WHERE id = ?").get(accepterId) as { name: string } | null;
    if (!accepter) return;
    await this.toPerson(requesterId, "alert", (badge) => this.fit({
      aps: {
        alert: { title: accepter.name, body: ["accepted your friend request", null, ""] as const },
        badge, sound: "default", "thread-id": threadId(groupId, 0),
      },
      group_id: groupId,
    }));
  }

  /**
   * Someone watched or reacted to a link: a passive alert (no sound, screen stays off) for its
   * sender, if they want that kind. Both from one person within `activityDelayMs` go out as one
   * push ("saw and reacted 😂 to your TikTok"), except catch-up alerts stay separate. The first
   * waits for the other unless it can't come (already seen or reacted, or that kind is off).
   */
  activity(linkId: number, actor: string, kind: Activity, caughtUp = false) {
    if (!this.enabled) return;
    const target = this.activityTarget(linkId, actor);
    if (!target || !wants(target, kind)) return;
    const key = `${linkId}:${actor}`;
    let pending = this.pendingActivity.get(key);
    if (!pending) {
      let done!: () => void;
      const task = new Promise<void>((resolve) => { done = resolve; });
      const timer = setTimeout(() => this.flushActivity(key), this.activityDelayMs);
      pending = { linkId, actor, kinds: new Set(), caughtUp: false, timer, done };
      this.pendingActivity.set(key, pending);
      this.track(task);
    }
    pending.kinds.add(kind);
    pending.caughtUp ||= caughtUp;
    const other: Activity = kind === "watched" ? "reacted" : "watched";
    if (pending.kinds.has(other) || !wants(target, other) || this.did(linkId, actor, other)) this.flushActivity(key);
  }

  private isMuted(groupId: number, user: string): boolean {
    return !!this.db.query(`SELECT 1 FROM group_members WHERE group_id = ? AND user_id = ?
      AND muted = 1 AND (muted_until IS NULL OR muted_until > ?)`).get(groupId, user, now());
  }

  /** The link's sender and their settings, if they're still in its chat and neither person blocked the other. */
  private activityTarget(linkId: number, actor: string) {
    const link = this.db.query(
      `SELECT l.title, l.platform, l.added_by, l.group_id, g.is_default, u.push_watched, u.push_reactions
         FROM links l JOIN groups g ON g.id = l.group_id JOIN users u ON u.id = l.added_by
         WHERE l.id = ?1 AND ${IN_CHAT("l.added_by", "l")}`,
    ).get(linkId) as { title: string | null; platform: string; added_by: string; group_id: number; is_default: number;
                       push_watched: number; push_reactions: number } | null;
    if (!link || link.added_by === actor) return null; // also once the sender has left the chat
    if (this.isMuted(link.group_id, link.added_by)) return null;
    if (this.db.query(`SELECT 1 FROM blocks WHERE (blocker = ?1 AND blocked = ?2)
      OR (blocker = ?2 AND blocked = ?1)`).get(link.added_by, actor)) return null;
    return link;
  }

  private did(linkId: number, actor: string, kind: Activity) {
    return !!this.db.query(kind === "watched"
      ? "SELECT 1 FROM seen WHERE link_id = ? AND person = ?"
      : "SELECT 1 FROM reactions WHERE link_id = ? AND person = ?").get(linkId, actor);
  }

  /** Send what's still true of a person's pending activity on a link: unwatching or unreacting since drops that part. */
  private flushActivity(key: string) {
    const pending = this.pendingActivity.get(key);
    if (!pending) return;
    clearTimeout(pending.timer);
    this.pendingActivity.delete(key);
    this.sendActivity(pending).catch((e) => console.error(`push: ${e}`)).finally(pending.done);
  }

  private async sendActivity({ linkId, actor, kinds, caughtUp }: PendingActivity) {
    const link = this.activityTarget(linkId, actor);
    if (!link) return;
    const watched = kinds.has("watched") && wants(link, "watched") && this.did(linkId, actor, "watched");
    const emoji = kinds.has("reacted") && wants(link, "reacted")
      ? (this.db.query("SELECT emoji FROM reactions WHERE link_id = ? AND person = ?").get(linkId, actor) as { emoji: string } | null)?.emoji
      : undefined;
    if (!watched && !emoji) return;
    const name = (this.db.query("SELECT name FROM users WHERE id = ?").get(actor) as { name: string } | null)?.name;
    if (!name) return;
    const noun = nounOf(link.platform);
    const summary = watched && caughtUp && !this.db.query(
      `SELECT 1 FROM links WHERE ${SHARED_SENDER_LINK} AND ${UNSEEN_LINK} LIMIT 1`,
    ).get(actor, link.added_by);
    const sendAlert = (lead: string, title: string | null, thread: string) => this.toPerson(link.added_by, "alert", (badge) => this.fit({
      aps: {
        alert: { title: name, body: [lead, title, ""] as const },
        badge, "thread-id": thread, "interruption-level": "passive",
      },
      link_id: linkId, sender_id: actor, group_id: link.group_id,
    }));
    const alerts = [];
    if (summary) alerts.push(sendAlert("is all caught up on your links", null, "sender-catchup"));
    if ((watched && !summary) || emoji) {
      const lead = emoji ? `${watched && !summary ? "saw and " : ""}reacted ${emoji} to your ${noun}` : `saw your ${noun}`;
      alerts.push(sendAlert(lead, link.title, threadId(link.group_id, link.is_default)));
    }
    await Promise.all(alerts);
  }

  /** People who'd have this link in To Watch: call before deleting it, then `badges()` them. */
  unwatchedBy(linkId: number): string[] {
    return (this.db.query(
      `SELECT u.id FROM users u JOIN links l ON l.id = ?1 WHERE u.id != l.added_by AND ${IN_CHAT("u.id", "l")}
         AND NOT EXISTS (SELECT 1 FROM seen WHERE link_id = l.id AND person = u.id)
         AND NOT EXISTS (SELECT 1 FROM reports WHERE reporter = u.id AND link_id = l.id)
         AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = u.id AND blocked = l.added_by)`,
    ).all(linkId) as { id: string }[]).map((r) => r.id);
  }

  /** People with a link `sender` sent in their To Watch (deleting the account deletes its links). */
  unwatchedFrom(sender: string): string[] {
    return (this.db.query(
      `SELECT DISTINCT u.id FROM users u JOIN links l ON l.added_by = ?1 WHERE u.id != ?1 AND ${IN_CHAT("u.id", "l")}
         AND NOT EXISTS (SELECT 1 FROM seen WHERE link_id = l.id AND person = u.id)
         AND NOT EXISTS (SELECT 1 FROM reports WHERE reporter = u.id AND link_id = l.id)
         AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = u.id AND blocked = ?1)`,
    ).all(sender) as { id: string }[]).map((r) => r.id);
  }

  /**
   * Badge-only pushes, coalesced per person: changes within `badgeDelayMs` send one push with the
   * count at the end. Goes to all their devices, the one that made the change too.
   */
  badges(people: Iterable<string>) {
    if (!this.enabled) return;
    for (const person of people) {
      if (this.badgeTimers.has(person)) continue;
      let done!: () => void;
      const task = new Promise<void>((resolve) => { done = resolve; });
      const timer = setTimeout(() => this.flushBadge(person), this.badgeDelayMs);
      this.badgeTimers.set(person, { timer, done });
      this.track(task);
    }
  }

  private flushBadge(person: string) {
    const pending = this.badgeTimers.get(person);
    if (!pending) return;
    clearTimeout(pending.timer);
    this.badgeTimers.delete(person);
    this.toPerson(person, "badge", (badge) => ({ aps: { badge } })).catch((e) => console.error(`push: ${e}`)).finally(pending.done);
  }

  /** Send everything still waiting now (shutting down): an activity push can wait up to a minute. */
  flush() {
    for (const person of [...this.badgeTimers.keys()]) this.flushBadge(person);
    for (const key of [...this.pendingActivity.keys()]) this.flushActivity(key);
  }

  /** Same as the app's To Watch: visible links from other people that they haven't watched. */
  toWatch(person: string): number {
    return (this.db.query(
      `SELECT COUNT(*) AS n FROM links WHERE added_by != ?1 AND ${IN_CHAT("?1", "links")}
         AND NOT EXISTS (SELECT 1 FROM seen WHERE link_id = links.id AND person = ?1)
         AND NOT EXISTS (SELECT 1 FROM reports WHERE reporter = ?1 AND link_id = links.id)
         AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?1 AND blocked = links.added_by)`,
    ).get(person) as { n: number }).n;
  }

  async catchUp(date: Date) {
    if (!this.enabled) return;
    const users = this.db.query("SELECT * FROM users WHERE catchup_minute IS NOT NULL AND member = 1").all() as UserRow[];
    for (const user of users) {
      const clock = localClock(date, user.catchup_tz!);
      if (clock.minute < user.catchup_minute! || user.catchup_sent_on === clock.date || user.catchup_sent_on === `skipped:${clock.date}`) continue;
      const claimed = this.db.run(`UPDATE users SET catchup_sent_on = ?1 WHERE id = ?2 AND catchup_minute = ?4 AND catchup_tz = ?5
        AND (catchup_sent_on IS ?3 OR replace(catchup_sent_on, 'skipped:', '') < ?1)`,
        [clock.date, user.id, user.catchup_sent_on, user.catchup_minute, user.catchup_tz]);
      if (!claimed.changes) continue;
      const links = this.db.query(`SELECT u.id, u.name FROM links l LEFT JOIN users u ON u.id = l.added_by
        JOIN group_members m ON m.group_id = l.group_id AND m.user_id = ?1
        WHERE l.added_by != ?1 AND NOT EXISTS (SELECT 1 FROM seen WHERE link_id = l.id AND person = ?1)
        AND NOT EXISTS (SELECT 1 FROM reports WHERE reporter = ?1 AND link_id = l.id)
        AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?1 AND blocked = l.added_by)
        AND NOT (m.muted = 1 AND (m.muted_until IS NULL OR m.muted_until > ?2))
        ORDER BY l.added_at DESC, l.id DESC`).all(user.id, date.getTime() / 1000) as { id: string | null; name: string | null }[];
      if (!links.length) {
        this.db.run("UPDATE users SET catchup_sent_on = ? WHERE id = ? AND catchup_sent_on = ?", [`skipped:${clock.date}`, user.id, clock.date]);
        continue;
      }
      const names = [...new Map(links.filter((l) => l.id !== null && l.name !== null).map((l) => [l.id, l.name])).values()];
      const senders = names.length === 1 ? names[0] : names.length === 2 ? names.join(" and ")
        : `${names[0]}, ${names[1]} and ${names.length - 2} ${names.length === 3 ? "other" : "others"}`;
      await this.toPerson(user.id, "alert", (badge) => ({
        aps: { alert: { title: "Daily Catch-Up", body: `${links.length} new ${links.length === 1 ? "link" : "links"}${names.length ? ` from ${senders}` : ""}` },
          badge, sound: "default", "thread-id": "catchup" },
        open: "queue",
      }));
    }
  }

  /** Devices of live sessions (used within SESSION_DAYS) whose owner is still a member. */
  devices(person: string): Device[] {
    return this.liveDevices("AND d.user_id = ?", [person]);
  }

  private liveDevices(filter: string, args: (string | number)[]): Device[] {
    const rows = this.db.query(
      `SELECT d.token, d.env, d.updated_at, d.user_id, s.last_used FROM device_tokens d
         JOIN sessions s ON s.token_hash = d.session_hash JOIN users u ON u.id = d.user_id
         WHERE d.kind = 'app' AND u.member = 1 ${filter}`,
    ).all(...args) as (Device & { last_used: number })[];
    return rows.filter((r) => this.accounts.isLive(r.last_used))
      .map(({ token, env, updated_at, user_id }) => ({ token, env, updated_at, user_id }));
  }

  private broadcastDevices(olderThanBuild: number | null): Device[] {
    return olderThanBuild === null ? this.liveDevices("", [])
      : this.liveDevices("AND (s.last_build IS NULL OR s.last_build < ?)", [olderThanBuild]);
  }

  previewBroadcast(olderThanBuild: number | null = null) {
    const devices = this.broadcastDevices(olderThanBuild);
    return { devices: devices.length, users: new Set(devices.map((d) => d.user_id)).size, pushEnabled: this.enabled };
  }

  async broadcast({ title, body, olderThanBuild = null }: { title: string; body: string; olderThanBuild?: number | null }) {
    const payload = (badge: number) => ({ aps: { alert: { title, body }, badge, sound: "default" } });
    if (size(payload(Number.MAX_SAFE_INTEGER)) > MAX_PAYLOAD) throw new BadRequest("The notification is too long.");
    const devices = this.broadcastDevices(olderThanBuild);
    const users = new Set(devices.map((d) => d.user_id));
    const result = { matched: devices.length, users: users.size, sent: 0, failed: 0, pushEnabled: this.enabled };
    if (!this.enabled) return result;
    const bodies = new Map([...users].map((id) => [id, JSON.stringify(payload(this.toWatch(id)))]));
    for (let i = 0; i < devices.length; i += 10) {
      await Promise.all(devices.slice(i, i + 10).map(async (device) => {
        try {
          if (this.stillRegistered(device) && await this.sendToDevice(device, "alert", bodies.get(device.user_id)!)) result.sent++;
          else result.failed++;
        } catch (e) {
          console.error(`push ${device.token.slice(0, 8)}…: ${e}`);
          result.failed++;
        }
      }));
    }
    return result;
  }

  private async toPerson(person: string, type: PushType, payload: (badge: number) => unknown) {
    if (!this.enabled) return;
    const devices = this.devices(person);
    if (!devices.length) return;
    const body = JSON.stringify(payload(this.toWatch(person)));
    await Promise.all(devices.map((d) => this.send(d, type, body).catch((e) => console.error(`push ${d.token.slice(0, 8)}…: ${e}`))));
  }

  /**
   * Fill in the alert body ("sent a TikTok: Title", then the note on its own line), clipping the
   * title to 150 characters and the note to 200, then further until the payload fits in 4 KB.
   */
  private fit(payload: { aps: { alert: { title: string; body: readonly [string, string | null, string] } } & Record<string, unknown> } & Record<string, unknown>) {
    const [lead, title, note] = payload.aps.alert.body;
    let titleMax = 150, noteMax = 200;
    for (;;) {
      const t = clip(title ?? "", titleMax), n = clipText(note, noteMax);
      const body = (t ? (lead ? `${lead}: ${t}` : t) : lead) + (n ? `\n${n}` : "");
      const out = { ...payload, aps: { ...payload.aps, alert: { title: clip(payload.aps.alert.title, 100), body } } };
      if (size(out) <= MAX_PAYLOAD || (!t && !n)) return out;
      if (noteMax > 0) noteMax = noteMax > 20 ? Math.floor(noteMax / 2) : 0;
      else titleMax = titleMax > 20 ? Math.floor(titleMax / 2) : 0;
    }
  }

  // MARK: Sending

  async send(device: Device, type: PushType, body: string) {
    await this.sendToDevice(device, type, body);
  }

  /** Whether APNs accepted the notification. */
  private async sendToDevice(device: Device, type: PushType, body: string): Promise<boolean> {
    let env = device.env;
    let retried = { env: false, jwt: false, rate: false };
    for (let attempt = 0; ; attempt++) {
      if (attempt && !this.stillRegistered(device)) return false;
      const res = await this.request(env, device.token, type, body);
      if (res.status === 200) {
        if (env !== device.env) {
          this.db.run("UPDATE device_tokens SET env = ? WHERE token = ? AND updated_at = ?", [env, device.token, device.updated_at]);
        }
        return true;
      }
      const reason = res.reason;
      const short = `${device.token.slice(0, 8)}…`;
      if (res.status === 410 || reason === "ExpiredToken") {
        // Unless the app registered it again after APNs found it invalid.
        const at = (res.timestamp ?? Date.now()) / 1000;
        this.db.run("DELETE FROM device_tokens WHERE token = ? AND updated_at <= ?", [device.token, at]);
        return false;
      }
      if (reason === "BadDeviceToken") {
        const other: ApnsEnv = env === "production" ? "sandbox" : "production";
        if (!retried.env) { retried.env = true; env = other; continue; }
        this.forget(device, `push ${short}: BadDeviceToken`);
        return false;
      }
      if (reason === "DeviceTokenNotForTopic") { this.forget(device, `push ${short}: DeviceTokenNotForTopic (is APNS_TOPIC the app's bundle id?)`); return false; }
      if (reason === "ExpiredProviderToken" && !retried.jwt) { retried.jwt = true; this.jwt = null; continue; }
      if (res.status === 429 && !retried.rate) { retried.rate = true; await Bun.sleep(this.retryDelayMs); continue; }
      console.error(`push ${short}: APNs ${env} said ${res.status} ${reason ?? ""}`.trim());
      return false;
    }
  }

  /** Not signed out, taken over by another account or registered again since this send began. */
  private stillRegistered(device: Device) {
    return !!this.db.query("SELECT 1 FROM device_tokens WHERE token = ? AND user_id = ? AND updated_at = ?")
      .get(device.token, device.user_id, device.updated_at);
  }

  private forget(device: Device, message: string) {
    console.warn(`${message}; forgetting the token`);
    this.db.run("DELETE FROM device_tokens WHERE token = ? AND updated_at = ?", [device.token, device.updated_at]);
  }

  private async request(env: ApnsEnv, token: string, type: PushType, body: string) {
    const jwt = await this.providerToken();
    const session = this.connection(this.config.apnsHosts[env]);
    const headers: http2.OutgoingHttpHeaders = {
      ":method": "POST",
      ":path": `/3/device/${token}`,
      authorization: `bearer ${jwt}`,
      "apns-topic": this.config.apnsTopic,
      "apns-push-type": "alert",
      "apns-priority": type === "badge" ? "5" : "10",
      ...(type === "badge" ? { "apns-expiration": "0" } : {}),
      // Apple asks for these as never-indexed HPACK literals.
      [http2.sensitiveHeaders]: [":path", "authorization"],
    };
    return await new Promise<{ status: number; reason?: string; timestamp?: number }>((resolve, reject) => {
      const req = session.request(headers);
      let status = 0, data = "";
      req.setEncoding("utf8");
      const timer = setTimeout(() => { req.close(http2.constants.NGHTTP2_CANCEL); reject(new Error("APNs timed out")); }, REQUEST_TIMEOUT_MS);
      req.on("close", () => clearTimeout(timer));
      req.on("response", (h) => { status = Number(h[":status"]); });
      req.on("data", (chunk) => { data += chunk; });
      req.on("end", () => {
        let parsed: { reason?: string; timestamp?: number } = {};
        try { if (data) parsed = JSON.parse(data); } catch {}
        resolve({ status, reason: parsed.reason, timestamp: parsed.timestamp });
      });
      req.on("error", reject);
      req.end(body);
    });
  }

  /** One HTTP/2 connection per APNs host, reopened after an error or GOAWAY, pinged when idle. */
  private connection(host: string): http2.ClientHttp2Session {
    const existing = this.conns.get(host);
    if (existing && !existing.session.closed && !existing.session.destroyed) {
      existing.lastUsed = Date.now();
      return existing.session;
    }
    const session = http2.connect(host);
    const retire = () => {
      const c = this.conns.get(host);
      if (c?.session !== session) return;
      clearInterval(c.timer);
      this.conns.delete(host);
    };
    const drop = () => {
      retire();
      if (!session.destroyed) session.destroy();
    };
    session.on("error", (e) => { console.error(`push: ${host}: ${e}`); drop(); });
    // New sends open another connection; pushes already accepted on this one still finish.
    session.on("goaway", () => {
      retire();
      if (!session.closed) session.close();
    });
    session.on("close", drop);
    const timer = setInterval(() => {
      const c = this.conns.get(host);
      if (c && Date.now() - c.lastUsed >= IDLE_PING_MS) session.ping((err) => { if (err) drop(); });
    }, IDLE_PING_MS);
    timer.unref();
    session.unref();
    this.conns.set(host, { session, lastUsed: Date.now(), timer });
    return session;
  }

  /** The ES256 provider token, re-signed every 50 minutes. The same key and token work for both hosts. */
  async providerToken(): Promise<string> {
    const t = Math.floor(now());
    if (this.jwt && t - this.jwt.iat < JWT_TTL_S) return this.jwt.jwt;
    if (this.minting) return this.minting;
    this.minting = this.mintToken(t);
    try {
      return await this.minting;
    } finally {
      this.minting = null;
    }
  }

  private async mintToken(t: number): Promise<string> {
    const key = this.config.apnsKey;
    if (!key) throw new Error("no APNs key");
    if (!this.signingKey) {
      const signingKey = crypto.subtle.importKey("pkcs8", pemToDer(readFileSync(key.keyFile, "utf8")),
        { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
      signingKey.catch(() => { if (this.signingKey === signingKey) this.signingKey = null; });
      this.signingKey = signingKey;
    }
    const input = `${b64url(JSON.stringify({ alg: "ES256", kid: key.keyId }))}.${b64url(JSON.stringify({ iss: this.config.apnsTeamId, iat: t }))}`;
    // WebCrypto's ECDSA signature is already the raw r||s that JWS wants.
    const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, await this.signingKey, new TextEncoder().encode(input));
    const jwt = `${input}.${b64url(sig)}`;
    this.jwt = { jwt, iat: t };
    return jwt;
  }

  close() {
    if (this.catchupTimer) clearInterval(this.catchupTimer);
    for (const { timer, done } of this.badgeTimers.values()) { clearTimeout(timer); done(); }
    this.badgeTimers.clear();
    for (const { timer, done } of this.pendingActivity.values()) { clearTimeout(timer); done(); }
    this.pendingActivity.clear();
    for (const { session, timer } of this.conns.values()) { clearInterval(timer); session.close(); }
    this.conns.clear();
  }
}
