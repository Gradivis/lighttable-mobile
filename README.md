# LightTable Mobile

A small RAW editor for iPhone. Import a JPEG, RAW or HEIC into the app's own library, edit it with the same engine and presets as [LightTable](https://github.com/Gradivis/lighttable) on the Mac, and export a PNG or JPEG. A read-only Photoshoots tab browses the photoshoots the Mac app mirrors to iCloud Drive; the phone never writes there.

It is an alpha. The licence is MIT with one added clause ([MIT-NO-AI](LICENSE)), which bars using it to train, fine-tune, validate or benchmark AI models. What it is built on: [CREDITS.md](CREDITS.md).

## Building it

You need Xcode with an iOS 26 SDK, XcodeGen (`brew install xcodegen`) and Rust through rustup (`rustup target add aarch64-apple-ios aarch64-apple-ios-sim`). Check both repositories out side by side, with the engine's build output beside them:

```
some-folder/
  lighttable/                 the Mac app, its engine and LightTableKit
  lighttable-mobile/          this repository
  lighttable-engine-target/   made by the script below
```

```bash
../lighttable/scripts/build-engine-xcframework.sh
xcodegen generate
xcodebuild test -scheme LightTableMobile -destination 'platform=iOS Simulator,name=<device>'
```

The first engine build fetches LightCraft and its crates, so it needs the network once. To run on a phone, set your own development team (`DEVELOPMENT_TEAM` in `project.yml`) and bundle identifiers. The `.xcodeproj` is generated and not committed. Tests that need a real RAW are skipped unless `LT_RAW_SAMPLE` (a CR2) or `LT_RAF_SAMPLE` (a Fujifilm RAF) names one.

## How it fits together

- iOS 26, dark only, SwiftUI with The Composable Architecture (pinned).
- `Packages/DesignKit`: the design system (theme, glass, backdrop, haptics). `Packages/CollageKit`: collage layouts and rendering, shared with the Mac app. `Packages/PhotoSense`: photo analysis, used only by the Mac app, which takes it from here.
- The engine (`LightTableEngineKit`) and `LightTableKit` are local packages in the `lighttable` checkout.
- **Library**: an import is copied into `Documents/Library/<uuid>/original.<ext>` with `edit.json`, the edit, beside it. A HEIC is handed to the engine as a lossless `engine.tif` working copy, made on the first edit, because the engine is built without HEIC. A RAW is developed by the engine's own decoder; a Fujifilm RAF previews from its embedded JPEG and takes its colour from the camera profile in LightTableKit.
- **Editor**: `EngineClient` is a TCA dependency (live: `EngineHost` on a serial queue; tests: a fake). It previews at 2048 px, at 1024 px while dragging, and exports through the engine at full size in strips, to keep memory down, with the location removed.
- **Crop** uses the engine's own `crop.*`, rotate and flip commands (`docs/CROP-PLAN.md` in the `lighttable` repository) and is kept in `edit.json`, never in XMP.
- **Presets from the Mac**: read from the iCloud Drive folder you choose, by its `index.json`, and swapped in whole once every listed preset has arrived. Read-only; deletions follow the index.
