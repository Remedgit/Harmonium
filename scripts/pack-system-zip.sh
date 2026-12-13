#!/usr/bin/env bash
# Package HarmonyOS system images + rich manifest.json (v2) + optional aot.bin
# into a single ZIP64 bundle for Haritong.
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <images-dir> [output.zip] [package-name] [device-type:phone|2in1|tablet] [harmony-version] [rom-info] [aot-libs-count]" >&2
  exit 1
fi

SRC_DIR="$1"
OUT_ZIP="${2:-${SRC_DIR%/}/HarmonyOS-Haritong.zip}"
PKG_NAME="${3:-HarmonyOS 7.0.0.130 (手机)}"
DEVICE_TYPE="${4:-phone}"
HARMONY_VER="${5:-7.0.0.130}"
ROM_INFO="${6:-DevEco Studio Emulator (${DEVICE_TYPE})}"
AOT_LIBS="${7:-0}"

case "${DEVICE_TYPE}" in
  2in1)
    DEVICE_MODEL="HarmonyOS PC 2in1 (arm64)"
    DEF_W=1280; DEF_H=800; DEF_DPI=200
    ;;
  tablet)
    DEVICE_MODEL="HarmonyOS Tablet (arm64)"
    DEF_W=1280; DEF_H=800; DEF_DPI=240
    ;;
  *)
    DEVICE_MODEL="HarmonyOS Phone (arm64)"
    DEF_W=720; DEF_H=1560; DEF_DPI=300
    ;;
esac

REQUIRED=(
  "ramdisk.img"
  "system.patched.img"
  "vendor.patched.img"
  "sys_prod.patched.img"
)

for f in "${REQUIRED[@]}"; do
  if [[ ! -s "${SRC_DIR}/${f}" ]]; then
    echo "error: missing required image: ${SRC_DIR}/${f}" >&2
    exit 1
  fi
done

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGE_DIR}"' EXIT

EXTRA=()
HAS_AOT="false"
FILES_JSON='["ramdisk.img", "system.patched.img", "vendor.patched.img", "sys_prod.patched.img"]'
if [[ -s "${SRC_DIR}/aot.bin" ]]; then
  ln -s "$(cd "${SRC_DIR}" && pwd)/aot.bin" "${STAGE_DIR}/aot.bin"
  EXTRA+=("aot.bin")
  HAS_AOT="true"
  FILES_JSON='["ramdisk.img", "system.patched.img", "vendor.patched.img", "sys_prod.patched.img", "aot.bin"]'
fi

cat > "${STAGE_DIR}/manifest.json" <<EOF
{
  "format": "haritong-system-package-v2",
  "name": "${PKG_NAME}",
  "harmonyVersion": "${HARMONY_VER}",
  "apiLevel": 26,
  "deviceType": "${DEVICE_TYPE}",
  "deviceModel": "${DEVICE_MODEL}",
  "romInfo": "${ROM_INFO}",
  "arch": "arm64",
  "defaultResolution": {
    "width": ${DEF_W},
    "height": ${DEF_H},
    "dpi": ${DEF_DPI}
  },
  "hasAot": ${HAS_AOT},
  "aotLibraries": ${AOT_LIBS},
  "files": ${FILES_JSON}
}
EOF

for f in "${REQUIRED[@]}"; do
  ln -s "$(cd "${SRC_DIR}" && pwd)/${f}" "${STAGE_DIR}/${f}"
done

rm -f "${OUT_ZIP}"
echo "==> Packaging ${OUT_ZIP}..."
(cd "${STAGE_DIR}" && zip -1 "${OUT_ZIP}" manifest.json "${REQUIRED[@]}" "${EXTRA[@]}")
ls -lh "${OUT_ZIP}"
