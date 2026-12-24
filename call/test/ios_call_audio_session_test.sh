#!/bin/bash
# 在 macOS 上用系统会话替身运行实际代理，重放录放会话切麦、换场和退出。
set -euo pipefail
cd "$(dirname "$0")"
{
cat <<'SWIFT'
import Foundation
protocol TXLiveAudioSessionDelegate {}
enum TXLiveBase {
    static var delegate: TXLiveAudioSessionDelegate?
    static func setAudioSessionDelegate(_ value: TXLiveAudioSessionDelegate?) { delegate = value }
}

/// 记录 SDK 最终交给系统的激活、停用和路由选项，不依赖真机麦克风。
final class AVAudioSession: NSObject {
    static let shared = AVAudioSession()
    static func sharedInstance() -> AVAudioSession { shared }
    struct SetActiveOptions: OptionSet, ExpressibleByIntegerLiteral {
        let rawValue: UInt
        init(rawValue: UInt) { self.rawValue = rawValue }
        init(integerLiteral value: UInt) { self.init(rawValue: value) }
    }
    struct CategoryOptions: OptionSet {
        let rawValue: UInt
        static let defaultToSpeaker = Self(rawValue: 1)
        static let allowBluetooth = Self(rawValue: 2)
    }
    struct Category: RawRepresentable, Equatable {
        let rawValue: String
        static let playAndRecord = Self(rawValue: "PlayAndRecord")
        static let playback = Self(rawValue: "Playback")
        static let soloAmbient = Self(rawValue: "SoloAmbient")
    }
    struct Mode: RawRepresentable, Equatable { let rawValue: String }
    var category = Category.playAndRecord
    var mode = Mode(rawValue: "VoiceChat")
    var categoryOptions: CategoryOptions = [.allowBluetooth]
    var deactivations: [UInt] = []
    var activations = 0
    /// 模拟系统拒绝 SDK 恢复请求，验证失败后仍能在离场时清理。
    var rejectActivation = false
    func setActive(_ active: Bool, options: SetActiveOptions) throws {
        if active && rejectActivation { throw NSError(domain: "音频会话", code: 1) }
        if active { activations += 1 } else { deactivations.append(options.rawValue) }
    }
    func setCategory(_ value: Category, mode: Mode? = nil, options: CategoryOptions = []) throws {
        category = value
        self.mode = mode ?? self.mode
        categoryOptions = options
    }
}
SWIFT
# 直接执行产品代理，避免在测试中复制一份判断逻辑。
sed -n '/^final class ConnectedCallAudioSession:/,/^}/p' ../ios/Classes/CallAudioOutput.swift
cat <<'SWIFT'
let session = AVAudioSession.shared
let delegate = ConnectedCallAudioSession()
var failures = 0
/// 汇总各场景的错误，在脚本结束时统一返回失败状态。
func check(_ passed: Bool, _ scenario: String) {
    if !passed { print("失败：" + scenario); failures += 1 }
}

// 未接通时必须原样停用。接通后关麦超过旧的短延时也不能退回系统播放路由。
try delegate.setActive(false, with: 7)
delegate.trackConnectedCall("a")
try delegate.setActive(false, with: 1)
RunLoop.main.run(until: Date().addingTimeInterval(0.35))
check(session.deactivations == [7], "关麦期间会话提前停用")
try delegate.setCategory("SoloAmbient")
try delegate.setCategory("Playback")
check(session.category == .playAndRecord, "切麦降级为纯播放")
try delegate.setCategory("PlayAndRecord", mode: "VoiceChat", options: [.defaultToSpeaker, .allowBluetooth])
check(session.categoryOptions == [.allowBluetooth], "听筒被默认外放覆盖")
try delegate.setActive(true)
delegate.trackConnectedCall(nil)
check(session.activations == 1 && session.deactivations == [7], "恢复后重复停用")

// 已有外放时保留选择，其他音频选项仍允许更新。最后一次停用只在离场时交付一次。
session.categoryOptions = [.defaultToSpeaker]
delegate.trackConnectedCall("b")
try delegate.setActive(false, with: 2)
try delegate.setCategory("PlayAndRecord", with: [.allowBluetooth])
check(session.categoryOptions == [.defaultToSpeaker, .allowBluetooth], "丢失外放或蓝牙选项")
try delegate.setActive(false, with: 3)
delegate.trackConnectedCall("b")
delegate.trackConnectedCall(nil)
delegate.trackConnectedCall(nil)
check(session.deactivations == [7, 3] && TXLiveBase.delegate == nil, "离场没有按最后一次请求归还会话")

// 直接切换场次时不能执行上一场的停用。非录放类别按 SDK 的原始请求处理。
delegate.trackConnectedCall("c")
try delegate.setActive(false, with: 4)
delegate.trackConnectedCall("d")
delegate.trackConnectedCall(nil)
check(session.deactivations == [7, 3], "上一场停用泄漏到新场次")
session.category = .playback
delegate.trackConnectedCall("e")
try delegate.setActive(false, with: 5)
check(session.deactivations == [7, 3, 5], "非通话录放会话被接管")
delegate.trackConnectedCall(nil)

// 系统中断取消之前的请求，不抢占系统电话，恢复后继续保留本场会话。
session.category = .playAndRecord
delegate.trackConnectedCall("f")
try delegate.setActive(false, with: 6)
delegate.setInterrupted(true)
try delegate.setActive(false, with: 8)
check(session.deactivations == [7, 3, 5, 8], "系统电话停用被延迟")
delegate.setInterrupted(false)
try delegate.setActive(true)
try delegate.setActive(false, with: 9)
check(session.deactivations == [7, 3, 5, 8], "中断恢复后关麦停用会话")
session.category = .playback
delegate.trackConnectedCall(nil)
check(session.deactivations == [7, 3, 5, 8], "通话结束误停宿主新会话")

// 常规手动切换及模式变化按原请求完成，失败的重新激活不能吞掉待归还的停用。
session.category = .playAndRecord
delegate.trackConnectedCall("g")
try delegate.setCategory("PlayAndRecord", with: [.allowBluetooth])
check(session.categoryOptions == [.allowBluetooth], "非重配阶段不能关闭默认外放")
try delegate.setActive(false, with: 10)
try delegate.setCategory("PlayAndRecord", mode: "VideoChat", options: [.defaultToSpeaker])
check(session.mode.rawValue == "VideoChat" && session.categoryOptions == [.defaultToSpeaker], "视频模式被拦截")
session.rejectActivation = true
do {
    try delegate.setActive(true)
    check(false, "恢复失败需要传回 SDK")
} catch {
    check((error as NSError).domain == "音频会话", "未传递系统错误")
}
delegate.trackConnectedCall(nil)
check(session.deactivations == [7, 3, 5, 8, 10], "恢复失败后没有归还会话")
if failures > 0 { exit(1) }
print("通话音频会话回归通过")
SWIFT
} | xcrun swift -module-cache-path "${TMPDIR:-/tmp}/zsl-call-swift-cache" -
