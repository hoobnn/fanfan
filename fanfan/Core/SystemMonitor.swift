//
//  File: SystemMonitor.swift / 文件：SystemMonitor.swift
//  Target: fanfan / 目标：fanfan
//
//  Created by haobin on 2026/5/15. / 创建者：haobin，日期：2026/5/15。
//  Description: SMC-backed system temperature and fan telemetry monitor. / 描述：基于 SMC 的系统温度与风扇遥测监控。
//

import Foundation
import Combine
import IOKit

// MARK: - Data Structures / 中文：数据结构

struct TemperatureReading {
    let cpu: Double?
    let gpu: Double?
}

struct FanReading {
    let id: Int
    let speed: Int
    let minSpeed: Int
    let maxSpeed: Int
}

struct SensorReading: Identifiable, Equatable {
    let id: String       // SMC key
    let name: String     // Human-readable name
    let temperature: Double
    let category: SensorCategory

    static func == (lhs: SensorReading, rhs: SensorReading) -> Bool {
        lhs.id == rhs.id && abs(lhs.temperature - rhs.temperature) < 0.1
    }
}

struct SensorSection: Identifiable, Equatable {
    let category: SensorCategory
    let sensors: [SensorReading]
    let maxTemperature: Double

    var id: SensorCategory { category }

    static func sections(from sensors: [SensorReading]) -> [SensorSection] {
        let grouped = Dictionary(grouping: sensors, by: \.category)
        return SensorCategory.allCases.compactMap { category in
            guard let categorySensors = grouped[category] else { return nil }
            return SensorSection(
                category: category,
                sensors: categorySensors,
                maxTemperature: categorySensors.map(\.temperature).max() ?? 0
            )
        }
    }
}

enum SensorCategory: String, CaseIterable {
    case cpu = "CPU"
    case gpu = "GPU"
    case memory = "Memory"
    case storage = "Storage"
    case battery = "Battery"
    case system = "System"
    case ambient = "Ambient"

    /// Localized label for section headers. Falls back to the raw English name. / 中文：分区标题的本地化标签；缺失时回退到原始英文名称。
    var displayName: String {
        NSLocalizedString("sensor.category.\(rawValue.lowercased())",
                          value: rawValue, comment: "")
    }

    var icon: String {
        switch self {
        case .cpu: return "cpu"
        case .gpu: return "display"
        case .memory: return "memorychip"
        case .storage: return "internaldrive"
        case .battery: return "battery.100"
        case .system: return "desktopcomputer"
        case .ambient: return "thermometer.sun"
        }
    }
}

// MARK: - SMC Types (Compatible with actual Apple SMC) / 中文：SMC 类型（兼容真实 Apple SMC）

private typealias SMCBytes = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                               UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                               UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                               UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)

// SMC key as 4-character code (FourCharCode) / 中文：SMC 键的 4 字符代码（FourCharCode）
private func fourCharCodeFrom(_ string: String) -> UInt32 {
    var result: UInt32 = 0
    for (index, char) in string.utf8.prefix(4).enumerated() {
        result |= UInt32(char) << (8 * (3 - index))
    }
    return result
}

private func stringFrom(fourCharCode: UInt32) -> String {
    let bytes = [
        UInt8((fourCharCode >> 24) & 0xFF),
        UInt8((fourCharCode >> 16) & 0xFF),
        UInt8((fourCharCode >> 8) & 0xFF),
        UInt8(fourCharCode & 0xFF)
    ]
    return String(bytes: bytes, encoding: .ascii) ?? "????"
}

// SMC Version structure / 中文：SMC 版本结构
private struct SMCKeyData_vers_t {
    var major: UInt8 = 0
    var minor: UInt8 = 0
    var build: UInt8 = 0
    var reserved: UInt8 = 0
    var release: UInt16 = 0
}

// SMC Limit Data / 中文：SMC 限制数据
private struct SMCKeyData_pLimitData_t {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
}

// SMC Key Info structure / 中文：SMC 键信息结构
private struct SMCKeyData_keyInfo_t {
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
}

// Main SMC structure - must match kernel's SMCParamStruct exactly / 中文：主 SMC 结构，必须与内核的 SMCParamStruct 完全匹配
private struct SMCParamStruct {
    var key: UInt32 = 0
    var vers = SMCKeyData_vers_t()
    var pLimitData = SMCKeyData_pLimitData_t()
    var keyInfo = SMCKeyData_keyInfo_t()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
}

// SMC selector (kSMCUserClientOpen = 0, kSMCHandleYPCEvent = 2, etc.) / 中文：SMC selector（kSMCUserClientOpen = 0、kSMCHandleYPCEvent = 2 等）
private let KERNEL_INDEX_SMC: UInt32 = 2

// SMC commands / 中文：SMC 命令
private let SMC_CMD_READ_BYTES: UInt8 = 5
private let SMC_CMD_WRITE_BYTES: UInt8 = 6
private let SMC_CMD_READ_INDEX: UInt8 = 8
private let SMC_CMD_READ_KEYINFO: UInt8 = 9

// MARK: - System Monitor Class / 中文：系统监控类

class SystemMonitor: ObservableObject {
    /// Display values: hottest per-key reading after `TemperatureDisplayFilter`. / 中文：显示值：经 `TemperatureDisplayFilter` 处理后逐键读数的最大值。
    @Published var cpuTemperature: Double?
    @Published var gpuTemperature: Double?
    @Published private(set) var cpuAverageTemperature: Double?
    /// Control values: EMA of the raw hottest reading, fed to `FanController`. / 中文：控制值：原始最高读数的 EMA，供 `FanController` 使用。
    @Published private(set) var controlCpuTemperature: Double?
    @Published private(set) var controlGpuTemperature: Double?
    /// Per-key CPU / GPU display rows, from the same fast-tier read as the / 中文：逐键 CPU / GPU 显示行，与上面的显示值来自同一次快速档读取；
    /// display values above; published only while the popover is open. / 中文：仅在 popover 打开时发布。
    @Published private(set) var dieSensors: [SensorReading] = []
    /// Slow-tier sensors (memory, storage, battery, system, ambient). / 中文：慢速档传感器（内存、存储、电池、系统、环境）。
    @Published var allSensors: [SensorReading] = []
    @Published var fanSpeeds: [Int] = []
    @Published private(set) var measuredRPM: [Int?] = []
    let temperatureSamples = PassthroughSubject<(Date, Double), Never>()
    // Compare against both actual and requested RPM while the system spins up.
    private(set) var fanDemand: [Int] = []
    @Published var fanMinSpeeds: [Int] = []
    @Published var fanMaxSpeeds: [Int] = []
    @Published var numberOfFans: Int = 0
    @Published var isMonitoring = false
    @Published var hasAccess = false
    @Published var lastError: String?
    @Published private(set) var rawMaxTemperature: Double?
    @Published private(set) var lastValidCpuTemperatureAt: Date?
    @Published private(set) var lastValidGpuTemperatureAt: Date?

    /// Guards `smcConnection` and `keyInfoCache`, the only state reachable from
    /// both the main thread (`checkAccess`, `startMonitoring`) and
    /// `readingsQueue` (every reader, plus `reopenSMCConnection`).
    ///
    /// A lock rather than confining the state to `readingsQueue`: a single pass
    /// on that queue holds it for 30+ IOKit round-trips, so a main-thread
    /// `sync` would have traded this race for a visible hang. The lock is held
    /// only to copy the handle out or to touch the cache — never across an
    /// IOKit call — so the two paths never serialize on real work.
    ///
    /// Without it, a main-thread check could race an in-flight
    /// `reopenSMCConnection`: observing the momentarily-zeroed handle opens a
    /// second `IOServiceOpen` over the first, leaking a mach port each time,
    /// and `keyInfoCache` is a plain Dictionary whose concurrent mutation is
    /// undefined behaviour rather than merely a stale read.
    private let smcStateLock = NSLock()
    private var smcConnection: io_connect_t = 0
    private var monitoringTimer: Timer?
    private var monitoringInterval: TimeInterval {
        let val = UserDefaults.standard.double(forKey: "monitoringInterval")
        return val > 0 ? val : 2.0
    }
    private let readingsQueue = DispatchQueue(label: "app.fanfan.smc-readings", qos: .userInitiated)
    private var keyInfoCache: [UInt32: SMCKeyData_keyInfo_t] = [:]
    private var isReadingUpdateInFlight = false
    private var knownFanCount = 0
    private var lastValidCpuTemperatureTime: Date?
    private var lastValidGpuTemperatureTime: Date?
    private let temperatureStaleTimeout: TimeInterval = 10
    private var lastSMCReconnectAttemptTime: Date?
    private var smcReconnectAttemptCount = 0

    // Temperature sensor keys - ordered by priority / 中文：温度传感器键，按优先级排序
    private let cpuTempKeys = ["TC0P", "TCXC", "TC0E", "TC0F", "TC0D", "TC1C", "TC2C", "TC3C", "TC4C"]
    private let gpuTempKeys = ["TGDD", "TG0P", "TG0D", "TG0E", "TG0F"]
    private let appleChipTempKeys = ["Tp09", "Tp0T", "Tp01", "Tp05", "Tp0D", "Tp0b"]

    // Comprehensive sensor key map: SMC key -> (display name, category) / 中文：完整传感器键映射：SMC 键 ->（显示名称、类别）
    private let sensorKeyMap: [(String, String, SensorCategory)] = [
        // CPU / 中文：CPU
        ("TC0P", "CPU Proximity", .cpu),
        ("TC0E", "CPU Die", .cpu),
        ("TC0F", "CPU Die", .cpu),
        ("TC0D", "CPU Diode", .cpu),
        ("TCXC", "CPU Core", .cpu),
        ("TC1C", "CPU Core 1", .cpu),
        ("TC2C", "CPU Core 2", .cpu),
        ("TC3C", "CPU Core 3", .cpu),
        ("TC4C", "CPU Core 4", .cpu),
        ("TC5C", "CPU Core 5", .cpu),
        ("TC6C", "CPU Core 6", .cpu),
        ("TC7C", "CPU Core 7", .cpu),
        ("TC8C", "CPU Core 8", .cpu),
        ("Tp01", "CPU P-Cluster", .cpu),
        ("Tp05", "CPU E-Cluster", .cpu),
        ("Tp09", "CPU Proximity", .cpu),
        ("Tp0D", "CPU", .cpu),
        ("Tp0b", "CPU", .cpu),
        ("Tp0T", "CPU", .cpu),
        // GPU / 中文：GPU
        ("TGDD", "GPU Die", .gpu),
        ("TG0P", "GPU Proximity", .gpu),
        ("TG0D", "GPU Diode", .gpu),
        ("TG0E", "GPU", .gpu),
        ("TG0F", "GPU", .gpu),
        ("TG1D", "GPU Die 2", .gpu),
        // Memory / 中文：内存
        ("TM0P", "Memory Proximity", .memory),
        ("TM00", "DIMM 1", .memory),
        ("TM01", "DIMM 2", .memory),
        ("TM02", "DIMM 3", .memory),
        ("TM03", "DIMM 4", .memory),
        ("TM08", "Memory", .memory),
        // Storage / 中文：存储
        ("TH0P", "HDD Proximity", .storage),
        ("TH1P", "HDD 2", .storage),
        ("TN0D", "SSD Diode", .storage),
        ("TN0P", "SSD Proximity", .storage),
        ("TN1P", "NAND", .storage),
        // Battery / 中文：电池
        ("TB0T", "Battery Sensor 1", .battery),
        ("TB1T", "Battery Sensor 2", .battery),
        ("TB2T", "Battery Sensor 3", .battery),
        ("TB3T", "Battery", .battery),
        // System / Ambient / 中文：系统 / 环境
        ("TA0P", "Ambient", .ambient),
        ("TA1P", "Ambient 2", .ambient),
        ("Ts0P", "Palm Rest", .system),
        ("Ts1P", "Palm Rest 2", .system),
        ("Ts2P", "Bottom Case", .system),
        ("TI0P", "Thunderbolt", .system),
        ("TI1P", "Thunderbolt 2", .system),
        ("TW0P", "Airport Card", .system),
    ]

    // Discovered valid sensor keys (populated on first full scan) / 中文：已发现的有效传感器键（首次完整扫描时填充）
    private var discoveredSensorKeys: [(String, String, SensorCategory)] = []
    private var discoveredCpuKeys: [String] = []
    private var discoveredGpuKeys: [String] = []
    private var hasDoneFullScan = false
    private var lastFullScanAttemptTime: Date?
    private let fullScanRetryInterval: TimeInterval = 30

    /// Tiered polling: the full sensor list (`scanAllSensors`) is expensive — / 中文：分级采样：完整传感器列表（`scanAllSensors`）开销较大——
    /// 30+ IOKit round-trips on Macs with rich SMC catalogues. The fast tier / 中文：在 SMC 传感器丰富的机型上要做 30+ 次 IOKit 往返。快速档
    /// (CPU/GPU temp, fan RPM) runs every `monitoringInterval`; the slow tier / 中文：（CPU/GPU 温度、风扇转速）按 `monitoringInterval` 跑；慢速档
    /// (full sensor scan) runs at most every `slowSensorScanInterval`. / 中文：（完整传感器扫描）最多每 `slowSensorScanInterval` 一次。
    private var lastSensorScanTime: Date?
    private var slowSensorScanInterval: TimeInterval {
        max(6.0, monitoringInterval * 3)
    }

    /// Gates the slow-tier full sensor scan to when the popover is on screen. / 中文：把慢档全传感器扫描限制在 popover 显示期间。
    /// The sensor list and the SSD / battery sensor temps it feeds are only / 中文：它喂养的传感器列表与 SSD / 电池温度仅在 popover
    /// visible then; while closed the fast tier (CPU/GPU temp + fan RPM, needed / 中文：打开时可见；关闭时快档（CPU/GPU 温度 + 风扇转速，
    /// by the menu-bar icon and auto control) keeps running but the ~30 IOKit / 中文：供菜单栏图标与自动控制使用）继续跑，但每 6 秒
    /// round-trips of the scan are skipped. Accessed only on `readingsQueue`. / 中文：约 30 次 IOKit 往返的扫描被跳过。仅在 `readingsQueue` 访问。
    private var sensorScanActive = false

    /// Fanless Macs (e.g. some MacBook Airs) report zero fans; without a / 中文：无风扇 Mac（如部分 MacBook Air）报告 0 个风扇；
    /// throttle the `F0Ac` probe would re-run on every tick forever. Re-probe / 中文：不节流的话 `F0Ac` 探测会每个 tick 永远重跑。
    /// at most every `zeroFanReprobeInterval` so transient SMC failures still / 中文：改为最多每 `zeroFanReprobeInterval` 重探一次，
    /// self-heal. Accessed only on `readingsQueue`. / 中文：瞬时 SMC 失败仍能自愈。仅在 `readingsQueue` 访问。
    private var lastZeroFanProbeTime: Date?
    private let zeroFanReprobeInterval: TimeInterval = 30

    /// Fan `Mn` / `Mx` SMC keys are hardware-fixed limits; reading them every / 中文：风扇 `Mn` / `Mx` SMC 键是硬件固化上下限；每个 tick 重读
    /// tick wastes IOKit traffic. Cache once per fan-count and invalidate only / 中文：浪费 IOKit。按风扇数缓存一次，只有风扇数变化时
    /// when the fan count changes (e.g. hot-pluggable behavior on some chassis). / 中文：才失效（例如某些机型支持热插拔风扇）。
    private var cachedFanLimits: (count: Int, mins: [Int], maxes: [Int])?

    // Keys that have a curated (friendly, localizable) name in sensorKeyMap. / 中文：在 sensorKeyMap 中有精选友好且可本地化名称的键。
    private lazy var curatedSensorKeys: Set<String> = Set(sensorKeyMap.map { $0.0 })

    // EMA smoothing for the control path only / 中文：仅用于控制路径的 EMA 平滑
    private var smoothedCpuTemp: Double?
    private var smoothedGpuTemp: Double?
    private let smoothingAlpha: Double = 0.1

    // Display-path sources. Accessed only on `readingsQueue`. / 中文：显示路径数据源，仅在 `readingsQueue` 访问。
    private var cpuDisplaySource = TemperatureDisplaySource(medianWindow: 3)
    private var gpuDisplaySource = TemperatureDisplaySource(medianWindow: 3)
    // Slow tier runs every 6 s+, so no median — it would add 12 s of lag. / 中文：慢速档至少 6 秒一次，不做中位数，否则多出 12 秒滞后。
    private var slowDisplayFilters: [SensorCategory: TemperatureDisplayFilter] = [:]

    // Cached effective SMC keys / 中文：缓存的有效 SMC 键
    // A *set*, not a single key: Apple Silicon spreads the die across dozens of / 中文：这里是「集合」而非单个键：Apple Silicon 把裸片拆成
    // per-core sensors and the hot cluster is not the first key that parses. / 中文：数十个 per-core 传感器，最热的簇并不是第一个能读通的键。
    // See `liveReadings` for why we take the max rather than the first. / 中文：取最大值而非首个命中的原因见 `liveReadings`。
    private var cachedCpuKeys: [String] = []
    private var cachedGpuKeys: [String] = []

    // Plausibility band for a die temperature reading. / 中文：裸片温度读数的合理区间。
    private let temperatureFloor: Double = 10
    private let temperatureCeiling: Double = 150

    // Consecutive read failure tracking / 中文：连续读取失败跟踪
    private var cpuReadFailures: Int = 0
    private var gpuReadFailures: Int = 0
    private let maxConsecutiveFailures: Int = 10
    
    init() {
        // Try to connect on init / 中文：初始化时尝试连接
        // Direct call, not `readingsQueue.sync`: initialization runs before any
        // other thread can reach this instance, so nothing can race here.
        _ = openSMCConnection()
    }

    deinit {
        // Also direct — `deinit` runs after the last reference is gone, so the
        // queue holds no further work for this instance. Hopping onto the queue
        // here would deadlock if the last reference were released from it.
        stopMonitoring()
        closeSMCConnection()
    }
    
    // MARK: - SMC Connection Management / 中文：SMC 连接管理

    /// The current handle, or 0. Copied out under the lock so callers can run
    /// their IOKit call without holding it.
    private func currentSMCConnection() -> io_connect_t {
        smcStateLock.lock()
        defer { smcStateLock.unlock() }
        return smcConnection
    }

    private func cachedKeyInfo(_ keyCode: UInt32) -> SMCKeyData_keyInfo_t? {
        smcStateLock.lock()
        defer { smcStateLock.unlock() }
        return keyInfoCache[keyCode]
    }

    private func storeKeyInfo(_ info: SMCKeyData_keyInfo_t, for keyCode: UInt32) {
        smcStateLock.lock()
        defer { smcStateLock.unlock() }
        keyInfoCache[keyCode] = info
    }

    private func openSMCConnection() -> Bool {
        smcStateLock.lock()
        let existing = smcConnection
        smcStateLock.unlock()
        if existing != 0 {
            DispatchQueue.main.async { self.hasAccess = true }
            return true
        }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else {
            DispatchQueue.main.async {
                self.lastError = "AppleSMC service not found"
                self.hasAccess = false
            }
            return false
        }

        defer { IOObjectRelease(service) }

        // Open into a local handle, then publish it under the lock. Two callers
        // can both pass the "no connection yet" check above; the loser closes
        // its own handle instead of overwriting the winner's and leaking it.
        var opened: io_connect_t = 0
        let result = IOServiceOpen(service, mach_task_self_, 0, &opened)

        if result == kIOReturnSuccess {
            smcStateLock.lock()
            if smcConnection == 0 {
                smcConnection = opened
            } else if opened != smcConnection {
                IOServiceClose(opened)
            }
            smcStateLock.unlock()
            DispatchQueue.main.async {
                self.hasAccess = true
                self.lastError = nil
            }
            return true
        } else {
            let errorString = describeIOReturn(result)
            DispatchQueue.main.async {
                self.lastError = "Failed to open SMC connection: \(errorString)"
                self.hasAccess = false
            }
            return false
        }
    }
    
    private func closeSMCConnection() {
        // Detach under the lock, close outside it: once the handle is cleared no
        // other thread can reach it, and `IOServiceClose` never runs while a
        // reader could still copy the same handle out.
        smcStateLock.lock()
        let handle = smcConnection
        smcConnection = 0
        smcStateLock.unlock()
        if handle != 0 {
            IOServiceClose(handle)
        }
    }
    
    private func describeIOReturn(_ result: IOReturn) -> String {
        switch Int32(bitPattern: UInt32(result)) {
        case kIOReturnSuccess: return "Success"
        case kIOReturnError: return "General error"
        case kIOReturnNoMemory: return "No memory"
        case kIOReturnNoResources: return "No resources"
        case kIOReturnBadArgument: return "Bad argument"
        case kIOReturnNotPrivileged: return "Not privileged (needs root)"
        case kIOReturnNotOpen: return "Not open"
        case kIOReturnNotFound: return "Not found"
        case kIOReturnNotReadable: return "Not readable"
        case kIOReturnNotWritable: return "Not writable"
        default: return "Error code: \(result)"
        }
    }
    
    /// Open the SMC connection if needed and report whether it is usable.
    ///
    /// Callable from any thread; `smcStateLock` makes the check-then-open safe
    /// against a concurrent `reopenSMCConnection` on `readingsQueue`.
    ///
    /// Returns the connection state directly rather than reading `hasAccess`,
    /// which is `@Published` and therefore only updated on the main thread a
    /// moment later — so a caller acting on the return value would otherwise be
    /// one run-loop turn behind.
    func checkAccess() -> Bool {
        if currentSMCConnection() != 0 {
            return true
        }
        return openSMCConnection()
    }
    
    // MARK: - Monitoring Control / 中文：监控控制
    
    func startMonitoring() {
        stopMonitoring()
        // Via `checkAccess` so the connection is opened on `readingsQueue`,
        // which owns it — see the note on `smcConnection`.
        guard checkAccess() else {
            print("SMC: Cannot start monitoring - no connection")
            return
        }
        isMonitoring = true

        // Initial read / 中文：初始读取
        updateReadings()

        // Callers are main-actor isolated. Create synchronously so a following
        // stop cannot miss a timer whose creation is still queued.
        let interval = monitoringInterval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.updateReadings()
        }
        timer.tolerance = interval * 0.15
        RunLoop.main.add(timer, forMode: .common)
        monitoringTimer = timer
    }

    private func detectFanCount() -> Int {
        var count = 0
        for i in 0..<8 {
            let key = String(format: "F%dAc", i)
            if readSMCValue(key: key) != nil {
                count += 1
            } else {
                break
            }
        }
        return count
    }
    
    func stopMonitoring() {
        monitoringTimer?.invalidate()
        monitoringTimer = nil
        isMonitoring = false
    }

    func setMonitoringInterval(_ interval: TimeInterval) {
        let clamped = max(0.5, min(5.0, interval))
        UserDefaults.standard.set(clamped, forKey: "monitoringInterval")
        if isMonitoring { startMonitoring() }
    }

    /// Driven by the popover's appear/disappear so the slow sensor scan only / 中文：由 popover 的 appear/disappear 驱动，使慢档传感器扫描
    /// runs while its data is on screen. Re-activating clears the throttle so / 中文：仅在其数据可见时运行。重新激活时清除节流，
    /// the freshly opened popover gets a fresh scan on the next tick. / 中文：让刚打开的 popover 在下一个 tick 拿到新鲜扫描。
    func setSensorScanActive(_ active: Bool) {
        readingsQueue.async { [weak self] in
            guard let self = self else { return }
            if active && !self.sensorScanActive {
                self.lastSensorScanTime = nil
            }
            self.sensorScanActive = active
        }
    }
    
    // MARK: - Reading Updates / 中文：读数更新
    
    private func updateReadings() {
        // Slow IOKit calls must not create an ever-growing queue of stale timer
        // jobs. One fresh snapshot is enough; the next timer tick can try again.
        guard !isReadingUpdateInFlight else { return }
        isReadingUpdateInFlight = true

        readingsQueue.async { [weak self] in
            guard let self = self else { return }

            // Key discovery must precede the first temperature read: the curated / 中文：键发现必须先于首次温度读取：写死的
            // `appleChipTempKeys` are inactive placeholders on Apple Silicon (all / 中文：`appleChipTempKeys` 在 Apple Silicon 上是未激活的占位值
            // six sit at 40.00 °C on an M4 Pro), so without the discovered set the / 中文：（M4 Pro 上六个全是 40.00 °C），没有发现集合的话
            // control path has no live sensor to read. Runs once, then no-ops. / 中文：控制路径根本读不到活跃传感器。只跑一次，之后是空操作。
            self.ensureFullScan()

            // Fast tier: CPU / GPU temperature + fan RPM, every tick. / 中文：快速档：每个 tick 都读 CPU / GPU 温度 + 风扇转速。
            let cpuReadings = self.readCpuReadings()
            let gpuReadings = self.readGpuReadings()
            let rawCpuTemp = cpuReadings.values.max()
            let rawGpuTemp = gpuReadings.values.max()
            let now = Date()
            let currentRawMax = [rawCpuTemp, rawGpuTemp]
                .compactMap { $0 }
                .filter { $0 > 0 && $0 < 150 }
                .max()
            if rawCpuTemp != nil { self.lastValidCpuTemperatureTime = now }
            if rawGpuTemp != nil { self.lastValidGpuTemperatureTime = now }
            let cpuIsFresh = self.lastValidCpuTemperatureTime.map {
                now.timeIntervalSince($0) <= self.temperatureStaleTimeout
            } ?? false
            let gpuIsFresh = self.lastValidGpuTemperatureTime.map {
                now.timeIntervalSince($0) <= self.temperatureStaleTimeout
            } ?? false
            var cpuTemp = self.smoothTemperature(raw: rawCpuTemp, smoothed: &self.smoothedCpuTemp)
            var gpuTemp = self.smoothTemperature(raw: rawGpuTemp, smoothed: &self.smoothedGpuTemp)
            if !cpuIsFresh {
                self.smoothedCpuTemp = nil
                cpuTemp = nil
            }
            if !gpuIsFresh {
                self.smoothedGpuTemp = nil
                gpuTemp = nil
            }

            // Display path: per-key median + integer hysteresis. A tick with no / 中文：显示路径：逐键中位数 + 整数回差。本周期没读到
            // readings keeps the last value while the source is still fresh. / 中文：数据时，只要数据源仍新鲜就沿用上次的值。
            let cpuDisplayReadings = self.cpuDisplaySource.update(cpuReadings, isFresh: cpuIsFresh)
            let gpuDisplayReadings = self.gpuDisplaySource.update(gpuReadings, isFresh: gpuIsFresh)
            let cpuDisplay = cpuDisplayReadings.values.max()
            let gpuDisplay = gpuDisplayReadings.values.max()
            let cpuAverageDisplay = Self.cpuAverage(from: cpuDisplayReadings)
            let dieRows: [SensorReading]? = self.sensorScanActive
                ? self.sensorRows(cpuDisplayReadings, category: .cpu)
                    + self.sensorRows(gpuDisplayReadings, category: .gpu)
                : nil

            let detectedFanCount = self.resolveFanCount(now: now)
            let (speeds, minSpeeds, maxSpeeds, demand, measured) = self.readFanData(fanCount: detectedFanCount)
            let requiredSourceIsStale: Bool = {
                (self.lastValidCpuTemperatureTime != nil && !cpuIsFresh) ||
                (self.lastValidGpuTemperatureTime != nil && !gpuIsFresh)
            }()
            if requiredSourceIsStale {
                let retryExponent = min(self.smcReconnectAttemptCount, 5)
                let reconnectDelay = min(
                    300.0,
                    self.temperatureStaleTimeout * Double(1 << retryExponent)
                )
                let reconnectAllowed = self.lastSMCReconnectAttemptTime.map {
                    now.timeIntervalSince($0) >= reconnectDelay
                } ?? true
                if reconnectAllowed {
                    self.lastSMCReconnectAttemptTime = now
                    self.smcReconnectAttemptCount += 1
                    self.reopenSMCConnection()
                }
            } else {
                self.smcReconnectAttemptCount = 0
            }

            // Publish the safety/control snapshot before the expensive one-time
            // key discovery, so startup fan control never waits on thousands of
            // SMC index probes.
            DispatchQueue.main.async {
                if self.controlCpuTemperature != cpuTemp { self.controlCpuTemperature = cpuTemp }
                if self.controlGpuTemperature != gpuTemp { self.controlGpuTemperature = gpuTemp }
                if self.cpuTemperature != cpuDisplay { self.cpuTemperature = cpuDisplay }
                if self.gpuTemperature != gpuDisplay { self.gpuTemperature = gpuDisplay }
                if self.cpuAverageTemperature != cpuAverageDisplay {
                    self.cpuAverageTemperature = cpuAverageDisplay
                }
                if let dieRows, self.dieSensors != dieRows { self.dieSensors = dieRows }
                if self.rawMaxTemperature != currentRawMax { self.rawMaxTemperature = currentRawMax }
                if rawCpuTemp != nil { self.lastValidCpuTemperatureAt = now }
                if rawGpuTemp != nil { self.lastValidGpuTemperatureAt = now }
                if self.measuredRPM != measured { self.measuredRPM = measured }
                self.temperatureSamples.send((now, max(cpuDisplay ?? 0, gpuDisplay ?? 0)))
                self.fanDemand = demand
                if self.fanSpeeds != speeds { self.fanSpeeds = speeds }
                if self.fanMinSpeeds != minSpeeds { self.fanMinSpeeds = minSpeeds }
                if self.fanMaxSpeeds != maxSpeeds { self.fanMaxSpeeds = maxSpeeds }

                let effectiveFanCount = max(detectedFanCount, speeds.count)
                if self.numberOfFans != effectiveFanCount {
                    self.numberOfFans = effectiveFanCount
                }
            }

            // Slow tier: full sensor list. `scanAllSensors` does up to ~30 IOKit / 中文：慢速档：完整传感器列表。`scanAllSensors` 要做 ~30 次
            // round-trips on rich-catalogue Macs, so cap it to `slowSensorScan- / 中文：IOKit 往返（在传感器丰富的机型上），因此最多每
            // Interval`. Intervening ticks keep the previously published list. / 中文：`slowSensorScanInterval` 跑一次；中间 tick 沿用上一份。
            let needsSensorScan: Bool = {
                // Skip entirely while the popover (the only consumer) is closed. / 中文：唯一消费方 popover 关闭时整段跳过。
                guard self.sensorScanActive else { return false }
                guard let last = self.lastSensorScanTime else { return true }
                return now.timeIntervalSince(last) >= self.slowSensorScanInterval
            }()
            let scannedSensors: [SensorReading]? = needsSensorScan ? self.scanAllSensors() : nil
            if needsSensorScan { self.lastSensorScanTime = now }

            DispatchQueue.main.async {
                if let scannedSensors, self.allSensors != scannedSensors {
                    self.allSensors = scannedSensors
                }
                self.isReadingUpdateInFlight = false
            }
        }
    }

    func temperatureIsFresh(at now: Date = Date()) -> Bool {
        Self.temperatureSourcesAreFresh(
            cpuLastValidAt: lastValidCpuTemperatureAt,
            gpuLastValidAt: lastValidGpuTemperatureAt,
            now: now,
            timeout: temperatureStaleTimeout
        )
    }

    static func temperatureSourcesAreFresh(
        cpuLastValidAt: Date?,
        gpuLastValidAt: Date?,
        now: Date,
        timeout: TimeInterval
    ) -> Bool {
        var hasKnownSource = false
        if let cpuLastValidAt {
            hasKnownSource = true
            if now.timeIntervalSince(cpuLastValidAt) > timeout {
                return false
            }
        }
        if let gpuLastValidAt {
            hasKnownSource = true
            if now.timeIntervalSince(gpuLastValidAt) > timeout {
                return false
            }
        }
        return hasKnownSource
    }

    private func reopenSMCConnection() {
        closeSMCConnection()
        // The cache describes keys as seen through the old handle, so it has to
        // go with it — under the lock, since readers may be probing it.
        smcStateLock.lock()
        keyInfoCache.removeAll()
        smcStateLock.unlock()
        cachedCpuKeys = []
        cachedGpuKeys = []
        cpuReadFailures = 0
        gpuReadFailures = 0
        cachedFanLimits = nil
        hasDoneFullScan = false
        lastFullScanAttemptTime = nil
        discoveredSensorKeys.removeAll()
        discoveredCpuKeys.removeAll()
        discoveredGpuKeys.removeAll()
        _ = openSMCConnection()
    }

    /// Known fan count, or a throttled re-probe when none were found yet. / 中文：已知风扇数；尚未发现风扇时做节流后的重探测。
    private func resolveFanCount(now: Date) -> Int {
        if knownFanCount > 0 { return knownFanCount }
        if let last = lastZeroFanProbeTime,
           now.timeIntervalSince(last) < zeroFanReprobeInterval {
            return 0
        }
        let count = detectFanCount()
        knownFanCount = count
        lastZeroFanProbeTime = count == 0 ? now : nil
        return count
    }

    /// Reads actual/target RPM every tick; `Mn` / `Mx` come from [[cachedFanLimits]]. / 中文：每个 tick 读 actual/target RPM；`Mn` / `Mx` 走 [[cachedFanLimits]] 缓存。
    private func readFanData(fanCount: Int) -> (speeds: [Int], mins: [Int], maxes: [Int], demand: [Int], measured: [Int?]) {
        var measured: [Int?] = []
        var demand: [Int] = []
        var speeds: [Int] = []
        for i in 0..<fanCount {
            let actualKey = String(format: "F%dAc", i)
            let targetKey = String(format: "F%dTg", i)
            let actual = readSMCFanSpeed(key: actualKey)
            let target = readSMCFanSpeed(key: targetKey)
            let reading = actual.flatMap { $0 >= 0 ? validateFanRPM($0) : nil }
            measured.append(reading)
            let displayed = reading ?? target ?? 0
            speeds.append(validateFanRPM(displayed))
            // An incomplete batch cannot authorize taking over any fan.
            if let actual, let target, actual >= 0, target >= 0 {
                demand.append(validateFanRPM(max(actual, target)))
            }
        }

        if let cached = cachedFanLimits, cached.count == fanCount {
            return (speeds, cached.mins, cached.maxes, demand, measured)
        }

        var minSpeeds: [Int] = []
        var maxSpeeds: [Int] = []
        var allReadsSucceeded = true
        for i in 0..<fanCount {
            let maxKey = String(format: "F%dMx", i)
            // `F%dMn` is the firmware's idle speed, not a limit: fanfan may stop the fan. / 中文：`F%dMn` 是固件怠速而非下限，fanfan 可让风扇停转。
            minSpeeds.append(FanRPMBounds.floorRPM)
            if let m = readSMCFanSpeed(key: maxKey) {
                maxSpeeds.append(validateFanRPM(m))
            } else {
                maxSpeeds.append(-1)
                allReadsSucceeded = false
            }
        }
        let positiveMaxima = maxSpeeds.filter { $0 > 0 }
        // If one fan's maximum is temporarily unreadable, use the lowest known
        // peer ceiling rather than the highest; the latter can overdrive an
        // asymmetric lower-RPM fan. The daemon independently enforces hardware
        // bounds as the final safety boundary.
        let peerMax = positiveMaxima.min()
        for i in maxSpeeds.indices where maxSpeeds[i] <= 0 {
            maxSpeeds[i] = peerMax ?? FanRPMBounds.fallbackMaxWhenSMCUnreadable
        }
        // Only cache when every `Mx` read came back from SMC. Transient / 中文：只有当每个 `Mx` 都从 SMC 真实读到才缓存。
        // failures (startup race, wake-from-sleep, SMC reconnect) used to / 中文：临时失败（启动期、唤醒、SMC 重连）以前每 tick 重读，
        // self-heal on the next tick — caching fallback values would freeze / 中文：会自然恢复；如果把 fallback 写进缓存，
        // them in place until the fan count changes (i.e. effectively never). / 中文：直到风扇数量变化（实际上永远不会）才解锁。
        if allReadsSucceeded {
            cachedFanLimits = (fanCount, minSpeeds, maxSpeeds)
        }
        return (speeds, minSpeeds, maxSpeeds, demand, measured)
    }

    // MARK: - Full Sensor Scan / 中文：完整传感器扫描

    /// One-time discovery: enumerate every SMC key the Mac exposes, keep the / 中文：One-time discovery: enumerate every SMC 键 the Mac exposes, keep the
    /// ones that read as real temperatures, and categorize them. Falls back to / 中文：ones that 读取 as real 温度s, and categorize them. Falls back to
    /// probing the curated key map if enumeration is unavailable. / 中文：probing the curated 键 map if enumeration is unavailable.
    private func ensureFullScan() {
        guard !hasDoneFullScan else { return }
        let now = Date()
        if let lastFullScanAttemptTime,
           now.timeIntervalSince(lastFullScanAttemptTime) < fullScanRetryInterval {
            return
        }
        lastFullScanAttemptTime = now

        var discovered = enumerateTemperatureSensors()
        if discovered.isEmpty {
            // Enumeration failed — fall back to probing the curated list. / 中文：枚举失败时回退为探测精选列表。
            for (key, name, category) in sensorKeyMap {
                if let temp = readSMCValue(key: key), temp > 0, temp < 150 {
                    discovered.append((key, name, category))
                }
            }
        }

        let filtered = filterSensors(discovered)
        discoveredSensorKeys = filtered
        // The control path takes the *unfiltered* set. `filterSensors` exists to / 中文：控制路径使用「未过滤」的集合。`filterSensors` 是为
        // keep the sensor *list* tidy — curated keys first, capped per category — / 中文：让传感器「列表」保持整洁——精选键优先、每类封顶——
        // which is the wrong shape for choosing a control input: on an M4 Pro the / 中文：但用来挑选控制输入就完全不对：在 M4 Pro 上
        // curated CPU keys are all inactive placeholders parked at 40.00 °C and / 中文：精选 CPU 键全是停在 40.00 °C 的未激活占位值，
        // they fill every capped slot, hiding all 53 live die sensors from the / 中文：而它们占满了所有封顶名额，把 53 个真实裸片传感器
        // PID loop. Feed the loop everything and take the max of `liveReadings`. / 中文：全部挡在 PID 环之外。把全部喂给它，对 `liveReadings` 取最大值。
        discoveredCpuKeys = discovered.filter { $0.2 == .cpu }.map { $0.0 }
        discoveredGpuKeys = discovered.filter { $0.2 == .gpu }.map { $0.0 }
        // Do not permanently cache a transient startup failure. A later tick can
        // retry after backoff once AppleSMC has recovered.
        hasDoneFullScan = !discovered.isEmpty
        print("SMC: Discovered \(discovered.count) temperature sensors, kept \(filtered.count) for display, \(discoveredCpuKeys.count) CPU / \(discoveredGpuKeys.count) GPU for control")
    }

    /// Cap on how many sensors to keep per category — the SMC exposes far more / 中文：Cap on how many 传感器s to keep per category — the SMC exposes far more
    /// keys than is useful for a simple temperature viewer. / 中文：键s than is useful for a simple 温度 viewer.
    private let maxSensorsPerCategory = 4

    /// Trim the discovered set to a tidy, stable subset: curated (friendly-named) / 中文：将发现结果裁剪成稳定的小集合：优先保留精选的友好命名传感器
    /// sensors win, the rest fill up to a per-category cap in deterministic / 中文：传感器s win, the rest fill up to a per-category cap in deterministic
    /// order. Runs once at discovery so the sensor list never flickers. / 中文：order. Runs once at discovery so the 传感器 list never flickers.
    private func filterSensors(
        _ sensors: [(String, String, SensorCategory)]
    ) -> [(String, String, SensorCategory)] {
        var result: [(String, String, SensorCategory)] = []
        // CPU / GPU rows come from the fast tier (`dieSensors`), not this list. / 中文：CPU / GPU 行来自快速档（`dieSensors`），不走这份列表。
        // Only die sensors have known 40.00 °C placeholders; other categories / 中文：只有裸片传感器有已知的 40.00 °C 占位值；
        // can legitimately read 40 °C. / 中文：其他类别真实读数也可能恰好是 40 °C。
        for category in SensorCategory.allCases where category != .cpu && category != .gpu {
            let inCategory = sensors.filter { $0.2 == category }
            guard !inCategory.isEmpty else { continue }
            let curated = inCategory.filter { curatedSensorKeys.contains($0.0) }
            let generic = inCategory
                .filter { !curatedSensorKeys.contains($0.0) }
                .sorted { $0.0 < $1.0 }
            result.append(contentsOf: (curated + generic).prefix(maxSensorsPerCategory))
        }
        return result
    }

    /// Read every sensor found during the one-time full scan. Display names are / 中文：读取 every 传感器 found during the one-time full scan. Display names are
    /// localized here (not baked in) so a language change takes effect live: / 中文：在这里本地化而不是提前固化，因此语言切换可以即时生效：
    /// curated keys look up `sensor.<KEY>` (English name as fallback), unknown / 中文：curated 键s look up `传感器.<KEY>` (English name as 回退), unknown
    /// keys fall back to a localized "<Category> Sensor". / 中文：键s fall back to a localized "<Category> 传感器".
    private func scanAllSensors() -> [SensorReading] {
        ensureFullScan()

        var raw: [SensorCategory: [String: Double]] = [:]
        for (key, _, category) in discoveredSensorKeys {
            guard let temp = readSMCValue(key: key), temp > 0, temp < 150 else { continue }
            raw[category, default: [:]][key] = temp
        }
        var sensors: [SensorReading] = []
        for category in SensorCategory.allCases {
            guard let readings = raw[category] else { continue }
            var filter = slowDisplayFilters[category]
                ?? TemperatureDisplayFilter(medianWindow: 1)
            let display = filter.update(readings)
            slowDisplayFilters[category] = filter
            sensors += sensorRows(display, category: category)
        }
        return sensors
    }

    /// Build list rows for one category's display readings, ordered by key. / 中文：把一个类别的显示读数构造成列表行，按键排序。
    private func sensorRows(_ readings: [String: Double], category: SensorCategory) -> [SensorReading] {
        readings.keys.sorted().map { key in
            SensorReading(id: key, name: displayName(for: key, category: category),
                          temperature: readings[key]!, category: category)
        }
    }

    private lazy var curatedSensorNames: [String: String] = Dictionary(
        sensorKeyMap.map { ($0.0, $0.1) },
        uniquingKeysWith: { first, _ in first }
    )

    private func displayName(for key: String, category: SensorCategory) -> String {
        if let name = curatedSensorNames[key] {
            return NSLocalizedString("sensor.\(key)", value: name, comment: "")
        }
        return String(format: NSLocalizedString("sensor.generic", comment: ""), category.displayName)
    }

    // MARK: - SMC Key Enumeration / 中文：SMC 键枚举

    /// Total number of keys the SMC exposes (via the `#KEY` meta-key). / 中文：SMC 暴露的键总数（通过 `#KEY` 元键读取）。
    private func readSMCKeyCount() -> Int {
        guard let count = readSMCValue(key: "#KEY") else { return 0 }
        return Int(count)
    }

    /// Read the SMC key name at a given enumeration index. / 中文：读取指定枚举索引上的 SMC 键名。
    private func readSMCKey(atIndex index: Int) -> String? {
        let connection = currentSMCConnection()
        guard connection != 0 else { return nil }

        var input = SMCParamStruct()
        input.data8 = SMC_CMD_READ_INDEX
        input.data32 = UInt32(index)

        var output = SMCParamStruct()
        var outputSize = MemoryLayout<SMCParamStruct>.size

        let result = IOConnectCallStructMethod(
            connection,
            KERNEL_INDEX_SMC,
            &input,
            MemoryLayout<SMCParamStruct>.size,
            &output,
            &outputSize
        )

        guard result == kIOReturnSuccess, output.result == 0, output.key != 0 else {
            return nil
        }
        return stringFrom(fourCharCode: output.key)
    }

    /// Enumerate all SMC keys and return the ones that read as real / 中文：Enumerate all SMC 键s and return the ones that 读取 as real
    /// temperatures, categorized by key prefix. Curated names take priority so / 中文：温度s, categorized by 键 prefix. Curated names take priority so
    /// known sensors keep their friendly labels; everything else (including / 中文：known 传感器s keep their friendly labels; everything else (including
    /// Apple Silicon's lowercase `Tg..` GPU keys) is discovered automatically. / 中文：Apple Sil图标's lowercase `Tg..` GPU 键s) is discovered 自动ally.
    private func enumerateTemperatureSensors() -> [(String, String, SensorCategory)] {
        let count = readSMCKeyCount()
        guard count > 0, count < 8192 else { return [] }

        let curated = Dictionary(
            sensorKeyMap.map { ($0.0, ($0.1, $0.2)) },
            uniquingKeysWith: { first, _ in first }
        )

        var found: [(String, String, SensorCategory)] = []
        var seen = Set<String>()

        for i in 0..<count {
            guard let key = readSMCKey(atIndex: i) else { continue }
            guard key.hasPrefix("T"), !seen.contains(key) else { continue }
            guard let temp = readSMCValue(key: key), temp > 0, temp < 150 else { continue }
            seen.insert(key)

            if let (name, category) = curated[key] {
                found.append((key, name, category))
            } else {
                let (name, category) = Self.categorize(key: key)
                found.append((key, name, category))
            }
        }
        return found
    }

    /// Heuristic categorization, by key prefix, for keys not in the curated map. / 中文：对不在精选映射中的键按前缀进行启发式分类。
    private static func categorize(key: String) -> (String, SensorCategory) {
        let category: SensorCategory
        if key.hasPrefix("TC") || key.hasPrefix("Tp") {
            category = .cpu
        } else if key.hasPrefix("TG") || key.hasPrefix("Tg") {
            category = .gpu
        } else if key.hasPrefix("TM") {
            category = .memory
        } else if key.hasPrefix("TH") || key.hasPrefix("TN") {
            category = .storage
        } else if key.hasPrefix("TB") {
            category = .battery
        } else if key.hasPrefix("TA") {
            category = .ambient
        } else {
            category = .system
        }
        return ("\(category.rawValue) Sensor", category)
    }

    // MARK: - Temperature Smoothing (EMA) / 中文：温度平滑（EMA）

    private func smoothTemperature(raw: Double?, smoothed: inout Double?) -> Double? {
        guard let raw = raw, raw > 0, raw < 150 else { return smoothed }
        guard let current = smoothed else {
            smoothed = raw
            return raw
        }
        // Asymmetric smoothing: faster rise (alpha=0.25), slow fall (alpha=0.1). / 中文：非对称平滑：较快升温（alpha=0.25），缓慢降温（alpha=0.1）。
        let alpha = raw > current ? 0.25 : smoothingAlpha
        let result = alpha * raw + (1 - alpha) * current
        smoothed = result
        return result
    }

    // MARK: - Cached Key Reading / 中文：缓存键读取

    /// Plausible readings across a candidate key set; callers take the max. / 中文：候选键集合中的合理读数；调用方取最大值。
    ///
    /// Apple Silicon exposes the die as dozens of per-core sensors whose values / 中文：Apple Silicon 把裸片暴露成数十个 per-core 传感器，
    /// span a wide band at any instant, so the first key that parses is not the / 中文：同一时刻读数分布很宽，因此首个能读通的键
    /// hot one. Measured on an M4 Pro: under load the curated `Tp09` read / 中文：并不是最热的那个。M4 Pro 实测：负载下精选的 `Tp09`
    /// 60.8 °C against a 80.0 °C hottest P-core, and at idle it read 3.4 °C / 中文：读到 60.8 °C，而最热的 P-core 是 80.0 °C；空闲时
    /// against a true 77 °C. Taking the maximum instead keeps the control loop / 中文：它读到 3.4 °C，而真实值是 77 °C。改取最大值
    /// fed with the real thermal state rather than an idle or gated core. / 中文：才能让控制环拿到真实热状态，而非空闲/门控核心的读数。
    ///
    /// `placeholderReading` filters sensors parked at exactly 40.00 °C: on this / 中文：`placeholderReading` 过滤恰好停在 40.00 °C 的传感器：
    /// hardware idle/unpopulated cores report that constant rather than a live / 中文：本机上空闲/未启用的核心报这个常量而非真实读数
    /// value (unlike the ~1–2 °C gated reading seen on earlier Apple Silicon), / 中文：（不同于早期 Apple Silicon 的约 1–2 °C 门控值），
    /// and letting it through would pin an idle machine's reading at 40 °C. / 中文：放行它会把空闲机器的读数钉在 40 °C。
    ///
    /// Returns every plausible reading rather than only the max, so the sensor / 中文：返回全部合理读数而不只是最大值，
    /// page can show the same per-key values the control path saw this tick. / 中文：让传感器页展示控制路径本周期看到的同一批逐键数值。
    private func liveReadings(_ keys: [String]) -> [String: Double] {
        var readings: [String: Double] = [:]
        for key in keys {
            guard let temp = readSMCTemperature(key: key),
                  temp > temperatureFloor,
                  temp < temperatureCeiling,
                  !Self.isPlaceholderReading(temp) else { continue }
            readings[key] = temp
        }
        return readings
    }

    /// Sensors parked at exactly 40.00 °C are inactive placeholders, not real / 中文：恰好停在 40.00 °C 的传感器是未激活的占位值，
    /// measurements. Compared with a tight epsilon so a genuine 40 °C reading / 中文：不是真实测量。用很小的 epsilon 比较，
    /// (which fluctuates in the fractional digits) still counts. / 中文：真实的 40 °C 读数（小数位会抖动）仍会被采纳。
    static func isPlaceholderReading(_ temp: Double) -> Bool {
        abs(temp - 40.0) < 0.001
    }

    /// Mean of the filtered CPU sensor readings available for display.
    static func cpuAverage(from readings: [String: Double]) -> Double? {
        guard !readings.isEmpty else { return nil }
        return readings.values.reduce(0, +) / Double(readings.count)
    }

    private func readCpuReadings() -> [String: Double] {
        // Prefer the cached hot-key set; re-derive only when it stops yielding. / 中文：优先使用缓存的热键集合，仅在其完全失效时重新推导。
        if !cachedCpuKeys.isEmpty {
            let readings = liveReadings(cachedCpuKeys)
            if !readings.isEmpty {
                cpuReadFailures = 0
                return readings
            }
            cpuReadFailures += 1
            // Transient failure — keep the same set for the next cycle. / 中文：瞬时失败——下个周期继续使用同一集合。
            if cpuReadFailures < 3 { return [:] }
            cachedCpuKeys = []
        }
        // Re-derive the candidate set and keep every key that reads hot, so a / 中文：重新推导候选集合并保留所有读到有效值的键，
        // core going idle later can't strand us on a cold sensor. / 中文：这样某个核心之后空闲下来也不会把我们困在冷传感器上。
        let candidates = cpuTempKeys + appleChipTempKeys + discoveredCpuKeys
        let live = candidates.filter { key in
            guard let temp = readSMCTemperature(key: key) else { return false }
            return temp > temperatureFloor && temp < temperatureCeiling && !Self.isPlaceholderReading(temp)
        }
        let readings = liveReadings(live)
        if !readings.isEmpty {
            cachedCpuKeys = live
            cpuReadFailures = 0
            return readings
        }
        cpuReadFailures += 1
        if cpuReadFailures >= maxConsecutiveFailures {
            DispatchQueue.main.async {
                self.lastError = "CPU temperature read failed \(self.cpuReadFailures) times"
            }
        }
        return [:]
    }

    private func readGpuReadings() -> [String: Double] {
        if !cachedGpuKeys.isEmpty {
            let readings = liveReadings(cachedGpuKeys)
            if !readings.isEmpty {
                gpuReadFailures = 0
                return readings
            }
            gpuReadFailures += 1
            if gpuReadFailures < 3 { return [:] }
            cachedGpuKeys = []
        }
        // Intel keys first, then any GPU keys found by SMC enumeration — / 中文：先 Intel 键，再加上 SMC 枚举发现的 GPU 键——
        // Apple Silicon GPU sensors use lowercase `Tg..` keys not listed here. / 中文：Apple Silicon 的 GPU 传感器用小写 `Tg..` 键，未列在上面。
        let candidates = gpuTempKeys + discoveredGpuKeys
        let live = candidates.filter { key in
            guard let temp = readSMCTemperature(key: key) else { return false }
            return temp > temperatureFloor && temp < temperatureCeiling && !Self.isPlaceholderReading(temp)
        }
        let readings = liveReadings(live)
        if !readings.isEmpty {
            cachedGpuKeys = live
            gpuReadFailures = 0
            return readings
        }
        gpuReadFailures += 1
        return [:]
    }

    // MARK: - Reading Validation / 中文：读数校验

    private func validateFanRPM(_ rpm: Int) -> Int {
        max(0, min(FanRPMBounds.absoluteWriteMaxRPM, rpm))
    }
    
    // MARK: - SMC Data Parsing / 中文：SMC 数据解析
    
    // Type codes / 中文：类型代码
    private let DATA_TYPE_FLT = fourCharCodeFrom("flt ")
    private let DATA_TYPE_SP78 = fourCharCodeFrom("sp78")
    private let DATA_TYPE_FPE2 = fourCharCodeFrom("fpe2")
    private let DATA_TYPE_UINT8 = fourCharCodeFrom("ui8 ")
    private let DATA_TYPE_UINT16 = fourCharCodeFrom("ui16")
    private let DATA_TYPE_UINT32 = fourCharCodeFrom("ui32")
    private let DATA_TYPE_SINT16 = fourCharCodeFrom("si16")
    
    private func parseSMCBytes(_ bytes: SMCBytes, dataType: UInt32, dataSize: UInt32) -> Double? {
        // Read straight from the tuple. The previous version allocated a / 中文：直接从元组读取。旧版本每次调用都分配一个
        // 32-element `[UInt8]` on every call but only ever used the first four / 中文：32 元素的 `[UInt8]`，却只用到前 4 个字节——
        // bytes — wasted churn on a path that runs for every SMC key each tick. / 中文：在每个 tick 都为每个 SMC 键跑的热路径上纯属浪费。
        switch dataType {
        case DATA_TYPE_FLT:
            if dataSize == 4 {
                // Little-endian on Apple Silicon / Intel: byte 0 is the LSB. / 中文：Apple Silicon / Intel 均小端：字节 0 是最低有效字节。
                let bits = UInt32(bytes.0) | (UInt32(bytes.1) << 8)
                         | (UInt32(bytes.2) << 16) | (UInt32(bytes.3) << 24)
                let value = Float32(bitPattern: bits)
                // Firmware can hand back a NaN / infinity bit pattern (wake
                // races, a dropped SMC link). Downstream `Int(...)` conversions
                // trap on those, so treat a non-finite payload as a failed read.
                guard value.isFinite else { return nil }
                return Double(value)
            }

        case DATA_TYPE_SP78:
            if dataSize == 2 {
                // Fixed Point 7.8 (Signed) / 中文：7.8 定点数（有符号）
                // First bit is sign, next 7 are integer part, last 8 are fractional / 中文：第一位是符号位，后 7 位是整数部分，最后 8 位是小数部分
                let val = (Int(bytes.0) << 8) | Int(bytes.1)
                return Double(Int16(bitPattern: UInt16(val))) / 256.0
            }

        case DATA_TYPE_FPE2:
            if dataSize == 2 {
                // Fixed Point 14.2 (Unsigned) / 中文：14.2 定点数（无符号）
                // First 14 bits are integer part, last 2 are fractional / 中文：前 14 位是整数部分，后 2 位是小数部分
                // Calculation: (Byte0 << 6) + (Byte1 >> 2) / 中文：计算方式：(Byte0 << 6) + (Byte1 >> 2)
                let val = (Int(bytes.0) << 6) + (Int(bytes.1) >> 2)
                return Double(val)
            }

        case DATA_TYPE_UINT8:
            if dataSize == 1 {
                return Double(bytes.0)
            }

        case DATA_TYPE_UINT16:
            if dataSize == 2 {
                let val = (Int(bytes.0) << 8) + Int(bytes.1)
                return Double(val)
            }

        case DATA_TYPE_UINT32:
            if dataSize == 4 {
                let val = (UInt32(bytes.0) << 24) | (UInt32(bytes.1) << 16) | (UInt32(bytes.2) << 8) | UInt32(bytes.3)
                return Double(val)
            }

        case DATA_TYPE_SINT16:
            if dataSize == 2 {
                let val = (UInt16(bytes.0) << 8) | UInt16(bytes.1)
                return Double(Int16(bitPattern: val))
            }

        default:
            // Check for potential fallback or unknown type / 中文：检查潜在回退或未知类型
            if dataSize == 2 {
                let val = (Int(bytes.0) << 8) + Int(bytes.1)
                return Double(val)
            }
        }

        return nil
    }
    
    // MARK: - SMC Read Operations / 中文：SMC 读取操作
    
    // Generic read that handles types automatically / 中文：自动处理类型的通用读取
    func readSMCValue(key: String) -> Double? {
        // One handle copy for the whole call: if the connection is reopened
        // mid-read the IOKit call fails on the stale handle and returns nil,
        // which the callers already treat as a failed read.
        let connection = currentSMCConnection()
        guard connection != 0 else { return nil }

        let keyCode = fourCharCodeFrom(key)

        // 1. Get Key Info / 中文：1. 获取键信息
        var keyInfo: SMCKeyData_keyInfo_t
        if let cached = cachedKeyInfo(keyCode) {
            keyInfo = cached
        } else {
            var input = SMCParamStruct()
            input.key = keyCode
            input.data8 = SMC_CMD_READ_KEYINFO
            
            var output = SMCParamStruct()
            let inputSize = MemoryLayout<SMCParamStruct>.size
            var outputSize = MemoryLayout<SMCParamStruct>.size
            
            let result = IOConnectCallStructMethod(
                connection,
                KERNEL_INDEX_SMC,
                &input,
                inputSize,
                &output,
                &outputSize
            )
            
            if result != kIOReturnSuccess || output.result != 0 {
                // print("SMC: Key info failed for \(key)") / 中文：调试输出示例。
                return nil
            }
            
            keyInfo = output.keyInfo
            // Validate keyInfo.dataSize / 中文：校验 keyInfo.dataSize
            if keyInfo.dataSize == 0 || keyInfo.dataSize > 32 {
                print("SMC: Invalid keyInfo.dataSize (\(keyInfo.dataSize)) for key \(key)")
                return nil
            }
            storeKeyInfo(keyInfo, for: keyCode)
        }
        
        // 2. Read Data / 中文：2. 读取数据
        var input = SMCParamStruct()
        input.key = keyCode
        input.keyInfo = keyInfo
        input.data8 = SMC_CMD_READ_BYTES
        
        var output = SMCParamStruct()
        let inputSize = MemoryLayout<SMCParamStruct>.size
        var outputSize = MemoryLayout<SMCParamStruct>.size
        
        let result = IOConnectCallStructMethod(
            connection,
            KERNEL_INDEX_SMC,
            &input,
            inputSize,
            &output,
            &outputSize
        )
        
        if result != kIOReturnSuccess || output.result != 0 {
            return nil
        }
        
        // Validate data size before parsing / 中文：解析前校验数据大小
        if keyInfo.dataSize == 0 || keyInfo.dataSize > 32 {
            print("SMC: Invalid read size \(keyInfo.dataSize) for key \(key)")
            return nil
        }
        
        // 3. Parse Data / 中文：3. 解析数据
        return parseSMCBytes(output.bytes, dataType: keyInfo.dataType, dataSize: keyInfo.dataSize)
    }

    private func readSMCTemperature(key: String) -> Double? {
        return readSMCValue(key: key)
    }
    
    private func readSMCFanSpeed(key: String) -> Int? {
        guard let val = readSMCValue(key: key) else { return nil }
        return Self.fanRPM(fromRawValue: val)
    }

    /// Convert a raw SMC reading to an RPM integer, or nil when it cannot be
    /// represented. `Int(Double)` traps on NaN / infinity and on magnitudes past
    /// `Int.max`, and firmware does hand back non-finite `flt ` payloads (wake
    /// races, a dropped SMC link). `parseSMCBytes` already filters those; this
    /// is the second line of defence so no SMC reading can crash the app.
    nonisolated static func fanRPM(fromRawValue value: Double) -> Int? {
        Int(exactly: value.rounded())
    }
    
    
    // MARK: - Alternative Methods (for Apple Silicon) / 中文：替代方案（用于 Apple Silicon）
    
    func readTemperatureUsingPowermetrics() async -> Double? {
        // powermetrics requires root privileges / 中文：powermetrics 需要 root 权限
        // This is a fallback for Apple Silicon Macs where SMC may not work directly / 中文：这是 Apple Silicon Mac 上 SMC 不能直接工作时的回退方案
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/powermetrics")
        process.arguments = ["--samplers", "smc", "-n", "1", "-i", "100"]
        
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        
        do {
            try process.run()
            process.waitUntilExit()
            
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            if let output = String(data: data, encoding: .utf8) {
                // Parse temperature from powermetrics output / 中文：从 powermetrics 输出解析温度
                // Format: "CPU die temperature: XX.XX C" / 中文：格式："CPU die temperature: XX.XX C"
                let pattern = #"CPU die temperature:\s*([\d.]+)"#
                if let regex = try? NSRegularExpression(pattern: pattern),
                   let match = regex.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
                   let range = Range(match.range(at: 1), in: output),
                   let temp = Double(output[range]) {
                    return temp
                }
            }
        } catch {
            print("Powermetrics error: \(error)")
        }
        
        return nil
    }
}
