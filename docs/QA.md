# QA matrix

Status reflects automated tests in this repository, except where a row says it was checked by hand. “Device QA” is deliberately not marked complete without physical media/hardware.

| Area | Coverage | Status |
|---|---|---|
| Photo formats | JPEG portrait orientation; generated HEIC; Display P3 output; preview/export pixel comparison; portrait Sony RAW at full size; JPEG output with full-resolution colour (4:4:4); 10-bit HEIC output with the same colour and capture date | Automated pass on simulator and iPhone 17 (RAW needs the DeveloperMedia sample) |
| HDR photos | Gain-map JPEG and HEIC output; headroom kept; SDR image equals the SDR export; SDR sources stay SDR | Automated pass on iPhone 17; the end-to-end test skips on the simulator |
| Import and names | Files type list; share inbox order and cleanup; saved file names | Automated pass |
| Share sheet | Extension UI, activation limits (10 photos or 1 video), Live Photo as a still | Device QA required |
| Filter behavior | Original/0%, 50%, 100%; neutral black/white; red restoration | Automated pass |
| LUT preset | Look table values (`LookTableTests`); pad stays put, the area beside it scrolls, Reset is on screen (`LookPadUITests`) | Automated, added 8 Dec 2026. Pass/fail of the last run not recorded |
| Rotate | Photo and video preview and export turn; point mapping; Mac per-item turn (`PhotoRotationUITests`, `VideoRotationUITests`, `BatchEngineTests`) | Automated. Video UI test passed 16 Nov 2026; photo last run not recorded |
| Batch memory | Save All goes on after iOS memory warnings | Checked by hand: 3 of 3 with an ARW, iPhone 17, 9 Dec 2026 |
| SDR codecs | H.264 and HEVC | Automated pass |
| Resolution | 1080p; generated 4K; no upscaling; portrait dimensions | Automated pass |
| Timing | 24/30/60 fps; variable presentation timestamps; 10-second trial boundary | Automated pass |
| Audio | AAC audio present and absent; audio track count and duration | Automated pass |
| Orientation | Portrait metadata is baked; output transform is identity; source/output pixels compared | Automated pass |
| Cancellation | Before start and during export; no partial output remains | Automated pass |
| Long export | Two-minute 3,600-frame sequential export; bounded post-warmup memory after output-pool cap | Automated pass |
| Video V2 logic | Device/source policy separation; thermal analysis degradation; per-channel confidence; persistent environment reset; false-reset suppression; timestamp plan lookup; stale preview rejection | Automated pass |
| HDR input/output | HLG and PQ 10-bit detection; HDR→SDR; HLG/PQ Main10 signaling; highlight values above SDR white | Automated pass on simulator codecs |
| SDR 10-bit (12 Dec 2026) | SDR export is HEVC Main10 with Rec.709 tags; validator rejects an 8-bit SDR file; HDR→SDR through the 10-bit composition output; preview/export match (`VideoPreviewExportMatchTests`) still within tolerance; plays in Photos and shares to common apps | Export, HDR→SDR, the validator's 10-bit check on real exports and the preview match: automated pass on the simulator and an iPhone 17 (13 Dec 2026). Rejecting an 8-bit file, playback in Photos and sharing: not run yet |
| Dolby Vision | No output claim; base HDR compatibility only | Device QA required |
| Trial | 3 photos, then 1 photo every 24 hours; 1 video every 24 hours; 10 seconds; clock set back or forward; 1.1.9 Keychain value migrates; rollback after failure/interruption; real Keychain round trip (`TrialTests`) | Automated pass |
| Trial changes (12 Dec 2026) | Batch uses each saved photo and refunds only the rest after an interruption; unavailable trial read again; the Mac reads a trial saved by an earlier version | Automated pass (`TrialTests`, Mac `KeychainTrialTests`, 13 Dec 2026). A move to the data protection keychain was taken out: only the App Store build could run it |
| Video export heat wait (13 Dec 2026) | Waits up to 60 s at critical heat; the progress card says so; stays paused while the app is off screen; writes every frame after that | Automated pass with a set heat state (`VideoTests`). The card was read on screenshots in English, Korean and Spanish. A hot iPhone: not run yet |
| Audio track failure (13 Dec 2026) | The export ends and reports the track's own error | Automated pass (`VideoTests`) |
| Large photos (13 Dec 2026) | 24.5, 28 and 48 MP, SDR and HDR, are saved; the gain map is not empty; eight in a row show no message | Pass on an iPhone 17. Jake saved a 24 MP photo by hand (13 Dec 2026) ([Verification](Verification.md)) |
| Large photo, little free memory (13 Dec 2026) | iPhone: a message instead of a closed app; Mac: no stop | Pass on an iPhone 17 ([Verification](Verification.md)) |
| Watermark | Free photo and every free video frame carry the mark in the bottom-right corner; other pixels unchanged; only free exports set the mark (`WatermarkTests`); a Pro batch photo has no mark, a free one has it (`BatchEngineTests`, Mac) | Automated pass |
| StoreKit | Real App Store sandbox: buy; Restore Purchase; Pro returns after delete and reinstall without Restore Purchase | Sandbox pass by hand (Jake, 29 Sep 2026). `PurchaseTests` are not run, by decision (29 Sep 2026) |
| Localization | English source/fallback; Korean, Japanese, Simplified Chinese, Traditional Chinese; localized errors and Photos usage string | Automated bundle pass |
| Diagnostics | Failure classification, nested errors, bounded retry, privacy sanitization, burst aggregation and report size | Automated pass |
| UI | Home, paywall, Photos picker, photo editor, compare, export sheet, save and the second free photo; landscape video editor | Simulator UI test |

## Physical-device release matrix

Run these before an App Store release:

- JPEG, HEIC and Adaptive HDR photos from current iPhones; verify actual Photos metadata and wide-color rendering. Save one HDR photo as HDR and as SDR, and compare both in Photos.
- Camera RAW: iPhone ProRAW DNG and one other camera (ARW, CR3 or NEF). Check full resolution, preview speed and memory.
- Share sheet from Photos and from Files, and Import from Files with an iCloud Drive file that is not downloaded yet. Check the saved file names in Photos.
- GoPro, DJI Osmo Action and Insta360 samples: H.264/HEVC, 8/10-bit, 1080p/4K, 30/60 fps, portrait/landscape, variable timing, with/without audio.
- iPhone HLG/Dolby Vision, external-camera HLG/HDR10 and unusual compatible Dolby Vision clips. Inspect every result in Photos, QuickTime/AVAsset and a metadata tool. Confirm UnderBlue never labels output Dolby Vision.
- Multi-minute and long 4K exports on the oldest supported iPhone. Measure peak memory, thermal behavior, sustained frame rate and free-space estimates with Instruments.
- Run the dedicated [Video V2 real-world matrix](VideoV2QA.md); specifically inspect temporal color pumping, depth-map popping and environment transitions.
- Background, lock, phone call, memory warning, thermal critical, disk-full and Photos permission-denied flows. Confirm cleanup and trial rollback.
- VoiceOver, Dynamic Type accessibility sizes, landscape layout, long Japanese/Chinese strings and every supported language in pseudolocalization.
- Real App Store sandbox: not purchased, cancel, Ask to Buy/pending, interrupted transaction, refund/revocation and offline StoreKit. Buy, restore and reinstall passed on 29 Sep 2026.
- TestFlight crash/hang: detach the debugger, reproduce, confirm symbolication in Xcode Organizer and inspect the user-shared local diagnostic report.
