# Credits

LightTable Mobile's own code is MIT with one added clause ([LICENSE](LICENSE)). It is built on other people's work, listed here with its licence.

## In this repository

- **Code**: all of it is LightTable's own, including the packages in `Packages/`.
- **App icon**: original work, drawn by `tools/make-app-icon.swift` in the [LightTable](https://github.com/Gradivis/lighttable) repository.
- **Presets**: the example presets in the app and the one in the tests are original work.
- **Fonts and symbols**: the system fonts and Apple's SF Symbols. No font files are bundled.

## Built into the app

| Name | Use | Licence |
|---|---|---|
| [LightCraft](https://github.com/storytold/lightcraft) and its [craft-libs](https://github.com/storytold/craft-libs), by the ArtCraft Team and the LightCraft contributors | the RAW engine, through LightTable's `engine/`; built with LightTable's patches from the public forks [Gradivis/lightcraft](https://github.com/Gradivis/lightcraft) and [Gradivis/craft-libs](https://github.com/Gradivis/craft-libs) | MIT OR Apache-2.0 |
| The engine's other Rust crates | codecs, colour, maths | permissive licences, listed in LightTable's `docs/THIRD-PARTY-RUST.md` |
| [lensfun](https://github.com/lensfun/lensfun) lens database, inside `LightTableKit` | lens corrections | CC BY-SA 3.0 |
| [The Composable Architecture](https://github.com/pointfreeco/swift-composable-architecture), [swift-dependencies](https://github.com/pointfreeco/swift-dependencies), [swift-concurrency-extras](https://github.com/pointfreeco/swift-concurrency-extras) and the Point-Free packages they bring in | app structure | MIT |
| [swift-collections](https://github.com/apple/swift-collections), [swift-syntax](https://github.com/swiftlang/swift-syntax) | used by the packages above (swift-syntax at build time only) | Apache-2.0 with Runtime Library Exception |

Full notices for the engine are in LightTable's [CREDITS.md](https://github.com/Gradivis/lighttable/blob/main/CREDITS.md) and `docs/licences/`.

`Packages/PhotoSense` can run Apple's Core ML conversion of [Depth Anything V2 Small](https://huggingface.co/apple/coreml-depth-anything-v2-small) (Apache-2.0). The model is not in this repository, and the iPhone app does not use that package.
