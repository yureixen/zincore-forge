#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

DEVICE="${1:?Usage: nomount.sh <device>}"
DEVICE_JSON="devices/${DEVICE}.json"

NOMOUNT_ENABLED=$(read_field nomount)
if [ "${NOMOUNT_ENABLED,,}" != "true" ]; then
    log "NoMount not enabled for ${DEVICE}, skipping"
    exit 0
fi

: "${NOMOUNT_REPO_URL:?NOMOUNT_REPO_URL not set — source config.env first}"
: "${NOMOUNT_REPO_PIN:?NOMOUNT_REPO_PIN not set — source config.env first}"

WORKDIR="$(pwd)"
# setup.sh works on <kernel root>/NoMount itself, so the pinned clone must live at this exact path
NM_SRC="${WORKDIR}/NoMount"

log "Fetching NoMount (pinned to ${NOMOUNT_REPO_PIN})"
fetch_pinned "$NOMOUNT_REPO_URL" "$NOMOUNT_REPO_PIN" "$NM_SRC"
bash "${NM_SRC}/kernel/setup.sh" "$NOMOUNT_REPO_PIN"

[ -L fs/nomount ] || die "fs/nomount symlink missing after NoMount setup"
grep -q 'obj-$(CONFIG_NOMOUNT) += nomount/' fs/Makefile || die "NoMount line missing from fs/Makefile"
grep -q 'source "fs/nomount/Kconfig"' fs/Kconfig || die "NoMount Kconfig not linked into fs/Kconfig"

VERSION_FILE="${WORKDIR}/${DEVICE}-nomount-version.txt"
grep -oE '#define NOMOUNT_BASE_VERSION "[^"]+"' fs/nomount/nomount.h | head -1 | sed -E 's/.*"([^"]+)"/\1/' > "$VERSION_FILE" || true
[ -s "$VERSION_FILE" ] || die "NOMOUNT_BASE_VERSION not found in fs/nomount/nomount.h, the NoMount layout may have changed"

fragment_add "zincore_fragments/nomount.config" "-e CONFIG_NOMOUNT"
log "NoMount integrated, version $(cat "$VERSION_FILE")"
