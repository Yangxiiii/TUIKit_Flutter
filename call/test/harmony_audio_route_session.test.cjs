const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require('typescript');

test('群语音及临时多人语音接通使用听筒，同场快照保留后续手动外放', async () => {
  const source = fs.readFileSync(
    path.join(__dirname, '../ohos/src/main/ets/components/plugin/FlutterCallPresentation.ets'),
    'utf8',
  );
  const view = { router: 1, temporaryMulti: false };
  const routes = [];
  const modules = {
    '@tencentcloud/atomicxcore': {
      AudioRoute: { earpiece: 1, speakerphone: 2 },
      CallMediaType: { audio: 'audio', video: 'video' },
      CallParticipantStatus: { accept: 'accept' },
      DeviceStore: { shared: () => ({ setAudioRoute: (target) => routes.push(target) }) },
    },
    '../../state/ViewState': { ViewState: () => view },
  };
  const exports = {};
  const js = ts.transpile(source, { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 });
  vm.runInNewContext(js, { exports, require: (name) => modules[name] ?? {} });
  for (const [chatGroupId, inviteeIds, temporaryMulti, mediaType, expected] of [
    ['group', ['self'], false, 'audio', 1],
    ['', ['self', 'other'], false, 'audio', 1],
    ['', ['self'], true, 'audio', 1],
    ['group', ['self'], false, 'video', 2],
  ]) {
    const presentation = new exports.FlutterCallPresentation({ invokeMethod() {} }, {}, false);
    presentation.presentationId = '1';
    view.temporaryMulti = temporaryMulti;
    const state = {
      selfInfo: { id: 'self', status: 'accept' },
      activeCall: { callId: 'incoming', inviterId: 'peer', chatGroupId, inviteeIds, mediaType },
    };
    routes.length = 0;
    presentation.initializeFullViewMedia(state);
    presentation.initializeFullViewMedia(state);
    assert.deepEqual(routes, [expected]);

    // 放大通话页前已有手动选择时，接通阶段也保留该路由。
    presentation.initializedId = '';
    presentation.audioOutputSelected = true;
    presentation.initializeFullViewMedia(state);
    assert.deepEqual(routes, [expected]);
  }
});

test('视频路由会话只为同场创建一次，并在下一通前销毁', async () => {
  const source = fs.readFileSync(
    path.join(__dirname, '../ohos/src/main/ets/manager/AVSessionManager.ets'),
    'utf8',
  );
  const ops = [];
  const context = {
    getApplicationContext: () => ({
      on() {},
      off() {},
      getRunningProcessInformation: async () => [{ state: 0 }],
    }),
  };
  const modules = {
    '@ohos.multimedia.avsession': {
      async createAVSession(_, __, type) {
        ops.push(type);
        return {
          activate: async () => ops.push('activate'),
          deactivate: async () => {
            ops.push('deactivate');
            throw new Error('模拟通话结束时系统已停用会话');
          },
          destroy: async () => ops.push('destroy'),
        };
      },
    },
    '@ohos.multimedia.audio': { getAudioManager: () => ({ getSessionManager() {} }) },
    '@ohos.app.ability.appManager': { ProcessState: { STATE_BACKGROUND: 1 } },
  };
  const exports = {};
  const js = ts.transpile(source, {
    module: ts.ModuleKind.CommonJS,
    target: ts.ScriptTarget.ES2020,
    esModuleInterop: true,
  });
  vm.runInNewContext(js, {
    exports,
    require: (name) => modules[name] ?? {},
    getContext: () => context,
    console: { error() {} },
  });
  const manager = new exports.AVSessionManager();
  // 两次开始与结束都在首个系统会话完成前排队，复现加入回调和页面清理乱序。
  await Promise.all([
    manager.start('video_call'),
    manager.start('video_call'),
    manager.stop(),
    manager.start('voice_call'),
  ]);
  assert.deepEqual(ops, ['video_call', 'activate', 'deactivate', 'destroy', 'voice_call', 'activate']);
});

test('菜单切换系统输出，通话结束后恢复原有音频会话', async () => {
  const source = fs.readFileSync(
    path.join(__dirname, '../ohos/src/main/ets/components/plugin/FlutterCallPresentation.ets'),
    'utf8',
  );
  const speaker = 2;
  const earpiece = 1;
  const defaultDevice = 1000;
  const ops = [];
  const microphoneOps = [];
  let current = speaker;
  let external = false;
  let active = true;
  const session = {
    isAudioSessionActivated: () => active,
    setAudioSessionScene: (scene) => assert.equal(scene, 2),
    async activateAudioSession() {
      active = true;
      ops.push(['activate']);
    },
    getDefaultOutputDevice: () => current,
    async setDefaultOutputDevice(target) {
      ops.push(['system', target]);
      current = target;
    },
    async deactivateAudioSession() {
      active = false;
      ops.push(['deactivate']);
    },
  };
  const devices = {
    state: { currentAudioRoute: speaker, microphoneStatus: 'on' },
    closeLocalMicrophone() {
      microphoneOps.push('close');
      this.state.microphoneStatus = 'off';
    },
    async openLocalMicrophone() {
      microphoneOps.push('open');
      this.state.microphoneStatus = 'on';
    },
    // 模拟 SDK 接受调用，但其状态仍旧，只有系统 API 才改变实际输出。
    setAudioRoute: (target) => ops.push(['sdk', target]),
  };
  const call = { mediaType: 'audio' };
  const modules = {
    '@kit.AudioKit': {
      audio: {
        DeviceType: { EARPIECE: earpiece, SPEAKER: speaker, DEFAULT: defaultDevice },
        AudioSessionScene: { AUDIO_SESSION_SCENE_VOICE_COMMUNICATION: 2 },
        AudioConcurrencyMode: { CONCURRENCY_MIX_WITH_OTHERS: 1 },
        DeviceUsage: { CALL_OUTPUT_DEVICES: 2 },
        StreamUsage: { STREAM_USAGE_VOICE_COMMUNICATION: 2, STREAM_USAGE_VIDEO_COMMUNICATION: 17 },
        getAudioManager: () => ({
          getSessionManager: () => session,
          getRoutingManager: () => ({
            getAvailableDevices: () => external ? [{ deviceType: 7 }] : [],
            getPreferredOutputDeviceForRendererInfoSync: ({ usage }) => {
              assert.equal(usage, call.mediaType === 'audio' ? 2 : 17);
              return [{ deviceType: external ? 7 : current }];
            },
          }),
        }),
      },
    },
    '@tencentcloud/atomicxcore': {
      AudioRoute: { earpiece, speakerphone: speaker },
      CallMediaType: { audio: 'audio', video: 'video' },
      CallParticipantStatus: { accept: 'accept', waiting: 'waiting', none: 'none' },
      CallStore: { shared: () => ({ state: { activeCall: call, selfInfo: { status: 'accept' } } }) },
      DeviceStatus: { on: 'on' },
      DeviceStore: { shared: () => devices },
    },
    '../../common/utils/Logger': { Logger: { info() {}, warn() {} } },
    '../../common/utils/Permission': { Permission: { hasPermission: async () => true } },
    '../../state/ViewState': { CallRoute: { none: 0, fullView: 1 }, ViewState: () => ({ router: 1 }) },
  };
  const exports = {};
  const js = ts.transpile(source, { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 });
  vm.runInNewContext(js, { exports, require: (name) => modules[name] ?? {} });

  const presentation = new exports.FlutterCallPresentation({ invokeMethod() {} }, {}, false);
  presentation.presentationId = '1';
  await presentation.action('1', 'selectEarpiece');
  assert.deepEqual(ops, [['sdk', earpiece], ['system', earpiece]]);
  assert.equal(presentation.audioOutputs('1').get('current'), 'earpiece');
  assert.equal(presentation.isSpeakerActive('audio'), false);

  // 本端关闭和重开采集后，输出仍从系统听筒读取，麦克风动作不提交路由。
  await presentation.action('1', 'microphone');
  await presentation.action('1', 'microphone');
  assert.deepEqual(microphoneOps, ['close', 'open']);
  assert.deepEqual(ops, [['sdk', earpiece], ['system', earpiece]]);
  assert.equal(presentation.isSpeakerActive('audio'), false);

  call.mediaType = 'video';
  external = true;
  await assert.rejects(presentation.action('1', 'selectSpeaker'), /正在使用外接音频设备/);
  assert.equal(presentation.audioOutputs('1').get('current'), 'external');

  // 旧菜单可能在通话结束时才派发点击，清理仍须恢复原默认输出。
  external = false;
  const late = presentation.action('1', 'selectEarpiece');
  presentation.present(0);
  await late;
  await presentation.audioOutputTransition;
  assert.deepEqual(ops.slice(2), [['sdk', speaker], ['system', speaker], ['system', speaker]]);
  assert.equal(active, true);

  // 下一场没有预先激活的音频会话，退出后必须清除默认设备并停用本场会话。
  active = false;
  ops.length = 0;
  presentation.presentationId = '2';
  await presentation.action('2', 'selectEarpiece');
  presentation.present(0);
  await presentation.audioOutputTransition;
  assert.deepEqual(ops, [
    ['activate'], ['sdk', earpiece], ['system', earpiece], ['system', defaultDevice], ['deactivate'],
  ]);
});
