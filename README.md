# PanoForge

[中文](README.md) | [English](README.en.md)

<img src="Assets/AppIcon.png" width="128" alt="PanoForge 图标">

PanoForge 是一个开源的 macOS 原生 RAW 全景拼接工具，使用 SwiftUI、OpenCV 和 LibRaw 构建。它把快速代理预览与原尺寸 16 位导出分开处理，并在重叠区域优先采用局部更清晰的照片。

> 当前是早期开发版本。GitHub 提供临时签名但未经 Apple 公证的 Apple Silicon 安装包，也可以从源码构建。

## 功能

- 读取 Sony ARW，以及 DNG、CR2、CR3、NEF、RAF、RW2、ORF、JPEG、PNG 和 TIFF。
- 使用相机白平衡解码 RAW。
- 支持平面、圆柱、球面和鱼眼投影。
- 自动特征匹配、相机参数估计和全景拼接。
- 递归扫描照片文件夹，依据画面重叠、单向镜头轨迹和视野覆盖自动筛选候选全景集；同名 RAW 与 HIF 只分析一次。
- 重叠区域分块曝光补偿、多频段融合和无缝色调。
- 根据局部清晰度与镜头边缘距离选择接缝来源。
- 支持水平/垂直视角、地平线旋转、边缘裁剪、扇形弧度、中心突出和二维边缘锚定。
- 支持鼠标拖动、滚轮缩放、双击复位；按住 Command 拖动可调整最终视角。
- 快速预览使用代理图；原始画质模式重新读取原尺寸 RAW 并以 16 位处理。
- 导出 JPEG、PNG 和 TIFF；PNG/TIFF 可保留 16 位 RGB。
- RAW 代理图最多 4 路并行解码，并使用 512 MB 文件指纹缓存；重复几何调整可复用融合底图。

## 系统要求

- macOS 15 Sequoia 或更高版本
- Xcode Command Line Tools，Swift 6.0 或更高版本
- [Homebrew](https://brew.sh/)
- 建议 Apple Silicon Mac；大尺寸原始画质拼接需要较多内存

PanoForge 的源码部署目标是 macOS 15。项目固定使用 OpenCV 5.0.0，并通过项目脚本精简源码构建和缓存；LibRaw 由 Homebrew 安装。不要把高版本 macOS 上构建的动态库直接复制到旧系统使用。

## 下载发行版

1. 打开 [GitHub Releases](https://github.com/985860612/panoforge/releases)，下载最新的 `macos-arm64.dmg`。
2. 打开 DMG，把 `PanoForge.app` 拖入 `Applications`。
3. 第一次启动时，在 Finder 中右键应用并选择“打开”。如果仍被拦截，进入“系统设置 → 隐私与安全性”，确认打开 PanoForge。

发行包面向 Apple Silicon，最低需要 macOS 15，并已内置 OpenCV 5、LibRaw 及运行依赖，不需要另外安装 Homebrew。下载页同时提供 ZIP 和 SHA-256 校验文件。当前发行包未经 Apple Developer ID 签名和公证，因此 macOS 会显示安全提醒。

## 从源码构建

### 1. 安装开发工具

```bash
xcode-select --install
```

如果已经安装，macOS 会提示无需重复安装。

### 2. 安装依赖

```bash
brew install libraw cmake ninja
```

### 3. 获取源码

```bash
git clone https://github.com/985860612/panoforge.git
cd panoforge
./scripts/build-opencv.sh
```

### 4. 启动图形界面

```bash
./scripts/dev.sh
```

终端显示 `Build of product 'PanoForge' complete!` 后，应用窗口会打开；窗口关闭前终端保持运行是正常现象。

也可以直接使用 SwiftPM：

```bash
swift build
swift run PanoForge
```

## 使用步骤

1. 点击添加照片，选择一组有重叠区域的 RAW 或普通图片；也可以点击“扫描文件夹”，从整张存储卡中筛选候选全景集。
2. 选择投影：建筑或窄视角用平面，横向宽幅用圆柱，多排或超广视角用球面，弧形构图用鱼眼。
3. 选择“快速预览”，点击“生成预览”检查构图和接缝。
4. 在预览中拖动和缩放；使用右侧参数调整视角、旋转、裁剪、扇形、中心突出与边缘锚定。
5. 需要最高画质时切换“原始画质”，选择 PNG 或 TIFF，再点击导出。

拍摄时建议相邻照片保留 30%–50% 重叠，围绕镜头节点旋转，并锁定曝光、白平衡和焦距。明显平移或近景视差无法完全通过软件消除。

文件夹扫描以视觉重叠和几何运动为核心依据，不会单凭拍摄时间把照片归组。照片的相机序号仅用于恢复检查顺序，因此跨 `DSC09999` 的连续全景也能保持正确顺序。

## 预览与原始画质

| 模式 | 输入与处理 | 适用场景 |
| --- | --- | --- |
| 快速预览 | 最长边约 2200 px 的 8 位代理图 | 检查投影、构图和接缝 |
| 原始画质 | 重新读取原尺寸 RAW，执行 16 位变形、曝光增益和融合 | 最终输出 |

- TIFF/PNG 保留 16 位；JPEG 受格式限制，写盘前转换为高质量 8 位。
- 同一批输入在当前进程内会复用相机估计结果，几何调整不会重复进行特征匹配。
- 约一亿像素的 16 位多频段融合会消耗大量内存；41 张样片实测峰值约 20 GB。

## 验证与开发

运行完整本地检查：

```bash
./scripts/check.sh
```

该脚本会构建应用、运行核心 smoke test，并检查项目 UI 约束和 diff 格式。架构说明见 [docs/architecture.md](docs/architecture.md)，Sony ARW 压力样本记录见 [docs/validation.md](docs/validation.md)。

## 当前限制

- 暂不支持手工控制点、接缝画笔、HDR 包围曝光和 `.panoforge` 工程文件。
- 16 位 RGB 已经过 LibRaw 去马赛克与相机白平衡，不是可逆的 RAW 数据。
- 尚未提供自动更新、签名、公证的 `.app` 或 DMG 安装包。
- 当前自动化验证以 smoke test 和真实样片回归为主，仍需要更多相机与镜头样本。

## 参与项目

请阅读[中文贡献指南](CONTRIBUTING.md)或 [English contributing guide](CONTRIBUTING.en.md)。安全漏洞请按 [SECURITY.md](SECURITY.md) 私密报告，不要直接创建公开 Issue。

## 许可证

PanoForge 使用 [MIT License](LICENSE)。OpenCV、LibRaw 与 Apple 系统框架保留各自许可证，详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
