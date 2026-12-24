// node --test apple/Packages/YahuiApp/Tests/chat/questioncountdown.test.mjs
// Questions that count down (03.03 §6, `deadline`, `default_option`) and how
// a question call ended (`ToolCall.decision`):
// - `default_option` naming one of a question's options on a form answered
//   whole: the time left counts down on that choice, and the kicker has none;
//   a card answered in the terminal counts down in its kicker; a default
//   without a deadline draws nothing.
// - a question call whose `decision.outcome` is timed_out, auto_selected,
//   skipped or cancelled says so where its answer would stand: at the row's
//   end, and opened, under its question.
// Constructed protocol data. Chromium and WebKit.
import test from 'node:test';
import assert from 'node:assert/strict';
import {createRequire} from 'node:module';
import {openPage, load, firstMessage, skip, skipWebKit} from './pagekit.mjs';

const require = createRequire(import.meta.url);
const Q = require('../../Sources/ChatHost/Resources/Chat/requests.js');
const R = require('../../Sources/ChatHost/Resources/Chat/render.js');

const caps = {available: ['request.answer'], unavailable: {'prompt.submit': 'request_pending'}};
const inTerminal = {available: [], unavailable: {'prompt.submit': 'request_pending', 'request.answer': 'answer_in_terminal'}};
const env = extra => Object.assign({agentName: 'Agent', readOnly: false, capabilities: caps, answer: {}, now: 1000}, extra);
const soon = s => new Date(Date.now() + s * 1000).toISOString();
const shots = process.env.YAHUI_PAGE_SHOTS_DIR || '';

// A form of one question answered whole, its only option Submit: the source takes `q1.o2` at the deadline.
const form = extra => Object.assign({
  id: 'rq_f', kind: 'question', answer_by: 'questions', types_text: true, default_option: 'q1.o2',
  options: [{id: 'submit', label: 'Submit', kind: 'submit'}],
  questions: [{id: 'q1', header: 'Shape', text: 'Which shape should the badge have?',
    options: [{id: 'q1.o1', label: 'Circle'}, {id: 'q1.o2', label: 'Square (recommended)'}, {id: 'q1.o3', label: 'Triangle'}]}],
}, extra);

test('card: a question\'s choice taken at the deadline', () => {
  let c = Q.card(form({deadline: '2030-01-01T10:00:00Z'}), env());
  assert.deepEqual(c.questions[0].options.map(o => o.deflt), [false, true, false]);
  assert.deepEqual(c.options.map(o => o.deflt), [false], 'Submit is not it');
  c = Q.card(form(), env());
  assert.deepEqual(c.questions[0].options.map(o => o.deflt), [false, false, false], 'no deadline: nothing is taken by itself');
  // The same id on the request's options: drawn on its button, not on a choice.
  c = Q.card(form({deadline: '2030-01-01T10:00:00Z', options: [{id: 'submit', label: 'Submit', kind: 'submit'}, {id: 'q1.o2', label: 'Square', kind: 'other'}]}), env());
  assert.deepEqual(c.questions[0].options.map(o => o.deflt), [false, false, false]);
  assert.deepEqual(c.options.map(o => o.deflt), [false, true]);
});

test('a question call\'s ending in words, at the row\'s end', () => {
  const call = decision => ({name: 'ask', display: {type: 'question', questions: [{id: 'q1', text: 'Which shape?'}], answers: decision && decision.outcome === 'auto_selected' ? [{question_id: 'q1', answers: ['Square']}] : []}, decision});
  const end = d => R.toolFacts(call(d), {cwd: ''}).end.replace(/<[^>]+>/g, '');
  assert.equal(end({outcome: 'timed_out'}), 'Timed out');
  assert.equal(end({outcome: 'auto_selected', label: 'Square'}), 'Chosen automatically · Square');
  assert.equal(end({outcome: 'auto_selected'}), 'Chosen automatically');
  assert.equal(end({outcome: 'skipped'}), 'Skipped');
  assert.equal(end({outcome: 'cancelled'}), 'Cancelled');
  assert.equal(end({outcome: 'answered'}), '', 'another outcome: as before');
  assert.equal(R.questionEnding({outcome: 'auto_selected', label: 'Square'}, false), 'Chosen automatically');
});

const live = (...requests) => ({activity: {state: 'idle'}, requests, queue: [], schedules: [], settings: [], tasks: []});
const secs = s => { const m = /^(\d+):(\d{2})$/.exec(s || ''); return m ? +m[1] * 60 + +m[2] : NaN; };

const text = s => [{type: 'text', body: {text: s}}];
function ended(decision, answers = []) {
  let p = 0;
  const at = x => Object.assign({position: String(++p * 256), revision: '1', turn_id: 'T1', created_at: '2026-01-01T10:00:00Z'}, x);
  return {
    items: [
      at({id: 'u1', kind: 'user_message', blocks: text('Ask me')}),
      at({id: 'q1', kind: 'tool_call', name: 'ask', tool_kind: 'other', state: 'succeeded', call_id: 'q1', locations: [], decision,
        display: {type: 'question', questions: [{id: 'q1', text: 'Which shape should the badge have?', options: [{label: 'Circle'}, {label: 'Square'}]}], answers}}),
      at({id: 'a1', kind: 'assistant_message', phase: 'answer', final: true, blocks: text('Going on.')}),
    ],
    turns: [{id: 'T1', position: '256', revision: '1', state: 'ended', outcome: 'completed', duration_ms: 2000}],
  };
}
async function openTool(t, id) {
  if (!await t.page.locator(`.wk-r[data-target="${id}"]`).count()) {
    await t.page.evaluate(() => { for (const k of JSON.parse(yahuiChat.rowKeys('fold'))) yahuiChat.act('fold', k); });
    await t.frame();
  }
  await t.page.evaluate(id => yahuiChat.act('tool', id), id);
  await t.frame();
  return {row: t.page.locator(`.wk-r[data-target="${id}"]`), detail: t.page.locator(`.wk-r[data-target="${id}"] + .wk-d`)};
}

for (const engine of ['chromium', 'webkit']) {
  const sk = engine === 'webkit' ? skipWebKit : skip;

  test(`${engine}: a form counts down on its question's choice taken at the deadline, else in the kicker`, {skip: sk}, async () => {
    const t = await openPage({engine});
    try {
      await load(t.page, {...firstMessage(), live: live(form({deadline: soon(95)})), capabilities: caps});
      await t.frame();
      const card = t.page.locator('#dock-activity .yx-card.req');
      const due = card.locator('.yx-choice[data-q="q1"][data-opt="q1.o2"] .rq-due');
      assert.equal(await due.count(), 1, 'on the choice taken');
      assert.equal(await card.locator('.rq-due').count(), 1, 'only there: none in the kicker');
      assert.match(await due.getAttribute('title'), /^Square \(recommended\) at \d{1,2}:\d{2} unless you answer$/, 'the choice\'s label, as the native form says it');
      const first = secs(await due.locator('[data-until]').textContent());
      assert.ok(first > 85 && first <= 95, 'the time left: ' + first);
      const hs = await card.locator('.yx-choice').evaluateAll(cs => cs.map(c => Math.round(c.getBoundingClientRect().height)));
      assert.equal(hs[0], hs[1], 'the choice with the countdown is as tall as the others: ' + hs);
      if (shots) await card.screenshot({path: `${shots}/page-counting-form-${engine}.png`});

      // Answered in the terminal: no choice to carry it, the kicker does.
      await load(t.page, {...firstMessage(), live: live(form({deadline: soon(95), unavailable: 'answer_in_terminal'})), capabilities: inTerminal});
      await t.frame();
      assert.equal(await card.locator('.yx-kicker .rq-due').count(), 1);
      assert.equal(await card.locator('.rq-due').count(), 1);

      // A default without a deadline: nothing counts.
      await load(t.page, {...firstMessage(), live: live(form()), capabilities: caps});
      await t.frame();
      assert.equal(await card.locator('.rq-due').count(), 0);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a question call that timed out or was chosen at the timeout says so`, {skip: sk}, async () => {
    const t = await openPage({engine});
    try {
      await load(t.page, ended({outcome: 'timed_out'}));
      await t.frame();
      let {row, detail} = await openTool(t, 'q1');
      assert.equal(await row.locator('.end .qa-end').textContent(), 'Timed out');
      assert.deepEqual(await detail.locator('.qa-a li').allTextContents(), ['Timed out']);
      if (shots) await t.page.waitForTimeout(600), await t.page.screenshot({path: `${shots}/page-question-timed-out-${engine}.png`});

      await load(t.page, ended({outcome: 'auto_selected', label: 'Square'}, [{question_id: 'q1', answers: ['Square']}]));
      await t.frame();
      ({row, detail} = await openTool(t, 'q1'));
      assert.equal(await row.locator('.end .qa-end').textContent(), 'Chosen automatically · Square');
      assert.deepEqual(await detail.locator('.qa-a li').allTextContents(), ['Square', 'Chosen automatically']);
      if (shots) await t.page.waitForTimeout(600), await t.page.screenshot({path: `${shots}/page-question-auto-selected-${engine}.png`});
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  // Before: the three without an answer drew their word in the text colour, as an answer is drawn.
  test(`${engine}: a question call without an answer ends its row in its word, quiet, with no tick`, {skip: sk}, async () => {
    const t = await openPage({engine});
    try {
      const ends = [['timed_out', 'Timed out', true], ['auto_selected', 'Chosen automatically · Square', false], ['skipped', 'Skipped', true], ['cancelled', 'Cancelled', true]];
      for (const [outcome, word, quiet] of ends) {
        await load(t.page, ended(outcome === 'auto_selected' ? {outcome, label: 'Square'} : {outcome}, outcome === 'auto_selected' ? [{question_id: 'q1', answers: ['Square']}] : []));
        await t.frame();
        const {row} = await openTool(t, 'q1');
        const end = row.locator('.end');
        assert.equal(await end.textContent(), word, outcome + ': the word once, nothing else');
        assert.equal(await end.locator('.okc').count(), 0, outcome + ': no success tick');
        const colors = await row.evaluate(r => {
          const probe = document.createElement('span');
          probe.style.color = 'var(--secondary)';
          r.appendChild(probe);
          const c = {word: getComputedStyle(r.querySelector('.qa-end')).color, secondary: getComputedStyle(probe).color};
          probe.remove();
          return c;
        });
        assert.equal(colors.word === colors.secondary, quiet, `${outcome}: ${quiet ? 'quiet' : 'in the text colour'} (${colors.word})`);
      }
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });
}
