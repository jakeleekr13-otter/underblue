import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
import simd

final class FilterEngine: Sendable {
    // CIContext is thread safe. CIFilters are local to each invocation.
    let context: CIContext
    private let colorKernel: CIColorKernel?
    private let shoulderKernel: CIColorKernel?
    private let detailKernel: CIColorKernel?
    private let lumaKernel: CIColorKernel?
    private let offsetKernel: CIColorKernel?
    private let lightDetailKernel: CIColorKernel?
    private let lightEdgeKernel: CIColorKernel?
    private let grainKernel: CIColorKernel?
    private let subjectLiftKernel: CIColorKernel?
    // Not private: the water calm stages live in FilterEngine+WaterCalm.swift.
    let calmKernels: [String: CIColorKernel]
    /// False when the finishing kernel failed to load. Output then uses the weaker colour-matrix
    /// fallback, so owners with a DiagnosticRecorder report it.
    var finishingKernelAvailable: Bool { colorKernel != nil }
    /// The detail kernel, for the kernel-versus-mirror test (finishing on a solid image cannot exercise it).
    var detailKernelForTesting: CIColorKernel? { detailKernel }
    var lumaKernelForTesting: CIColorKernel? { lumaKernel }
    var offsetKernelForTesting: CIColorKernel? { offsetKernel }
    func calmKernelForTesting(_ name: String) -> CIColorKernel? { calmKernels[name] }
    static let workingSpace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    static let photoSpace = CGColorSpace(name: CGColorSpace.displayP3)!
    /// `image` scaled down so its longer side is at most `maxPixel`, to a whole number of pixels on both sides.
    /// One ratio for both sides left a partial pixel row: a 6192 x 4128 photo at 1600 px is 1066.67 rows high. The
    /// stages that blur and clamp at the edge read that row, and the preview's top edge turned bright (m5 on the
    /// iPhone, 25 Oct 2026). The aspect changes by less than one pixel. Exports run at full size and never had it.
    static func downscaled(_ image: CIImage, maxPixel: CGFloat) -> CIImage {
        let extent = image.extent
        let ratio = min(1, maxPixel / max(extent.width, extent.height))
        guard ratio < 1, extent.width > 0, extent.height > 0 else { return image }
        let width = max(1, (extent.width * ratio).rounded()), height = max(1, (extent.height * ratio).rounded())
        return image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            .concatenating(CGAffineTransform(scaleX: width / extent.width, y: height / extent.height)),
            highQualityDownsample: true)
    }
    /// `memoryLimitMB` sets the most memory Core Image may use for one render. The default (256 MB) is
    /// too small for 4K video: it ran 3 times slower and used twice the memory (Mac, 22 Oct 2026,
    /// docs/PerformanceMeasurement.md). Nil keeps the system default.
    init(memoryLimitMB: Int? = nil) {
        var options: [CIContextOption: Any] = [.workingColorSpace: Self.workingSpace, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false]
        if let memoryLimitMB { options[.memoryTarget] = memoryLimitMB }
        if let device = MTLCreateSystemDefaultDevice() { context = CIContext(mtlDevice: device, options: options) }
        else { context = CIContext(options: options) }
        colorKernel = MetalKernels.color(KernelName.finishColor)
        shoulderKernel = MetalKernels.color(KernelName.highlightShoulder)
        detailKernel = MetalKernels.color(KernelName.detail)
        lumaKernel = MetalKernels.color(KernelName.lumaTransfer)
        offsetKernel = MetalKernels.color(KernelName.blackOffset)
        lightDetailKernel = MetalKernels.color(KernelName.lightDetail)
        lightEdgeKernel = MetalKernels.color(KernelName.lightEdge)
        grainKernel = MetalKernels.color(KernelName.grain)
        subjectLiftKernel = MetalKernels.color(KernelName.subjectLift)
        var calm: [String: CIColorKernel] = [:]
        for name in [KernelName.calmShare, KernelName.calmSpread, KernelName.calmWeight, KernelName.calmPremultiply,
                     KernelName.waterCalm, KernelName.calmKeep, KernelName.violetCalm, KernelName.waterCore] { calm[name] = MetalKernels.color(name) }
        calmKernels = calm
    }

    /// The subject lift. RestorationEngine.combined runs it once, on the blended output, before the
    /// violet calm. Inside the finishing kernel it would run on both paths and the blend would dilute it.
    func subjectLift(_ image: CIImage, lift: SubjectLift, waterShare: CIImage? = nil, signal: CIImage? = nil) -> CIImage {
        guard let subjectLiftKernel else { return image }
        let mask = lift.mask.image(matching: image.extent)
        // No share image means tier two is off: a fully water-like stand-in makes its term zero.
        let share = waterShare ?? CIImage(color: .white).cropped(to: image.extent)
        // No signal image means every pixel is all signal: tier two alone, sharpening at full weight.
        let signalImage = signal ?? CIImage(color: .white).cropped(to: image.extent)
        // The tier map, when the photo has one (E25). Without it the kernel splits tiers itself, as before.
        let tierImage = lift.tiers?.image(matching: image.extent) ?? CIImage(color: .black).cropped(to: image.extent)
        let short = min(image.extent.width, image.extent.height)
        func blur(_ input: CIImage, _ radius: Float) -> CIImage {
            let f = CIFilter.gaussianBlur()
            f.inputImage = input.clampedToExtent()
            f.radius = max(0.5, radius)
            return (f.outputImage ?? input).cropped(to: image.extent)
        }
        // A subject-only blur was tried here on 22 Oct 2026 and reverted. It cut the change just inside
        // the outline by about 20%, but the divide by a near-zero weight raised the change in the water
        // 0 to 4 px out from 0.0155 to 0.0207. The water side is the one that reads as a halo.
        let blurred = blur(image, Float(lift.detailRadius) * Float(short))
        let wide = blur(image, Float(lift.clarityRadius) * Float(short))
        let out = subjectLiftKernel.apply(extent: image.extent, arguments: [
            image, mask, blurred, wide, share, signalImage, tierImage,
            CIVector(x: CGFloat(lift.strength), y: CGFloat(lift.chromaCap),
                     z: CGFloat(lift.highlightStart), w: CGFloat(lift.noiseFloor)),
            CIVector(x: CGFloat(lift.chromaExponent), y: CGFloat(lift.contrast),
                     z: CGFloat(lift.contrastPivot), w: CGFloat(lift.tier2)),
            CIVector(x: CGFloat(lift.detail), y: CGFloat(lift.detailEdgeLow),
                     z: CGFloat(lift.detailEdgeHigh), w: CGFloat(lift.clarity)),
            CIVector(x: CGFloat(lift.highlights), y: CGFloat(lift.highlightKnee),
                     z: CGFloat(lift.maskLow), w: CGFloat(lift.maskHigh)),
            CIVector(x: CGFloat(lift.tier3), y: CGFloat(lift.highlights2),
                     z: CGFloat(lift.highlights3), w: lift.tiers == nil ? 0 : 1)])
        return (out ?? image).cropped(to: image.extent)
    }

    func apply(_ image: CIImage, settings: FilterSettings, lightDetail: Bool = true, coresWater: Bool = true) -> CIImage {
        guard settings.preset != .original else { return image }
        let corrected = apply(image, correction: .make(analysis: settings.analysis, preset: settings.preset, adjustments: settings.adjustments),
                              intensity: settings.appliedIntensity, lightDetail: lightDetail, coresWater: coresWater)
        return LookTable.applied(to: corrected, settings: settings)
    }
    /// `violetCalm` false leaves the violet calm to the caller: RestorationEngine.combined runs it once
    /// on the blended output.
    func apply(_ image: CIImage, correction: ColorCorrection, intensity: Float, calmWeight: CIImage? = nil,
               violetCalm calmsViolet: Bool = true, openWaterRed: Bool = false, lightDetail: Bool = true, coresWater: Bool = true) -> CIImage {
        let amount = min(1, max(0, intensity.isFinite ? intensity : 0))
        guard amount > 0 else { return image }
        let calm = calmWeight ?? waterCalmWeight(image, correction: correction)
        let shown = blend(image, finishing(image, correction: correction, calmWeight: calm, openWaterRed: openWaterRed,
                                              lightDetail: lightDetail, coresWater: coresWater), amount: amount)
        return calmsViolet ? violetCalm(shown, source: image, calmWeight: calm) : shown
    }
    /// Applies a preset at full strength. Callers choose what the final intensity blends against.
    func finishing(_ image: CIImage, settings: FilterSettings) -> CIImage {
        guard settings.preset != .original else { return image }
        return finishing(image, correction: .make(analysis: settings.analysis, preset: settings.preset, adjustments: settings.adjustments))
    }
    /// Applies correction values at full strength. No values are derived here.
    /// `reference` is the source image the highlight shoulder takes its ceiling from; it defaults to
    /// `image`. The restored path passes the unrestored source, so restoration cannot raise the ceiling.
    /// `calmWeight` is waterCalmWeight of the source; it defaults to the weight of `image` itself.
    /// `openWaterRed` (video) keeps the red rebuild out of flat open water; see below.
    /// `lightDetail` runs the light detail with its edge guard (photos; video passes false). See below.
    /// `coresWater` takes the weak 3-12 px ripple off the water before colour (waterCore; photos, video passes false).
    /// Blur radius (share of the short side) of the open-water weight that mixes out the rebuilt red.
    static let openWaterBlur: Float = 0.03
    func finishing(_ image: CIImage, correction v: ColorCorrection, reference: CIImage? = nil, calmWeight: CIImage? = nil,
                   openWaterRed: Bool = false, lightDetail: Bool = true, coresWater: Bool = true) -> CIImage {
        guard v != .identity else { return image }
        let side = Float(min(image.extent.width, image.extent.height))
        let short = side.isFinite && side > 0 ? side : 480
        let calm = stripCut(calmWeight ?? waterCalmWeight(image, correction: v))
        let calmed = stripCut(coresWater ? waterCore(stripCut(waterCalm(image, weight: calm, short: short)), weight: calm, short: short)
            : waterCalm(image, weight: calm, short: short))
        FilterEngine.roiProbe?("finishing: calm weight", calm)
        FilterEngine.roiProbe?("finishing: water calm + core", calmed)
        var corrected = colorStage(calmed, v)
        FilterEngine.roiProbe?("finishing: colour stage", corrected)
        // Flat open water gets no rebuilt red. Video has one water colour per scene, but its sunlit
        // surface water is greener than that colour, so the hue gate took it for a subject and turned
        // it grey above a blue layer (instagram-media 2, 22 Oct 2026). A subject is not flat water, so
        // its weight is 0 and it keeps the rebuild. Photos and the CPU mirror are unchanged.
        if openWaterRed, v.redRebuild > 0, let calm, let keep = calmKernels[KernelName.calmKeep] {
            var unrebuilt = v
            unrebuilt.redRebuild = 0
            // The weight is blurred wide. Raw, it drops to 0 right next to a small subject, and only that ring
            // got the rebuilt red: every fish in a whale shark clip wore a grey ring.
            let wide = CIFilter.gaussianBlur()
            wide.inputImage = calm.clampedToExtent()
            wide.radius = max(1, Self.openWaterBlur * short)
            let softCalm = (wide.outputImage ?? calm).cropped(to: image.extent)
            corrected = keep.apply(extent: image.extent, arguments: [colorStage(calmed, unrebuilt), corrected, softCalm]) ?? corrected
        }

        let controls = CIFilter.colorControls()
        controls.inputImage = corrected
        // The colour-matrix fallback does not implement reference adaptation or its tone step.
        let referenceStrength = colorKernel == nil ? 0 : v.referenceStrength
        let gain = 1 + (v.contrast - 1) * (1 - referenceStrength), brightness = v.brightness * (1 - referenceStrength)
        controls.saturation = v.saturation
        // Contrast and brightness go through UnderBlueBlackOffset, which gives the shadows a toe
        // instead of clipping them (FinishingMath.blackOffset). Without the kernel, CIColorControls does it.
        if offsetKernel == nil { controls.contrast = gain; controls.brightness = brightness }
        corrected = controls.outputImage ?? corrected
        if let offsetKernel {
            corrected = offsetKernel.apply(extent: image.extent, arguments: [
                corrected, CIVector(x: CGFloat(gain), y: CGFloat(brightness + (1 - gain) * 0.5), z: CGFloat(openWaterRed ? FinishingMath.videoShadowFloor : 0), w: 0)
            ]) ?? corrected
        }

        // The filter reads a neighbourhood. Fed the frame as it is, it changed the edge band on the
        // restored path on the Mac: the challenge clip got a vignette (corners up to 0.13 OKLab L brighter
        // than the ring around the centre, 1 Oct 2026). A clamped input keeps the edges. iOS had the same
        // symptom from another cause (the reference input in colorStage); see docs/Verification.md.
        let shadows = CIFilter.highlightShadowAdjust()
        shadows.inputImage = corrected.clampedToExtent()
        shadows.shadowAmount = v.shadowLift
        shadows.highlightAmount = v.highlightAmount
        corrected = (shadows.outputImage ?? corrected).cropped(to: image.extent)

        // A very large photo is cut here: the stages before and after each fit Core Image's intermediate limit, together not.
        FilterEngine.roiProbe?("finishing: before the cut (shadows)", corrected)
        PhotoProcessor.mark?("before middle")
        corrected = materializedIfLarge(corrected)
        PhotoProcessor.mark?("middle")
        let unsharpened = corrected
        for (amount, radius) in [(v.clarity, v.clarityRadius), (v.definition, v.definitionRadius)] where amount > 0 {
            if Self.stripPixels > 0 {
                // Low-memory path: the same mask, with its blur made on a smaller copy. At 48 MP the definition blur is
                // about 240 px, and one strip of Core Image's own mask used more than 1.7 GB (iPhone 17, 16 Dec 2026).
                corrected = stripCut(Self.unsharp(corrected, radius: max(1, radius * short), amount: amount))
                continue
            }
            let mask = CIFilter.unsharpMask()
            mask.inputImage = corrected
            mask.radius = max(1, radius * short)
            mask.intensity = amount
            corrected = mask.outputImage ?? corrected
        }
        // Sharpen luminance only: on RGB the masks sharpen colour noise too. On the sunfish photo
        // (28 Sep 2026) this cut colour noise 27% in flat water and 34% on the fish; luminance was unchanged.
        if corrected !== unsharpened, let lumaKernel {
            corrected = lumaKernel.apply(extent: image.extent, arguments: [unsharpened, corrected]) ?? corrected
        }

        corrected = stripCut(corrected)
        FilterEngine.roiProbe?("finishing: sharpening", corrected)
        let sharpened = corrected
        // Light rays inside bright light keep their contrast (FinishingMath.lightDetail). The kernel
        // gets the blur back from an unsharp mask (sharp = pixel + (pixel - blur)), as clarity does.
        // It runs here, before the fine detail. Placed last (after vibrance), with a blur or an unsharp
        // mask as its second input, it gave the Mac video path a vignette: the challenge clip's
        // frame edges up to 60 levels brighter, the centre unchanged (2 Oct 2026). The cause was
        // not found. The pixel values entering the kernel already had the bright edges.
        // Video passes lightDetail false. Beside a dark fish the detail lifted the water where |d| falls
        // below lightDetailEdgeHigh: a thin white oval about 25 px out at 4K (Tune_1_Nov clip, 18.45 s:
        // +6.3 levels against the far water, the source -1.7; the photo edge guard left +3.7). The grain
        // gate reads a 1 px blur, so the ring grew with the render size (+0.6 at 1280, +6.3 at 3840) and
        // a small preview hid what the export showed. Without the detail, +0.4 (1 Nov 2026).
        if lightDetail, let lightDetailKernel {
            // The local grain level (FinishingMath.grainRadius, grainSpread): the light detail fades on grainy texture
            // such as bright sand. Black (no fade) when the kernel is missing.
            let grain = grainMap(corrected, short: short) ?? CIImage(color: .black).cropped(to: image.extent)
            let beforeLight = corrected
            let mask = CIFilter.unsharpMask()
            mask.inputImage = corrected
            mask.radius = max(2, FinishingMath.lightDetailRadius * short)
            mask.intensity = 1
            let sharp = (mask.outputImage ?? corrected).cropped(to: image.extent)
            corrected = lightDetailKernel.apply(extent: image.extent, arguments: [corrected, sharp, grain,
                CIVector(x: CGFloat(FinishingMath.lightDetailAmount), y: CGFloat(FinishingMath.lightDetailLow),
                         z: CGFloat(FinishingMath.lightDetailHigh), w: 0),
                CIVector(x: CGFloat(FinishingMath.lightDetailEdgeLow), y: CGFloat(FinishingMath.lightDetailEdgeHigh), z: CGFloat(FinishingMath.lightDetailGrainLow), w: CGFloat(FinishingMath.lightDetailGrainHigh))
            ]) ?? corrected
            // The kernel skips a strong edge itself, but not the water around it. Beside a bright fish the blur
            // takes in the fish, so the water reads darker than its broad light and the detail made it darker
            // still: a dark band 8 to 40 px wide (DSC03545, -0.02 OKLab L against the far water; the source
            // has none). So where the edge size, spread over half the radius, is large, the pixel keeps its
            // value from before the light detail. Light rays have small differences and keep it (E27, 24 Oct 2026).
            if let lightEdgeKernel, let edge = lightEdgeKernel.apply(extent: image.extent, arguments: [beforeLight, sharp]) {
                let spread = CIFilter.gaussianBlur()
                spread.inputImage = edge.clampedToExtent()
                spread.radius = max(1, FinishingMath.lightDetailRadius * FinishingMath.lightEdgeSpread * short)
                let ramp = CIFilter.colorMatrix()
                ramp.inputImage = (spread.outputImage ?? edge).cropped(to: image.extent)
                let scale = 1 / CGFloat(FinishingMath.lightEdgeHigh - FinishingMath.lightEdgeLow)
                ramp.rVector = CIVector(x: scale, y: 0, z: 0, w: 0)
                ramp.biasVector = CIVector(x: -CGFloat(FinishingMath.lightEdgeLow) * scale, y: 0, z: 0, w: 0)
                let clamp = CIFilter.colorClamp()
                clamp.inputImage = ramp.outputImage
                // Water only (1 - calm.b, the source's own subject test): on IMG_7262 the guard also took the
                // detail off dark rock beside bright sand, and the rock went pale and soft.
                var guardMask = clamp.outputImage
                if let calm {
                    let water = CIFilter.colorMatrix()
                    water.inputImage = calm
                    water.rVector = CIVector(x: 0, y: 0, z: -1, w: 0)
                    water.biasVector = CIVector(x: 1, y: 0, z: 0, w: 0)
                    let both = CIFilter.multiplyCompositing()
                    both.inputImage = guardMask; both.backgroundImage = water.outputImage
                    let unit = CIFilter.colorClamp()
                    unit.inputImage = both.outputImage
                    guardMask = unit.outputImage
                }
                let mix = CIFilter.blendWithRedMask()
                mix.inputImage = beforeLight; mix.backgroundImage = corrected; mix.maskImage = guardMask
                corrected = (mix.outputImage ?? corrected).cropped(to: image.extent)
            }
        }
        corrected = stripCut(corrected)
        FilterEngine.roiProbe?("finishing: light detail", corrected)
        // Fine detail: the pixel against its own small blur, on subjects only (UnderBlueDetail). The blur
        // reads a clamped image, so the border gets no dark rim. It also takes the source's own subject
        // test (calm.b): on the restored image the water beside a bright subject tested as subject, and
        // the layer drew a dark line there (IMG_7260 turtle, 1 px out: -3.6 L* against the far water; the
        // source +1.8; without the layer +1.1. 8 Oct 2026).
        if v.detail > 0, let detailKernel {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = corrected.clampedToExtent()
            blur.radius = max(0.5, v.detailRadius * short)
            let blurred = (blur.outputImage ?? corrected).cropped(to: image.extent)
            corrected = detailKernel.apply(extent: image.extent, arguments: [
                corrected, blurred, image, calm ?? CIImage(color: .white).cropped(to: image.extent),
                CIVector(x: CGFloat(v.castGains.x), y: CGFloat(v.castGains.y), z: CGFloat(v.castGains.z), w: 0),
                CIVector(x: CGFloat(v.waterRedness), y: CGFloat(v.waterChroma), z: 0, w: 0),
                CIVector(x: CGFloat(v.waterLit.x), y: CGFloat(v.waterLit.y), z: CGFloat(v.waterLit.z), w: 0),
                CIVector(x: CGFloat(v.detail), y: CGFloat(v.detailFloor), z: CGFloat(FinishingMath.detailEdgeLow), w: CGFloat(FinishingMath.detailEdgeHigh)),
                CIVector(x: CGFloat(FinishingMath.detailShadowLow), y: CGFloat(FinishingMath.detailShadowHigh), z: 0, w: 0)
            ]) ?? corrected
        }

        // Open water drops the light detail and the fine detail: they sharpened its noise, most of it
        // beside a subject (FinishingMath.calmShare). The unsharp masks stay. Their dark fringe beside a
        // subject is broad and soft; with it gone from the open water only, its last few pixels became a
        // sharp dark line along the subject (IMG_7261 wrasse, 8 Oct 2026). Water noise is the same either
        // way, because the water is already calm before the colour stage.
        if let calm, let keep = calmKernels[KernelName.calmKeep] {
            corrected = keep.apply(extent: image.extent, arguments: [sharpened, corrected, calm]) ?? corrected
        }

        if v.warmth != 0 {
            let warmth = CIFilter.temperatureAndTint()
            warmth.inputImage = corrected
            // The source is taken as lit at 6500 K + warmth and rendered at 6500 K, so a positive value warms.
            // (6500 to 6500 + warmth cooled the image: +300 K turned grey blue.) A green tint of 1 per 100 K
            // makes the shift yellow rather than orange, so pale blue water does not turn lavender. A cool
            // shift (Custom's Temperature down) gets no tint: the mirrored magenta tint moved grey to indigo.
            warmth.neutral = CIVector(x: CGFloat(6500 + v.warmth), y: CGFloat(-max(0, v.warmth) / 100))
            warmth.targetNeutral = CIVector(x: 6500, y: 0)
            corrected = warmth.outputImage ?? corrected
        }
        let vibrance = CIFilter.vibrance()
        vibrance.inputImage = corrected
        vibrance.amount = v.vibrance
        corrected = vibrance.outputImage ?? corrected
        // Every step above can push highlights past white, and none rolls them off, so the shoulder runs last.
        if let shoulderKernel {
            corrected = shoulderKernel.apply(extent: image.extent, arguments: [
                corrected, reference ?? image,
                CIVector(x: CGFloat(FinishingMath.shoulderWidth), y: CGFloat(FinishingMath.whiteLow),
                         z: CGFloat(FinishingMath.whiteHigh), w: CGFloat(FinishingMath.paleLow)),
                CIVector(x: CGFloat(FinishingMath.paleHigh), y: 0, z: 0, w: 0)
            ]) ?? corrected
        }
        return corrected.cropped(to: image.extent)
    }
    /// The local grain level (red, gamma luminance): each pixel against its small blur (FinishingMath.grainRadius px),
    /// spread over FinishingMath.grainSpread of the short side. Nil without the kernel.
    func grainMap(_ image: CIImage, short: Float) -> CIImage? {
        guard let grainKernel else { return nil }
        let small = CIFilter.gaussianBlur()
        small.inputImage = image.clampedToExtent()
        small.radius = FinishingMath.grainRadius
        guard let difference = grainKernel.apply(extent: image.extent, arguments: [image, (small.outputImage ?? image).cropped(to: image.extent)]) else { return nil }
        let wide = CIFilter.gaussianBlur()
        wide.inputImage = difference.clampedToExtent()
        wide.radius = max(1, FinishingMath.grainSpread * short)
        return wide.outputImage?.cropped(to: image.extent)
    }

    /// Pixel count above which a render is cut into pieces (materializedIfLarge). 30 MP until 13 Dec 2026. A 24.5 MP photo,
    /// the usual iPhone size, needed 275 to 344 MB for one tile, above Core Image's 256 MB limit, so it was not saved
    /// (iPhone 17). 12 MP stays one graph. Video frames are 4K at most, so they are never cut.
    static let materializeAbove = 15_000_000
    /// Pixels per render in materializedIfLarge, for the task that sets it. 0 renders the whole image at once into memory.
    /// Above 0 the image is rendered strip by strip into a mapped temporary file (fileBacked). The Labs full-size save sets
    /// it (PhotoProcessor.fullSizeStripPixels).
    @TaskLocal static var stripPixels = 0
    /// Set by a low-memory save: a buffer render that failed twice marks it here, and the save then fails instead of
    /// writing a photo with missing parts (Jake, 16 Dec 2026: no silent fallback). See fileBacked.
    final class RenderFailure: @unchecked Sendable { var failed = false }
    @TaskLocal static var renderFailure: RenderFailure?
    /// Probe (StripRenderTests.testRegionOfInterestPerStage): called with stage images while the graph is built.
    nonisolated(unsafe) static var roiProbe: ((String, CIImage?) -> Void)?
    nonisolated(unsafe) static var roiBuffers: [CIImage] = []
    /// Low-memory path only (stripPixels above 0): a buffer between wide stages. Each stage's blurs need a margin around
    /// a strip; across more than ten stages the margins added up to the whole photo, so a strip render read every input
    /// in full (Mac, 16 Dec 2026, StripRenderTests.testRegionOfInterestPerStage). After a buffer, a stage needs only its
    /// own margin. The normal path is unchanged.
    /// A blur made on a copy scaled down so that the radius there is about 16 px, then scaled back up. For wide blurs only:
    /// what they keep is smooth.
    static func lowResolutionBlur(_ image: CIImage, radius: Float) -> CIImage {
        let e = image.extent
        let factor = CGFloat(max(1, (radius / 16).rounded(.down)))
        guard factor > 1 else {
            let blur = CIFilter.gaussianBlur(); blur.inputImage = image.clampedToExtent(); blur.radius = radius
            return (blur.outputImage ?? image).cropped(to: e)
        }
        let small = downscaled(image, maxPixel: max(e.width, e.height) / factor)
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = small.clampedToExtent()
        blur.radius = radius / Float(factor)
        let blurred = (blur.outputImage ?? small).cropped(to: small.extent)
        return blurred.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: e.width / small.extent.width, y: e.height / small.extent.height))
            .transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
            .cropped(to: e)
    }
    /// image + amount × (image − blur), as CIUnsharpMask, with lowResolutionBlur as the blur. Built from colour matrices
    /// first: CIColorMatrix premultiplies by its alpha, so a blur term with alpha 0 vanished (max error 0.40, Mac).
    nonisolated(unsafe) private static let unsharpKernel = MetalKernels.color(KernelName.unsharpFromBlur)
    static func unsharp(_ image: CIImage, radius: Float, amount: Float) -> CIImage {
        let blurred = lowResolutionBlur(image, radius: radius)
        guard let unsharpKernel, let out = unsharpKernel.apply(extent: image.extent, arguments: [image, blurred, amount]) else {
            let mask = CIFilter.unsharpMask(); mask.inputImage = image; mask.radius = radius; mask.intensity = amount
            return mask.outputImage ?? image
        }
        return out
    }
    func stripCut(_ image: CIImage) -> CIImage { Self.stripPixels > 0 ? materializedIfLarge(image, above: 0) : image }
    func stripCut(_ image: CIImage?) -> CIImage? { image.map { stripCut($0) } }
    /// `image` rendered once into a half-float buffer in working values, when it is larger than `above`; the stages after
    /// it read the buffer. At 48 MP the whole chain of wide blurs needed about 400 MB of intermediates for one tile, above
    /// Core Image's 256 MB limit, and the export failed (iPhone 17, 26 Oct 2026). Cut once, before the sharpening, each
    /// part fits. Against the uncut render (Mac, 1 MP threshold): about 9% of pixels move by 1 level, at most 0.04% by 3
    /// or more. A 32-bit buffer was closer, but the app was killed for memory at 48 MP. One buffer of 8 bytes per pixel
    /// (390 MB at 48 MP) while the render runs. On a failure it returns `image`.
    func materializedIfLarge(_ image: CIImage, above: Int = FilterEngine.materializeAbove) -> CIImage {
        let e = image.extent
        guard e.width.isFinite, e.height.isFinite, Int(e.width) * Int(e.height) > above else { return image }
        let w = Int(e.width), h = Int(e.height)
        let rows = Self.stripPixels > 0 ? max(64, Self.stripPixels / w) : h
        let origin = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        if rows < h {
            guard let mapped = fileBacked(origin, width: w, height: h, rows: rows) else {
                // Going on without the buffer made the next renders larger, and they failed too (iPhone 17, 16 Dec 2026).
                // So the save is marked as failed, and the rest of the graph is an empty image that renders at once.
                Self.renderFailure?.failed = true
                return CIImage(color: .clear).cropped(to: e)
            }
            if w * h > Self.materializeAbove { context.clearCaches() }
            return mapped.transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
        }
        var data = Data(count: w * h * 8)
        let rendered: Bool = data.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return false }
            let destination = CIRenderDestination(bitmapData: base, width: w, height: h, bytesPerRow: w * 8, format: .RGBAh)
            destination.colorSpace = nil
            do { _ = try context.startTask(toRender: origin, to: destination).waitUntilCompleted(); return true } catch { return false }
        }
        guard rendered else { return image }
        // The render's working memory stays in the context, up to gigabytes, and the next render needs its own.
        if w * h > Self.materializeAbove { context.clearCaches() }
        return CIImage(bitmapData: data, bytesPerRow: w * 8, size: CGSize(width: w, height: h), format: .RGBAh, colorSpace: nil)
            .transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
    }
    /// `image` (origin at zero) rendered strip by strip into a temporary file, top row first, and mapped back.
    /// Mapped file pages are not the app's own memory: the system can drop them and read them again, so the buffer
    /// does not count toward the app's memory limit. Core Image's working memory is that of one strip.
    private func fileBacked(_ image: CIImage, width w: Int, height h: Int, rows: Int) -> CIImage? {
        Self.roiProbe?("render of buffer \(Self.roiBuffers.count + 1) (\(w)x\(h))", image)
        guard let url = try? TemporaryFiles.makeStripURL(), FileManager.default.createFile(atPath: url.path, contents: nil), let handle = try? FileHandle(forWritingTo: url) else { PhotoProcessor.mark?("  fileBacked: create failed"); return nil }
        // Removed once mapped: the mapping keeps the data.
        defer { try? handle.close(); try? FileManager.default.removeItem(at: url) }
        let rowBytes = w * 8
        var strip = Data(count: rowBytes * rows)
        var top = h
        while top > 0 {
            let n = min(rows, top)
            let ok: Bool = strip.withUnsafeMutableBytes { buffer in
                guard let base = buffer.baseAddress else { return false }
                let destination = CIRenderDestination(bitmapData: base, width: w, height: n, bytesPerRow: rowBytes, format: .RGBAh)
                destination.colorSpace = nil
                let rect = CGRect(x: 0, y: top - n, width: w, height: n)
                // "Render failed because of failure to allocate intermediate" (iPhone 17, 16 Dec 2026): one more try after
                // the caches are freed.
                for attempt in 0..<2 {
                    if attempt > 0 { context.clearCaches(); Thread.sleep(forTimeInterval: 0.5) }
                    do { _ = try context.startTask(toRender: image, from: rect, to: destination, at: .zero).waitUntilCompleted(); return true }
                    catch { PhotoProcessor.mark?("  strip render failed (attempt \(attempt + 1)): \(error)") }
                }
                return false
            }
            guard ok else { PhotoProcessor.mark?("  fileBacked: render gave up"); return nil }
            do { try handle.write(contentsOf: strip.prefix(rowBytes * n)) } catch { PhotoProcessor.mark?("  fileBacked: write failed: \(error)"); return nil }
            top -= n
        }
        PhotoProcessor.mark?("  strips written")
        try? handle.synchronize()
        // Read through pread, not mmap: with about 15 mapped buffers per save, mmap failed with ENOMEM (no address space)
        // on a second large save in a row (iPhone 17, 16 Dec 2026). Core Image reads the rows a strip needs through a
        // CGImage over this provider (+53 MB for one strip of a 512 MB file, measured with a mapping).
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { PhotoProcessor.mark?("  fileBacked: open failed \(errno)"); return nil }
        let length = rowBytes * h
        let reader = FileReader(fd: fd)
        var callbacks = CGDataProviderDirectCallbacks(
            version: 0, getBytePointer: nil, releaseBytePointer: nil,
            getBytesAtPosition: { info, buffer, position, count in
                guard let info else { return 0 }
                let fd = Unmanaged<FileReader>.fromOpaque(info).takeUnretainedValue().fd
                var done = 0
                while done < count {
                    let n = pread(fd, buffer + done, count - done, off_t(position) + off_t(done))
                    if n <= 0 { break }
                    done += n
                }
                return done
            },
            releaseInfo: { info in if let info { Unmanaged<FileReader>.fromOpaque(info).release() } })
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                                | CGBitmapInfo.byteOrder16Little.rawValue)
        guard let provider = CGDataProvider(directInfo: Unmanaged.passRetained(reader).toOpaque(), size: off_t(length), callbacks: &callbacks),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: rowBytes, space: Self.workingSpace,
                               bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { PhotoProcessor.mark?("  fileBacked: CGImage failed"); return nil }
        // No colour management: the buffer holds working values, as the in-memory buffer does (colorSpace nil).
        let buffer = CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
        if Self.roiProbe != nil { Self.roiBuffers.append(buffer) }
        return buffer
    }
    private func colorStage(_ image: CIImage, _ v: ColorCorrection) -> CIImage {
        guard let colorKernel else {
            // Without the kernel keep the gains and a plain red rebuild; the tone curve is skipped.
            let matrix = CIFilter.colorMatrix()
            matrix.inputImage = image
            let g = v.castGains * v.neutralGains
            matrix.rVector = CIVector(x: CGFloat(g.x), y: CGFloat(v.redRebuild * g.y * 0.3), z: 0, w: 0)
            matrix.gVector = CIVector(x: 0, y: CGFloat(g.y), z: 0, w: 0)
            matrix.bVector = CIVector(x: 0, y: 0, z: CGFloat(g.z), w: 0)
            return matrix.outputImage ?? image
        }
        // The reference-adapted contribution reads the same image. A smoothed copy (CINoiseReduction, or a
        // small blur) of the restored image as a second kernel input made iOS render the frame wrong: its
        // edge rows broke and the whole output got about 7% darker, even at a reference strength of 0.0009
        // (simulator and iPhone 17, 1 Oct 2026). The Mac renders it differently, so the harness did not show
        // it. Without the smoothing the Mac harness measures more colour noise on m5 (sand 0.40 -> 0.76).
        let referenceInput = image
        return colorKernel.apply(extent: image.extent, arguments: [
            image, referenceInput, CIVector(x: CGFloat(v.castGains.x), y: CGFloat(v.castGains.y), z: CGFloat(v.castGains.z), w: 0),
            CIVector(x: CGFloat(v.waterTone.x), y: CGFloat(v.waterTone.y), z: CGFloat(v.waterTone.z), w: CGFloat(v.waterRedness)),
            CIVector(x: CGFloat(v.waterSaturation), y: CGFloat(v.waterChroma), z: CGFloat(v.redCeiling), w: CGFloat(v.violetGuard)),
            CIVector(x: CGFloat(v.redRebuild), y: CGFloat(v.redGateLow), z: CGFloat(v.redGateHigh), w: CGFloat(v.subjectRed)),
            CIVector(x: CGFloat(v.toneCurve), y: CGFloat(v.tonePivot), z: CGFloat(v.midLift), w: CGFloat(v.brightness + (1 - v.contrast) * 0.5)),
            CIVector(x: CGFloat(v.neutralGains.x), y: CGFloat(v.neutralGains.y), z: CGFloat(v.neutralGains.z), w: CGFloat(v.contrast)),
            CIVector(x: CGFloat(v.waterLit.x), y: CGFloat(v.waterLit.y), z: CGFloat(v.waterLit.z), w: CGFloat(v.lightGradient)),
            CIVector(x: CGFloat(v.subjectTone.x), y: CGFloat(v.subjectTone.y), z: CGFloat(v.subjectTone.z), w: 0),
            CIVector(x: CGFloat(v.referenceGains.x), y: CGFloat(v.referenceGains.y), z: CGFloat(v.referenceGains.z), w: CGFloat(v.referenceStrength))
        ]) ?? image
    }
    func blend(_ source: CIImage, _ target: CIImage, amount: Float) -> CIImage {
        // Dissolve interpolates complete results: 0 is exactly the source, 1 the target.
        let blend = CIFilter.dissolveTransition()
        blend.inputImage = source
        blend.targetImage = target
        blend.time = min(1, max(0, amount))
        return (blend.outputImage ?? source).cropped(to: source.extent)
    }
    func sdr(_ image: CIImage) -> CIImage {
        guard image.contentHeadroom > 1 else { return image }
        let tone = CIFilter.toneMapHeadroom()
        tone.inputImage = image
        tone.sourceHeadroom = image.contentHeadroom
        tone.targetHeadroom = 1
        return tone.outputImage ?? image
    }
}

/// The open file behind a strip buffer (FilterEngine.fileBacked). The file is already removed; closing the descriptor frees it.
final class FileReader: @unchecked Sendable {
    let fd: Int32
    init(fd: Int32) { self.fd = fd }
    deinit { close(fd) }
}
