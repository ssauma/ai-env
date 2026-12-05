#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "Building AIEnvApp & ai-env-mcp (release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)"
EXECUTABLE="$BIN_PATH/AIEnvApp"
MCP_EXECUTABLE="$BIN_PATH/ai-env-mcp"
CORE_BUNDLE="$BIN_PATH/AIEnv_AIEnvCore.bundle"

if [[ ! -f "$EXECUTABLE" ]]; then
  echo "Error: executable not found at $EXECUTABLE" >&2
  exit 1
fi

if [[ ! -f "$MCP_EXECUTABLE" ]]; then
  echo "Error: MCP executable not found at $MCP_EXECUTABLE" >&2
  exit 1
fi

APP_DIR="$ROOT_DIR/build/AIEnv.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$EXECUTABLE" "$MACOS_DIR/AIEnvApp"
cp "$MCP_EXECUTABLE" "$MACOS_DIR/ai-env-mcp"
chmod +x "$MACOS_DIR/AIEnvApp" "$MACOS_DIR/ai-env-mcp"

if [[ -d "$CORE_BUNDLE" ]]; then
  cp -R "$CORE_BUNDLE" "$RESOURCES_DIR/"
else
  echo "Error: resource bundle not found at $CORE_BUNDLE" >&2
  exit 1
fi

if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

GIT_COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo "dev")"
GIT_FULL_COMMIT="$(git rev-parse HEAD 2>/dev/null || echo "")"
REPO_URL="https://github.com/ssauma/ai-env.git"
REPO_SLUG="ssauma/ai-env"
APP_VERSION="1.0.0"

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>AIEnvApp</string>
  <key>CFBundleIdentifier</key>
  <string>io.github.ssauma.ai-env</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>AIEnv</string>
  <key>CFBundleDisplayName</key>
  <string>AIEnv</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>AIEnvGitCommit</key>
  <string>${GIT_COMMIT}</string>
  <key>AIEnvGitFullCommit</key>
  <string>${GIT_FULL_COMMIT}</string>
  <key>AIEnvRepoURL</key>
  <string>${REPO_URL}</string>
  <key>AIEnvRepoSlug</key>
  <string>${REPO_SLUG}</string>
</dict>
</plist>
PLIST

if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true
fi

echo "Packaged: $APP_DIR"
ls -la "$MACOS_DIR" "$RESOURCES_DIR"
echo "Launch with: open \"$APP_DIR\""
