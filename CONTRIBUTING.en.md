# Contributing

[中文](CONTRIBUTING.md) | [English](CONTRIBUTING.en.md)

Thank you for helping improve PanoForge. Bug reports, real-camera sample validation, performance measurements, documentation, and code contributions are all welcome.

## Development environment

- macOS 15 Sequoia or later
- Xcode Command Line Tools with Swift 6.0 or later
- Homebrew

Install the dependencies and validate the project:

```bash
brew install libraw cmake ninja
git clone https://github.com/985860612/panoforge.git
cd panoforge
./scripts/build-opencv.sh
./scripts/check.sh
```

Launch the graphical application:

```bash
./scripts/dev.sh
```

## Reporting an issue

Search existing issues before creating a new one. For stitching problems, include as much of the following as possible:

- macOS version, Mac model, and PanoForge commit;
- camera, lens, image count, and input format;
- projection, blending, and geometry settings;
- a reduced reproducible image set or a link to original files you are allowed to share;
- expected behavior, actual behavior, crash logs, or screenshots.

Photos may contain location and device metadata. Confirm that you have permission to share them and remove EXIF or GPS data when necessary.

## Submitting code

1. Create a short-lived branch from `main`.
2. Keep each pull request focused on one clear problem.
3. Follow the existing SwiftUI, Swift, and C++ style.
4. Add a smoke test or reproducible validation steps for core algorithm changes.
5. Run `./scripts/check.sh` and ensure the build, smoke test, and UI checks pass.
6. Use conventional commits, for example `fix: correct spherical projection edge distortion`.
7. Describe any image-quality, performance, or memory impact in the pull request.

By submitting a contribution, you agree that it may be distributed under the project's [MIT License](LICENSE).
