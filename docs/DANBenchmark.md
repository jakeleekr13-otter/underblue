# DAN benchmark plan

Status: baseline and three experiment stages run on 7 Dec 2026, commit 7709fc9 sources. No stage was adopted. No colour code changed.

## Goal

Compare UnderBlue output with the edits in a [DAN article](https://dan.org/alert-diver/article/recovering-color-in-underwater-photography/).
Find clear failures first. Closeness to the editor comes second.

## Data

`DeveloperMedia/eval/dan/` (not in git). Details are in its `NOTES.md`.

| Id | Scene | Main risk to test |
|---|---|---|
| d4 | Pink sun rays at a boat ladder | We add more red to a source that is already too red |
| d3 | Mask close-up, strong blue | Skin stays blue, or turns purple or orange |
| d1 | Reef pinnacle, blue-green | Water turns violet; coral stays green |

## Limits

- Only 3 pairs, 288 to 432 px, web JPEG.
- The reference is one editor's taste, not ground truth.
- Small files may change how depth and subject detection behave.
- So this set reports results. It is not a tuning gate.

## Run

```sh
scripts/color-eval/dan_eval.sh my-run
```

Sources under 640 px render at their own size.

## Checks

| Check | Fails when |
|---|---|
| d4 rays | CIELAB a* of the ray box is higher in our output than in the source |
| Water hue, all pairs | OKLab hue is 270 or more, and the source was below 270 |
| d3 skin | a* of the skin box does not rise above the source |
| All pairs | `combined` is farther from the reference than `original` |

A change made for this set must also pass the guards in `scripts/color-eval/README.md`.

## Baseline

dE76 to the article edit. Lower is closer.

| Id | original | grayworld | combined (photo) | uniform (video) |
|---|---|---|---|---|
| d4 | 17.02 | 23.21 | 22.16 | 21.26 |
| d3 | 20.09 | 21.51 | 17.79 | 17.61 |
| d1 | 22.39 | 23.98 | 19.81 | 21.38 |

| Check | Result |
|---|---|
| d4 rays | Fail. a* 12.9 in the source, 18.6 photo, 19.4 video, -10.5 reference |
| Water hue | Pass. All water boxes stay below 270 |
| d3 skin | Fail. a* source to photo: chin -7.4 to -14.8, forehead -5.5 to -12.5, cheek 1.8 to 0.0 |
| Closer than `original` | Fail on d4. Pass on d3 and d1 |

## Findings

1. d4: grey-olive blotches appear in the haze under the rays. The source and the reference have none. They show in `current` (`FilterEngine.apply`), `combined` and `uniform`. They do not show in `restoration`.
2. d4: the rays turn more salmon.
3. d3: the face stays blue-grey. The hair stays teal. The cheek box turns fully grey.
4. d1: water loses chroma in the photo path (OKLab 0.142 to 0.105; reference 0.144).
5. d1: coral stays green in the video path. The photo path turns it brown.

Whether these appear on full-size camera photos is not measured.

## Improvement plan (proposed, 7 Dec 2026)

Scope: d3 and d1. The product owner accepts the d4 rays as they are.

### What the article says

- It corrects with white balance, warmth and a magenta tint.
- Correcting skin pushes the water toward aqua.

### What was measured

dE76 of global fits against the article edit. They are fitted to the answer, so they are upper bounds.

| Id | source | `combined` now | white balance gain | 3x3 matrix | quadratic |
|---|---|---|---|---|---|
| d3 | 20.04 | 17.79 | 17.34 | 14.51 | 10.62 |
| d1 | 22.26 | 19.81 | 17.91 | 8.74 | 7.29 |

- White balance gain alone does not reach the edit. The edit also moves green into red.
- A depth model is not needed to get close.

One stage off at a time, on the `current` path:

| Measure | now | water tone off | reference |
|---|---|---|---|
| d1 dE76 | 20.04 | 14.88 | 0 |
| d1 water chroma | 0.108 | 0.150 | 0.144 |
| d3 water chroma | 0.079 | 0.132 | 0.137 |
| d3 forehead a* | -12.6 | -1.3 | -0.4 |
| d3 dE76 | 17.55 | 22.68 | 0 |

- So the water tone stage drains the water and greens the skin. Removing it is not enough: d3 gets worse overall.
- With subject light removal off, d1 low coral chroma goes from 0.075 to 0.097 (reference 0.137).

### Stages

Experiments run on a copy of the sources (`HT_EVAL_SOURCES`). The app code changes only after stage 4.

| # | Change to try | Where | Target |
|---|---|---|---|
| 1 | Let clear, saturated water keep more chroma | `ColorCorrection.waterRules` ceiling | water chroma 0.13 or more on d1 and d3 |
| 2 | Keep the water tone off close subjects such as skin | water-like test, `FinishingKernels.metal` | d3 forehead a* near 0 |
| 3 | Give subjects more warmth: less light removal, more red from green | `subjectTone`, red rebuild | d1 low coral chroma 0.11 or more; d3 hair turns brown |
| 4 | Run all guards and look at the real photos | `scripts/color-eval/README.md` | all guards pass |

Goal: `combined` dE76 of 15 or less on d3 and d1.

### Risks

- Two small images can be overfitted. The guards and the real photos decide.
- Stronger water conflicts with the rule "not neon". If a guard fails, choose: a new preset, or no change.

### Stage 1 result (7 Dec 2026): not adopted

The constant 0.1 in the water chroma ceiling was raised on a copy of the sources.

| Ceiling | d1 dE76 | d3 dE76 | d1 water chroma | d3 water chroma | AquaColorFix gate (pairs 2, 4, 5) |
|---|---|---|---|---|---|
| 0.10 (now) | 19.81 | 17.79 | 0.105 | 0.084 | 12.69 |
| 0.12 | 18.80 | 17.79 | 0.119 | 0.092 | 12.88 |
| 0.14 | 17.53 | 17.72 | 0.123 | 0.099 | 13.37 |
| 0.16 | 16.11 | 18.13 | 0.129 | 0.107 | 14.30 |
| reference | 0 | 0 | 0.144 | 0.137 | |

- Every raised value fails the gate (limit 12.79).
- The grey patches of the pair 6 chart gain colour: mean chroma 0.076 to 0.086.
- No value reaches the target 0.13 on both pairs.
- The d3 face does not change.
- Market pairs m5 and m6 move closer to their references.
- The DAN edit wants more saturated water than AquaColorFix does. One ceiling cannot serve both.

### Stage 2 result (7 Dec 2026): not adopted

The planned fix was to keep the water tone off skin.

- A colour test cannot separate skin from water here. Water-like weight: forehead 0.96, chin 0.96, real water 0.85.
- Vision person segmentation finds the person on d3 (84% of the frame) and nothing on d1. Face detection finds no face.
- On two other photos with divers, person segmentation covered 2.5% and 0%.
- Water tone off inside the person mask makes the face deep blue: dE76 17.79 to 21.51. The stage 2 target (forehead a* near 0) was a wrong measure: it ignores blue.
- Red added from green inside the mask: best dE76 17.40. The blue mask turns purple, because the person mask also holds the mask and hair.
- The best 3x3 matrix fitted inside the person mask reaches dE76 15.17 and still shows no skin tone.

- In the d3 source, red is 5 or less (of 255) on 70% of person pixels. The median red is 2 in the source and 37 in the edit. Whether the editor worked from a RAW file is not known.

These are simulations on rendered images. No app code was changed.

### Stage 3 result (7 Dec 2026): not adopted

| Variant | d1 dE76 | d1 low coral chroma | d3 dE76 | AquaColorFix gate (limit 12.79) |
|---|---|---|---|---|
| now | 19.81 | 0.074 | 17.79 | 12.69 |
| light removal 0.2 | 19.67 | 0.081 | 17.65 | 12.93 fail |
| light removal 0.0 | 19.52 | 0.088 | 17.61 | 13.80 fail |
| red rebuild x 1.3 | 19.74 | 0.074 | 17.69 | 12.62 pass |
| removal 0.2, rebuild x 1.3 | 19.58 | 0.081 | 17.54 | 12.83 fail |

- By eye, d1 looks the same in all variants.
- Target low coral chroma 0.11 is not reached.
- Red rebuild x 1.3 passes the gate, but the m5 chart grey row gains colour (0.014 to 0.017, video 0.056 to 0.058). That fails the neutral surface guard.

### Summary

The goal of dE76 15 or less on d3 and d1 is not met. Small changes to single settings of the current pipeline do not reach this edit.

## Region boxes

Pixels in the source image: x0, y0, x1, y1. Each value is the median colour of the box.

| Id | Box | Position |
|---|---|---|
| d4 | rays | 110, 75, 150, 110 |
| d4 | water | 20, 185, 100, 240 |
| d3 | chin | 30, 258, 65, 282 |
| d3 | cheek | 320, 262, 348, 285 |
| d3 | forehead | 125, 40, 170, 55 |
| d3 | water | 410, 150, 430, 185 |
| d1 | sea fan | 90, 64, 102, 80 |
| d1 | mid coral | 105, 140, 135, 170 |
| d1 | low coral | 230, 310, 280, 350 |
| d1 | water | 20, 80, 80, 130 |

## Not included

- d2 (over-under shark): the crops differ, and the edit makes the water black.
- Video: the article gives stills only. `uniform` stands in for the video path.
- AquaColorFix outputs for these sources: we do not have them. They could be added as a second column.
