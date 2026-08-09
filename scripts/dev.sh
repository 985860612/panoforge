#!/usr/bin/env bash
set -euo pipefail

command -v brew >/dev/null || {
  echo "需要先安装 Homebrew"
  exit 1
}

for package in libraw opencv; do
  brew list --versions "$package" >/dev/null || {
    echo "缺少依赖: $package"
    echo "运行: brew install libraw opencv"
    exit 1
  }
done

echo "正在启动 PanoForge；窗口关闭前终端会保持运行。"
exec swift run PanoForge
