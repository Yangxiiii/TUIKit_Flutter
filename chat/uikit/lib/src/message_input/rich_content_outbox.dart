part of 'pending_rich_content_message.dart';

/// 会话列表和回复详情共用的内存发送任务。只保存当前账号尚未完成的图文，不持久化本地路径。
final class RichContentOutbox extends ChangeNotifier {
  RichContentOutbox._();

  /// 首次提交开始监听账号，所有任务结束后解除监听。
  static final _instance = RichContentOutbox._();

  /// 列表按当前账号、会话及原文重新取值，不对外暴露可修改的任务集合。
  static Listenable get changes => _instance;

  /// 以提交顺序保存，重试同一标识时不移动原气泡。
  final _tasks = <String, PendingRichContentMessage>{};

  /// 按从新到旧的顺序返回未完成消息。主列表在 SDK 接管后展示真实行，
  /// 回复详情没有 SDK 列表，仍需保留本地行直到成功回执到达。
  static List<MessageInfo> messages({
    required String accountId,
    required String conversationID,
    String? sourceId,
  }) =>
      List.unmodifiable(_instance._tasks.values
          .where((task) =>
              task._accountID == accountId &&
              task._conversationID == conversationID &&
              (sourceId == null
                  ? task.sdkMessageId == null
                  : task.message.quoteInfo?.msgID == sourceId))
          .map((task) => task.message)
          .toList()
          .reversed);

  /// 真实消息可能先于发送成功回调进入列表，按此次交接的标识去重。
  static String? sdkMessageId(MessageInfo message) {
    final task = message.messagePayload;
    return task is PendingRichContentMessage ? task.sdkMessageId : null;
  }

  /// SDK 已接管后从真实失败行找回原任务，重发仍使用原引用和已上传的地址。
  static PendingRichContentMessage? submittedTask(
      String conversationID, String id) {
    if (id.isEmpty) return null;
    final account = LoginStore.shared.loginState.loginUserInfo?.userID ?? '';
    return _instance._tasks.values
        .where((task) =>
            task._accountID == account &&
            task._conversationID == conversationID &&
            task.sdkMessageId == id)
        .firstOrNull;
  }

  /// 发送超时后成功结果可能通过 SDK 的消息更新到达。只对账同账号、
  /// 同会话的失败行，避免正常上传和其他会话的刷新互相影响。
  static void reconcile({
    required String accountId,
    required String conversationID,
    required Iterable<MessageInfo> messages,
  }) {
    final failed = {
      for (final task in _instance._tasks.values)
        if (task._accountID == accountId &&
            task._conversationID == conversationID &&
            task.message.status == MessageStatus.sendFail &&
            task.sdkMessageId != null)
          task.sdkMessageId!: task,
    };
    if (failed.isEmpty) return;
    for (final item in messages) {
      final task = failed[item.msgID];
      if (task != null &&
          item.isSentBySelf &&
          item.status == MessageStatus.sendSuccess) {
        // 列表正在合并窗口，等这一轮处理完成后再通知详情移除旧行。
        scheduleMicrotask(() => task.confirmSubmitted(item.msgID));
      }
    }
  }

  void _publish(PendingRichContentMessage task) {
    if (_tasks.isEmpty) LoginStore.shared.addListener(_checkSession);
    _tasks[task.message.msgID] = task;
    notifyListeners();
  }

  void _finish(PendingRichContentMessage task) {
    if (_tasks.remove(task.message.msgID) == null) return;
    if (_tasks.isEmpty) LoginStore.shared.removeListener(_checkSession);
    notifyListeners();
  }

  /// 切号后即使原账号再次登录，也不能继续此前仍在等待上传的任务。
  void _checkSession() {
    final account = LoginStore.shared.loginState.loginUserInfo?.userID ?? '';
    final previous = _tasks.length;
    _tasks.removeWhere((_, task) {
      if (account == task._accountID) return false;
      task._expired = true;
      return true;
    });
    if (_tasks.isEmpty) LoginStore.shared.removeListener(_checkSession);
    if (_tasks.length != previous) notifyListeners();
  }
}
