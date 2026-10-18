# vps-edge

See `documentation/ecosystem.md` for how this repo and the app repos it fronts (`auth-service`, `pokemon_cards`, `workout`, `media`) fit together, and `documentation/deployment.md` for the production bring-up runbook (certs, `.env` setup, stack start order, adding a new domain to the shared cert).

Shared edge reverse proxy for the VPS. This is the **only** thing on the box that binds host ports 80/443. It terminates TLS and routes by `Host` header to each app's own (unpublished) frontend/nginx container over the external `edge_net` Docker network.

Each app stack (e.g. `pokemon_cards`, `workout`) still owns its own reverse proxy / static serving / API routing internally — this layer exists purely because two independent app stacks can't both bind 80/443 on the same host.

## Layout

- `docker-compose.yml` — single `nginx:alpine` service, publishes 80/443, mounts `nginx.conf`, `ssl/`, and `certbot-webroot/`. Joins the external `edge_net` network that app stacks also join so it can reach their containers by service name.
  - `nginx.conf` is bind-mounted as a single file. `git pull` replaces it via rename (new inode), which leaves a plain `nginx -s reload` serving the old, now-unlinked inode forever — the container's mount never repoints to the new file. Deploy (`.github/workflows/deploy.yml`) uses `docker compose up -d --force-recreate` instead, which actually rebinds the mount; don't swap that back for a bare reload.
- `nginx.conf` — all routing lives here:
  - HTTP (80): serves ACME HTTP-01 challenges (`/.well-known/acme-challenge/`, certbot webroot), redirects everything else to HTTPS.
  - HTTPS (443): one `server` block per canonical host, each proxying to the matching app's frontend container (e.g. `cards.alanbignon.com` → `pokemon-cards-frontend:80`, `alanbignon.com` → `workout-frontend:80`, `media.alanbignon.com` → `media-frontend:80`). Non-canonical hosts (`www.alanbignon.com`, `alanbignon.fr`, `www.alanbignon.fr`) get a 301 to the canonical `alanbignon.com`.
  - Uses Docker's embedded DNS resolver (`127.0.0.11`) with a variable in `proxy_pass` so nginx resolves upstreams per-request — if one app's stack isn't deployed/up, only its requests 502 instead of blocking this shared edge from starting.
- `ssl/<domain>/` — per-domain `fullchain.pem` / `privkey.pem` (Let's Encrypt certs), one directory per certificate.
- `certbot-webroot/` — shared webroot for certbot's HTTP-01 challenge, mounted read-only into nginx and read-write by certbot when renewing.

## Adding a new app/domain

1. Add a `server { listen 443 ssl; server_name <new>.alanbignon.com; ... }` block in `nginx.conf` pointing `proxy_pass` at that app's frontend container name on `edge_net`.
2. Get/renew a cert into `ssl/<new-domain>/` via certbot (webroot mode, using `certbot-webroot/`).
3. Make sure the app's own docker-compose joins the external `edge_net` network and does **not** publish 80/443 itself.

## Backups

`backups/backup.sh` is a host-crontab job (weekly, Sun 3am — not run inside any container) that backs up the app DBs (`pokemon_cards`, `workout`, `media`) from one place rather than duplicating a backup script per app repo, since the apps and this repo already live as siblings on the same box. For each app it `cd`s into that app's own repo and runs `docker compose -f docker-compose.prod.yml exec -T <db-service> pg_dump ...` — using each app's own compose file rather than hardcoding container names, so it keeps working even if compose's project-name-derived container naming changes. It gzips each dump into `backups/` (gitignored, rolling last-7 per app), then emails them as attachments in one message via `msmtp` (config from `backups/msmtprc.template`, real secrets only in `/etc/msmtprc` on the box, never committed). Full one-time setup steps: `documentation/deployment.md` "Weekly DB backups".

`backups/restore.sh {pokemon_cards|workout|media} [dump_file]` restores one app's DB from a dump produced by `backup.sh` (defaults to the most recent local dump for that app if no path is given). Destructive — stops that app's `backend` service, terminates connections, drops and recreates the database, then loads the dump, and requires typing the app name to confirm before doing anything. Run one app at a time; it never touches the other apps' DBs.

## Why this exists

See `pokemon_cards/documentation/decisions.md` ("Production Deployment") for the fuller reasoning — in short, one shared TLS-terminating proxy was simpler than juggling multiple things fighting over host ports 80/443.
