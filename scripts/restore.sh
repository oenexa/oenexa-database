#!/usr/bin/env bash
# ==============================================================================
# OENEXA Database Restoration Script
# Verifies SHA-256 checksum & gzip integrity before restoring PostgreSQL custom
# dumps (.dump.gz/.sql.gz via gzip -dc | pg_restore) or MySQL dumps (.sql.gz).
# ==============================================================================
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: restore.sh [options] <target_database> <backup_file>
Options:
  --engine <postgres|mysql>   Database engine (default: postgres)
  --container <name>          Docker container name (default: oenexa-postgres or oenexa-exchange-db)
  --user <db_user>            Database user (default: postgres for postgres, root for mysql)
  --yes                       Skip interactive confirmation (for automated DR drills)
  --verify-only               Validate checksum and gzip integrity without modifying database
EOF
}

ENGINE="postgres"
CONTAINER=""
DB_USER=""
ASSUME_YES="false"
VERIFY_ONLY="false"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --engine) ENGINE="${2:?Missing value for --engine}"; shift 2 ;;
        --container) CONTAINER="${2:?Missing value for --container}"; shift 2 ;;
        --user) DB_USER="${2:?Missing value for --user}"; shift 2 ;;
        --yes) ASSUME_YES="true"; shift ;;
        --verify-only) VERIFY_ONLY="true"; shift ;;
        -h|--help) usage; exit 0 ;;
        --) shift; break ;;
        -*) echo "ERROR: Unknown option '$1'" >&2; usage >&2; exit 1 ;;
        *) break ;;
    esac
done

if [ "$#" -ne 2 ]; then
    usage >&2
    exit 1
fi

TARGET_DB="$1"
BACKUP_FILE="$2"

case "$ENGINE" in
    postgres)
        CONTAINER="${CONTAINER:-oenexa-postgres}"
        DB_USER="${DB_USER:-postgres}"
        ;;
    mysql)
        CONTAINER="${CONTAINER:-oenexa-exchange-db}"
        DB_USER="${DB_USER:-root}"
        ;;
    *)
        echo "ERROR: Unsupported engine '$ENGINE' (expected postgres or mysql)" >&2
        exit 1
        ;;
esac

if [ ! -f "$BACKUP_FILE" ] || [ ! -s "$BACKUP_FILE" ]; then
    echo "ERROR: Backup file '$BACKUP_FILE' does not exist or is empty." >&2
    exit 1
fi

if [ -f "${BACKUP_FILE}.sha256" ]; then
    echo ">>> Verifying SHA-256 checksum manifest (${BACKUP_FILE}.sha256)..."
    expected_hash=$(awk '{print $1}' "${BACKUP_FILE}.sha256")
    actual_hash=$(sha256sum "$BACKUP_FILE" | awk '{print $1}')
    if [ -z "$expected_hash" ] || [ "$expected_hash" != "$actual_hash" ]; then
        echo "ERROR: SHA-256 checksum mismatch for '$BACKUP_FILE'!" >&2
        exit 1
    fi
    echo "OK: SHA-256 verified ($actual_hash)"
fi

if [[ "$BACKUP_FILE" == *.gz ]]; then
    echo ">>> Verifying gzip archive integrity..."
    if ! gzip -t "$BACKUP_FILE"; then
        echo "ERROR: Corrupted gzip archive '$BACKUP_FILE'." >&2
        exit 1
    fi
    echo "OK: gzip integrity verified."
fi

if [ "$VERIFY_ONLY" = "true" ]; then
    echo "OK: --verify-only passed for '$BACKUP_FILE' (target: $ENGINE/$CONTAINER/$TARGET_DB)."
    exit 0
fi

echo ">>> Restoring '$BACKUP_FILE' into $ENGINE database '$TARGET_DB' on container '$CONTAINER'..."
if [ "$ASSUME_YES" != "true" ]; then
    read -r -p "WARNING: This will overwrite existing data in '$TARGET_DB'. Continue? (y/N): " confirm
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        echo "Restoration aborted by operator."
        exit 0
    fi
fi

if [ "$ENGINE" = "postgres" ]; then
    if [[ "$BACKUP_FILE" == *.gz ]]; then
        gzip -dc "$BACKUP_FILE" | docker exec -i "$CONTAINER" pg_restore -U "$DB_USER" -d "$TARGET_DB" --clean --if-exists --no-owner
    else
        docker exec -i "$CONTAINER" pg_restore -U "$DB_USER" -d "$TARGET_DB" --clean --if-exists --no-owner < "$BACKUP_FILE"
    fi
else
    if [[ "$BACKUP_FILE" == *.gz ]]; then
        gzip -dc "$BACKUP_FILE" | docker exec -i "$CONTAINER" sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -u "$1" "$2"' _ "$DB_USER" "$TARGET_DB"
    else
        docker exec -i "$CONTAINER" sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -u "$1" "$2"' _ "$DB_USER" "$TARGET_DB" < "$BACKUP_FILE"
    fi
fi

echo "OK: Database '$TARGET_DB' restored cleanly from '$BACKUP_FILE'."
