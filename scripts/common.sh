#!/usr/bin/env bash
# scripts/common.sh

set -euo pipefail

# Guard: refuse to run this file directly, it only makes sense sourced.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    echo "✗ common.sh is a library — source it from another script, don't run it directly." >&2
    exit 1
fi

# logging helpers
log()  { echo "→ $*"; }
warn() { echo "⚠ $*" >&2; }
die()  { echo "✗ $*" >&2; exit 1; }

# device JSON field reader
read_field() {
    : "${DEVICE:?read_field: DEVICE is not set}"
    : "${DEVICE_JSON:?read_field: DEVICE_JSON is not set}"
    [[ -f "$DEVICE_JSON" ]] || die "read_field: device config not found at $DEVICE_JSON"

    jq -e --arg d "$DEVICE" 'has($d)' "$DEVICE_JSON" >/dev/null \
        || die "read_field: device '$DEVICE' not found in $DEVICE_JSON, or the file is not valid JSON"
    jq -r --arg d "$DEVICE" --arg f "$1" '.[$d][$f] // empty' "$DEVICE_JSON"
}

# config fragment writer
fragment_add() {
    local fragment_file="$1"
    local directive="$2"
    mkdir -p "$(dirname "$fragment_file")"
    echo "$directive" >> "$fragment_file"
}

# run a command up to <attempts> times, 5 seconds apart
retry() {
    local attempts="$1"; shift
    local n=1
    until "$@"; do
        if (( n >= attempts )); then
            return 1
        fi
        warn "attempt ${n}/${attempts} failed: $*"
        n=$((n + 1))
        sleep 5
    done
}

# shallow clone with retry; wipes a half-finished clone before each attempt
_clone_once() { rm -rf "$3"; git clone --quiet --depth 1 -b "$2" "$1" "$3"; }
clone_with_retry() {
    retry 3 _clone_once "$1" "$2" "$3" || die "failed to clone $1 ($2) after 3 attempts"
}

# fetch one pinned commit into <dest>
fetch_pinned() {
    local url="$1" pin="$2" dest="$3"
    rm -rf "$dest"
    git init --quiet "$dest"
    git -C "$dest" remote add origin "$url"
    retry 3 git -C "$dest" fetch --quiet --depth 1 origin "$pin" || die "failed to fetch pin ${pin} from ${url}"
    git -C "$dest" checkout --quiet FETCH_HEAD
    [ "$(git -C "$dest" rev-parse HEAD)" = "$pin" ] || die "${url} is not at the pinned commit ${pin}, the pin must be a full 40-character SHA"
}

# kernel version preflight check
verify_kernel_version() {
    local expected="$1"
    local actual

    if [[ ! -f "Makefile" ]]; then
        die "verify_kernel_version: no Makefile in $(pwd) — run this from the kernel source root"
    fi

    actual=$(head -n 5 Makefile | grep -E '^(VERSION|PATCHLEVEL) =' | awk '{print $3}' | paste -sd '.')

    if [[ -z "$actual" ]]; then
        die "verify_kernel_version: could not determine kernel version from Makefile"
    fi

    if [[ "$actual" != "$expected" ]]; then
        die "kernel_version mismatch — device JSON says '$expected', but the checked-out kernel's Makefile reports '$actual'. Fix devices/*.json before continuing."
    fi

    log "kernel_version verified: $actual"
}
