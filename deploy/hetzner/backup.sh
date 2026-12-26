#!/usr/bin/env bash
# Nightly database backup, run by the vicinity-backup systemd timer (03:00 UTC, after the
# server's other backups). Writes to /opt/vicinity/backups and only gives a dump its final
# name once pg_restore can read it. Old dumps are NOT pruned: clear them out by hand.
#
# Off-server copies: set RCLONE_REMOTE in backup.env (e.g. "r2:vicinity-backups"). Use a PRIVATE
# bucket: the app's media bucket is publicly readable and must never hold database dumps.
set -euo pipefail
umask 077 # personal data: root only
cd /opt/vicinity
mkdir -p backups
if [ -f backup.env ]; then . ./backup.env; fi

out="backups/vicinity-$(date -u +%Y%m%dT%H%M%SZ).dump"
docker compose exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > "$out.part"
docker compose exec -T db pg_restore --list < "$out.part" > /dev/null
mv "$out.part" "$out"
echo "$(date -u +%FT%TZ) $out $(du -h "$out" | cut -f1)"
if [ -n "${RCLONE_REMOTE:-}" ]; then rclone copy "$out" "$RCLONE_REMOTE/" --quiet; fi
