#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
PROJECT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
CONFIGURATION="Release"
OUT_IPA="${PROJECT_DIR}/build/Harmonium.ipa"
DERIVED_DATA="${PROJECT_DIR}/build/DerivedData"

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Build an unsigned Haritong.ipa ready for LiveContainer / SideStore / AltStore.

Options:
  --configuration CFG   Release (default, StikDebug JIT enabled) or Debug
  --output PATH         Output IPA path (default: ${OUT_IPA})
  -h, --help            Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --configuration) CONFIGURATION="$2"; shift 2 ;;
    --output)        OUT_IPA="$2"; shift 2 ;;
    -h|--help)       usage; exit 0 ;;
    *)               echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

echo "==> Building Haritong (${CONFIGURATION}, generic/platform=iOS)..."
xcodebuild \
  -project "${PROJECT_DIR}/Haritong.xcodeproj" \
  -scheme Haritong \
  -configuration "${CONFIGURATION}" \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "${DERIVED_DATA}" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  AD_HOC_CODE_SIGNING_ALLOWED=YES \
  build

APP_PATH="${DERIVED_DATA}/Build/Products/${CONFIGURATION}-iphoneos/Haritong.app"
if [[ ! -d "${APP_PATH}" ]]; then
  echo "Error: Haritong.app not found at ${APP_PATH}" >&2
  exit 1
fi

echo "==> Verifying embedded frameworks..."
for fw in KRuntime_Harmony_6_18_4K.framework UmlArm64Aot.framework KosmicKrisp.framework MesaEGL.framework MesaGallium.framework; do
  if [[ ! -d "${APP_PATH}/Frameworks/${fw}" ]]; then
    echo "Error: missing embedded framework ${fw} in ${APP_PATH}/Frameworks/" >&2
    exit 1
  fi
done

STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT
mkdir -p "${STAGE}/Payload" "$(dirname -- "${OUT_IPA}")"
cp -R "${APP_PATH}" "${STAGE}/Payload/Haritong.app"
rm -rf "${STAGE}/Payload/Haritong.app/_CodeSignature"

rm -f "${OUT_IPA}"
echo "==> Packaging ${OUT_IPA}..."
(cd "${STAGE}" && zip -r -y -q "${OUT_IPA}" Payload)

echo "==> Done!"
ls -lh "${OUT_IPA}"
