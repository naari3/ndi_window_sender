#!/usr/bin/env bash
#
# NDIWindowSender をビルドし、libndi.dylib をバンドル同梱して ad-hoc 署名する。
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

NDI_DYLIB="/Library/NDI SDK for Apple/lib/macOS/libndi.dylib"
SCHEME="NDIWindowSender"
# Release を既定にする (Debug は実コードを .debug.dylib に分離し署名が崩れやすい)
CONFIG="${CONFIG:-Release}"
DERIVED="$SCRIPT_DIR/build"

echo "==> [1/5] xcodegen generate"
xcodegen generate

echo "==> [2/5] xcodebuild ($CONFIG)"
xcodebuild \
  -project NDIWindowSender.xcodeproj \
  -scheme "$SCHEME" \
  -configuration "$CONFIG" \
  -derivedDataPath "$DERIVED" \
  build | tail -20

APP="$DERIVED/Build/Products/$CONFIG/$SCHEME.app"
if [[ ! -d "$APP" ]]; then
  echo "ERROR: built app not found at $APP" >&2
  exit 1
fi

echo "==> [3/5] bundle libndi.dylib into Frameworks/"
FRAMEWORKS="$APP/Contents/Frameworks"
mkdir -p "$FRAMEWORKS"
cp "$NDI_DYLIB" "$FRAMEWORKS/libndi.dylib"
chmod u+w "$FRAMEWORKS/libndi.dylib"
# dylib 自身の install_name を @rpath に固定
install_name_tool -id "@rpath/libndi.dylib" "$FRAMEWORKS/libndi.dylib"

echo "==> [4/5] rewrite executable's link path to @rpath"
BIN="$APP/Contents/MacOS/$SCHEME"
# リンク時の参照パス (絶対 or build dir) を @rpath/libndi.dylib に書き換える
OLD_REF="$(otool -L "$BIN" | awk '/libndi\.dylib/ {print $1; exit}')"
echo "    old ref: $OLD_REF"
if [[ -n "${OLD_REF:-}" && "$OLD_REF" != "@rpath/libndi.dylib" ]]; then
  install_name_tool -change "$OLD_REF" "@rpath/libndi.dylib" "$BIN"
fi

echo "==> [5/5] ad-hoc codesign (内側から順に署名)"
# 1) 同梱 dylib を個別署名
codesign --force --sign - "$FRAMEWORKS/libndi.dylib"
# 2) MacOS 配下に分離 dylib が残っていれば個別署名 (Debug ビルド対策)
find "$APP/Contents/MacOS" -type f -name "*.dylib" -print0 | while IFS= read -r -d '' dy; do
  codesign --force --sign - "$dy"
done
# 3) 最後にバンドル全体を署名 (--deep で内包物も再署名)
#    Hardened Runtime は付けない (ad-hoc + 同梱 dylib の Library Validation 回避)。
codesign --force --deep --sign - "$APP"
echo "    verify:"
codesign --verify --deep --strict --verbose=1 "$APP" 2>&1 | tail -3

echo ""
echo "✅ Done: $APP"
echo "   otool -L:"
otool -L "$BIN" | grep -E "libndi|@rpath" || true
echo ""
echo "起動: open \"$APP\""
