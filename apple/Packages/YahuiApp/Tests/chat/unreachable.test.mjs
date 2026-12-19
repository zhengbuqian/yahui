// node --test apple/Packages/YahuiApp/Tests/chat/unreachable.test.mjs
// No hub reaches the machine (03.03 §8 "Unreachable"): the client keeps the conversation it holds and turns every
// intent off with `unreachable`, the activity stale. The page keeps the transcript where the reader left it and the
// draft in the box (typing goes on); Send, Stop, the request card, steer and the settings chips (on before) are off;
// the line above the box says the machine can't be reached, with no Send anyway and no Open terminal; the working row
// and the dock hold still (no spinner turns, no elapsed time counts) under "Status unknown". The tray and the sends in
// the transcript offer only what is the page's own (Dismiss, Edit): no Retry, Check status, Unblock, Send anyway or
// Open terminal. When the machine is back the source's state comes in place: the same rows, no jump, the draft
// untouched, every action offered again. Constructed protocol data only. Chromium and WebKit.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, load, longConversation, skip, skipWebKit} from './pagekit.mjs';

const SINCE = new Date(Date.now() - 65000).toISOString();
const question = {
  id: 'rq_q', kind: 'question', title: 'Question',
  options: [{id: 'o1', label: 'Red', kind: 'submit'}, {id: 'o2', label: 'Green', kind: 'submit'}],
  questions: [{id: 'q1', text: 'Which color?', options: [{id: 'o1', label: 'Red'}, {id: 'o2', label: 'Green'}], multi_select: false}],
};
const live = freshness => ({activity: {state: 'working', since: SINCE, observed_at: SINCE, freshness}, requests: [question], queue: [], schedules: [], tasks: []});
const INTENTS = ['prompt.submit', 'agent.interrupt', 'agent.steer', 'request.answer', 'setting.set', 'agent.reread'];
/** The source's capabilities while the agent works and asks a question it holds above its input box (Send stays on). */
const SOURCE = {available: INTENTS, overridable: []};
/** As the client holds them while no hub reaches the machine (Capabilities::unreachable). */
const HELD = {unavailable: Object.fromEntries(INTENTS.map(k => [k, 'unreachable']))};
const UNREACHABLE = "The machine can't be reached";
/** The agent's settings, changed by its own commands (`agent.commands`): the chips can be used while `setting.set` is. */
const COMMANDS = {
  agent: 'codex', table_version: '1', commands: [],
  settings: [
    {category: 'model', options: [{value: 'gpt-5.5'}, {value: 'gpt-5.4'}], switch: 'command', terminal_command: '/model'},
    {category: 'effort', options: [{value: 'low'}, {value: 'high'}], switch: 'command', terminal_command: '/model'},
  ],
};

async function setUp(engine) {
  const t = await openPage({engine});
  const c = longConversation(30);
  c.info = {settings: [{category: 'model', value: 'gpt-5.5'}, {category: 'effort', value: 'high'}]};
  await load(t.page, {...c, live: live('live'), capabilities: SOURCE});
  await t.page.evaluate(cmds => { yahuiChat.setComposer({mode: 'send', canSend: true, sendReason: null}); yahuiChat.commands(cmds); }, COMMANDS);
  await t.frame();
  /** The host's header and composer: as `ChatSession` pushes them (ComposerState from `prompt.submit`'s reason). */
  const header = async (l, caps) => {
    await t.page.evaluate(([l, c]) => {
      yahuiChat.apply({header: {live: l, capabilities: c}});
      const why = (c.unavailable || {})['prompt.submit'];
      yahuiChat.setComposer(why ? {mode: 'send', canSend: false, sendReason: why} : {mode: 'send', canSend: true, sendReason: null});
    }, [l, caps]);
    await t.frame();
  };
  const debug = async () => JSON.parse(await t.page.evaluate(() => yahuiChat.debug()));
  const tray = () => t.page.evaluate(() => ({
    hints: [...document.querySelectorAll('#tray .tb.hint')].map(e => e.innerText.trim()),
    anyway: !!document.querySelector('#tray [data-act^="anyway"]'),
    terminal: !!document.querySelector('#tray [data-act="open-terminal"]'),
  }));
  const card = () => t.page.locator('#dock-activity .yx-card.req[data-req="rq_q"]').evaluate(e => ({
    note: [...e.querySelectorAll('.ronote')].map(n => n.innerText.trim()).join(' '),
    terminal: !!e.querySelector('[data-act="open-terminal"]'),
    enabled: [...e.querySelectorAll('[role="radio"], [data-act="answer"], [data-act="submit"]')].filter(b => !b.disabled && !b.classList.contains('off')).length,
  }));
  /** The working row: whether its spinner turns, and its elapsed time. */
  const working = () => t.page.evaluate(() => {
    const row = document.querySelector('#rows [data-key^="working:"]');
    if (!row) return null;
    const spin = row.querySelector('.spin');
    return {turns: !!spin && getComputedStyle(spin).animationPlayState === 'running', elapsed: (row.querySelector('[data-elapsed]') || {}).textContent || ''};
  });
  return Object.assign(t, {header, debug, tray, card, working});
}

for (const engine of ['chromium', 'webkit']) {
  const opts = {skip: engine === 'webkit' ? skipWebKit : skip};

  test(`${engine}: unreachable: the chat stays as read, the draft is kept, every action is off with the reason; back: in place`, opts, async () => {
    const t = await setUp(engine);
    try {
      // The reader is typing.
      await t.page.locator('#composer-input').fill('half a thought');
      await t.frame();
      const before = await t.debug();
      assert.ok(before.types.working >= 1, 'the working row is drawn');
      assert.equal((await t.working()).turns, true, 'live: the spinner turns');
      assert.ok((await t.card()).enabled > 0, 'live: the card can be answered');
      assert.deepEqual(before.chips.map(ch => ch.enabled), [true, true], 'live: the model and effort chips can be used');
      const scrollTo = async y => { await t.page.evaluate(y => { const s = document.getElementById('scroller'); s.scrollTop = y == null ? s.scrollHeight : y; }, y); await t.frame(); };
      // The reader scrolled up.
      await scrollTo(600);
      const up = await t.debug();

      // No hub reaches the machine.
      await t.header(live('stale'), HELD);
      const off = await t.debug();
      assert.equal(off.items, before.items, 'every item stays');
      assert.equal(off.rows, before.rows, 'no row comes or goes');
      assert.equal(off.scrollTop, up.scrollTop, 'the transcript stays where the reader left it');
      assert.equal(off.firstVisible, up.firstVisible);
      const tr = await t.tray();
      assert.deepEqual(tr.hints, [UNREACHABLE], 'the line above the box says why');
      assert.equal(tr.anyway, false, 'nothing can be sent anyway');
      assert.equal(tr.terminal, false, 'the terminal is no way out either');
      assert.equal(off.composer.inputDisabled, false, 'the box still takes typing');
      assert.equal(off.composer.sendDisabled, true, 'Send is off');
      assert.equal(off.composer.stopMode, false, 'no Stop');
      assert.equal(await t.page.locator('#composer-input').inputValue(), 'half a thought');
      await t.page.locator('#composer-input').press('End');
      await t.page.keyboard.insertText(' and more');
      await t.frame();
      assert.equal(await t.page.locator('#composer-input').inputValue(), 'half a thought and more', 'typing goes on');
      const c = await t.card();
      assert.equal(c.enabled, 0, 'the card stays, its controls off');
      assert.match(c.note, new RegExp(UNREACHABLE));
      assert.equal(c.terminal, false);
      assert.ok(off.chips.length > 0 && off.chips.every(ch => !ch.enabled), 'the settings chips are off');
      assert.ok(off.dock.strips.some(s => /Status unknown/.test(s)), 'the activity is said stale');
      // Reading goes on: down to the working row.
      await scrollTo(null);
      const w1 = await t.working();
      assert.equal(w1.turns, false, 'the spinner holds still');
      await t.page.waitForTimeout(1300);
      assert.equal((await t.working()).elapsed, w1.elapsed, 'the elapsed time does not count');
      const acted = () => t.posted.map(m => typeof m === 'string' ? JSON.parse(m) : m).filter(m => ['send', 'answer', 'stop', 'steer', 'setting'].includes(m.type)).length;
      const posted = acted();
      await scrollTo(600);
      const read = await t.debug();

      // The machine is back: the source's state in place.
      await t.header(live('live'), SOURCE);
      const on = await t.debug();
      assert.equal(on.items, before.items, 'no item twice');
      assert.equal(on.rows, before.rows);
      assert.equal(on.scrollTop, read.scrollTop, 'no jump');
      assert.equal(on.firstVisible, read.firstVisible);
      assert.equal(await t.page.locator('#composer-input').inputValue(), 'half a thought and more', 'the draft untouched');
      assert.deepEqual((await t.tray()).hints, [], 'no reason left above the box');
      assert.ok((await t.card()).enabled > 0, 'the card can be answered again');
      assert.deepEqual(on.chips.map(ch => ch.enabled), [true, true], 'the settings chips can be used again');
      await scrollTo(null);
      assert.equal((await t.working()).turns, true, 'the spinner turns again');
      assert.ok(!on.dock.strips.some(s => /Status unknown/.test(s)));
      assert.equal(acted(), posted, 'nothing was sent on the way');
    } finally { await t.browser.close(); }
  });

  test(`${engine}: unreachable: the tray and the sends offer only what is the page's own; back: every action again`, opts, async () => {
    const t = await setUp(engine);
    try {
      const entry = x => Object.assign({resolved: false, unseen: false}, x);
      await t.page.evaluate(o => yahuiChat.setOutbox(o), [
        entry({commandId: 's1', kind: 'agent.interrupt', receipt: 'unknown'}),
        entry({commandId: 's2', kind: 'agent.interrupt', receipt: 'pending', unconfirmed: 'source_lost'}),
        entry({commandId: 's3', kind: 'agent.steer', receipt: 'refused', reason: 'draft_present'}),
        entry({commandId: 'p1', kind: 'prompt.submit', text: 'sent before the drop', receipt: 'delivered', unconfirmed: 'source_lost'}),
        entry({commandId: 'p2', kind: 'prompt.submit', text: 'refused before the drop', receipt: 'refused', reason: 'draft_present', overridable: true}),
      ]);
      await t.frame();
      /** How many of each action the tray and the transcript's sends offer. */
      const acts = () => t.page.evaluate(() => {
        const n = {};
        for (const el of document.querySelectorAll('#tray [data-act], #rows [data-act]')) {
          const a = el.dataset.act;
          if (['retry', 'check', 'resolve', 'open-terminal', 'anyway-entry', 'anyway', 'dismiss', 'edit-local'].includes(a)) n[a] = (n[a] || 0) + 1;
        }
        return n;
      });
      const before = await acts();
      for (const a of ['retry', 'check', 'resolve', 'open-terminal', 'anyway-entry', 'dismiss', 'edit-local']) assert.ok(before[a] > 0, `live: ${a} offered`);

      await t.header(live('stale'), HELD);
      const off = await acts();
      for (const a of ['retry', 'check', 'resolve', 'open-terminal', 'anyway-entry', 'anyway']) assert.equal(off[a], undefined, `unreachable: no ${a}`);
      assert.equal(off.dismiss, before.dismiss, 'every Dismiss stays');
      assert.equal(off['edit-local'], before['edit-local'], 'Edit of a message never typed stays');

      await t.header(live('live'), SOURCE);
      assert.deepEqual(await acts(), before, 'back: every action again');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: unreachable with Send the only intent: the reason on the line, Send off, the text sendable once back`, opts, async () => {
    const t = await setUp(engine);
    try {
      const idle = {activity: {state: 'idle', observed_at: SINCE, freshness: 'live'}, requests: [], queue: [], schedules: [], tasks: []};
      await t.header(idle, {available: ['prompt.submit'], overridable: []});
      await t.page.locator('#composer-input').fill('ready to go');
      await t.frame();
      assert.equal((await t.debug()).composer.sendDisabled, false);
      await t.header(Object.assign({}, idle, {activity: Object.assign({}, idle.activity, {freshness: 'stale'})}), {unavailable: {'prompt.submit': 'unreachable'}});
      assert.deepEqual((await t.tray()).hints, [UNREACHABLE]);
      assert.equal((await t.debug()).composer.sendDisabled, true);
      await t.page.locator('#composer-input').press('Enter');
      await t.frame();
      assert.equal(t.posted.map(m => typeof m === 'string' ? JSON.parse(m) : m).filter(m => m.type === 'send').length, 0, 'Return sends nothing');
      assert.equal(await t.page.locator('#composer-input').inputValue(), 'ready to go');
      await t.header(idle, {available: ['prompt.submit'], overridable: []});
      assert.equal((await t.debug()).composer.sendDisabled, false, 'back: Send is on, the text still there');
      assert.equal(await t.page.locator('#composer-input').inputValue(), 'ready to go');
    } finally { await t.browser.close(); }
  });
}
