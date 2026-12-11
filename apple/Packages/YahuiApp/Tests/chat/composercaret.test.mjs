// node --test apple/Packages/YahuiApp/Tests/chat/composercaret.test.mjs
// The Mac composer's caret stood above the text on every line after the first. WebKit draws a line's
// caret from the bottom of the text of the line above to the bottom of this line's text; the line height
// (13px × 1.45) left space between the two, and the caret took it. A line is now the font's own line
// (`normal`) at every text size the chat offers (70–200 %; a fixed 16px is the font's line at some of them
// only), Latin and CJK; autosize counts in the line as laid out, and the rows (`--mc-line`) too. One line,
// the placeholder and the controls keep their places; touch keeps its own line height and padding.
// The Mac's checks need the Mac's system font (elsewhere `-apple-system` is another font, of another height).
// A text size here is the page's zoom (the Mac's page zoom sets the font the same way); boxes are measured
// in zoomed px and converted.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, load, longConversation, skip, skipWebKit} from './pagekit.mjs';

const SEND = {mode: 'send', canSend: true, sendReason: null};
const notMac = process.platform === 'darwin' ? false : 'the Mac\'s system font is not on this machine';
const STEPS = [70, 80, 90, 100, 110, 120, 130, 140, 150, 160, 170, 180, 190, 200];

async function setUp(engine, {width = 700, touch = false} = {}) {
  const t = await openPage({engine, width, height: 700});
  if (touch) await t.page.evaluate(() => { document.documentElement.dataset.input = 'touch'; });
  const c = longConversation(2);
  c.info = {settings: [{category: 'model', value: 'gpt-5.5'}, {category: 'effort', value: 'high'}],
    context: {used_tokens: 50000, window_tokens: 200000}};
  c.capabilities = {available: ['prompt.submit', 'setting.set'], unavailable: {}};
  await load(t.page, c);
  await t.page.evaluate(c => yahuiChat.setComposer(c), SEND);
  await t.frame();
  return t;
}

// The composer holding `text`, in CSS px: its font's own line (`normal`, from a line in the same font), the
// text's own height (the textarea's content with no height set), the box's and the textarea's heights, the
// line the rows count in (`--mc-line`), the first line's text box and the controls' middle (from the box's top).
async function measure(t, text) {
  await t.page.fill('#composer-input', text);
  await t.frame();
  await t.frame();
  return t.page.locator('#composer-input').evaluate((el, lines) => {
    const cs = getComputedStyle(el), box = el.closest('#composer'), b = box.getBoundingClientRect(), r = el.getBoundingClientRect();
    const unit = document.createElement('div'), probe = document.createElement('div');
    unit.style.cssText = 'position:absolute;left:-100000px;top:0;width:100px;height:100px';
    probe.style.cssText = 'position:absolute;left:-100000px;top:0;white-space:nowrap;line-height:normal';
    for (const p of ['fontFamily', 'fontSize', 'fontWeight', 'fontStyle']) probe.style[p] = cs[p];
    probe.textContent = 'Hg';
    document.body.append(unit, probe);
    const s = unit.getBoundingClientRect().height / 100, normal = probe.getBoundingClientRect().height / s;
    unit.remove(); probe.remove();
    const height = el.style.height;
    el.style.height = '0px';
    const content = el.scrollHeight;
    el.style.height = height;
    const k = box.querySelector('.mc-ctl').getBoundingClientRect();
    const pt = parseFloat(cs.paddingTop), pb = parseFloat(cs.paddingBottom), pitch = (content - pt - pb) / lines;
    return {normal, content, pitch, pt, pb, lh: parseFloat(cs.lineHeight), line: parseFloat(box.style.getPropertyValue('--mc-line')),
      taH: r.height / s, boxH: b.height / s, below: box.classList.contains('below'), multi: box.classList.contains('multi'),
      textTop: (r.top - b.top) / s + pt + (pitch - normal) / 2, ctlMid: ((k.top + k.bottom) / 2 - b.top) / s};
  }, text.split('\n').length);
}

const TEXTS = {
  'one line': 'Fix the tests',
  'three lines': 'Fix the tests\nthen the build\nand the docs',
  'three lines, CJK': '修复测试\n然后是构建\n最后是文档',
  'three lines, mixed': 'Fix 测试\n然后 build\nand 文档',
  'an empty last line': 'Fix the tests\nthen the build\n',
};
const NINE = Array.from({length: 9}, (_, i) => `Line ${i + 1} of the message`).join('\n');
const NINE_CJK = Array.from({length: 9}, (_, i) => `第${i + 1}行的文字`).join('\n');

async function mac(engine) {
  const t = await setUp(engine, {width: 1400});
  try {
    for (const step of STEPS) {
      await t.page.evaluate(z => { document.documentElement.style.zoom = String(z); }, step / 100);
      await t.frame();
      await t.frame();
      const one = await measure(t, 'Fix the tests'), nine = await measure(t, NINE), cjk = await measure(t, NINE_CJK), two = await measure(t, 'Fix the tests\nok');
      const msg = `${step}%: ${JSON.stringify({one, nine, cjk, two})}`;
      // Every line as tall as the font's own line, so the caret is the text's height on each.
      const pitch = (nine.content - one.content) / 8, pitchCjk = (cjk.content - one.content) / 8;
      assert.ok(Math.abs(pitch - one.normal) < 0.2, `a line is the font's line ${msg}`);
      assert.ok(Math.abs(pitchCjk - one.normal) < 0.2, `a CJK line too ${msg}`);
      // The box holds exactly its lines (a line off would be 11px or more; a scroll size is whole px, and
      // WebKit's under zoom up to about 1px over), and the rows count in the same line.
      for (const m of [one, nine, cjk, two]) assert.ok(Math.abs(m.taH - m.content) < 1.5, `the box fits its text ${msg}`);
      assert.ok(Math.abs(one.line - pitch) < 0.2, `the rows' line ${msg}`);
      assert.deepEqual([two.multi, two.below], [true, false], msg);
      assert.ok(Math.abs(two.boxH - one.boxH - 26) < 1, `two lines: one line and the controls' row ${msg}`);
    }
    await t.page.evaluate(() => { document.documentElement.style.zoom = ''; });
    await t.frame();
    for (const [name, text] of Object.entries(TEXTS)) {
      const m = await measure(t, text), msg = `${name}: ${JSON.stringify(m)}`;
      assert.ok(Math.abs(m.pitch - m.normal) < 0.5, `every line is the font's line ${msg}`);
      assert.ok(Math.abs(m.taH - m.content) < 1, `the box fits its text ${msg}`);
    }
    const one = await measure(t, TEXTS['one line']), empty = await measure(t, '');
    const msg = JSON.stringify({one, empty});
    assert.equal(one.below, false, msg);
    // The placeholder's and the text's top where they were (15px: the border, 6px, 7px and the 1px of
    // leading above the text that WebKit's whole-pixel line left); one line 47px; the controls on its middle.
    for (const m of [one, empty]) assert.ok(Math.abs(m.textTop - 15) < 0.5, `the text's top ${msg}`);
    assert.ok(Math.abs(one.boxH - 47) < 0.5, `one line's height ${msg}`);
    assert.ok(Math.abs(one.ctlMid - (one.textTop + one.normal / 2)) < 0.5, `the controls on the text's middle ${msg}`);
    assert.deepEqual(t.errors, []);
  } finally { await t.browser.close(); }
}

// Touch keeps its own: line height × 1.45 wide, × 1.4 narrow, at 16px; padding 7 and 7, 2 and 4.
async function touch(engine) {
  for (const [width, ratio, pt, pb] of [[820, 1.45, 7, 7], [390, 1.4, 2, 4]]) {
    const t = await setUp(engine, {width, touch: true});
    try {
      const m = await measure(t, TEXTS['one line']), msg = `${width}px: ${JSON.stringify(m)}`;
      assert.ok(Math.abs(m.lh - 16 * ratio) < 0.01, `line height ${msg}`);
      assert.deepEqual([m.pt, m.pb], [pt, pb], `padding ${msg}`);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  }
}

for (const engine of ['chromium', 'webkit']) {
  const engineSkip = engine === 'webkit' ? skipWebKit : skip;
  test(`${engine}: Mac composer at every text size: every line the font's line (Latin, CJK), the box and its rows in that line; at 100 %: mixed, an empty last line, placeholder, one line and controls in place`, {skip: notMac || engineSkip}, () => mac(engine));
  test(`${engine}: touch keeps its line height and padding`, {skip: engineSkip}, () => touch(engine));
}
