import AVFoundation
import TXLiteAVSDK_Professional

/// 只在已接通的通话内处理 LiteAV 的音频会话重配，麦克风采集仍由通话 SDK 启停。
final class ConnectedCallAudioSession: NSObject, TXLiveAudioSessionDelegate {
    private let session = AVAudioSession.sharedInstance()

    /// Flutter 在主线程更新场次，LiteAV 可在音频线程同步调用代理。
    private let lock = NSRecursiveLock()

    /// 已接通场次来自 Flutter 通话状态，切场时取消上一场待执行的停用。
    private var callID: String?

    /// SDK 切麦会短暂请求停用会话；若随后没有恢复请求，仍按原参数停用。
    private var pendingDeactivation: (id: UUID, options: AVAudioSession.SetActiveOptions)?

    /// 真机上停用、类别重配和恢复相继发生，给同一次重配预留合并时间。
    private static let reconfigurationWindow: TimeInterval = 0.15

    /// 接通后安装代理，离场归还给 SDK，并补交结束时仍未完成的停用。
    func trackConnectedCall(_ id: String?) {
        lock.lock()
        let previous = callID
        callID = id
        if previous != id {
            let pending = pendingDeactivation
            pendingDeactivation = nil
            if id == nil, let pending {
                deactivate(with: pending.options)
            }
        }
        lock.unlock()

        if previous == nil, id != nil {
            TXLiveBase.setAudioSessionDelegate(self)
            NSLog("通话音频会话代理已启用")
        } else if previous != nil, id == nil {
            TXLiveBase.setAudioSessionDelegate(nil)
        }
    }

    /// SDK 未传选项时沿用系统默认的激活或停用行为。
    func setActive(_ active: Bool) throws {
        try setActive(active, with: [])
    }

    /// 接通后合并紧邻的停用与恢复，真正的停用保留 SDK 原选项。
    func setActive(_ active: Bool, with options: AVAudioSession.SetActiveOptions) throws {
        lock.lock()
        defer { lock.unlock() }
        // 系统中断由系统处理。这里只合并 SDK 在同一个通话会话中相邻的停用和恢复。
        if active || callID == nil || session.category != .playAndRecord {
            let resumedDuringReconfiguration = active && pendingDeactivation != nil
            pendingDeactivation = nil
            try session.setActive(active, options: options)
            if resumedDuringReconfiguration {
                NSLog("通话音频会话已合并停用和恢复")
            }
            return
        }

        let id = UUID()
        pendingDeactivation = (id, options)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reconfigurationWindow) { [weak self] in
            self?.finishDeactivation(id)
        }
    }

    /// 延迟到期后再次核对请求，避免恢复或换场后又关闭系统出音。
    private func finishDeactivation(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        guard let pending = pendingDeactivation, pending.id == id else { return }
        pendingDeactivation = nil
        deactivate(with: pending.options)
    }

    /// 延后执行已经无法通过原 SDK 回调返回错误，记录原生失败供排查。
    private func deactivate(with options: AVAudioSession.SetActiveOptions) {
        do {
            try session.setActive(false, options: options)
        } catch {
            NSLog("通话音频会话停用失败：%@", String(describing: error))
        }
    }

    /// 兼容只提交会话类别的 LiteAV 调用。
    func setCategory(_ category: String) throws {
        try configureCategory(category, mode: nil, options: nil)
    }

    /// 保留类别切换附带的外设和混音选项。
    func setCategory(_ category: String, with options: AVAudioSession.CategoryOptions) throws {
        try configureCategory(category, mode: nil, options: options)
    }

    /// SDK 同时提交模式和选项时，对有效的配置一次性应用。
    func setCategory(_ category: String, mode: String, options: AVAudioSession.CategoryOptions) throws {
        try configureCategory(category, mode: mode, options: options)
    }

    /// 保留已有的通话类别，避免关闭麦克风时降为纯播放并短暂切成外放。
    private func configureCategory(
        _ value: String, mode: String?, options: AVAudioSession.CategoryOptions?
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        let category = AVAudioSession.Category(rawValue: value)
        let requestedMode = mode.map(AVAudioSession.Mode.init(rawValue:))
        if callID != nil, session.category == .playAndRecord {
            // 切麦时 LiteAV 也会请求 SoloAmbient，它与纯播放一样会把听筒改为外放。
            if category == .playback || category == .soloAmbient {
                NSLog("通话音频会话保留录放类别，跳过 %@", category.rawValue)
                return
            }
            // 重复写入相同配置可能重设用户显式选择的内置输出，可直接沿用。
            if category == .playAndRecord,
               (requestedMode ?? session.mode) == session.mode,
               (options ?? []) == session.categoryOptions { return }
        }

        // 其余模式和选项仍按 SDK 的对应重载提交，保留外设和系统会话协商。
        if let requestedMode, let options {
            try session.setCategory(category, mode: requestedMode, options: options)
        } else if let options {
            try session.setCategory(category, options: options)
        } else {
            try session.setCategory(category)
        }
    }
}

/// 在腾讯的通话会话上切换本机出音设备，通过系统当前输出确认结果。
final class CallAudioOutput {
    private let session = AVAudioSession.sharedInstance()

    /// 保留会话已有的模式、路由选项和输入，离场时只撤销菜单引入的变更。
    private var previous: (category: AVAudioSession.Category, mode: AVAudioSession.Mode,
                           options: AVAudioSession.CategoryOptions, input: String?)?

    /// 耳机系统标识只在原生内部使用，菜单拿到的是当前通话的临时设备号。
    private var deviceIds: [String: String] = [:]

    /// 由菜单改变过的设置；SDK 随后重新配置会话时不再覆盖它的设置。
    private var applied: (mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?

    /// 区分已连接的输入和实际使用的输出，蓝牙或有线通话耳机按设备名列出。
    func snapshot() -> [String: Any] {
        let devices = externalPorts()
        var result: [String: Any] = ["devices": devices.map { ["id": id(for: $0), "label": $0.portName] }]
        if let output = session.currentRoute.outputs.first {
            switch output.portType {
            case .builtInSpeaker:
                result["current"] = "speaker"
            case .builtInReceiver:
                result["current"] = "earpiece"
            default:
                let input = session.currentRoute.inputs.first
                let port = input.flatMap { active in devices.first { $0.uid == active.uid } }
                    ?? devices.first { $0.uid == output.uid }
                    ?? devices.first { $0.portName == output.portName }
                // 投送等系统输出可能没有可选设备标识，仍应报为外部输出。
                result["current"] = port.map { id(for: $0) } ?? "external"
            }
        }
        return result
    }

    /// 内置设备使用 AVAudioSession 通话路由；耳机使用系统允许的配对输入。
    func select(_ id: String) throws {
        let input = externalPorts().first { self.id(for: $0) == id }
        guard id == "speaker" || id == "earpiece" || input != nil else { throw RouteError.unavailable }
        // 等待阶段拨号音可能正在使用播放会话，显式选择后切到可路由的通话类别。
        if previous == nil {
            previous = (session.category, session.mode, session.categoryOptions, session.preferredInput?.uid)
        }
        if session.category != .playAndRecord {
            // 使用旧 SDK 也提供的 HFP 路由选项，保持可编译版本范围。
            let options = session.categoryOptions.intersection([.mixWithOthers, .duckOthers, .allowBluetoothA2DP])
                .union(.allowBluetooth)
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
            applied = (session.mode, session.categoryOptions)
        }
        if id == "speaker" {
            try session.overrideOutputAudioPort(.speaker)
            return
        }

        // videoChat 隐含外放默认值。先取消它，系统才会在无外设时把声音送往听筒。
        let mode: AVAudioSession.Mode = session.mode == .videoChat ? .voiceChat : session.mode
        let options = session.categoryOptions.subtracting(.defaultToSpeaker)
        if mode != session.mode || options != session.categoryOptions {
            try session.setCategory(.playAndRecord, mode: mode, options: options)
            applied = (session.mode, session.categoryOptions)
        }
        try session.overrideOutputAudioPort(.none)

        // 选择配对输入会同时选择蓝牙通话输出。仅输出型有线耳机由系统默认路由接管。
        let available = session.availableInputs ?? []
        let preferred = id == "earpiece"
            ? available.first { $0.portType == .builtInMic }
            : input.flatMap { port in available.first { $0.uid == port.uid } }
        try session.setPreferredInput(preferred)
    }

    /// 离场后只清理菜单曾接管的路由，会话的激活与停用继续由 SDK 管理。
    func release() throws {
        let saved = previous
        let override = applied
        previous = nil
        applied = nil
        deviceIds.removeAll()
        guard let saved, session.category == .playAndRecord else { return }
        try session.overrideOutputAudioPort(.none)
        if let override, session.mode == override.mode, session.categoryOptions == override.options {
            try session.setCategory(saved.category, mode: saved.mode, options: saved.options)
        }
        if session.category == .playAndRecord {
            let input = session.availableInputs?.first { $0.uid == saved.input }
            try session.setPreferredInput(input)
        }
    }

    /// 只呈现通话会话已经公开的设备，系统媒体投送选择器仍单独提供。
    private func externalPorts() -> [AVAudioSessionPortDescription] {
        let inputs = (session.availableInputs ?? []).filter {
            [.bluetoothHFP, .bluetoothLE, .headsetMic, .usbAudio, .carAudio].contains($0.portType)
        }
        let outputs = session.currentRoute.outputs.filter { output in
            [.headphones, .bluetoothA2DP].contains(output.portType) &&
                !inputs.contains { $0.portName == output.portName }
        }
        return inputs + outputs
    }

    /// 同一设备在本次通话的多次枚举中保留原标识，不能用列表位置作为路由指令。
    private func id(for port: AVAudioSessionPortDescription) -> String {
        if let existing = deviceIds[port.uid] { return existing }
        let id = "device_\(deviceIds.count + 1)"
        deviceIds[port.uid] = id
        return id
    }

    private enum RouteError: Error { case unavailable }
}
