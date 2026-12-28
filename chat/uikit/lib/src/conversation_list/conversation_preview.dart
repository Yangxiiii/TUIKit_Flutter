import 'package:atomic_x_core/atomicxcore.dart'
    show AudioMessagePayload, MessagePayload;

/// 将会话及搜索摘要中的换行替换为空格，保留链接和消息原文。
String singleLineConversationPreview(String text) =>
    text.replaceAll(RegExp(r'\r\n|\r|\n'), ' ');

/// 文件摘要直接拼接原始文件名，旧记录缺少名称时只显示本地化标签。
String fileConversationPreview(String label, String? fileName) =>
    '$label${singleLineConversationPreview(fileName ?? '').trim()}';

/// 仅识别历史语音占位及其可选署名，调用方必须另行核对原消息类型。
bool isVoicePreviewPlaceholder(String text) => const ['[语音]', '[Voice]'].any(
    (tag) => text == tag || text.endsWith('：$tag') || text.endsWith(': $tag'));

/// 摘要使用实际秒数。旧记录或 SDK 缺失时长时可能返回空值或零，保留原标签。
String voiceConversationPreview(String label, int? durationSeconds) =>
    durationSeconds == null || durationSeconds <= 0
        ? label
        : '$label $durationSeconds″';

/// 会话、引用、转发及推送共用同一语音载荷，离线快照可能没有正文。
String voicePayloadPreview(String label, MessagePayload? payload) =>
    voiceConversationPreview(
        label, payload is AudioMessagePayload ? payload.audioDuration : null);
