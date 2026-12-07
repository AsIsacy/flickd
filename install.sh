#!/usr/bin/env bash
set -euo pipefail

REPO="AsIsacy/flickd"
APP_NAME="Flickd"
BIN_NAME="flickd"
BUNDLE_ID="com.asisacy.flickd"
APP_DIR="${FLICKD_APP_DIR:-/Applications/${APP_NAME}.app}"
LEGACY_APP_DIR="${FLICKD_LEGACY_APP_DIR:-${HOME}/Applications/${APP_NAME}.app}"
LEGACY_PLIST="${FLICKD_LEGACY_PLIST:-${HOME}/Library/LaunchAgents/${BUNDLE_ID}.plist}"
CONFIG_DIR="${FLICKD_CONFIG_DIR:-${HOME}/.config/flickd}"
CONFIG_DST="${CONFIG_DIR}/config.json"
LOG_DIR="${FLICKD_LOG_DIR:-${HOME}/Library/Logs}"
LOG_FILE="${LOG_DIR}/flickd.log"

stop_running_flickd() {
  if [ "${FLICKD_SKIP_PKILL:-0}" = "1" ]; then
    return 0
  fi
  pkill -x "${BIN_NAME}" 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -x "${BIN_NAME}" >/dev/null 2>&1 || return 0
    sleep 0.2
  done
  if pgrep -x "${BIN_NAME}" >/dev/null 2>&1; then
    pkill -KILL -x "${BIN_NAME}" 2>/dev/null || true
    sleep 0.2
  fi
}

cleanup_legacy_install() {
  launchctl bootout "gui/$(id -u)" "${LEGACY_PLIST}" 2>/dev/null || true
  rm -f "${LEGACY_PLIST}"
  rm -rf "${LEGACY_APP_DIR}"
}

if [ "${1:-}" = "--uninstall" ]; then
  if [ -x "${APP_DIR}/Contents/MacOS/${BIN_NAME}" ] \
    && "${APP_DIR}/Contents/MacOS/${BIN_NAME}" --help 2>/dev/null | grep -q -- '--unregister-login-item'; then
    "${APP_DIR}/Contents/MacOS/${BIN_NAME}" --unregister-login-item 2>/dev/null || true
  fi
  stop_running_flickd
  cleanup_legacy_install
  rm -rf "${APP_DIR}"
  echo "Uninstalled ${APP_NAME}. Config kept at ${CONFIG_DST}."
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || true)"
TMP_DIR=""
cleanup() {
  if [ -n "${TMP_DIR}" ]; then
    rm -rf "${TMP_DIR}"
  fi
}
trap cleanup EXIT

SRC_DIR=""
if [ -n "${SCRIPT_DIR}" ] && [ -d "${SCRIPT_DIR}/${APP_NAME}.app" ]; then
  SRC_DIR="${SCRIPT_DIR}"
  echo "==> Installing from local bundle: ${SRC_DIR}/${APP_NAME}.app"
else
  TMP_DIR="$(mktemp -d)"
  echo "==> Fetching latest release metadata from github.com/${REPO}..."
  ZIP_URL="$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" \
    | sed -n 's/.*"browser_download_url":[[:space:]]*"\([^"]*macos-universal\.zip\)".*/\1/p' \
    | head -n 1)"
  if [ -z "${ZIP_URL}" ]; then
    echo "ERROR: Could not find macos-universal.zip in latest release of ${REPO}" >&2
    exit 1
  fi
  echo "==> Downloading ${ZIP_URL}"
  curl -fsSL -o "${TMP_DIR}/flickd.zip" "${ZIP_URL}"
  ditto -xk "${TMP_DIR}/flickd.zip" "${TMP_DIR}/unpacked"
  APP_FOUND="$(find "${TMP_DIR}/unpacked" -maxdepth 2 -name "${APP_NAME}.app" -type d | head -n 1)"
  if [ -z "${APP_FOUND}" ]; then
    echo "ERROR: ${APP_NAME}.app not found in downloaded archive" >&2
    exit 1
  fi
  SRC_DIR="$(dirname "${APP_FOUND}")"
fi

mkdir -p "${CONFIG_DIR}" "${LOG_DIR}"

echo "==> Migrating any legacy LaunchAgent / ~/Applications installation..."
stop_running_flickd
cleanup_legacy_install

rm -rf "${APP_DIR}"
ditto "${SRC_DIR}/${APP_NAME}.app" "${APP_DIR}"
xattr -dr com.apple.quarantine "${APP_DIR}" 2>/dev/null || true

if ! codesign --verify --deep --strict "${APP_DIR}" 2>/dev/null; then
  codesign --force --sign - --identifier "${BUNDLE_ID}" "${APP_DIR}"
  codesign --verify --deep --strict "${APP_DIR}"
fi

if [ ! -f "${CONFIG_DST}" ]; then
  if [ -f "${SRC_DIR}/config.example.json" ]; then
    cp "${SRC_DIR}/config.example.json" "${CONFIG_DST}"
  else
    cat > "${CONFIG_DST}" <<'JSON'
{
  "gesturesEnabled": true,
  "reverseMouseScroll": true,
  "reverseMouseHorizontalScroll": false,
  "swipeFingers": 3,
  "swipeThreshold": 0.05,
  "axisDominance": 1.6,
  "maxSwipeDuration": 0.75,
  "suppressScrollDuringSwipe": true,
  "landingSkewWindow": 0.045,
  "postSwipeCooldown": 0.20,
  "apps": {
    "com.google.Chrome": {
      "left":  { "key": "]", "modifiers": ["cmd", "shift"] },
      "right": { "key": "[", "modifiers": ["cmd", "shift"] },
      "up":    { "key": "t", "modifiers": ["cmd"] },
      "down":  { "key": "w", "modifiers": ["cmd"] }
    },
    "com.apple.Safari": {
      "left":  { "key": "]", "modifiers": ["cmd", "shift"] },
      "right": { "key": "[", "modifiers": ["cmd", "shift"] },
      "up":    { "key": "t", "modifiers": ["cmd"] },
      "down":  { "key": "w", "modifiers": ["cmd"] }
    }
  }
}
JSON
  fi
  echo "==> Created default config: ${CONFIG_DST}"
else
  echo "==> Preserved existing config: ${CONFIG_DST}"
fi

if [ "${FLICKD_SKIP_LAUNCH:-0}" != "1" ]; then
  open "${APP_DIR}" || true
fi

echo ""
echo "Installed and launched ${APP_DIR}."
echo ""
echo "Next steps:"
echo "  1. Grant Accessibility permission when prompted (or open System Settings -> Privacy & Security -> Accessibility -> Flickd)."
echo "  2. Enable 'Launch at Login' from the Flickd menu bar icon (powered by SMAppService)."
echo "  3. Headless mode (no menu bar icon): ${APP_DIR}/Contents/MacOS/${BIN_NAME} --headless"
echo "  4. Config & logs: ${CONFIG_DST} | ${LOG_FILE}"
echo "     (Reload config via menu bar or: pkill -HUP ${BIN_NAME})"
