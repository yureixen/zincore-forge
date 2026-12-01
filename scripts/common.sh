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
    local field="$1"

    : "${DEVICE:?read_field: DEVICE is not set}"
    : "${DEVICE_JSON:?read_field: DEVICE_JSON is not set}"

    if [[ ! -f "$DEVICE_JSON" ]]; then
        die "read_field: device config not found at $DEVICE_JSON"
    fi

    python3 -c "
import json, sys
try:
    d = json.load(open('$DEVICE_JSON'))['$DEVICE']
except FileNotFoundError:
    sys.exit('read_field: $DEVICE_JSON not found')
except KeyError:
    sys.exit(\"read_field: device '$DEVICE' not found in $DEVICE_JSON\")
except json.JSONDecodeError as e:
    sys.exit(f'read_field: invalid JSON in $DEVICE_JSON: {e}')
print(d.get('$field', ''))
"
}

# config fragment writer
fragment_add() {
    local fragment_file="$1"
    local directive="$2"
    mkdir -p "$(dirname "$fragment_file")"
    echo "$directive" >> "$fragment_file"
}

# resilient fetch
retry_fetch() {
    local url="$1"
    local out="$2"
    local attempts="${3:-3}"
    local n=1

    while (( n <= attempts )); do
        if curl -fsSL --connect-timeout 15 "$url" -o "$out"; then
            return 0
        fi
        warn "fetch failed (attempt $n/$attempts): $url"
        n=$((n + 1))
        if (( n <= attempts )); then
            sleep 5
        fi
    done

    die "failed to fetch after $attempts attempts: $url"
}

# run a command up to <attempts> times, RETRY_DELAY seconds apart
retry() {
    local attempts="$1"; shift
    local n=1
    until "$@"; do
        if (( n >= attempts )); then
            return 1
        fi
        warn "attempt ${n}/${attempts} failed: $*"
        n=$((n + 1))
        sleep "${RETRY_DELAY:-5}"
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
