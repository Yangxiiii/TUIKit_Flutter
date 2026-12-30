library tencent_chat_uikit;

export 'package:tuikit_atomic_x/atomicx.dart';

export 'src/common/language/index.dart';
export 'src/ai/ai_media_process_manager.dart';
export 'src/ai/tts/tts_playback_helper.dart';
export 'src/ai/tts/voice_item.dart';
export 'src/ai/tts/voice_message_config.dart';
export 'src/audio_player/audio_player.dart';
export 'src/audio_recoder/audio_recorder.dart';
export 'src/chat_setting/chat_setting.dart';
export 'src/chat_setting/widgets/setting_widgets.dart';
export 'src/contact_list/contact_list.dart';
export 'src/contact_list/pages/start_c2c_chat.dart';
export 'src/contact_list/pages/start_group_chat.dart';
export 'src/conversation_list/conversation_list.dart';
export 'src/conversation_list/conversation_preview.dart';
export 'src/conversation_list/conversation_push_preview.dart';
export 'src/conversation_list/rich_content_preview.dart'
    show
        RichContentPreviewLabels,
        richContentConversationPreview,
        richContentConversationSummary,
        richContentPreviewLabels;
export 'src/emoji_picker/emoji_manager.dart';
export 'src/emoji_picker/emoji_picker_model.dart' show EmojiPickerModelItem;
export 'src/emoji_picker/emoji_picker.dart';
export 'src/file_picker/file_picker.dart';
export 'src/file_picker/file_open_cache.dart' show prepareFileForOpen;
export 'src/image_picker/image_picker.dart';
export 'src/image_viewer/image_element.dart';
export 'src/image_viewer/image_viewer_widget.dart';
export 'src/message_list/utils/rich_content_media_viewer.dart'
    show showRichContentMediaViewer;
export 'src/video_player/video_player.dart' show canPlayLocalVideo;
export 'src/message_input/message_input.dart';
export 'src/message_input/pending_rich_content_message.dart'
    show RichContentOutbox;
export 'src/message_input/widget/rich_content_send_status.dart'
    show RichContentSendStatus;
export 'src/message_input/widget/call_selection_sheet.dart';
export 'src/message_input/message_text.dart'
    show messageTextByteCount, messageTextByteLimit;
export 'src/message_input/chat_media_sender.dart';
export 'src/message_input/chat_send_timeout.dart';
export 'src/message_input/mention/message_mentions.dart'
    show hasDirectCloudMention;
export 'src/message_list/utils/announcement_html.dart'
    show AnnouncementDocument, parseAnnouncementHtml;
export 'src/message_list/utils/big_file_message.dart';
export 'src/message_list/utils/call_ui_extension.dart'
    show queryHasActiveGroupCall;
export 'src/message_list/utils/chat_message_visibility.dart'
    show ChatMessageVisibility;
export 'src/message_list/utils/calling_message_data_provider.dart'
    show
        CallingMessageDataProvider,
        CallMessageDeviceState,
        OutgoingMultiCallAcceptance,
        LocalGroupCallBanner,
        DirectCallRinging,
        DirectCallPreview,
        DirectCallDeviceResult,
        DirectCallHandoff;
export 'src/message_list/utils/group_announcement_message.dart';
export 'src/message_list/widgets/message_types/group_announcement_message_card.dart'
    show GroupAnnouncementSummary;
export 'src/message_list/utils/group_call_control_message.dart';
export 'src/message_list/utils/group_call_record_message.dart'
    show GroupCallRecordMessage;
export 'src/message_list/utils/oa_sticker_message.dart';
export 'src/message_list/utils/oa_announcement_message.dart';
export 'src/message_list/widgets/message_types/oa_announcement_message_card.dart'
    show OaAnnouncementAvatar;
export 'src/message_list/utils/rich_content_message.dart'
    show RichContentMessage, RichContentBlock, RichImageBlock, RichFileBlock;
export 'src/message_list/widgets/message_types/custom_message_widget.dart'
    show RichContentBody;
export 'src/message_list/utils/message_utils.dart' show MessageUtil;
export 'src/message_list/message_list.dart';
export 'src/message_list/chat_link_preview.dart';
export 'src/message_list/utils/message_viewport_anchor.dart'
    show MessageViewportSnapshot, createMessageViewportSnapshot;
export 'src/third_party/scrollable_positioned_list/scrollable_positioned_list.dart'
    show ScrollablePositionedList;
export 'src/message_list/widgets/merged_message_detail_page.dart'
    show ChatRecordPreviewLayout, MergedMessageDetailPage;
export 'src/message_list/widgets/forward/forward_sheet_back_gesture.dart'
    show ChatForwardSheetBackGesture;
export 'src/navigation/chat_uikit_navigation.dart';
export 'src/navigation/chat_entry_trace.dart';
export 'src/pages/chat_page.dart';
export 'src/search/search_page.dart';
export 'src/pages/contacts_page.dart';
export 'src/pages/conversations_page.dart';
export 'src/user_picker/user_picker.dart';
export 'src/video_picker/video_picker.dart';
export 'src/video_recorder/video_recorder.dart';
export 'src/widgets/az_ordered_list.dart';
export 'src/message_list/message_edit_config.dart';
export 'src/message_list/message_recall_config.dart'
    hide chatGroupRecallPresentation;
export 'src/message_list/message_reply_config.dart';
export 'src/message_list/widgets/message_reply_count.dart';
export 'src/message_list/message_sticky_config.dart';
export 'src/message_list/utils/sticky_message_event.dart';
export 'src/message_list/utils/conversation_notice.dart'
    show ConversationNotice;
export 'src/message_list/widgets/message_types/oa_sticker_view.dart';
export 'src/message_list/widgets/message_types/image_message_widget.dart';
// 系统分享仅复用文件信息外观，下载、打开和消息状态仍由消息列表管理。
export 'src/message_list/widgets/message_types/file_message_widget.dart'
    show ChatFileCard;
export 'src/message_list/widgets/message_types/system_message_widget.dart'
    show chatSystemMessageTextStyle;

export 'src/message_input/src/chat_special_text_span_builder.dart'
    show ChatSpecialTextSpanBuilder;
export 'src/third_party/extended_text/extended_text.dart' show ExtendedText;

// 群设置由宿主定制，邀请入口仍复用 UIKit。
export 'src/chat_setting/pages/group_add_member.dart' show GroupAddMember;
export 'src/third_party/lpinyin/lpinyin.dart' show PinyinHelper;

export 'src/chat_display_name.dart';
