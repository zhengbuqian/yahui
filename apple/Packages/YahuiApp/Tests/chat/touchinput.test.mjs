// node --test apple/Packages/YahuiApp/Tests/chat/touchinput.test.mjs
// The page's two switches. Input: `data-input="touch"`, set by the host (the iPhone's pane, the iPad's chat
// plate, the sub-agent sheet) at any width: 44 px targets, nothing shown on hover alone (a pointer may be
// attached), a sub-agent opens in the host's sheet, the page's drop outline, text and quotes into the native
// box's draft, the page's own fields say when they take the keyboard. Width: the page's own viewport; up to
// 600 px the column and the dock span the pane at 15 px, wider keeps a wide pane's readable column. A pointer
// page (no flag) keeps its layout at every width. Constructed protocol data. Chromium and WebKit.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, load, longConversation, skip, skipWebKit} from './pagekit.mjs';

const SEND = {mode: 'send', canSend: true, sendReason: null};
const STILL = {reducedMotion: 'reduce'};
const VARIANTS = {
  'touch, narrow': {width: 390, touch: true},
  'touch, wide': {width: 820, touch: true},
  'pointer, narrow': {width: 390, touch: false},
  'pointer, wide': {width: 820, touch: false},
};

/** A conversation with a code block, the agent working, a message held at the agent and a sub-agent running. */
function conversation() {
  const c = longConversation(2);
  const at = (x, n) => Object.assign({position: String(100000 + n * 256), revision: '1', created_at: '2026-01-01T10:00:00Z', turn_id: 'T9'}, x);
  c.turns.push({id: 'T9', position: String(100000), revision: '1', state: 'ended', outcome: 'completed', duration_ms: 3000});
  c.items.push(
    at({id: 'u9', kind: 'user_message', blocks: [{type: 'text', body: {text: 'Count the files'}}]}, 1),
    at({id: 't:call_s', kind: 'tool_call', name: 'spawn_agent', tool_kind: 'agent', state: 'succeeded', call_id: 'call_s', locations: [],
      summary: 'inventory', display: {type: 'task', task_id: 'call_s', agent_type: 'explorer', description: 'inventory'}, output: {text: '{"task_name":"/root/inventory"}'}}, 2),
    at({id: 'a9', kind: 'assistant_message', phase: 'answer', blocks: [{type: 'text', body: {text: 'Run this:\n\n```sh\nls -la\n```\n\nThen count.'}}]}, 3));
  c.live = {activity: {state: 'working'}, requests: [], schedules: [], settings: [],
    queue: [{id: 'screen:0', text: {text: 'Please also list the largest file.'}, delivery: 'queued'}],
    tasks: [{id: 'call_s', kind: 'subagent', state: 'running', title: 'inventory', agent: {name: 'Robie', agent_type: 'explorer'}, launched_by: 't:call_s',
      child_conversation: 'child-1', started_at: '2026-01-01T10:00:00Z'}]};
  c.capabilities = {available: ['prompt.submit', 'agent.interrupt', 'agent.steer'], unavailable: {}};
  // The footer under a message (Settings › Chat): its time and, after the final answer, Copy.
  c.meta = {showMessageTimes: true, showCopyFinal: true};
  return c;
}

async function setUp(engine, {width, touch}, {height = 760, native = false} = {}) {
  // `touch` here is the host's flag only: the browser has a pointer with hover in every variant, as an iPad
  // with a trackpad (the flag, not the pointer, decides).
  const t = await openPage({engine, width, height, media: STILL});
  if (touch) await t.page.evaluate(() => { document.documentElement.dataset.input = 'touch'; });
  await load(t.page, conversation());
  if (native) await t.page.evaluate(() => yahuiChat.setMeta({agentName: 'Codex', agentKind: 'codex', provider: 'codex', machine: 'm', home: '/h', markHtml: '', nativeComposer: true}));
  await t.page.evaluate(c => yahuiChat.setComposer(c), SEND);
  await t.page.mouse.move(1, height - 1);
  await t.frame();
  const posts = type => t.posted.map(m => typeof m === 'string' ? JSON.parse(m) : m).filter(m => m.type === type);
  return Object.assign(t, {posts});
}

for (const engine of ['chromium', 'webkit']) {
  const opts = {skip: engine === 'webkit' ? skipWebKit : skip};

  test(`${engine}: the width rules follow the page's own width; the input rules follow the host's flag`, opts, async () => {
    const seen = {};
    for (const [name, v] of Object.entries(VARIANTS)) {
      const t = await setUp(engine, v);
      try {
        seen[name] = await t.page.evaluate(() => {
          const cs = s => getComputedStyle(document.querySelector(s));
          const col = cs('#scroller > .col'), dock = cs('.dock-wrap .pdock-col');
          return {font: cs('#pane').fontSize, gutter: col.paddingLeft, colMax: col.maxWidth, dockMax: dock.maxWidth,
            field: cs('#composer textarea').fontSize, steer: Math.round(document.querySelector('.yx-qi .yx-steer').getBoundingClientRect().height)};
        });
        assert.deepEqual(t.errors, []);
      } finally { await t.browser.close(); }
    }
    const n = seen['touch, narrow'], w = seen['touch, wide'], pn = seen['pointer, narrow'], pw = seen['pointer, wide'];
    // Narrow on touch: the column and the dock across the pane, 16 px gutters, 15 px text.
    assert.deepEqual([n.font, n.gutter, n.colMax, n.dockMax], ['15px', '16px', 'none', 'none'], JSON.stringify(n));
    // Wide on touch: the wide pane's layout (a readable column), as a pointer page of that width.
    assert.deepEqual([w.font, w.gutter, w.colMax, w.dockMax], [pw.font, pw.gutter, pw.colMax, pw.dockMax], JSON.stringify({w, pw}));
    assert.notEqual(w.colMax, 'none');
    // A pointer page keeps its layout when narrow.
    assert.deepEqual([pn.font, pn.gutter, pn.colMax], [pw.font, pw.gutter, pw.colMax], JSON.stringify({pn, pw}));
    // Touch at any width: a field at 16 px (no zoom when it takes the keyboard), 44 px targets.
    for (const [k, v] of [['touch, narrow', n], ['touch, wide', w]]) {
      assert.equal(v.field, '16px', k);
      assert.ok(v.steer >= 44, `${k}: Send now is ${v.steer} px high`);
    }
    for (const [k, v] of [['pointer, narrow', pn], ['pointer, wide', pw]]) {
      assert.notEqual(v.field, '16px', k);
      assert.ok(v.steer < 44, `${k}: Send now keeps the pointer's size (${v.steer} px)`);
    }
  });

  test(`${engine}: a wide touch plate keeps a readable line length`, opts, async () => {
    const t = await setUp(engine, {width: 1400, touch: true});
    try {
      const w = await t.page.evaluate(() => document.querySelector('#scroller > .col').getBoundingClientRect().width);
      assert.ok(w <= 948 + 1, `the column is ${w} px wide`);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: touch shows without hover what a pointer page shows on hover (a message's footer, a code block's Copy)`, opts, async () => {
    for (const [name, v] of Object.entries(VARIANTS)) {
      const t = await setUp(engine, v);
      try {
        const o = await t.page.evaluate(() => ({
          hover: matchMedia('(hover: hover)').matches,
          footers: [...document.querySelectorAll('.row:not(:hover) > .msg-f')].map(e => getComputedStyle(e).opacity),
          copy: [...document.querySelectorAll('.cb:not(:hover) .cb-copy')].map(e => getComputedStyle(e).opacity),
        }));
        assert.ok(o.footers.length && o.copy.length, `${name}: ${JSON.stringify(o)}`);
        if (v.touch) assert.deepEqual([...new Set(o.footers)], ['1'], `${name}: footers`), assert.deepEqual([...new Set(o.copy)], ['1'], `${name}: Copy`);
        else if (o.hover) assert.deepEqual([...new Set(o.footers)], ['0'], `${name}: footers`), assert.deepEqual([...new Set(o.copy)], ['0'], `${name}: Copy`);
        assert.deepEqual(t.errors, []);
      } finally { await t.browser.close(); }
    }
  });

  test(`${engine}: on touch at any width a sub-agent opens in the host's sheet; a pointer page opens its panel`, opts, async () => {
    for (const [name, v] of Object.entries(VARIANTS)) {
      const t = await setUp(engine, v);
      try {
        await t.page.locator('.wk-h').last().click();
        await t.frame();
        await t.page.click('.wk-r[data-target="t:call_s"] .sa-open');
        await t.frame();
        const open = t.posts('openChild').map(m => [m.conversationId, !!m.sheet]);
        const panel = await t.page.isVisible('#child .sa-panel');
        if (v.touch) assert.deepEqual([open, panel], [[['child-1', true]], false], name);
        else assert.deepEqual([open, panel], [[['child-1', false]], true], name);
        assert.deepEqual(t.errors, []);
      } finally { await t.browser.close(); }
    }
  });

  test(`${engine}: files dragged over a touch page outline it (here: the agent takes none, said); a pointer page draws no outline`, opts, async () => {
    for (const [name, v] of Object.entries(VARIANTS)) {
      const t = await setUp(engine, v);
      try {
        const cls = await t.page.evaluate(() => {
          const dt = new DataTransfer();
          dt.items.add(new File(['x'], 'notes.txt', {type: 'text/plain'}));
          document.getElementById('rows').dispatchEvent(new DragEvent('dragenter', {bubbles: true, cancelable: true, dataTransfer: dt}));
          return [...document.getElementById('pane').classList].filter(c => c.startsWith('drop'));
        });
        assert.deepEqual(cls, v.touch ? ['drop-no'] : [], name);
        assert.deepEqual(t.errors, []);
      } finally { await t.browser.close(); }
    }
  });

  test(`${engine}: touch with the native box: dropped text and a quote dragged out of the transcript go into its draft`, opts, async () => {
    for (const v of [VARIANTS['touch, narrow'], VARIANTS['touch, wide']]) {
      const t = await setUp(engine, v, {native: true});
      try {
        const state = async () => { await t.frame(); return JSON.parse(t.posts('composerState').at(-1).json); };
        const f0 = (await state()).focusRev;
        // Text dropped on the box (the host calls the page).
        await t.page.evaluate(() => yahuiChat.composer.drop('See @src/main.rs', false));
        let s = await state();
        assert.equal(s.text, 'See @src/main.rs');
        assert.ok(s.focusRev > f0, 'the box takes the keyboard');
        // A quote: selected in the transcript, dragged (the host is told the text), dropped on the page.
        const quote = await t.page.evaluate(() => {
          const el = [...document.querySelectorAll('#rows .row p')].find(p => p.textContent.includes('Then count'));
          getSelection().selectAllChildren(el);
          const dt = new DataTransfer();
          el.dispatchEvent(new DragEvent('dragstart', {bubbles: true, cancelable: true, dataTransfer: dt}));
          const over = new DragEvent('dragover', {bubbles: true, cancelable: true, dataTransfer: dt});
          document.getElementById('rows').dispatchEvent(over);
          document.getElementById('rows').dispatchEvent(new DragEvent('drop', {bubbles: true, cancelable: true, dataTransfer: dt}));
          return {text: String(getSelection()).trim(), accepted: over.defaultPrevented, md: YahuiChatRender.quoteText(String(getSelection()).trim())};
        });
        assert.ok(quote.text, 'some text was selected');
        assert.deepEqual(t.posts('quoteDrag').map(m => m.text), [quote.text]);
        assert.ok(quote.accepted, 'the page takes the quote over its transcript');
        s = await state();
        assert.equal(s.text, 'See @src/main.rs\n\n' + quote.md);
        assert.deepEqual(t.errors, []);
      } finally { await t.browser.close(); }
    }
  });

  test(`${engine}: a page field taking or leaving the keyboard is told on touch, not on a pointer page`, opts, async () => {
    for (const [name, v] of Object.entries(VARIANTS)) {
      const t = await setUp(engine, v);
      try {
        await t.page.focus('#composer textarea');
        await t.page.evaluate(() => document.activeElement.blur());
        await t.frame();
        assert.deepEqual(t.posts('pageKeyboard').map(m => m.on), v.touch ? [true, false] : [], name);
        assert.deepEqual(t.errors, []);
      } finally { await t.browser.close(); }
    }
  });
}
