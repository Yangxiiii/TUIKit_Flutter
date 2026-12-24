const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require('typescript');

const file = path.join(__dirname, '../ohos/src/main/ets/feature/IncomingNotificationFeature.ets');
const js = ts.transpile(fs.readFileSync(file, 'utf8'), {
  module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020,
});

/** 使用真实通知构造逻辑，记录交给鸿蒙的请求和撤回操作。 */
function createIncoming({ url, background = true, responseCode = 200, decode } = {}) {
  const posted = [];
  const cancelled = [];
  const state = {
    activeCall: { callId: 'incoming', inviterId: 'peer', mediaType: 0 },
    selfInfo: { status: 1 },
    allParticipants: [{ id: 'peer', avatarURL: url }],
  };
  const modules = {
    '@kit.AbilityKit': { wantAgent: {
      OperationType: { START_ABILITY: 1 }, WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 },
      getWantAgent: async info => info.wants[0].parameters,
    } },
    '@kit.NotificationKit': { notificationManager: {
      SlotType: { SOCIAL_COMMUNICATION: 1 }, ContentType: { NOTIFICATION_CONTENT_BASIC_TEXT: 0 },
      async publish(request) { posted.push(request); },
      async cancel(id) { cancelled.push(id); },
    } },
    '@kit.NetworkKit': { http: { RequestMethod: { GET: 1 }, ResponseCode: { OK: 200 },
      createHttp: () => ({ request: async () => ({ responseCode }), destroy() {} }),
    } },
    '@kit.ImageKit': { image: { createImageSource: () => ({ createPixelMap: decode, release() {} }) } },
    '@tencentcloud/atomicxcore': {
      CallStore: { shared: () => ({ state }) }, CallMediaType: { video: 1 }, CallParticipantStatus: { waiting: 1 },
    },
    '../common/Localized': { TUICallKitLocalize: key => key },
    '../common/utils/Logger': { Logger: { info() {}, warn() {} } },
    '../manager/UserManager': { UserManager: { getUserDisplayName: () => '' } },
    './AppStateObserver': { AppStateObserver: () => ({ isBackground: () => background }) },
  };
  const exports = {};
  vm.runInNewContext(js, { exports, require: name => modules[name] });
  const feature = exports.IncomingNotificationFeature.shared();
  feature.init({ abilityInfo: { bundleName: 'app', name: 'EntryAbility' } });
  return { feature, posted, cancelled };
}

test('后台来电缺少头像、下载或解码失败时省略大图标，保留接听拒绝和撤回', async () => {
  const url = 'https://example.invalid/avatar';
  for (const options of [{}, { url: '' }, { url, responseCode: 404 },
    { url, decode: async () => ({ getPixelBytesNumber: () => 192 * 1024 + 1, release: async () => {} }) },
    { url, decode: async () => { throw new Error('解码失败'); } }]) {
    const { feature, posted, cancelled } = createIncoming(options);
    await feature.publish();
    assert.equal(posted.length, 1);
    // 鸿蒙会校验显式传入的 undefined，必须断言字段本身不存在。
    assert.equal(Object.hasOwn(posted[0], 'largeIcon'), false);
    const buttons = Array.from(posted[0].actionButtons, button => button.wantAgent);
    assert.deepEqual(buttons.map(item => item.callkitAction), ['reject', 'accept']);
    assert.ok(buttons.every(item => item.callkitCallId === 'incoming'));
    await feature.cancel();
    assert.deepEqual(cancelled, [posted[0].id]);
  }
});

test('有效头像仍随后台通知发布，前台和已取消的邀请不发布', async () => {
  const avatar = { getPixelBytesNumber: () => 65536, release: async () => {} };
  const options = { url: 'https://example.invalid/avatar', decode: async () => avatar };
  const active = createIncoming(options);
  await active.feature.publish();
  assert.equal(active.posted[0].largeIcon, avatar);
  const foreground = createIncoming({ background: false });
  await foreground.feature.publish();
  assert.equal(foreground.posted.length, 0);
  const ended = createIncoming(options);
  const preparing = ended.feature.publish();
  await ended.feature.cancel();
  await preparing;
  assert.equal(ended.posted.length, 0);
});
