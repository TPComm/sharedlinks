const TEN_MINUTES = 10 * 60_000;
const HOUR = 60 * 60_000;
const SWEEP_INTERVAL = 60_000;
const MAX_TIMESTAMPS = 250_000;

const limits = {
  links: { windowMs: TEN_MINUTES, account: 60, ip: 120 },
  comments: { windowMs: TEN_MINUTES, account: 120, ip: 240 },
  photos: { windowMs: TEN_MINUTES, account: 30, ip: 60 },
  reports: { windowMs: HOUR, account: 20, ip: 40 },
  invites: { windowMs: TEN_MINUTES, account: 30, ip: 60 },
  signIn: { windowMs: TEN_MINUTES, account: 0, ip: 30 },
};

export type RateLimitPolicy = keyof typeof limits;
type Window = { windowMs: number; times: number[] };

export function createRateLimiter(multiplier: number, now: () => number = () => performance.now()) {
  const windows = new Map<string, Window>();
  let timestamps = 0;
  let nextSweep = 0;

  function prune(window: Window, at: number) {
    let expired = 0;
    while (expired < window.times.length && window.times[expired]! <= at - window.windowMs) expired++;
    if (expired) {
      window.times.splice(0, expired);
      timestamps -= expired;
    }
  }

  return (policies: readonly RateLimitPolicy[], ip: string, account: string): number | null => {
    if (multiplier === 0 || !policies.length) return null;
    const at = now();
    if (at >= nextSweep) {
      for (const [key, window] of windows) {
        prune(window, at);
        if (!window.times.length) windows.delete(key);
      }
      nextSweep = at + SWEEP_INTERVAL;
    }

    const pending: [string, Window][] = [];
    let retryAfter = 0;
    for (const policy of policies) {
      const limit = limits[policy];
      for (const [scope, id] of [["account", account], ["ip", ip]] as const) {
        if (!id || !limit[scope]) continue;
        const key = `${policy}:${scope}:${id}`;
        const window = windows.get(key) ?? { windowMs: limit.windowMs, times: [] };
        prune(window, at);
        if (!window.times.length) windows.delete(key);
        const quota = Math.max(1, Math.floor(limit[scope] * multiplier));
        if (window.times.length >= quota) {
          retryAfter = Math.max(retryAfter, window.times[0]! + window.windowMs - at);
        }
        pending.push([key, window]);
      }
    }
    if (retryAfter) return Math.ceil(retryAfter / 1000);
    // Do not evict live counters: changing identities could then reset someone else's limit.
    if (timestamps + pending.length > MAX_TIMESTAMPS) return Math.max(1, Math.ceil((nextSweep - at) / 1000));
    for (const [key, window] of pending) {
      window.times.push(at);
      windows.set(key, window);
    }
    timestamps += pending.length;
    return null;
  };
}
