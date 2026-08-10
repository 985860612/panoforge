#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:-0.6.0}"
BUILD_NUMBER="${2:-${GITHUB_RUN_NUMBER:-1}}"
ARCH="$(uname -m)"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT_DIR="${OUTPUT_DIR:-$ROOT/dist}"
APP="$OUTPUT_DIR/PanoForge.app"
CONTENTS="$APP/Contents"
EXECUTABLE="$CONTENTS/MacOS/PanoForge"
FRAMEWORKS="$CONTENTS/Frameworks"
RESOURCES="$CONTENTS/Resources"
BASE_NAME="PanoForge-v${VERSION}-macos-${ARCH}"
ZIP="$OUTPUT_DIR/$BASE_NAME.zip"
DMG="$OUTPUT_DIR/$BASE_NAME.dmg"
CHECKSUMS="$OUTPUT_DIR/$BASE_NAME-SHA256SUMS.txt"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/panoforge-release.XXXXXX")"

cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

for command_name in brew swift sips iconutil dylibbundler codesign ditto hdiutil grep vtool; do
  command -v "$command_name" >/dev/null || {
    echo "缺少打包命令: $command_name" >&2
    exit 1
  }
done

brew list --versions libraw >/dev/null || {
  echo "缺少依赖: libraw" >&2
  exit 1
}

LOCAL_OPENCV_PREFIX="$ROOT/.panoforge-deps/opencv-5.0.0-macos15.0-$ARCH"
if [ -n "${PANOFORGE_OPENCV_PREFIX:-}" ]; then
  OPENCV_PREFIX="$PANOFORGE_OPENCV_PREFIX"
elif [ -f "$LOCAL_OPENCV_PREFIX/include/opencv5/opencv2/core.hpp" ]; then
  OPENCV_PREFIX="$LOCAL_OPENCV_PREFIX"
else
  OPENCV_PREFIX="$(brew --prefix opencv 2>/dev/null || true)"
fi
if [ ! -f "$OPENCV_PREFIX/include/opencv5/opencv2/core.hpp" ]; then
  echo "缺少 OpenCV 5: 请先运行 ./scripts/build-opencv.sh" >&2
  exit 1
fi
export PANOFORGE_OPENCV_PREFIX="$OPENCV_PREFIX"

mkdir -p "$OUTPUT_DIR"
rm -rf "$APP"
rm -f "$ZIP" "$DMG" "$CHECKSUMS"

echo "[1/7] 构建 release 可执行文件"
cd "$ROOT"
MACOSX_DEPLOYMENT_TARGET=15.0 swift build -c release -j "${SWIFT_BUILD_JOBS:-2}"

echo "[2/7] 创建应用包和 Info.plist"
mkdir -p "$CONTENTS/MacOS" "$FRAMEWORKS" "$RESOURCES/Licenses"
cp "$ROOT/.build/release/PanoForge" "$EXECUTABLE"
chmod 755 "$EXECUTABLE"

cat > "$CONTENTS/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>PanoForge</string>
  <key>CFBundleExecutable</key><string>PanoForge</string>
  <key>CFBundleIconFile</key><string>PanoForge.icns</string>
  <key>CFBundleIdentifier</key><string>com.wangxiaojie.PanoForge</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>PanoForge</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
EOF
plutil -lint "$CONTENTS/Info.plist"

echo "[3/7] 生成多尺寸应用图标"
ICONSET="$TMP_DIR/PanoForge.iconset"
mkdir -p "$ICONSET"
make_icon() {
  size="$1"
  name="$2"
  sips -s format png -z "$size" "$size" "$ROOT/Assets/AppIcon.png" \
    --out "$ICONSET/$name" >/dev/null
}
make_icon 16 icon_16x16.png
make_icon 32 icon_16x16@2x.png
make_icon 32 icon_32x32.png
make_icon 64 icon_32x32@2x.png
make_icon 128 icon_128x128.png
make_icon 256 icon_128x128@2x.png
make_icon 256 icon_256x256.png
make_icon 512 icon_256x256@2x.png
make_icon 512 icon_512x512.png
make_icon 1024 icon_512x512@2x.png
iconutil -c icns "$ICONSET" -o "$RESOURCES/PanoForge.icns"

echo "[4/7] 收集并重写 OpenCV 5 与 Homebrew 动态库"
SEARCH_ARGS=("-s" "$OPENCV_PREFIX/lib")
while IFS= read -r formula; do
  prefix="$(brew --prefix "$formula" 2>/dev/null || true)"
  if [ -n "$prefix" ] && [ -d "$prefix/lib" ]; then
    SEARCH_ARGS+=("-s" "$prefix/lib")
  fi
done < <({ printf '%s\n' libraw; brew deps --formula libraw; } | sort -u)

DYLIB_LOG="$TMP_DIR/dylibbundler.log"
if ! dylibbundler \
  -b \
  -x "$EXECUTABLE" \
  -d "$FRAMEWORKS" \
  -p "@executable_path/../Frameworks/" \
  -od \
  -ns \
  "${SEARCH_ARGS[@]}" >"$DYLIB_LOG" 2>&1; then
  tail -200 "$DYLIB_LOG" >&2
  exit 1
fi

# dylibbundler 会把多个 Homebrew rpath 改成同一个应用内路径；新版 dyld
# 会拒绝重复的 LC_RPATH，因此每个 Mach-O 文件只保留一条。
while IFS= read -r -d '' macho_file; do
  rpath_count="$(otool -l "$macho_file" | awk '
    /cmd LC_RPATH/ { getline; getline; if ($2 == "@executable_path/../Frameworks/") count++ }
    END { print count + 0 }
  ')"
  while [ "$rpath_count" -gt 1 ]; do
    install_name_tool -delete_rpath "@executable_path/../Frameworks/" "$macho_file"
    rpath_count=$((rpath_count - 1))
  done
done < <(find "$CONTENTS/MacOS" "$FRAMEWORKS" -type f -print0)

echo "已内置 $(find "$FRAMEWORKS" -type f | wc -l | tr -d ' ') 个动态库"

if find "$CONTENTS/MacOS" "$FRAMEWORKS" -type f -print0 | \
  xargs -0 otool -L 2>/dev/null | grep -Eq '/opt/homebrew|/usr/local'; then
  echo "应用包仍包含 Homebrew 绝对动态库路径" >&2
  exit 1
fi

incompatible_macos=0
while IFS= read -r -d '' binary; do
  min_macos="$(vtool -show-build "$binary" 2>/dev/null | awk '$1 == "minos" {print $2; exit}')"
  if [ -n "$min_macos" ] && awk -v version="$min_macos" 'BEGIN { exit !(version + 0 > 15.0) }'; then
    echo "最低系统版本超过 macOS 15: $binary ($min_macos)" >&2
    incompatible_macos=1
  fi
done < <(find "$CONTENTS/MacOS" "$FRAMEWORKS" -type f -print0)
if [ "$incompatible_macos" -ne 0 ]; then
  echo "请在 GitHub macos-15 runner 或 macOS 15 构建机生成发行包" >&2
  exit 1
fi

echo "[5/7] 附带项目及依赖许可证"
cp "$ROOT/LICENSE" "$RESOURCES/Licenses/PanoForge-MIT.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$RESOURCES/Licenses/THIRD_PARTY_NOTICES.md"
while IFS= read -r license_file; do
  cp "$license_file" "$RESOURCES/Licenses/OpenCV-5-$(basename "$license_file")"
done < <(find "$OPENCV_PREFIX/share/licenses/opencv5" -maxdepth 1 -type f | sort)
while IFS= read -r formula; do
  prefix="$(brew --prefix "$formula" 2>/dev/null || true)"
  [ -n "$prefix" ] || continue
  safe_formula="$(printf '%s' "$formula" | tr '/@' '__')"
  index=0
  while IFS= read -r license_file; do
    index=$((index + 1))
    cp "$license_file" "$RESOURCES/Licenses/${safe_formula}-${index}-$(basename "$license_file")"
  done < <(find -L "$prefix" -maxdepth 4 -type f \
    \( -iname 'LICENSE*' -o -iname 'COPYING*' -o -iname 'NOTICE*' \) 2>/dev/null | sort)
done < <({ printf '%s\n' libraw; brew deps --formula libraw; } | sort -u)

echo "[6/7] 临时签名并验证应用包"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "[7/7] 生成 ZIP、DMG 和校验文件"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
DMG_ROOT="$TMP_DIR/dmg"
mkdir -p "$DMG_ROOT"
ditto "$APP" "$DMG_ROOT/PanoForge.app"
ln -s /Applications "$DMG_ROOT/Applications"
hdiutil create -volname "PanoForge $VERSION" -srcfolder "$DMG_ROOT" \
  -ov -format UDZO "$DMG" >/dev/null
(
  cd "$OUTPUT_DIR"
  shasum -a 256 "$(basename "$ZIP")" "$(basename "$DMG")" > "$(basename "$CHECKSUMS")"
)

echo "发行包已生成:"
echo "  $ZIP"
echo "  $DMG"
echo "  $CHECKSUMS"
