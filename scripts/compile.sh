#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

DEVICE="${1:?Usage: compile.sh <device> <variant>}"
VARIANT="${2:?Usage: compile.sh <device> <variant>}"
DEVICE_JSON="devices/${DEVICE}.json"
OUT_DIR="out"
WORKDIR="$(pwd)"

DEFCONFIG=$(read_field defconfig)
KERNEL_ARCH=$(read_field arch)
AK3_REPO=$(read_field ak3_repo)
AK3_BRANCH=$(read_field ak3_branch)
KERNEL_NAME=$(read_field kernel_name)
CODENAME=$(read_field codename)
CODENAME="${CODENAME:-$DEVICE}"

# Optional per-device fields
KERNEL_IMAGE=$(read_field kernel_image)
MKDTBOIMG=$(read_field mkdtboimg)
DTBO_CFG=$(read_field dtbo_cfg)
DTBO_DIR=$(read_field dtbo_dir)
DTB_CFG=$(read_field dtb_cfg)
DTB_DIR=$(read_field dtb_dir)

: "${DEFCONFIG:?defconfig missing in $DEVICE_JSON}"
: "${AK3_REPO:?ak3_repo missing in $DEVICE_JSON}"
: "${AK3_BRANCH:?ak3_branch missing in $DEVICE_JSON}"
: "${KERNEL_NAME:?kernel_name missing in $DEVICE_JSON}"

log "Building $DEVICE ($VARIANT) — defconfig: $DEFCONFIG"

# AnyKernel3
AK3_DIR="${WORKDIR}/AnyKernel3"
rm -rf "$AK3_DIR"
clone_with_retry "$AK3_REPO" "$AK3_BRANCH" "$AK3_DIR"

# Base defconfig
mkdir -p "$OUT_DIR"
LLVM_TOOLS="LD=ld.lld AR=llvm-ar NM=llvm-nm OBJCOPY=llvm-objcopy OBJDUMP=llvm-objdump STRIP=llvm-strip ld-name=lld EXTRAVERSION="
make O="$OUT_DIR" ARCH="$KERNEL_ARCH" $LLVM_TOOLS $DEFCONFIG

# Full kernel name control from builder
./scripts/config --file "${OUT_DIR}/.config" --set-str CONFIG_LOCALVERSION "-${KERNEL_NAME}-${VARIANT}-zincore"

# Generic insurance: disable git-dirty auto-suffix
export LOCALVERSION=
./scripts/config --file "${OUT_DIR}/.config" --disable CONFIG_LOCALVERSION_AUTO
./scripts/config --file "${OUT_DIR}/.config" --disable CONFIG_LOCALVERSION_SHA

# Merge config fragments written by variant.sh into out/.config
FRAGMENT_DIR="zincore_fragments"
if [ -d "$FRAGMENT_DIR" ]; then
    for FRAGMENT in "$FRAGMENT_DIR"/*.config; do
        [ -s "$FRAGMENT" ] || continue
        log "Merging fragment: $FRAGMENT"
        ./scripts/config --file "${OUT_DIR}/.config" $(cat "$FRAGMENT")
    done
fi

# Resolve dependencies after all fragment toggles
make O="$OUT_DIR" ARCH="$KERNEL_ARCH" $LLVM_TOOLS olddefconfig

# NoMount must survive olddefconfig
if [ -L fs/nomount ] && ! grep -q "^CONFIG_NOMOUNT=y" "${OUT_DIR}/.config"; then
    die "NoMount is integrated but CONFIG_NOMOUNT=y is missing from the final .config"
fi

# Save final .config as a debug artifact
cp "${OUT_DIR}/.config" "${WORKDIR}/${DEVICE}-${VARIANT}-config"

# ccache
if command -v ccache >/dev/null 2>&1; then
    export CCACHE_DIR="${CCACHE_DIR:-${HOME}/.ccache}"
    export CCACHE_MAXSIZE="${CCACHE_MAXSIZE:-2G}"
    export CCACHE_COMPRESS=1
    log "ccache enabled — dir: $CCACHE_DIR, max size: $CCACHE_MAXSIZE"
    CC_WRAPPED="ccache clang"
else
    warn "ccache not found on PATH — building without a compiler cache"
    CC_WRAPPED="clang"
fi

# KCFLAGS: legacy-kernel / modern-clang compatibility shims
# -Wno-error=incompatible-function-pointer-types: required on onclite (4.9) for BakaSU's selinux_hide setprocattr; do not remove.
export KCFLAGS="-O2 -Wno-error=implicit-function-declaration -Wno-error=implicit-int -Wno-error=int-conversion -Wno-error=incompatible-pointer-types -Wno-error=incompatible-function-pointer-types"

BUILD_LOG="${WORKDIR}/${DEVICE}-${VARIANT}-build.log"
log "Compiling (log: $BUILD_LOG)"
make -j"$(nproc)" O="$OUT_DIR" ARCH="$KERNEL_ARCH" CC="$CC_WRAPPED" $LLVM_TOOLS KCFLAGS="$KCFLAGS" 2>&1 | tee "$BUILD_LOG"

# Fail loudly if the kernel image was never produced, even if make "succeeded"
IMAGE_PATH="${OUT_DIR}/arch/${KERNEL_ARCH}/boot/Image.gz-dtb"
[ -f "$IMAGE_PATH" ] || IMAGE_PATH="${OUT_DIR}/arch/${KERNEL_ARCH}/boot/Image.gz"
[ -f "$IMAGE_PATH" ] || IMAGE_PATH="${OUT_DIR}/arch/${KERNEL_ARCH}/boot/Image"
# Optional override: force a specific image (e.g. "Image" when the source packages the raw Image)
[ -z "$KERNEL_IMAGE" ] || IMAGE_PATH="${OUT_DIR}/arch/${KERNEL_ARCH}/boot/${KERNEL_IMAGE}"

if [ ! -f "$IMAGE_PATH" ]; then
    die "No kernel image found at expected paths under ${OUT_DIR}/arch/${KERNEL_ARCH}/boot/ — build did not actually produce output, check $BUILD_LOG"
fi
log "Kernel image: $IMAGE_PATH"

if [ "$VARIANT" = "ksu" ]; then
    grep -oE "BakaSU version name: [^ ]+" "$BUILD_LOG" | head -1 | sed -E 's/^BakaSU version name: //' > "${WORKDIR}/${DEVICE}-bakasu-version.txt" || true
    grep -oE "Supported Managers: .*" "$BUILD_LOG" | head -1 | sed -E 's/^Supported Managers: //; s/ +$//' > "${WORKDIR}/${DEVICE}-bakasu-managers.txt" || true
    [ -s "${WORKDIR}/${DEVICE}-bakasu-version.txt" ] || die "KSU build finished but no BakaSU version string was found in $BUILD_LOG, the version grep may be out of date"
    [ -s "${WORKDIR}/${DEVICE}-bakasu-managers.txt" ] || die "KSU build finished but no supported manager list was found in $BUILD_LOG, the grep may be out of date"
fi

cp "$IMAGE_PATH" "$AK3_DIR/"

# Auto-detect + package whatever boot-related artifacts
BOOT_DIR="${OUT_DIR}/arch/${KERNEL_ARCH}/boot"

for f in dtbo.img dtb.img; do
    if [ -f "${BOOT_DIR}/${f}" ]; then
        cp "${BOOT_DIR}/${f}" "$AK3_DIR/${f%.img}"
        log "${f} included (auto-detected)"
    else
        log "${f} not produced by this build, skipping (not an error)"
    fi
done

# Optional: build dtbo / dtb images with the source's own mkdtboimg.py (Exynos / Samsung sources)
if [ -n "$DTBO_CFG" ]; then
    : "${MKDTBOIMG:?mkdtboimg missing in $DEVICE_JSON (required with dtbo_cfg)}"
    : "${DTBO_DIR:?dtbo_dir missing in $DEVICE_JSON (required with dtbo_cfg)}"
    python3 "$MKDTBOIMG" cfg_create "${AK3_DIR}/dtbo.img" "$DTBO_CFG" -d "${OUT_DIR}/${DTBO_DIR}"
    log "dtbo.img built from ${DTBO_CFG}"
fi
if [ -n "$DTB_CFG" ]; then
    : "${MKDTBOIMG:?mkdtboimg missing in $DEVICE_JSON (required with dtb_cfg)}"
    : "${DTB_DIR:?dtb_dir missing in $DEVICE_JSON (required with dtb_cfg)}"
    python3 "$MKDTBOIMG" cfg_create "${AK3_DIR}/dtb" "$DTB_CFG" --dtb-dir "${OUT_DIR}/${DTB_DIR}"
    log "dtb built from ${DTB_CFG}"
fi

DATE_TAG=$(date +%Y%m%d-%H%M)
ZIP_NAME="${KERNEL_NAME}-${CODENAME}-${VARIANT}-${DATE_TAG}.zip"

pushd "$AK3_DIR" >/dev/null
mkdir -p "${WORKDIR}/dist"
zip -r9 "${WORKDIR}/dist/${ZIP_NAME}" . -x ".git/*" -x "*.zip"
popd >/dev/null

log "Packaged: ${ZIP_NAME}"
log "Debug artifacts: ${DEVICE}-${VARIANT}-build.log, ${DEVICE}-${VARIANT}-config"
log "compile.sh done"
