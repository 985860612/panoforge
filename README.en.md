# PanoForge

[中文](README.md) | [English](README.en.md)

<img src="Assets/AppIcon.png" width="128" alt="PanoForge icon">

PanoForge is an open-source, native macOS panorama stitcher built with SwiftUI, OpenCV, and LibRaw. It separates fast proxy previews from full-resolution 16-bit exports and prefers locally sharper source images in overlapping regions.

> PanoForge is currently an early development build. GitHub provides an ad-hoc signed, non-notarized Apple Silicon download, and the application can also be built from source.

## Features

- Reads Sony ARW as well as DNG, CR2, CR3, NEF, RAF, RW2, ORF, JPEG, PNG, and TIFF files.
- Decodes RAW files using the camera white balance.
- Supports planar, cylindrical, spherical, and fisheye projections.
- Performs automatic feature matching, camera estimation, and panorama stitching.
- Recursively scans photo folders and finds likely panorama sets from visual overlap, one-way camera motion, and field-of-view coverage while deduplicating matching RAW and HIF files.
- Uses block-based exposure compensation, multiband blending, and seamless tone matching.
- Chooses seam sources using local sharpness and distance from lens edges.
- Provides horizontal and vertical view adjustment, horizon rotation, edge cropping, fan curvature, center bulge, and two-dimensional edge anchoring.
- Supports mouse panning, wheel zooming, double-click reset, and Command-drag view adjustment.
- Uses proxy images for fast previews and reloads full-resolution RAW files for 16-bit final rendering.
- Exports JPEG, PNG, and TIFF; PNG and TIFF can preserve 16-bit RGB data.
- Decodes up to four RAW proxies in parallel and uses a 512 MB fingerprinted cache to reuse preview geometry.

## Requirements

- macOS 15 Sequoia or later
- Xcode Command Line Tools with Swift 6.0 or later
- [Homebrew](https://brew.sh/)
- An Apple Silicon Mac is recommended; full-resolution panoramas can require substantial memory

The source deployment target is macOS 15. The project pins OpenCV 5.0.0 and uses its build script to create and cache a minimal source build. LibRaw is installed through Homebrew. Do not copy dynamic libraries built on a newer macOS release to an older system.

## Download a release

1. Open [GitHub Releases](https://github.com/985860612/panoforge/releases) and download the latest `macos-arm64.dmg`.
2. Open the DMG and drag `PanoForge.app` into `Applications`.
3. On first launch, right-click the application in Finder and choose **Open**. If macOS still blocks it, open **System Settings → Privacy & Security** and confirm that you want to open PanoForge.

The release targets Apple Silicon and requires macOS 15 or later. OpenCV 5, LibRaw, and their runtime dependencies are bundled, so Homebrew is not required. ZIP and SHA-256 checksum files are also attached to each release. The application is not signed with an Apple Developer ID or notarized yet, so macOS displays a security warning.

## Build from source

### 1. Install the developer tools

```bash
xcode-select --install
```

macOS will report that they are already installed if no update is needed.

### 2. Install dependencies

```bash
brew install libraw cmake ninja
```

### 3. Clone the repository

```bash
git clone https://github.com/985860612/panoforge.git
cd panoforge
./scripts/build-opencv.sh
```

### 4. Launch the graphical application

```bash
./scripts/dev.sh
```

After the terminal prints `Build of product 'PanoForge' complete!`, the application window opens. The terminal remaining active until the window closes is expected behavior.

You can also use Swift Package Manager directly:

```bash
swift build
swift run PanoForge
```

## Workflow

1. Add a sequence of overlapping RAW or standard image files, or select **Scan Folder** to find likely panorama sets across an entire memory card.
2. Choose a projection: planar for architecture or narrow views, cylindrical for wide horizontal panoramas, spherical for multi-row or ultra-wide sets, and fisheye for curved compositions.
3. Select **Fast Preview**, then generate a preview to inspect framing and seams.
4. Pan and zoom the preview. Use the inspector to adjust view, horizon, crop, fan curvature, center bulge, and edge anchoring.
5. For the final render, select **Original Quality**, choose PNG or TIFF, and export.

For reliable matching, keep 30%–50% overlap between adjacent frames, rotate around the lens entrance pupil, and lock exposure, white balance, and focal length. Software cannot completely remove near-field parallax caused by camera translation.

Folder discovery is driven by visual overlap and geometric motion, not shooting time alone. The camera sequence number is used only to restore inspection order, so a panorama that crosses `DSC09999` remains correctly ordered.

## Preview versus original quality

| Mode | Input and processing | Intended use |
| --- | --- | --- |
| Fast Preview | 8-bit proxies with a longest edge of about 2200 px | Inspect projection, framing, and seams |
| Original Quality | Reloads full-resolution RAW files for 16-bit warping, exposure gain, and blending | Final output |

- TIFF and PNG preserve 16-bit data. JPEG is converted to high-quality 8-bit before writing.
- Camera estimation is reused for the same input set within the current process, so geometry edits do not repeat feature matching.
- A panorama around 100 megapixels can consume substantial memory during 16-bit multiband blending; a 41-frame test peaked at about 20 GB.

## Validate and develop

Run the full local check:

```bash
./scripts/check.sh
```

The script builds the application, runs the core smoke test, and checks UI constraints and diff formatting. See [docs/architecture.md](docs/architecture.md) for the architecture and [docs/validation.md](docs/validation.md) for the Sony ARW stress-test results.

## Current limitations

- Manual control points, seam painting, bracketed HDR, and `.panoforge` project files are not implemented yet.
- The 16-bit RGB output has already been demosaiced and white-balanced by LibRaw; it is not reversible RAW data.
- Signed, notarized `.app` or DMG downloads and automatic updates are not available yet.
- Automated coverage currently consists mainly of smoke tests and real-image regressions. More camera and lens samples are welcome.

## Contributing

Read the [English contributing guide](CONTRIBUTING.en.md) or [中文贡献指南](CONTRIBUTING.md). Report security vulnerabilities privately according to [SECURITY.md](SECURITY.md), not through a public issue.

## License

PanoForge is available under the [MIT License](LICENSE). OpenCV, LibRaw, and Apple system frameworks retain their own licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
