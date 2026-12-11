import 'package:atomic_x_core/atomicxcore.dart';

/// 断网时接收的本机失败消息。只在用户确认重发时调用发送入口。
final class OfflineFailedMessage extends MessageInfo {
  OfflineFailedMessage({
    required MessageInfo source,
    required String accountId,
    required Future<bool> Function(void Function() handOff) submit,
    required void Function(String id) onHandedOff,
  })  : _submit = submit,
        _onHandedOff = onHandedOff,
        super(
          msgID:
              'oa_offline_${DateTime.now().microsecondsSinceEpoch}_${_nextId++}',
          timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
          from: MessageSenderInfo(userID: accountId),
          isSentBySelf: true,
          status: MessageStatus.sendFail,
          messageType: source.messageType,
          messagePayload: source.messagePayload,
          quoteInfo: source.quoteInfo,
        );

  /// 同一个时钟刻度内提交多份附件，也分别保留失败气泡。
  static int _nextId = 0;

  /// 只有真实发送入口接管后才移除失败行，离线重发不生成新行。
  final Future<bool> Function(void Function() handOff) _submit;

  /// 通知当前页面移除已交接的本机行，不影响同会话的其他失败消息。
  final void Function(String id) _onHandedOff;

  /// 同一个失败气泡不能同时启动两次重发。
  bool _retrying = false;

  /// 用户确认重发后复用原消息内容，失败前未被接管时保留原行。
  Future<void> retry() async {
    if (_retrying) return;
    _retrying = true;
    try {
      var handedOff = false;
      void handOff() {
        if (handedOff) return;
        handedOff = true;
        _onHandedOff(msgID);
      }

      if (await _submit(handOff)) handOff();
    } finally {
      _retrying = false;
    }
  }
}
