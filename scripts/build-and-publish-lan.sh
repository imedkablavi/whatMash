#!/usr/bin/env bash
set -euo pipefail

# WhatMash — One-command build, verify, sign, and publish to local LAN update server.
# Usage:
#   ./scripts/build-and-publish-lan.sh [--channel lan_dev] [--port 8443] [--changelog "..."] [--no-server] [--http]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SERVER_DIR="$SCRIPT_DIR/lan-update-server"
DIST_DIR="$PROJECT_ROOT/dist/lan-updates"
APK_PATH="$PROJECT_ROOT/build/app/outputs/flutter-apk/app-release.apk"
PID_FILE="$DIST_DIR/.server.pid"
LOG_FILE="$DIST_DIR/server.log"

CHANNEL="lan_dev"
PORT="${WHATMASH_UPDATE_PORT:-8443}"
CHANGELOG="LAN development release"
START_SERVER="true"
USE_HTTP="false"
MIN_COMPAT_CODE="1"
DB_SCHEMA_VERSION="6"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --channel)
      CHANNEL="$2"
      shift 2
      ;;
    --port)
      PORT="$2"
      shift 2
      ;;
    --changelog)
      CHANGELOG="$2"
      shift 2
      ;;
    --min-compat-code)
      MIN_COMPAT_CODE="$2"
      shift 2
      ;;
    --db-schema-version)
      DB_SCHEMA_VERSION="$2"
      shift 2
      ;;
    --no-server)
      START_SERVER="false"
      shift
      ;;
    --http)
      USE_HTTP="true"
      shift
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

export JAVA_HOME="${JAVA_HOME:-/home/linuxbrew/.linuxbrew/opt/openjdk@17}"
export PATH="$JAVA_HOME/bin:$PATH"

ANDROID_SDK="${ANDROID_HOME:-$HOME/Android/Sdk}"
BUILD_TOOLS_DIR="$ANDROID_SDK/build-tools/36.0.0"
APKSIGNER="$BUILD_TOOLS_DIR/apksigner"
AAPT2="$BUILD_TOOLS_DIR/aapt2"

if [[ ! -x "$APKSIGNER" || ! -x "$AAPT2" ]]; then
  echo "Android build-tools 36.0.0 not found at $BUILD_TOOLS_DIR" >&2
  exit 1
fi

if [[ ! -f "$PROJECT_ROOT/android/key.properties" ]]; then
  echo "Missing android/key.properties — refusing to publish an unsigned/debug build." >&2
  exit 1
fi

cd "$PROJECT_ROOT"

echo "[1/7] Ensuring Ed25519 manifest keys and LAN TLS certificate..."
node "$SERVER_DIR/keygen.mjs"

echo "[2/7] Running flutter analyze..."
flutter analyze

echo "[3/7] Running automated tests..."
flutter test -r compact

echo "[4/7] Building signed release APK..."
flutter build apk --release

if [[ ! -f "$APK_PATH" ]]; then
  echo "Release APK missing at $APK_PATH" >&2
  exit 1
fi

echo "[5/7] Verifying APK signature and metadata..."
"$APKSIGNER" verify --verbose "$APK_PATH" > /dev/null
BADGING_FULL="$("$AAPT2" dump badging "$APK_PATH")"
BADGING="$(printf '%s\n' "$BADGING_FULL" | head -n 5)"
PACKAGE_ID="$(echo "$BADGING" | sed -n "s/.*package: name='\([^']*\)'.*/\1/p")"
VERSION_NAME="$(echo "$BADGING" | sed -n "s/.*versionName='\([^']*\)'.*/\1/p")"
VERSION_CODE="$(echo "$BADGING" | sed -n "s/.*versionCode='\([^']*\)'.*/\1/p")"

if [[ -z "$PACKAGE_ID" || -z "$VERSION_NAME" || -z "$VERSION_CODE" ]]; then
  echo "Failed to extract package metadata from APK badging." >&2
  exit 1
fi

if [[ "$PACKAGE_ID" != "com.whatmash.app" ]]; then
  echo "Unexpected package ID: $PACKAGE_ID (expected com.whatmash.app)" >&2
  exit 1
fi

echo "[6/7] Signing manifest and publishing atomically to dist/lan-updates/channels/$CHANNEL/..."
mkdir -p "$DIST_DIR"
node "$SERVER_DIR/sign-manifest.mjs" \
  --apk "$APK_PATH" \
  --package-id "$PACKAGE_ID" \
  --version-name "$VERSION_NAME" \
  --version-code "$VERSION_CODE" \
  --channel "$CHANNEL" \
  --min-compat-code "$MIN_COMPAT_CODE" \
  --db-schema-version "$DB_SCHEMA_VERSION" \
  --changelog "$CHANGELOG" \
  --out-dir "$DIST_DIR"

if [[ "$START_SERVER" == "true" ]]; then
  echo "[7/7] Starting/refreshing LAN update server on port $PORT..."
  if [[ -f "$PID_FILE" ]]; then
    OLD_PID="$(cat "$PID_FILE" 2>/dev/null || true)"
    if [[ -n "$OLD_PID" ]] && kill -0 "$OLD_PID" 2>/dev/null; then
      kill "$OLD_PID" 2>/dev/null || true
      sleep 1
    fi
    rm -f "$PID_FILE"
  fi

  SERVER_FLAGS=(--port "$PORT" --dist-dir "$DIST_DIR" --pid-file "$PID_FILE")
  if [[ "$USE_HTTP" == "true" ]]; then
    SERVER_FLAGS+=(--http)
  fi

  nohup node "$SERVER_DIR/server.mjs" "${SERVER_FLAGS[@]}" > "$LOG_FILE" 2>&1 < /dev/null &
  sleep 1
  cat "$LOG_FILE"
else
  echo "[7/7] Skipping server startup (--no-server)."
fi

echo ""
echo "DONE — WhatMash $VERSION_NAME+$VERSION_CODE published safely to channel '$CHANNEL'."
