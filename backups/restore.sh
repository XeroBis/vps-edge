#!/bin/bash
# Restore one app's DB from a backup.sh dump. DESTRUCTIVE: drops and recreates
# the target database before loading the dump.
#
# Usage:
#   ./restore.sh pokemon_cards [path/to/dump.sql.gz]
#   ./restore.sh workout [path/to/dump.sql.gz]
#   ./restore.sh media [path/to/dump.sql.gz]
#
# If no dump path is given, restores the most recent dump for that app in this
# directory (backups/<label>-*.sql.gz).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="${1:-}"
# Overridable for local testing, e.g.:
#   POKEMON_CARDS_DIR=/home/alan/dev/pokemon_cards POKEMON_CARDS_COMPOSE_FILE=docker-compose.yml \
#   ./restore.sh pokemon_cards

case "$APP" in
  pokemon_cards)
    APP_DIR="${POKEMON_CARDS_DIR:-$SCRIPT_DIR/../../pkm_cards}"
    COMPOSE_FILE="${POKEMON_CARDS_COMPOSE_FILE:-docker-compose.prod.yml}"
    DB_SERVICE="db"
    DB_USER="pokemon"
    DB_NAME="pokemon_cards"
    BACKEND_SERVICE="backend"
    ;;
  workout)
    APP_DIR="${WORKOUT_DIR:-$SCRIPT_DIR/../../site}"
    COMPOSE_FILE="${WORKOUT_COMPOSE_FILE:-docker-compose.prod.yml}"
    DB_SERVICE="postgres"
    DB_USER="workout"
    DB_NAME="workout"
    BACKEND_SERVICE="backend"
    ;;
  media)
    APP_DIR="${MEDIA_DIR:-$SCRIPT_DIR/../../media}"
    COMPOSE_FILE="${MEDIA_COMPOSE_FILE:-docker-compose.prod.yml}"
    DB_SERVICE="db"
    DB_USER="media"
    DB_NAME="media"
    BACKEND_SERVICE="backend"
    ;;
  *)
    echo "Usage: $0 {pokemon_cards|workout|media} [path/to/dump.sql.gz]" >&2
    exit 1
    ;;
esac

DUMP_FILE="${2:-}"
if [ -z "$DUMP_FILE" ]; then
  DUMP_FILE="$(ls -1t "$SCRIPT_DIR/${APP}"-*.sql.gz 2>/dev/null | head -n 1)"
  if [ -z "$DUMP_FILE" ]; then
    echo "No dump found for '$APP' in $SCRIPT_DIR and none given on the command line." >&2
    exit 1
  fi
fi
if [ ! -f "$DUMP_FILE" ]; then
  echo "Dump file not found: $DUMP_FILE" >&2
  exit 1
fi
DUMP_FILE="$(cd "$(dirname "$DUMP_FILE")" && pwd)/$(basename "$DUMP_FILE")"

echo "About to restore '$APP' database '$DB_NAME' from:"
echo "  $DUMP_FILE"
echo "This DROPS the current '$DB_NAME' database and replaces it entirely. This cannot be undone."
read -r -p "Type the app name ('$APP') to confirm: " CONFIRM
if [ "$CONFIRM" != "$APP" ]; then
  echo "Confirmation did not match, aborting."
  exit 1
fi

cd "$APP_DIR"

echo "Stopping $BACKEND_SERVICE to prevent new connections during restore..."
docker compose -f "$COMPOSE_FILE" stop "$BACKEND_SERVICE"

echo "Terminating existing connections to '$DB_NAME'..."
docker compose -f "$COMPOSE_FILE" exec -T "$DB_SERVICE" \
  psql -U "$DB_USER" -d postgres -c \
  "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$DB_NAME' AND pid <> pg_backend_pid();"

echo "Dropping and recreating '$DB_NAME'..."
docker compose -f "$COMPOSE_FILE" exec -T "$DB_SERVICE" \
  psql -U "$DB_USER" -d postgres -c "DROP DATABASE IF EXISTS $DB_NAME;"
docker compose -f "$COMPOSE_FILE" exec -T "$DB_SERVICE" \
  psql -U "$DB_USER" -d postgres -c "CREATE DATABASE $DB_NAME OWNER $DB_USER;"

echo "Loading dump..."
gunzip -c "$DUMP_FILE" | docker compose -f "$COMPOSE_FILE" exec -T "$DB_SERVICE" \
  psql -U "$DB_USER" -d "$DB_NAME"

echo "Restarting $BACKEND_SERVICE..."
docker compose -f "$COMPOSE_FILE" start "$BACKEND_SERVICE"

echo "Restore complete."
