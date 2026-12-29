#!/usr/bin/env bash
# Zero-mock verification tests for OENEXA backup.sh and restore.sh guardrails.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "=== 1. Bash syntax validation ==="
bash -n "$SCRIPT_DIR/backup.sh"
bash -n "$SCRIPT_DIR/restore.sh"
bash -n "$SCRIPT_DIR/healthcheck.sh"

echo "=== 2. Reject invalid backup target ==="
if bash "$SCRIPT_DIR/backup.sh" invalid-target >/dev/null 2>&1; then
    echo "FAIL: backup.sh accepted invalid target" >&2
    exit 1
fi

echo "=== 3. Verify valid gzip + SHA-256 passes restore --verify-only ==="
SAMPLE="$TMP_DIR/sample.dump.gz"
printf 'PGDMP-TEST-PAYLOAD\n' | gzip -c > "$SAMPLE"
sha256sum "$SAMPLE" > "${SAMPLE}.sha256"
bash "$SCRIPT_DIR/restore.sh" --verify-only --engine postgres --container oenexa-pay-db oenexa_pay "$SAMPLE"

echo "=== 4. Reject tampered SHA-256 checksum ==="
printf '0000000000000000000000000000000000000000000000000000000000000000  %s\n' "$SAMPLE" > "${SAMPLE}.sha256"
if bash "$SCRIPT_DIR/restore.sh" --verify-only oenexa_pay "$SAMPLE" >/dev/null 2>&1; then
    echo "FAIL: restore.sh accepted mismatched SHA-256 checksum" >&2
    exit 1
fi

echo "=== 5. Reject corrupted gzip archive ==="
CORRUPT="$TMP_DIR/corrupt.sql.gz"
printf 'not-a-valid-gzip-stream' > "$CORRUPT"
sha256sum "$CORRUPT" > "${CORRUPT}.sha256"
if bash "$SCRIPT_DIR/restore.sh" --verify-only --engine mysql oenexa_exchange_db "$CORRUPT" >/dev/null 2>&1; then
    echo "FAIL: restore.sh accepted corrupted gzip archive" >&2
    exit 1
fi

echo "=== 6. Reject empty backup file ==="
EMPTY="$TMP_DIR/empty.dump.gz"
: > "$EMPTY"
if bash "$SCRIPT_DIR/restore.sh" --verify-only oenexa_pay "$EMPTY" >/dev/null 2>&1; then
    echo "FAIL: restore.sh accepted empty backup file" >&2
    exit 1
fi

echo "ALL backup/restore guardrail tests PASSED."
