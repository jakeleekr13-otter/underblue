# UnderBlue for Mac — App Store release prep

Created: 2026-10-20. Updated: 2026-10-20 (later the same day). The Mac app is built; see [MacApp.md](MacApp.md) for the state. This file is stage 8 of that plan.
It is based on [AppStoreRelease.md](AppStoreRelease.md) and [AppStoreMetadata.md](AppStoreMetadata.md) (iOS).

## Current release: Mac 1.0.4 (build 5), 13 Dec 2026

- Uploaded on 13 Dec 2026, as iPhone 1.1.20 (26). Submitted for App Review the same day through the App Store Connect API. Jake asked for it. State right after: `WAITING_FOR_REVIEW`. It is released automatically after approval.
- What's New is the only new store text. All other fields, the screenshots and the review contact equal 1.0.3 (API, 13 Dec 2026).
- Archive: `~/Library/Developer/Xcode/Archives/2026-12-13/UnderBlue Mac 1.0.4 (5).xcarchive`. Checked: app and share extension are both 1.0.4 (5); arm64; sandbox and App Group; dSYMs for both. `scripts/check_hardening.sh`: PASS.
- New since 1.0.3: the capture details in photos and videos, 10-bit SDR video, and the new render of photos above 15 MP, as on the iPhone.
- The trial stays in the keychain that 1.0.3 uses. A move to the data protection keychain was taken out before the release. Only the App Store build has the right it needs (`com.apple.application-identifier`), so it could not be tested.
- Tests (13 Dec 2026): Mac 32 passed, 2 skipped, 0 failed.

## Mac 1.0.3 (build 4), 10 Dec 2026 (history)

Live on 13 Dec 2026 (API: `READY_FOR_DISTRIBUTION`).


- 1.0.3 (4) was uploaded to App Store Connect on 10 Dec 2026 with `xcodebuild -exportArchive` (method `app-store-connect`, destination `upload`, symbols included). The upload succeeded and was processing.
- Submitted for App Review by Jake on 10 Dec 2026. State on 10 Dec 2026: `WAITING_FOR_REVIEW` (App Store Connect API).
- Archive: `~/Library/Developer/Xcode/Archives/2026-12-10/UnderBlue Mac 1.0.3 (4).xcarchive`. Checked: app and share extension are both 1.0.3 (4); arm64; both sandboxed with the App Group `M3HJ7YK7N7.group.com.underblue.mac`; `en`, `es`, `ja`, `ko`, `zh-Hans`, `zh-Hant` in the app; dSYMs for both. `scripts/check_hardening.sh`: PASS.
- New since 1.0.2: the release hardening (no visible change) and the shorter Help guide.
- Store text: the Mac record gets Korean, Japanese, Simplified Chinese, Traditional Chinese and Spanish (Spain). See "Store text (1.0.4)" below.
- Tests (10 Dec 2026): Mac 32 run, 2 skipped, 0 failed.

## Store text (1.0.4)

Only What's New changes. The other fields stay as approved for 1.0.3. The script reads them from here.

Approved by Jake on 10 Dec 2026 ("do it all").

Entered in App Store Connect on 10 Dec 2026 with `scripts/asc_store_text.py --version 1.0.3 --apply --build 4` (App Store Connect API, shared client in `~/.config/appstoreconnect`):
- Version 1.0.3 created. Build 4 attached (state VALID).
- Six languages: description, What's New, keywords (not English), support URL; app info: name (English), subtitle, privacy policy URL.
- Read back from the API: every field matches this file. A second dry run shows no change left.
- Screenshots: only English has a set. The new languages have none. Not checked here what the store shows for them.

The English description fixes two gaps in the live 1.0.2 text (App Store lookup, 10 Dec 2026):
- The live text says "Try one photo export and one 10-second video for free". The app gives 3 photo exports, then 1 photo every 24 hours, and the first 10 seconds of 1 video every 24 hours, all with a watermark (`TrialPolicy`, Help text).
- The LUT look is not in the feature list. The last Pro sentence has no full stop.

Terms follow the app's own translations (`Localizable.xcstrings`): Correct, the look names, LUT pad words, A folder, Photos library. "Mac" stays out of every text (Guideline 5.2.5, the 1.0 (1) rejection).

### English (U.S.)

UnderBlue brings believable colour and clarity back to underwater photos and videos. It works on a whole folder at once.

Drag in files or folders from Finder. Pick a look. Press Correct. UnderBlue processes the queue and saves each result to the folder you choose or to your Photos library.

Features:
• Batch queue for photos and videos together
• Natural Dive, Tropical and Deep Dive looks
• LUT look: one pad, from cool to warm and from calm to vivid
• Custom look with five adjustment sliders
• Before and after preview for each item
• Rotate each file on its own
• Depth-aware photo and video restoration
• Camera RAW photos supported
• Original-resolution export (4K and HDR)
• Fully on-device. No account, no cloud upload.

Try it free, with an UnderBlue watermark: 3 photo exports, then 1 photo every 24 hours, and the first 10 seconds of 1 video every 24 hours. UnderBlue Pro is a one-time purchase. It removes the watermark and unlocks batch processing, unlimited photos, full-length video and supported 4K and HDR export.

UnderBlue is made for recreational diving memories. It is not a scientific colour-measurement or professional grading tool.

### Korean

UnderBlue는 수중 사진과 영상에서 사라진 색과 선명함을 자연스럽게 되살립니다. 폴더 하나를 통째로 한 번에 처리합니다.

Finder에서 파일이나 폴더를 끌어다 놓고, 효과를 고른 뒤 ‘보정’을 누르세요. UnderBlue가 대기열을 차례로 처리하고, 결과를 지정한 폴더나 사진 보관함에 저장합니다.

주요 기능:
• 사진과 영상을 함께 처리하는 일괄 대기열
• 내추럴 다이브, 트로피컬, 딥 다이브 효과
• 패드 하나로 색감을 바꾸는 ‘LUT’ 효과(차갑게–따뜻하게, 차분하게–선명하게)
• 조절 슬라이더 5개를 갖춘 ‘사용자’ 효과
• 항목마다 보정 전후 미리보기
• 파일마다 따로 회전
• 깊이 인식 사진·영상 복원
• 카메라 RAW 사진 지원
• 원본 해상도로 내보내기(4K 및 HDR)
• 완전한 온디바이스 처리. 계정도, 클라우드 업로드도 없습니다.

UnderBlue 워터마크가 들어간 상태로 무료로 써 볼 수 있습니다. 사진은 3장, 그 후에는 24시간마다 1장, 영상은 24시간마다 1개(처음 10초)를 내보낼 수 있습니다. 일회성 구매인 UnderBlue Pro는 워터마크를 없애고 일괄 처리, 사진 무제한, 전체 길이 영상, 4K 및 지원되는 HDR 내보내기를 잠금 해제합니다.

UnderBlue는 레저 다이빙의 추억을 위한 앱이며 과학적 색 측정이나 전문가용 컬러 그레이딩 도구가 아닙니다.

### Japanese

UnderBlueは、水中の写真とビデオに自然な色と鮮明さを取り戻します。フォルダ全体をまとめて処理できます。

Finderからファイルやフォルダをドラッグし、効果を選んで「補正」を押すだけ。UnderBlueがキューを順に処理し、結果を指定したフォルダか写真ライブラリに保存します。

主な機能：
• 写真とビデオをまとめて処理できるバッチキュー
• ナチュラルダイブ、トロピカル、ディープダイブの3つの効果
• パッドひとつで色合いを変える「LUT」（クール〜ウォーム、おだやか〜ビビッド）
• 5つの調整スライダーを備えた「カスタム」
• 項目ごとの補正前後のプレビュー
• ファイルごとに回転
• 深度を考慮した写真とビデオの補正
• カメラのRAW写真に対応
• 元の解像度で書き出し（4K・HDR）
• 完全オンデバイス処理。アカウント不要、クラウドへのアップロードなし。

UnderBlueの透かし入りで無料で試せます。写真は3枚、その後は24時間ごとに1枚、ビデオは24時間ごとに1本の最初の10秒を書き出せます。UnderBlue Proは買い切りです。購入すると透かしがなくなり、バッチ処理、写真の無制限書き出し、ビデオの全編書き出し、4K書き出し、対応環境でのHDR書き出しが使えるようになります。

UnderBlueはレジャーダイビングの思い出のためのアプリです。科学的な色測定や、プロ向けのカラーグレーディングのためのツールではありません。

### Simplified Chinese

UnderBlue 为水下照片和视频还原自然的色彩与清晰度，并可一次处理整个文件夹。

从“访达”中拖入文件或文件夹，选择效果，然后点按“校正”。UnderBlue 会依次处理队列，并将每个结果存储到你选择的文件夹或照片图库。

主要功能：
• 照片和视频可一起加入的批量队列
• 自然潜水、热带、深潜三种效果
• 用一个调节板调整色调的“LUT”（冷色–暖色，平静–鲜艳）
• 带有 5 个调节滑块的“自定义”
• 每个项目的校正前后预览
• 可单独旋转每个文件
• 深度感知的照片和视频还原
• 支持相机 RAW 照片
• 以原始分辨率导出（4K 和 HDR）
• 完全在设备上处理，无需账户，也不上传到云端。

可免费试用，导出内容带 UnderBlue 水印：可导出 3 张照片，之后每 24 小时 1 张；视频每 24 小时可导出 1 个（仅前 10 秒）。UnderBlue Pro 为一次性购买。购买后去除水印，并解锁批量处理、无限导出照片、导出完整视频、4K 导出，在支持的环境下还可导出 HDR。

UnderBlue 专为记录休闲潜水回忆而设计，不是科学测色工具，也不是专业调色工具。

### Traditional Chinese

UnderBlue 為水下照片與影片還原自然的色彩與清晰度，並可一次處理整個資料夾。

從 Finder 拖入檔案或資料夾，選擇效果，然後按下「校正」。UnderBlue 會依序處理佇列，並將每個結果儲存到你選擇的資料夾或照片圖庫。

主要功能：
• 照片與影片可一起加入的批次佇列
• 自然潛水、熱帶、深潛三種效果
• 用一個調整板調整色調的「LUT」（冷色–暖色，平靜–鮮艷）
• 具備 5 個調整滑桿的「自訂」
• 每個項目的校正前後預覽
• 可個別旋轉每個檔案
• 深度感知的照片與影片還原
• 支援相機 RAW 照片
• 以原始解析度匯出（4K 與 HDR）
• 完全在裝置上處理，無需帳號，也不上傳到雲端。

可免費試用，匯出內容含 UnderBlue 浮水印：可匯出 3 張照片，之後每 24 小時 1 張；影片每 24 小時可匯出 1 部（僅前 10 秒）。UnderBlue Pro 為一次性購買。購買後移除浮水印，並解鎖批次處理、無限匯出照片、匯出完整影片、4K 匯出，在支援的環境下還可匯出 HDR。

UnderBlue 專為記錄休閒潛水回憶而設計，不是科學測色工具，也不是專業調色工具。

### Spanish (Spain)

UnderBlue devuelve un color realista y la nitidez a tus fotos y vídeos submarinos. Procesa una carpeta entera de una vez.

Arrastra archivos o carpetas desde el Finder, escoge un efecto y pulsa Corregir. UnderBlue procesa la cola y guarda cada resultado en la carpeta que elijas o en tu fototeca.

Funciones:
• Cola por lotes para fotos y vídeos a la vez
• Efectos Buceo natural, Tropical y Buceo profundo
• Efecto LUT: un solo panel, de frío a cálido y de suave a vívido
• Efecto Personalizado con cinco controles deslizantes
• Vista previa del antes y el después de cada elemento
• Giro de cada archivo por separado
• Restauración de fotos y vídeos según la profundidad
• Compatible con fotos RAW de cámara
• Exportación en la resolución original (4K y HDR)
• Procesado totalmente en el dispositivo, sin cuenta ni subida a la nube.

Pruébala gratis con marca de agua de UnderBlue: 3 exportaciones de fotos y, después, 1 foto cada 24 horas, y los primeros 10 segundos de 1 vídeo cada 24 horas. UnderBlue Pro es una compra única que quita la marca de agua y desbloquea el procesado por lotes, fotos ilimitadas, vídeos completos y la exportación en 4K y HDR cuando sea compatible.

UnderBlue está pensada para los recuerdos del buceo recreativo. No es una herramienta científica de medición del color ni de corrección de color profesional.

### What's New (1.0.4)

Same note as iPhone 1.1.20 (`AppStoreMetadata.md`).

- English: Improved usability and stability.
- Korean: 사용성과 안정성을 개선했습니다.
- Japanese: 使いやすさと安定性を改善しました。
- Simplified Chinese: 改进了易用性和稳定性。
- Traditional Chinese: 改善了易用性與穩定性。
- Spanish (Spain): Mejoras de usabilidad y estabilidad.

### Promotional text

English only. App Store Connect shows it without a new review. "on your Mac" was removed on 10 Dec 2026 (Jake): no Apple product names in the store text.

- English: Fix the colour of many underwater photos and videos in one batch. Private, on-device processing. No account needed.

### Subtitle

At most 30 characters. English stays as live. The app name stays English in every language: App Store names must be unique, and the iPhone app already uses the translated names.

- Korean: 수중 사진·영상 색 일괄 보정
- Japanese: 水中写真・動画の色をまとめて補正
- Simplified Chinese: 批量还原水下照片与视频的色彩
- Traditional Chinese: 批次還原水下照片與影片的色彩
- Spanish (Spain): Color submarino por lotes

Support URL and Privacy Policy URL: the same as English in every language.

### Marketing URL

The landing page in each language, as the iPhone app uses. Each page links the Mac app (`id6824797138`). All six answered HTTP 200 on 10 Dec 2026.

- English: https://underblue.enheart.me/
- Korean: https://underblue.enheart.me/ko/
- Japanese: https://underblue.enheart.me/ja/
- Simplified Chinese: https://underblue.enheart.me/zh-hans/
- Traditional Chinese: https://underblue.enheart.me/zh-hant/
- Spanish (Spain): https://underblue.enheart.me/es/

### Keywords

The iPhone keywords per language (`AppStoreMetadata.md`, "Keywords") fit the Mac app too. English stays as live.

## Mac 1.0.2 (build 3), 8 Dec 2026 (history)

- 1.0.2 (3) was uploaded to App Store Connect on 8 Dec 2026 with `xcodebuild -exportArchive` (method `app-store-connect`, destination `upload`, symbols included). The upload succeeded and was processing.
- Submitted for App Review by Jake on 8 Dec 2026. Released on 8 Dec 2026 at 18:26 UTC (App Store lookup, 10 Dec 2026, id `6824797138`).
- Release note: the English line of `AppStoreMetadata.md`, "What's New (1.1.17)".
- Archive: `~/Library/Developer/Xcode/Archives/2026-12-08/UnderBlue Mac 1.0.2 (3).xcarchive`. Checked: app and share extension are both 1.0.2 (3); dSYMs for both.
- New since 1.0.1: the LUT preset with its 2D pad in the inspector (`LUTPresets.md`).
- Tests: not run for this upload.

## Mac 1.0.1 (build 2), 17 Nov 2026 (history)

- 1.0 (1) passed App Review (Jake, 17 Nov 2026).
- 1.0.1 (2) was uploaded to App Store Connect on 17 Nov 2026 with `xcodebuild -exportArchive` (method `app-store-connect`, destination `upload`, symbols included). The upload succeeded and was processing.
- Release note (Jake, 17 Nov 2026): "Improved usability and stability." The Mac record has English only, so only the English note was entered.
- Submitted for App Review by Jake on 17 Nov 2026.
- Archive: `~/Library/Developer/Xcode/Archives/2026-11-17/UnderBlue Mac 1.0.1 (2).xcarchive`. Checked: app and share extension are both 1.0.1 (2); arm64 only; both are sandboxed with the App Group `M3HJ7YK7N7.group.com.underblue.mac`; dSYMs for both.
- The build comes from `main` at the time of the upload. It has the Mac changes made after 1.0 (1), for example the new free trial and the video preview zoom.
- Tests: not run for this upload.

Rules for this file:
- Values marked **unverified** come from memory or from the plan. Check them in App Store Connect or Xcode first.
- Nothing here is submitted. A ticked box names what was done on 20 Oct 2026 and where to see it.

## Decisions already made

| Item | Value | Source |
|---|---|---|
| Separate app record | Yes. Not Universal Purchase. | Jake, 20 Oct 2026 |
| Bundle ID | `com.underblue.mac` | MacApp.md decision 1 |
| Share extension bundle ID | `com.underblue.mac.share` (proposed) | MacApp.md decision 6 |
| App price | Free download | MacApp.md decision 2 |
| Pro product | Non-consumable, one-time, lifetime. `com.underblue.mac.pro` (proposed). | Jake, 20 Oct 2026 |
| Pro price | 19.99 USD (base price). iPhone Pro is 25,000 KRW. Check the KRW and other prices that App Store Connect generates. | Jake, 20 Oct 2026 |
| Minimum OS | macOS 26, Apple silicon only | MacApp.md decision 3 |
| Store | Mac App Store only, sandboxed | MacApp.md decision 4 |
| Target user | Mac users who may own an Android phone and no iPhone | Jake, 20 Oct 2026 |

## Release gates (same idea as iOS)

An App Store Connect form being complete does not override these.

1. Colour: stage 6 of MacApp.md is done. Gate and m5 numbers exist for the Mac render.
2. Batch: stage 3 test passes (3 photos + 2 videos → 5 valid files).
3. Purchase: stage 5 manual sandbox check. Done on 20 Oct for buy and export. Open: Pro after a relaunch, Restore Purchase (no StoreKit tests).
4. Screenshots come from the final build, not from an earlier one.

## Part A — Can prepare now (no build needed)

- [x] The Mac app record exists in App Store Connect (the IAP below is attached to it). Platform: macOS.
  - Name: `UnderBlue - Underwater Photos` (29 characters; Jake, 28 Oct 2026). The iOS app is `UnderBlue - Underwater photo`.
  - Rejected name: `UnderBlue for Mac - UW photo`. App Review rejected 1.0 (1) on 27 Oct 2026 under Guideline 5.2.5: "for Mac" in the app name. Do not use Apple product names (Mac, iPhone) in the name or the description.
  - Resubmitted on 28 Oct 2026 with the same build, 1.0 (1). Only the metadata changed (Jake).
  - SKU: `UNDERBLUE-MAC-001` (proposed). It cannot change later.
  - Primary language: English (U.S.). Category: Photo & Video.
- [x] Register the Mac bundle IDs in the Developer portal: app and share extension. Done by Jake; Xcode signing was checked for both targets.
- [ ] Age-rating questionnaire. Same answers as iOS. Expected 4+.
- [ ] Copyright owner and App Review contact. Same as iOS.
- [ ] App Privacy answers. Copy the iOS answers (see AppStoreRelease.md, "App Privacy declaration"). Check each line against the Mac support process.
- [ ] Support URL, Privacy Policy URL and emails. Same as iOS. Add one line to the support site: "UnderBlue for Mac".
- [x] After the release: put the Mac App Store link on the website. Done 17 Nov 2026: `MAC_APP_STORE` is `https://apps.apple.com/app/id6824797138`.
  - Set `MAC_APP_STORE` in `underblue-support/_build/build_landing.py`, rebuild and push.
  - Then the Mac section shows a Mac App Store badge instead of "coming soon" (see AppStoreRelease.md, "Website").
- [x] Create `com.underblue.mac.pro`: non-consumable. Status "Prepare for Submission". Price 19.99 USD; Jake checked the generated prices. The review screenshot is `AppStoreAssets/IAP/Mac/mac-pro-review-1280x800.png`. Display name and description: not written yet (part 3 of the metadata review).
- [ ] Draft the metadata (Part C below). Jake reviews the English text.
- [ ] Decide Family Sharing for the IAP. Default: off, like iOS. It cannot be undone.

## Part B — After the build exists

Xcode configuration to set in stage 1 and check at archive time:

- [ ] Target `UnderBlueMac`: `SDKROOT = macosx`, deployment target 26.0, architecture arm64 only.
- [ ] App Sandbox on. Entitlements: user-selected files (read-write), Photos library, app group.
- [ ] App group ID. **Unverified:** the Mac App Store may need a team-ID prefix on the group ID. Check at stage 1, before the first archive.
- [ ] Output folder uses a security-scoped bookmark. Test: pick a folder, quit, relaunch, export. It must still write. Not measured yet. The "Show in Finder" link after a relaunch uses the same bookmark.
- [x] Encryption: `ITSAppUsesNonExemptEncryption = NO`. Category `public.app-category.photography`. Both keys are in the built Info.plist.
- [x] Privacy manifest. `PrivacyInfo.xcprivacy` is in the built Mac app. Recheck the required-reason APIs for Mac-only code before the upload.
- [x] Hardened Runtime on. Signing: Automatic, team `M3HJ7YK7N7`. Both are set in the project.
- [ ] Version and build numbers match in the app and the share extension.
- [ ] Archive. Run **Validate App** before **Distribute App**. Check the archive has the share extension and both profiles carry the app group.
- [ ] Review the UI as the reviewer will: first launch, trial, paywall, restore purchase, redeem code.

App icon and Help:
- [x] The Mac app uses the iPhone icon, `UnderBlue/Resources/AppIcon.icon` (Icon Composer), since 24 Oct 2026. The draft icon set is removed. See `IconComposer.md`.
- [x] Help window and About panel. Help shows the Apache-2.0 license of the depth model, as the iPhone app does. `ComplianceTests` checks it.
- [x] About shows `© 2026 Enheart` (`NSHumanReadableCopyright`). In App Store Connect the Copyright field takes `2026 Enheart`, without the © sign and without a URL.

Screenshots:
- [x] Mac screenshot size. App Store Connect accepts 2880×1800, 2560×1600, 1440×900 and 1280×800 (text shown on the upload page, pasted by Jake).
- [x] Five captioned shots, 2560×1600, in `AppStoreAssets/Screenshots/mac-en-US/final`. They come from an unsigned Debug build of the same sources, **not** from the final build. Retake them if the release build looks different. Media: developer-owned only; the two-diver wreck photo is cropped so no other person shows. The set:
  1. Fix a whole dive in one batch (queue with photos and a video)
  2. Bring back the real colour (wreck before and after)
  3. Drop in a folder. Walk away. (batch in progress)
  4. Video, fixed too (the iPhone video frames)
  5. Pick a look. Set the strength. (Custom sliders)
  Earlier plan, replaced:
  1. Batch window with a mixed queue
  2. Before/after preview
  3. Looks and Custom sliders
  4. Finder drag and drop
  5. On-device, no account
- [x] IAP review screenshot: the Mac paywall at 1280×800 with $19.99 (local StoreKit file), feature list, Restore Purchase and Redeem Code.
- [ ] Do not use UIEB benchmark images (non-commercial licence).

## Part C — Metadata draft (English, for Jake's review)

Not final. Jake asked on 20 Oct for more emphasis on batch jobs. A rewrite is pending his review, in three parts: 1 screenshot captions (approved, done), 2 metadata, 3 review notes and IAP text. Claims marked **confirm** depend on checks not done yet.

**Subtitle:** `Batch underwater colour fix`

**Promotional text:** Fix the colour of many underwater photos and videos in one batch. Private, on-device processing. No account needed.

**Description:**

UnderBlue brings believable colour and clarity back to underwater photos and videos. It works on a whole folder at once.

Drag in files or folders from Finder. Pick a look. Press Correct. UnderBlue processes the queue and saves each result to the folder you choose.

Features:

• Batch queue for photos and videos together (**confirm** limit after stage 3)
• Natural Dive, Tropical and Deep Dive looks
• Custom look with five adjustment sliders
• Before and after preview for each item
• Depth-aware photo and video restoration
• Original-resolution export (**confirm** 4K and HDR on Mac after stage 6)
• Works with files from any camera or phone (**confirm** formats after the format check)
• Fully on-device. No account, no cloud upload.

Try it free, with an UnderBlue watermark: 3 photo exports, then 1 photo every 24 hours, and the first 10 seconds of 1 video every 24 hours. UnderBlue Pro is a one-time purchase. It removes the watermark and unlocks batch processing, unlimited photos, full-length video and supported 4K and HDR export. (**Confirm** the Pro feature list with the Mac paywall.)

UnderBlue is made for recreational diving memories. It is not a scientific colour-measurement or professional grading tool.

**Keywords (draft):** underwater,diving,scuba,snorkel,batch,color,colour,restore,photo,video,reef,ocean,marine

**Review notes (draft):**

UnderBlue processes imported photos and videos entirely on the device. No account or cloud service is used. The free trial allows 3 photo exports, then 1 photo export every 24 hours. It also allows 1 video export every 24 hours, limited to the first 10 seconds. Every free export carries a small UnderBlue watermark. Without Pro, one run takes at most the free exports left (the 3 welcome photos and 1 video); larger batches are a Pro feature. UnderBlue Pro is the non-consumable product `com.underblue.mac.pro`. The output folder is chosen by the user and kept with a security-scoped bookmark. Diagnostics stay on the device and are shared only when the user uses the system share sheet. **Confirm** the trial limits after stage 5.

Korean text: write after Jake approves the English text.

**Review notes must also say where the purchase is.** App Review Guideline 2.1(b) asks that in-app purchases are visible to the reviewer. Add: "Buy, Restore Purchase and Redeem Code are in the app menu: UnderBlue > UnderBlue Pro…". Not added to the draft yet.

## Part D — Likely review questions

| Risk | Prepare |
|---|---|
| Reviewer cannot find the Pro feature | Review notes say larger batches are Pro. Paywall names batch. |
| Reviewer has no underwater media | Ship no sample media. Say in the notes that any photo or video works. **Unverified:** whether review needs sample files. |
| Sandbox write failure after relaunch | Run the bookmark test above before every upload. |
| Metadata claims what the app does not do | Check every "confirm" line against the build. |
| Name clash with the iOS record | Check the name before creating the record. |

## App Review Guidelines check (20 Oct 2026)

Source: the guidelines page, read on 20 Oct 2026 up to character 100000 of 114428. The rest is unread. The Human Interface Guidelines were not read.

| Rule | Result |
|---|---|
| 2.4.5(i) sandbox | Pass. Entitlements: app sandbox, user-selected files, Photos library, app group. No exceptions. |
| 2.4.5(ii) one bundle | Pass. The share extension is inside the app. No build scripts. |
| 2.4.5(iii) no auto start | Pass. No login item or background process code. |
| 2.4.5(iv) no code download | Pass. No network code. The depth model is in the app. |
| 2.4.5(vi) no license keys | Pass. Redeem Code uses Apple's own sheet. |
| 2.4.5(vii) updates | Pass. No updater code. |
| 2.4.5(viii) current OS | Pass. Minimum macOS 26.0. |
| 2.4.5(ix) one bundle for languages | Pass. The string catalog is in the app. |
| 3.1.1 restore | Fixed on 20 Oct. It was reachable only from a blocked export. The app menu now has "UnderBlue Pro…". |
| 5.1.1(i) privacy link in app | Pass. About and Help link to the policy. Also needed in the App Store Connect field. |
| 5.1.1(ii) purpose strings | Pass. Photos is add-only and the text matches. |
| 2.1(b) IAP visible | Open. The review notes must name the menu item (see Part C). |
| 2.1(a) no placeholders | Pass for the icon: the final Icon Composer icon since 24 Oct 2026. |

## Hardening

Jake (26 Oct 2026): do this before the next Mac build. Mac App Store binaries have no encryption. On this Mac, Magnet and Input Recorder had 0 `LC_ENCRYPTION` load commands. So a download alone exposes the binary and `default.metallib`.

Steps:

1. Build a real archive (Mac). Measure `strings`, `nm` and the metallib.
2. Set Release `SWIFT_REFLECTION_METADATA_LEVEL`. Test SwiftUI, `@Observable` and Codable after the change.
3. Rename the stitchable kernels and their arguments to meaningless names. The math stays in the IR (AIR). Only the meaning is hidden.

Done on 10 Dec 2026 (branch `mac-hardening`), for the next Mac build:

- Step 2: Mac Release uses `without-names`, not `none`. It removes the field names and keeps the type metadata that SwiftUI and generics read. The iPhone target is unchanged.
- Step 3: each `.metal` file keeps its readable names and adds `#define` lines that swap the kernel and argument names for `k01`…`k28` and `zq01`…. Swift loads kernels through `KernelName` in `MetalKernels.swift`. `KernelNameTests` (iOS and Mac) checks that all 28 load, because a wrong name only makes the owner fall back.
- Check: `scripts/check_hardening.sh <archive>` exits 0 only when none of the names in the table below is left.

Mac archives of 10 Dec 2026 (`main` at 1.0.2 (3), before and after):

| Check | Before | After |
|---|---|---|
| `__swift5_reflstr` | 11,080 bytes | 280 bytes (associated type names such as `RawValue`, `ID`, `AllCases`) |
| Swift field names (`waterRedness`, `redCeiling`, `violetGuard`, `physicalWeight`, `lightGradient`) | 1 each | 0 |
| `UnderBlue…` names in `default.metallib` | 54 | 0 |
| Argument names (`betaDirect`, `recoverability`, …) in `default.metallib` | present | 0; now `zq01`… |

Tests (10 Dec 2026):

- Mac tests, Release configuration (`without-names` on, `ENABLE_TESTABILITY=YES`): 32 run, 2 skipped, 0 failed.
- Mac tests, Debug: 32 run, 2 skipped, 0 failed. iOS unit tests (iPhone 17 simulator): 350 run, 14 skipped, 0 failed. `KernelNameTests` pass on both.
- The archived Release app opened on this Mac. The window, the LUT pad and the saved choices (pad position, HEIC) showed. A photo export in the archived app was not tried.
- Same output before and after (Mac, Release, `BatchEngine`): 3 real photos (2 JPEG, 1 Sony ARW) and 2 real clips (1080p dive clip, GoPro `GX017598.MP4`), Natural Dive and Deep Dive. Every photo and every compared video frame (10%, 50%, 90%) had a pixel difference of 0. One earlier "before" run gave the two JPEGs a difference of up to 6 steps (mean 0.1-0.17) in Natural Dive. A second "before" run matched the "after" runs byte for byte. So one run differed from another of the same build. The cause was not found.
- iOS UI tests: two batch save tests failed at first ("No save summary"). Cause: the simulator had no Photos add access, or `BatchFlowTests` had reset it, and the free batch test did not answer the system prompt. Fixed in the test (it now taps Allow). After the fix: 18 run, 3 skipped, 0 failed. Skipped: the Pro batch flow (needs Pro) and the two Rotate tests (need `UI_TEST_PHOTO`, `UI_TEST_VIDEO`). The 3 localized screenshot tests need `SCREENSHOT_LANGUAGE`.

Still readable after the change:

- Stored property names of Swift classes, for example `shoulderKernel`, `waterEstimator`, `restorationEngine`. Every Swift class on Apple platforms carries an Objective-C ivar list with these names (`__objc_methname`). No build setting removes them. The values and formulas are in structs and kernels, which are hidden.
- `LC_ENCRYPTION_INFO_64` was not re-checked.

Measured on the iPhone 1.1.7 (13) archive (27 Oct 2026):

| Check | Result |
|---|---|
| `nm -U` (defined symbols) | 1 (`__mh_execute_header`). The archive strips symbols. The 23 Oct Release build had 374 `ColorCorrection` symbols; the archive has 0. |
| Swift field names (`waterRedness`, `redCeiling`, `violetGuard`, `physicalWeight`, `lightGradient`) | All 5 are in the binary. `__swift5_reflstr` is 9,816 bytes, `__swift5_fieldmd` 13,540 bytes. Step 2 is still needed. |
| `default.metallib` (183,700 bytes) | Kernel names (`UnderBlueRestoration`, `UnderBlueFinishColor`) and argument names (`betaDirect`, `betaBackscatter`, `recoverability`, `backscatter`) are in it. Step 3 is still needed. |
| `LC_ENCRYPTION_INFO_64` | `cryptid 0` in the archive. The App Store copy was not checked. |

## Open items for Jake

1. Approve the English metadata draft (part 2 of 3 next, then part 3).
2. Final Mac icon: done. It uses the iPhone icon (24 Oct 2026).
3. Confirm the Mac build 1.0 (1) is final. Then the screenshots count as final.
4. Run the signed-build checks: folder write after a relaunch, Finder share menu, Pro after a relaunch, Restore Purchase.
5. Free Offer codes for friends? (iOS method: IAP → Offer Codes, only after the app is approved.)
6. Japanese and Chinese translations have no native review. Ship as they are, or review first?
7. Review the changed review-notes sentence about free runs (Part C, 4 Nov 2026). Paste the notes with the next Mac build. Mac 1.0.1 (2) shipped the new trial; whether the notes were pasted is not recorded.
