# 第三方软件说明

PanoForge 源代码采用 MIT License。项目通过 Homebrew 安装并动态链接以下第三方软件；它们不因 PanoForge 的许可证而改变各自许可条款。

| 依赖 | 用途 | 许可证 |
| --- | --- | --- |
| [OpenCV](https://github.com/opencv/opencv) | 特征匹配、投影、曝光补偿与多频段融合 | Apache License 2.0 |
| [LibRaw](https://github.com/LibRaw/LibRaw) | RAW 文件解码与去马赛克 | LGPL 2.1 或 CDDL 1.0（使用方择一） |
| Apple SwiftUI / 系统框架 | macOS 图形界面与系统能力 | 遵循 Apple SDK 与 macOS 条款 |

当前仓库不提交 OpenCV 或 LibRaw 的源码和二进制副本。用户在本机通过 Homebrew 获取它们。

如果将来发布包含第三方动态库的安装包，发布者需要随包保留适用的版权与许可证文本，并重新核对所打包版本的许可证。完整条款以各依赖实际版本所附文件为准。
