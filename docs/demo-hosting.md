# Host the public demo on Cloudflare

A read-only BAB on Cloudflare Containers, behind one Worker. The container starts with `BAB_DEMO=1` and `BAB_SEED_DEMO=1`. Visitors can read and search. Nothing they send is saved.

This page is the deploy recipe. It does not deploy anything, and it has no account, token or key.

## What you need

- A Cloudflare account on the Workers Paid plan. Containers are not available on the Free plan. The plan minimum is 5 USD a month. Pricing: [Workers](https://developers.cloudflare.com/workers/platform/pricing/) and [Containers](https://developers.cloudflare.com/containers/platform/pricing/).
- Docker running on the machine you deploy from. Wrangler builds the image locally and the image must run on `linux/amd64`.
- Node 24, the same as the rest of this repository, plus pnpm, because the image build runs `pnpm install` and `pnpm run build`.
- No API token and no proxy secret. Do not set `BAB_API_TOKENS`, `BAB_PROXY_SECRET` or any other secret for this demo.

## What it costs

Figures below are arithmetic from the two pricing pages linked above, checked 10 Dec 2026. They are not a quote. Confirm them on those pages before you deploy.

The Worker uses the `basic` instance: 1 GiB memory, 1/4 vCPU, 4 GB disk. Memory and disk are billed from the provisioned size while the container is running. CPU is billed only while the CPU is busy. A month here is 730 hours.

Included each month on Workers Paid: 25 GiB-hours of memory, 375 vCPU-minutes, 200 GB-hours of disk, and 10 million Worker requests. The plan minimum is 5 USD.

If the container stayed awake for all 730 hours:

- Memory over the included 25 GiB-hours: (730 - 25) x 3600 x 0.0000025 = about 6.35 USD.
- Disk over the included 200 GB-hours: (4 x 730 - 200) x 3600 x 0.00000007 = about 0.69 USD.
- CPU, only if the 1/4 vCPU stayed busy the whole time: (0.25 x 730 x 3600 - 375 x 60) x 0.000020 = about 12.69 USD. A quiet process bills less, because CPU is active use, not the provisioned size.

The Worker sleeps the container after 5 minutes with no requests. Charges for the container stop while it sleeps, so a quiet demo stays near the 5 USD minimum. The next request starts it again. Treat the container disk as ephemeral. If it comes back empty, `BAB_SEED_DEMO` loads the sample again. If the disk survives sleep, writes are still refused, so the sample is unchanged.

## What the Worker refuses

- Every method except GET, HEAD, OPTIONS and POST. POST is allowed only for `/mcp` (search) and `/api/hook` (answered with `{}` and not forwarded).
- Identity headers, before the request reaches the container: `Authorization`, `Cookie`, `X-Bab-Actor-Email`, `X-Bab-Actor-Name`, `X-Bab-Actor-Team`, `X-Bab-Device`, `X-Bab-Device-Error`, the `X-Auth-Request-*` sign-in headers, and `X-Bab-Proxy-Secret`.
- Outbound network from the container (`enableInternet: false`). The image already disables Next.js telemetry.

Inside the container, `BAB_DEMO=1` refuses every write again, serves only `bab_search`, and does not store a visitor address. One named container holds the brain, so there is a single sample database.

Two limits stack. The rate limiting binding allows about 120 requests a minute per address, counted separately in each Cloudflare location, and the count is approximate. The container's Durable Object also allows 600 requests a minute for everyone together. Neither limit stores the address in the demo database. The Worker does not log bodies, headers or the address.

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
