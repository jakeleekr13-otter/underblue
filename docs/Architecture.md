# Processing decisions

The initial directory was empty. Development proceeded through building the foundation, passing photo tests, passing SDR export tests, implementing/validating HDR, implementing StoreKit/trial, and running integration/UI QA.

| Directory | Responsibility |
|---|---|
| App | Main-actor editor lifecycle and observable state |
| Models / Import | Photos picker, Files and share-inbox import, temporary ownership, actual AVAsset inspection |
| Processing | Shared color engine, fixed clip analysis, player filtering, HDR policy, HDR photo gain map |
| Export | Sequential reader/writer, original audio packets, options, validation, saved file names, Photos save |
| UnderBlueShare (extension target) | Share sheet entry: copies shared items into the App Group inbox |
| Commerce | Verified StoreKit ownership and durable Keychain trial reservation |
| Views | Native home, editor, export and purchase screens |

## Concurrency (27 Oct 2026)

All targets build in Swift 6 language mode with approachable concurrency on. App, Mac app and both test targets build with no Swift warnings.

| Rule | Why |
|---|---|
| Image work runs inside an actor: `PhotoProcessor`, `VideoExporter`, `VideoRestorationAnalyzer`, `DepthEstimator`. Main-actor models only `await` them. | The main thread never renders. |
| A blocking call from main-actor code (a file copy, a folder walk, a decode pass) goes in a `@concurrent` function. No `Task.detached`. | With approachable concurrency a plain `nonisolated async` function runs on the caller's actor. `@concurrent` moves it off, keeps the caller's priority and cancellation, and shows the intent in the declaration. |
| A pure static helper on a SwiftUI view is `nonisolated`. | A view is main-actor; the helper reads no state, so tests and other actors can call it. |
| Shared state read on another thread uses `Synchronization` (`Mutex`, `Atomic`), never a raw pointer. | `FootprintSampler` replaced two raw-pointer samplers in the probe tests: a data race. |
| An `@MainActor` XCTest class overrides `setUp() async throws` and `tearDown() async throws`. | The synchronous overrides are nonisolated and cannot touch main-actor properties. |
| Video is read and written with the receiver API: `outputProvider(for:)` and `next()`, `inputPixelBufferReceiver(for:)` and `inputReceiver(for:)` with `append`, `start()`. No `copyNextSampleBuffer`, `isReadyForMoreMediaData` or pixel buffer adaptor. | The old calls are deprecated in iOS 27 and macOS 27. The new ones exist since 26, the deployment target, so no availability check is needed. |
| In `VideoExporter` each audio track feeds the writer from its own `Task` on the exporter actor. It waits for the reader to start. A track that fails stops the writer, and the export reports that track's error (13 Dec 2026). | The writer interleaves tracks, so a video `append` can wait for audio. A provider read before `reader.start()` ends the app. A task group body could not use the writer under Swift 6 region isolation. |

Large engine files are split into extensions by stage, for example `RestorationEngine+ObjectColour.swift` and `FilterEngine+WaterCalm.swift`. A member another file needs loses `private`, with a comment that names the file. `MacModel.swift` stays one file: a split would make about 20 private members visible to the whole module.

## Color

A reused Metal-backed CIContext works in extended linear Rec.2020 with half-float intermediates. Photos retain wide color through processing and are converted to Display P3 at JPEG or HEIC output. Orientation is baked and EXIF orientation normalized.

Analysis measures a small thumbnail: scene and water colour, bright near-neutral surfaces, red loss, luminance spread and saturation. `ColorCorrection.make` turns these into named values, and `FilterEngine` only applies them. `RestorationEngine.combined` removes the water veil with a depth-aware kernel, then applies the finishing values. Intensity and plan confidence blend the result, so a weak fit gives the plain correction. Photo, batch and video share this path; see [Colour algorithm](ColorAlgorithm.md).

Video analyzes about one keyframe per second (10 to 120), splits them into scenes by colour, and gives each scene one analysis, one plan and one constant depth; the values cross-fade over 3 s between scenes (`VideoRestorationAnalysis.moment(at:)`). Preview and sequential export take each frame's values from the same `moment(at:)`, so they match. A scene whose fits all failed borrows the whole clip's plan; with no usable fit anywhere, both paths use the legacy colour correction. Details are in [Colour algorithm](ColorAlgorithm.md). (Until 12 Dec 2026 this paragraph described the older single constant plan from ten samples.)

Device and source profiles select the initial analysis compute policy and retained depth-map size. The policy cadence fields and the environment-change detector (`RestorationEnvironmentDetector`) are not used in the current export path. No per-frame depth inference or optical flow is performed, and analysis policy never changes output resolution, frame rate or SDR/HDR selection. Restoration confidence and per-channel recoverability bound the physical contribution independently of device performance.

## Photo input and output

- JPEG, HEIC and the other ImageIO formats open with `CIImage(contentsOf:)`, expanded to HDR. All colour work then runs on the SDR tone-mapped image.
- Camera RAW opens with `CIRAWFilter`, at Apple's standard SDR rendering. On iOS, `CIImage(contentsOf:)` returned only the embedded preview (1616 px for a 5472 px ARW). The HDR-expanded path was also about 30% darker than the standard rendering.
- Photos export as JPEG or 10-bit HEIC (`ExportOptions.PhotoFormat`). One saved choice (`PhotoFormatStore`) serves the editor and the batch screen.
- Both formats save at quality 1. Below 1, ImageIO wrote JPEG with half-resolution colour (4:2:0). In both formats, quality 0.95 to 0.99 barely changed the error. A JPEG source is already compressed. So each save must add as little loss as possible.
- Measured on a Mac on 28 Sep 2026. Source: the 20 MP Sony ARW `DSC03545`, Natural preset. Error: RMS against the float result, in 8-bit steps. Banding: RMS after a 16 px blur, on a smooth water gradient.

  | Output | Size | Error | Banding |
  |---|---|---|---|
  | JPEG 0.95 (before) | 4.8 MB | 1.29 | 0.50 |
  | JPEG 1.0 | 13.7 MB | 0.73 | 0.50 |
  | HEIC 10-bit 0.95 | 13.1 MB | 0.75 | 0.11 |
  | HEIC 10-bit 1.0 | 25.7 MB | 0.14 | 0.11 |

- Dithering before 8 bits and 8-bit HEIC were also measured. Neither lowered the error on real photos, so neither is used.
- HDR photos can export as a JPEG or HEIC with an ISO gain map. The SDR image in the file is the normal export.
- The HDR version (`PhotoHDR`) is that result times the source's ratio of HDR to tone-mapped SDR, in Rec.2020 luminance. The ratio never darkens and never exceeds the source headroom. So the colour engine never sees HDR values. The video HDR path is different: it filters the HDR frames directly.
- Every photo output is checked before the user sees it. It must hold one image of the chosen type at full size, and HEIC must hold 10 bits. The HDR check adds two tests: an ISO gain map is present, and the file reopens with headroom above 1.
- The simulator opens every gain-map photo with headroom 1. So HDR photo export can only be verified on an iPhone.
- Exported photos keep the source's EXIF (capture dates with their time-zone offsets, exposure, lens) and the camera's make and model, so a corrected photo sits next to its original in Photos. Location, pixel dimensions, the EXIF colour space, maker notes and thumbnails are not copied (12 Dec 2026).
- Saved names come from `ExportNaming`: `<source>_UnderBlue_<look>.<ext>`. Photos keeps the name through `PHAssetResourceCreationOptions.originalFilename`.
- Live Photos are treated as still photos. This is a product decision (28 Sep 2026).

## Import sources

- The Photos picker gives access to the picked items only.
- Files offers the types this device decodes, read at run time: `CGImageSourceCopyTypeIdentifiers()` for images (RAW included) and `AVURLAsset.audiovisualContentTypes` for movies. A coordinated read downloads an iCloud Drive file before the copy.
- Share sheet: `UnderBlueShare` copies each share into its own folder in the App Group container (`SharedInbox`). The folder stays hidden from the app until the copy is complete.
- Then the extension opens `underblue://share` (`SharedInbox.openURL`). iOS has no public call for a share extension to open its app. So the extension asks the `UIApplication` object on its responder chain. A full share opens UnderBlue at once. A partial share waits for the Open button, so the person sees what was left out. If iOS refuses, the sheet asks the person to open UnderBlue.
- The app opens the newest complete share when its home screen is visible. A newer share replaces an unopened one. An open editor is never replaced. A partial share older than one hour is deleted.
- Every source ends as a temporary copy that the app owns (`TemporaryFiles`). Then one rule set applies: one item opens the editor, and several photos open the batch screen (Pro). Videos open one at a time.

## Video

The exporter reads sequentially, renders into a reusable writer pixel-buffer pool, and releases each sample in an autorelease pool. It retains no array of video frames. Audio is passed through in its original compressed form with original timestamps and track count. If the output container cannot accept it, the operation fails instead of silently deleting audio. Orientation is baked into pixels; output transform is identity.

For HDR→SDR, AVAssetReaderVideoCompositionOutput uses an explicitly Rec.709 Apple composition with sourceTrackIDForFrameTiming, preserving variable timing. This avoids the direct PQ decoder-to-BGRA transfer failure observed on the simulator. The editor uses the same Apple SDR composition policy before shared filtering.

Since 12 Dec 2026 every export is written as 10-bit 4:2:0 HEVC Main10, SDR included, and `OutputValidator` requires 10 bits for SDR too. An SDR source is still decoded to 8-bit BGRA. An HDR source exported as SDR comes out of the composition as 10-bit Rec.709 YUV instead of BGRA. `HDRTests`, `VideoTests` and `VideoPreviewExportMatchTests` pass with it on the simulator (13 Dec 2026). It has not been run on a device.

For HDR, decode stays in native 10-bit YUV. HLG stays HLG; PQ stays PQ. Pixel buffers and writer settings agree on transfer function, Rec.2020 primaries/matrix and HEVC Main10. HDR dynamic metadata insertion/preservation is disabled because pixel processing changes the image. Intermediate buffers are not converted to 8-bit. Automated tests verify that encoded highlights still exceed SDR reference white, not just that the container carries HDR flags.

Public Apple APIs can regenerate some Dolby Vision 8.4 metadata, but UnderBlue deliberately does not enable or advertise this. Real Dolby Vision and external camera compatibility have not been certified. When Apple's decoder accepts compatible Dolby Vision HLG/PQ base layers, the output is plain HLG/PQ, or SDR.

The writer copies the source's capture date, make and model as QuickTime metadata, so Photos files a corrected clip by its capture day and not by the export day. Location is not copied, as for photos (12 Dec 2026).

After export the app checks codec, dimensions, orientation, duration, audio track count, transfer/gamut, HDR bit depth, encoded sample count and native-range decodability. Unit tests separately compare variable presentation timestamps and portrait pixels against the source. A successful writer completion alone does not expose a file to the user.

## Trial and lifecycle

Trial rules (2 Nov 2026): 3 free photo exports, then 1 photo every 24 hours; 1 free video export (first 10 seconds, 1080p SDR) every 24 hours. The wait counts from the last free export in absolute time, so a time-zone change does nothing and a clock set back gives nothing. `TrialPolicy` holds the rules; `ExportOptions.applyTrial` is the one place that sets the free limits and the watermark (`Watermark`, export only, never in the preview). A trial reservation is durably written before work begins. Successful validation commits consumption; failure/cancellation rolls it back. A pending reservation after a crash is refunded on the next launch because no deliverable was exposed. Keychain failure fails closed, and the Keychain is read again on the next export attempt and when the app becomes active, so a read that failed before the first unlock does not last until relaunch. A batch run uses each free photo the moment it is saved (`TrialStore.use`), so an app ended mid-run refunds only the unsaved rest. On the Mac the trial item lives in the data protection keychain; a legacy file-keychain item is moved over on the first read, and the legacy keychain stays in use if the entitlement is missing (12 Dec 2026, not run on a Mac yet). No device fingerprinting is used.

Verified StoreKit purchase results, transaction updates and current entitlements control Pro ownership. Generation tracking prevents an older asynchronous entitlement read from overwriting a newer transaction update. Cancellation and pending approval do not unlock Pro.

Save requests add-only Photos permission. Denial retains the completed file for retry. Partial exports are removed after reader/writer cancellation; abandoned imports are cleaned after 24 hours. Storage is checked before import copying and export. Backgrounding cancels rather than claiming indefinite background execution.

## Apple references

API signatures/availability were checked against the installed SDK. Relevant public documentation:

- [Apple HDR and Dolby Vision AVFoundation guidance](https://developer.apple.com/av-foundation/Incorporating-HDR-video-with-Dolby-Vision-into-your-apps.pdf)
- [Editing HDR video with AVFoundation](https://developer.apple.com/videos/play/wwdc2020/10009/)
- [Core Image content headroom](https://developer.apple.com/documentation/coreimage/ciimage/contentheadroom)
- [Tone-map headroom filter](https://developer.apple.com/documentation/coreimage/citonemapheadroom)
- [Required-reason API declarations](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype)
