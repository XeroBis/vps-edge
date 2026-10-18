# Ecosystem Map

This is the entry point for understanding how the separate repos on `alanbignon.com`'s VPS fit together. Each repo owns its own detailed docs (architecture, data model, decisions, features) — this file only maps what talks to what and links out to the rest. Update this file whenever an app is added, removed, or its dependencies change; keep the deep details in the owning repo's own docs.

## Repos

| Repo | Domain | What it is | Docs |
|---|---|---|---|
| `vps-edge` | (no domain of its own) | Shared TLS-terminating reverse proxy — the only thing binding host ports 80/443 | `vps-edge/CLAUDE.md`, this file |
| `auth-service` | `auth.alanbignon.com` | Shared login/session service used by every other app | `auth-service/documentation/` |
| `pokemon_cards` | `cards.alanbignon.com` | Pokemon card collection & deck-building app | `pokemon_cards/documentation/` |
| `workout` | `alanbignon.com` | Workout tracking app | `workout/CLAUDE.md` |
| `media` | `media.alanbignon.com` | Books / films / series tracker (library, reading & watching progress) | `media/documentation/` |

## How a request flows

1. Browser hits `vps-edge`'s nginx on 443 (routing by `Host` header — see `vps-edge/CLAUDE.md` "Layout").
2. For `/api/...` paths on `pokemon_cards`/`workout`/`media`, nginx's `auth_request` directive first subrequests `auth-service`'s `GET /internal/validate`. Unauthenticated → 401/403, request never reaches the app. Authenticated → `X-User-Id`/`X-User-Email`/`X-User-Pseudo`/`X-User-Language` headers get attached to the real proxied request (`X-User-Pseudo` is an empty string when the user has no pseudo set; `X-User-Language` defaults to `"fr"` when unset). `pokemon_cards` also gates its `/card-images/`, `/card-thumbnails/`, `/set-logos/`, `/set-symbols/` paths the same way, since those are unauthenticated `StaticFiles` mounts on the backend with no auth check of their own (`app.mount()` can't take `Depends()`) — this edge-level check is the only thing protecting them. `media` skips the check for `/api/public/` (future share links) and, unlike `pokemon_cards`, returns the plain 401 to the browser instead of redirecting, so its frontend's refresh-and-retry interceptor can react to it.
3. nginx proxies the (now auth-annotated) request to the target app's frontend container over the external `edge_net` Docker network — the app's own nginx/static server then routes `/api` internally to its backend container.
4. For login/logout/refresh, the browser talks to `auth.alanbignon.com` directly and cross-origin (not through `auth_request`) — see `auth-service/documentation/architecture.md` "Request Flow".

## Shared conventions across app repos

- **Auth**: no app implements its own login/JWT/CSRF code anymore. Each trusts `X-User-Id`/`X-User-Email`/`X-User-Pseudo`/`X-User-Language` off the request (no-op'd via `REQUIRE_AUTH=false` in local dev) and keeps only a local `users` shadow row as an FK target. `pseudo` and `language` are auth-service's canonical fields — apps mirror them read-only, they don't offer their own pseudo-editing or persisted-language-editing UI anymore (a language *toggle* is fine, but it should write back to auth-service, not just flip local state). Full pattern documented once in `auth-service/documentation/decisions.md` — don't duplicate it per-app, link to it.
- **`edge_net`**: the external Docker network every app's prod frontend container joins so `vps-edge` can reach it by container name. No app publishes host ports 80/443 itself.
- **Per-app reverse proxy**: each app still owns its own internal routing (static serving, `/api` split) — `vps-edge` only routes by `Host` to the right app, it doesn't know about any app's internal paths.
- **Stack**: FastAPI + `uv` + PostgreSQL (own container per app) + Angular, consistently across `auth-service`, `pokemon_cards`, `workout` and `media` (`media` is on Angular 22, the others on 19).
- **DB backups**: `vps-edge/backups/backup.sh` is a weekly host-crontab job that dumps `pokemon_cards`, `workout` and `media`'s Postgres DBs and emails them — see `vps-edge/CLAUDE.md` "Backups". `auth-service` isn't included yet (its DB is only session/user-account data, easily rebuilt) — revisit if that changes.

## Adding a new app

1. Give it its own repo, own `documentation/` (or `CLAUDE.md`) following the `pokemon_cards` pattern: architecture / data-model / decisions / features / ideas.
2. Wire it into `auth-service` if it needs login: add its origin to `CORS_ORIGINS`, add an `auth_request` block pointing at `/internal/validate` in its `vps-edge` server block.
3. Follow `vps-edge/CLAUDE.md` "Adding a new app/domain" for the nginx + cert + `edge_net` steps.
4. Add a row to the table above.
