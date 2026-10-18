# Production Deployment Runbook

Report of the first production bring-up of this VPS (`137.74.160.15`, hostname `vps-404a0f1b`), done 2026-07-27, plus a step-by-step how-to for repeating it (fresh box, cert renewal, or adding a new app). See `ecosystem.md` for how the repos relate to each other; this file is about the mechanics of getting them running.

## What this box looked like before

- 4 repos cloned (`vps-edge`, `auth-service`, `pkm_cards`, `site`), no containers running, no `.env` files anywhere.
- No `docker compose` plugin, no `make`, no `certbot` installed.
- `vps-edge/ssl/*/` only had `.gitkeep` placeholders — no real certs.
- DNS: `auth.alanbignon.com`, `cards.alanbignon.com`, `www.alanbignon.com`, `alanbignon.fr`, `www.alanbignon.fr` all resolved to this box; `alanbignon.com` bare was mid-cutover from an old server (51.75.22.217) and confirmed pointed here before certs were requested.

## What was done

1. **System packages** (none of these were pre-installed):
   ```bash
   sudo apt-get install -y docker-compose-v2 make certbot
   ```
   `docker-compose-v2` is Ubuntu's packaged `docker compose` plugin — needed because `docker compose ...` errored with "unknown command" out of the box.

2. **TLS certs.** Requested one Let's Encrypt cert covering all 6 hostnames that route through this box, rather than one cert per domain:
   ```bash
   sudo certbot certonly --standalone --agree-tos -m <admin-email> \
     --cert-name multi-alanbignon \
     -d alanbignon.com -d www.alanbignon.com -d alanbignon.fr -d www.alanbignon.fr \
     -d auth.alanbignon.com -d cards.alanbignon.com
   ```
   (First pass only had the 3 domains from `ssl/`'s existing directories; `--expand` added the other 3 redirect-only hosts once confirmed they also resolve here — see "Adding a domain to the cert" below.)

   `--standalone` only works before `vps-edge`'s nginx is holding port 80. Once nginx is up, use `--webroot -w vps-edge/certbot-webroot` instead (nginx already serves `/.well-known/acme-challenge/` from that path — see `nginx.conf`).

   The same fullchain/privkey get copied into all three `ssl/<domain>/` directories (`alanbignon.com`, `auth.alanbignon.com`, `cards.alanbignon.com`) since it's one multi-SAN cert valid for all of them:
   ```bash
   for d in alanbignon.com auth.alanbignon.com cards.alanbignon.com; do
     sudo cp -L /etc/letsencrypt/live/multi-alanbignon/fullchain.pem vps-edge/ssl/$d/fullchain.pem
     sudo cp -L /etc/letsencrypt/live/multi-alanbignon/privkey.pem  vps-edge/ssl/$d/privkey.pem
     sudo chown ubuntu:ubuntu vps-edge/ssl/$d/{fullchain,privkey}.pem
     sudo chmod 644 vps-edge/ssl/$d/fullchain.pem
     sudo chmod 600 vps-edge/ssl/$d/privkey.pem
   done
   ```
   `-L` matters — certbot's `live/` dir is symlinks into `archive/`; without `-L` you'd copy dangling symlinks instead of the actual cert bytes.

3. **Auto-renewal → auto-redeploy hook.** Certbot's systemd timer renews the cert automatically, but the renewed files only land in `/etc/letsencrypt/live/multi-alanbignon/` — nothing re-syncs them into `vps-edge/ssl/` or reloads nginx on its own. Added a deploy hook to do both:
   ```
   /etc/letsencrypt/renewal-hooks/deploy/vps-edge-sync.sh
   ```
   It copies the renewed cert into all three `ssl/<domain>/` dirs (same loop as above) and runs `docker exec vps-edge-nginx-1 nginx -s reload`. Certbot runs everything under `renewal-hooks/deploy/` after any successful renewal. Verified with `sudo certbot renew --dry-run`.

4. **`.env` files.** None existed; generated fresh values per each repo's `.env.template` instructions (`openssl rand -hex N`), `chmod 600`:
   - `auth-service/.env`: `POSTGRES_PASSWORD`, `SECRET_KEY`, `REGISTER_SECRET`
   - `pkm_cards/.env`: `POSTGRES_PASSWORD`
   - `site/.env`: `POSTGRES_PASSWORD`, `CORS_ORIGINS=https://alanbignon.com` (`site` has no `.env.template`; `CORS_ORIGINS` is read from `.env` by `docker-compose.prod.yml` rather than hardcoded like the other two apps' prod composes)

5. **Brought the stacks up, in this order** (order matters — `edge_net` is created by `vps-edge` and consumed as `external: true` by the other three):
   ```bash
   cd vps-edge      && sudo docker compose up -d                        # creates edge_net + nginx
   cd auth-service  && sudo docker compose -f docker-compose.prod.yml up --build -d
   cd pkm_cards     && sudo docker compose -f docker-compose.prod.yml up --build -d
   cd site          && sudo make prod                                   # only repo with a `prod` Makefile target
   ```
   `auth-service` and `pkm_cards`'s Makefiles only wire up the default (dev) `docker-compose.yml` — there's no `make prod` in those two, so the prod compose file is invoked directly instead.

6. **Verified**: all containers `Up`/`healthy`, Alembic migrations ran automatically on each backend's first start (no manual migration step needed), and `curl -L` against all 4 public hostnames returned `200` over valid HTTPS.

## How to: redo this on a fresh box

1. Point DNS (A/AAAA) for every hostname you intend to serve at the new box's IP first — Let's Encrypt validates by connecting to whatever IP DNS resolves to *right now*, so certs will fail until this propagates. Cross-check with a public resolver (`dig +short <host> @8.8.8.8`), not just the box's own resolver — it may cache stale records.
2. Clone all 4 repos as siblings (`vps-edge`, `auth-service`, `pkm_cards`, `site`).
3. Install `docker.io`/`docker-ce`, `docker-compose-v2`, `make`, `certbot`. Confirm `sudo docker ps` works and `docker compose version` prints something.
4. Get certs **before** starting `vps-edge` (port 80 free → use `--standalone`; see step 2 above for the exact command). `vps-edge`'s nginx config statically references `ssl/<domain>/{fullchain,privkey}.pem` for every `server_name` it declares — it will fail to start entirely if any referenced file is missing, so all certs must exist first.
5. Install the renewal deploy hook (step 3 above) so future renewals don't silently go stale in `/etc/letsencrypt/live/` without ever reaching the container.
6. Create each app's `.env` from its `.env.template` (see step 4 above; `site` has no template, see its two vars listed there).
7. Bring the stacks up in the order in step 5 above.

## How to: add a new domain to the shared cert

Only needed for a redirect-only host (canonical app domains get their own directory + `-d`, per `vps-edge/CLAUDE.md`'s "Adding a new app/domain"). Confirm the new hostname resolves to this box first, then:
```bash
sudo certbot certonly --webroot -w vps-edge/certbot-webroot --expand \
  --cert-name multi-alanbignon \
  -d alanbignon.com -d www.alanbignon.com -d alanbignon.fr -d www.alanbignon.fr \
  -d auth.alanbignon.com -d cards.alanbignon.com -d media.alanbignon.com -d <new-host>
```
(`--expand` re-issues the same cert with one more SAN — list every existing domain again, not just the new one, or certbot drops the ones you omit.) Then re-copy into `ssl/*/` and reload nginx exactly as in step 2/deploy hook above.

## How to: bring `media` online (media.alanbignon.com)

Order matters: `nginx.conf` references `ssl/media.alanbignon.com/*.pem`, and nginx refuses to start if any referenced cert is missing. Since the deploy workflow recreates the container on every push, **deploying this repo before step 3 takes every app down**, not just `media`.

1. **DNS**: point `media.alanbignon.com` (A/AAAA) at this box, and confirm with `dig +short media.alanbignon.com @8.8.8.8`.
2. **Cert**: expand the shared cert. nginx is already on port 80, so use webroot mode:
   ```bash
   sudo certbot certonly --webroot -w vps-edge/certbot-webroot --expand \
     --cert-name multi-alanbignon \
     -d alanbignon.com -d www.alanbignon.com -d alanbignon.fr -d www.alanbignon.fr \
     -d auth.alanbignon.com -d cards.alanbignon.com -d media.alanbignon.com
   ```
3. **Copy it into `ssl/`**: run the step 2 loop above with `media.alanbignon.com` added to the domain list. Also add `media.alanbignon.com` to the loop in `/etc/letsencrypt/renewal-hooks/deploy/vps-edge-sync.sh`, or renewals will leave its copy stale.
4. **The app**: `git clone` the repo to `~/media` (its deploy workflow runs `cd media/`). Fill `~/media/.env` from its `.env.template`: `POSTGRES_PASSWORD` (`openssl rand -hex 24`) and `TMDB_READ_ACCESS_TOKEN`. Then run `chmod 600 .env` and `sudo docker compose -f docker-compose.prod.yml up --build -d`. Its container is `media-frontend` on `edge_net`.
5. **auth-service**: deploy the version whose `CORS_ORIGINS` includes `https://media.alanbignon.com`. Without it, media's frontend can't reach `/api/auth/me` or the refresh endpoint cross-origin, and every page bounces to login.
6. **This repo**: push to `main` (or `git pull && docker compose up -d --force-recreate` by hand). Verify with `curl -I https://media.alanbignon.com`, which should return 200, and `curl -I https://media.alanbignon.com/api/users/me` without a session, which should return 401.

## Weekly DB backups

`backups/backup.sh` (added 2026-08-24, `media` added 2026-09-29) dumps the `pokemon_cards`, `workout` and `media` Postgres DBs and emails them as attachments — see `CLAUDE.md`'s "Backups" section for what the script does and why it lives here rather than per-app. This section is the one-time setup to finish on a given box:

1. Sibling clone layout — `backup.sh` assumes `~/vps-edge`, `~/pkm_cards`, `~/site`, `~/media` are siblings (matching this box's actual clone names — `pkm_cards`/`site` are the on-disk directory names for `pokemon_cards`/`workout` respectively, per this doc's earlier bring-up notes). If a future box uses different directory names, edit the paths in the `dump_app` calls at the bottom of `backup.sh` to match.
2. Install `msmtp`: `sudo apt-get install -y msmtp msmtp-mta`.
3. Generate a Gmail app password for `alanbignon2@gmail.com` (Google Account → Security → 2-Step Verification → App passwords).
4. Copy `vps-edge/backups/msmtprc.template` to `/etc/msmtprc`, fill in the app password, then lock it down: `sudo chmod 600 /etc/msmtprc && sudo chown root:root /etc/msmtprc`.
5. Test end-to-end once by hand: `vps-edge/backups/backup.sh` — check the dumps land in `vps-edge/backups/` and the email arrives.
6. Add the cron entry (host crontab, not inside any container): `crontab -e` and add
   ```
   0 3 * * 0 /home/<user>/vps-edge/backups/backup.sh >> /home/<user>/vps-edge/backups/backup.log 2>&1
   ```
   (Sunday 3am. Adjust the path to match where `vps-edge` is actually cloned on this box.)

## Gotchas hit during this deployment

- `docker compose` (no hyphen) isn't necessarily installed just because `docker` is — check for the plugin explicitly, don't assume.
- `sudo -n` (non-interactive) will hang rather than fail cleanly if a command unexpectedly wants interactive input (hit this with `certbot renew --dry-run` run without `--non-interactive`) — always pass `--non-interactive --agree-tos` explicitly for scripted certbot calls.
- Once `vps-edge`'s nginx owns port 80, `--standalone` certbot runs will fail with "Could not bind TCP port 80" — switch to `--webroot` at that point.
- Copying certbot's `live/*.pem` files requires `-L` (dereference) since they're symlinks into `archive/`; a plain `cp` copies the symlink, and Docker's read-only bind mount can't resolve it.
