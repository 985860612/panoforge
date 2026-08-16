#!/usr/bin/env bash
set -euo pipefail

OPENCV_VERSION="${OPENCV_VERSION:-5.0.0}"
OPENCV_ARCHIVE_SHA256="b0528f5a1d379d59d4701cb28c36e22214cc51cf64594e5b56f2d3e6c0233095"
DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-15.0}"
ARCH="${OPENCV_ARCH:-$(uname -m)}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK_ROOT="${OPENCV_WORK_ROOT:-$ROOT/.build/opencv-source-build-$OPENCV_VERSION}"
PREFIX="${PANOFORGE_OPENCV_PREFIX:-$ROOT/.panoforge-deps/opencv-$OPENCV_VERSION-macos$DEPLOYMENT_TARGET-$ARCH}"
ARCHIVE="$WORK_ROOT/opencv-$OPENCV_VERSION.tar.gz"
SOURCE_DIR="$WORK_ROOT/opencv-$OPENCV_VERSION"
BUILD_DIR="$WORK_ROOT/build"
DOWNLOAD_URL="https://github.com/opencv/opencv/archive/refs/tags/$OPENCV_VERSION.tar.gz"

for command_name in cmake curl ninja shasum tar xcrun; do
  command -v "$command_name" >/dev/null || {
    echo "缺少 OpenCV 构建命令: $command_name" >&2
    exit 1
  }
done

clang_path="$(xcrun --find clang++)"
compiler_include="$(dirname "$(dirname "$clang_path")")/include/c++/v1"
sdk_include="$(xcrun --show-sdk-path)/usr/include/c++/v1"
if [ -f "$compiler_include/chrono" ]; then
  standard_library_include="$compiler_include"
elif [ -f "$sdk_include/chrono" ]; then
  standard_library_include="$sdk_include"
else
  echo "无法定位当前 Xcode 的 C++ 标准库头文件" >&2
  exit 1
fi

if [ -f "$PREFIX/include/opencv5/opencv2/core.hpp" ] &&
  [ -f "$PREFIX/lib/libopencv_stitching.dylib" ]; then
  echo "复用 OpenCV $OPENCV_VERSION: $PREFIX"
  exit 0
fi

mkdir -p "$WORK_ROOT"
if [ ! -f "$ARCHIVE" ]; then
  echo "下载 OpenCV $OPENCV_VERSION"
  curl -fL --retry 3 --connect-timeout 20 "$DOWNLOAD_URL" -o "$ARCHIVE"
fi

actual_sha256="$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')"
if [ "$actual_sha256" != "$OPENCV_ARCHIVE_SHA256" ]; then
  echo "OpenCV 源码校验失败: $actual_sha256" >&2
  exit 1
fi

if [ ! -d "$SOURCE_DIR" ]; then
  tar -xzf "$ARCHIVE" -C "$WORK_ROOT"
fi

echo "配置 OpenCV ${OPENCV_VERSION}（macOS $DEPLOYMENT_TARGET / ${ARCH}）"
cmake -S "$SOURCE_DIR" -B "$BUILD_DIR" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DCMAKE_OSX_ARCHITECTURES="$ARCH" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
  -DCMAKE_CXX_FLAGS="-isystem $standard_library_include" \
  -DBUILD_SHARED_LIBS=ON \
  -DBUILD_LIST=core,imgproc,imgcodecs,features,geometry,calib,stitching \
  -DBUILD_opencv_apps=OFF \
  -DBUILD_opencv_java=OFF \
  -DBUILD_opencv_js=OFF \
  -DBUILD_opencv_python3=OFF \
  -DBUILD_opencv_ts=OFF \
  -DBUILD_PERF_TESTS=OFF \
  -DBUILD_TESTS=OFF \
  -DBUILD_EXAMPLES=OFF \
  -DBUILD_DOCS=OFF \
  -DWITH_AVFOUNDATION=OFF \
  -DWITH_FFMPEG=OFF \
  -DWITH_GSTREAMER=OFF \
  -DWITH_OPENCL=OFF \
  -DWITH_OPENEXR=OFF \
  -DWITH_QT=OFF \
  -DWITH_VTK=OFF

cmake --build "$BUILD_DIR" --parallel "${OPENCV_BUILD_JOBS:-$(sysctl -n hw.ncpu)}"
cmake --install "$BUILD_DIR"

mkdir -p "$PREFIX/share/licenses/opencv5"
cp "$SOURCE_DIR/LICENSE" "$PREFIX/share/licenses/opencv5/LICENSE"

test -f "$PREFIX/include/opencv5/opencv2/core.hpp"
test -f "$PREFIX/lib/libopencv_stitching.dylib"
echo "OpenCV $OPENCV_VERSION 已安装到 $PREFIX"
