import Combine
import Foundation
import IOKit.ps
import Metal

// MARK: - Hardware Types

public enum CPUArchitecture: String, Codable, Sendable, Hashable {
    case arm64 = "arm64"
    case x86_64 = "x86_64"
    case rosettaArm64 = "rosetta_arm64"

    public var displayName: String {
        switch self {
        case .arm64: return "Apple Silicon (arm64)"
        case .x86_64: return "Intel (x86_64)"
        case .rosettaArm64: return "Apple Silicon via Rosetta"
        }
    }

    public var isIntel: Bool {
        self == .x86_64
    }
}

public enum ModelTier: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case lite = "lite"
    case balanced = "balanced"
    case pro = "pro"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .lite: return "Lite"
        case .balanced: return "Balanced"
        case .pro: return "Pro"
        }
    }

    public var subtitle: String {
        switch self {
        case .lite: return "8 GB RAM or Intel Mac • Lowest memory footprint"
        case .balanced: return "16 GB RAM (Default) • Best speed & accuracy balance"
        case .pro: return "32 GB+ RAM • Highest accuracy & larger context"
        }
    }
}

public enum PowerThrottleState: Sendable, Equatable, Hashable {
    case normal
    case throttled(reason: String)
    case paused(reason: String)

    public var isPaused: Bool {
        if case .paused = self { return true }
        return false
    }

    public var isThrottled: Bool {
        if case .throttled = self { return true }
        return false
    }

    public var label: String {
        switch self {
        case .normal: return "Normal"
        case .throttled(let reason): return "Throttled: \(reason)"
        case .paused(let reason): return "Paused: \(reason)"
        }
    }
}

public struct TierConfiguration: Sendable, Equatable {
    public let tier: ModelTier
    public let defaultWhisperModelID: String
    public let defaultLLMModelID: String
    public let unloadLLMAfterPass: Bool
    public let llmContextSize: UInt32
    public let llmMaxTokens: Int32
    public let llmGPULayers: Int32
    public let whisperUseGPU: Bool
    public let whisperThreads: Int32
    public let llmThreads: Int32
    public let screenCaptureIntervalSeconds: TimeInterval
    public let rollupIntervalSeconds: TimeInterval
    public let estimatedRAMDescription: String

    public init(
        tier: ModelTier,
        defaultWhisperModelID: String,
        defaultLLMModelID: String,
        unloadLLMAfterPass: Bool,
        llmContextSize: UInt32,
        llmMaxTokens: Int32,
        llmGPULayers: Int32,
        whisperUseGPU: Bool,
        whisperThreads: Int32,
        llmThreads: Int32,
        screenCaptureIntervalSeconds: TimeInterval,
        rollupIntervalSeconds: TimeInterval,
        estimatedRAMDescription: String
    ) {
        self.tier = tier
        self.defaultWhisperModelID = defaultWhisperModelID
        self.defaultLLMModelID = defaultLLMModelID
        self.unloadLLMAfterPass = unloadLLMAfterPass
        self.llmContextSize = llmContextSize
        self.llmMaxTokens = llmMaxTokens
        self.llmGPULayers = llmGPULayers
        self.whisperUseGPU = whisperUseGPU
        self.whisperThreads = whisperThreads
        self.llmThreads = llmThreads
        self.screenCaptureIntervalSeconds = screenCaptureIntervalSeconds
        self.rollupIntervalSeconds = rollupIntervalSeconds
        self.estimatedRAMDescription = estimatedRAMDescription
    }
}

public struct HardwareSnapshot: Sendable, Equatable {
    public let architecture: CPUArchitecture
    public let cpuBrand: String
    public let physicalCores: Int
    public let logicalCores: Int
    public let performanceCores: Int
    public let totalRAMBytes: UInt64
    public let osVersion: OperatingSystemVersion
    public let metalDeviceName: String?
    public let hasMetalGPU: Bool
    public let availableDiskBytes: Int64
    public let isOnBattery: Bool
    public let batteryPercent: Int?
    public let isCharging: Bool
    public let isLowPowerModeEnabled: Bool
    public let thermalState: ProcessInfo.ThermalState
    public let recommendedTier: ModelTier
    public let throttleState: PowerThrottleState

    public var totalRAMGB: Double {
        Double(totalRAMBytes) / (1024 * 1024 * 1024)
    }

    public var availableDiskGB: Double {
        Double(availableDiskBytes) / (1024 * 1024 * 1024)
    }

    public var osVersionString: String {
        "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)"
    }

    public var supportsCoreAudioProcessTaps: Bool {
        if osVersion.majorVersion > 14 { return true }
        return osVersion.majorVersion == 14 && osVersion.minorVersion >= 2
    }

    public var supportsSCScreenshotManager: Bool {
        osVersion.majorVersion >= 14
    }

    public var thermalStateLabel: String {
        switch thermalState {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }

    public static func == (lhs: HardwareSnapshot, rhs: HardwareSnapshot) -> Bool {
        lhs.architecture == rhs.architecture &&
            lhs.cpuBrand == rhs.cpuBrand &&
            lhs.physicalCores == rhs.physicalCores &&
            lhs.logicalCores == rhs.logicalCores &&
            lhs.performanceCores == rhs.performanceCores &&
            lhs.totalRAMBytes == rhs.totalRAMBytes &&
            lhs.osVersion.majorVersion == rhs.osVersion.majorVersion &&
            lhs.osVersion.minorVersion == rhs.osVersion.minorVersion &&
            lhs.osVersion.patchVersion == rhs.osVersion.patchVersion &&
            lhs.metalDeviceName == rhs.metalDeviceName &&
            lhs.hasMetalGPU == rhs.hasMetalGPU &&
            lhs.availableDiskBytes == rhs.availableDiskBytes &&
            lhs.isOnBattery == rhs.isOnBattery &&
            lhs.batteryPercent == rhs.batteryPercent &&
            lhs.isCharging == rhs.isCharging &&
            lhs.isLowPowerModeEnabled == rhs.isLowPowerModeEnabled &&
            lhs.thermalState == rhs.thermalState &&
            lhs.recommendedTier == rhs.recommendedTier &&
            lhs.throttleState == rhs.throttleState
    }
}

// MARK: - Hardware Profiler

@MainActor
public final class HardwareProfiler: ObservableObject {
    nonisolated public static let minimumDiskFloorBytes: Int64 = 5 * 1024 * 1024 * 1024 // 5 GB
    nonisolated public static let defaultDownloadHeadroomBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GB

    private enum DefaultsKey {
        static let tierOverride = "pulsee.hardware.tierOverride"
        static let unloadLLMAfterPassOverride = "pulsee.hardware.unloadLLMAfterPass"
        static let screenIntervalOverride = "pulsee.hardware.screenIntervalSeconds"
        static let rollupIntervalOverride = "pulsee.hardware.rollupIntervalSeconds"
    }

    @Published public private(set) var snapshot: HardwareSnapshot
    @Published public var selectedTierOverride: ModelTier? {
        didSet {
            if let override = selectedTierOverride {
                userDefaults.set(override.rawValue, forKey: DefaultsKey.tierOverride)
            } else {
                userDefaults.removeObject(forKey: DefaultsKey.tierOverride)
            }
            objectWillChange.send()
        }
    }
    @Published public var customUnloadLLMAfterPass: Bool? {
        didSet {
            if let value = customUnloadLLMAfterPass {
                userDefaults.set(value, forKey: DefaultsKey.unloadLLMAfterPassOverride)
            } else {
                userDefaults.removeObject(forKey: DefaultsKey.unloadLLMAfterPassOverride)
            }
        }
    }
    @Published public var screenCaptureIntervalOverride: Double? {
        didSet {
            if let value = screenCaptureIntervalOverride {
                userDefaults.set(value, forKey: DefaultsKey.screenIntervalOverride)
            } else {
                userDefaults.removeObject(forKey: DefaultsKey.screenIntervalOverride)
            }
        }
    }
    @Published public var rollupIntervalOverride: Double? {
        didSet {
            if let value = rollupIntervalOverride {
                userDefaults.set(value, forKey: DefaultsKey.rollupIntervalOverride)
            } else {
                userDefaults.removeObject(forKey: DefaultsKey.rollupIntervalOverride)
            }
        }
    }

    private let userDefaults: UserDefaults
    private var cancellables: Set<AnyCancellable> = []
    private var diskRefreshTimer: Timer?
    private var powerSourceRunLoopSource: CFRunLoopSource?

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults

        if let rawTier = userDefaults.string(forKey: DefaultsKey.tierOverride) {
            self.selectedTierOverride = ModelTier(rawValue: rawTier)
        } else {
            self.selectedTierOverride = nil
        }

        if userDefaults.object(forKey: DefaultsKey.unloadLLMAfterPassOverride) != nil {
            self.customUnloadLLMAfterPass = userDefaults.bool(forKey: DefaultsKey.unloadLLMAfterPassOverride)
        } else {
            self.customUnloadLLMAfterPass = nil
        }

        if userDefaults.object(forKey: DefaultsKey.screenIntervalOverride) != nil {
            let val = userDefaults.double(forKey: DefaultsKey.screenIntervalOverride)
            self.screenCaptureIntervalOverride = val > 0 ? val : nil
        } else {
            self.screenCaptureIntervalOverride = nil
        }

        if userDefaults.object(forKey: DefaultsKey.rollupIntervalOverride) != nil {
            let val = userDefaults.double(forKey: DefaultsKey.rollupIntervalOverride)
            self.rollupIntervalOverride = val > 0 ? val : nil
        } else {
            self.rollupIntervalOverride = nil
        }

        self.snapshot = Self.probeHardware()
        startMonitoring()
    }

    deinit {
        diskRefreshTimer?.invalidate()
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    public var activeTier: ModelTier {
        selectedTierOverride ?? snapshot.recommendedTier
    }

    public var activeConfiguration: TierConfiguration {
        let base = Self.configuration(for: activeTier, hardware: snapshot)
        return TierConfiguration(
            tier: base.tier,
            defaultWhisperModelID: base.defaultWhisperModelID,
            defaultLLMModelID: base.defaultLLMModelID,
            unloadLLMAfterPass: customUnloadLLMAfterPass ?? base.unloadLLMAfterPass,
            llmContextSize: base.llmContextSize,
            llmMaxTokens: base.llmMaxTokens,
            llmGPULayers: base.llmGPULayers,
            whisperUseGPU: base.whisperUseGPU,
            whisperThreads: base.whisperThreads,
            llmThreads: base.llmThreads,
            screenCaptureIntervalSeconds: screenCaptureIntervalOverride ?? base.screenCaptureIntervalSeconds,
            rollupIntervalSeconds: rollupIntervalOverride ?? base.rollupIntervalSeconds,
            estimatedRAMDescription: base.estimatedRAMDescription
        )
    }

    public func refresh() {
        snapshot = Self.probeHardware()
    }

    public func hasEnoughDiskSpace(
        forRequiredBytes requiredBytes: Int64,
        headroomBytes: Int64 = defaultDownloadHeadroomBytes
    ) -> Bool {
        let disk = Self.queryAvailableDiskBytes()
        let requiredTotal = requiredBytes + headroomBytes
        return disk >= max(requiredTotal, Self.minimumDiskFloorBytes)
    }

    // MARK: - Pure Policy Helpers (Unit-Testable)

    nonisolated public static func recommendTier(ramBytes: UInt64, architecture: CPUArchitecture) -> ModelTier {
        if architecture.isIntel {
            return .lite
        }
        let ramGB = Double(ramBytes) / (1024 * 1024 * 1024)
        // Use slight threshold tolerance because reported physical memory can be ~15.8 or ~31.5 GB.
        if ramGB >= 30.0 {
            return .pro
        } else if ramGB >= 14.0 {
            return .balanced
        } else {
            return .lite
        }
    }

    nonisolated public static func evaluateThrottleState(
        isOnBattery: Bool,
        isLowPowerMode: Bool,
        availableDiskBytes: Int64,
        thermalState: ProcessInfo.ThermalState
    ) -> PowerThrottleState {
        if availableDiskBytes < minimumDiskFloorBytes {
            let gb = Double(availableDiskBytes) / (1024 * 1024 * 1024)
            return .paused(reason: String(format: "Low disk space (%.1f GB free < 5.0 GB floor)", max(0, gb)))
        }
        if thermalState == .critical {
            return .paused(reason: "Critical thermal pressure")
        }
        if isOnBattery && isLowPowerMode {
            return .throttled(reason: "Battery + Low Power Mode")
        }
        if thermalState == .serious {
            return .throttled(reason: "Elevated thermal pressure")
        }
        return .normal
    }

    nonisolated public static func configuration(for tier: ModelTier, hardware: HardwareSnapshot) -> TierConfiguration {
        let canUseMetal = hardware.hasMetalGPU && !hardware.architecture.isIntel
        let perfCores = max(1, hardware.performanceCores)
        let logicalCores = max(1, hardware.logicalCores)

        switch tier {
        case .lite:
            return TierConfiguration(
                tier: .lite,
                defaultWhisperModelID: "whisper-tiny-en",
                defaultLLMModelID: "llm-qwen25-1.5b-q4km",
                unloadLLMAfterPass: true,
                llmContextSize: 2048,
                llmMaxTokens: 384,
                llmGPULayers: canUseMetal ? 99 : 0,
                whisperUseGPU: canUseMetal,
                whisperThreads: Int32(max(1, min(4, perfCores))),
                llmThreads: Int32(max(1, min(4, logicalCores))),
                screenCaptureIntervalSeconds: 10.0,
                rollupIntervalSeconds: 180.0,
                estimatedRAMDescription: "~1.2 GB LLM (unloaded after pass) + ~270 MB Whisper"
            )
        case .balanced:
            return TierConfiguration(
                tier: .balanced,
                defaultWhisperModelID: "whisper-distil-small-en",
                defaultLLMModelID: "llm-qwen25-3b-q4km",
                unloadLLMAfterPass: false,
                llmContextSize: 4096,
                llmMaxTokens: 512,
                llmGPULayers: canUseMetal ? 99 : 0,
                whisperUseGPU: canUseMetal,
                whisperThreads: Int32(max(2, min(6, perfCores))),
                llmThreads: Int32(max(2, min(6, perfCores))),
                screenCaptureIntervalSeconds: 7.0,
                rollupIntervalSeconds: 120.0,
                estimatedRAMDescription: "~2.5–3.0 GB LLM + ~500 MB Whisper"
            )
        case .pro:
            return TierConfiguration(
                tier: .pro,
                defaultWhisperModelID: "whisper-distil-medium-en",
                defaultLLMModelID: "llm-qwen25-7b-q4km",
                unloadLLMAfterPass: false,
                llmContextSize: 6144,
                llmMaxTokens: 768,
                llmGPULayers: canUseMetal ? 99 : 0,
                whisperUseGPU: canUseMetal,
                whisperThreads: Int32(max(2, min(6, perfCores))),
                llmThreads: Int32(max(2, min(8, perfCores))),
                screenCaptureIntervalSeconds: 5.0,
                rollupIntervalSeconds: 90.0,
                estimatedRAMDescription: "~5.0–5.5 GB LLM + ~1.0 GB Whisper"
            )
        }
    }

    // MARK: - Monitoring

    private func startMonitoring() {
        let nc = NotificationCenter.default
        nc.publisher(for: NSNotification.Name.NSProcessInfoPowerStateDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refresh()
            }
            .store(in: &cancellables)

        nc.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refresh()
            }
            .store(in: &cancellables)

        let contextPtr = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { ctx in
            guard let ctx else { return }
            let profiler = Unmanaged<HardwareProfiler>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in
                profiler.refresh()
            }
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, contextPtr)?.takeRetainedValue() {
            powerSourceRunLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        diskRefreshTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    // MARK: - Hardware Probes

    private static func probeHardware() -> HardwareSnapshot {
        let arch = detectArchitecture()
        let brand = sysctlString("machdep.cpu.brand_string") ?? arch.displayName
        let physical = max(1, sysctlInt("hw.physicalcpu") ?? ProcessInfo.processInfo.activeProcessorCount)
        let logical = max(1, sysctlInt("hw.logicalcpu") ?? ProcessInfo.processInfo.processorCount)
        let perfCores = max(1, sysctlInt("hw.perflevel0.physicalcpu") ?? physical)
        let ram = ProcessInfo.processInfo.physicalMemory
        let osVersion = ProcessInfo.processInfo.operatingSystemVersion

        let metalDevice = MTLCreateSystemDefaultDevice()
        let metalName = metalDevice?.name
        let hasMetal = metalDevice != nil

        let diskBytes = queryAvailableDiskBytes()
        let power = queryBatteryState()
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let thermal = ProcessInfo.processInfo.thermalState

        let recommended = recommendTier(ramBytes: ram, architecture: arch)
        let throttle = evaluateThrottleState(
            isOnBattery: power.isOnBattery,
            isLowPowerMode: lowPower,
            availableDiskBytes: diskBytes,
            thermalState: thermal
        )

        return HardwareSnapshot(
            architecture: arch,
            cpuBrand: brand,
            physicalCores: physical,
            logicalCores: logical,
            performanceCores: perfCores,
            totalRAMBytes: ram,
            osVersion: osVersion,
            metalDeviceName: metalName,
            hasMetalGPU: hasMetal,
            availableDiskBytes: diskBytes,
            isOnBattery: power.isOnBattery,
            batteryPercent: power.percent,
            isCharging: power.isCharging,
            isLowPowerModeEnabled: lowPower,
            thermalState: thermal,
            recommendedTier: recommended,
            throttleState: throttle
        )
    }

    private static func detectArchitecture() -> CPUArchitecture {
        #if arch(arm64)
        return .arm64
        #elseif arch(x86_64)
        let translated = sysctlInt("sysctl.proc_translated") ?? 0
        let hasArm64 = sysctlInt("hw.optional.arm64") ?? 0
        if translated == 1 || hasArm64 == 1 {
            return .rosettaArm64
        }
        return .x86_64
        #else
        return .x86_64
        #endif
    }

    private static func queryAvailableDiskBytes() -> Int64 {
        let probeURL = AppDirectories.appSupportURL
        let fallbackURL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let targetURL = FileManager.default.fileExists(atPath: probeURL.path) ? probeURL : fallbackURL

        if let values = try? targetURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
                return important
            }
            if let regular = values.volumeAvailableCapacity {
                return Int64(regular)
            }
        }
        return 0
    }

    private static func queryBatteryState() -> (isOnBattery: Bool, percent: Int?, isCharging: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              !list.isEmpty else {
            return (false, nil, false)
        }

        for ps in list {
            guard let description = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let powerSourceState = description[kIOPSPowerSourceStateKey as String] as? String
            let isOnBattery = (powerSourceState == kIOPSBatteryPowerValue as String)
            let isCharging = (description[kIOPSIsChargingKey as String] as? Bool) ?? false
            let current = description[kIOPSCurrentCapacityKey as String] as? Int
            let maxCap = description[kIOPSMaxCapacityKey as String] as? Int
            var percent: Int?
            if let current, let maxCap, maxCap > 0 {
                percent = Int((Double(current) / Double(maxCap)) * 100.0)
            }
            return (isOnBattery, percent, isCharging)
        }

        return (false, nil, false)
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else {
            return nil
        }
        return Int(value)
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        return String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
