#!/bin/sh
# Encrypts and uploads the dumps, then removes backups older than 14 days. The
# removal only follows a good upload, so failures never empty the folder.
set -eu
export RCLONE_CONFIG_BACKUP_TYPE=crypt
export RCLONE_CONFIG_BACKUP_REMOTE="store:$BUCKET/backups/appdb"
export RCLONE_CONFIG_BACKUP_FILENAME_ENCRYPTION=off
export RCLONE_CONFIG_BACKUP_DIRECTORY_NAME_ENCRYPTION=false
RCLONE_CONFIG_BACKUP_PASSWORD=$(printf %s "$BACKUP_KEY" | rclone obscure -)
export RCLONE_CONFIG_BACKUP_PASSWORD
rclone copy /work backup: --include '/20*/**'
rclone check /work backup: --include '/20*/**' --one-way --download
rclone delete backup: --min-age 14d
echo "kept: $(rclone lsf backup: --dirs-only | tr '\n' ' ')"
