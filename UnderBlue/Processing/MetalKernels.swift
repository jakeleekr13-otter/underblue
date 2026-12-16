import CoreImage

/// The Core Image kernels in the .metal files. Xcode compiles them into default.metallib at build time.
/// Compiling Metal source at run time needs Core Image's headers on the device. On an iPhone with
/// iOS 27.0 that failed: "Could not find included source CIKernelMetalLibPrivate.h" (29 Sep 2026).
enum MetalKernels {
    static let library: Data? = Bundle.main.url(forResource: "default", withExtension: "metallib")
        .flatMap { try? Data(contentsOf: $0) }

    /// Nil when the library or the function is missing. Owners then use their fallback.
    static func color(_ name: String) -> CIColorKernel? {
        guard let library else { return nil }
        return (try? CIKernel(functionName: name, fromMetalLibraryData: library)) as? CIColorKernel
    }
}

/// The kernel function names in default.metallib. Each .metal file maps its readable kernel name to the
/// name below with a #define, so the shipped library carries no readable names (MacAppStoreRelease.md#hardening).
/// A new kernel takes the next free number, here and in its .metal file. `KernelNameTests` checks that each one loads.
enum KernelName {
    static let appleLogDecode = "k01" // UnderBlueAppleLogDecode
    static let blackOffset = "k02" // UnderBlueBlackOffset
    static let calmKeep = "k03" // UnderBlueCalmKeep
    static let calmPremultiply = "k04" // UnderBlueCalmPremultiply
    static let calmShare = "k05" // UnderBlueCalmShare
    static let calmSpread = "k06" // UnderBlueCalmSpread
    static let calmWeight = "k07" // UnderBlueCalmWeight
    static let contrastTransmission = "k08" // UnderBlueContrastTransmission
    static let depthBlend = "k09" // UnderBlueDepthBlend
    static let detail = "k10" // UnderBlueDetail
    static let finishColor = "k11" // UnderBlueFinishColor
    static let grain = "k12" // UnderBlueGrain
    static let highlightShoulder = "k13" // UnderBlueHighlightShoulder
    static let liftToWide = "k14" // UnderBlueLiftToWide
    static let lightDetail = "k15" // UnderBlueLightDetail
    static let lightEdge = "k16" // UnderBlueLightEdge
    static let lumaTransfer = "k17" // UnderBlueLumaTransfer
    static let objectColour = "k18" // UnderBlueObjectColour
    static let objectColourVideo = "k19" // UnderBlueObjectColourVideo
    static let reexpand = "k20" // UnderBlueReexpand
    static let restoration = "k21" // UnderBlueRestoration
    static let restoredDetail = "k22" // UnderBlueRestoredDetail
    static let subjectFreeLight = "k23" // UnderBlueSubjectFreeLight
    static let subjectLift = "k24" // UnderBlueSubjectLift
    static let subjectWeight = "k25" // UnderBlueSubjectWeight
    static let violetCalm = "k26" // UnderBlueVioletCalm
    static let waterCalm = "k27" // UnderBlueWaterCalm
    static let waterCore = "k28" // UnderBlueWaterCore
    static let unsharpFromBlur = "k29" // UnderBlueUnsharpFromBlur

    static let all = [appleLogDecode, blackOffset, calmKeep, calmPremultiply, calmShare, calmSpread, calmWeight, contrastTransmission, depthBlend, detail, finishColor, grain, highlightShoulder, liftToWide, lightDetail, lightEdge, lumaTransfer, objectColour, objectColourVideo, reexpand, restoration, restoredDetail, subjectFreeLight, subjectLift, subjectWeight, violetCalm, waterCalm, waterCore, unsharpFromBlur]
}
