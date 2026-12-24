import 'dart:async';
import 'dart:io';

import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_input/chat_media_sender.dart';
import 'package:tencent_chat_uikit/src/message_list/message_list_config.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/big_file_message.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/custom_message_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/file_message_widget.dart';

void main() {
  testWidgets('相册压缩时显示活动进度，未知大小不显示为零', (tester) async {
    final message = MessageInfo(
      msgID: 'album_preparing',
      status: MessageStatus.sending,
      messageType: MessageType.file,
      messagePayload: FileMessagePayload(fileName: '视频.mp4'),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: FileMessageWidget(
          message: message,
          isSelf: true,
          maxWidth: 300,
          config: const ChatMessageListConfig(),
        ),
      ),
    ));
    expect(find.text('视频.mp4'), findsOneWidget);
    expect(find.text('加载中…'), findsOneWidget);
    expect(find.text('0 B'), findsNothing);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      isNull,
    );
  });

  testWidgets('大文件与普通文件采用同一卡片尺寸，上传进度与失败文字互斥且不覆盖文件信息', (tester) async {
    const file = BigFileMessage(
        url: 'https://files.test/a', name: '长文件名称.pdf', size: 104857601);
    final message = MessageInfo(
        msgID: 'upload',
        status: MessageStatus.sending,
        messageType: MessageType.custom,
        messagePayload: CustomMessagePayload(customData: file.toCustomData()));
    Future<void> show(ChatFileTransferView view) =>
        tester.pumpWidget(MaterialApp(
            theme: AppThemeFactory.create(
                const AppNormalColorScheme(), Brightness.light),
            home: Scaffold(
                body: Center(
                    child: FileMessageWidget(
                        message: message,
                        isSelf: true,
                        maxWidth: 300,
                        bigFile: file,
                        config: ChatMessageListConfig(
                            fileTransfers: {'upload': view},
                            fileIconBuilder: (context, name) =>
                                const SizedBox(width: 44, height: 44)))))));
    await show(const ChatFileTransferView(progress: .5));
    expect(find.text(file.name), findsOneWidget);
    expect(find.text('100.0 MB'), findsOneWidget);
    expect(tester.getSize(find.byType(FileMessageWidget)), const Size(284, 68));
    expect(
        tester
            .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator))
            .value,
        .5);
    expect(find.text('发送失败'), findsNothing);
    message.status = MessageStatus.sendFail;
    await show(const ChatFileTransferView(failed: true));
    expect(find.text('发送失败'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await show(const ChatFileTransferView(failed: true, interrupted: true));
    expect(find.text('发送中断'), findsOneWidget);
    expect(find.text('发送失败'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('普通文件和直传独立显示速率，短暂停顿保留速率且续传重新采样', (tester) async {
    const mib = 1024 * 1024;
    final native = MessageInfo(
      msgID: 'native-upload',
      status: MessageStatus.sending,
      messageType: MessageType.file,
      messagePayload: FileMessagePayload(
          fileName: '普通.pdf', fileSize: 10 * mib, filePath: '/普通.pdf'),
      uploadMediaProgress: 10,
    );
    final direct = MessageInfo(
      msgID: 'direct-upload',
      status: MessageStatus.sending,
      messageType: MessageType.file,
      messagePayload:
          FileMessagePayload(fileName: '直传.pdf', fileSize: 120 * mib),
    );
    Future<void> show(double progress, int sent) => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(children: [
                FileMessageWidget(
                    message: native,
                    isSelf: true,
                    maxWidth: 284,
                    config: const ChatMessageListConfig()),
                FileMessageWidget(
                    message: direct,
                    isSelf: true,
                    maxWidth: 140,
                    config: ChatMessageListConfig(fileTransfers: {
                      direct.msgID: ChatFileTransferView(
                          progress: progress, uploadedBytes: sent),
                    })),
              ]),
            ),
          ),
        );
    Finder inCard(MessageInfo message, String text) => find.descendant(
        of: find.bySemanticsIdentifier('tim.fileMessage.open.${message.msgID}'),
        matching: find.text(text));

    await show(.2, 24 * mib);
    expect(find.textContaining('/s'), findsNothing);
    native.uploadMediaProgress = 20;
    await show(.3, 26 * mib);
    await tester.pump(const Duration(seconds: 1));
    expect(inCard(native, '· 1.00 MB/s'), findsOneWidget);
    expect(inCard(direct, '· 2.00 MB/s'), findsOneWidget);
    expect(inCard(direct, '120.0 MB'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 直传回退时从新任务取样，另一张卡片在三秒前仍保留最后速率。
    await show(0, 0);
    expect(inCard(direct, '· 2.00 MB/s'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(inCard(native, '· 1.00 MB/s'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(inCard(native, '· 1.00 MB/s'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(inCard(native, '· 1.00 MB/s'), findsNothing);
    expect(inCard(native, '· 0 MB/s'), findsOneWidget);
    expect(inCard(direct, '· 0 MB/s'), findsNothing);
    native.uploadMediaProgress = 30;
    await show(.1, 3 * mib);
    await tester.pump(const Duration(seconds: 1));
    expect(inCard(native, '· 0.25 MB/s'), findsOneWidget);

    native.status = MessageStatus.sendFail;
    await show(1, 120 * mib);
    expect(find.textContaining('/s'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('窄卡大字号仍以 MB/s 显示速率，并区分极慢传输与停滞', (tester) async {
    const samples = [
      (10_485, '<0.01 MB/s'),
      (10_486, '0.01 MB/s'),
      (512 * 1024, '0.50 MB/s'),
      (1_000_000, '0.95 MB/s'),
    ];
    for (final (rate, label) in samples) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: ChatFileCard(
              name: '文件.pdf',
              size: 120 * 1024 * 1024,
              maxWidth: 140,
              transferBytesPerSecond: rate,
            ),
          ),
        ),
      ));
      expect(find.text('· $label'), findsOneWidget);
      expect(find.text('120.0 MB'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('两条文件下载的字节速率互不干扰，完成、失败、重试和离页清空速率', (tester) async {
    const mib = 1024 * 1024;
    const remote = BigFileMessage(
        url: 'https://files.test/remote', name: '大文件.pdf', size: 120 * mib);
    final native = MessageInfo(
      msgID: 'native-download',
      messageType: MessageType.file,
      messagePayload:
          FileMessagePayload(fileName: '普通下载.pdf', fileSize: 8 * mib),
    );
    final direct = MessageInfo(msgID: 'remote-download');
    final progress = <String, ChatFileProgress>{};
    final completions = <String, Completer<String?>>{};
    final config =
        ChatMessageListConfig(fileCardDownloader: (message, file, notify) {
      expect(file, message == native ? isNull : same(remote));
      progress[message.msgID] = notify;
      return (completions[message.msgID] = Completer<String?>()).future;
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: Column(children: [
        FileMessageWidget(
            message: native, isSelf: false, maxWidth: 284, config: config),
        FileMessageWidget(
            message: direct,
            isSelf: true,
            maxWidth: 284,
            config: config,
            bigFile: remote),
      ])),
    ));
    final nativeCard =
        find.bySemanticsIdentifier('tim.fileMessage.open.${native.msgID}');
    final directCard =
        find.bySemanticsIdentifier('tim.fileMessage.open.${direct.msgID}');
    Finder inCard(Finder card, String text) =>
        find.descendant(of: card, matching: find.text(text));
    double? fraction(Finder card) => tester
        .widget<LinearProgressIndicator>(find.descendant(
            of: card, matching: find.byType(LinearProgressIndicator)))
        .value;
    await tester.tap(nativeCard);
    await tester.tap(directCard);
    await tester.pump();
    final nativeProgress = progress[native.msgID]!;
    final directProgress = progress[direct.msgID]!;
    nativeProgress(1, 0);
    await tester.pump();
    expect(fraction(nativeCard), isNull);
    nativeProgress(1 * mib, 8 * mib);
    directProgress(20 * mib, 120 * mib);
    nativeProgress(3 * mib, 8 * mib);
    directProgress(24 * mib, 120 * mib);
    await tester.pump(const Duration(seconds: 1));
    expect(fraction(nativeCard), 3 / 8);
    expect(fraction(directCard), 24 / 120);
    expect(inCard(nativeCard, '· 2.00 MB/s'), findsOneWidget);
    expect(inCard(directCard, '· 4.00 MB/s'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(inCard(nativeCard, '· 2.00 MB/s'), findsOneWidget);
    expect(inCard(directCard, '· 4.00 MB/s'), findsOneWidget);
    // 重复报告同一字节数不能把原生文件的停滞时间往后推。
    nativeProgress(3 * mib, 8 * mib);
    directProgress(26 * mib, 120 * mib);
    await tester.pump(const Duration(seconds: 1));
    expect(inCard(directCard, '· 1.00 MB/s'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(inCard(nativeCard, '· 0 MB/s'), findsOneWidget);
    expect(inCard(directCard, '· 1.00 MB/s'), findsOneWidget);
    nativeProgress(4 * mib, 8 * mib);
    await tester.pump(const Duration(seconds: 1));
    expect(inCard(nativeCard, '· 0.25 MB/s'), findsOneWidget);

    directProgress(120 * mib, 120 * mib);
    completions[native.msgID]!.completeError(StateError('断网'));
    await tester.pump();
    expect(fraction(directCard), 1);
    expect(find.textContaining('/s'), findsNothing);
    await tester.tap(nativeCard);
    await tester.pump();
    expect(progress[native.msgID], isNot(same(nativeProgress)));
    nativeProgress(6 * mib, 8 * mib);
    nativeProgress(7 * mib, 8 * mib);
    await tester.pump(const Duration(seconds: 1));
    expect(fraction(nativeCard), isNull);
    expect(find.textContaining('/s'), findsNothing);
    progress[native.msgID]!(mib, 8 * mib);
    await tester.pumpWidget(const SizedBox());
    progress[native.msgID]!(2 * mib, 8 * mib);
    completions[native.msgID]!.complete(null);
    completions[direct.msgID]!.complete(null);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('重进会话只接回原文件进度，重复点击不下载，完成后清除速率', (tester) async {
    final progress =
        ValueNotifier<ChatFileDownloadProgress?>((received: 0, total: 0));
    addTearDown(progress.dispose);
    double? fraction() => tester
        .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
        .value;
    var downloads = 0;
    final config = ChatMessageListConfig(
      activeFileDownload: (id) => id == 'active' ? progress : null,
      fileCardDownloader: (_, __, ___) async {
        downloads++;
        return null;
      },
    );
    Widget card(String id) => MaterialApp(
          home: Scaffold(
            body: FileMessageWidget(
              message: MessageInfo(
                msgID: id,
                messageType: MessageType.file,
                messagePayload: FileMessagePayload(fileName: '测试.bin'),
              ),
              isSelf: false,
              maxWidth: 284,
              config: config,
            ),
          ),
        );
    await tester.pumpWidget(card('active'));
    expect(fraction(), isNull);
    await tester.pumpWidget(const SizedBox());
    // 页面关闭期间到达的进度必须在重进首帧显示，不等下个分片。
    progress.value = (received: 1000000, total: 4000000);
    await tester.pumpWidget(card('active'));
    expect(fraction(), 0.25);
    await tester.tap(find.bySemanticsIdentifier('tim.fileMessage.open.active'));
    expect(downloads, 0);
    progress.value = (received: 2000000, total: 4000000);
    await tester.pump();
    expect(fraction(), 0.5);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('0.95 MB/s'), findsOneWidget);

    // 列表复用卡片时不能把上一条的状态带给其他消息。
    await tester.pumpWidget(card('other'));
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.pumpWidget(card('active'));
    expect(fraction(), 0.5);
    progress.value = (received: 4000000, total: 4000000);
    await tester.pump();
    expect(fraction(), 1);
    progress.value = null;
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining('MB/s'), findsNothing);
    expect(downloads, 0);
  });

  testWidgets('已有本地文件时不请求下载或展示速率', (tester) async {
    final directory = Directory.systemTemp.createTempSync('chat-rate-cache');
    addTearDown(() => directory.deleteSync(recursive: true));
    final cached = File('${directory.path}/缓存.pdf')
      ..writeAsStringSync('cached');
    final message = MessageInfo(
      msgID: 'cached-file',
      messageType: MessageType.file,
      messagePayload: FileMessagePayload(
          fileName: '缓存.pdf', fileSize: 6, filePath: cached.path),
    );
    var downloads = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: FileMessageWidget(
        message: message,
        isSelf: false,
        maxWidth: 284,
        config: ChatMessageListConfig(fileCardDownloader: (_, __, ___) async {
          downloads++;
          return null;
        }),
      )),
    ));
    final tap = tester
        .widget<GestureDetector>(find.descendant(
          of: find.bySemanticsIdentifier('tim.fileMessage.open.cached-file'),
          matching: find.byType(GestureDetector),
        ))
        .onTap!;
    // 等实际磁盘检查完成，不让测试的虚拟时钟提前耗尽进度条的等待时间。
    await tester.runAsync(tap as Future<void> Function());
    await tester.pump();
    expect(downloads, 0);
    expect(find.textContaining('/s'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('收发两侧的单个 WAV 图文附件采用独立文件卡片尺寸', (tester) async {
    const attachment = RichFileBlock(
        'https://files.test/voice.wav', '较长的录音文件名.wav', 119091, 'audio/wav');
    const content = RichContentMessage([attachment]);
    final message = MessageInfo(
      msgID: 'rich-wav',
      messageType: MessageType.custom,
      messagePayload: CustomMessagePayload(customData: content.toCustomData()),
    );
    const icon = SizedBox(key: ValueKey('wav-icon'), width: 44, height: 44);

    for (final isSelf in [false, true]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: CustomMessageWidget(
            message: message,
            isSelf: isSelf,
            maxWidth: 400,
            config: ChatMessageListConfig(
              fileIconBuilder: (_, name) =>
                  name == attachment.name ? icon : const SizedBox(),
            ),
          ),
        ),
      ));
      final card = find.byType(FileMessageWidget);
      expect(card, findsOneWidget);
      expect(tester.getSize(card), const Size(284, 68));
      expect(find.byKey(const ValueKey('wav-icon')), findsOneWidget);
      expect(tester.widget<Text>(find.text(attachment.name)).maxLines, 1);
      expect(find.text('116.3 KB'), findsOneWidget);
      expect(find.byIcon(Icons.attach_file), findsNothing);
    }
  });

  testWidgets('图文混排中的重复附件可各自定位并使用宿主文件下载', (tester) async {
    const attachment = RichFileBlock(
        'https://files.test/voice.wav', '录音.wav', 2048, 'audio/wav');
    const content = RichContentMessage([
      RichTextBlock('录音说明'),
      attachment,
      RichTextBlock('再次附上同一份录音'),
      attachment,
    ]);
    final message = MessageInfo(
      msgID: 'repeated-wav',
      messageType: MessageType.custom,
      messagePayload: CustomMessagePayload(customData: content.toCustomData()),
    );
    final download = Completer<String>();
    final requests = <BigFileMessage>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CustomMessageWidget(
          message: message,
          isSelf: false,
          maxWidth: 400,
          config: ChatMessageListConfig(fileDownloader: (file) {
            requests.add(file);
            return download.future;
          }),
        ),
      ),
    ));

    final cards = find.byType(FileMessageWidget);
    expect(cards, findsNWidgets(2));
    final identifiers = tester
        .widgetList<FileMessageWidget>(cards)
        .map((card) => card.attachment!.semanticsIdentifier)
        .toList();
    expect(identifiers.toSet(), hasLength(2));
    final second = find.bySemanticsIdentifier(identifiers.last);
    expect(second, findsOneWidget);
    await tester.tap(second);
    await tester.pump();
    expect(requests, hasLength(1));
    expect(requests.single.url, attachment.url);
    expect(requests.single.name, attachment.name);
    expect(requests.single.size, attachment.size);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    // 离开气泡后完成下载请求，避免测试调用系统文件打开能力。
    await tester.pumpWidget(const SizedBox());
    download.complete('');
    await tester.pump();
  });
}
