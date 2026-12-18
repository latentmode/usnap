#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="usnap"
VERSION="1.0.1"
BUNDLE_ID="run.ltnt.usnap"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Building $APP_NAME v$VERSION (release, size-optimized)..."
cd "$ROOT_DIR"
swift build -c release \
  -Xswiftc -Osize \
  -Xswiftc -whole-module-optimization \
  -Xlinker -dead_strip

BIN_PATH="$(swift build -c release --show-bin-path)/$APP_NAME"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Packaging $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

# Strip debug & local symbols (also removes local build paths)
strip -Sx "$MACOS_DIR/$APP_NAME"

# Generate crisp macOS squircle-masked .icns from assets/icon.svg (Flash.svg)
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
TMP_PNG_DIR="$BUILD_DIR/icon_tmp"
rm -rf "$ICONSET_DIR" "$TMP_PNG_DIR"
mkdir -p "$ICONSET_DIR" "$TMP_PNG_DIR"

if [[ -f "$ROOT_DIR/assets/icon.svg" ]]; then
  # Wrap raw 1024x1024 Flash.svg inside Apple's standard 896x896 macOS squircle inset with subtle shadow & rim
  cat > "$TMP_PNG_DIR/macos_icon.svg" << 'SVG'
<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>
    <clipPath id="sq">
      <rect x="64" y="64" width="896" height="896" rx="206" ry="206"/>
    </clipPath>
    <linearGradient id="rim" x1="50%" y1="0%" x2="50%" y2="100%">
      <stop offset="0%" stop-color="#FFFFFF" stop-opacity="0.28"/>
      <stop offset="50%" stop-color="#FFFFFF" stop-opacity="0.06"/>
      <stop offset="100%" stop-color="#E8FA0C" stop-opacity="0.18"/>
    </linearGradient>
    <filter id="sh" x="-10%" y="-10%" width="120%" height="125%">
      <feDropShadow dx="0" dy="18" stdDeviation="20" flood-color="#000000" flood-opacity="0.38"/>
    </filter>
  </defs>
  <g filter="url(#sh)">
    <g clip-path="url(#sq)">
      <rect x="64" y="64" width="896" height="896" fill="#000000"/>
      <g transform="translate(64,64) scale(0.875)" fill="#E8FA0C">
        <path d="M704 207.47414 A360 360 0 0 1 374 844.49962 L320 872 L748 452 H546 Z"/>
        <path d="M320 816.52586 A360 360 0 0 1 650 179.50038 L704 152 L276 572 H478 Z"/>
      </g>
    </g>
    <rect x="67" y="67" width="890" height="890" rx="203" ry="203" fill="none" stroke="url(#rim)" stroke-width="6"/>
  </g>
</svg>
SVG

  qlmanage -t -s 1024 -o "$TMP_PNG_DIR" "$TMP_PNG_DIR/macos_icon.svg" >/dev/null 2>&1 || true
  BASE_PNG="$TMP_PNG_DIR/macos_icon.svg.png"
  if [[ -f "$BASE_PNG" ]]; then
    for sz in 16 32 128 256; do
      sips -z $sz $sz "$BASE_PNG" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null
      sz2=$((sz * 2))
      sips -z $sz2 $sz2 "$BASE_PNG" --out "$ICONSET_DIR/icon_${sz}x${sz}@2x.png" >/dev/null
    done
    sips -z 512 512 "$BASE_PNG" --out "$ICONSET_DIR/icon_512x512.png" >/dev/null
    sips -d profile --deleteColorManagementProperties "$ICONSET_DIR"/*.png >/dev/null 2>&1 || true

    # Recompress PNG IDAT chunks with maximum zlib compression (pure stdlib python3)
    python3 - "$ICONSET_DIR" << 'PY'
import glob, os, struct, sys, zlib

def recompress_png(path):
    data = open(path, "rb").read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        return
    pos = 8
    idat = bytearray()
    other = []
    while pos < len(data):
        length = struct.unpack(">I", data[pos:pos+4])[0]
        ctype = data[pos+4:pos+8]
        chunk = data[pos+8:pos+8+length]
        pos += 12 + length
        if ctype == b"IDAT":
            idat.extend(chunk)
        elif ctype in (b"IHDR", b"IEND"):
            other.append((ctype, chunk))
    raw = zlib.decompress(bytes(idat))
    best = zlib.compress(raw, 9)
    out = bytearray(b"\x89PNG\r\n\x1a\n")
    for ctype, chunk in other:
        if ctype == b"IEND":
            crc = zlib.crc32(b"IDAT" + best) & 0xffffffff
            out.extend(struct.pack(">I", len(best)) + b"IDAT" + best + struct.pack(">I", crc))
        crc = zlib.crc32(ctype + chunk) & 0xffffffff
        out.extend(struct.pack(">I", len(chunk)) + ctype + chunk + struct.pack(">I", crc))
    if len(out) < len(data):
        open(path, "wb").write(out)

for p in glob.glob(os.path.join(sys.argv[1], "*.png")):
    recompress_png(p)
PY

    iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns" || true
  fi
  rm -rf "$TMP_PNG_DIR" "$ICONSET_DIR"
fi

cat > "$CONTENTS_DIR/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>$APP_NAME</string>
  <key>CFBundleExecutable</key>
  <string>$APP_NAME</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>$BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>$APP_NAME</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$VERSION</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.graphics-design</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key>
  <true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key>
      <string>usnap Image</string>
      <key>CFBundleTypeRole</key>
      <string>Editor</string>
      <key>LSHandlerRank</key>
      <string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.image</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
PLIST
plutil -lint "$CONTENTS_DIR/Info.plist" >/dev/null

# Sign with Developer ID Application (hardened runtime + secure timestamp) when available, else ad-hoc
IDENTITY="${USNAP_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  for KIND in "Developer ID Application" "Apple Development"; do
    IDENTITY="$(awk -v kind="\"$KIND:" 'index($0, kind) { print $2; exit }' <<< "$IDENTITIES")"
    if [[ -n "$IDENTITY" ]]; then break; fi
  done
fi

if [[ -n "$IDENTITY" ]]; then
  echo "==> Signing $APP_BUNDLE with Developer ID ($IDENTITY) + hardened runtime..."
  codesign --force --deep --options runtime --timestamp --sign "$IDENTITY" "$APP_BUNDLE"
else
  echo "==> Signing $APP_BUNDLE (ad-hoc)..."
  codesign --force --deep --sign - "$APP_BUNDLE"
fi
codesign --verify --deep --strict "$APP_BUNDLE"

# Optional notarization of .app when USNAP_NOTARY_PROFILE is set
if [[ -n "${USNAP_NOTARY_PROFILE:-}" ]]; then
  echo "==> Notarizing $APP_BUNDLE with profile $USNAP_NOTARY_PROFILE..."
  NOTARY_ZIP="$BUILD_DIR/notary-upload.zip"
  rm -f "$NOTARY_ZIP"
  ditto -c -k --norsrc --keepParent "$APP_BUNDLE" "$NOTARY_ZIP"
  xcrun notarytool submit "$NOTARY_ZIP" --keychain-profile "$USNAP_NOTARY_PROFILE" --wait --timeout 20m
  xcrun stapler staple "$APP_BUNDLE"
  rm -f "$NOTARY_ZIP"
fi

# Package signed LZFSE (ULFO) DMG or zip when requested
for arg in "$@"; do
  if [[ "$arg" == "--release-dmg" ]]; then
    DMG_PATH="$BUILD_DIR/${APP_NAME}-${VERSION}-arm64.dmg"
    DMG_STAGE="$BUILD_DIR/dmg_stage"
    rm -rf "$DMG_PATH" "$DMG_STAGE"
    mkdir -p "$DMG_STAGE"
    ditto "$APP_BUNDLE" "$DMG_STAGE/$APP_NAME.app"
    ln -s /Applications "$DMG_STAGE/Applications"
    echo "==> Creating ULFO DMG: $DMG_PATH..."
    hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGE" -ov -format ULFO "$DMG_PATH" >/dev/null
    rm -rf "$DMG_STAGE"

    if [[ -n "$IDENTITY" ]]; then
      echo "==> Signing DMG with Developer ID ($IDENTITY)..."
      codesign --force --sign "$IDENTITY" --timestamp --identifier "${BUNDLE_ID}.dmg" "$DMG_PATH"
      codesign --verify --verbose=2 "$DMG_PATH"
    fi

    if [[ -n "${USNAP_NOTARY_PROFILE:-}" ]]; then
      echo "==> Notarizing DMG with profile $USNAP_NOTARY_PROFILE..."
      xcrun notarytool submit "$DMG_PATH" --keychain-profile "$USNAP_NOTARY_PROFILE" --wait --timeout 20m
      xcrun stapler staple "$DMG_PATH"
    fi

    SHA="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
    echo "==> Release DMG: $DMG_PATH ($(ls -lh "$DMG_PATH" | awk '{print $5}'))"
    echo "    SHA256: $SHA"
  fi
  if [[ "$arg" == "--release-zip" ]]; then
    ZIP_PATH="$BUILD_DIR/${APP_NAME}-${VERSION}-arm64.zip"
    rm -f "$ZIP_PATH"
    ditto -c -k --norsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
    SHA="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
    echo "==> Release archive: $ZIP_PATH ($(ls -lh "$ZIP_PATH" | awk '{print $5}'))"
    echo "    SHA256: $SHA"
  fi
  if [[ "$arg" == "--install" ]]; then
    echo "==> Installing to /Applications/$APP_NAME.app..."
    pkill -x "$APP_NAME" >/dev/null 2>&1 || true
    pkill -x "FastSnap" >/dev/null 2>&1 || true
    rm -rf "/Applications/$APP_NAME.app" "/Applications/FastSnap.app"
    cp -R "$APP_BUNDLE" "/Applications/$APP_NAME.app"
    echo "==> Installed: /Applications/$APP_NAME.app"
  fi
done

echo "==> Done! App size: $(du -sh "$APP_BUNDLE" | awk '{print $1}')"
echo "    Binary: $(ls -lh "$MACOS_DIR/$APP_NAME" | awk '{print $5}')"
echo "    Icon:   $(ls -lh "$RESOURCES_DIR/AppIcon.icns" | awk '{print $5}')"
