import AVFoundation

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
                if let port { result["current"] = id(for: port) }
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
