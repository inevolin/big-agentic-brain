# BAB demo deploy

Deploys the public demo at https://bab.nevolin.be from an upstream release of enhesa/big-agentic-brain.

## Usage

Run from a fresh shell on the box. SSH to the droplet and the gh login are already set up there. The droplet address is read from `host.env` next to the script (kept on the box only) or from `BAB_DEMO_HOST`.

```bash
./update.sh              # newest upstream release
./update.sh v2.52.2      # one specific release
./update.sh --force      # rebuild and redeploy even if that version is already live
./update.sh --rollback   # go back to the previous image kept on the droplet
```

The last line of stdout is a JSON summary: old version, new version, image digest, health result.
If the requested version is already live and healthy, the script does nothing and reports `"action":"noop"`.

## How it works

1. Picks the version: the argument, or the newest upstream release.
2. If `ghcr.io/inevolin/bab-demo:<version>-demo` does not exist yet, starts the `bab-demo-image` workflow on this branch. The workflow checks out the upstream tag, applies `overlay/`, builds the image, smoke tests it under the demo caps, and pushes it. The box gh login cannot push packages, so the build runs in Actions.
3. On the droplet, `remote-deploy.sh` starts the new image on 127.0.0.1:3111 and checks it. Only then does nginx switch to it. The new container then moves to the normal name `bab-demo` on port 3110, and nginx switches back. The old container stays stopped as `bab-demo-prev`, and the old image stays on disk.
4. If a health check fails after the switch, the old container comes back automatically.

## Overlay

Upstream already includes demo mode, the sample brain, and the demo title, description and Open Graph tags. The overlay only adds `public/demo-version.json`, so the live site reports its BAB version at `/demo-version.json`.

## State on the droplet

- `/opt/bab-demo/compose.yml`: image pinned by digest. The nightly reset uses `docker restart bab-demo`.
- `/opt/bab-demo/deployed.json`: current and previous version and image.
- nginx snippet `/etc/nginx/snippets/bab-demo-proxy.conf`. Backups go to `/root/nginx-backups/`.
