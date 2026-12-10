import { describe, expect, it } from "vitest";
import {
  admit,
  limitsFromEnv,
  restingResponse,
  secondsUntilUtcMidnight,
  SLEEP_AFTER_MS,
  splitByUtcDate,
} from "../deploy/cloudflare/budget.js";

const LIMITS = limitsFromEnv({ DEMO_DAILY_REQUESTS: "2000", DEMO_DAILY_AWAKE_MINUTES: "180" });
const DAY = Date.parse("2026-12-10T12:00:00.000Z");

describe("demo daily budget", () => {
  it("reads the configured caps and falls back when a var is missing", () => {
    expect(LIMITS.dailyRequests).toBe(2000);
    expect(LIMITS.dailyAwakeMs).toBe(180 * 60 * 1000);
    expect(LIMITS.sleepAfterMs).toBe(5 * 60 * 1000);
    const fallback = limitsFromEnv({});
    expect(fallback.dailyRequests).toBe(2000);
    expect(fallback.dailyAwakeMs).toBe(180 * 60 * 1000);
  });

  it("reserves one sleep window, then only the extension, and a new window after sleep", () => {
    const first = admit(null, DAY, LIMITS);
    expect(first.ok).toBe(true);
    expect(first.state.requests).toBe(1);
    expect(first.state.awakeMs).toBe(SLEEP_AFTER_MS);
    expect(first.state.awakeUntil).toBe(DAY + SLEEP_AFTER_MS);

    const during = admit(first.state, DAY + 60_000, LIMITS);
    expect(during.ok).toBe(true);
    expect(during.state.requests).toBe(2);
    expect(during.state.awakeMs).toBe(SLEEP_AFTER_MS + 60_000);
    expect(during.state.awakeUntil).toBe(DAY + 60_000 + SLEEP_AFTER_MS);

    const after = admit(during.state, during.state.awakeUntil + 1, LIMITS);
    expect(after.ok).toBe(true);
    expect(after.state.awakeMs).toBe(during.state.awakeMs + SLEEP_AFTER_MS);
  });

  it("stops at the request cap without charging another request", () => {
    const full = { date: "2026-12-10", requests: 2000, awakeMs: 0, awakeUntil: 0, nextDate: null, nextAwakeMs: 0 };
    const refused = admit(full, DAY, LIMITS);
    expect(refused.ok).toBe(false);
    expect(refused.reason).toBe("requests");
    expect(refused.state.requests).toBe(2000);
    expect(refused.state.awakeMs).toBe(0);
  });

  it("stops at the awake cap without charging the request", () => {
    const almost = {
      date: "2026-12-10",
      requests: 10,
      awakeMs: LIMITS.dailyAwakeMs - 1000,
      awakeUntil: 0,
      nextDate: null,
      nextAwakeMs: 0,
    };
    const refused = admit(almost, DAY, LIMITS);
    expect(refused.ok).toBe(false);
    expect(refused.reason).toBe("awake");
    expect(refused.state.requests).toBe(10);
    expect(refused.state.awakeMs).toBe(almost.awakeMs);
  });

  it("resets on the next UTC date and keeps a window that crossed midnight", () => {
    const near = Date.parse("2026-12-10T23:58:00.000Z");
    const first = admit(null, near, LIMITS);
    expect(first.ok).toBe(true);
    const parts = splitByUtcDate(near, near + SLEEP_AFTER_MS);
    expect(parts.map((p) => p.date)).toEqual(["2026-12-10", "2026-12-11"]);
    expect(first.state.awakeMs).toBe(2 * 60 * 1000);
    expect(first.state.nextDate).toBe("2026-12-11");
    expect(first.state.nextAwakeMs).toBe(3 * 60 * 1000);

    const next = admit(first.state, Date.parse("2026-12-11T00:01:00.000Z"), LIMITS);
    expect(next.ok).toBe(true);
    expect(next.state.date).toBe("2026-12-11");
    expect(next.state.requests).toBe(1);
    expect(next.state.awakeMs).toBeGreaterThan(3 * 60 * 1000);
  });

  it("answers 429 until the next UTC midnight, as HTML or JSON", async () => {
    const now = Date.parse("2026-12-10T23:00:00.000Z");
    expect(secondsUntilUtcMidnight(now)).toBe(3600);
    const refused = admit(
      { date: "2026-12-10", requests: 2000, awakeMs: 0, awakeUntil: 0, nextDate: null, nextAwakeMs: 0 },
      now,
      LIMITS,
    );
    expect(refused.retryAfter).toBe(3600);

    const json = restingResponse(refused.retryAfter, "application/json");
    expect(json.status).toBe(429);
    expect(json.headers.get("retry-after")).toBe("3600");
    expect(await json.json()).toEqual({ error: "Demo is resting, try again tomorrow" });

    const html = restingResponse(refused.retryAfter, "text/html");
    expect(html.status).toBe(429);
    expect(html.headers.get("content-type")).toContain("text/html");
    expect(await html.text()).toContain("Demo is resting, try again tomorrow");
  });
});
