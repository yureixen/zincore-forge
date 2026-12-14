#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

DEVICE="${1:?Usage: variant.sh <device> <variant>}"
VARIANT="${2:?Usage: variant.sh <device> <variant>}"

case "$VARIANT" in
    nsu) log "NSU (stock) variant — nothing to add" ;;
    ksu)
        log "KSU variant — applying BakaSU + SuSFS + NoMount (if enabled for this device)"
        bash "${SCRIPT_DIR}/ksu.sh" "$DEVICE"
        bash "${SCRIPT_DIR}/nomount.sh" "$DEVICE"
        ;;
    *) die "Unknown variant '$VARIANT' — expected nsu or ksu" ;;
esac

log "variant.sh done for variant: $VARIANT"
