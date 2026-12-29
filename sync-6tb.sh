#!/usr/bin/env bash
set -euo pipefail


DRY_RUN=0    # 1 = testing; 0 = real synchronisation

# Change to where your source SRC is mounted
SRC="/mnt/6TB-OCT2018"
# Change to where your destination DST is mounted
DST="/mnt/6TB-OCT2018-BU"

BACKUP_DIR="$DST/_deleted/$(date +%F_%H%M%S)"
LOCKFILE="/run/sync-6tb.lock"
# Change these to your own Source (SRC) and Destination (DST) partition UUIDs
SRC_UUID="be8d9bb6-8051-491e-8cb8-ef65c0b433eb"
DST_UUID="8936528b-e28c-463f-99b3-a4e4fcf1dd18"

log() {
    printf '%s [%s] %s\n' "$(date --iso-8601=seconds)" "$1" "$2"
}

# 1. Prevent overlapping runs
exec 9>"$LOCKFILE"
if ! flock -n 9; then
    log info "[SKIP] Another sync is already running."
    exit 0
fi

# 2. Verify BOTH drives are actively mounted
if ! mountpoint -q "$SRC" || ! mountpoint -q "$DST"; then
    log err "[ERROR] Mountpoint missing (SRC or DST not mounted). Aborting."
    exit 1
fi

# 3. Verify SRC is not unexpectedly empty
shopt -s nullglob dotglob
src_entries=("$SRC"/*)

if (( ${#src_entries[@]} == 0 )); then
    log err "[ERROR] $SRC appears empty. Aborting."
    exit 1
fi



# 3.5  Verify the CORRECT drives are mounted, and in the right places
actual_src_uuid=$(findmnt -n -o UUID --target "$SRC")
actual_dst_uuid=$(findmnt -n -o UUID --target "$DST")

if [[ "$actual_src_uuid" != "$SRC_UUID" ]]; then
    log err "[ERROR] Wrong filesystem mounted at $SRC: UUID=$actual_src_uuid"
    exit 1
fi

if [[ "$actual_dst_uuid" != "$DST_UUID" ]]; then
    log err "[ERROR] Wrong filesystem mounted at $DST: UUID=$actual_dst_uuid"
    exit 1
fi

if [[ "$actual_src_uuid" == "$actual_dst_uuid" ]]; then
    log err "[ERROR] SRC and DST are the same filesystem. Aborting."
    exit 1
fi

log info "[START] Syncing $SRC -> $DST"

# 4. Run rsync and stream its output straight into journald/rsyslog

RSYNC_OPTIONS=()

if (( DRY_RUN )); then
    RSYNC_OPTIONS+=(--dry-run)
fi

rsync -ahHv \
    "${RSYNC_OPTIONS[@]}" \
    --itemize-changes \
    --out-format='%i %l %n%L' \
    --stats \
    --delete-delay \
    --max-delete=0 \
    --backup \
    --backup-dir="$BACKUP_DIR" \
    --exclude='/lost+found' \
    --exclude='/_deleted' \
    "$SRC/" "$DST/" 2>&1 | logger -t sync-6tb -p user.info



# Do not remove old recovery snapshots during a dry run
if (( ! DRY_RUN )) && [ -d "$DST/_deleted" ]; then
    log info "[CLEANUP] Removing recovery snapshots older than 30 days."

    find "$DST/_deleted" \
        -mindepth 1 \
        -maxdepth 1 \
        -type d \
        -mtime +30 \
        -print \
        -exec rm -rf -- {} +
fi

log info "[DONE] Sync completed cleanly."
