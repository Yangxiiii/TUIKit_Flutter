import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 安卓和 iOS 通话设备通道，只读取本机系统路由及会话内可选设备。
class CallAudioOutput {
  static const _channel = MethodChannel('tencent_calls_uikit');

  /// 系统面板切换及耳机插拔都会发出新的实际路由。
  static final changes = const EventChannel('tencent_calls_uikit/audio_outputs')
      .receiveBroadcastStream()
      .where((data) => data is Map)
      .map(
        (data) =>
            CallAudioOutput._fromMap(Map<Object?, Object?>.from(data as Map)),
      );

  /// 鸿蒙使用独立的原生展示通道，其余平台沿用 SDK 的开关。
  static bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// 返回系统实际选中的路由及当前仍可选的外设，标识只在本机使用。
  static Future<CallAudioOutput> read() async {
    final data = await _channel.invokeMapMethod<String, Object?>(
      'getCallAudioOutputs',
    );
    return CallAudioOutput._fromMap(data ?? const {});
  }

  /// 原生只传回可用设备与当前输出，未知字段不参与设备选择。
  factory CallAudioOutput._fromMap(Map<Object?, Object?> data) {
    final devices = <({String id, String label})>[];
    if (data['devices'] case final List<Object?> entries) {
      for (final entry in entries) {
        if (entry case {'id': final String id, 'label': final String label}) {
          devices.add((id: id, label: label));
        }
      }
    }
    return CallAudioOutput._(data['current'] as String?, devices);
  }

  /// 提交明确的目标设备。系统接受请求后仍需回读实际出音路由。
  static Future<void> select(String id) =>
      _channel.invokeMethod<void>('selectCallAudioOutput', id);

  /// 旧通话结束时释放本插件持有的系统设备选择。
  static Future<void> release() =>
      _channel.invokeMethod<void>('releaseCallAudioOutput');

  const CallAudioOutput._(this.current, this.devices);

  /// 系统回报的输出标识。iOS 无法枚举的外部输出为 external，无输出时为空。
  final String? current;

  /// 当前可选择的外设及其系统名称，内置设备保留在菜单主层。
  final List<({String id, String label})> devices;

  /// 会话重配期间只替换展示用的输出标识，设备列表仍使用当次系统回报。
  CallAudioOutput withCurrent(String id) => CallAudioOutput._(id, devices);
}
