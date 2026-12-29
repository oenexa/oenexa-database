#!/usr/bin/env bash
# ==============================================================================
# OENEXA Automated Multi-Service Database & Chain Backup Script
# Supports isolated production containers (oenexa-pay-db, oenexa-exchange-db,
# oenexa-node) as well as unified oenexa-postgres when present.
# Produces verified compressed archives with SHA-256 checksum manifests.
# ==============================================================================
set -euo pipefail
umask 077

BACKUP_ROOT="${BACKUP_DIR:-/opt/oenexa/backups}"
TIMESTAMP="${BACKUP_TIMESTAMP:-$(date -u +"%Y%m%dT%H%M%SZ")}"
RETENTION_DAYS="${RETENTION_DAYS:-14}"
TARGET="${1:-all}"

case "$TARGET" in
    all|postgres|pay|exchange|node) ;;
    -h|--help)
        echo "Usage: $0 [all|postgres|pay|exchange|node]"
        exit 0
        ;;
    *)
        echo "ERROR: Unsupported backup target '$TARGET' (expected: all|postgres|pay|exchange|node)" >&2
        exit 1
        ;;
esac

mkdir -p "$BACKUP_ROOT/postgres" "$BACKUP_ROOT/mysql" "$BACKUP_ROOT/node"

FAILURES=0
COMPLETED=0

container_running() {
    docker ps --format '{{.Names}}' 2>/dev/null | grep -Fxq "$1"
}

finalize_gzip_artifact() {
    local tmp_file="$1"
    local final_file="$2"
    if [ ! -s "$tmp_file" ]; then
        rm -f "$tmp_file"
        echo "ERROR: Backup produced empty file for $final_file" >&2
        return 1
    fi
    if ! gzip -t "$tmp_file"; then
        rm -f "$tmp_file"
        echo "ERROR: Backup failed gzip integrity test for $final_file" >&2
        return 1
    fi
    mv -f "$tmp_file" "$final_file"
    sha256sum "$final_file" > "${final_file}.sha256"
    local size
    size=$(du -h "$final_file" | cut -f1)
    echo "OK: Verified backup $final_file ($size)"
}

backup_pg_db() {
    local container="$1"
    local pg_user="$2"
    local db="$3"
    local out="$BACKUP_ROOT/postgres/${container}_${db}_${TIMESTAMP}.dump.gz"
    local tmp="${out}.tmp"
    echo ">>> Backing up PostgreSQL [$container/$db]..."
    if docker exec "$container" pg_dump -U "$pg_user" -Fc "$db" | gzip -c > "$tmp" \
        && finalize_gzip_artifact "$tmp" "$out"; then
        COMPLETED=$((COMPLETED + 1))
    else
        rm -f "$tmp"
        echo "ERROR: PostgreSQL backup failed for $container/$db" >&2
        FAILURES=$((FAILURES + 1))
    fi
}

backup_mysql_db() {
    local container="$1"
    local db="$2"
    local out="$BACKUP_ROOT/mysql/${container}_${db}_${TIMESTAMP}.sql.gz"
    local tmp="${out}.tmp"
    echo ">>> Backing up MySQL [$container/$db]..."
    if docker exec "$container" sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysqldump --single-transaction --routines --triggers --quick -u root "$1"' _ "$db" \
        | gzip -c > "$tmp" \
        && finalize_gzip_artifact "$tmp" "$out"; then
        COMPLETED=$((COMPLETED + 1))
    else
        rm -f "$tmp"
        echo "ERROR: MySQL backup failed for $container/$db" >&2
        FAILURES=$((FAILURES + 1))
    fi
}

backup_node_chain() {
    local container="${NODE_CONTAINER:-oenexa-node}"
    local out="$BACKUP_ROOT/node/${container}_${TIMESTAMP}.tar.gz"
    local tmp="${out}.tmp"
    echo ">>> Backing up OENEXA Node LevelDB state [$container]..."
    if docker exec "$container" /oenexa-node db backup --datadir /data --out /tmp/onxc-backup.tar.gz >/dev/null 2>&1 \
        && docker cp "$container:/tmp/onxc-backup.tar.gz" "$tmp" \
        && docker exec "$container" rm -f /tmp/onxc-backup.tar.gz >/dev/null 2>&1 \
        && finalize_gzip_artifact "$tmp" "$out"; then
        COMPLETED=$((COMPLETED + 1))
    else
        rm -f "$tmp"
        echo "ERROR: Node backup failed for $container" >&2
        FAILURES=$((FAILURES + 1))
    fi
}

if [[ "$TARGET" == "all" || "$TARGET" == "postgres" ]] && container_running "${POSTGRES_CONTAINER:-oenexa-postgres}"; then
    for db in oenexa_identity_db oenexa_wallet_db oenexa_pay_db oenexa_exchange_db \
              oenexa_liquidity_db oenexa_ai_db oenexa_market_data_db oenexa_validator_db oengo_commerce_db; do
        backup_pg_db "${POSTGRES_CONTAINER:-oenexa-postgres}" "${POSTGRES_USER:-postgres}" "$db"
    done
fi

if [[ "$TARGET" == "all" || "$TARGET" == "pay" ]] && container_running "${PAY_DB_CONTAINER:-oenexa-pay-db}"; then
    pay_user=$(docker exec "${PAY_DB_CONTAINER:-oenexa-pay-db}" sh -c 'printf "%s" "${POSTGRES_USER:-postgres}"')
    pay_db=$(docker exec "${PAY_DB_CONTAINER:-oenexa-pay-db}" sh -c 'printf "%s" "${POSTGRES_DB:-oenexa_pay}"')
    backup_pg_db "${PAY_DB_CONTAINER:-oenexa-pay-db}" "$pay_user" "$pay_db"
fi

if [[ "$TARGET" == "all" || "$TARGET" == "exchange" ]] && container_running "${EXCHANGE_DB_CONTAINER:-oenexa-exchange-db}"; then
    ex_db=$(docker exec "${EXCHANGE_DB_CONTAINER:-oenexa-exchange-db}" sh -c 'printf "%s" "${MYSQL_DATABASE:-oenexa_exchange_db}"')
    backup_mysql_db "${EXCHANGE_DB_CONTAINER:-oenexa-exchange-db}" "$ex_db"
fi

if [[ "$TARGET" == "all" || "$TARGET" == "node" ]] && container_running "${NODE_CONTAINER:-oenexa-node}"; then
    backup_node_chain
fi

if [ "$COMPLETED" -eq 0 ] && [ "$FAILURES" -eq 0 ]; then
    echo "ERROR: No running target containers matched '$TARGET'." >&2
    exit 1
fi

if [ "$FAILURES" -gt 0 ]; then
    echo "ERROR: $FAILURES backup(s) failed ($COMPLETED succeeded)." >&2
    exit 1
fi

echo ">>> Pruning verified backups older than $RETENTION_DAYS days..."
find "$BACKUP_ROOT" -type f \( -name "*.gz" -o -name "*.sha256" \) -mtime +"$RETENTION_DAYS" -delete
echo ">>> Completed $COMPLETED verified backup(s) cleanly."
