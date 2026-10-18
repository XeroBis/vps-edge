# DB Backups

Shared backup/restore for `pokemon_cards`, `workout` and `media`'s Postgres DBs. See `../CLAUDE.md` "Backups" and `../documentation/deployment.md` "Weekly DB backups" for the full mechanism and one-time VPS setup (msmtp install, Gmail app password, cron entry).

## Backup

Run automatically weekly (Sun 3am) via host crontab on the VPS. To run by hand:

```bash
./backup.sh
```

Dumps each app's DB via its own `docker-compose.prod.yml`, gzips them into this directory as `<app>-<YYYYMMDD>.sql.gz`, keeps only the newest 7 per app, and emails them as attachments to `alanbignon2@gmail.com` via `msmtp`.

## Restore

```bash
./restore.sh {pokemon_cards|workout|media} [path/to/dump.sql.gz]
```

- Omit the dump path to restore the most recent local dump for that app.
- **Destructive** — stops the app's `backend` container, terminates active DB connections, drops and recreates the database, then loads the dump. You must type the app name to confirm before anything happens.
- Restores one app at a time; running it for one app never touches the others' DBs.
- Does **not** restore card images or any other files on disk — the dump only covers Postgres data. See "What's not backed up" below.

## Testing locally

Both scripts default to the VPS layout (`../../pkm_cards`, `../../site`, `../../media`, `docker-compose.prod.yml`). Override per app to point at your local dev stacks instead:

```bash
# backup, against local dev containers
POKEMON_CARDS_DIR=/home/alan/dev/pokemon_cards POKEMON_CARDS_COMPOSE_FILE=docker-compose.yml \
WORKOUT_DIR=/home/alan/dev/workout WORKOUT_COMPOSE_FILE=docker-compose.dev.yml \
MEDIA_DIR=/home/alan/dev/media MEDIA_COMPOSE_FILE=docker-compose.yml \
./backup.sh

# restore, against local dev pokemon_cards
POKEMON_CARDS_DIR=/home/alan/dev/pokemon_cards POKEMON_CARDS_COMPOSE_FILE=docker-compose.yml \
./restore.sh pokemon_cards pokemon_cards-20260824.sql.gz
```

`msmtp` isn't installed locally, so a local `backup.sh` run will dump successfully and then fail at the email step — that's expected, the dumps still land in this directory.

## What's not backed up

- Card images / thumbnails / set logos — plain files on disk (the `backend_data` volume in prod), not DB rows. `card_catalog.image_path` etc. are just path strings; restoring this dump onto a box missing those files leaves dangling references.
- `media`'s cover images *are* included: they're stored in Postgres (`covers` table, bytea) on purpose so this dump covers them.
- `auth-service`'s DB — not included (session/user-account data, easily rebuilt; revisit if that changes).
- Anything outside the target Postgres database (roles, other DBs, server-level config).
