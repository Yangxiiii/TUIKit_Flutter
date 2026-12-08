import 'package:tuikit_atomic_x/base_component/base_component.dart'
    show AppChatLocalizedText, AppLocalizedText;

/// 将通话 SDK 的状态与错误转换为呼叫入口使用的失败分类和提示。
class ErrorParser {
  /// SDK 发起回包的 101008 表示账号已有通话，旧桥接也可能只转发错误消息。
  static bool isCallStartBusy(int? code, String? message) =>
      code == -1203 ||
      code == -1204 ||
      code == 101008 ||
      switch (message?.trim().toLowerCase()) {
        'can not start call, already in call' ||
        'the call status from the im server is not idle' ||
        'already in an active call' ||
        'already in calling state' => true,
        _ => false,
      };

  /// 将已知错误码转换为当前语言的通话提示。
  static String? getErrorMessage(int errorCode, AppLocalizedText? l10n) {
    if (l10n == null) return null;
    switch (errorCode) {
      case -1001:
        return l10n.callFeatureRequiresAudioVideoCallingPackage;
      case -1002:
        return l10n.callCurrentPackageDoesNotSupportFeature;
      case -1101:
        return l10n.callMicrophoneOrCameraPermissionNotEnabled;
      case -1316:
        return l10n.callCameraOccupiedBySystemCall;
      case -1319:
        return l10n.callMicrophoneOccupiedBySystemCall;
      case -1203:
        return l10n.callCurrentlyOnCallCannotInitiateAnother;
      case -1201:
        return l10n.callFailedToInitiateCallCheckLoginStatus;
      case -3301:
        return l10n.callFailedToInitiateOrJoinCall;
      case 101010:
        return l10n.callCurrentCallSupportsMax9Participants;
      case 101002:
        return l10n.callInviteUserErrorOrInvalidCallParameters;
    }
    return null;
  }
}
