const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('typescript');

// 加载实际编辑历史、画布和渲染器，使用替身记录相册文件和离屏绘制。
function editing() {
  const calls = [];
  const canvas = {
    font: '',
    measureText(text) { return { width: Array.from(text).length * parseFloat(this.font) / 2 }; },
    save() {}, restore() {}, beginPath() {}, rect() {}, clip() {}, clearRect() {}, roundRect() {},
    translate(x, y) { calls.push(['translate', x, y]); },
    rotate(value) { calls.push(['rotate', value]); },
    fill() { calls.push(['fill', this.fillStyle]); },
    fillText(text, x, y) { calls.push(['text', text, x, y, this.fillStyle]); },
    drawImage() {},
    getPixelMap() { return { release: async () => {} }; },
  };
  const modules = {
    '@kit.ArkUI': { LengthMetricsUnit: { PX: 1 } },
    '@kit.ArkTS': { util: { generateRandomUUID: () => 'edited' } },
    '@kit.CoreFileKit': { fileIo: {
      OpenMode: { CREATE: 1, WRITE_ONLY: 2 },
      open: async file => { calls.push(['file', file]); return { fd: 9 }; },
      close: async () => {},
      unlink: async () => {},
    } },
    '@kit.ImageKit': { image: {
      createImagePacker: () => ({ packToFile: async () => {}, release: async () => {} }),
    } },
  };
  for (const name of ['AlbumImageRenderer', 'AlbumImageEditGeometry', 'AlbumImageEditSession', 'AlbumImageEditCanvas']) {
    const source = fs.readFileSync(path.join(__dirname, '../src/main/ets/albumpicker', name + '.ets'), 'utf8');
    const { outputText } = ts.transpileModule(source, {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
    });
    const exports = {};
    vm.runInNewContext(outputText, {
      exports,
      require: module => modules[module],
      OffscreenCanvas: class {
        constructor(width, height) { calls.push(['output', width, height]); }
        getContext() { return canvas; }
      },
      RenderingContextSettings: class {},
    });
    modules['./' + name] = exports;
  }
  const renderer = modules['./AlbumImageRenderer'].AlbumImageRenderer;
  const geometry = modules['./AlbumImageEditGeometry'].AlbumImageEditGeometry;
  const preview = modules['./AlbumImageEditCanvas'].AlbumImageEditCanvas;
  const session = new modules['./AlbumImageEditSession'].AlbumImageEditSession();
  session.resize(200, 100, 400, 200);
  return { calls, canvas, renderer, geometry, preview, session };
}

test('文字插入、重编、删除可撤销，空白与未改动的草稿不入栈', () => {
  const { session } = editing();
  session.confirmText('  ', '#F44336', false, -1);
  assert.equal(session.canUndo(), false);
  session.confirmText('第一行\n第二行', '#F44336', false, -1);
  assert.equal(session.current.texts[0].text, '第一行\n第二行');
  session.confirmText('第一行\n第二行', '#F44336', false, 0);
  session.undoEdit();
  assert.equal(session.current.texts.length, 0);
  session.redoEdit();
  session.confirmText('重编', '#FFFFFF', true, 0);
  assert.equal(session.current.texts[0].background, true);
  assert.equal(session.current.texts[0].center.x, 0.5);
  session.deleteText(0);
  assert.equal(session.current.texts.length, 0);
  session.undoEdit();
  assert.equal(session.current.texts[0].text, '重编');
});

test('轻点返回当前图层，拖动预览只在抬起时保存，取消后位置不变', () => {
  const { preview, canvas, session } = editing();
  session.confirmText('拖动', '#F44336', false, -1);
  const start = { x: 100, y: 50 };
  const index = preview.hitText(canvas, session, start);
  assert.equal(index, 0);
  session.beginTextDrag(index, start);
  assert.equal(session.endTextDrag(false), 0);
  session.beginTextDrag(index, start);
  assert.equal(session.moveText({ x: 125, y: 50 }), true);
  assert.equal(session.current.texts[0].center.x, 0.5);
  assert.equal(session.texts()[0].center.x, 0.625);
  session.endTextDrag(true);
  assert.equal(session.texts()[0].center.x, 0.5);
  session.beginTextDrag(index, start);
  session.moveText({ x: 125, y: 50 });
  session.endTextDrag(false);
  assert.equal(session.current.texts[0].center.x, 0.625);
  session.undoEdit();
  assert.equal(session.current.texts[0].center.x, 0.5);
});

test('旋转裁剪后的 PNG 保留多行文字及底色，输出独立文件', async () => {
  const { calls, canvas, session, geometry, renderer, preview } = editing();
  session.confirmText('红色文字\n第二行', '#F44336', true, -1);
  session.beginCrop();
  session.rotateCrop();
  session.draftCrop = { x: 0, y: 0.25, width: 1, height: 0.5 };
  session.endCrop(true);
  const edit = session.current;
  const bitmap = { getImageInfo: async () => ({ size: { width: 400, height: 200 } }) };
  preview.paint(canvas, bitmap, session, 200, 100);
  const drawn = () => calls.filter(call => call[0] === 'text').map(call => [call[1], call[4]]);
  assert.deepEqual(drawn(), [['红色文字', '#FFFFFF'], ['第二行', '#FFFFFF']]);
  calls.length = 0;
  const output = await renderer.save(bitmap, geometry.sourceCrop(edit.crop, edit.turns),
    edit.strokes, '/cache', edit.turns, edit.texts);
  assert.deepEqual(calls.find(call => call[0] === 'output'), ['output', 200, 200]);
  assert.deepEqual(calls.find(call => call[0] === 'rotate'), ['rotate', Math.PI / 2]);
  assert.ok(calls.some(call => call[0] === 'fill' && call[1] === '#F44336'));
  assert.deepEqual(drawn(), [['红色文字', '#FFFFFF'], ['第二行', '#FFFFFF']]);
  assert.equal(output, '/cache/album_edit_edited.png');
});

test('相册和预览首笔为红色，换为蓝色再撤销保留红色首笔', () => {
  // 只执行组件色表和挂载逻辑，跳过需要 ArkUI 运行时的界面与文件读取。
  const source = fs.readFileSync(path.join(__dirname, '../src/main/ets/albumpicker/AlbumImageEditor.ets'), 'utf8');
  const palette = source.slice(source.indexOf('const RED_PEN'), source.indexOf('const TOOLBAR_ICON_FILTER'));
  const mount = source.slice(source.indexOf('aboutToAppear()'), source.indexOf('aboutToDisappear()'));
  const { outputText } = ts.transpileModule(`${palette}
    class Editor { load() {} ${mount} }
    const editor = new Editor();
    editor.aboutToAppear();
    ({ editor, colors: PEN_COLORS.map(item => item.value) });
  `, { compilerOptions: { target: ts.ScriptTarget.ES2020 } });
  const { editor, colors } = vm.runInNewContext(outputText);
  assert.deepEqual([...colors], [
    '#F44336', '#FFFFFF', '#171717', '#FF9800', '#FDD835', '#29BA68',
    '#2DD4CF', '#287AF1', '#864DE3', '#EA5DA8', '#969696',
  ]);
  assert.equal(editor.penColor, colors[0]);

  const { session } = editing();
  for (const color of [editor.penColor, '#287AF1']) {
    editor.penColor = color;
    session.touchDown({ x: 50, y: 50 }, true, false, editor.penColor);
    session.touchMove({ x: 80, y: 50 });
    session.touchEnd(false);
  }
  assert.equal(session.strokes()[1].color, '#287AF1');
  session.undoEdit();
  assert.equal(session.strokes().length, 1);
  assert.equal(session.strokes()[0].color, '#F44336');
  editor.aboutToAppear();
  assert.equal(editor.penColor, '#F44336');
});
