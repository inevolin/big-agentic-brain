import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const worker = readFileSync("deploy/cloudflare/worker.js", "utf8");
const wrangler = readFileSync("wrangler.jsonc", "utf8");
const doc = readFileSync("docs/demo-hosting.md", "utf8");

describe("Cloudflare demo host", () => {
  it("starts one read-only container with no outbound network and no secrets", () => {
    expect(worker).toContain('BAB_DEMO: "1"');
    expect(worker).toContain('BAB_SEED_DEMO: "1"');
    expect(worker).toContain('instance: "lite"');
    expect(worker).toContain("SLEEP_AFTER_MS");
    expect(worker).toContain("enableInternet: false");
    expect(worker).toContain("http://container/healthz");
    expect(worker).toContain('SINGLETON = "bab-demo"');
    expect(worker).toContain("getByName(SINGLETON)");
    expect(worker).not.toMatch(/BAB_API_TOKENS|BAB_PROXY_SECRET|sk-|api_key|BEGIN PRIVATE/);
    for (const header of [
      "authorization",
      "cookie",
      "x-bab-actor-email",
      "x-bab-actor-name",
      "x-bab-device",
      "x-bab-proxy-secret",
    ]) {
      expect(worker).toContain(`"${header}"`);
    }
  });

  it("rate limits, and the config names the Dockerfile and a placeholder origin", () => {
    expect(wrangler).toContain('"dockerfile": "./Dockerfile"');
    expect(wrangler).toContain('"BAB_PUBLIC_ORIGIN": "https://demo.bab.example"');
    expect(wrangler).toContain('"max_instances": 1');
    expect(wrangler).toContain('"instance_type": "lite"');
    expect(wrangler).toContain('"DEMO_DAILY_REQUESTS": "2000"');
    expect(wrangler).toContain('"DEMO_DAILY_AWAKE_MINUTES": "180"');
    expect(wrangler).toContain('"limit": 120');
    expect(wrangler).toContain('"period": 60');
    expect(wrangler).not.toMatch(/BAB_API_TOKENS|secret|password/i);
    expect(doc).toContain("npx wrangler login");
    expect(doc).toContain("npx wrangler deploy");
    expect(doc).toContain("https://developers.cloudflare.com/containers/platform/pricing/");
    expect(doc).toContain("https://developers.cloudflare.com/workers/platform/pricing/");
  });
});
