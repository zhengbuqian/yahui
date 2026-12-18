// node --test apple/Packages/YahuiApp/Tests/chat/otherentry.test.mjs
// A question card's typed answer ("Other") while the host keeps refreshing the live state (the agent works on:
// the same requests sent again, or another part of the dock changed). Where the source types text
// (`types_text`): a form's question that `allows_text` (`answer_by: questions`, its entry the "Other…" row) and
// a one-question card whose option `takes_text` (its entry under the chosen row). Typed one key at a time with
// a refresh between keys, and through an input method's composition with refreshes between its events (in
// Chromium a real composition of the driver; in WebKit, which the driver cannot compose in, the events a
// composition dispatches): the entry keeps the keyboard, its caret and its text, a refresh that repeats the
// card leaves the entry the same node, and Submit sends the text as typed for that request.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, load, firstMessage, skip, skipWebKit} from './pagekit.mjs';

// A form of one question whose answer may be typed (`answer_by: questions`).
const form = extra => Object.assign({
  id: 'rq_form', kind: 'question', title: 'Question', answer_by: 'questions', blocking: true, types_text: true,
  options: [{id: 'submit', label: 'Submit', kind: 'submit'}],
  questions: [{id: 'q1', text: 'Which color?', multi_select: false, allows_text: true,
    options: [{id: 'q1.o1', label: 'Red'}, {id: 'q1.o2', label: 'Green'}, {id: 'q1.o3', label: 'Blue'}]}],
}, extra);
// One question whose last option is typed ("Other", `takes_text`); asked while the agent works on.
const one = extra => Object.assign({
  id: 'rq_one', kind: 'question', title: 'Question', blocking: false, types_text: true,
  options: [{id: 'o1', label: 'Red', kind: 'submit'}, {id: 'o2', label: 'Green', kind: 'submit'}, {id: 'o3', label: 'Other', kind: 'submit', takes_text: true}],
  questions: [{id: 'q1', text: 'Which color?', multi_select: false, allows_text: true,
    options: [{id: 'o1', label: 'Red'}, {id: 'o2', label: 'Green'}, {id: 'o3', label: 'Other'}]}],
}, extra);
const live = (r, extra) => Object.assign({activity: {state: 'working'}, requests: [r], queue: [], schedules: [], settings: [], tasks: []}, extra);
const QUEUE = {queue: [{id: 'k1', delivery: 'queued', text: {text: 'and then the tests'}}]};
const answerable = {available: ['request.answer'], unavailable: {'prompt.submit': 'request_pending'}};
const answers = t => t.posted.map(m => typeof m === 'string' ? JSON.parse(m) : m).filter(m => m.type === 'answer');

for (const engine of ['chromium', 'webkit']) {
  const opts = {skip: engine === 'webkit' ? skipWebKit : skip};

  const setUp = async r => {
    const t = await openPage({engine});
    await load(t.page, {...firstMessage(), live: live(r), capabilities: answerable});
    await t.frame();
    t.card = t.page.locator('#dock-activity .yx-card.req');
    t.entry = t.card.locator('.yq-text');
    t.submit = t.card.locator('[data-act="submit"]');
    /** The host's refresh: the same request (and `extra` beside it), then two frames. */
    t.refresh = async (req, extra) => { await t.page.evaluate(l => yahuiChat.apply({header: {live: l}}), live(req, extra)); await t.frame(); };
    /** Marks the entry's node; `state` says whether the entry is still that node. */
    t.mark = () => t.entry.evaluate(x => { x.__mark = true; });
    t.state = () => t.page.evaluate(() => {
      const x = document.querySelector('#dock-activity .yq-text');
      return x ? {same: !!x.__mark, value: x.value, focused: document.activeElement === x, caret: [x.selectionStart, x.selectionEnd]} : null;
    });
    /** Types `word` one key at a time; after each key the refresh `between(k)`. Each step: the entry keeps the
     *  keyboard, the text so far and the caret at its end; from the second key on it is the node of the first. */
    t.typeKeys = async (word, between, base = '') => {
      const seen = [];
      for (let k = 0; k < word.length; k++) {
        await t.page.keyboard.press(word[k]);
        await between(k);
        const v = base + word.slice(0, k + 1);
        seen.push(await t.state());
        if (k === 0) await t.mark();
        assert.deepEqual(seen[k], {same: seen[k].same, value: v, focused: true, caret: [v.length, v.length]}, `after key ${k + 1}`);
      }
      return seen.slice(1).every(s => s.same);
    };
    /** One composition in the focused entry that shows `steps` and commits `text`, the refresh `between()` after
     *  each of its events. Chromium: the driver's composition (marked text, then the commit). WebKit: the
     *  events a composition dispatches, the entry's text set as the input method sets it. */
    t.compose = async (steps, text, between) => {
      if (engine === 'chromium') {
        const cdp = await t.page.context().newCDPSession(t.page);
        for (const s of steps) { await cdp.send('Input.imeSetComposition', {text: s, selectionStart: s.length, selectionEnd: s.length}); await between(); }
        await cdp.send('Input.insertText', {text}); await between();
        return;
      }
      const ev = (kind, data) => t.page.evaluate(([kind, data]) => {
        const ta = document.activeElement;
        if (!ta.__base) ta.__base = { v: ta.value.slice(0, ta.selectionStart) + '\u0000' + ta.value.slice(ta.selectionEnd) };
        const [pre, post] = ta.__base.v.split('\u0000');
        if (kind === 'start') { ta.dispatchEvent(new CompositionEvent('compositionstart', {bubbles: true, data: ''})); return; }
        ta.dispatchEvent(new CompositionEvent('compositionupdate', {bubbles: true, data}));
        ta.value = pre + data + post; ta.setSelectionRange(pre.length + data.length, pre.length + data.length);
        ta.dispatchEvent(new InputEvent('input', {bubbles: true, isComposing: true, data, inputType: 'insertCompositionText'}));
        if (kind === 'end') { ta.dispatchEvent(new CompositionEvent('compositionend', {bubbles: true, data})); delete ta.__base; }
      }, [kind, data]);
      await ev('start'); await between();
      for (const s of steps) { await ev('update', s); await between(); }
      await ev('end', text); await between();
    };
    return t;
  };

  test(`${engine}: a form's "Other" typed key by key with the live state sent again between keys (once with the queue changed): keyboard, caret and text stay; Submit sends the text`, opts, async () => {
    const t = await setUp(form());
    try {
      assert.equal(await t.entry.count(), 1, 'the "Other" entry');
      assert.equal(await t.card.locator('.yq-typed').count(), 0, 'no line about the terminal');
      await t.entry.click(); await t.frame();
      assert.equal(await t.submit.isDisabled(), true);
      const same = await t.typeKeys('teal', k => t.refresh(form(), k >= 2 ? QUEUE : undefined));
      assert.equal(await t.page.locator('#dock-activity .yx-queue').count(), 1, 'the dock changed beside the card');
      // The caret moved by hand stays through a refresh; a key lands there.
      await t.entry.evaluate(x => x.setSelectionRange(1, 1));
      await t.refresh(form(), QUEUE);
      await t.page.keyboard.press('X'); await t.refresh(form(), QUEUE);
      assert.deepEqual(await t.state(), {same: true, value: 'tXeal', focused: true, caret: [2, 2]});
      assert.equal(same, true, 'a refresh that repeats the card leaves the entry the same node');
      assert.equal(await t.submit.isDisabled(), false);
      await t.submit.click(); await t.frame();
      assert.deepEqual(answers(t), [{type: 'answer', requestId: 'rq_form', optionId: 'submit', answers: [{question_id: 'q1', option_ids: [], text: 'tXeal'}]}]);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a form's "Other" through an input method's composition with refreshes between its events: the same node throughout, the composed text kept and sent`, opts, async () => {
    const t = await setUp(form());
    try {
      await t.entry.click(); await t.frame();
      await t.mark();
      const during = [];
      await t.compose(['n', 'ni', 'ni h', 'ni hao'], '你好', async () => { await t.refresh(form()); during.push(await t.state()); });
      assert.deepEqual(during.slice(0, -1).map(s => [s.same, s.focused]), during.slice(0, -1).map(() => [true, true]), 'composing: the same node, the keyboard in it');
      assert.deepEqual(await t.state(), {same: during.at(-1).same, value: '你好', focused: true, caret: [2, 2]}, 'committed');
      // A second composition after the text: the entry is the answer already, so the card is the same.
      await t.mark();
      await t.compose(['m', 'ma'], '吗', () => t.refresh(form(), QUEUE));
      assert.deepEqual(await t.state(), {same: true, value: '你好吗', focused: true, caret: [3, 3]});
      assert.equal(await t.submit.isDisabled(), false);
      await t.submit.click(); await t.frame();
      assert.deepEqual(answers(t), [{type: 'answer', requestId: 'rq_form', optionId: 'submit', answers: [{question_id: 'q1', option_ids: [], text: '你好吗'}]}]);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: one question, "Other" chosen (takes_text): typed key by key and composed with refreshes between: keyboard, caret and text stay; Submit sends the option with the text`, opts, async () => {
    const t = await setUp(one());
    try {
      await t.card.locator('[role="radio"][data-opt="o3"]').click(); await t.frame(); await t.frame();
      assert.equal(await t.entry.count(), 1, 'the entry under "Other"');
      assert.equal(await t.page.evaluate(() => document.activeElement.dataset.fk), 't:o:o3', 'the keyboard in it');
      await t.refresh(one());
      const same = await t.typeKeys('ab', k => t.refresh(one(), k >= 1 ? QUEUE : undefined));
      await t.mark();
      await t.compose(['z', 'zi'], '字', () => t.refresh(one(), QUEUE));
      assert.deepEqual(await t.state(), {same: true, value: 'ab字', focused: true, caret: [3, 3]});
      assert.equal(same, true, 'a refresh that repeats the card leaves the entry the same node');
      assert.equal(await t.submit.isDisabled(), false);
      await t.submit.click(); await t.frame();
      assert.deepEqual(answers(t), [{type: 'answer', requestId: 'rq_one', optionId: 'o3', text: 'ab字'}]);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  // A question whose secrecy is not known (`secret_unknown`: read from the terminal's screen, where a secret
  // question looks like any other): the typed answer is sent as typed, and from then on nothing on the page
  // draws it from the page's own copy: the pending line says "your answer", the entry is emptied.
  for (const [name, req, pick, sent] of [
    ['a form', form({questions: [Object.assign({}, form().questions[0], {secret_unknown: true})]}), null,
      {optionId: 'submit', answers: [{question_id: 'q1', option_ids: [], text: 'hunter two'}]}],
    ['one question', one({questions: [Object.assign({}, one().questions[0], {secret_unknown: true})]}), 'o3', {optionId: 'o3', text: 'hunter two'}],
  ]) {
    test(`${engine}: ${name}, secret_unknown: the typed answer is sent; the pending line says "your answer" and the entry is emptied`, opts, async () => {
      const t = await setUp(req);
      try {
        if (pick) { await t.card.locator(`[role="radio"][data-opt="${pick}"]`).click(); await t.frame(); await t.frame(); }
        await t.entry.click();
        await t.page.keyboard.type('hunter two');
        await t.frame();
        await t.submit.click(); await t.frame();
        assert.deepEqual(answers(t), [Object.assign({type: 'answer', requestId: req.id}, sent)]);
        assert.equal(await t.card.locator('.ronote[role="status"]').innerText(), 'Answering · your answer…');
        await t.refresh(req);
        const shown = await t.page.evaluate(() => [document.body.innerText, ...[...document.querySelectorAll('textarea, input')].map(x => x.value)].join('\n'));
        assert.doesNotMatch(shown, /hunter/, 'the typed text is drawn nowhere');
        assert.deepEqual(t.errors, []);
      } finally { await t.browser.close(); }
    });
  }
}
