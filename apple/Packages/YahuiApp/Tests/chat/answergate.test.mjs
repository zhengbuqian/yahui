// node --test apple/Packages/YahuiApp/Tests/chat/answergate.test.mjs
// This page's answer holds the terminal's write gate (03.03 §7.3, `capabilities.gate_command`): while its keys are
// pressed the capabilities turn `request.answer` (and `prompt.submit`) unavailable for `input_busy`, naming the
// answer's command, or one the page does not know yet (its id comes with the result). The card answered keeps the
// answer's pending line ("Answering · …"), never the gate's reason ("Sending the previous message…"): also when its
// request leaves the live state and is read again before the answer's result. Nor does the line above the box say
// it. Another request's card says the reason, as every card does with another device's write holding the gate. A
// refusal and an unknown result are said on the card. Constructed protocol data only. Chromium and WebKit.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, load, firstMessage, skip, skipWebKit} from './pagekit.mjs';

const q = (extra) => Object.assign({
  id: 'rq_q', kind: 'question', title: 'Question',
  options: [{id: 'o1', label: 'Red', kind: 'submit'}, {id: 'o2', label: 'Green', kind: 'submit'}, {id: 'o3', label: 'Other', kind: 'submit', takes_text: true}],
  questions: [{id: 'q1', text: 'Which color?', options: [{id: 'o1', label: 'Red'}, {id: 'o2', label: 'Green'}, {id: 'o3', label: 'Other'}], multi_select: false, allows_text: true}],
}, extra);
const live = rs => ({activity: {state: 'idle'}, requests: rs, queue: [], schedules: [], settings: [], tasks: []});
const ANSWERABLE = {available: ['request.answer'], unavailable: {'prompt.submit': 'request_pending'}};
const BUSY = "Sending the previous message…";
/** The terminal's write gate held for `input_busy` by command `gate` (absent: not named). */
const gated = gate => Object.assign({available: [], unavailable: {'prompt.submit': 'input_busy', 'request.answer': 'input_busy'}}, gate ? {gate_command: gate} : {});

async function setUp(engine, request) {
  const t = await openPage({engine});
  await load(t.page, {...firstMessage(), live: live([request]), capabilities: ANSWERABLE});
  await t.page.evaluate(() => yahuiChat.setComposer({mode: 'send', canSend: false, sendReason: 'request_pending'}));
  await t.frame();
  const card = id => t.page.locator(`#dock-activity .yx-card.req[data-req="${id}"]`);
  const answers = () => t.posted.map(m => typeof m === 'string' ? JSON.parse(m) : m).filter(m => m.type === 'answer');
  /** The source's update: the live requests and the capabilities (the host passes `prompt.submit`'s reason on). */
  const source = async (rs, caps) => {
    await t.page.evaluate(([l, c]) => {
      yahuiChat.apply({header: {live: l, capabilities: c}});
      const why = (c.unavailable || {})['prompt.submit'];
      yahuiChat.setComposer(why ? {mode: 'send', canSend: false, sendReason: why} : {mode: 'send', canSend: true, sendReason: null});
    }, [live(rs), caps]);
    await t.frame();
  };
  const result = async r => { await t.page.evaluate(r => yahuiChat.answerResult(r), r); await t.frame(); };
  /** What a card says: its status line (role status) and its other note, or null when it is not drawn. */
  const says = async id => {
    const c = card(id);
    if (!await c.count()) return null;
    return c.evaluate(e => ({
      status: (e.querySelector('.ronote[role="status"]') || {}).innerText || null,
      note: (e.querySelector('.ronote.quiet') || {}).innerText || null,
      terminal: !!e.querySelector('.ronote [data-act="open-terminal"]'),
      submit: (e.querySelector('[data-act="submit"]') || {}).disabled,
      chosen: (e.querySelector('[role="radio"][aria-checked="true"]') || {dataset: {}}).dataset.opt || null,
    }));
  };
  /** The line above the box saying why Send is off. */
  const hint = () => t.page.evaluate(() => [...document.querySelectorAll('#tray .tb.hint')].map(e => e.innerText.trim()));
  return Object.assign(t, {card, answers, source, result, says, hint});
}

for (const engine of ['chromium', 'webkit']) {
  const opts = {skip: engine === 'webkit' ? skipWebKit : skip};

  test(`${engine}: an option answered: its pending line while its command holds the gate, the request read again included`, opts, async () => {
    const t = await setUp(engine, q());
    try {
      await t.card('rq_q').locator('[role="radio"][data-opt="o1"]').click();
      await t.frame();
      await t.card('rq_q').locator('[data-act="submit"]').click();
      await t.frame();
      assert.deepEqual(t.answers().map(m => [m.requestId, m.optionId]), [['rq_q', 'o1']]);
      const pending = {status: 'Answering · Red…', note: null, terminal: false, submit: true, chosen: 'o1'};
      // The answer's command holds the gate (its id not known here yet).
      await t.source([q()], gated('cmd-ans'));
      assert.deepEqual(await t.says('rq_q'), pending);
      // The request leaves the live state and is read again (the same id) before the result, the gate still held.
      await t.source([], gated('cmd-ans'));
      assert.equal(await t.says('rq_q'), null, 'gone from the screen: no card');
      await t.source([q()], gated('cmd-ans'));
      assert.deepEqual(await t.says('rq_q'), pending, 'read again: still the pending line, the choice kept');
      assert.deepEqual(await t.hint(), [], 'the line above the box does not say it either');
      assert.doesNotMatch(await t.page.locator('#dock-activity').innerText(), new RegExp(BUSY));
      // Delivered (the dialog went): the card goes, nothing more sent.
      await t.result({requestId: 'rq_q', optionId: 'o1', commandId: 'cmd-ans', receipt: 'delivered'});
      await t.source([], {available: ['prompt.submit'], unavailable: {}});
      assert.equal(await t.says('rq_q'), null);
      assert.equal(t.answers().length, 1);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a typed answer: its pending line; a new request before its result says the gate's reason`, opts, async () => {
    const t = await setUp(engine, q({types_text: true}));
    try {
      await t.card('rq_q').locator('[role="radio"][data-opt="o3"]').click();
      await t.frame(); await t.frame();
      await t.page.keyboard.type('Teal');
      await t.frame();
      await t.card('rq_q').locator('[data-act="submit"]').click();
      await t.frame();
      assert.deepEqual(t.answers(), [{type: 'answer', requestId: 'rq_q', optionId: 'o3', text: 'Teal'}]);
      await t.source([q({types_text: true})], gated());
      assert.equal((await t.says('rq_q')).status, 'Answering · Teal…', 'gate_command not named: the gate is the answer');
      // The dialog answered goes and a new request comes before the answer's result (the gate names a command this
      // page does not know yet, the answer's): not the one answered, so its card says the gate's reason.
      await t.source([q({id: 'rq_q2', types_text: true})], gated('cmd-ans'));
      assert.equal(await t.says('rq_q'), null);
      assert.deepEqual(await t.says('rq_q2'), {status: null, note: BUSY + '\nOpen terminal', terminal: true, submit: true, chosen: null});
      assert.deepEqual(await t.hint(), [], "the line above the box: this page's own answer");
      // Its result: delivered. The answer is no longer on its way: that request is answerable once the gate is free.
      await t.result({requestId: 'rq_q', optionId: 'o3', commandId: 'cmd-ans', receipt: 'delivered'});
      await t.source([q({id: 'rq_q2', types_text: true})], ANSWERABLE);
      assert.deepEqual(await t.says('rq_q2'), {status: null, note: null, terminal: false, submit: true, chosen: null});
      await t.card('rq_q2').locator('[role="radio"][data-opt="o2"]').click();
      await t.frame();
      assert.equal((await t.says('rq_q2')).submit, false, 'answerable again');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: another device's write holds the gate: a card not answered here says the reason`, opts, async () => {
    const t = await setUp(engine, q());
    try {
      await t.source([q()], gated('cmd-other'));
      assert.deepEqual(await t.says('rq_q'), {status: null, note: BUSY + '\nOpen terminal', terminal: true, submit: true, chosen: null});
      assert.deepEqual(await t.hint(), [BUSY]);
      // This page's answer to one request on its way (its command known), another device's write holds the gate:
      // the answered card shows its pending line, the other card the reason.
      await t.source([q(), q({id: 'rq_b', title: 'Another'})], ANSWERABLE);
      await t.card('rq_q').locator('[role="radio"][data-opt="o2"]').click();
      await t.frame();
      await t.card('rq_q').locator('[data-act="submit"]').click();
      await t.frame();
      await t.result({requestId: 'rq_q', optionId: 'o2', commandId: 'cmd-ans', receipt: 'pending'});
      await t.source([q(), q({id: 'rq_b', title: 'Another'})], gated('cmd-other'));
      assert.equal((await t.says('rq_q')).status, 'Answering · Green…');
      assert.deepEqual(await t.says('rq_b'), {status: null, note: BUSY + '\nOpen terminal', terminal: true, submit: true, chosen: null});
      assert.deepEqual(await t.hint(), [BUSY]);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: the answer's result before the capabilities let its gate go: the line above the box stays empty`, opts, async () => {
    const t = await setUp(engine, q());
    try {
      await t.card('rq_q').locator('[role="radio"][data-opt="o2"]').click();
      await t.frame();
      await t.card('rq_q').locator('[data-act="submit"]').click();
      await t.frame();
      // The request leaves the live state (the read after the keys) while the answer still holds the gate.
      await t.source([], gated('cmd-ans'));
      assert.deepEqual(await t.hint(), []);
      // Its result comes first; the capabilities still name its command as the gate's until the source's next
      // update (the result and the update travel apart, either first).
      await t.result({requestId: 'rq_q', optionId: 'o2', commandId: 'cmd-ans', receipt: 'delivered'});
      assert.deepEqual(await t.hint(), [], "delivered: still this page's own write, not another");
      await t.source([], gated('cmd-ans'));
      assert.deepEqual(await t.hint(), [], 'drawn again from the same capabilities');
      await t.source([], {available: ['prompt.submit'], unavailable: {}});
      assert.deepEqual(await t.hint(), []);
      // Another device's write holds the gate: the line says it.
      await t.source([], gated('cmd-other'));
      assert.deepEqual(await t.hint(), [BUSY]);
      // An answer refused after its keys were checked held the gate too: the same until the capabilities follow.
      await t.source([q({id: 'rq_r'})], ANSWERABLE);
      await t.card('rq_r').locator('[role="radio"][data-opt="o1"]').click();
      await t.frame();
      await t.card('rq_r').locator('[data-act="submit"]').click();
      await t.frame();
      await t.source([q({id: 'rq_r'})], gated('cmd-ref'));
      await t.result({requestId: 'rq_r', optionId: 'o1', commandId: 'cmd-ref', receipt: 'refused', reason: 'selection_not_confirmed', message: 'x'});
      assert.deepEqual(await t.hint(), []);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: the answer's command refused or with its result unknown: the card says so`, opts, async () => {
    const t = await setUp(engine, q());
    try {
      const send = async opt => {
        await t.card('rq_q').locator(`[role="radio"][data-opt="${opt}"]`).click();
        await t.frame();
        await t.card('rq_q').locator('[data-act="submit"]').click();
        await t.frame();
        await t.source([q()], gated('cmd-' + opt));
      };
      await send('o1');
      await t.result({requestId: 'rq_q', optionId: 'o1', commandId: 'cmd-o1', receipt: 'refused', reason: 'selection_not_confirmed', message: 'x'});
      await t.source([q()], ANSWERABLE);
      assert.deepEqual(await t.says('rq_q'), {status: "Not answered: Yahui couldn't confirm the choice in the terminal\nOpen terminal", note: null, terminal: true, submit: false, chosen: 'o1'});
      await send('o2');
      await t.result({requestId: 'rq_q', optionId: 'o2', commandId: 'cmd-o2', receipt: 'unknown'});
      await t.source([q()], {available: [], unavailable: {'prompt.submit': 'outcome_unknown', 'request.answer': 'outcome_unknown'}, gate_command: 'cmd-o2'});
      assert.deepEqual(await t.says('rq_q'), {status: "An earlier message's result is unknown", note: null, terminal: false, submit: true, chosen: 'o2'});
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });
}
