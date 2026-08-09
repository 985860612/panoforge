# PanoForge

PanoForge 是一个 macOS 原生 RAW 全景拼接工具。当前 MVP 聚焦 Sony ARW 解码、自动全景拼接、重叠区域色调统一，以及局部对焦清晰区域择优。

## 当前能力

- 导入 ARW、DNG、CR2、CR3、NEF、RAF、RW2、ORF、JPEG、PNG 和 TIFF。
- 使用相机白平衡解码 RAW。
- 平面、圆柱和球面三种全景投影。
- 重叠区域分块曝光补偿与多频段融合。
- 根据局部清晰度和镜头边缘距离选择接缝来源。
- JPEG、PNG 和 TIFF 导出。
- 融合后执行一次全局曝光归一，并自动裁掉投影产生的黑边。
- Apple Silicon 原生 SwiftUI 界面。
- 大批量 RAW 先以最长边 2200px 的代理图估计与融合，避免一次载入数十张全分辨率照片耗尽内存。

## 构建

当前开发构建需要 macOS 26 或更高版本，以及 Homebrew。界面本身未使用 macOS 26 专属 API；后续发行包会自行构建 OpenCV，以降低系统版本要求。

```bash
brew install libraw opencv cmake
swift build
swift run PanoForge
```

也可以运行：

```bash
./scripts/dev.sh
```

## 使用建议

1. 相邻照片保留 30%–50% 重叠。
2. 拍摄时围绕镜头节点旋转，尽量避免平移。
3. 锁定曝光、白平衡和焦距能获得更稳定的结果。
4. 建筑和较窄视角优先用“平面”，横向宽幅用“圆柱”，多排超广视角用“球面”。

## 当前限制

- MVP 已从 RAW 进行 16-bit 解码，但拼接阶段暂时转换为 8-bit，以保证 OpenCV 特征和融合链路稳定。
- 当前 TIFF 是 16-bit 容器输出，还不是完整的 16-bit 线性 RAW 重渲染。
- 暂不支持手工控制点、接缝画笔、HDR 包围曝光和工程文件。
- 不同机位导致的近景视差无法完全通过软件消除。

完整的 16-bit 流程将保存相机估计结果，并在最终导出阶段重新读取全分辨率 RAW 进行分块融合。

真实 Sony ARW 压力样本的验证记录见 [docs/validation.md](docs/validation.md)。

## 许可证边界

PanoForge 自身代码暂未发布许可证。依赖包括 OpenCV、LibRaw 和系统框架；正式分发前需要生成第三方许可证清单并确认动态链接方式。
