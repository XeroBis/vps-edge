#!/bin/bash
# Weekly Postgres backup for pokemon_cards, workout and media, run from the host crontab.
# Dumps each app's DB via its own docker-compose.prod.yml (so container names never
# need to be hardcoded), keeps a rolling last-7 per app on disk, and emails the
# dumps as attachments in one message via msmtp.
#
# Dumps stay on disk in backups/ regardless of size. A dump is only attached to the
# email if it's under MAX_ATTACH_BYTES — Gmail rejects messages over ~25MB, and a
# base64'd attachment runs ~37% bigger than the file, so anything larger just gets
# noted (path + size) in the email body instead of attached. Hit this the hard way
# when pokemon_cards' dump grew from 3MB to 83MB and every weekly email started
# silently failing at the SMTP TLS write.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_DIR="$SCRIPT_DIR"
TIMESTAMP="$(date +%Y%m%d)"
RECIPIENT="alanbignon2@gmail.com"
MAX_ATTACH_BYTES="${MAX_ATTACH_BYTES:-20971520}" # 20MB
# Overridable for local testing, e.g.:
#   POKEMON_CARDS_DIR=/home/alan/dev/pokemon_cards POKEMON_CARDS_COMPOSE_FILE=docker-compose.yml \
#   WORKOUT_DIR=/home/alan/dev/workout WORKOUT_COMPOSE_FILE=docker-compose.dev.yml \
#   MEDIA_DIR=/home/alan/dev/media MEDIA_COMPOSE_FILE=docker-compose.yml \
#   ./backup.sh
POKEMON_CARDS_DIR="${POKEMON_CARDS_DIR:-$SCRIPT_DIR/../../pkm_cards}"
POKEMON_CARDS_COMPOSE_FILE="${POKEMON_CARDS_COMPOSE_FILE:-docker-compose.prod.yml}"
WORKOUT_DIR="${WORKOUT_DIR:-$SCRIPT_DIR/../../site}"
WORKOUT_COMPOSE_FILE="${WORKOUT_COMPOSE_FILE:-docker-compose.prod.yml}"
MEDIA_DIR="${MEDIA_DIR:-$SCRIPT_DIR/../../media}"
MEDIA_COMPOSE_FILE="${MEDIA_COMPOSE_FILE:-docker-compose.prod.yml}"

dump_app() {
  local app_dir="$1" compose_file="$2" db_service="$3" db_user="$4" db_name="$5" label="$6"
  local out="$BACKUP_DIR/${label}-${TIMESTAMP}.sql.gz"

  (cd "$app_dir" && docker compose -f "$compose_file" exec -T "$db_service" \
    pg_dump -U "$db_user" "$db_name") | gzip > "$out"

  # keep only the newest 7 dumps for this app
  ls -1t "$BACKUP_DIR/${label}"-*.sql.gz | tail -n +8 | xargs -r rm --

  echo "$out"
}

# card_catalog.image_embedding / image_embedding_fr (512-dim CLIP arrays, see
# pokemon_cards/backend/models.py) are what blow this dump up (3MB -> 83MB as the
# catalog got backfilled with embeddings). Every other column/row is kept as-is --
# only those two get nulled. card_catalog can't just be excluded wholesale
# (--exclude-table-data): cards/decks/collection_history/shopping_list_cards/etc all
# have FKs into it, so dropping its rows breaks restoring a user's actual collection.
#
# Dumped in pg_dump's pre-data/data/post-data sections so the hand-built card_catalog
# COPY lands in the data section, before post-data adds the FK constraints from those
# other tables -- appending it after a normal full dump would fail that FK check on
# restore, since the referencing rows would already be loaded with no card_catalog
# rows yet to point at.
#
# NOTE: column list below must be updated if card_catalog's schema changes.
dump_pokemon_cards() {
  local app_dir="$1" compose_file="$2" db_service="$3" db_user="$4" db_name="$5"
  local label="pokemon_cards"
  local out="$BACKUP_DIR/${label}-${TIMESTAMP}.sql.gz"
  local catalog_cols="id,name,display_name,series,set_name,set_name_fr,set_code,card_number,image_path,image_embedding,supertype,source_url,rarity,card_count,release_date,image_path_fr,image_embedding_fr,created_at"
  local catalog_cols_nulled="id,name,display_name,series,set_name,set_name_fr,set_code,card_number,image_path,NULL::double precision[] AS image_embedding,supertype,source_url,rarity,card_count,release_date,image_path_fr,NULL::double precision[] AS image_embedding_fr,created_at"

  (
    cd "$app_dir"
    docker compose -f "$compose_file" exec -T "$db_service" \
      pg_dump -U "$db_user" --section=pre-data "$db_name"
    docker compose -f "$compose_file" exec -T "$db_service" \
      pg_dump -U "$db_user" --section=data --exclude-table-data=card_catalog "$db_name"
    echo "COPY public.card_catalog ($catalog_cols) FROM stdin;"
    docker compose -f "$compose_file" exec -T "$db_service" \
      psql -U "$db_user" -d "$db_name" -c "\copy (SELECT $catalog_cols_nulled FROM public.card_catalog) TO STDOUT"
    echo '\.'
    docker compose -f "$compose_file" exec -T "$db_service" \
      pg_dump -U "$db_user" --section=post-data "$db_name"
  ) | gzip > "$out"

  ls -1t "$BACKUP_DIR/${label}"-*.sql.gz | tail -n +8 | xargs -r rm --

  echo "$out"
}

POKEMON_DUMP="$(dump_pokemon_cards "$POKEMON_CARDS_DIR" "$POKEMON_CARDS_COMPOSE_FILE" db pokemon pokemon_cards)"
WORKOUT_DUMP="$(dump_app "$WORKOUT_DIR" "$WORKOUT_COMPOSE_FILE" postgres workout workout workout)"
# media keeps its cover images in Postgres (bytea) precisely so this dump covers them.
MEDIA_DUMP="$(dump_app "$MEDIA_DIR" "$MEDIA_COMPOSE_FILE" db media media media)"

# Emits a MIME attachment part for $1 if it's under MAX_ATTACH_BYTES, else nothing.
# Appends a status line ("attached" / "too large, left on disk") to the $BODY_NOTES file.
attach_or_note() {
  local dump="$1" size
  size="$(stat -c %s "$dump")"
  if [ "$size" -le "$MAX_ATTACH_BYTES" ]; then
    echo "- $(basename "$dump") ($size bytes): attached" >> "$BODY_NOTES"
    printf -- '--BOUNDARY\nContent-Type: application/gzip\nContent-Disposition: attachment; filename="%s"\nContent-Transfer-Encoding: base64\n\n%s\n\n' \
      "$(basename "$dump")" "$(base64 "$dump")"
  else
    echo "- $(basename "$dump") ($size bytes): too large to email, left on disk at $dump" >> "$BODY_NOTES"
  fi
}

BODY_NOTES="$(mktemp)"
trap 'rm -f "$BODY_NOTES"' EXIT

ATTACHMENTS="$(attach_or_note "$POKEMON_DUMP"; attach_or_note "$WORKOUT_DUMP"; attach_or_note "$MEDIA_DUMP")"

msmtp -a default "$RECIPIENT" <<EOF
From: $RECIPIENT
To: $RECIPIENT
Subject: Weekly DB backup - $TIMESTAMP
MIME-Version: 1.0
Content-Type: multipart/mixed; boundary="BOUNDARY"

--BOUNDARY
Content-Type: text/plain

Weekly backup for $TIMESTAMP:

$(cat "$BODY_NOTES")

$ATTACHMENTS
--BOUNDARY--
EOF
