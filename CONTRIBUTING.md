# 参与贡献

[中文](CONTRIBUTING.md) | [English](CONTRIBUTING.en.md)

感谢你愿意改进 PanoForge。错误报告、真实相机样片验证、性能数据、文档和代码贡献都很有价值。

## 开发环境

- Apple Silicon 或 Intel Mac
- macOS 15 Sequoia 或更高版本
- Xcode Command Line Tools（Swift 6.0 或更高版本）
- Homebrew

安装依赖并验证项目：

```bash
brew install libraw cmake ninja
git clone https://github.com/985860612/panoforge.git
cd panoforge
./scripts/build-opencv.sh
./scripts/check.sh
```

启动图形界面：

```bash
./scripts/dev.sh
```

## 提交问题

请先搜索现有 Issue。报告拼接问题时，尽量附上：

- macOS、机型和 PanoForge 提交版本；
- 相机型号、镜头、照片数量和输入格式；
- 投影、融合与几何参数；
- 可复现的缩小样片，或能安全共享的原始照片下载地址；
- 预期结果、实际结果、崩溃日志或截图。

照片可能包含位置和设备元数据。上传前请确认你有权公开，并按需清除 EXIF/GPS 信息。

## 提交代码

1. 从 `main` 创建短生命周期分支。
2. 每个 Pull Request 只解决一个清晰问题。
3. 保持 SwiftUI、Swift 和 C++ 代码的现有风格。
4. 为核心算法变更补充 smoke test 或可复现验证步骤。
5. 运行 `./scripts/check.sh`，确保构建、测试和 UI 风格检查通过。
6. 使用 conventional commits，例如 `fix: 修正球面投影边缘变形`。
7. 在 Pull Request 中说明画质、速度和内存占用的变化。

提交贡献即表示你同意按项目的 [MIT License](LICENSE) 发布该贡献。
