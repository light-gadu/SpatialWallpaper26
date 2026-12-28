# SpatialWallpaper26

A port of the **iOS 26 Spatial Scene 3D parallax Lock Screen wallpaper** to **Dopamine rootless (iOS 15 / 16)** — powered by a **28-step ray-marched Metal Parallax Occlusion Mapping (POM) shader**, **60 Hz CoreMotion gyroscope tracking**, **live GPU Clock Depth cutout**, and **Depth Anything V2 Small (CoreML 6 / iOS 16.0 native)** with automatic Vision fallback.

> **Sileo Repo:** `https://light-gadu.github.io/` (Package ID: `com.light.spatialwallpaper26`, Author: `Light Gadu`)

## Demo

<p align="center">
  <img src="assets/demo.gif" alt="SpatialWallpaper26 Demo" width="300" />
  <br>
  <a href="assets/demo.mp4">Watch 60fps demo video (MP4, 4.8 MB)</a>
  <br>
  <sub><em>Note: The Liquid Glass clock shown in the demo is from the <a href="https://github.com/winaviation-tweaks/liquidass">LiquidAss</a> tweak and is not included in SpatialWallpaper26.</em></sub>
</p>

## Disclaimer

> **Use at your own risk.** This project was **vibe coded** (built iteratively with AI assistance) as a personal jailbreak tweak. It hooks private SpringBoard/CoverSheet APIs, runs an on-device CoreML helper binary, and is provided **"as is"** without any warranty. Always know how to boot without tweak injection in Dopamine before installing.

## Features

- **True 3D Volumetric Parallax (Metal POM Shader)**:
  - 28-step ray-marched Parallax Occlusion Mapping + 6-step binary refinement for silky foreground/midground/background separation on **any 2D photo, illustration, or wallpaper**.
  - Dynamic overscan zoom, subtle perspective tilt foreshortening, and optional atmospheric directional depth lighting.
- **Live GPU Clock Depth Effect**:
  - Sandwiches the Lock Screen clock (`CSProminentDisplayView` / `SBFLockScreenDateView`) between the background scene and the foreground subject.
  - Real-time **60 FPS GPU threshold & softness shader** — drag **Clock Cutout Threshold** in Live 3D Preview and watch the subject slice across `10:31` instantaneously.
- **AI Depth Anything V2 Small (iOS 16 Native CoreML)**:
  - Runs inside an isolated one-shot helper binary (`/var/jb/usr/libexec/spatial26-depth`) so Settings never hits Jetsam OOM limits, even on 3 GB RAM devices (tested on iPhone X, A11, iOS 16.1: `~4.58s` total load + inference, all ~1.3 GB RAM freed immediately on exit).
  - Automatic fallbacks: embedded Portrait `AVDepthData` → Vision (`VNGeneratePersonSegmentationRequest` + saliency).
- **Interactive Live 3D Preview**:
  - Tilt your phone or drag with your finger, toggle the **Depth Map** heatmap, toggle **Clock Depth**, adjust **3D Strength** & **Cutout Threshold**, and **Apply to Lock Screen**.
- **Power & Tweak Compatibility**:
  - Shared `SPMotionHub` singleton keeps foreground & background layers locked 1:1 with zero phase lag.
  - Auto-pauses when unlocked (keeping Notification Center clean for `liquidass` unless enabled), screen off, passcode keypad visible, or Low Power Mode.

## Quick Setup (Steps 1 → 3)

`SpatialWallpaper26` keeps the `.deb` tiny (`~105 KB`) by not bundling the AI weights inside the package.

- **Works out of the box:** Built-in **Portrait `AVDepthData`** & **Vision** depth works immediately with zero downloads.
- **Full 1:1 iOS 26 AI quality on ANY photo/illustration (iOS 16+):**
  1. Open **Settings → SpatialWallpaper26** and tap **Step 1: Download AI Depth Model (44 MB)** once (downloads directly from [GitHub Releases](https://github.com/light-gadu/SpatialWallpaper26/releases/tag/models-v1) — no Mac needed!).
  2. Tap **Step 2: Pick Wallpaper & Generate 3D** and choose any image.
  3. Adjust **3D Strength**, **Clock Cutout Threshold**, and **Depth Map** in **Step 3: Live 3D Preview & Apply**, then tap **Apply to Lock Screen**.

### Manual CoreML Setup (Optional)

If you prefer installing the model manually over SSH/Filza:
1. Download `DepthAnything_v2_Small_518x518_Box.mlpackage` from [LloydAI/DepthAnything_v2-Small-CoreML](https://huggingface.co/LloydAI/DepthAnything_v2-Small-CoreML) (Apache-2.0, `specificationVersion: 7` / iOS 16.0 native).
2. Compile it on macOS with Xcode:
   ```bash
   xcrun coremlcompiler compile DepthAnything_v2_Small_518x518_Box.mlpackage ./compiled
   ```
3. Copy `DepthAnythingV2SmallBox.mlmodelc` to:
   ```text
   /var/jb/var/mobile/Library/Application Support/SpatialWallpaper26/DepthAnythingV2SmallBox.mlmodelc
   ```
4. Tap **Settings → SpatialWallpaper26 → Verify CoreML AI Model**.

## Requirements

- Dopamine (or compatible rootless jailbreak) on **iOS 15 or 16** (`arm64` / `arm64e`; CoreML model requires iOS 16+)
- `mobilesubstrate` / ElleKit
- `preferenceloader`

## Build

Requires [Theos](https://theos.dev/) configured on macOS (with Xcode SDK).

```bash
export THEOS="$HOME/theos"
export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"

git clone https://github.com/light-gadu/SpatialWallpaper26.git
cd SpatialWallpaper26
make package
```

## License

Licensed under the [MIT License](LICENSE). Copyright (c) 2026 Light Gadu.  
Optional CoreML model (`DepthAnything_v2-Small-CoreML`) is hosted separately under Apache-2.0 by its respective authors.
