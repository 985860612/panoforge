#!/usr/bin/env bash
set -euo pipefail

swift build -j 2
swift run -j 2 PanoCoreSmoke

if rg -n 'box-shadow|border-radius: ?([8-9]|[1-9][0-9]+)px|FontAwesome|iconfont|fa-' Sources; then
  echo "UI 风格检查失败"
  exit 1
fi

git diff --check
echo "PanoForge checks passed"

