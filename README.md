# UnderBlue

Native iPhone and Mac underwater photo/video filters, targeting **iOS 26+** and **macOS 26+**. SwiftUI, Core Image, AVFoundation, PhotosUI, StoreKit 2 and Keychain. No third-party runtime dependencies, accounts, uploads or analytics.

Open **UnderBlue.xcodeproj**, select the **UnderBlue** scheme and an iPhone simulator, then Run. For a physical iPhone, select your development team under Signing & Capabilities.

## Release state (App Store lookup, 10 Dec 2026)

- iPhone 1.1.18 (24), released 9 Dec 2026.
- Mac 1.0.2 (3), released 8 Dec 2026. The Mac app is a separate purchase (`docs/MacApp.md`).
- In App Review since 10 Dec 2026: iPhone 1.1.19 (25) and Mac 1.0.3 (4).
- Store text goes in through the App Store Connect API: `scripts/asc_store_text.py`.
- Release records: [AppStoreRelease](docs/AppStoreRelease.md), [MacAppStoreRelease](docs/MacAppStoreRelease.md). Open work: [Roadmap](docs/Roadmap.md).

## Current behavior

- Import photos/videos with the system Photos picker; broad library access is not requested.
- **Import from Files** offers every image type ImageIO decodes on the device, camera RAW included. It also offers every movie type AVFoundation opens. Pro can pick several files.
- **Share sheet:** the `UnderBlueShare` extension appears for up to 10 photos or 1 video. It copies the items to the App Group inbox (`group.com.underblue.app`), then opens UnderBlue with `underblue://share`. The app opens the share in the editor or the batch screen. If iOS refuses to open the app, the share waits for the next time UnderBlue opens.
- UnderBlue opens the newest share on its home screen. A newer share replaces an unopened one. A share never replaces an open editor.
- Live Photos import and export as their still photo. The motion is not kept (a product decision; underwater Live Photos are rare).
- Several items at once: photos open the batch screen (Pro, up to 10). Without Pro, only the first photo opens. Videos open one at a time, so the other videos are skipped with a notice.
- Original, Natural Dive, Tropical, Deep Dive, LUT and Custom presets. LUT adds a look on top of Natural Dive, set with a 2D pad; the dot starts at the centre (no auto position yet). 0–100% intensity and an explicit Compare control.
- **Rotate:** 90° clockwise per press, in the photo and video editors. Preview, Compare and export use the same turn. The file's own orientation tag is the start. The Mac queue turns each file on its own. The iPhone batch screen has no Rotate.
- **Labs** (Settings, off by default): "Pick subjects manually" for a single photo (iOS 27 / macOS 27 only; downloads a model), and "Remove backscatter spots" for photos.
- The photo preview zooms with a pinch (up to 4x) or a double tap, and pans while zoomed. Compare keeps the zoom. Once zoomed, the preview re-renders at 3200 px so detail stays sharp. The video preview zooms the same way, also while it plays. It does not zoom or play while the scene is analysed.
- Photo preview and export share the same engine. JPEG/HEIC/camera RAW input (RAW is decoded by `CIRAWFilter` at Apple's standard SDR rendering); full-resolution, orientation-normalized Display P3 SDR output. Capture dates with their time-zone offsets, exposure, lens and camera details are retained; stale thumbnails, source gain maps and location metadata are not copied. Videos keep the source's capture date, make and model, and also leave location out.
- **Photo format:** JPEG or 10-bit HEIC, both at quality 1. The export sheet and the batch screen share one saved choice (JPEG by default). HEIC appears only where the device can write it.
- **HDR photos** (headroom above SDR white, for example iPhone photos with a gain map) can export as a JPEG or HEIC with an ISO gain map. The SDR image in the file is the normal export. The HDR version is that result times the source's own ratio of HDR to tone-mapped SDR (`PhotoHDR`). So the colour engine never sees HDR values.
- HDR photo export is Pro only. It is the default for HDR photos, and Export can switch to SDR. The batch screen keeps HDR photos HDR. The simulator reads gain-map photos as SDR, so it never offers HDR.
- Saved file names (the name Photos keeps): `<source name>_UnderBlue_<look>.<ext>`, for example `IMG_1234_UnderBlue_NaturalDive.jpg`. Without a usable source name: `UnderBlue_<yyyyMMdd_HHmmss>_<look>.<ext>`. Re-editing a saved result replaces the look. It does not add a second suffix (`ExportNaming`).
- Video V2 analyses 10 evenly spaced frames between 10% and 90% of the clip. It drops outlier samples, averages the rest into one filter, and applies that same filter to every frame. If no usable restoration plan remains, the clip falls back to the original UnderBlue correction.
- **Video export sheet:** Original / 1080p / Quick (at most 720p, 30 fps; Pro), each with a High / Standard / Small quality level. The bitrate never goes above the source's average bitrate times the level. The time estimate uses this device's saved time per frame.
- Apple Log and Apple Log 2 clips are decoded with Apple's published curve (`AppleLog`). Only generated clips were tested; real Log footage is still open.
- Sequential GPU-assisted export preserves presentation timestamps and every supported audio track, supports source resolution/4K and optional 1080p without upscaling, and validates the output before offering Save to Photos.
- Export runs no depth inference. A cached device/source policy selects the analysis depth-map size. It does not change the requested resolution, frame rate or dynamic range. Optical flow is not enabled.
- SDR is the default. HDR sources are tone mapped by Apple's compositor for SDR output. SDR export is 10-bit HEVC Main10 with Rec.709 signaling, so smooth water gradients keep their levels. HDR export preserves HLG or PQ in HEVC Main10 with Rec.2020 signaling. No Dolby Vision output claims are made.
- The video and photo editors deliberately show SDR, including a labeled tone-mapped preview for HDR sources. Native EDR preview is unavailable.
- HDR export is offered only after a small actual export/validation succeeds for that source on the iPhone. Simulator UI conservatively disables HDR; the automated tests exercise the real 10-bit pipeline independently.
- Progress follows processed presentation time. Cancellation removes partial output. Backgrounding cancels the export, with a short background task reserved for cleanup.
- Free trial: **3 photo exports, then 1 photo every 24 hours, and 1 video export (first 10 seconds) every 24 hours**, up to 1080p SDR for video. Every free export carries a small UnderBlue watermark in the bottom-right corner; Pro exports have none. The preview never shows the watermark. No limit on importing or previewing. Failed/cancelled exports do not consume the trial. A validated, completed export consumes it; saving can be retried if Photos permission is denied.
- Pro: verified non-consumable **com.underblue.pro**, unlimited photos, full video length, source-resolution/4K and HDR where supported.
- English is the source and fallback language. The included String Catalog follows the iPhone language order and contains Korean, Japanese, Spanish, Simplified Chinese and Traditional Chinese translations. The Translation framework is intentionally not used because UnderBlue has fixed interface copy rather than user-generated text.
- After 3 saves to Photos, the app asks once per version for an App Store rating. Only when online; StoreKit decides whether the sheet shows (`ReviewPrompt`).
- Errors use privacy-safe Unified Logging and local MetricKit reports. Repeated events are aggregated and retained for seven days; nothing is uploaded automatically. The user can prepare, share or delete the report from Diagnostics.

## Purchases

Production ownership comes only from verified StoreKit transactions/current entitlements. Product prices come from `Product.displayPrice`.

Create `com.underblue.pro` as a non-consumable in your own App Store Connect application before testing real sandbox purchases. No App Store Connect account/product has been configured by this implementation.

`UnderBlueTests/UnderBlue.storekit` is a **local test configuration**. Its $4.99 price is test data, not a proposed or configured production price. Automated tests use `SKTestSession`. To try the local purchase screen manually, choose that configuration in the scheme's Run → Options → StoreKit Configuration. The default Run scheme uses the real StoreKit environment and does not grant mock Pro access.

## Build and test

Built using Xcode 27 / iOS 27 SDK, with deployment target 26.0 and runtime tests on iOS 26.2.

```sh
xcodebuild -project UnderBlue.xcodeproj -scheme UnderBlue \
  -destination 'platform=iOS Simulator,name=iPhone 16e,OS=26.2' \
  -derivedDataPath .build CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- test
```

Simulator tests must be ad-hoc signed: unsigned app builds cannot exercise Keychain. For UI tests, put a photo and video in the simulator's Photos library and grant add-only Photos access to `com.underblue.app` (the UI suite exercises saving):

```sh
xcrun simctl addmedia booted /path/to/photo.jpg UnderBlueTests/Fixtures/portrait_audio.mov
xcrun simctl privacy booted grant photos-add com.underblue.app
```

The app has a DEBUG-only launch argument for isolated real Keychain storage in UI tests. It does not bypass StoreKit verification and is excluded from Release.

Synthetic media fixtures are checked in. `scripts/make_test_media.py` regenerates the main codec/HDR fixtures using a developer-installed ffmpeg; ffmpeg is not included in the app. `scripts/create_project.py` reproducibly generates the Xcode project, whose source folders synchronize automatically. The app icon is `UnderBlue/Resources/AppIcon.icon` (Icon Composer); see `docs/IconComposer.md`.

See [QA matrix](docs/QA.md), [processing decisions](docs/Architecture.md), and [diagnostics review](docs/Diagnostics.md) for verification and remaining release checks.

The colour algorithm, its decisions and its evaluation are in [ColorAlgorithm](docs/ColorAlgorithm.md). The video pipeline is in [Video V2](docs/VideoV2.md). The scorecard harness is [scripts/color-eval](scripts/color-eval/README.md). Checks still open are in [Verification](docs/Verification.md).

The [Core AI experiment record](docs/CoreAIExperiments.md) preserves the on-device depth comparisons and the decision to keep Core ML. The separate [AI refiner pilot](docs/AIRefinerPilot.md) found no clear perceptual benefit in a 13-photo three-way review, so the [independent AI preset](docs/AIPresetDevelopmentPlan.md) and its add-on are deferred. No AI refiner model is included in the app. The [server model pilot](docs/ServerModelPilot.md) tested Apple's Private Cloud Compute model as a scene labeller. It showed no gain, so no Labs switch exists for it.
