/**
 * Daily spend guard for the public demo.
 *
 * Awake time is not read from the container process. Each proxied request
 * reserves time up front: a full sleep window when the container is asleep,
 * or only the extension when a request arrives before that window ends.
 * Unused time is not refunded. A window that crosses UTC midnight is split,
 * and the later part is charged to the next date. The container is started
 * only after this reservation fits both caps.
 */
export const SLEEP_AFTER_MS = 5 * 60 * 1000;
export const DEFAULT_DAILY_REQUESTS = 2000;
export const DEFAULT_DAILY_AWAKE_MINUTES = 180;

const RESTING = "Demo is resting, try again tomorrow";

export function utcDate(now) {
  return new Date(now).toISOString().slice(0, 10);
}

export function secondsUntilUtcMidnight(now) {
  const day = new Date(now);
  const midnight = Date.UTC(day.getUTCFullYear(), day.getUTCMonth(), day.getUTCDate() + 1);
  return Math.max(1, Math.ceil((midnight - now) / 1000));
}

export function limitsFromEnv(env) {
  return {
    dailyRequests: positiveInt(env?.DEMO_DAILY_REQUESTS, DEFAULT_DAILY_REQUESTS),
    dailyAwakeMs: positiveInt(env?.DEMO_DAILY_AWAKE_MINUTES, DEFAULT_DAILY_AWAKE_MINUTES) * 60 * 1000,
    sleepAfterMs: SLEEP_AFTER_MS,
  };
}

function positiveInt(value, fallback) {
  const n = Number(value);
  if (!Number.isFinite(n) || n < 1) return fallback;
  return Math.floor(n);
}

function empty(date) {
  return { date, requests: 0, awakeMs: 0, awakeUntil: 0, nextDate: null, nextAwakeMs: 0 };
}

function roll(stored, today) {
  if (!stored || typeof stored.date !== "string") return empty(today);
  if (stored.date === today) return stored;
  if (stored.nextDate === today) {
    return {
      date: today,
      requests: 0,
      awakeMs: stored.nextAwakeMs || 0,
      awakeUntil: stored.awakeUntil || 0,
      nextDate: null,
      nextAwakeMs: 0,
    };
  }
  return empty(today);
}

/** Split [start, end) on UTC midnights. `end` is exclusive. */
export function splitByUtcDate(start, end) {
  const parts = [];
  let t = start;
  while (t < end) {
    const day = new Date(t);
    const midnight = Date.UTC(day.getUTCFullYear(), day.getUTCMonth(), day.getUTCDate() + 1);
    const sliceEnd = Math.min(end, midnight);
    parts.push({ date: utcDate(t), ms: sliceEnd - t });
    t = sliceEnd;
  }
  return parts;
}

/**
 * Decide whether this request may wake or extend the container.
 * `stored` is the Durable Object counter. On success, `state` is what to save.
 * On failure, `state` is the rolled day with no new charge.
 */
export function admit(stored, now, limits) {
  const today = utcDate(now);
  const state = roll(stored, today);
  const retryAfter = secondsUntilUtcMidnight(now);
  if (state.requests >= limits.dailyRequests) {
    return { ok: false, reason: "requests", state, retryAfter };
  }
  const start = state.awakeUntil > now ? state.awakeUntil : now;
  const end = now + limits.sleepAfterMs;
  const parts = splitByUtcDate(start, end);
  let nextDate = state.nextDate;
  let nextAwakeMs = state.nextAwakeMs || 0;
  let todayMs = 0;
  for (const part of parts) {
    if (part.date === today) {
      todayMs += part.ms;
      continue;
    }
    const base = nextDate === part.date ? nextAwakeMs : 0;
    if (base + part.ms > limits.dailyAwakeMs) {
      return { ok: false, reason: "awake", state, retryAfter };
    }
  }
  if (state.awakeMs + todayMs > limits.dailyAwakeMs) {
    return { ok: false, reason: "awake", state, retryAfter };
  }
  for (const part of parts) {
    if (part.date === today) continue;
    if (nextDate === part.date) nextAwakeMs += part.ms;
    else {
      nextDate = part.date;
      nextAwakeMs = part.ms;
    }
  }
  return {
    ok: true,
    reason: null,
    retryAfter,
    state: {
      date: today,
      requests: state.requests + 1,
      awakeMs: state.awakeMs + todayMs,
      awakeUntil: end,
      nextDate,
      nextAwakeMs,
    },
  };
}

export function restingResponse(retryAfter, accept) {
  const headers = {
    "content-type": String(accept || "").includes("text/html") ? "text/html; charset=utf-8" : "application/json; charset=utf-8",
    "cache-control": "no-store",
    "retry-after": String(retryAfter),
  };
  if (headers["content-type"].startsWith("text/html")) {
    return new Response(
      `<!doctype html><meta charset="utf-8"><title>${RESTING}</title><p>${RESTING}</p>`,
      { status: 429, headers },
    );
  }
  return new Response(JSON.stringify({ error: RESTING }), { status: 429, headers });
}
