# Links

A tiny shared inbox for the articles, videos, recipes, gift ideas and other links you send each
other. Each person sees what's still
**Queue**, what they've **Seen**, and whether the stuff they **Sent** has been seen, like
iMessage read receipts.

- **`ios/`**: native SwiftUI app for iOS 18+, with a Share Extension, widgets and App Intents
- **`server/`**: the API, TypeScript on [Bun](https://bun.sh), SQLite, one self-contained binary
- **`deploy/`**: scripts to run it on a cheap VPS behind Caddy (automatic HTTPS)

Sign-in is [WorkOS AuthKit](https://workos.com/docs/authkit). Anyone can create an account without an invite.

## How sharing works

| From | What happens |
| --- | --- |
| **Any app's share sheet** (TikTok, Instagram, Safari…) | Tap **Links** to preview the link and add an optional note. Recent destinations appear first, or you can search by chat or member name. Tap **Send** next to each chat, then **Done**. |
| **Share sheet suggestions row** | Once a friend has joined (and after each send), Links donates the group to iOS, which then offers it in the top row next to Messages contacts, one tap from any app. |
| **Shortcuts / Siri / Spotlight / Action button** | "Send a link with Links" (`Send Link` intent, takes a URL or any text containing one), "What's in Links", "New Links". |
| **In the app** | Open Queue after copying a link in another app and tap **Send** on the banner. Turn it off in **Profile → Settings → Copied link banner**. **+** opens a sheet with the system Paste button (no "Allow Paste" prompt). Drag a link from Safari onto the list (iPad, iPhone). |
| **Sharing out** | Long-press or swipe a row, or Share on a link's page: the system share sheet sends the link's public `/l/` page (the original URL on servers without one), with the thumbnail as the preview. Opening an `/l/` link in the app shows that link's page when it's in your inbox. |

If a send fails, Links saves the URL, note and chat on this device. Open **Profile → Drafts**
to retry, or swipe left to delete a draft. Drafts never send automatically.

Links open in their own apps when available, or in the in-app browser otherwise. To let iOS
open links as usual, choose **Default browser** under **Profile → Settings → Open links in**.
In **Profile → Settings → App Icon**, choose the pink-and-yellow **Colorful** icon, or switch
back to the grey-and-green **Default** icon.

An Add Friend invite starts a private one-to-one chat with the inviter. Once a friend joins, you
can add them to an ordinary group or start a new group with them; adding people directly also
creates one-to-one chats. Everyone is a legacy chat: its existing members can still use it, but nobody
can add or invite new members. If you leave a group, the direct chats stay;
leave a direct chat once you no longer share any groups with that person.

Plus: a **Home Screen / Lock Screen widget** (Queue or Sent receipts, small/medium/large and
lock screen sizes) whose ✓ buttons mark things seen without opening the app, an **app icon
badge** with the Queue count, reactions, notes, search and swipe actions. Tapping a row (or a
widget row) opens the link's page: **Open in TikTok** (or Instagram, YouTube…), react, see who
has seen it, and mark it seen when you're back. On a link you sent, tap **Nudge** next to someone
who hasn't seen it, or **Nudge Everyone**; each person can be nudged once per day. Coming back from TikTok lands on that page,
even if iOS closed the app meanwhile. Long-press **Open in TikTok** still goes straight there and
marks it seen in one go.

When you mark the last unseen link from a friend as seen, they get a single catch-up
notification instead of the usual seen alert for that last link. A reaction still gets its own
notification. Catch-up counts across your shared chats,
and only happens again after they send more and you catch up. To turn these alerts off for links
you send, turn off **When someone sees my link** under **Profile → Notify Me**.

Tap **+** after the quick reactions to react with an emoji from your keyboard. Tap your current
reaction again to remove it.

**Profile → Links Wrapped** shows monthly and yearly highlights: your top sender, seen rate,
top platform and most-reacted link, with an opt-in shareable card. It covers only links you can
see in your current chats; dates use your local calendar and reactions/seen marks reflect now.

**Shared with You** shows who shared a Links universal link in Messages on the link's page,
when available. Tap their name to return to the conversation and reply.

The **Throwback** card in Seen resurfaces links from at least a week ago that you and a friend
loved, with a different starting pick each day.

**Chat Info → Taste Match** counts links in that chat that every current member has reacted to
with ❤️, 😂 or 🔥, and opens the three most recently shared matches on their normal link pages.
It needs at least two people, uses only links visible to you, and updates as reactions and chat
membership change. Browsing a match does not mark it seen.

Each link's page also has a comment thread: read and reply below the reactions and receipts,
edit or delete your own comments, or report someone else's. Commenting marks the link seen. The list shows comment counts and
highlights new replies; read positions stay on this device, separate for each account. The
sender's original note stays separate from the conversation. Tap the photo button beside the
comment field to attach a photo, with or without a caption. Only people in the chat can see it.
Type `@` in a comment to pick someone from the chat. Their comment notification says you mentioned them.
In **Sent**, see the latest comment under each link, or choose **With Comments** from the filter
to show only links with replies. Tap the bell in the header to open **Activity** from Sent.

Star a link on its page or in its row's long-press menu. **Favorites** shows your starred links,
newest stars first, and Search can narrow to them. Stars are private and never send notifications.

In **Search**, use **Any Sender** and **Any Time** to narrow links by who shared them and when.
The filters work together, with or without search text, and respect the selected chat and
Favorites search scope.

New people get a short **welcome tour** after their first sign-in (Profile → Show Tour Again).
It walks through putting Links at the front of the share sheet, with a practice share that ticks
itself off, and TipKit tips then point out the gestures once each.

In a chat's info, create and share an **Invite Link** so friends can open the link in Links and
sign in or create an account to join. Joining this way doesn't create one-to-one chats.
If you created a group chat, use **Chat Info → People** to remove a member. Their past links
and comments stay, your 1-on-1 chat is untouched, and any active group invite link is reset.

In **Chat Info**, any group member can set, change, or remove the group's emoji icon. The icon
appears next to the chat name in the chat picker and Chats list. The chat shows who changed the
icon, even before anyone sends a link. One-to-one chats don't have group icons.

In **Profile → People**, tap **Add Invite Pass to Wallet** for a reusable invitation. Each friend
who scans its QR code and opens the invite in Links gets a private chat with you, not Everyone.
Use **Reset Invite QR Code** to stop the old code from working, then add the updated pass to
Wallet. Resetting the code leaves existing chats alone.

## Feature tours

New features appear once per device. Finishing or skipping the welcome tour for the first time
marks the existing ones seen, so new people only get later additions; all of them can be replayed
from **Profile → What's New**. To add one, add a stable case to `FeatureTour` in
`ios/Links/Views/FeatureTour.swift`, supply its page content and optional action, and add an
assertion to `ios/LinksUITests/FeatureTourUITests.swift`. Case order is presentation order;
never rename a shipped case's id. `FeatureTours` in LinksKit keeps seen ids in App Group defaults.
Debug launches can use `LINKS_RESET_FEATURE_TOURS=1` to start fresh and
`LINKS_COMPLETE_ONBOARDING=1` to act as an existing user. `LINKS_RESET_ONBOARDING=1` resets both
tours; `LINKS_UI_TESTS=1` suppresses automatic tours.

## Messages extension

In Messages, open **+ → Links** (under **More** if needed), browse **Queue / Recent**, and tap
a link to insert a draft, **not send it**. The draft uses the public `/l/<token>` share page,
never the original URL. Older cached links without a share page stay greyed out until refreshed
in Links. Select a Links message to see **Open in Links** for its link page; open the main app
to sign in if needed.

**Today's roll-up** inserts one draft card with the links you sent to a chosen Links chat today
(your local day). Select a roll-up to open that chat in Links or open its links that are in your inbox.

On the iOS 27 Simulator, this flow works in the seeded iMessage conversation
**+1 (555) 564-8583**, which `MessagesUITests` uses to check draft insertion without sending.
New conversations stay SMS, with the iMessage app drawer disabled.

## Set up WorkOS (once)

1. Create a WorkOS account and enable **AuthKit** (email + password, passkeys, Apple…). If you turn
   on **Google** (or any other social login), turn on **Sign in with Apple** too: App Store guideline
   4.8 asks for an equivalent login next to a social one. Email + password and passkeys alone don't
   need it.
2. **Redirects**: add `https://YOUR-HOST/auth/callback`. For local development (staging environment)
   also add `http://localhost:8000/auth/callback`.
3. Copy the **Client ID** (and optionally an **API key**; the code exchange also works with PKCE
   alone).
4. Enable public sign-ups in AuthKit. New accounts start with no chats unless they open a personal
   invite link, which starts a private chat with the inviter. Make one in the app
   (**People → Invite a Friend**): the link works once, for 7 days. Invite recipients must open the
   link, even if signing in with the verified email address the invite was sent to. Set
   `APP_STORE_ID` (the app's numeric App Store ID) to show a Smart App Banner on invite pages.
   Servers from before invites had an `ALLOWED_EMAILS` guest list instead: the first start of
   this version keeps everyone already signed up who's still on it (everyone already signed up,
   if it isn't set), and after that it's never read, so take it out of the env file.
5. **Custom domain** (optional, so saved passwords are under your name): in WorkOS → Domains, give
   AuthKit a host of yours, e.g. `auth.YOUR-DOMAIN` (it points at WorkOS, so it can't be the
   server's host). iCloud Keychain and 1Password save the sign-up password under the host in the
   sign-in page's address bar, so it's now yours instead of WorkOS's. The redirect in step 2 stays
   `https://YOUR-HOST/auth/callback`. To tie those passwords to the app, that host has to serve
   `https://auth.YOUR-DOMAIN/.well-known/apple-app-site-association` (200, JSON, no redirect) with
   `{"webcredentials": {"apps": ["TEAMID.com.yourname.links"]}}`, and `LINKS_AUTH_DOMAIN` in
   `ios/Config.xcconfig` names it (the app's entitlements add `webcredentials:` for it). Without the
   file the password is still saved under that host, just not linked to Links. Logins saved under
   the old AuthKit domain aren't offered on the new one, since AutoFill matches by domain.

**Sign in with Apple and email invites.** Someone who picks *Hide My Email* signs in with a relay
address (`…@privaterelay.appleid.com`, and `…@private.icloud.com` for new ones from late 2026), not
the email you invited. They can still open the invite link and redeem it with a verified relay
address. Someone already in who later signs in with Hide My Email is
a different account to WorkOS. To get back to their existing chats, they should sign in the way
they did before.

Deleting an account (`DELETE /api/me` with `WORKOS_API_KEY` set) deletes the WorkOS user too.
WorkOS's docs don't say whether that also revokes the person's Sign in with Apple tokens, and
Links never sees those tokens (WorkOS keeps them). If it doesn't, Apple's
[TN3194](https://developer.apple.com/documentation/technotes/tn3194-handling-account-deletions-and-revoking-tokens-for-sign-in-with-apple)
covers it: once the account data is gone, the person can stop using Sign in with Apple with Links
in their Apple Account settings.

How it fits together: the app opens `/auth/authorize` in `ASWebAuthenticationSession` with a PKCE
challenge; the server forwards to AuthKit; AuthKit redirects back to `/auth/callback`, which hands
the code to the app's `sharedlinks://` URL; the app sends the code and its PKCE verifier to
`/api/auth/token`; the server exchanges them with WorkOS, redeems a valid invite if the app sends its link token, and returns a
long-lived Links session token. The token lives in the keychain under the App Group, so the Share
Extension and widgets use the same session (no refresh-token races between processes).

## Develop locally

Failed link previews retry in the background after roughly 1 minute, 5 minutes, 30 minutes,
2 hours, then every 12 hours, one at a time. Retry history is in memory and resets on server
restart. “Try Loading the Preview Again” bypasses this delay. Reddit previews combine its
public oEmbed title/author with thumbnail metadata fetched as a link-preview bot.
An incomplete thumbnail fetch also retries with this backoff, even after the title arrives;
Reddit title-only results remain eligible because HTML and oEmbed can recover separately.

```bash
curl -fsSL https://bun.sh/install | bash        # once; then add ~/.bun/bin to your PATH
cd server && bun install
WORKOS_CLIENT_ID=client_... bun run dev          # http://localhost:8000
bun test                                         # API tests (offline: WorkOS is stubbed)
```

Then open `ios/Links.xcodeproj`. `ios/Config.xcconfig` holds the shipped app's team
(`DEVELOPMENT_TEAM`) and bundle id (`LINKS_BUNDLE_ID = com.tpcomm.links`; the App Group is
`group.<that>`); a fork that runs on its own devices sets its own team and an id it owns there.
Debug builds talk to `http://localhost:8000`, which the Simulator can reach, and Release builds
(archives for TestFlight) to `https://links.tpcomm.co` (`LINKS_SERVER_URL_Debug` /
`LINKS_SERVER_URL_Release`). Bump `CURRENT_PROJECT_VERSION` there before each TestFlight upload.

TestFlight feedback becomes GitHub issues on its own: every 6 hours
`.github/workflows/testflight-feedback.yml` files each new screenshot comment or crash report as
an issue labelled `testflight` (public, like the repo, but without the tester's name or email),
with its screenshots copied to the `testflight-feedback` branch. It needs the App Store Connect API
key in the repo's Actions secrets (`ASC_ISSUER_ID`, `ASC_KEY_ID`, `ASC_KEY_P8`); run it from the
Actions tab to file feedback right away, or with "dry run" to preview.

**Skip WorkOS in the Simulator:** mint a session and hand it to the app.

```bash
cd server && bun run mint-session you@example.com "Your Name"
```

Put the printed token in a private copy of the Links scheme, not the shared one: the shared
scheme is committed, and CI and `ios/scripts/ui-tests.sh` use it. In Product → Scheme → Manage
Schemes, select Links, click Duplicate, and make sure **Shared** is unchecked on the copy (Xcode
then keeps it in the gitignored `xcuserdata/`). Add `LINKS_DEV_TOKEN` under that copy's Edit
Scheme → Run → Environment Variables, run it once, and the app is signed in (Debug builds only).
Add `LINKS_RESET_ONBOARDING=1` too to see the welcome tour and tips again, as on a first launch.
(The UI tests set `LINKS_UI_TESTS=1`, which skips the tour, the tips and the badge prompt.)

`ios/LinksKit` is a Swift package shared by all three targets; `swift test` in that folder runs
its tests on the Mac.

## Host it on the cheapest VPS

The server is one ~100 MB binary that idles around 20 MB of RAM, plus Caddy. Any 512 MB+ Linux VPS
with a **public IPv4** works. Prices checked on official pages on 2026-11-12:

| Provider | Plan | Price | Notes |
| --- | --- | --- | --- |
| **RackNerd** | 1 GB KVM (specials page) | **$21.99/year** (≈$1.83/mo) | Recommended: US locations, renews at the same price, long-running budget host |
| Servitro | "$1 Server" 1 GB | $12/year | Cheapest with IPv4, but Frankfurt only and a small provider |
| Oracle Cloud | Always Free (Ampere A1 or E2 micro) | $0 | Needs a card; idle free instances can be reclaimed unless you upgrade the account to Pay As You Go (still $0 within limits). Also open 80/443 in the VCN security list, and on Oracle's Ubuntu images remove their iptables REJECT rule (`/etc/iptables/rules.v4`), or Caddy can't get a certificate |
| UpCloud | Starter 1 GB | $3.50/month | Mainstream, hourly billing |

Avoid IPv6-only plans (TikTok's servers have no IPv6, so previews would fail) and VirMach "Lite"
plans (ports 80/443 blocked).

**Deploy:** pick Debian 12/13 or Ubuntu 24.04, point a DNS name at the VPS (any domain works;
a free `sslip.io` name like `203-0-113-7.sslip.io` also does), and make sure `ssh root@<ip>` works
with an SSH key, since the scripts connect about a dozen times. Log in as root, or as a user with
passwordless sudo (the scripts run their remote steps without a terminal). Then, from this repo:

```bash
read -rs 'WORKOS_API_KEY?WorkOS API key (Enter to skip): ' && export WORKOS_API_KEY   # zsh: not saved to shell history
WORKOS_CLIENT_ID=client_... \
  deploy/setup.sh root@203.0.113.7 links.example.com
```

That adds swap on small boxes, installs Caddy and automatic security updates, creates a locked-down
`links` service and a daily database backup (`/var/lib/links/backups`, newest 14 nightly snapshots, plus `photos/` and `report-photos/` copies for every retained snapshot), opens only
SSH/80/443, then builds the right binary for the VPS's CPU on your Mac and deploys it. Finally set
`LINKS_SERVER_URL_Release = https:/$()/links.example.com` in `ios/Config.xcconfig`, and create an
account from the app.

**Updates:** `deploy/deploy.sh root@203.0.113.7` tests, builds, uploads, swaps and health-checks.
It only ships a clean `main` that matches `origin/main`, and compiles the commit in: `curl
https://links.example.com/version` says what's live, and `/opt/links/deploys.log` lists each deploy.
A build that doesn't come up healthy is rolled back automatically; the last good one is kept as
`links-server.prev`. Re-running `setup.sh` only changes the settings you pass. The OS and Caddy patch themselves; Bun's
runtime is inside the binary, so run `bun upgrade && deploy/deploy.sh …` about once a month.

The [Healthz uptime check](https://github.com/TPComm/sharedlinks/actions/workflows/uptime.yml)
probes `https://links.tpcomm.co/healthz` from GitHub Actions every 15 minutes and fails if it
doesn't get HTTP 200 with `ok` after retries. You can run it manually from the Actions tab.

**Server kill switches:** all three features are on by default. Set the corresponding variable to
`0` or `false` (case-insensitive) in `/etc/links/links.env` and restart `links.service`. You can
also pass these variables to `deploy/setup.sh`. Set a value to `1` to turn the feature back on.

| Variable | When off |
| --- | --- |
| `ALLOW_OPEN_SIGNUP` | New users need a valid personal or Wallet invite. Existing members can still sign in. |
| `ALLOW_CHAT_INVITE_LINKS` | Reusable chat invite links can't be created, rotated, or opened, but chat members can still delete existing links. Links that aren't deleted work again when re-enabled. Personal and Wallet invites are unaffected. |
| `ALLOW_COMMENT_PHOTOS` | New photo comments are refused. Text comments and existing photos still work. |

**API rate limits:** `RATE_LIMIT_MULTIPLIER` scales the limits below (default `1`;
`0` disables them). Set it in `/etc/links/links.env` and restart `links.service`, or pass it to
`deploy/setup.sh`. Scaled limits round down, with a minimum of one request when enabled.

| Action | Window | Per account | Per IP |
| --- | --- | --- | --- |
| Send links | 10 minutes | 60 | 120 |
| Post comments | 10 minutes | 120 | 240 |
| Upload profile or comment photos | 10 minutes | 30 | 60 |
| File reports | 1 hour | 20 | 40 |
| Create or accept invites, create or rotate chat invite links, send friend requests, reset Wallet invites | 10 minutes | 30 | 60 |
| Sign-in token exchange | 10 minutes | — | 30 |

Photo comments count toward both comment and photo limits. Requests over a limit receive HTTP
`429` with `Retry-After` in seconds. Read, sync and Swipe Through requests aren't limited.

Daily Catch-Up is off by default. `GET /api/me` includes `notifications.catchup`: `null` or
`{"time":"08:00","timeZone":"Australia/Sydney"}`. PATCH the same shape inside `notifications`
to enable/change it, or `catchup: null` to disable; omitted fields stay unchanged. Times are 24-hour
HH:MM with an IANA time zone. Catch-up replaces individual new-link alerts, not comments or activity
alerts. Once daily at or after that local time, it summarises unwatched links outside muted chats;
an empty Queue stays silent. Enabling after today's time starts tomorrow, unless you choose a later
time that is still ahead today. Skipped dates are recorded separately from delivery claims in the
same bookkeeping field, so rescheduling cannot repeat a summary already attempted today, even after
turning catch-up off and on. Delivery dates are stored
before sending, so restarts cannot duplicate a day's summary (failed delivery is not retried that day).
`CATCHUP_INTERVAL_MS` controls the server check interval (default 60000; 0 disables checks); checks
only run when APNs is configured. The deployment default needs no additional VPS setting.

**Push notifications** (new links, when someone watches or reacts to a link you sent, and the app badge while Links is closed). Without
them the app still works, polling while it's open. To turn them on:

1. In [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list),
   open the app's identifier (`LINKS_BUNDLE_ID`) and tick **Push Notifications** and **Communication
   Notifications** (new-link pushes show the sender's photo). The notification service extension,
   `LINKS_BUNDLE_ID.notifications`, which adds that photo and the link's thumbnail, needs its own
   identifier with the App Group, like `.share` and `.widgets`.
2. Under [Keys](https://developer.apple.com/account/resources/authkeys/list), add a key with
   **Apple Push Notifications service (APNs)**, for **Sandbox & Production** so one key covers Xcode
   builds and TestFlight/App Store builds. Download the `.p8` (only possible once) and note its Key ID.
3. Pass them to `setup.sh`, which installs the key as `/etc/links/apns.p8` (`640 root:links`) and
   restarts the server:

```bash
APNS_TEAM_ID=9F2D9SPG9Z APNS_TOPIC=com.tpcomm.links \
APNS_KEY_ID=ABC123DEFG APNS_KEY_FILE=~/Downloads/AuthKey_ABC123DEFG.p8 \
  deploy/setup.sh root@203.0.113.7 links.example.com
```

Instead of `APNS_KEY_FILE`, `APNS_KEY_P8` can hold the `.p8`'s contents (for example from a secret
store). `APNS_TOPIC` is the app's bundle ID (`LINKS_BUNDLE_ID`). Without a key the server logs one warning
at startup and sends nothing.

**Apple Wallet invite passes:** Register a Pass Type ID in the Apple Developer account and issue
a Pass Type ID certificate for it. Supply the signer certificate and private key as either a
base64-encoded PKCS#12 bundle or two PEM files. In both cases install the Apple WWDR intermediate
that issued the signer certificate as a PEM file readable by the `links` service. Store any PEM
private key under `/etc/links`, owned by `root:links` with mode `640`. Put the settings in
`/etc/links/links.env` (or inject secrets through the service environment). Pass signing uses
`openssl` on the server; the offline pass tests also use `unzip`.

| Setting | Value |
| --- | --- |
| `WALLET_PASS_TYPE_ID` | Pass Type ID (for Links production: `pass.com.tpcomm.links.invite`) |
| `WALLET_TEAM_ID` | Apple Developer team ID (for Links production: `9F2D9SPG9Z`); falls back to `APNS_TEAM_ID` if unset |
| `WALLET_PASS_CERT_P12` | Base64 PKCS#12 bundle containing the Pass Type ID certificate and private key; takes precedence over the PEM files |
| `WALLET_PASS_CERT_PASSWORD` | Password for the PKCS#12 bundle; empty by default |
| `WALLET_PASS_CERT_FILE` | Path to the PEM Pass Type ID certificate when not using PKCS#12 |
| `WALLET_PASS_KEY_FILE` | Path to the matching PEM private key when not using PKCS#12 |
| `WALLET_PASS_KEY_PASSPHRASE` | Optional passphrase for an encrypted private key; empty by default |
| `WALLET_WWDR_CERT_FILE` | Path to the PEM Apple WWDR intermediate certificate for the signer |

**Backups off the box:** `rsync -a root@203.0.113.7:/var/lib/links/backups/ ./backups/`

**Restoring:** alongside the `.db`, copy `backups/photos/*` into `DATA_DIR/photos` and `backups/report-photos/*` into `DATA_DIR/report-photos`.

**Labelled backups:** a copy named `links-YYYY-MM-DD-<label>.db` in the backups folder (say one made
before a deploy) is removed by the nightly backup once its date is 14 days old, except the newest such
copy, which stays so a rollback always has one.

**Logs and metrics in Grafana Cloud** (its free tier covers them). `deploy/monitoring.sh` installs
[Fluent Bit](https://fluentbit.io) (~25 MB of RAM, capped at 80 MB) to ship the journal of `links`,
`links-backup` and Caddy to Loki and host CPU, memory, disk, network and unit metrics to Prometheus
once a minute, labelled `job="links"`. Get the URLs and numeric users from the stack's Loki and
Prometheus **Details** pages on grafana.com, and an access policy token with `logs:write` and
`metrics:write`; the token goes to a root-only `/etc/fluent-bit/links.env`, never a command line:

```bash
read -rs 'GRAFANA_CLOUD_TOKEN?Grafana Cloud token: ' && export GRAFANA_CLOUD_TOKEN   # zsh
LOKI_URL=https://logs-prod-000.grafana.net LOKI_USER=123456 \
PROM_URL=https://prometheus-prod-00-prod-us-east-0.grafana.net/api/prom/push PROM_USER=654321 \
  deploy/monitoring.sh root@203.0.113.7
```

It checks both pushes before it finishes and is safe to re-run, for example with a new token. In
Grafana's Explore: `{job="links"}` for logs, `node_memory_MemAvailable_bytes{job="links"}` for metrics.

**Grafana dashboard:** `deploy/grafana/links-dashboard.json` reads what `deploy/monitoring.sh` ships:
host health, API traffic parsed from the request log, the daily backup, unit state and the logs, per
host. Import it in Grafana (Dashboards → New → Import); it finds the stack's Prometheus and Loki
data sources itself. The live copy is "Links" in the Links folder of the Grafana Cloud stack; after
editing it there, export it (Share → Export, without "Export for sharing externally") over this file.

**Grafana alerts:** `deploy/grafana/links-alerts.json` defines the "links-prod" rule group in the
Links folder: **Links site down** (`links` or `caddy` unit not active for 3m, or the host stops
sending metrics), **Links 5xx spike** (5 or more 5xx request lines in 5m), **Links user report**
(at least one user report in 5m; review with `links-server reports`), **Links disk filling
up** (under 15% free on `/` for 10m), **Links backup stalled** (no `backed up to` line from
`links-backup` in 26h, so the daily backup stopped running or kept failing), **Links push
notifications failing** (3 or more push failure log lines in 15m for 5m, so a one-off 429 rate
limit doesn't page; successful sends aren't logged) and **Links Loki heartbeat missing** (no
Fluent Bit heartbeat in Loki for 5m, persisting for another 3m). They match
`instance`/`host` `links.tpcomm.co` only, so test servers never fire them, and send to the
"Links → Sherlog (Devin webhook)" contact point. After changing them in Grafana, export the group
(Alert rules → links-prod → Export, JSON) over this file.

Before enabling the Loki heartbeat rule, rerun `deploy/monitoring.sh` and verify
`{job="links",host="links.tpcomm.co",systemd_unit="links-loki-heartbeat"}` receives a line each
minute. The heartbeat checks Fluent Bit's Loki output, not the journal input or application traffic.

**Reports and moderation** (App Store guideline 1.2). Whoever runs the server reads the reports:

- People report a link, comment or person from its long-press menu or its page. A reported link or comment is hidden
  for the reporter at once, and everyone else still sees it. Each report logs a line
  (`journalctl -u links | grep report`).
- `links-server reports` (as the `links` user: `sudo -u links env DATA_DIR=/var/lib/links /opt/links/links-server reports`)
  lists open reports, each with a copy of what was reported then. `links-server reports resolve <id>`
  marks one handled; `--remove` also deletes the comment, or the link and its thumbnail, for everyone. To remove a
  person's account, run `links-server delete-user <email>`. This deletes the account and its data;
  it doesn't prevent that person from signing up again.
- Blocking is one-way and only for the blocker: they stop seeing the blocked person's links,
  comments, watched marks and reactions (including comment counts and last-comment previews). Notes can only be changed by the link's sender.
- Notes, comments and display names with a word on the list in `server/src/moderation.ts` are refused. Add
  your own, one per line, to `/var/lib/links/blocked-words.txt` and restart (`systemctl restart links`).
- The support address, `support@tpcomm.co`, is shown on `https://YOUR-HOST/support`: use that page as
  the App Store listing's Support URL. The app shows the same address (`LINKS_SUPPORT_URL` in
  `ios/Config.xcconfig`) in the profile and on the sign-in screen. A different server can set
  its own with `SUPPORT_EMAIL` (pass it to `setup.sh`), along with `LINKS_SUPPORT_URL`.
- The privacy policy (App Store guideline 5.1.1) is on `https://YOUR-HOST/privacy`: use that page as
  the listing's Privacy Policy URL. The app opens it from the profile and the sign-in screen.
  It gives `SUPPORT_EMAIL` for privacy requests. Keep it in step with
  `ios/Links/PrivacyInfo.xcprivacy` and the listing's privacy answers.
- Trademarks (App Store guideline 5.2): the sign-in screen and the tour say TikTok and Instagram
  are their owners' trademarks and that Links isn't affiliated with them, and **About Links** in
  the profile lists every platform the app names (`Platform.trademarkOwner` in
  `ios/LinksKit`). Add an owner there when you add a platform.

**Universal links** (needs a paid Apple Developer membership; free teams can't sign the
Associated Domains entitlement). With them, `https://YOUR-HOST/l/…`, `/invite/…` and `/g/…` links
open the app instead of Safari. When it isn't installed, link pages show the title, thumbnail and
a button to watch the original; group links show "Open this in the Links app". The server serves `/.well-known/apple-app-site-association` once you pass
`APPLE_APP_IDS=TEAMID.com.yourname.links` (comma-separated, case kept; the team ID is on
developer.apple.com → Membership) to `setup.sh`; `APP_STORE_ID=<number>` adds a Smart App Banner to
those pages once the app is on the App Store. In `ios/Config.xcconfig` set `LINKS_ASSOCIATED_DOMAIN`
to the bare host name (no `https://`, no port). Debug builds add `?mode=developer`, so the phone
reads the file straight from your server instead of Apple's CDN: on the phone turn on Settings →
Developer → Associated Domains Development, and use Settings → Developer → Universal Links →
Diagnostics to check a URL. Release builds go through Apple's CDN, which can take a day to pick up
a change. Test on a real device. It can't be `localhost:8000`: the file must come over HTTPS with a
valid certificate and no redirect, and the domain can't have a port. A link tapped on a page of the
same host stays in Safari (Apple's rule); links from Messages, Mail or Notes open the app.

### Moving over from the old Python web app

SQLite keeps recent writes in a `-wal` file next to the database, so copy a consolidated snapshot
rather than the raw file, and stop the new service while you swap it in:

```bash
# On the old machine, with the old server stopped:
sqlite3 data/links.db ".backup links-export.db"
scp links-export.db root@203.0.113.7:/tmp/
rsync -a data/thumbs/ root@203.0.113.7:/tmp/thumbs/

# On the VPS:
systemctl stop links
rm -f /var/lib/links/links.db /var/lib/links/links.db-wal /var/lib/links/links.db-shm
mv /tmp/links-export.db /var/lib/links/links.db && cp -a /tmp/thumbs/. /var/lib/links/thumbs/
chown -R links:links /var/lib/links && systemctl start links
```

On start the server upgrades the database in place. People from before sign-in become "legacy"
entries. Anyone can type a name, so the admin decides who is who: `links-server claim` lists them,
and `links-server claim you@x.com Sam` lets that account (a member of the default chat) claim Sam.
The app then asks "Were you one of these?" (or offers Claim Earlier Links… in the profile)
and moves that person's links, comments, watched marks and reactions to the account. `claimable` lists only
the legacy people approved for your account.

## Admin update notifications

Set `ADMIN_EMAILS` to a comma-separated list of verified WorkOS email addresses (case-insensitive).
With no addresses configured, `/admin` and its subpaths return 403. On the VPS, set it in
`/etc/links/links.env` and restart `links.service`, or pass it to `deploy/setup.sh`.
The browser uses the same WorkOS redirect as the iOS app; no additional redirect URI is needed.

Open `/admin`, sign in, and enter a title and message. To notify older builds, enter an exclusive
build cutoff. Devices whose session hasn't reported an `X-Links-Build` yet are included. Review
the number of matching active devices and confirm before sending. Results count APNs acceptances
and failures, not deliveries; sending requires APNs credentials on the server.

## API

API endpoints except sign-in need `Authorization: Bearer <session token>`; pages marked public do not.

The iOS app sends its integer build number (`CFBundleVersion`) as `X-Links-Build`. Set the
server's `MIN_BUILD` environment variable (also accepted by `deploy/setup.sh`) to require a
minimum build. Leave it unset or set it to `0` to disable the check. Enable it only after the
required build is available from the App Store.

When enabled, `/api/*` requests with a missing, invalid or older build get HTTP 426 before sign-in
is checked: `{ "error": "Update Links to continue.", "code": "update_required",
"minBuild": 25, "storeUrl": "https://apps.apple.com/app/id123456789" }`. The actual build number
and App Store URL depend on `MIN_BUILD` and `APP_STORE_ID`; `storeUrl` is null without an ID.
Non-API pages are unaffected, and authenticated clients can always revoke a session with
`POST /api/auth/logout`.

| Method | Path | Body / notes |
| --- | --- | --- |
| GET | `/api/wrapped` | `?start=<unix seconds>&end=<unix seconds>[&group_id=<id>]` → `{start, end, received, sent, watched, top_sender, top_platform, most_reacted}`; integer half-open range shorter than 367 days to allow local leap years with offset changes, current visible chats only; top fields null without qualifying shares, `most_reacted` contains link fields with `sender_name` and a numeric `reactions` count; 400 for invalid dates, 404 for a chat you aren't in |
| GET | `/` | public browser landing page; opens the iPhone app, explains invites, and links to support and privacy; `APP_STORE_ID` adds an App Store link and Smart App Banner |
| GET | `/app-preview.png` | public iPhone app screenshot with fictional sample data, embedded in the server binary for the landing page |
| GET | `/share-sheet.webp`, `/queue-widget.webp`, `/link-reactions.webp` | public cropped iPhone screenshots with fictional sample data, embedded in the server binary for the landing page |
| GET | `/auth/authorize` | `?code_challenge=&state=[&screen_hint=sign-up]` → redirects to AuthKit |
| GET | `/auth/callback` | AuthKit's redirect; completes browser admin sign-in or bounces to `sharedlinks://auth/callback?code=…` |
| GET | `/admin`, `/admin/login` | Update notification panel and WorkOS sign-in; enabled only with `ADMIN_EMAILS` |
| POST | `/admin/logout` | Ends the browser's admin session |
| GET | `/admin/api/push/preview` | Admin only; optional `?olderThanBuild=<positive integer>` → `{devices, users, pushEnabled, olderThanBuild}` |
| POST | `/admin/api/push` | Admin only; JSON `{title, body, olderThanBuild?}` → `{matched, users, sent, failed, pushEnabled}` |
| POST | `/api/auth/token` | `{code, code_verifier, invite?}` → `{token, user, claimable, group_id}`; new accounts start without chats unless they redeem a personal, Wallet or reusable chat invite via its link token. `group_id` is the chat they joined (null if none, including a full chat). With open sign-up disabled, new users without a valid personal or Wallet invite get 403 |
| POST | `/api/auth/logout` | ends this session (and removes its device tokens) |
| POST | `/api/devices` | `{token, env}`: this session's APNs device token (hex), `env` is `sandbox` or `production` → `{ok, push}` (`push`: whether the server sends any). Registering a token again moves it to this session |
| DELETE | `/api/devices/:token` | forget one of your device tokens |
| GET/PATCH/DELETE | `/api/me` | `{user, claimable, notifications}`; PATCH `{name}` and/or `{notifications: {watched?, reactions?, catchup?}}` (catchup is null by default or {time: "HH:MM", timeZone: "IANA"}; watched/reactions are booleans, both on to start: whether I get a push when someone sees or reacts to a link I sent; `watched` also controls catch-up alerts; a seen mark and a reaction from one person within a minute go out as one, except catch-up alerts go out separately); DELETE deletes the account, its sessions, seen marks and reactions, and the links it sent (with their notes and thumbnails, for everyone). Also the WorkOS user, given `WORKOS_API_KEY` |
| PUT/DELETE | `/api/me/photo` | PUT's body is my profile photo itself, a JPEG or PNG up to 2 MB and 4096px a side (the app sends a 512px JPEG); it replaces the WorkOS picture as my `avatar` everywhere, at a new `/photos/:token` address each time. DELETE goes back to initials. Both return what `GET /api/me` does |
| GET | `/photos/:token` | A profile photo, no sign-in needed (`AsyncImage` sends none): the address is random and stops working once its photo is replaced or removed, or its account deleted |
| POST | `/api/me/claim` | `{id}` of a legacy person in my `claimable` (one `links-server claim` approved for my account) |
| GET | `/api/state` | `{me, users, groups, links, blocked, group_events}`: `users` is only people I share a chat with, plus anyone named on a link or notice in my chats and people I blocked; the chats I'm in (`{id, name, icon, created_by, created_at, default, direct, members, muted, muted_until}`; `icon` is an emoji or null, `direct` marks a private 1:1 chat; my effective mute and its Unix-seconds deadline, null when unmuted or indefinite) and their links (each with its `group_id`), without links I reported or that people I blocked sent, and without blocked people's watched marks and reactions. `group_events` lists icon changes newest first (`{id, group_id, actor, kind: "icon", value, created_at}`, where `actor` is a user id, `value` is the new emoji or null, and `created_at` is Unix seconds), excluding blocked actors. Use `?group_id=` to scope the links and events to one chat |
| GET | `/api/activity` | `{items, has_more, next}`: others' comments on visible links and reactions/seen marks on links I sent; excludes blocked people and reported comments. Items are `{kind, link_id, person, at}` (`kind` is `comment`, `reaction` or `seen`) with `comment_id, snippet` for comments (first 120 characters), or `emoji` for reactions. Newest first, ties by kind then descending ID then person. Pass the opaque `next` as `?cursor=` for exact pagination including timestamp ties (`next` is null on the final page); `?before=` optionally filters to strictly older Unix seconds, `&limit=` is 1–100 (default 50). Legacy reactions without timestamps are omitted. |
| POST | `/api/links` | `{url, note?, group_id?}`; `url` may be any text containing a link; without `group_id` (apps from before chats) it goes to the default chat, or my only chat if I left that → `{link, duplicate}` (a duplicate only within the same chat) |
| POST | `/api/groups` | `{name?, members?, icon?}` (user ids; I'm added) → 201 `{group}`. An empty name means the app names it after its members; up to 50 people. Setting an initial icon (one emoji) adds a change notice |
| PATCH | `/api/groups/:id` | `{name?, icon?, muted?, muted_until?}` (at least one) → `{group}`. Any group member can set the icon to one emoji or clear it with null or an empty string; only actual changes add a notice. Direct chats can't have an icon. `muted: true` mutes indefinitely with an omitted/null deadline, or until `muted_until` (finite future Unix seconds); `muted: false` clears the deadline. A deadline alone updates the existing mute's deadline. Muting affects only me and suppresses new-link, comment and watched/reaction alerts, not Queue counts or badges |
| POST | `/api/groups/:id/members` | `{members}`: any group member adds people who are in Links → `{group}`. The legacy Everyone chat and direct chats cannot accept more members. Direct chats cannot be renamed. |
| DELETE | `/api/groups/:id/members/:userId` | The group creator removes another member → `{group}`. Past links and comments, and existing 1-on-1 chats, stay. An existing group invite link is reset, or revoked without a replacement if chat invite links are disabled. Not available for direct chats or Everyone |
| GET | `/api/groups/:id/link` | Any chat member fetches `{link: {url, created_at, created_by} \| null}`; returns `{link: null}` when chat invite links are disabled. Default and direct chats refused (400), non-members get 404 |
| POST | `/api/groups/:id/link` | Create a reusable chat invite link or return the existing one → 201 `{link}`. Only `{reset: true}` replaces it, stopping the old URL immediately. Only people already on Links can join; default chat refused. 403 when chat invite links are disabled |
| DELETE | `/api/groups/:id/link` | Turn off the chat invite link → `{link: null}` |
| DELETE | `/api/groups/:id` | Leave the chat; the links I sent stay in it. The last one out deletes it and its links (never the default chat). Leave shared group chats before leaving the direct chat with a group mate |
| POST | `/api/links/:id/seen` | `{seen: true/false}` → `{link}`. On a new seen mark that clears the sender's unseen links across shared chats, the seen alert becomes a catch-up alert. Nothing repeats until the sender shares more and the reader clears those links too. Respects blocks, the final link's chat mute, and the sender's `watched` push preference. |
| POST | `/api/links/:id/nudge` | Sender only: `{people?: [userId, …]}`; omitted or empty means all eligible unwatched chat members. Excludes unclaimed legacy people and people the sender blocked. Records nudges at most once per person per link per 24 hours → `{nudged: [userId, …], link}`. A recipient's block of the sender or report of the link stops delivery without changing the response or cooldown; muted chats and missing devices also prevent delivery. 429 if only the cooldown prevents a nudge, otherwise 400 when nobody is eligible. Only the sender's link JSON includes `nudged: {personId: UnixSeconds, …}` (all recorded times) |
| PUT / DELETE | `/api/links/:id/favorite` | Star / unstar a visible link, both idempotent → `{link}`. In link responses (including `/api/state`), `favorited_at` is present only for links the caller starred, in Unix seconds. |
| POST / PUT | `/api/links/:id/react` | `{emoji}`: one standard Unicode emoji sequence (up to 64 UTF-8 bytes); `null` removes. Invalid values return 400 without changing the reaction. Use `PUT` for custom emoji so older servers reject the request instead of clearing the reaction |
| POST | `/api/links/:id/refresh` | `{}` → `{link}`; fetch the preview again immediately, unless already pending |
| PATCH / DELETE | `/api/links/:id` | `{note}` (sender only) / –; 403 if the sender blocked you |
| GET/POST | `/api/links/:id/comments` | Chat members only. GET → `{comments}` oldest first (ties by id). POST JSON `{body, mentions?}` for nonempty text, or multipart form data with one `photo` (JPEG or PNG, up to 2 MB and 4096px per side), optional text `body` and optional `mentions` (a JSON array of user IDs or repeated fields). Photo uploads return 403 when disabled. Text is trimmed and clipped to 1000 Unicode characters. POST → 201 `{comment}` and marks the link seen for the commenter. Comments are `{id, link_id, person, body, created_at, edited_at}` plus `has_photo: true` when attached and `mentions` (user IDs) when nonempty; blocked authors and reported comments are hidden for the reader |
| PATCH/DELETE | `/api/comments/:id` | Author only, while still in the chat. PATCH `{body, mentions?}` → `{comment}` (sets `edited_at` and replaces mentions; caption may be empty if there is a photo). DELETE → `{ok:true}`. Deleting a comment, link or account cascades its comment photos and mentions |
| GET | `/api/comments/:id/photo` | Returns the attached image bytes. Requires a signed-in current member who can see the comment; not publicly shareable or cacheable |
| POST | `/api/reports` | `{link_id \| comment_id \| user_id, reason, details?}`; reason is `spam`, `offensive`, `harassment` or `other` → 201 |
| POST | `/api/blocks` | `{user_id}` → `{blocked}` |
| DELETE | `/api/blocks/:user_id` | unblock (URL-encode the id) → `{blocked}` |
| GET/POST | `/api/invites` | GET → `{invites}` (mine, still pending); POST `{email?}` → 201 `{invite: {id, email, group_id, created_at, expires_at, url}}`. Using the invite opens a direct chat with me, never a group. Older clients' `group_id` is ignored and returned as null |
| POST | `/api/invites/accept` | `{token}` → `{group}`: an existing member joins a reusable chat link without using it up (repeat accepts return the same group; reset/disabled links return 404), or opens or starts a direct chat with the inviter; `group` is null for their own or an admin's invite. An open invite stays pending if the pair already had a chat; a verified recipient uses up an email-bound invite. Invites addressed to verified people already paired with the sender are omitted from the sender's pending list but their links remain usable. Without recorded email verification they can return to an existing direct chat without claiming an email-bound invite, but can't use it to start a new one; 404 for inactive links, 403 for a mismatched or unverified email |
| GET | `/api/invites/kind/:token` | Public; `{open: true}` for an active reusable chat invite link, `{open: false}` otherwise. No chat or account details |
| DELETE | `/api/invites/:id` | cancels a pending invite → `{invites}` |
| GET/POST | `/api/friend-requests` | GET → `{incoming, outgoing}` (`incoming`: `{id, from, created_at}` for requests to my verified email, excluding blocked people and existing direct chats; `outgoing`: `{id, email, created_at}`). POST `{email}` → 201 `{request: {id, email, created_at}}`; always returns the same pending payload without revealing whether an account exists, is verified, or has blocked the requester |
| POST | `/api/friend-requests/:id/accept` | accepts an incoming friend request, starting a 1-on-1 direct chat → `{group, incoming, outgoing}` |
| POST | `/api/friend-requests/:id/decline` | declines an incoming friend request without revealing the decline to the requester → `{incoming, outgoing}` |
| DELETE | `/api/friend-requests/:id` | cancels an outgoing friend request → `{incoming, outgoing}` |
| DELETE | `/api/friends/:user_id` | removes a friend by ending the 1-on-1 direct chat for both sides without blocking or removing anyone from shared groups → `{ok: true, group_id}` |
| GET | `/api/wallet/invite-pass` | Downloads a signed `.pkpass` with my reusable invite QR code (`application/vnd.apple.pkpass`); 503 when Wallet signing is not configured |
| POST | `/api/wallet/invite-pass/reset` | Replaces my Wallet invite token → `{ok: true}`. The old QR code stops working immediately; fetch a new pass to use the new code |
| GET | `/invite/:token` | public page for an invite link: who sent it, Open in Links, the Smart App Banner. Loading it never uses the invite up. 404 for disabled chat invite links |
| GET | `/.well-known/apple-app-site-association` | public; which paths open the app (only with `APPLE_APP_IDS`) |
| GET | `/l/:token` | public link page (optional trailing slash) with only the title, thumbnail and original URL; rich previews and a universal link into the app. Unknown or deleted tokens return 404 |
| GET | `/l/:token/image` | public cached thumbnail, accessible only with the link's unguessable token; 404 without a thumbnail or after deletion |
| GET | `/g/:id` | public "Open this in the Links app" page; universal link into the app |
| GET | `/changelog` | public changelog of recent Links features and improvements; entries live in `server/src/changelog.ts` |
| GET | `/privacy` | public privacy policy page, with the same address, for the App Store Privacy Policy URL |
| GET | `/support` | public page with the support address (`SUPPORT_EMAIL`, default `support@tpcomm.co`), for the App Store Support URL |
| GET | `/thumbs/:id` | the cached thumbnail |
| GET | `/version` | public: `{commit}`, the git commit the server was built from (`dev` unless built by `deploy/deploy.sh`) |

Each link includes `token` (its unguessable share token) and `share_url` (the absolute public `/l/:token` URL).
`POST /api/invites/accept` also accepts reusable chat invite links: existing Links members join the
chat (or return to it if already joined), subject to its member cap, without using the link up or
creating one-to-one chats. Reset or disabled links return the same 404 as an expired personal
invite. With open sign-up enabled, users who sign up with a reusable chat link join the same way.
`POST /api/invites/accept` also accepts Wallet invite links: they start or open a private chat
with the inviter and remain reusable until reset or the inviter's account is deleted.
Adding a `share_url` from this server adds the original URL, with duplicate detection within the destination chat.
Anyone with that URL can view its title and thumbnail and open the original URL, without seeing the inbox.
Each link also includes `comment_count` and `last_comment: {person, snippet, at} | null`, scoped to
what the reader may see. The snippet is at most 120 Unicode characters; `at` is the comment's
creation time in Unix seconds, not its edit time. Comments stay separate from the sender's note.
New comments alert every current chat member except the author, on devices with live app sessions.
Members who muted the chat, reported the link, or blocked its sender or the commenter get no alert.
The server combines optional mention IDs with unambiguous `@Name` matches in the body,
keeping only current chat members other than the author. Alerts identify the commenter and
include a shortened comment preview; mentioned members see “mentioned you” and everyone else
sees “commented.” Tapping opens the link.
Edits, deletions and reports stay silent. Posting a comment marks the link seen for its author, so a
first comment on someone else's unseen link leaves the author's Queue and lowers their badge. Other
members' counts and badges don't change; the app tracks read threads locally.

Admin: `links-server invite [email]` issues a personal invite without an inviter or chat.
`links-server mint-session <email> [name]` is the trusted local development shortcut and puts newly
minted accounts in Everyone. Other commands: `links-server delete-user <email>` (what the app's Delete Account does),
`links-server claim [<email> <legacy name>]` (list legacy people, or let that account claim one),
`links-server reports`, `links-server reports resolve <id> [--remove]`, `links-server backup [dir]` and
`links-server version` (the commit it was built from).

The app icon is `assets/icon/SharedLinks.icon`, a layered Icon Composer document the Xcode project uses
directly; open it in Icon Composer to edit. `assets/icon/README.md` has previews and the alternate design.
