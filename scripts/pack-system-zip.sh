#!/usr/bin/env bash
# Package HarmonyOS system images into a single ZIP64 bundle for Haritong.
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <images-dir> [output.zip] [package-name]" >&2
  exit 1
fi

SRC_DIR="$1"
OUT_ZIP="${2:-${SRC_DIR%/}/HarmonyOS-Haritong.zip}"
PKG_NAME="${3:-HarmonyOS 7.0.0.130 (API 26)}"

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

cat > "${STAGE_DIR}/manifest.json" <<EOF
{
  "name": "${PKG_NAME}",
  "format": "haritong-system-package-v1",
  "files": [
    "ramdisk.img",
    "system.patched.img",
    "vendor.patched.img",
    "sys_prod.patched.img"
  ]
}
EOF

for f in "${REQUIRED[@]}"; do
  ln -s "$(cd "${SRC_DIR}" && pwd)/${f}" "${STAGE_DIR}/${f}"
done

EXTRA=()
if [[ -s "${SRC_DIR}/aot.bin" ]]; then
  ln -s "$(cd "${SRC_DIR}" && pwd)/aot.bin" "${STAGE_DIR}/aot.bin"
  EXTRA+=("aot.bin")
fi

rm -f "${OUT_ZIP}"
echo "==> Packaging ${OUT_ZIP}..."
(cd "${STAGE_DIR}" && zip -1 "${OUT_ZIP}" manifest.json "${REQUIRED[@]}" "${EXTRA[@]}")
ls -lh "${OUT_ZIP}"
