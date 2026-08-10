#!/usr/bin/env bash
set -euo pipefail

command -v brew >/dev/null || {
  echo "需要先安装 Homebrew"
  exit 1
}

brew list --versions libraw >/dev/null || {
  echo "缺少依赖: libraw"
  echo "运行: brew install libraw cmake ninja"
  exit 1
}

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ -z "${PANOFORGE_OPENCV_PREFIX:-}" ]; then
  source_prefix="$ROOT/.panoforge-deps/opencv-5.0.0-macos15.0-$(uname -m)"
  brew_prefix="$(brew --prefix opencv 2>/dev/null || true)"
  if [ -f "$source_prefix/include/opencv5/opencv2/core.hpp" ]; then
    export PANOFORGE_OPENCV_PREFIX="$source_prefix"
  elif [ -f "$brew_prefix/include/opencv5/opencv2/core.hpp" ]; then
    export PANOFORGE_OPENCV_PREFIX="$brew_prefix"
  else
    echo "缺少 OpenCV 5；请先运行: ./scripts/build-opencv.sh"
    exit 1
  fi
fi

echo "正在启动 PanoForge；窗口关闭前终端会保持运行。"
exec swift run PanoForge
