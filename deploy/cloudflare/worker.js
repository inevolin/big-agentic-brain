/**
 * Public read-only BAB demo. One container, no outbound network, no visitor identity.
 * Wrangler builds the image from the repository Dockerfile. See docs/demo-hosting.md.
 */
import { admit, limitsFromEnv, restingResponse, SLEEP_AFTER_MS } from "./budget.js";

const PORT = 3000;
const SINGLETON = "bab-demo";
const GLOBAL_PER_MINUTE = 600;
const SPEND_KEY = "spend";
const WRITE_MESSAGE =
  "This is a read-only demo. Writes are turned off. Run your own brain to save a memory.";

const STRIP = [
  "authorization",
  "cookie",
  "x-bab-actor-email",
  "x-bab-actor-name",
  "x-bab-actor-team",
  "x-bab-device",
  "x-bab-device-error",
  "x-auth-request-user",
  "x-auth-request-email",
  "x-auth-request-name",
  "x-bab-proxy-secret",
];

export class BabDemo extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.hits = [];
    const container = ctx.container;
    if (container?.running) {
      void ctx.blockConcurrencyWhile(() => container.setInactivityTimeout(SLEEP_AFTER_MS));
      this.observeExit();
    }
  }

  async fetch(request) {
    const refused = refuseWrite(request);
    if (refused) return refused;
    if (!this.allowGlobal()) {
      return new Response("Too many requests", { status: 429, headers: { "cache-control": "no-store", "retry-after": "60" } });
    }
    const decision = await this.reserve(Date.now());
    if (!decision.ok) return restingResponse(decision.retryAfter, request.headers.get("accept"));
    this.starting ??= this.startAndWait().finally(() => {
      this.starting = undefined;
    });
    await this.starting;
    return this.forward(request);
  }

  allowGlobal() {
    const now = Date.now();
    this.hits = this.hits.filter((t) => now - t < 60_000);
    if (this.hits.length >= GLOBAL_PER_MINUTE) return false;
    this.hits.push(now);
    return true;
  }

  /** Persist the daily counter before the container is asked to start. */
  reserve(now) {
    const limits = limitsFromEnv(this.env);
    return this.ctx.storage.transaction(async (txn) => {
      const stored = await txn.get(SPEND_KEY);
      const decision = admit(stored, now, limits);
      if (decision.ok || (stored && stored.date !== decision.state.date)) await txn.put(SPEND_KEY, decision.state);
      return decision;
    });
  }

  async startAndWait() {
    const container = this.ctx.container;
    if (!container.running) {
      const origin = this.env.BAB_PUBLIC_ORIGIN || "https://demo.bab.example";
      container.start({
        image: container.images.base,
        instance: "lite",
        enableInternet: false,
        env: {
          BAB_DEMO: "1",
          BAB_SEED_DEMO: "1",
          PORT: "3000",
          HOSTNAME: "0.0.0.0",
          BAB_PUBLIC_ORIGIN: origin,
        },
      });
    }
    this.observeExit();
    // sleepAfter is 5m. The durable object API names this setInactivityTimeout.
    await container.setInactivityTimeout(SLEEP_AFTER_MS);
    const port = container.getTcpPort(PORT);
    for (let attempt = 0; attempt < 150; attempt++) {
      try {
        const response = await port.fetch("http://container/healthz", { signal: AbortSignal.timeout(1000) });
        await response.body?.cancel();
        if (response.ok) return;
      } catch {
        // The process is still starting. Probe again.
      }
      await scheduler.wait(200);
    }
    throw new Error("Demo container did not become ready");
  }

  observeExit() {
    if (this.monitoring) return;
    this.monitoring = this.ctx.container
      .monitor()
      .catch(() => {})
      .finally(() => {
        this.monitoring = undefined;
      });
    this.ctx.waitUntil(this.monitoring);
  }

  forward(request) {
    const url = new URL(request.url);
    url.protocol = "http:";
    url.host = "container";
    const forwarded = new Request(url, request);
    forwarded.headers.delete("host");
    for (const name of STRIP) forwarded.headers.delete(name);
    return this.ctx.container.getTcpPort(PORT).fetch(forwarded);
  }
}

function refuseWrite(request) {
  const method = request.method.toUpperCase();
  if (method === "GET" || method === "HEAD" || method === "OPTIONS") return null;
  const path = new URL(request.url).pathname.replace(/\/{2,}/g, "/");
  if (method === "POST" && (path === "/mcp" || path.startsWith("/mcp/"))) return null;
  if (method === "POST" && (path === "/api/hook" || path === "/api/hook/")) {
    return new Response("{}", {
      status: 200,
      headers: { "content-type": "application/json", "cache-control": "no-store" },
    });
  }
  return new Response(JSON.stringify({ error: WRITE_MESSAGE }), {
    status: 403,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });
}

export default {
  async fetch(request, env) {
    const address = request.headers.get("cf-connecting-ip") || "unknown";
    const { success } = await env.DEMO_RATE_LIMIT.limit({ key: address });
    if (!success) {
      return new Response("Too many requests", { status: 429, headers: { "cache-control": "no-store", "retry-after": "60" } });
    }
    return env.BAB_DEMO.getByName(SINGLETON).fetch(request);
  },
};
