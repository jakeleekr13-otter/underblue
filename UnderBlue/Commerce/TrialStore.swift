import Foundation
import Observation
import Security

/// What the free trial has used on this device. Kept in the Keychain (`KeychainTrialPersistence`).
/// Free exports carry a watermark (`Watermark`). Rules (Jake, 2 Nov 2026):
/// - Photos: the first `TrialPolicy.welcomePhotos` exports at any time, then one per `TrialPolicy.interval`.
/// - Videos: one per `TrialPolicy.interval`, first `TrialStore.videoSeconds` only, 1080p SDR.
struct TrialState: Codable, Equatable {
    /// How many of the welcome photos are used.
    var welcomePhotosUsed = 0
    /// The last free photo and video export, as absolute times. Nil: none yet.
    var lastPhoto: Date?
    var lastVideo: Date?
    /// The free exports reserved while an export runs, as "photo:3,video:1" (`TrialPolicy.pendingCounts`).
    /// Up to 1.1.10 it was "photo" or "video", one export. A new launch clears it, so a crash uses nothing.
    var pending: String?

    init(welcomePhotosUsed: Int = 0, lastPhoto: Date? = nil, lastVideo: Date? = nil, pending: String? = nil) {
        self.welcomePhotosUsed = welcomePhotosUsed
        self.lastPhoto = lastPhoto
        self.lastVideo = lastVideo
        self.pending = pending
    }

    private enum CodingKeys: String, CodingKey {
        case welcomePhotosUsed, lastPhoto, lastVideo, pending
        // Up to 1.1.9 the trial was one photo and one video in total, saved as two flags.
        case photoUsed, videoUsed
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        pending = try values.decodeIfPresent(String.self, forKey: .pending)
        lastPhoto = try values.decodeIfPresent(Date.self, forKey: .lastPhoto)
        lastVideo = try values.decodeIfPresent(Date.self, forKey: .lastVideo)
        if let used = try values.decodeIfPresent(Int.self, forKey: .welcomePhotosUsed) {
            welcomePhotosUsed = used
        } else {
            // The old free photo counts as one welcome photo, so 2 are left (Jake, 2 Nov 2026).
            // The old free video gives no wait: the daily video starts now.
            welcomePhotosUsed = try values.decodeIfPresent(Bool.self, forKey: .photoUsed) == true ? 1 : 0
        }
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(welcomePhotosUsed, forKey: .welcomePhotosUsed)
        try values.encodeIfPresent(lastPhoto, forKey: .lastPhoto)
        try values.encodeIfPresent(lastVideo, forKey: .lastVideo)
        try values.encodeIfPresent(pending, forKey: .pending)
    }
}

/// The trial rules as pure functions of the state and the time, so tests can set the clock.
enum TrialPolicy {
    static let welcomePhotos = 3
    static let videoSeconds: Double = 10
    static let interval: TimeInterval = 24 * 60 * 60

    static func welcomePhotosLeft(_ state: TrialState) -> Int { max(0, welcomePhotos - state.welcomePhotosUsed) }

    /// How many free exports of this kind one run may take now: the welcome photos left, else 1 once the wait
    /// is over, else 0. A first install takes 3 photos in one run (Jake, 4 Nov 2026).
    static func allowance(_ kind: ImportedMedia.Kind, state: TrialState, now: Date) -> Int {
        guard nextFree(kind, state: state, now: now) == nil else { return 0 }
        return kind == .photo ? max(1, welcomePhotosLeft(state)) : 1
    }

    static func pendingCounts(_ value: String?) -> [ImportedMedia.Kind: Int] {
        var counts: [ImportedMedia.Kind: Int] = [:]
        for part in (value ?? "").split(separator: ",") {
            let pieces = part.split(separator: ":")
            let kind: ImportedMedia.Kind? = pieces.first == "photo" ? .photo : pieces.first == "video" ? .video : nil
            guard let kind else { continue }
            counts[kind, default: 0] += pieces.count > 1 ? Int(pieces[1]) ?? 0 : 1
        }
        return counts.filter { $0.value > 0 }
    }
    static func pendingValue(_ counts: [ImportedMedia.Kind: Int]) -> String? {
        let parts = [ImportedMedia.Kind.photo, .video].compactMap { kind in
            counts[kind].flatMap { $0 > 0 ? "\(kind == .photo ? "photo" : "video"):\($0)" : nil }
        }
        return parts.isEmpty ? nil : parts.joined(separator: ",")
    }

    /// When the next free export of this kind is allowed. Nil: allowed now.
    /// The wait counts from the last free export, in absolute time, so a time-zone change does nothing.
    /// A clock set back before the last export does not help: the wait still ends at last + interval.
    /// A clock set forward only takes the next day early: back on the real time, the wait is longer by the same amount.
    static func nextFree(_ kind: ImportedMedia.Kind, state: TrialState, now: Date) -> Date? {
        if kind == .photo, welcomePhotosLeft(state) > 0 { return nil }
        guard let last = kind == .photo ? state.lastPhoto : state.lastVideo else { return nil }
        let next = last.addingTimeInterval(interval)
        return now >= next ? nil : next
    }
}

protocol TrialPersistence {
    func read() throws -> TrialState
    func write(_ state: TrialState) throws
}
struct KeychainTrialPersistence: TrialPersistence {
    let service: String
    init(service: String = "com.underblue.trial.v1") { self.service = service }
    /// On the Mac the item lives in the data protection keychain, as on iOS. The legacy file keychain ties an item to
    /// the app's code signature and can ask the user for their password after an update. A Mac item from 1.0.3 or
    /// earlier is moved over on the first read. Without the entitlement it needs (errSecMissingEntitlement), the
    /// legacy keychain stays in use, so the trial keeps working. 12 Dec 2026, not run on a Mac yet.
    private func query(dataProtection: Bool) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: "local-trial", kSecAttrSynchronizable as String: false]
        #if os(macOS)
        if dataProtection { q[kSecUseDataProtectionKeychain as String] = true }
        #endif
        return q
    }
    private var usesDataProtection: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }
    private func copy(dataProtection: Bool) -> (OSStatus, Data?) {
        var q = query(dataProtection: dataProtection)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        return (status, result as? Data)
    }
    private func decode(_ status: OSStatus, _ data: Data?) throws -> TrialState {
        if status == errSecItemNotFound { return TrialState() }
        guard status == errSecSuccess, let data, let state = try? JSONDecoder().decode(TrialState.self, from: data) else {
            throw UnderBlueError.trialUnavailable
        }
        return state
    }
    func read() throws -> TrialState {
        guard usesDataProtection else { let (status, data) = copy(dataProtection: false); return try decode(status, data) }
        let (status, data) = copy(dataProtection: true)
        if status == errSecMissingEntitlement { let (legacy, old) = copy(dataProtection: false); return try decode(legacy, old) }
        guard status == errSecItemNotFound else { return try decode(status, data) }
        // Nothing in the data protection keychain yet: move a legacy item over, if there is one.
        let (legacy, old) = copy(dataProtection: false)
        let state = try decode(legacy, old)
        if legacy == errSecSuccess, (try? store(state, dataProtection: true)) != nil {
            SecItemDelete(query(dataProtection: false) as CFDictionary)
        }
        return state
    }
    func write(_ state: TrialState) throws {
        do {
            try store(state, dataProtection: usesDataProtection)
        } catch KeychainWriteError.missingEntitlement {
            try store(state, dataProtection: false)
        }
    }
    private enum KeychainWriteError: Error { case missingEntitlement }
    private func store(_ state: TrialState, dataProtection: Bool) throws {
        let data = try JSONEncoder().encode(state)
        let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let base = query(dataProtection: dataProtection)
        var status = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var q = base
            attributes.forEach { q[$0.key] = $0.value }
            status = SecItemAdd(q as CFDictionary, nil)
        }
        if status == errSecMissingEntitlement, dataProtection { throw KeychainWriteError.missingEntitlement }
        guard status == errSecSuccess else { throw UnderBlueError.trialUnavailable }
    }
}

@MainActor @Observable
final class TrialStore {
    static let videoSeconds = TrialPolicy.videoSeconds
    private(set) var state = TrialState()
    private(set) var available = false
    private let persistence: any TrialPersistence
    private let diagnostics: DiagnosticRecorder?
    private let now: () -> Date
    init(persistence: any TrialPersistence = KeychainTrialPersistence(), diagnostics: DiagnosticRecorder? = nil,
         now: @escaping () -> Date = Date.init) {
        self.diagnostics = diagnostics
        self.persistence = persistence
        self.now = now
        reload()
    }
    func reload() {
        do {
            var saved = try persistence.read()
            // A pending export from a terminated process produced no deliverable file.
            if saved.pending != nil { saved.pending = nil; try persistence.write(saved) }
            state = saved; available = true
        } catch {
            available = false
            let failure = Failure.classify(error, operation: .trial)
            Task { await diagnostics?.record(failure, operation: .trial) }
        }
    }
    /// Reads the Keychain again when the last read failed (for example before the first unlock after a restart), so
    /// the trial does not stay unavailable until the app is relaunched. Does nothing while the trial reads fine, so a
    /// reservation in progress is never cleared.
    func retryIfUnavailable() { if !available { reload() } }
    var welcomePhotosLeft: Int { TrialPolicy.welcomePhotosLeft(state) }
    /// When the next free export of this kind is allowed. Nil: allowed now (or the trial can't be read).
    func nextFree(_ kind: ImportedMedia.Kind) -> Date? { TrialPolicy.nextFree(kind, state: state, now: now()) }
    func canExport(_ kind: ImportedMedia.Kind) -> Bool { available && state.pending == nil && nextFree(kind) == nil }
    /// How many free exports of this kind one run may take now. 0 while another export is reserved.
    func allowance(_ kind: ImportedMedia.Kind) -> Int {
        available && state.pending == nil ? TrialPolicy.allowance(kind, state: state, now: now()) : 0
    }
    /// Why a free export is not allowed now, for the Pro screen. Nil when it is allowed.
    func waitReason(_ kind: ImportedMedia.Kind) -> String? {
        guard available, let next = nextFree(kind) else { return nil }
        let wait = Self.formatWait(next.timeIntervalSince(now()))
        return kind == .photo ? String(localized: "Your next free photo is ready in \(wait). Pro exports without waiting or a watermark.")
            : String(localized: "Your next free video is ready in \(wait). Pro exports without waiting or a watermark.")
    }
    /// Hours and minutes, rounded up to the minute: "5 hr, 3 min".
    static func formatWait(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        return Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
    func reserve(_ kind: ImportedMedia.Kind) throws { try reserve([kind: 1]) }
    func commit(_ kind: ImportedMedia.Kind) throws { try commit([kind: 1]) }
    /// Reserves several free exports for one run. Each kind must fit its `allowance`.
    func reserve(_ counts: [ImportedMedia.Kind: Int]) throws {
        let wanted = counts.filter { $0.value > 0 }
        guard !wanted.isEmpty, wanted.allSatisfy({ allowance($0.key) >= $0.value }) else { throw UnderBlueError.trialUnavailable }
        var next = state
        next.pending = TrialPolicy.pendingValue(wanted)
        try persistence.write(next); state = next
    }
    /// Uses the free exports that were saved, at most the reserved ones, and ends the reservation.
    func commit(_ saved: [ImportedMedia.Kind: Int]) throws {
        let reserved = TrialPolicy.pendingCounts(state.pending)
        guard !reserved.isEmpty, saved.allSatisfy({ $0.value <= reserved[$0.key, default: 0] }) else {
            throw UnderBlueError.trialUnavailable
        }
        var next = state
        // Every free photo starts the wait, also a welcome one. So the first day gives 3 photos, not 4.
        let photos = saved[.photo, default: 0]
        if photos > 0 {
            next.welcomePhotosUsed += min(photos, TrialPolicy.welcomePhotosLeft(next))
            next.lastPhoto = now()
        }
        if saved[.video, default: 0] > 0 { next.lastVideo = now() }
        next.pending = nil
        try persistence.write(next); state = next
    }
    /// Uses one reserved free export as soon as it is saved. A batch run calls it per photo, so a run that the system
    /// ends partway (a crash, memory) still counts the photos already in the library; at the next launch only the
    /// unsaved rest is refunded. The rest stays reserved until commit or rollback.
    func use(_ kind: ImportedMedia.Kind) throws {
        var reserved = TrialPolicy.pendingCounts(state.pending)
        guard let left = reserved[kind], left > 0 else { throw UnderBlueError.trialUnavailable }
        reserved[kind] = left - 1
        var next = state
        if kind == .photo {
            next.welcomePhotosUsed += min(1, TrialPolicy.welcomePhotosLeft(next))
            next.lastPhoto = now()
        } else { next.lastVideo = now() }
        next.pending = TrialPolicy.pendingValue(reserved)
        try persistence.write(next); state = next
    }
    func rollback() throws {
        var next = state; next.pending = nil
        try persistence.write(next); state = next
    }
}
