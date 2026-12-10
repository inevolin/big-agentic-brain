# Host the public demo on Cloudflare

A read-only BAB on Cloudflare Containers, behind one Worker. The container starts with `BAB_DEMO=1` and `BAB_SEED_DEMO=1`. Visitors can read and search. Nothing they send is saved.

This page is the deploy recipe. It does not deploy anything, and it has no account, token or key.

## What you need

- A Cloudflare account on the Workers Paid plan. Containers are not available on the Free plan. The plan minimum is 5 USD a month. Pricing: [Workers](https://developers.cloudflare.com/workers/platform/pricing/) and [Containers](https://developers.cloudflare.com/containers/platform/pricing/).
- Docker running on the machine you deploy from. Wrangler builds the image locally and the image must run on `linux/amd64`.
- Node 24, the same as the rest of this repository, plus pnpm, because the image build runs `pnpm install` and `pnpm run build`.
- No API token and no proxy secret. Do not set `BAB_API_TOKENS`, `BAB_PROXY_SECRET` or any other secret for this demo.

## What it costs

Cloudflare does not stop the bill at a hard cap. This demo caps itself, and you should still set a billing notification on the account (Cloudflare dashboard, Notifications, Billing) so a surprise on any other product reaches you.

Figures below are arithmetic from the two pricing pages linked above, checked 10 Dec 2026. They are not a quote. Confirm them on those pages before you deploy. A month here is 31 days, the longest calendar month.

The container is the `lite` instance, the smallest published type: 1/16 vCPU, 256 MiB of memory, 2 GB of disk. `max_instances` is 1. The Worker also starts only the one named container `bab-demo`. On the durable object scheduling policy, the size that is started is `instance: "lite"` in the Worker. `lite` is 256 MiB. A Next.js process can be killed for memory at that size. A larger instance would make this estimate wrong.

Sleep is 5 minutes after the last proxied request (`setInactivityTimeout`, the platform name for sleepAfter). Awake time is not read from the container. Each proxied request reserves time before the container starts: a full 5 minutes when it is asleep, or only the extra time when it is already awake. Unused time is not given back. A window that crosses UTC midnight is split across the two dates. The counter lives in the Durable Object, keyed by UTC date, and resets at midnight.

The caps are `DEMO_DAILY_REQUESTS` (2000) and `DEMO_DAILY_AWAKE_MINUTES` (180) in `wrangler.jsonc`. Past either cap, the Worker answers HTTP 429 with `Retry-After` until the next UTC midnight and does not start the container. The body is `Demo is resting, try again tomorrow` (HTML when the client asks for HTML, JSON otherwise). The per-address limit (about 120 a minute, per location, approximate) and the 600-a-minute shared limit stay in front of that.

Included each month on Workers Paid: 25 GiB-hours of container memory, 375 vCPU-minutes, 200 GB-hours of disk, 10 million Worker requests, 1 million Durable Object requests, and 400,000 GB-s of Durable Object duration. The plan minimum is 5 USD. Extra container use, if you ever pass the allowance, is 0.0000025 USD per GiB-second of memory, 0.000020 USD per vCPU-second, and 0.00000007 USD per GB-second of disk. Memory and disk use the provisioned size while the container runs. CPU is billed only while the CPU is busy.

Worst case under these caps, every day for 31 days, with the 1/16 vCPU busy whenever the container is awake:

- Proxied requests: 2000 x 31 = 62,000. That is inside the 10 million Worker requests and inside the 1 million Durable Object requests.
- Awake time: 180 minutes x 31 = 93 hours.
- Memory: 256 MiB is 0.25 GiB, and 0.25 x 93 = 23.25 GiB-hours. Inside the 25 GiB-hour allowance.
- Disk: 2 GB x 93 = 186 GB-hours. Inside the 200 GB-hour allowance.
- CPU, if busy the whole awake time: 93 x 60 / 16 = 348.75 vCPU-minutes. Inside the 375 vCPU-minute allowance.
- Durable Object duration, if the object stayed active for all 93 hours at the billed 128 MB (0.125 GB): 0.125 x 93 x 3600 = 41,850 GB-s. Inside the 400,000 GB-s allowance.

No line above passes its included amount, so the extra usage is 0 USD. The worst-case monthly bill for this demo is the Workers Paid minimum, **5 USD**, plus whatever else the same account already runs. Treat the container disk as ephemeral. If it comes back empty, `BAB_SEED_DEMO` loads the sample again. If the disk survives sleep, writes are still refused, so the sample is unchanged.

## What the Worker refuses

- Every method except GET, HEAD, OPTIONS and POST. POST is allowed only for `/mcp` (search) and `/api/hook` (answered with `{}` and not forwarded).
- Identity headers, before the request reaches the container: `Authorization`, `Cookie`, `X-Bab-Actor-Email`, `X-Bab-Actor-Name`, `X-Bab-Actor-Team`, `X-Bab-Device`, `X-Bab-Device-Error`, the `X-Auth-Request-*` sign-in headers, and `X-Bab-Proxy-Secret`.
- Outbound network from the container (`enableInternet: false`). The image already disables Next.js telemetry.

Inside the container, `BAB_DEMO=1` refuses every write again, serves only `bab_search`, and does not store a visitor address. One named container holds the brain, so there is a single sample database.

Three limits stack, and none of them stores the address in the demo database. The rate limiting binding allows about 120 requests a minute per address, counted separately in each Cloudflare location, and the count is approximate. The container's Durable Object also allows 600 requests a minute for everyone together. The same object stops the day at 2,000 proxied requests or 180 awake minutes, whichever comes first. The Worker does not log bodies, headers or the address.

## Deploy

From the repository root, with Docker running. These commands are the ones to run. This repository does not run them.

1. Sign in. This opens a browser. It does not write a token into the repo.

```bash
npx wrangler login
```

2. Set the public origin in `wrangler.jsonc`. The committed value is the placeholder `https://demo.bab.example`. Replace it with the URL people will open, with no trailing slash. It is a var, not a secret.

3. Deploy the Worker and the container:

```bash
npx wrangler deploy
```

The first build is the slow part. After it finishes, wait several minutes before expecting the container to answer. Wrangler prints a `workers.dev` URL.

4. Optional. To serve a name you own, add that name as a custom domain on the Worker in the Cloudflare dashboard, and keep the domain's DNS on Cloudflare. Then set `BAB_PUBLIC_ORIGIN` to that URL and deploy again. No domain is required to try the `workers.dev` URL.

5. Open the URL. The banner says it is a demo. Search works. A save comes back refused.

Check status if the first requests fail while Cloudflare is still provisioning:

```bash
npx wrangler containers list
```

## Leave it unpublished

Do not put a real origin, a real account id or any token in this repository. The placeholder `https://demo.bab.example` stays until you change it on your own machine for a deploy.
