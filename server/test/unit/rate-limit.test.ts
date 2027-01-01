import { expect, test } from "bun:test";
import { createRateLimiter } from "../../src/rate-limit.ts";

test("uses a sliding window and rounds Retry-After up to whole seconds", () => {
  let now = 0;
  const limit = createRateLimiter(0.1, () => now);
  const signIn = () => limit(["signIn"], "192.0.2.1", "");
  expect(signIn()).toBeNull();
  now = 10_000;
  expect(signIn()).toBeNull();
  expect(signIn()).toBeNull();
  expect(signIn()).toBe(590);
  now = 599_999;
  expect(signIn()).toBe(1);
  now++;
  expect(signIn()).toBeNull();
  expect(signIn()).toBe(10);
});

test("checks account and IP separately without debiting another bucket on rejection", () => {
  const limit = createRateLimiter(0.02, () => 0);
  expect(limit(["links"], "192.0.2.1", "sam")).toBeNull();
  expect(limit(["links"], "192.0.2.2", "sam")).toBe(600);
  expect(limit(["links"], "192.0.2.1", "alex")).toBeNull();
  expect(limit(["links"], "192.0.2.1", "pat")).toBe(600);
  expect(limit(["links"], "192.0.2.2", "pat")).toBeNull();
  expect(limit(["links"], "192.0.2.2", "lee")).toBeNull();
  expect(limit(["reports"], "192.0.2.1", "sam")).toBeNull();
  expect(limit(["reports"], "192.0.2.2", "sam")).toBe(3600);
});

test("zero disables limits; an empty policy list also skips tracking", () => {
  const now = () => { throw new Error("clock should not be called"); };
  expect(createRateLimiter(0, now)(["links"], "192.0.2.1", "sam")).toBeNull();
  expect(createRateLimiter(1, now)([], "192.0.2.1", "sam")).toBeNull();
});

test("bounds memory without evicting live counters, and reclaims expired keys", () => {
  let now = 0;
  const limit = createRateLimiter(0.02, () => now);
  const signIn = (key: string) => limit(["signIn"], key, "");
  for (let i = 0; i < 250_000; i++) {
    if (signIn(String(i)) !== null) throw new Error(`Limit rejected identity ${i} before capacity`);
  }
  expect(signIn("new")).toBe(60);
  expect(signIn("0")).toBe(600);
  now = 600_000;
  expect(signIn("new")).toBeNull();
});
