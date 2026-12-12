//
//  File: FanController.swift / 文件：FanController.swift
//  Target: fanfan / 目标：fanfan
//
//  Created by haobin on 2026/5/15. / 创建者：haobin，日期：2026/5/15。
//  Description: SMC fan control with per-fan targets and hardware-derived RPM limits. / 描述：支持单风扇目标值和硬件 RPM 边界的 SMC 风扇控制。
//

import Foundation
import Combine
import IOKit

enum ControlMode: String, CaseIterable, Codable {
    case manual
    case automatic
    case system
}

/// Keep the decision latched while the first SET waits for firmware (~8 s).
struct SmartAssist {
    private var engaged = false
    private var since: TimeInterval?

    mutating func shouldControl(now: TimeInterval, temperature: Double, protection: Bool,
                                targets: [Int], speeds: [Int], pressure: ProcessInfo.ThermalState = .nominal) -> Bool {
        if pressure == .serious || pressure == .critical {
            self = SmartAssist()
            return false
        }
        if engaged {
            let cooled = !protection && (temperature <= 62 || targets.allSatisfy { $0 == 0 })
            if sustained(cooled, now: now, seconds: 60) { self = SmartAssist() }
        } else {
            // Require headroom on every fan before replacing the system targets.
            let addsCooling = !targets.isEmpty && targets.count == speeds.count &&
                zip(targets, speeds).allSatisfy { $0 >= $1 + 300 }
            if (protection && addsCooling) || sustained(temperature >= 70 && addsCooling, now: now, seconds: 6) {
                engaged = true
                since = nil
            }
        }
        return engaged
    }

    private mutating func sustained(_ condition: Bool, now: TimeInterval, seconds: TimeInterval) -> Bool {
        guard condition else { since = nil; return false }
        guard let since else { self.since = now; return false }
        return now - since >= seconds
    }
}

enum FanControlPhase: String {
    case system, takingOver, active, releasing
}

class FanController: ObservableObject {
    @Published private(set) var phase: FanControlPhase = .system
    private var assist = SmartAssist()
    static let assistKey = "smartAssistEnabled"
    @Published private(set) var assistEnabled = UserDefaults.standard.bool(forKey: FanController.assistKey)

    func setSmartAssist(_ enabled: Bool) {
        guard enabled != assistEnabled else { return }
        UserDefaults.standard.set(enabled, forKey: Self.assistKey)
        assistEnabled = enabled
        assist = SmartAssist()
        if mode == .automatic, autoControlTimer != nil { updateAutoControl() }
    }

    @Published var mode: ControlMode = .automatic
    /// Unified manual target (single slider / legacy settings). / 中文：Unified 手动 目标 (single 滑杆 / legacy 设置).
    @Published var manualSpeed: Int = 2000
    /// When `perFanManualControl` is true, each index maps to `F%dTg` for fan `d`. / 中文：When `per风扇手动控制` is true, each index maps to `F%dTg` for 风扇 `d`.
    @Published var manualSpeeds: [Int] = []
    @Published var perFanManualControl: Bool = false

    /// Live mirrors of the active curve for the popover sliders. The curve is the source of truth; these two / 中文：当前曲线的实时镜像，供弹窗滑杆使用。曲线是唯一来源，这两项由它推导，
    /// are derived by `syncLiveParameters()` and never written on their own. / 中文：由 `syncLiveParameters()` 推导，从不单独写入。
    @Published private(set) var autoThreshold: Double = 55.0
    @Published private(set) var autoMaxSpeed: Int = 3600

    // MARK: - Strategies / 中文：策略
    // A strategy is a named fan curve (temperature → speed). Dragging a popover slider reshapes the
    // *active* curve in place, so the selection is remembered and "Reset" restores a built-in's shipped curve.
    // 中文：策略是具名的风扇曲线（温度 → 转速）。拖动弹窗滑杆会就地修改*当前生效*的曲线，因此选择会被记住；“重设”恢复内置策略的出厂曲线。
    @Published private(set) var strategies: [FanStrategy] = FanStrategy.builtIns
    @Published private(set) var activeStrategyID: String = FanStrategy.balancedID
    /// Bumped when the stored layout changes, so older settings can be migrated. / 中文：存储布局变化时递增，以便迁移旧设置。
    /// 1 = original, 2 = shifted tiers, 3 = preset list, 4 = curves. / 中文：1 = 初版，2 = 档位上移，3 = 预设列表，4 = 曲线。
    private static let strategyLayoutVersion = 4
    /// Legacy `.custom` migration: its ceiling was stored in RPM. It waits here until the fan limits are known, / 中文：旧版 `.custom` 迁移：其上限以转速存储，需等风扇转速边界可知后才能换算为占比，
    /// because a fraction needs that span. / 中文：因此暂存于此。
    private var pendingLegacyCustom: (id: String, targetTemp: Double, aggressiveness: Double, maxRPM: Int)?

    // MARK: - Schedule / 中文：定时
    @Published private(set) var scheduleEntries: [ScheduleEntry] = []
    /// Trigger time of the last schedule entry applied, so each trigger fires once
    /// and a missed trigger (sleep, quit) is applied on the next check. / 中文：上一次已应用的定时触发时刻；
    /// 每个触发点只执行一次，错过的触发点（睡眠、退出期间）会在下次检查时补上。
    private var lastAppliedScheduleStamp: Double?
    private var scheduleTimer: Timer?

    @Published var isControlEnabled = false
    @Published var lastWriteSuccess = false
    /// Whether the most recent apply attempt failed, for the UI warning banner. / 中文：最近一次应用尝试是否失败，供 UI 警告横幅使用。
    /// Tracked explicitly instead of matching `statusMessage` against an English / 中文：显式跟踪而不是用英文前缀匹配 `statusMessage`，
    /// prefix, which silently stops working the moment a message is reworded. / 中文：后者在任何一条消息被改写时都会悄悄失效。
    @Published var applyDidFail = false
    @Published var statusMessage: String = ""
    /// The raised ceiling while thermal protection is lifting it, else nil. Makes
    /// the one sanctioned way past the user's ceiling explainable instead of
    /// looking like the app ignoring its own setting.
    /// 中文：高温保护抬升上限期间的实际上限，否则为 nil。让唯一一处合法越过用户
    /// 上限的行为可解释，而不是看起来像 App 无视自己的设置。
    @Published var thermalProtectionCeiling: Int?
    /// Share of the hardware maximum thermal protection may lift the ceiling
    /// to, the critical temperature included. Never lowers the user ceiling.
    /// 中文：高温保护（含临界温度）最多可把上限抬到硬件上限的多少比例；
    /// 不会低于用户上限。
    @Published private(set) var protectionMaxFraction: Double = FanController.defaultProtectionMaxFraction
    nonisolated static let defaultProtectionMaxFraction: Double = 0.8
    nonisolated static let protectionMaxFractionRange: ClosedRange<Double> = 0.5...1.0
    /// Largest target RPM last applied (used for auto-mode hysteresis). / 中文：Largest 目标 RPM last applied (used for auto-模式 滞回).
    /// `unappliedSpeed` until the first write; 0 itself is a real target (fan stopped). / 中文：首次写入前为 `unappliedSpeed`；0 本身是合法目标（停转）。
    @Published var lastAppliedSpeed: Int = FanController.unappliedSpeed
    nonisolated static let unappliedSpeed = -1

    private weak var systemMonitor: SystemMonitor?
    private var autoControlTimer: Timer?
    private var controlLeaseTimer: Timer?
    private var leasePingInFlight = false
    private var cancellables = Set<AnyCancellable>()

    // MARK: - Smart Scheduling State / 中文：Smart Scheduling State 分区

    /// Temperature history for trend prediction (last N samples) / 中文：温度 历史记录 for trend prediction (last N 采样s)
    private var tempHistory: [Double] = []
    private let tempHistoryMaxCount: Int = 10
    private var lastTempSampleTime: Date = Date()

    /// Exponential moving average of temperature feeding the control loop. / 中文：喂给控制环的温度指数滑动平均。
    /// SMC temps jitter several °C between 2 s samples; filtering the input is / 中文：SMC 温度在 2 秒采样间会抖动好几摄氏度；先滤波，
    /// the single biggest lever against noise-driven fan hunting. nil = re-seed. / 中文：是抑制噪声驱动风扇抖动最有效的手段。nil 表示重新播种。
    private var smoothedTemp: Double?
    /// EMA weight per new sample → τ ≈ 2 s / α ≈ 6 s smoothing window. / 中文：每个新采样的 EMA 权重 → 平滑窗口时间常数约 6 秒。
    private let tempSmoothingFactor: Double = 0.3

    /// Hysteresis and noise optimization. The audible "pumping" (loud→soft→loud) / 中文：滞回与噪声优化。可听到的“忽大忽小”
    /// comes from the fan chasing every transient down then back up, so the / 中文：来自风扇追逐每一次瞬时回落又升高，因此
    /// dead-band is asymmetric: easy to spin up, reluctant to spin back down. / 中文：死区是非对称的：升速容易，降速迟缓。
    private let spinUpHysteresisRPM: Int = 200
    private let spinDownHysteresisRPM: Int = 450
    /// A spin-up this large bypasses the hold window (rapid-heating safety); / 中文：超过此幅度的升速可越过保持窗口（快速升温的安全兜底）；
    /// spin-downs never break the hold — that is what stops the pumping. / 中文：降速永远不会打断保持——这正是消除忽大忽小的关键。
    private let spinUpSafetyOverrideRPM: Int = 500
    private var lastSpeedChangeTime: Date = Date()
    private let minimumHoldSeconds: TimeInterval = 8.0
    /// Asymmetric slew: ramp up briskly, glide down slowly so the ear never / 中文：非对称变化率：升速干脆，降速缓慢滑落，
    /// catches an abrupt drop in fan noise. / 中文：让耳朵察觉不到风扇噪声的突然回落。
    private let rampUpStep: Int = 800
    private let rampDownStep: Int = 250
    /// True while a spin-down is stepping toward its target. The dead-band gates
    /// the *start* of a spin-down; once under way the ramp must be allowed to
    /// finish. Re-testing the dead-band on every step stalled the fan for good
    /// whenever the remaining gap fell between `rampDownStep` (250) and
    /// `spinDownHysteresisRPM` (450) — too small to clear the band, so no
    /// further step ever ran and the fan sat up to 449 RPM above target.
    private var spinDownInProgress = false
    /// When the auto target first sat at the floor (0 = fan stopped). Stopping bypasses the
    /// spin-down dead-band — the fan never runs below ~1000 rpm, so any small target would
    /// otherwise strand it there — but only after the target has held at the floor this long,
    /// so the fan does not stop and restart while the temperature hovers at the start point.
    /// 中文：自动目标开始停在下限（0 = 停转）的时间。停转可绕过降速死区——风扇实际最低约
    /// 1000 rpm，否则小目标会让它一直卡在那里——但目标须在下限持续这么久，以免温度在起转点
    /// 附近徘徊时风扇反复启停。
    private var floorTargetSince: Date?
    private static let stopDelaySeconds: TimeInterval = 30
    private var autoReleasePending = false
    private var autoReleaseRequired = false
    private var autoReleaseRetryCount = 0
    private var nextAutoReleaseRetryAt: Date?
    private var reapplyGeneration = 0
    private var commandGeneration = 0
    private var systemRestoreRetryCount = 0
    private static let maxWakeReapplyAttempts = 5

    /// Thermal-protection band. Below `protectionOnsetTemperature` the user's
    /// ceiling is absolute. Across the band it is raised smoothly toward the
    /// hardware maximum, so protection buys exactly the RPM the temperature
    /// calls for instead of jumping straight to full speed. At
    /// `criticalTemperature` — close to where the SoC throttles — the ceiling is
    /// the protection maximum (`protectionMaxFraction` of the hardware maximum)
    /// and the ramp is bypassed, because at that point noise has stopped being
    /// the thing worth optimising.
    /// 中文：高温保护带。低于 `protectionOnsetTemperature` 时用户上限绝对生效；
    /// 在保护带内上限平滑抬升至保护上限，按温度取所需转速，而非一步拉满。
    /// 到 `criticalTemperature`（接近降频点）直接用保护上限（硬件上限 ×
    /// `protectionMaxFraction`）并跳过缓升。
    private static let protectionOnsetTemperature: Double = 85
    private static let criticalTemperature: Double = 95

    // MARK: - Control State / 中文：控制状态

    /// Clears the state that belongs to one control run: the temperature EMA is re-seeded and an in-progress / 中文：清除属于一次控制过程的状态：温度 EMA 重新播种，进行中的降速标记清零。
    /// spin-down is forgotten. / 中文：未完成的降速标记随之失效。
    private func resetControlState() {
        smoothedTemp = nil  // re-seed the EMA on the next sample / 中文：下次采样时重新播种 EMA
        spinDownInProgress = false
        floorTargetSince = nil
    }

    init(systemMonitor: SystemMonitor) {
        self.systemMonitor = systemMonitor
        smcQueue.setSpecific(key: smcQueueKey, value: ())
        loadSettings()

        // Checks the schedule every 30 s; the check is cheap and state-based. / 中文：每 30 秒检查一次定时计划；检查开销很小且基于状态。
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            self?.evaluateSchedule()
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        scheduleTimer = timer

        systemMonitor.$fanMaxSpeeds
            .combineLatest(systemMonitor.$fanMinSpeeds, systemMonitor.$numberOfFans)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _, fanCount in
                guard let self = self, fanCount > 0 else { return }
                self.onHardwareLimitsUpdated()
            }
            .store(in: &cancellables)

        systemMonitor.$numberOfFans
            .receive(on: DispatchQueue.main)
            .filter { $0 > 0 }
            .first()
            .sink { [weak self] _ in
                print("FanController: Fans detected, applying initial settings")
                self?.applyInitialSettings()
                self?.evaluateSchedule()
            }
            .store(in: &cancellables)
    }

    deinit {
        stopAutoControl()
        scheduleTimer?.invalidate()
        controlLeaseTimer?.invalidate()
        restoreAutomaticControlSync()
    }

    // MARK: - Hardware-derived clamps / 中文：Hardware-derived clamps 分区

    private var unifiedMinClamp: Int {
        systemMonitor?.fanMinSpeeds.max() ?? FanRPMBounds.floorRPM
    }

    private var unifiedMaxClamp: Int {
        let hardwareMaximum = systemMonitor?.fanMaxSpeeds.min()
            ?? FanRPMBounds.fallbackMaxWhenSMCUnreadable
        return max(unifiedMinClamp, hardwareMaximum)
    }

    private func minRPM(for index: Int) -> Int {
        guard let monitor = systemMonitor,
              index >= 0,
              index < monitor.fanMinSpeeds.count else {
            return FanRPMBounds.floorRPM
        }
        return monitor.fanMinSpeeds[index]
    }

    private func maxRPM(for index: Int) -> Int {
        guard let monitor = systemMonitor,
              index >= 0,
              index < monitor.fanMaxSpeeds.count else {
            return FanRPMBounds.fallbackMaxWhenSMCUnreadable
        }
        return monitor.fanMaxSpeeds[index]
    }

    private func clampToFan(_ speed: Int, index: Int) -> Int {
        max(minRPM(for: index), min(maxRPM(for: index), speed))
    }

    private func clampUnified(_ speed: Int) -> Int {
        max(unifiedMinClamp, min(unifiedMaxClamp, speed))
    }

    private func onHardwareLimitsUpdated() {
        guard let monitor = systemMonitor, monitor.numberOfFans > 0 else { return }
        ensureManualSpeedsSize()
        manualSpeed = clampUnified(manualSpeed)
        resolvePendingLegacyMaxSpeed()
        syncLiveParameters()
        if !manualSpeeds.isEmpty {
            manualSpeeds = manualSpeeds.enumerated().map { clampToFan($0.element, index: $0.offset) }
        }
        saveSettings()

        if mode == .manual {
            applyManualTargets()
        } else if mode == .automatic && isControlEnabled {
            lastAppliedSpeed = Self.unappliedSpeed
            updateAutoControl()
        }
    }

    private func ensureManualSpeedsSize() {
        guard let monitor = systemMonitor, monitor.numberOfFans > 0 else { return }
        let n = monitor.numberOfFans
        if manualSpeeds.count < n {
            var copy = manualSpeeds
            let template = copy.last ?? manualSpeed
            while copy.count < n {
                let idx = copy.count
                copy.append(clampToFan(template, index: idx))
            }
            manualSpeeds = copy
        } else if manualSpeeds.count > n {
            manualSpeeds = Array(manualSpeeds.prefix(n))
        }
    }

    private func syncManualSpeedsFromUnified() {
        guard let monitor = systemMonitor, monitor.numberOfFans > 0 else { return }
        manualSpeeds = (0..<monitor.numberOfFans).map { clampToFan(manualSpeed, index: $0) }
    }

    // MARK: - Lifecycle / 中文：生命周期

    private func applyInitialSettings() {
        print("FanController: Applying initial settings - mode: \(mode)")
        switch mode {
        case .manual:
            enableManualMode()
            ensureManualSpeedsSize()
            if !perFanManualControl {
                syncManualSpeedsFromUnified()
            }
            applyManualTargets()
        case .automatic:
            startAutoControl()
        case .system:
            stopAutoControl()
            restoreAutomaticControl()
        }
    }

    func reapplySettings() {
        reapplyGeneration &+= 1
        reapplySettings(attempt: 0, generation: reapplyGeneration)
    }

    private func reapplySettings(attempt: Int, generation: Int) {
        guard generation == reapplyGeneration else { return }
        print("FanController: Reapplying settings after wake - mode: \(mode)")
        guard let monitor = systemMonitor, monitor.numberOfFans > 0 else {
            guard attempt < Self.maxWakeReapplyAttempts else {
                // Zero fans is a valid steady state on fanless Macs. Stop after a
                // bounded startup/wake grace period instead of creating a forever
                // retry chain for every wake notification.
                print("FanController: No fans detected after wake grace period; skipping reapply")
                return
            }
            print("FanController: No fans detected yet, retrying in 2 seconds...")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.reapplySettings(attempt: attempt + 1, generation: generation)
            }
            return
        }

        switch mode {
        case .manual:
            enableManualMode()
            ensureManualSpeedsSize()
            if !perFanManualControl {
                syncManualSpeedsFromUnified()
            }
            applyManualTargets()
            print("FanController: Manual mode reapplied")
        case .automatic:
            startAutoControl()
            print("FanController: Auto mode reapplied")
        case .system:
            stopAutoControl()
            restoreAutomaticControl()
            print("FanController: System mode reapplied")
        }
    }

    /// Toggle independent sliders for each fan (manual mode only). / 中文：Toggle independent 滑杆s for each 风扇 (手动 模式 only).
    func setPerFanManualControl(_ enabled: Bool) {
        perFanManualControl = enabled
        if enabled {
            syncManualSpeedsFromUnified()
        } else {
            if !manualSpeeds.isEmpty {
                let avg = Int(round(Double(manualSpeeds.reduce(0, +)) / Double(manualSpeeds.count)))
                manualSpeed = clampUnified(avg)
            }
            syncManualSpeedsFromUnified()
        }
        saveSettings()
        if mode == .manual {
            applyManualTargets()
        }
    }

    func setManualSpeed(_ speed: Int) {
        guard mode == .manual else { return }
        manualSpeed = clampUnified(speed)
        if !perFanManualControl {
            syncManualSpeedsFromUnified()
        }
        applyManualTargets()
        saveSettings()
    }

    func setManualSpeed(fanIndex: Int, speed: Int) {
        guard mode == .manual, perFanManualControl else { return }
        ensureManualSpeedsSize()
        guard fanIndex >= 0, fanIndex < manualSpeeds.count else { return }
        var next = manualSpeeds
        next[fanIndex] = clampToFan(speed, index: fanIndex)
        manualSpeeds = next
        saveSettings()
        applyManualTargets()
    }

    func setMode(_ newMode: ControlMode) {
        commandGeneration &+= 1
        systemRestoreRetryCount = 0
        pendingFanTargets = nil
        resetAutoReleaseState()
        // Bumping the generation retires every in-flight result, so the status / 中文：递增 generation 会作废所有在途结果，
        // it produced is stale too. Clear it here rather than waiting for the / 中文：它留下的状态同样过期。在这里立即清除，
        // new command to land: switching *into* automatic writes no status until / 中文：而不是等新命令返回——切到自动模式在守护进程
        // the daemon round-trip completes, which on Apple Silicon can be the / 中文：往返完成前不会写入任何状态，而在 Apple Silicon 上
        // ~8 s Ftst unlock, leaving a previous "Failed …" banner on screen for / 中文：这可能是约 8 秒的 Ftst 解锁，导致上一次的
        // that whole window. / 中文：「Failed …」横幅在整个窗口期内滞留。
        statusMessage = ""
        lastWriteSuccess = false
        applyDidFail = false
        mode = newMode

        if newMode == .automatic {
            restoreAutomaticControl()
            startAutoControl()
        } else if newMode == .manual {
            stopAutoControl()
            enableManualMode()
            ensureManualSpeedsSize()
            if !perFanManualControl {
                syncManualSpeedsFromUnified()
            }
            applyManualTargets()
        } else {
            stopAutoControl()
            restoreAutomaticControl()
        }

        saveSettings()
    }

    private func enableManualMode() {
        guard systemMonitor != nil else {
            statusMessage = "No system monitor available"
            return
        }
        // `SET` is the operation that actually takes manual control. Do not mark
        // it enabled until the daemon acknowledges a target write.
        statusMessage = "Enabling manual control"
        print("Fan Control: Enabling manual control")
    }

    // MARK: - Daemon write dispatch / 中文：守护进程写入调度
    // Blocking socket I/O to the daemon runs on this serial queue, off the main / 中文：与守护进程的阻塞 socket I/O 在此串行队列后台执行，
    // thread, because the first manual write triggers an ~8 s Ftst unlock on / 中文：因为 Apple Silicon 上首次手动写入会触发约 8 秒的
    // Apple Silicon (see fanfan-smcd.c). / 中文：Ftst 解锁（见 fanfan-smcd.c）。
    private let smcQueue = DispatchQueue(label: "com.ikuyu.fanfan.smc-write")
    private let smcQueueKey = DispatchSpecificKey<Void>()
    // Coalesce SET writes so the 2 s auto timer can't pile up a backlog while a / 中文：合并 SET 写入，使 2 秒自动定时器在解锁期间
    // write (possibly the unlock) is in flight: keep only the most recent target / 中文：不会堆积——只保留最新目标，
    // and apply it once free. Both touched on the main thread only. / 中文：空闲后再应用。两者仅在主线程读写。
    private var smcWriteInFlight = false
    private var pendingFanTargets: [Int]? = nil

    func restoreAutomaticControl(completion: ((Bool) -> Void)? = nil) {
        // AUTO is a write barrier: no target computed before this request may be
        // dispatched after it and silently re-enter manual mode.
        pendingFanTargets = nil
        assist = SmartAssist()
        if completion == nil { resetAutoReleaseState() }
        reapplyGeneration &+= 1
        commandGeneration &+= 1
        let generation = commandGeneration
        stopControlLease()
        guard let monitor = systemMonitor else {
            completion?(false)
            return
        }
        let fanCount = monitor.numberOfFans
        guard fanCount > 0 else {
            completion?(true)
            return
        }

        phase = .releasing
        smcQueue.async { [weak self] in
            guard let self = self else { return }
            var allSuccess = true
            for i in 0..<fanCount {
                if !Self.runSmcHelper(args: ["auto", "\(i)"]) {
                    allSuccess = false
                }
            }
            DispatchQueue.main.async {
                guard generation == self.commandGeneration else { return }
                if allSuccess {
                    if self.phase == .releasing { self.phase = .system }
                    self.systemRestoreRetryCount = 0
                    self.isControlEnabled = false
                    self.applyDidFail = false
                    self.statusMessage = "Automatic mode restored"
                    print("Fan Control: Automatic mode restored")
                } else {
                    self.isControlEnabled = false
                    self.applyDidFail = true
                    self.statusMessage = "Failed to restore auto mode"
                    print("Fan Control: Failed to restore auto mode")
                    self.scheduleSystemRestoreRetry(generation: generation)
                }
                completion?(allSuccess)
            }
        }
    }

    /// The daemon can finish restoring fans after a failed/timed-out AUTO.
    /// Reconfirm through AUTO so its verified success clears the stale banner;
    /// an idle PING alone does not establish who currently owns the hardware.
    /// 中文：辅助进程可能在 AUTO 失败或超时后才恢复成功；重新发送 AUTO 确认，
    /// 收到成功后再清除错误。切换模式或新的恢复请求会使旧重试失效。
    private func scheduleSystemRestoreRetry(generation: Int) {
        guard mode == .system else { return }
        systemRestoreRetryCount = min(systemRestoreRetryCount + 1, 5)
        let delay = min(30.0, pow(2.0, Double(systemRestoreRetryCount)))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self,
                  self.commandGeneration == generation,
                  self.mode == .system,
                  self.applyDidFail else { return }
            self.restoreAutomaticControl()
        }
    }

    /// Synchronous restore for teardown paths (app termination, deinit) that / 中文：用于退出清理路径（app 终止、deinit）的同步恢复——
    /// can't wait on the async queue. Each AUTO is a few ms (mode 0 + Ftst 0, no / 中文：这些路径等不了异步队列。每个 AUTO 仅几毫秒
    /// unlock), so sending them inline is fine and leaves the fans with the / 中文：（写 mode 0 + Ftst 0，无需解锁），内联发送即可，
    /// firmware instead of stuck at the last manual target after quit. / 中文：使退出后风扇交还固件，而非卡在最后的手动转速。
    func restoreAutomaticControlSync() {
        systemRestoreRetryCount = 0
        pendingFanTargets = nil
        resetAutoReleaseState()
        reapplyGeneration &+= 1
        commandGeneration &+= 1
        guard let monitor = systemMonitor else { return }
        let fanCount = monitor.numberOfFans
        guard fanCount > 0 else { return }

        let restore = {
            for i in 0..<fanCount {
                _ = Self.runSmcHelper(args: ["auto", "\(i)"])
            }
        }
        if DispatchQueue.getSpecific(key: smcQueueKey) != nil {
            restore()
        } else {
            // Serialize behind any in-flight SET so AUTO is the final daemon
            // command before teardown.
            smcQueue.sync(execute: restore)
        }
    }

    private func applyManualTargets() {
        guard let monitor = systemMonitor else {
            statusMessage = "No system monitor"
            lastWriteSuccess = false
            applyDidFail = true
            return
        }
        guard monitor.numberOfFans > 0 else {
            statusMessage = "No fans detected"
            lastWriteSuccess = false
            applyDidFail = true
            return
        }

        ensureManualSpeedsSize()
        var targets: [Int] = []
        for i in 0..<monitor.numberOfFans {
            let raw: Int
            if perFanManualControl, i < manualSpeeds.count {
                raw = manualSpeeds[i]
            } else {
                raw = manualSpeed
            }
            targets.append(clampToFan(raw, index: i))
        }
        applyFanTargets(targets)
    }

    private func applyFanTargets(_ targets: [Int]) {
        guard let monitor = systemMonitor else {
            statusMessage = "No system monitor"
            lastWriteSuccess = false
            applyDidFail = true
            return
        }
        guard monitor.numberOfFans > 0, targets.count == monitor.numberOfFans else {
            statusMessage = "Fan target mismatch"
            lastWriteSuccess = false
            applyDidFail = true
            return
        }

        // A write (possibly the ~8 s unlock) is already running — remember only / 中文：已有写入在途（可能是约 8 秒解锁）——只记住
        // the latest target and apply it when that one finishes. / 中文：最新目标，待其完成后再应用。
        if phase != .active && phase != .takingOver { phase = .takingOver }
        if smcWriteInFlight {
            pendingFanTargets = targets
            return
        }
        smcWriteInFlight = true
        dispatchFanTargets(targets, generation: commandGeneration)
    }

    /// Run a SET batch on the background queue, then apply any target deferred / 中文：在后台队列执行一批 SET，随后应用本次期间
    /// while it was in flight. Must be entered with `smcWriteInFlight == true`. / 中文：被推迟的目标。进入时须满足 `smcWriteInFlight == true`。
    private func dispatchFanTargets(_ targets: [Int], generation: Int) {
        smcQueue.async { [weak self] in
            guard let self = self else { return }
            var allSuccess = true
            for (i, t) in targets.enumerated() {
                let safe = max(FanRPMBounds.floorRPM, min(FanRPMBounds.absoluteWriteMaxRPM, t))
                if !Self.runSmcHelper(args: ["set", "\(i)", "\(safe)"]) {
                    allSuccess = false
                }
            }
            DispatchQueue.main.async {
                if generation == self.commandGeneration {
                    if allSuccess {
                        let parts = targets.enumerated().map { "F\($0.offset): \($0.element)" }.joined(separator: ", ")
                        if self.phase != .active { self.phase = .active }
                        self.isControlEnabled = true
                        self.lastAppliedSpeed = targets.max() ?? self.lastAppliedSpeed
                        self.lastSpeedChangeTime = Date()
                        self.startControlLeaseIfNeeded()
                        if self.mode == .automatic {
                            if let lifted = self.thermalProtectionCeiling {
                                self.statusMessage = "Auto — thermal protection, ceiling raised to \(lifted) — \(parts) \(self.tempTrendDescription())"
                            } else {
                                self.statusMessage = "Auto — \(parts) \(self.tempTrendDescription())"
                            }
                        } else {
                            self.statusMessage = "Fan targets RPM — \(parts)"
                        }
                        self.lastWriteSuccess = true
                        self.applyDidFail = false
                        print("Fan Control: \(parts)")
                    } else {
                        self.statusMessage = "Failed to set fan speed"
                        self.lastWriteSuccess = false
                        self.applyDidFail = true
                    }
                }
                if let next = self.pendingFanTargets {
                    self.pendingFanTargets = nil
                    self.dispatchFanTargets(next, generation: self.commandGeneration)
                } else {
                    self.smcWriteInFlight = false
                }
            }
        }
    }

    nonisolated private static func runSmcHelper(args: [String]) -> Bool {
        guard let command = args.first else { return false }

        switch command {
        case "set":
            guard args.count == 3,
                  let fanIndex = Int(args[1]),
                  let rpm = Int(args[2]) else {
                return false
            }
            return SMCDaemonClient.setFanSpeed(fanIndex: fanIndex, rpm: rpm)
        case "auto":
            guard args.count == 2,
                  let fanIndex = Int(args[1]) else {
                return false
            }
            return SMCDaemonClient.setFanAuto(fanIndex: fanIndex)
        default:
            return false
        }
    }

    private func startControlLeaseIfNeeded() {
        guard controlLeaseTimer == nil else { return }
        let timer = Timer(timeInterval: 3.0, repeats: true) { [weak self] _ in
            guard let self, self.isControlEnabled, !self.leasePingInFlight else { return }
            self.leasePingInFlight = true
            let generation = self.commandGeneration
            self.smcQueue.async { [weak self] in
                let success = SMCDaemonClient.renewControlLease()
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.leasePingInFlight = false
                    guard generation == self.commandGeneration else { return }
                    if !success {
                        self.isControlEnabled = false
                        self.stopControlLease()
                        self.assist = SmartAssist()
                        self.lastAppliedSpeed = Self.unappliedSpeed
                        self.lastWriteSuccess = false
                        self.applyDidFail = true
                        self.statusMessage = "Failed to renew fan-control lease"
                        if self.mode == .automatic {
                            self.updateAutoControl()
                        } else if self.mode == .manual {
                            self.applyManualTargets()
                        }
                    }
                }
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        controlLeaseTimer = timer
    }

    private func stopControlLease() {
        controlLeaseTimer?.invalidate()
        controlLeaseTimer = nil
        leasePingInFlight = false
    }

    private func resetAutoReleaseState() {
        autoReleasePending = false
        autoReleaseRequired = false
        autoReleaseRetryCount = 0
        nextAutoReleaseRetryAt = nil
    }

    func startAutoControl() {
        stopAutoControl()
        guard mode == .automatic else { return }

        // This method is main-actor isolated. Create the replacement timer in the
        // same turn as invalidation so stop/mode changes cannot miss a queued
        // timer that has not been assigned yet.
        // 中文：该方法受主 actor 隔离；同步完成旧 Timer 失效与新 Timer 创建，
        // 避免 stop/切模式漏掉尚未赋值的异步“僵尸”Timer。
        if let currentMax = systemMonitor?.fanSpeeds.max(), currentMax > 0 {
            lastAppliedSpeed = currentMax
        }
        resetControlState()
        updateAutoControl()
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.updateAutoControl()
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        autoControlTimer = timer
    }

    func stopAutoControl() {
        autoControlTimer?.invalidate()
        autoControlTimer = nil
        assist = SmartAssist()
        thermalProtectionCeiling = nil
    }

    // Block new SETs until AUTO succeeds, even if demand returns during a retry.
    private func releaseAutoControl() {
        assist = SmartAssist()
        thermalProtectionCeiling = nil
        if isControlEnabled || smcWriteInFlight { autoReleaseRequired = true }
        guard autoReleaseRequired,
              !autoReleasePending else { return }
        if let nextAutoReleaseRetryAt,
           Date() < nextAutoReleaseRetryAt {
            return
        }
        autoReleasePending = true
        restoreAutomaticControl { [weak self] success in
            guard let self else { return }
            self.autoReleasePending = false
            if success {
                self.autoReleaseRequired = false
                self.autoReleaseRetryCount = 0
                self.nextAutoReleaseRetryAt = nil
            } else {
                self.autoReleaseRequired = true
                self.autoReleaseRetryCount += 1
                let delay = min(30.0, pow(2.0, Double(self.autoReleaseRetryCount)))
                self.nextAutoReleaseRetryAt = Date().addingTimeInterval(delay)
            }
        }
    }

    private func updateAutoControl() {
        guard mode == .automatic, let monitor = systemMonitor else { return }

        guard !autoReleaseRequired, monitor.temperatureIsFresh() else {
            releaseAutoControl()
            return
        }

        let rawTemp = max(
            monitor.controlCpuTemperature ?? 0,
            monitor.controlGpuTemperature ?? 0
        )

        guard rawTemp > 0, monitor.numberOfFans > 0 else { return }

        // Smooth the raw SMC reading before anything downstream sees it, so / 中文：先对原始 SMC 读数滤波再交给下游，
        // sensor jitter can no longer drive the curve lookup, the trend label, or the / 中文：传感器抖动便无法再驱动曲线查询、趋势标签
        // load-aware boost. / 中文：或负载感知加速。
        let currentTemp = smoothTemperature(rawTemp)

        // Update temperature history (used by the status-message trend label) / 中文：Update 温度 历史记录 (used by the 状态-message trend label)
        updateTempHistory(currentTemp)

        // Raw, unsmoothed telemetry is a separate safety channel. Across the
        // protection band it lifts the ceiling smoothly; only a critical
        // temperature also bypasses the hold window, hysteresis and ramp-up.
        // 中文：未经平滑的原始温度是独立安全通道；保护带内平滑抬升上限，
        // 只有到临界温度才同时绕过保持窗口、滞回和缓升。
        let safetyTemperature = max(monitor.rawMaxTemperature ?? 0, rawTemp)
        let isCritical = safetyTemperature >= Self.criticalTemperature
        let autoFloor = unifiedMinClamp

        // 1. Curve lookup at the smoothed temperature. Thermal protection reads the raw sensor, so the / 中文：1. 以平滑后的温度查询曲线。高温保护读取原始传感器，
        // ceiling lift and the minimum speed are not delayed by the filter. / 中文：上限抬升与最低转速不会被滤波拖慢。
        let curve = ResponseCurve.target(
            curveTemp: currentTemp,
            safetyTemp: safetyTemperature,
            curve: activeStrategy.curve,
            floor: autoFloor,
            hardwareMax: unifiedMaxClamp,
            protectionFraction: protectionMaxFraction
        )
        let autoCeiling = curve.ceiling
        thermalProtectionCeiling = autoCeiling > curve.userCeiling ? autoCeiling : nil
        let baseSpeed = curve.rpm

        // 2. Load-aware feedforward: pre-empts heat from sustained power draw / 中文：2. 负载感知前馈：提前应对持续功耗带来的热量
        let loadAdjustment = loadAwareAdjustment(floor: autoFloor, ceiling: autoCeiling)

        // 3. Combine and clamp into the auto window / 中文：3. 合并并夹取到自动窗口内
        let rawTarget = min(Double(autoCeiling), baseSpeed + loadAdjustment)
        let unifiedTarget = Int(max(Double(autoFloor), rawTarget))

        // Build per-fan targets / 中文：Build per-风扇 目标s
        var targets: [Int] = []
        for i in 0..<monitor.numberOfFans {
            targets.append(Self.clampFanTarget(
                unifiedTarget,
                fanMin: minRPM(for: i),
                fanMax: maxRPM(for: i),
                autoCeiling: autoCeiling,
                isCritical: isCritical,
                protectionFraction: protectionMaxFraction
            ))
        }

        if assistEnabled && !assist.shouldControl(
            now: ProcessInfo.processInfo.systemUptime, temperature: currentTemp,
            protection: safetyTemperature >= Self.protectionOnsetTemperature,
            targets: targets, speeds: monitor.fanDemand, pressure: ProcessInfo.processInfo.thermalState
        ) {
            thermalProtectionCeiling = nil
            if isControlEnabled || smcWriteInFlight { releaseAutoControl() }
            return
        }

        if !isControlEnabled {
            // Re-engage after firmware was running the fan (e.g., post screen-sleep / 中文：固件接管过风扇后（如屏幕息屏唤醒）重新接管时，
            // restoreAutomaticControl). Re-seed from the real RPM so the hysteresis / 中文：用真实转速重新 seed，让滞回基于风扇当前状态，
            // check tracks the fan's current state, not a stale Swift target that / 中文：而不是接管前那个可能恰好等于新曲线目标的过期值——
            // could equal the new curve target and block the re-engagement write. / 中文：否则下次写入会被滞回挡住。
            lastAppliedSpeed = monitor.fanSpeeds.max() ?? 0
            enableManualMode()
        }

        let representative = targets.max() ?? unifiedTarget

        // 5. Apply with hysteresis and minimum hold time / 中文：5. Apply with 滞回 and minimum hold time
        let requiresEngagement = !isControlEnabled
        let shouldApply = isCritical
            ? (requiresEngagement || !lastWriteSuccess || representative != lastAppliedSpeed)
            : (requiresEngagement || shouldApplySpeed(representative))
        if shouldApply {
            // Start assistance at the requested RPM after the unlock, then ramp normally.
            let ramped = isCritical || (assistEnabled && !isControlEnabled)
                ? representative
                : rampTransition(from: max(0, lastAppliedSpeed), to: representative)
            // Ramping down out of a protection spike walks through RPMs above
            // the ceiling of the moment, so this clamp has to be the same one
            // used when the targets were built — the hardware maximum alone let
            // every intermediate step run over the ceiling for the whole descent.
            // 中文：从保护高转速回落时会途经高于当前上限的转速，故此处夹取必须
            // 与上面构建目标时一致；只用硬件上限会让整段降速过程持续超限。
            var rampedTargets: [Int] = []
            for i in 0..<monitor.numberOfFans {
                rampedTargets.append(Self.clampFanTarget(
                    ramped,
                    fanMin: minRPM(for: i),
                    fanMax: maxRPM(for: i),
                    autoCeiling: autoCeiling,
                    isCritical: isCritical,
                    protectionFraction: protectionMaxFraction
                ))
            }

            applyFanTargets(rampedTargets)
        }
    }

    // MARK: - Temperature Trend Prediction / 中文：温度趋势预测

    /// Exponential moving average of the control temperature. First sample / 中文：控制温度的指数滑动平均。首个采样
    /// seeds the filter directly so the loop doesn't lag on engagement. / 中文：直接播种滤波器，避免接管时滞后。
    private func smoothTemperature(_ raw: Double) -> Double {
        guard let prev = smoothedTemp else {
            smoothedTemp = raw
            return raw
        }
        let next = prev + tempSmoothingFactor * (raw - prev)
        smoothedTemp = next
        return next
    }

    private func updateTempHistory(_ temp: Double) {
        let now = Date()
        // Only sample at consistent intervals / 中文：Only 采样 at consistent intervals
        if now.timeIntervalSince(lastTempSampleTime) >= 1.5 {
            tempHistory.append(temp)
            if tempHistory.count > tempHistoryMaxCount {
                tempHistory.removeFirst()
            }
            lastTempSampleTime = now
        }
    }

    private func tempTrendDescription() -> String {
        guard tempHistory.count >= 3 else { return "(stabilizing)" }
        let recent = tempHistory.suffix(3)
        let slope = (recent.last! - recent.first!) / 2.0
        if slope > 1.0 { return "(rising fast)" }
        if slope > 0.2 { return "(rising)" }
        if slope < -1.0 { return "(cooling fast)" }
        if slope < -0.2 { return "(cooling)" }
        return "(stable)"
    }

    // MARK: - Load-Aware Scheduling / 中文：负载感知调度

    /// Adjust fan speed based on power consumption (if available) / 中文：Adjust 风扇 speed based on 功率 consumption (if available)
    private func loadAwareAdjustment(floor: Int, ceiling: Int) -> Double {
        // The power-saving strategy suppresses every feedforward boost — burst / 中文：省电策略关闭所有前馈加速——突发负载和
        // and charging adjustments both spend the power we're trying to save. / 中文：充电加速都会消耗我们正想省下的电。
        if activeStrategy.isPowerSaving { return 0 }
        guard let power = BatteryMonitor.shared.batteryInfo.powerWatts, power > 0.1 else {
            return 0
        }
        let range = Double(ceiling - floor)

        // High power + low temp = burst load, preemptively raise fans / 中文：High 功率 + low temp = burst 负载, preemptively raise 风扇s
        let currentTemp = tempHistory.last ?? 0
        if power > 25 && currentTemp < autoThreshold {
            // Burst detected: boost by up to 15% / 中文：检测到突发负载时，最多提升 15%。
            let burstFactor = min(0.15, (power - 25) / 100.0)
            return range * burstFactor
        }

        // Charging adds heat, slightly boost / 中文：充电会增加热量，因此略微提高转速。
        if BatteryMonitor.shared.batteryInfo.isCharging {
            return range * 0.05  // 5% boost while charging
        }

        return 0
    }

    // MARK: - Hysteresis & Noise Optimization / 中文：滞回与噪声优化

    private func shouldApplySpeed(_ target: Int) -> Bool {
        // First application / 中文：首次应用目标值。
        if lastAppliedSpeed == Self.unappliedSpeed { return true }

        let delta = target - lastAppliedSpeed

        // Stopping: the 30 s floor hold outlasts the 8 s hold window below. / 中文：停转：30 秒的下限保持长于下面 8 秒的保持窗口。
        if target == FanRPMBounds.floorRPM, delta < 0 {
            let since = floorTargetSince ?? Date()
            floorTargetSince = since
            if Date().timeIntervalSince(since) >= Self.stopDelaySeconds {
                spinDownInProgress = true
                return true
            }
        } else {
            floorTargetSince = nil
        }

        // Minimum hold time check / 中文：检查最小保持时间。
        let elapsed = Date().timeIntervalSince(lastSpeedChangeTime)
        if elapsed < minimumHoldSeconds {
            // Within the hold window only a large *spin-up* gets through, as a / 中文：保持窗口内只有大幅“升速”能通过，
            // rapid-heating safety valve. Spin-downs always wait out the hold — / 中文：作为快速升温的安全阀。降速永远等满保持——
            // letting them break it is exactly what produced the pumping. / 中文：让降速打断保持正是先前忽大忽小的成因。
            return delta >= spinUpSafetyOverrideRPM
        }

        // Asymmetric dead-band: spin up readily, resist spinning back down. / 中文：非对称死区：升速容易，降速迟缓。
        let decision = Self.deadBandDecision(
            delta: delta,
            spinDownUnderWay: spinDownInProgress,
            spinUpHysteresisRPM: spinUpHysteresisRPM,
            spinDownHysteresisRPM: spinDownHysteresisRPM
        )
        spinDownInProgress = decision.spinDownUnderWay
        return decision.apply
    }

    /// Dead-band rule, split out so the spin-down convergence is testable.
    ///
    /// The band gates whether a spin-down may *begin*. Once one is under way the
    /// ramp is allowed to finish: re-testing the band on every step stranded the
    /// fan permanently when the remaining gap fell between `rampDownStep` and
    /// `spinDownHysteresisRPM` — too small to clear the band, so no later step
    /// ever ran.
    nonisolated static func deadBandDecision(
        delta: Int,
        spinDownUnderWay: Bool,
        spinUpHysteresisRPM: Int,
        spinDownHysteresisRPM: Int
    ) -> (apply: Bool, spinDownUnderWay: Bool) {
        if delta >= 0 {
            return (delta >= spinUpHysteresisRPM, false)
        }
        if spinDownUnderWay {
            return (true, true)
        }
        let starts = -delta >= spinDownHysteresisRPM
        return (starts, starts)
    }

    /// Gradual ramp to avoid sudden RPM jumps. Asymmetric: spin up briskly so / 中文：使用渐进过渡，避免转速突变。非对称：升速干脆，
    /// the machine cools, glide down slowly so the noise drop is inaudible. / 中文：让机器及时降温；降速缓慢，使噪声回落不易被察觉。
    private func rampTransition(from current: Int, to target: Int) -> Int {
        let step = Self.rampStep(
            from: current,
            to: target,
            rampUpStep: rampUpStep,
            rampDownStep: rampDownStep
        )
        spinDownInProgress = step.spinDownUnderWay
        return step.next
    }

    /// The auto ceiling for a given safety temperature.
    ///
    /// Below the onset the user's ceiling holds exactly. Across the protection
    /// band it grows toward `hardwareMax` on a smoothstep curve, so the ceiling
    /// has no corner to snap at and, as the temperature falls back, retreats
    /// along the same curve — the descent needs no special case. A user ceiling
    /// already at or above `hardwareMax` is simply unchanged.
    /// 中文：按安全温度计算自动上限。低于起始温度时严格等于用户上限；保护带内沿
    /// smoothstep 曲线抬升至硬件上限，无拐点，降温时沿同一曲线收回。
    nonisolated static func softCeiling(
        userCeiling: Int,
        hardwareMax: Int,
        safetyTemperature: Double,
        onset: Double = protectionOnsetTemperature,
        critical: Double = criticalTemperature
    ) -> Int {
        let ceiling = min(userCeiling, hardwareMax)
        guard hardwareMax > ceiling, critical > onset else { return ceiling }
        if safetyTemperature <= onset { return ceiling }
        if safetyTemperature >= critical { return hardwareMax }

        // smoothstep: zero slope at both ends, so the ceiling eases in at the
        // onset and settles into the hardware maximum instead of cornering.
        let t = (safetyTemperature - onset) / (critical - onset)
        let eased = t * t * (3 - 2 * t)
        let lifted = Double(ceiling) + eased * Double(hardwareMax - ceiling)
        return max(ceiling, min(hardwareMax, Int(lifted.rounded())))
    }

    /// The protection maximum: `fraction` of the hardware maximum.
    /// 中文：保护上限，即硬件上限的 `fraction` 比例。
    nonisolated static func protectionMax(_ hardwareMax: Int, fraction: Double) -> Int {
        let clamped = min(max(fraction, protectionMaxFractionRange.lowerBound),
                          protectionMaxFractionRange.upperBound)
        return Int((Double(hardwareMax) * clamped).rounded())
    }

    /// The per-fan target clamp, shared by the pre-ramp and post-ramp loops so
    /// the ceiling rule cannot drift apart between them again. A critical
    /// temperature pins each fan to its own protection maximum (never below
    /// the auto ceiling, never above the fan's hardware maximum).
    /// 中文：per-fan 目标夹取，供缓升前后两处共用，避免上限规则再次分叉。
    /// 临界温度时每个风扇直接取自身保护上限（不低于自动上限、不高于硬件上限）。
    nonisolated static func clampFanTarget(
        _ speed: Int,
        fanMin: Int,
        fanMax: Int,
        autoCeiling: Int,
        isCritical: Bool,
        protectionFraction: Double = 1.0
    ) -> Int {
        if isCritical {
            let cap = max(autoCeiling, protectionMax(fanMax, fraction: protectionFraction))
            return max(fanMin, min(fanMax, cap))
        }
        let cap = min(fanMax, autoCeiling)
        return max(fanMin, min(speed, cap))
    }

    /// One ramp step, split out alongside `deadBandDecision` so a full descent
    /// can be replayed in tests. Reaching the target ends the descent so the
    /// dead-band guards the next one again; keeping the flag set would let every
    /// later dip straight through and bring the pumping back.
    nonisolated static func rampStep(
        from current: Int,
        to target: Int,
        rampUpStep: Int,
        rampDownStep: Int
    ) -> (next: Int, spinDownUnderWay: Bool) {
        let diff = target - current
        if diff > 0 {
            return (diff <= rampUpStep ? target : current + rampUpStep, false)
        }
        if -diff <= rampDownStep {
            return (target, false)
        }
        return (current - rampDownStep, true)
    }

    private func loadSettings() {
        let defaults = UserDefaults.standard

        if let savedMode = defaults.string(forKey: "fanControlMode") {
            mode = ControlMode(rawValue: savedMode) ?? .automatic
        }

        perFanManualControl = defaults.bool(forKey: "perFanManualControl")

        // 0 is a valid speed (fan stopped), so a missing key must not read as one. / 中文：0 是合法转速（停转），缺省键不能当成 0。
        if let savedManualSpeed = defaults.object(forKey: "manualFanSpeed") as? Int,
           savedManualSpeed >= FanRPMBounds.floorRPM && savedManualSpeed <= FanRPMBounds.absoluteWriteMaxRPM {
            manualSpeed = savedManualSpeed
        }

        if let savedPerFan = defaults.array(forKey: "manualFanSpeedsPerFan") as? [Int], !savedPerFan.isEmpty {
            manualSpeeds = savedPerFan
        }

        if let saved = defaults.object(forKey: "protectionMaxFraction") as? Double,
           Self.protectionMaxFractionRange.contains(saved) {
            protectionMaxFraction = saved
        }

        loadScheduleSettings(defaults)
        loadStrategies(defaults)
        syncLiveParameters()
    }

    /// Loads the strategy list. Layouts 3 and 4 store it whole; layout 3 holds presets, which convert exactly / 中文：加载策略列表。布局 3 与 4 整体存储；布局 3 存的是预设，经 `StrategyPreset.curve` 精确转换。
    /// through `StrategyPreset.curve`. Older layouts are rebuilt from the per-strategy keys and the single / 中文：更早的布局由各策略的旧键与单一 `powerStrategy` 档位重建。
    /// `powerStrategy` tier. Nothing is written here, so an interrupted migration simply repeats. / 中文：此处不写入，因此中断的迁移下次会重新执行。
    private func loadStrategies(_ defaults: UserDefaults) {
        if let data = defaults.data(forKey: "fanStrategies"),
           let stored = try? JSONDecoder().decode([FanStrategy].self, from: data) {
            strategies = Self.normalizedStrategies(stored)
            activeStrategyID = defaults.string(forKey: "activeStrategyID") ?? FanStrategy.balancedID
        } else {
            var builtIns = FanStrategy.builtIns
            for index in builtIns.indices {
                if let data = defaults.data(forKey: "strategyPreset.\(builtIns[index].id)"),
                   let preset = try? JSONDecoder().decode(StrategyPreset.self, from: data) {
                    builtIns[index].curve = preset.curve
                }
            }

            var userStrategies: [FanStrategy] = []
            // A fresh install has no legacy tier and must start on balanced, unmigrated. / 中文：全新安装没有旧档位，应直接为均衡，不经迁移。
            let resolved: LegacyPowerStrategy
            if let raw = defaults.string(forKey: "powerStrategy"),
               let stored = LegacyPowerStrategy(rawValue: raw) {
                resolved = Self.migratedStrategy(
                    stored,
                    fromLayout: defaults.integer(forKey: "powerStrategyPresetLayout")
                )
            } else {
                resolved = .balanced
            }
            switch resolved {
            case .powerSaving:
                activeStrategyID = FanStrategy.powerSavingID
            case .balanced:
                activeStrategyID = FanStrategy.balancedID
            case .performance:
                activeStrategyID = FanStrategy.performanceID
            case .custom:
                // Keep the values the user was actually running. / 中文：保留用户实际在用的参数。
                let target = storedDouble(defaults, "autoThreshold", 40...90) ?? 55
                let aggressiveness = storedDouble(defaults, "autoAggressiveness", 0...3) ?? 1.5
                let custom = FanStrategy.user(
                    name: NSLocalizedString("strategy.migrated_custom", comment: ""),
                    curve: StrategyPreset(targetTemp: target, aggressiveness: aggressiveness, maxSpeedFraction: 0.35).curve
                )
                userStrategies.append(custom)
                activeStrategyID = custom.id
                if defaults.object(forKey: "autoMaxSpeed") != nil {
                    pendingLegacyCustom = (custom.id, target, aggressiveness, defaults.integer(forKey: "autoMaxSpeed"))
                }
            }
            strategies = builtIns + userStrategies
        }
        if strategy(id: activeStrategyID) == nil {
            activeStrategyID = FanStrategy.fallbackID
        }
    }

    private func storedDouble(_ defaults: UserDefaults, _ key: String, _ range: ClosedRange<Double>) -> Double? {
        guard defaults.object(forKey: key) != nil else { return nil }
        let value = defaults.double(forKey: key)
        return range.contains(value) ? value : nil
    }

    private func loadScheduleSettings(_ defaults: UserDefaults) {
        if let data = defaults.data(forKey: "scheduleEntries"),
           let entries = try? JSONDecoder().decode([ScheduleEntry].self, from: data) {
            scheduleEntries = entries
        }
        if defaults.object(forKey: "scheduleLastAppliedStamp") != nil {
            lastAppliedScheduleStamp = defaults.double(forKey: "scheduleLastAppliedStamp")
        }
    }

    /// Keeps the built-ins in display order and drops duplicates. Curves are already normalised by decoding. / 中文：内置策略按显示顺序保留，并去除重复项。曲线在解码时已完成规范化。
    nonisolated static func normalizedStrategies(_ stored: [FanStrategy]) -> [FanStrategy] {
        let builtIns = FanStrategy.builtInIDs.map { id -> FanStrategy in
            var strategy = stored.first { $0.id == id }
                ?? FanStrategy(id: id, name: nil, curve: FanStrategy.shippedCurve(for: id)!)
            if strategy.name?.isEmpty == true { strategy.name = nil }
            return strategy
        }
        var seen = Set(FanStrategy.builtInIDs)
        let userStrategies = stored.filter { strategy in
            !FanStrategy.builtInIDs.contains(strategy.id) && seen.insert(strategy.id).inserted
        }
        return builtIns + userStrategies
    }

    /// Maps a legacy tier onto the layout it was saved under. / 中文：把旧档位映射到保存时所用的布局。
    /// Layout 1 shipped Saving 75 °C / Balanced 60 °C / Performance 50 °C. Layout 2 / 中文：布局 1 为 省电 75 °C / 均衡 60 °C / 性能 50 °C。布局 2
    /// shifted each set up one tier and added a quieter Saving, so a stored label / 中文：把每组参数上移一档并新增更安静的省电档，因此
    /// is moved to whichever tier now holds the values it was running — an / 中文：已存储的标签迁到现在持有其原参数的档位——
    /// upgrade must not change how loud the fans are. / 中文：升级不应改变风扇的响度。
    nonisolated static func migratedStrategy(_ stored: LegacyPowerStrategy, fromLayout layout: Int) -> LegacyPowerStrategy {
        guard layout < 2 else { return stored }
        switch stored {
        case .powerSaving: return .balanced
        case .balanced:    return .performance
        case .performance: return .custom  // its values match no current preset / 中文：其参数不再对应任何预设
        case .custom:      return .custom
        }
    }

    func resetToSystemControl() {
        print("Fan Control: Resetting to system default...")
        stopAutoControl()
        restoreAutomaticControl()
    }

    private func saveSettings() {
        let defaults = UserDefaults.standard
        defaults.set(mode.rawValue, forKey: "fanControlMode")
        defaults.set(perFanManualControl, forKey: "perFanManualControl")
        defaults.set(manualSpeed, forKey: "manualFanSpeed")
        defaults.set(manualSpeeds, forKey: "manualFanSpeedsPerFan")
        defaults.set(protectionMaxFraction, forKey: "protectionMaxFraction")

        defaults.set(Self.strategyLayoutVersion, forKey: "powerStrategyPresetLayout")
        if let data = try? JSONEncoder().encode(strategies) {
            defaults.set(data, forKey: "fanStrategies")
        }
        defaults.set(activeStrategyID, forKey: "activeStrategyID")
        // Pre-list keys are superseded once the list is written. / 中文：列表写入后，旧版各键即失效。
        defaults.removeObject(forKey: "powerStrategy")
        for id in FanStrategy.builtInIDs {
            defaults.removeObject(forKey: "strategyPreset.\(id)")
        }

        if let data = try? JSONEncoder().encode(scheduleEntries) {
            defaults.set(data, forKey: "scheduleEntries")
        }
        if let stamp = lastAppliedScheduleStamp {
            defaults.set(stamp, forKey: "scheduleLastAppliedStamp")
        } else {
            defaults.removeObject(forKey: "scheduleLastAppliedStamp")
        }

        // Keys of the parameter-based settings are superseded by the curves saved above. / 中文：以参数为基础的旧键已被上面保存的曲线取代。
        for key in ["autoThreshold", "autoMaxSpeed", "autoAggressiveness", "pidKpCustom", "pidKiCustom", "pidKdCustom"] {
            defaults.removeObject(forKey: key)
        }
    }

    /// Popover slider for the ramp start: moves the whole active curve along the temperature axis. / 中文：弹窗的爬升起点滑杆：整条当前曲线沿温度轴平移。
    func setAutoThreshold(_ threshold: Double) {
        let wanted = max(40, min(90, threshold))
        tuneActiveCurve { curve in curve.shiftedTemps(by: wanted - curve.rampStartTemp) }
    }

    func setProtectionMaxFraction(_ fraction: Double) {
        protectionMaxFraction = min(max(fraction, Self.protectionMaxFractionRange.lowerBound),
                                    Self.protectionMaxFractionRange.upperBound)
        saveSettings()
        if mode == .automatic {
            updateAutoControl()
        }
    }

    /// Popover slider for the ceiling: rescales the active curve so its highest point reads this speed. / 中文：弹窗的上限滑杆：缩放当前曲线，使最高点对应该转速。
    func setAutoMaxSpeed(_ speed: Int) {
        // Only write the fraction when the fan limits are real; fallbacks would store garbage. / 中文：仅在转速边界真实可读时写入占比，否则会存入错误数值。
        guard hasHardwareLimits else { return }
        let fraction = maxSpeedFraction(forRPM: clampUnified(speed))
        tuneActiveCurve { $0.scaledTop(to: fraction) }
    }

    // MARK: - Strategy management / 中文：策略管理

    var activeStrategy: FanStrategy {
        strategy(id: activeStrategyID) ?? strategies[0]
    }

    func strategy(id: String) -> FanStrategy? {
        strategies.first { $0.id == id }
    }

    func curve(for id: String) -> FanCurve? {
        strategy(id: id)?.curve
    }

    /// Pushes the active curve into the live mirrors that the popover reads. / 中文：把当前曲线推送到弹窗读取的实时镜像。
    private func syncLiveParameters() {
        let curve = activeStrategy.curve
        autoThreshold = curve.rampStartTemp
        let span = unifiedMaxClamp - unifiedMinClamp
        autoMaxSpeed = unifiedMinClamp + Int((curve.topFraction * Double(span)).rounded())
    }

    /// Makes a strategy active. The loop reads a different curve from now on, so its control state restarts. / 中文：启用某策略。此后控制环读取另一条曲线，因此控制状态重新开始。
    func setActiveStrategy(_ id: String) {
        guard strategy(id: id) != nil else { return }
        activeStrategyID = id
        syncLiveParameters()
        saveSettings()
        if mode == .automatic {
            resetControlState()
            updateAutoControl()
        }
    }

    /// Edits the active curve in place without restarting the loop, so a dragged slider stays smooth. / 中文：就地修改当前曲线且不重启控制环，使拖动滑杆保持平滑。
    private func tuneActiveCurve(_ change: (FanCurve) -> FanCurve) {
        guard let index = strategies.firstIndex(where: { $0.id == activeStrategyID }) else { return }
        strategies[index].curve = change(strategies[index].curve)
        syncLiveParameters()
        saveSettings()
        if mode == .automatic {
            updateAutoControl()
        }
    }

    /// Replaces a strategy's curve. If it is the active one, the loop picks it up on its next tick. / 中文：替换某策略的曲线；若为当前策略，控制环在下一次计时时生效。
    func setStrategyCurve(_ curve: FanCurve, for id: String) {
        guard let index = strategies.firstIndex(where: { $0.id == id }) else { return }
        strategies[index].curve = curve
        if activeStrategyID == id {
            syncLiveParameters()
            if mode == .automatic {
                updateAutoControl()
            }
        }
        saveSettings()
    }

    /// Restores a built-in strategy's curve to its shipped shape. / 中文：把内置策略的曲线恢复为出厂形状。
    func resetStrategyCurve(for id: String) {
        guard let shipped = FanStrategy.shippedCurve(for: id) else { return }
        setStrategyCurve(shipped, for: id)
    }

    /// Adds a user strategy copied from `basedOn` (default: the active one). It is not activated. / 中文：从 `basedOn`（默认为当前策略）复制出一个用户策略，不会自动启用。
    @discardableResult
    func addStrategy(name: String, basedOn id: String? = nil) -> String {
        let base = curve(for: id ?? activeStrategyID) ?? activeStrategy.curve
        let created = FanStrategy.user(name: name, curve: base)
        strategies.append(created)
        saveSettings()
        return created.id
    }

    /// Renames a strategy. Built-ins may be reset to their localized title with an empty name. / 中文：重命名策略。内置策略可用空名恢复为本地化标题。
    func renameStrategy(_ id: String, to name: String) {
        guard let index = strategies.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            guard strategies[index].isBuiltIn else { return }
            strategies[index].name = nil
        } else {
            strategies[index].name = trimmed
        }
        saveSettings()
    }

    /// Deletes a user strategy. Built-ins cannot be deleted. / 中文：删除用户策略；内置策略不可删除。
    func deleteStrategy(_ id: String) {
        guard let target = strategy(id: id), !target.isBuiltIn else { return }
        strategies.removeAll { $0.id == id }
        scheduleEntries = scheduleEntries.map { entry in
            var copy = entry
            if copy.strategyID == id { copy.strategyID = nil }
            return copy
        }
        if activeStrategyID == id {
            setActiveStrategy(FanStrategy.fallbackID)
        } else {
            saveSettings()
        }
    }

    // MARK: - Schedule / 中文：定时

    /// Replaces the schedule. An edit applies the latest reached trigger at once. / 中文：替换整个定时计划。编辑后立即应用最近已到达的触发点。
    func setScheduleEntries(_ entries: [ScheduleEntry]) {
        scheduleEntries = entries
        lastAppliedScheduleStamp = nil
        saveSettings()
        evaluateSchedule()
    }

    /// Applies the most recent trigger if it has not been applied yet. State-based,
    /// so a trigger missed while asleep or quit still fires, and a manual change made
    /// after a trigger is left alone until the next one. / 中文：若最近触发点尚未应用则应用。
    /// 基于状态而非边沿：睡眠或退出期间错过的触发点会补上；触发点之后的手动修改会保持到下一个触发点。
    func evaluateSchedule(now: Date = Date()) {
        guard let trigger = ScheduleResolver.latestTrigger(in: scheduleEntries, now: now) else { return }
        let stamp = trigger.date.timeIntervalSince1970
        guard lastAppliedScheduleStamp != stamp else { return }
        lastAppliedScheduleStamp = stamp
        saveSettings()
        applySchedule(trigger.entry)
    }

    private func applySchedule(_ entry: ScheduleEntry) {
        // Strategy first, so the mode switch starts the loop with the right parameters. / 中文：先切策略，再切模式，使控制环以正确参数启动。
        if entry.mode == .automatic, let id = entry.strategyID,
           strategy(id: id) != nil, id != activeStrategyID {
            setActiveStrategy(id)
        }
        if mode != entry.mode {
            setMode(entry.mode)
        }
    }

    // MARK: - Helpers / 中文：辅助

    /// True once the fan count and RPM limits come from the SMC rather than fallbacks. / 中文：风扇数量与转速边界来自 SMC 而非回退值时为 true。
    private var hasHardwareLimits: Bool {
        (systemMonitor?.numberOfFans ?? 0) > 0
    }

    private func maxSpeedFraction(forRPM rpm: Int) -> Double {
        let span = Double(unifiedMaxClamp - unifiedMinClamp)
        guard span > 0 else { return 0 }
        let fraction = Double(rpm - unifiedMinClamp) / span
        return min(max(fraction, StrategyPreset.maxSpeedFractionRange.lowerBound),
                   StrategyPreset.maxSpeedFractionRange.upperBound)
    }

    /// Rebuilds a migrated custom curve once its ceiling can be read as a fraction of the fan span. / 中文：迁移来的自定义曲线在上限可换算为占比后重建。
    private func resolvePendingLegacyMaxSpeed() {
        guard let pending = pendingLegacyCustom, hasHardwareLimits else { return }
        pendingLegacyCustom = nil
        guard let index = strategies.firstIndex(where: { $0.id == pending.id }) else { return }
        strategies[index].curve = StrategyPreset(
            targetTemp: pending.targetTemp,
            aggressiveness: pending.aggressiveness,
            maxSpeedFraction: maxSpeedFraction(forRPM: pending.maxRPM)
        ).curve
        syncLiveParameters()
        saveSettings()
    }

}
