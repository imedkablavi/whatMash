#!/usr/bin/env bash
set -euo pipefail

# WhatMash — One-command build, verify, sign, and publish to local LAN update server.
# Usage:
#   ./scripts/build-and-publish-lan.sh [--channel lan_dev] [--host 192.168.1.108] [--port 8443] [--changelog "..."] [--no-server] [--http]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SERVER_DIR="$SCRIPT_DIR/lan-update-server"
DIST_DIR="$PROJECT_ROOT/dist/lan-updates"
APK_PATH="$PROJECT_ROOT/build/app/outputs/flutter-apk/app-release.apk"
PID_FILE="$DIST_DIR/.server.pid"
LOG_FILE="$DIST_DIR/server.log"

CHANNEL="lan_dev"
HOST_OVERRIDE=""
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
    --host)
      HOST_OVERRIDE="$2"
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
  if [[ -n "$HOST_OVERRIDE" ]]; then
    LAN_HOST="$HOST_OVERRIDE"
  else
    LAN_HOST="$(node --input-type=module -e "import { detectPrimaryLanIpv4 } from '$SERVER_DIR/keygen.mjs'; console.log(detectPrimaryLanIpv4() || '127.0.0.1');")"
  fi
  PROTO="https"
  if [[ "$USE_HTTP" == "true" ]]; then
    PROTO="http"
  fi
  PIN_FILE="$SERVER_DIR/keys/lan-server-cert.sha256"
  TLS_PIN=""
  if [[ "$PROTO" == "https" && -f "$PIN_FILE" ]]; then
    TLS_PIN="$(tr -d '[:space:]' < "$PIN_FILE")"
  fi

  # Stop previous server ONLY if PID file points to our own server.mjs process.
  if [[ -f "$PID_FILE" ]]; then
    OLD_PID="$(tr -d '[:space:]' < "$PID_FILE" 2>/dev/null || true)"
    if [[ "$OLD_PID" =~ ^[0-9]+$ ]] && kill -0 "$OLD_PID" 2>/dev/null; then
      OLD_CMD="$(ps -p "$OLD_PID" -o args= 2>/dev/null || true)"
      if [[ "$OLD_CMD" == *"lan-update-server/server.mjs"* ]]; then
        kill "$OLD_PID" 2>/dev/null || true
        for _ in $(seq 1 10); do
          if ! kill -0 "$OLD_PID" 2>/dev/null; then
            break
          fi
          sleep 0.2
        done
      else
        echo "Warning: PID file ($PID_FILE) references unrelated PID $OLD_PID ($OLD_CMD); leaving it untouched." >&2
      fi
    fi
    rm -f "$PID_FILE"
  fi

  # Refuse to start if port is already bound by an unrelated process.
  PORT_IN_USE="false"
  LISTENER_INFO=""
  if command -v ss >/dev/null 2>&1; then
    LISTENER_INFO="$(ss -tlnp "sport = :$PORT" 2>/dev/null | tail -n +2 || true)"
    if [[ -n "$LISTENER_INFO" ]]; then
      PORT_IN_USE="true"
    fi
  elif command -v lsof >/dev/null 2>&1; then
    LISTENER_INFO="$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN 2>/dev/null | tail -n +2 || true)"
    if [[ -n "$LISTENER_INFO" ]]; then
      PORT_IN_USE="true"
    fi
  else
    if node --input-type=module -e "
      import net from 'node:net';
      const check = (host) => new Promise((res) => {
        const s = net.connect({ host, port: Number('$PORT'), timeout: 400 });
        s.once('connect', () => { s.destroy(); res(true); });
        s.once('timeout', () => { s.destroy(); res(false); });
        s.once('error', () => { s.destroy(); res(false); });
      });
      const busy = (await check('$LAN_HOST')) || (await check('127.0.0.1'));
      process.exit(busy ? 0 : 1);
    "; then
      PORT_IN_USE="true"
      LISTENER_INFO="TCP port $PORT is accepting connections on $LAN_HOST or 127.0.0.1"
    fi
  fi

  if [[ "$PORT_IN_USE" == "true" ]]; then
    echo "ERROR: Port $PORT is already in use by another process. Refusing to kill unrelated processes." >&2
    if [[ -n "$LISTENER_INFO" ]]; then
      echo "$LISTENER_INFO" >&2
    fi
    exit 1
  fi

  SERVER_FLAGS=(--host "$LAN_HOST" --port "$PORT" --dist-dir "$DIST_DIR" --pid-file "$PID_FILE")
  VERIFY_FLAGS=(
    --host "$LAN_HOST"
    --port "$PORT"
    --channel "$CHANNEL"
    --expected-version-name "$VERSION_NAME"
    --expected-version-code "$VERSION_CODE"
    --apk "$APK_PATH"
    --manifest "$DIST_DIR/channels/$CHANNEL/manifest.json"
    --keys-dir "$SERVER_DIR/keys"
    --dart-pub-key "$PROJECT_ROOT/lib/core/updates/update_public_key.dart"
    --timeout-ms 3000
  )
  if [[ "$USE_HTTP" == "true" ]]; then
    SERVER_FLAGS+=(--http)
    VERIFY_FLAGS+=(--http)
  fi

  nohup node "$SERVER_DIR/server.mjs" "${SERVER_FLAGS[@]}" > "$LOG_FILE" 2>&1 < /dev/null &
  SERVER_PID=$!
  echo "$SERVER_PID" > "$PID_FILE"

  VERIFIED="false"
  VERIFY_OUT=""
  for _ in $(seq 1 15); do
    if ! kill -0 "$SERVER_PID" 2>/dev/null; then
      break
    fi
    if VERIFY_OUT="$(node "$SERVER_DIR/verify-live-server.mjs" "${VERIFY_FLAGS[@]}" 2>&1)"; then
      VERIFIED="true"
      break
    fi
    sleep 1
  done

  if [[ "$VERIFIED" != "true" ]]; then
    echo "ERROR: LAN update server (PID $SERVER_PID) failed live startup verification." >&2
    if [[ -n "$VERIFY_OUT" ]]; then
      echo "$VERIFY_OUT" >&2
    fi
    if kill -0 "$SERVER_PID" 2>/dev/null; then
      kill "$SERVER_PID" 2>/dev/null || true
      sleep 0.5
    fi
    if [[ -f "$PID_FILE" ]]; then
      CUR_PID="$(tr -d '[:space:]' < "$PID_FILE" 2>/dev/null || true)"
      if [[ "$CUR_PID" == "$SERVER_PID" ]]; then
        rm -f "$PID_FILE"
      fi
    fi
    if [[ -f "$LOG_FILE" ]]; then
      echo "--- Server log ($LOG_FILE) ---" >&2
      cat "$LOG_FILE" >&2
    fi
    exit 1
  fi

  cat "$LOG_FILE"
  echo "$VERIFY_OUT"
  echo ""
  echo "LAN Server IP:    $LAN_HOST"
  echo "LAN Server Port:  $PORT"
  echo "Status URL:       ${PROTO}://${LAN_HOST}:${PORT}/status"
  echo "Manifest URL:     ${PROTO}://${LAN_HOST}:${PORT}/channels/${CHANNEL}/manifest.json"
  if [[ -n "$TLS_PIN" ]]; then
    echo "TLS Cert Pin:     $TLS_PIN"
  fi
else
  echo "[7/7] Skipping server startup (--no-server)."
fi

echo ""
echo "DONE — WhatMash $VERSION_NAME+$VERSION_CODE published safely to channel '$CHANNEL'."
