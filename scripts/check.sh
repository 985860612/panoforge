#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source_prefix="$ROOT/.panoforge-deps/opencv-5.0.0-macos15.0-$(uname -m)"
if [ -z "${PANOFORGE_OPENCV_PREFIX:-}" ] &&
  [ -f "$source_prefix/include/opencv5/opencv2/core.hpp" ]; then
  export PANOFORGE_OPENCV_PREFIX="$source_prefix"
fi

swift build -j 2
swift run -j 2 PanoCoreSmoke

if rg -n 'box-shadow|border-radius: ?([8-9]|[1-9][0-9]+)px|FontAwesome|iconfont|fa-' Sources; then
  echo "UI 风格检查失败"
  exit 1
fi

git diff --check
echo "PanoForge checks passed"
