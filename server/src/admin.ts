import { randomBytes } from "node:crypto";

const compose = `
  <form id="notice">
    <fieldset>
      <label for="title">Title</label>
      <input id="title" required placeholder="Update available">
      <label for="body">Message</label>
      <textarea id="body" required rows="4"></textarea>
      <label for="build">Target builds older than (optional)</label>
      <input id="build" type="number" min="1" step="1" inputmode="numeric" aria-describedby="target-help">
      <small id="target-help">Leave blank for all active devices. Devices with an unknown build are always included.</small>
      <p id="preview" role="status">Checking matching devices…</p>
      <button id="send" disabled>Send push</button>
    </fieldset>
    <p id="result" role="status"></p>
  </form>
  <form method="post" action="/admin/logout"><button class="secondary">Sign out</button></form>`;

const script = `
const form = document.querySelector("#notice");
const fieldset = form.querySelector("fieldset");
const title = document.querySelector("#title");
const body = document.querySelector("#body");
const build = document.querySelector("#build");
const preview = document.querySelector("#preview");
const result = document.querySelector("#result");
const send = document.querySelector("#send");
let audience, timer, revision = 0;

async function request(path, options) {
  const response = await fetch(path, options);
  const data = await response.json();
  if (!response.ok) throw new Error(data.error || "Request failed.");
  return data;
}

const count = (n, item) => n + " " + item + (n === 1 ? "" : "s");

function refresh(delay = 0) {
  clearTimeout(timer);
  const current = ++revision;
  audience = null;
  send.disabled = true;
  if (!build.validity.valid || (build.value && !Number.isSafeInteger(build.valueAsNumber))) {
    preview.textContent = "Enter a positive whole build number.";
    return;
  }
  preview.textContent = "Checking matching devices…";
  const query = build.value ? "?olderThanBuild=" + build.valueAsNumber : "";
  timer = setTimeout(async () => {
    try {
      const data = await request("/admin/api/push/preview" + query);
      if (current !== revision) return;
      audience = data;
      preview.textContent = count(data.devices, "device") + " across " + count(data.users, "user") + " match."
        + (data.pushEnabled ? "" : " Push sending is disabled (APNs is not configured).");
      send.disabled = !data.pushEnabled || !data.devices;
    } catch (error) {
      if (current === revision) preview.textContent = "Could not check matching devices: " + error.message;
    }
  }, delay);
}

build.addEventListener("input", () => refresh(250));
form.addEventListener("submit", async (event) => {
  event.preventDefault();
  if (!audience?.pushEnabled || !audience.devices || fieldset.disabled) return;
  const notification = { title: title.value.trim(), body: body.value.trim(), olderThanBuild: audience.olderThanBuild };
  if (!notification.title || !notification.body) {
    result.textContent = "Enter a title and message.";
    return;
  }
  if (!confirm("Send this push to " + count(audience.devices, "device") + "?")) return;
  fieldset.disabled = true;
  result.textContent = "Sending…";
  try {
    const data = await request("/admin/api/push", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(notification)
    });
    result.textContent = data.pushEnabled
      ? "Sent to " + count(data.sent, "device") + ". Failed: " + data.failed + "."
      : "Push sending is disabled (APNs is not configured).";
  } catch (error) {
    result.textContent = "Could not confirm the send: " + error.message;
  } finally {
    fieldset.disabled = false;
    refresh();
  }
});
refresh();
`;

export function adminPage(signedIn: boolean): Response {
  const nonce = randomBytes(16).toString("base64");
  return new Response(`<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Links Admin</title>
<style nonce="${nonce}">
  :root { color-scheme: light dark; font: 16px/1.5 system-ui, sans-serif; }
  body { max-width: 34rem; margin: 3rem auto; padding: 0 1rem; }
  h1 { margin-bottom: 1.5rem; }
  fieldset { border: 0; margin: 0; padding: 0; min-inline-size: 0; }
  label { display: block; font-weight: 600; margin-top: 1rem; }
  input, textarea { box-sizing: border-box; width: 100%; padding: .5rem; font: inherit; }
  textarea { resize: vertical; }
  small { display: block; margin-top: .25rem; }
  button, .button { font: inherit; font-weight: 600; padding: .5rem .85rem; border-radius: .5rem;
    background: #246044; color: #fff; border: 1px solid transparent; text-decoration: none; cursor: pointer; }
  button:disabled { opacity: .5; cursor: default; }
  .secondary { color: inherit; background: transparent; border-color: currentColor; }
</style>
</head>
<body><main>
  <h1>Links Admin</h1>
  ${signedIn ? `<h2>Send an update push</h2>${compose}<script nonce="${nonce}">${script}</script>`
    : '<p>Sign in with an approved WorkOS account to send update notifications.</p><p><a class="button" href="/admin/login">Sign in</a></p>'}
</main></body></html>`, {
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "no-store",
      "Content-Security-Policy": `default-src 'none'; script-src 'nonce-${nonce}'; style-src 'nonce-${nonce}'; connect-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'`,
    },
  });
}
