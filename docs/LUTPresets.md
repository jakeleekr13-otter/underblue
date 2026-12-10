# LUT presets — plan

Status (8 Dec 2026): the LUT preset and its pad are in the app (L7, iPhone editor, iPhone batch, Mac). The dot starts at the centre: the auto position (L5) and the guard run (L4) are still open.

Released in iPhone 1.1.17 (23) and Mac 1.0.2 (3). Both are on the App Store (lookup, 10 Dec 2026).

History: on 26 Oct 2026 Jake was not sure the presets were needed. On 7 Dec 2026 he decided to build them.

## Goal

A built-in preset that adds a look on top of Natural. The user drags one dot on a 2D pad to change the look. The app places the dot for each photo or video scene by itself. The user can tap the preset and do nothing else.

- The pad works like the Photographic Styles pad in the iPhone Photos app: one dot, two axes.
- It works on RAW, JPEG and video, photo and batch.
- Minimum OS stays iOS 26 and macOS 26. The APIs below exist there.

## Terms

- **3D LUT**: a table that maps each input colour (red, green, blue) to an output colour. A common size is 17 x 17 x 17 cells. Values between cells are interpolated.
- **Look function**: our own function with two parameters, one per pad axis. It turns a corrected colour into a styled colour.
- **Pad position**: the dot on the pad, two values from -1 to 1.
- **Auto position**: the pad position the app picks from the scene values.

## Facts this plan rests on

| Fact | Source |
|---|---|
| A single LUT maps the same input colour to the same output colour everywhere in the frame. | Definition of a 3D LUT |
| Our correction treats the same colour differently by depth, local light and water or subject. | `RestorationEngine.combined`, `RestorationEngine.restore` (local veil) |
| So a single LUT cannot replace the whole correction. It can hold a look on top. | The two rows above |
| Core Image applies a 3D LUT on iPhone and Mac with no extra library. `extrapolate` (values outside 0 to 1) needs iOS 16. | `CIColorCube`, `CIColorCubeWithColorSpace` (SDK headers) |
| Core Image can mix two LUTs per pixel by a mask. | `CIColorCubesMixedWithMask` (SDK header) |
| RAW, JPEG and video all pass through `RestorationEngine.combined`. | `docs/ColorAlgorithm.md`, "Purpose and product rules" |
| Photos are corrected in SDR. The HDR export re-expands the result afterwards. | `PhotoHDR.swift` |
| HDR video reaches the colour engine with values up to 8. | `RestorationEngine.swift:53` (`maximumOutput`) |
| Each photo already gets automatic values. | `ColorCorrection.make`, `WaterAnalysis` |
| Video holds one value set per scene, with a 3 s cross-fade between scenes. | `docs/ColorAlgorithm.md`, "Pipeline overview" (`sceneFade`) |
| Research has image-adaptive LUTs: a small trained network mixes basis LUTs per image. | [Zeng et al.](https://ar5iv.labs.arxiv.org/html/2009.14468), [INAM](https://www.ncbi.nlm.nih.gov/pmc/articles/PMC9965914/), [DY-LUT](https://arxiv.org/pdf/2607.22801) |
| We use our own logic only. No research code, tables or trained models. Store text must not name papers. | memories `color-algorithm-design`, `app-store-nomination` |

So the look function and the auto position rule are our own. The research only shows that the idea works.

## Decisions (Jake, 24 Oct 2026)

| # | Question | Decision |
|---|---|---|
| 1 | Where the LUT sits | A look on top of Natural. It is a built-in preset. |
| 2 | What the user controls | A 2D pad only. No intensity slider. No list of looks. |
| 3 | How the look is made | One look function. The app computes a 17 x 17 x 17 LUT for each pad position. |
| 4 | Overlap with Custom | Allowed. Custom and this preset are a matter of taste. They are not combined. |
| 5 | Pad axes | Chosen by experiment (L3). |
| 6 | HDR video | Tone-map to SDR, apply the LUT, re-expand. The same structure as the photo HDR export. |
| 7 | Water and subject looks | v1 uses one LUT. Two LUTs mixed by a water matte is a later experiment (L8). |
| 8 | Saved user change | An offset from the auto position, not a fixed position. |
| 9 | Video | One auto position per scene. It follows the existing scene cross-fade. |

### Changes (Jake, 7 Dec 2026)

- Build it. This answers the open question of 26 Oct 2026.
- "LUT" is its own preset, next to Custom. It is not part of Custom.
- Picking another preset resets the dot. Nothing is saved. This replaces decision 8.
- No import of `.cube` files.
- The controls must be easy to use.

### Changes (Jake, 10 Dec 2026)

- The app remembers the pad position of the last LUT export. The next time the user picks LUT, the dot starts there. This replaces "Nothing is saved" above.
- Reset and the ring still go to the auto position (Natural 80 until L5). They do not go to the saved position.
- One saved position only. No list of recent positions, because decision 2 says "No list of looks".
- The saved value is an offset from the auto position. Until L5 the auto position is zero, so the offset equals the position.
- Pad zero is the Natural result at the fixed strength 0.8 (`LookTable.swift`, `FilterSettings.customStrength`). Natural is computed per photo, so the same offset gives each photo its own result.

### UX (proposed, 7 Dec 2026)

The LUT panel takes the place of the Intensity slider, as the Custom sliders do.

| Rule | Reason |
|---|---|
| One square pad with one dot. A plain word at each of its four edges. | The user sees what each direction does |
| A hollow ring marks the auto position. The dot starts on it. | The user can always find the way back |
| A Reset button and a double tap move the dot back. No confirmation. (The button was "Auto" until Jake renamed it, 8 Dec 2026.) | Only one value pair is lost |
| A haptic tick when the dot crosses the auto position. | Return without looking |
| A drag moves the dot by the finger's movement. A tap does not jump it. | A stray touch does not change the look |
| A drag on the pad never scrolls the panel. | The controls sit in a scroll view |
| The preview follows the drag. | No apply button |
| VoiceOver shows two adjustable values. Mac also takes arrow keys. | A pad alone is not accessible |
| Compare keeps working as now. | No new compare control |
| In a batch, the move applies to each item's own auto position. | Items differ |
| Export uses the position on screen. | What you see is what you get |

Axis words from L3 (7 Dec 2026): **Warmth** (cool ↔ warm) and **Water** (calm ↔ vivid).

### Rejected: the LUT replaces the colour part of our correction

- `ColorCorrection.make` already computes values per photo, on a continuous scale. A fixed set of LUTs can only pick the nearest one. The fit gets worse.
- The spatial parts (depth blend, local veil) cannot go into a LUT.
- The speed gain was never measured.

### Rejected: a fixed pool of LUTs with auto pick

- Mixing two neighbour LUTs makes a look that is not in the pool.
- A slider cannot order the pool, because the looks have no natural order.
- The pad gives the same choice on a continuous scale.

## Where the look runs

Current photo order:

1. Finishing per path. It ends with the highlight shoulder.
2. The depth blend.
3. The subject lift (branch `subject-picker` only).
4. Violet calm.

- The LUT runs once, after the blend. A LUT is not linear. Applying it per path and then blending gives a different result.
- It runs before violet calm. Violet calm then removes violet that the look made.
- The highlight shoulder ran before the blend. So the look must not push highlights back up. First choice: the look function is the identity near white. Fallback: a cap after the LUT. L4 decides.
- HDR video: tone-map, apply the LUT in SDR, re-expand by the source's brightness ratio. Photos already work this way (`PhotoHDR.reexpand`).

## Stages

Each stage ends with one artefact that can fail.

| # | Stage | Artefact |
|---|---|---|
| L1 | Record the decisions. | The Decisions table above. Done 24 Oct 2026. |
| L2 | Choose test scenes from `DeveloperMedia/eval` and `tune/`. Include RAW, JPEG and one multi-scene video. | A table: scene type, files, scene values |
| L3 | Axis experiment. Pick 2 or 3 candidate axis pairs, for example tone and colour (as Apple does), or water hue and subject warmth. Render a 5 x 5 pad grid on a best, a middle and a worst scene. | Grid sheets. A decision line from Jake. Done 7 Dec 2026. |
| L4 | Build the look function for the chosen axes. Render the 4 pad corners and the grid on the L2 scenes. Run the guards: violet share, neon, pale surface pink, neutral ramp chroma, clipping. | A guard table. A corner that fails shrinks the pad range |
| L5 | Auto position. Jake places the dot by eye on a few scenes first. Then a rule from the scene values (`waterRed`, `waterGreen`, `waterBlue`, `redLoss`, `cyanDominance`, `exposure`, depth spread) tries to match. | Count of scenes where the rule lands near Jake's dot |
| L6 | HDR video path. | An HDR clip export. Highlight check against the same clip without the look. iPhone time and memory |
| L7 | App: the preset tile and the pad on iPhone and Mac, for RAW, JPEG, video and batch. New UI strings in every app language. | Screenshots. Tests: the same scene gives the same auto position on both platforms. 8 Dec 2026: pad in the iPhone editor, iPhone batch and Mac inspector. Auto position is still the centre (L5). No screenshots yet. |
| L8 | Later: two LUTs mixed by the transmission matte (`RestorationExperiments.md`, Stage B). One pad axis moves the water LUT, the other the subject LUT. Video has no optical matte, so check the photo and video looks against each other. | Halo check on the B test frames. Decision line |
| L9 | Remember the last LUT export (Changes, 10 Dec 2026). Save the position when a LUT export succeeds: iPhone editor, iPhone batch, Mac queue. Load it when the user picks LUT. `CustomAdjustmentsStore` is the existing pattern for a saved setting. | Tests: export at a position, pick another preset, pick LUT again: the dot is at the saved position. Reset goes to the auto position. Not started. |

## Open items

- ~~The pad axes (L3).~~ Done: Warmth (cool ↔ warm) and Water (calm ↔ vivid). Constants: `redFromGreen` 0.12, `blueCut` 0.06, `waterChromaGain` 0.22, `waterDarken` 0.07.
- The auto position rule (L5).
- Highlight handling: identity near white, or a cap (L4).
- The pad range limits (L4). A user must not be able to ruin a good correction.
- **Wider pad range** (Jake, 7 Dec 2026): give users the option to push harder than ±1.0. Decision deferred to after L4. If the guards pass at ±1.0, raise the constants and re-run guards to find the new safe limit.
- The HDR video cost on iPhone (L6). Not measured.
- The name in the app, for example "Auto Look".
- Export and import of `.cube` files. Possible later. Not part of this plan.

### Gaps and checks left after L7 (8 Dec 2026)

| Item | State | Where |
|---|---|---|
| HDR video gets no look. With `preservesHDR` the LUT step is skipped, so an HDR export looks like Natural. | Known gap. Needs L6 (tone-map, apply, re-expand). | `RestorationEngine+Video.swift`, `combined` |
| The auto position is always the centre. The ring and Reset go there. | Open (L5) | `LookPadControls.autoPosition` |
| The guards at the four corners: violet share, neon, pale pink, neutral ramp, clipping. | Not run (L4) | color-eval `HT_EVAL_LOOK="warmth,water"` |
| Long words beside the pad, for example the Korean word for "Warm" (four syllables) plus "100". The readout keeps its widest width, so a long word makes the group wider. | Not checked on a device or simulator | `LookPadControls.readout` |
| App Store and localized screenshot tests after the preset order change (LUT before Custom). | Not run | `AppStoreScreenshotTests`, `LocalizedScreenshotTests` |
| Video preview speed while the pad moves. The fast path (cached correction) is photo only. | Not measured | `PhotoProcessor.preview` |
| VoiceOver on a device: two sliders, one per axis. | Not checked by hand | `LookPadControls`, `accessibilityRepresentation` |
| The pad's haptic tick and double tap on a device. | Not checked by hand | `LookPadControls` |
| The pad position test in `LookPadUITests` was not run against the old layout. So it is not shown that it fails when the pad moves. | Open | `LookPadUITests` |

### RAW export fix (commit 6f80aea, 8 Dec 2026)

| Item | State |
|---|---|
| Export output before and after the fix, compared pixel by pixel. The buffer is half float, so a small difference is possible. | Not measured |
| A regression test. The repository has no RAW file to test with. | Not added |
| Other cameras, and RAW files above 30 MP (both the buffer and `materializeAbove` then apply). | Not tested |
| Peak memory with the extra buffer (about 175 MB at 20 MP). Mac batch runs up to 4 photo exports at once. | Not measured |

## Rules for this work

- Own logic only. The look comes from our function, not from other apps.
- Few test photos. No extra review agents (memory `test-scale-preference`).
- No speed runs before the method is chosen (memory `algorithm-before-performance`).
- Work on a branch. Commit only when Jake asks.
