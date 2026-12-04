#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(dirname "$SCRIPT_DIR")
VERSION=${1:-1.1.23}
if ! printf '%s\n' "$VERSION" | /usr/bin/grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
  echo "Version invalide: $VERSION" >&2
  exit 2
fi

WORK_DIR=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/quota-display-pkg.XXXXXX")
APP="$WORK_DIR/root/Applications/Quota Display.app"
MACOS="$APP/Contents/MacOS"
RESOURCES="$APP/Contents/Resources"
OUTPUT_DIR="$REPO_DIR/dist"
PACKAGE_NAME="Quota-Display-$VERSION.pkg"
ZIP_NAME="Quota-Display-$VERSION.zip"
SPARKLE_ROOT=$("$SCRIPT_DIR/prepare_sparkle.sh")
# Keep the same certificate and bundle identifier so Keychain recognizes updates.
SIGNING_IDENTITY=$(/usr/bin/shasum -a 1 "$SCRIPT_DIR/QuotaDisplay-Signing.cer" | /usr/bin/awk '{print $1}')

/bin/mkdir -p "$MACOS" "$RESOURCES" "$APP/Contents/Frameworks" "$OUTPUT_DIR"
for arch in arm64 x86_64; do
  /usr/bin/xcrun swiftc -target "$arch-apple-macosx13.0" \
    -parse-as-library -swift-version 5 -O \
    -F "$SPARKLE_ROOT" -framework Sparkle \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    -framework WebKit -framework AppKit -framework Foundation -framework LocalAuthentication \
    -framework Security -lsqlite3 \
    "$SCRIPT_DIR/quota_menu.swift" "$SCRIPT_DIR/web_quota_window.swift" -o "$WORK_DIR/QuotaDisplayMenu-$arch"
done
/usr/bin/lipo -create \
  "$WORK_DIR/QuotaDisplayMenu-arm64" \
  "$WORK_DIR/QuotaDisplayMenu-x86_64" \
  -output "$MACOS/QuotaDisplayMenu"
/usr/bin/install -m 644 "$SCRIPT_DIR/QuotaDisplayMenu-Info.plist" "$APP/Contents/Info.plist"
/usr/bin/ditto "$SPARKLE_ROOT/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
/usr/bin/install -m 644 "$SCRIPT_DIR/Assets/CodexIcon.png" "$RESOURCES/CodexIcon.png"
for icon in CodexStatusIcon ClaudeStatusIcon; do
  /usr/bin/install -m 644 "$SCRIPT_DIR/Assets/$icon.png" "$RESOURCES/$icon.png"
done
/usr/bin/install -m 644 "$SCRIPT_DIR/Assets/QuotaDisplay.icns" "$RESOURCES/QuotaDisplay.icns"
/usr/bin/install -m 644 "$REPO_DIR/THIRD_PARTY_NOTICES.md" "$RESOURCES/THIRD_PARTY_NOTICES.md"
/usr/bin/install -m 644 "$SPARKLE_ROOT/LICENSE" "$RESOURCES/Sparkle-LICENSE.txt"
/usr/bin/install -m 644 "$REPO_DIR/chrome-extension/web-providers.js" "$RESOURCES/web-providers.js"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
/usr/bin/sed "s/^APP_VERSION = .*/APP_VERSION = \"$VERSION\"/" "$SCRIPT_DIR/quota_bridge.py" > "$RESOURCES/quota_bridge.py"
/bin/chmod 755 "$RESOURCES/quota_bridge.py"
/usr/bin/install -m 644 "$SCRIPT_DIR/designer.py" "$RESOURCES/designer.py"
/usr/bin/install -m 644 "$SCRIPT_DIR/designer_integrations.py" "$RESOURCES/designer_integrations.py"
/usr/bin/install -m 644 "$SCRIPT_DIR/designer_local.py" "$RESOURCES/designer_local.py"
/usr/bin/install -m 644 "$SCRIPT_DIR/designer_services.py" "$RESOURCES/designer_services.py"
/usr/bin/ditto "$SCRIPT_DIR/designer" "$RESOURCES/designer"
/usr/bin/install -m 600 \
  "$SCRIPT_DIR/com.pducharme.quota-display.plist.template" \
  "$RESOURCES/com.pducharme.quota-display.plist.template"
/usr/bin/install -m 600 \
  "$SCRIPT_DIR/com.pducharme.quota-display-menu.plist.template" \
  "$RESOURCES/com.pducharme.quota-display-menu.plist.template"

/usr/bin/codesign --force --deep --timestamp --sign "$SIGNING_IDENTITY" "$APP" >/dev/null
/usr/bin/codesign --verify --deep --strict \
  -R="anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf = H\"$SIGNING_IDENTITY\" and identifier com.pducharme.QuotaDisplayMenu" "$APP"
"$MACOS/QuotaDisplayMenu" --self-test
/bin/rm -f "$OUTPUT_DIR/$ZIP_NAME"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUTPUT_DIR/$ZIP_NAME"
COPYFILE_DISABLE=1 /usr/bin/pkgbuild \
  --root "$WORK_DIR/root" \
  --scripts "$SCRIPT_DIR/package" \
  --identifier com.pducharme.quota-display \
  --version "$VERSION" \
  --ownership recommended \
  --install-location / \
  "$WORK_DIR/Quota-Display-component.pkg"
/usr/bin/sed "s/__VERSION__/$VERSION/g" "$SCRIPT_DIR/package/Distribution.xml" > "$WORK_DIR/Distribution.xml"
/usr/bin/productbuild --distribution "$WORK_DIR/Distribution.xml" \
  --package-path "$WORK_DIR" "$OUTPUT_DIR/$PACKAGE_NAME"
(
  cd "$OUTPUT_DIR"
  /usr/bin/shasum -a 256 "$PACKAGE_NAME" > "$PACKAGE_NAME.sha256"
  /usr/bin/shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256"
)

echo "$OUTPUT_DIR/$PACKAGE_NAME"
