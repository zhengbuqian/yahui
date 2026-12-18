// node --test apple/Packages/YahuiApp/Tests/chat/dockpress.test.mjs
// A press on a question card's choice is a click although the host refreshes while the button is down: a
// refresh that repeats the same request (the live state sent again while the agent works), or one that
// changes other parts (a new message, a held message in the dock), leaves the card's nodes in place, so the
// press and the release land on the same node. A refresh that replaces the question (another request id)
// draws a new card: a press begun on the old one chooses and sends nothing on the new one. Real pointer
// presses (down, refresh, two frames, up), in Chromium and WebKit.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, load, firstMessage, skip, skipWebKit} from './pagekit.mjs';

const q = extra => Object.assign({
  id: 'rq_q', kind: 'question', title: 'Question', blocking: true,
  options: [{id: 'o1', label: 'Red', kind: 'submit'}, {id: 'o2', label: 'Green', kind: 'submit'}, {id: 'o3', label: 'Blue', kind: 'submit'}],
  questions: [{id: 'q1', text: 'Which color?', options: [{id: 'o1', label: 'Red'}, {id: 'o2', label: 'Green'}, {id: 'o3', label: 'Blue'}], multi_select: false}],
}, extra);
const live = (r, extra) => Object.assign({activity: {state: 'working'}, requests: [r], queue: [], schedules: [], settings: [], tasks: []}, extra);
const answerable = {available: ['request.answer'], unavailable: {'prompt.submit': 'request_pending'}};
const answers = t => t.posted.map(m => typeof m === 'string' ? JSON.parse(m) : m).filter(m => m.type === 'answer');

for (const engine of ['chromium', 'webkit']) {
  const opts = {skip: engine === 'webkit' ? skipWebKit : skip};

  const open = async () => {
    const t = await openPage({engine});
    await load(t.page, {...firstMessage(), live: live(q()), capabilities: answerable});
    await t.frame();
    const card = t.page.locator('#dock-activity .yx-card.req');
    const center = async l => { const b = await l.boundingBox(); return [b.x + b.width / 2, b.y + b.height / 2]; };
    /** Mouse down on `l`, then `between` (the host's refresh), two frames, and up on `l` where it is drawn then. */
    t.press = async (l, between) => {
      await t.page.mouse.move(...await center(l));
      await t.page.mouse.down();
      await between();
      await t.frame();
      await t.page.mouse.move(...await center(l));
      await t.page.mouse.up();
      await t.frame();
    };
    t.apply = p => t.page.evaluate(p => yahuiChat.apply(p), p);
    t.card = card;
    t.opt = id => card.locator(`[role="radio"][data-opt="${id}"]`);
    t.submit = card.locator('[data-act="submit"]');
    t.checked = () => card.locator('[role="radio"][aria-checked="true"]').evaluateAll(xs => xs.map(x => x.dataset.opt));
    return t;
  };

  test(`${engine}: the same live state sent again between press and release: the choice is chosen, Submit enabled`, opts, async () => {
    const t = await open();
    try {
      assert.equal(await t.submit.isDisabled(), true);
      await t.press(t.opt('o2'), () => t.apply({header: {live: live(q())}}));
      assert.deepEqual(await t.checked(), ['o2']);
      assert.equal(await t.submit.isDisabled(), false);
      assert.equal(answers(t).length, 0, 'a choice does not send');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a refresh that changes other parts (a new message, a held message in the dock) between press and release: the choice is chosen`, opts, async () => {
    const t = await open();
    try {
      const msg = {id: 'a1', kind: 'assistant_message', turn_id: 'T1', position: '512', revision: '1', phase: 'answer', created_at: '2026-01-01T10:00:05Z',
        blocks: [{type: 'text', body: {text: 'Still looking'}}]};
      const queue = [{id: 'k1', delivery: 'queued', text: {text: 'and then the tests'}}];
      await t.press(t.opt('o2'), () => t.apply({header: {live: live(q(), {queue})}, upserts: [JSON.stringify(msg)]}));
      assert.equal(await t.page.locator('#dock-activity .yx-queue').count(), 1, 'the dock changed beside the card');
      assert.equal(await t.page.getByText('Still looking').count(), 1, 'the new message is drawn');
      assert.deepEqual(await t.checked(), ['o2']);
      assert.equal(await t.submit.isDisabled(), false);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: the question replaced (another request id) between press and release: nothing chosen or sent on the new card`, opts, async () => {
    const t = await open();
    try {
      await t.press(t.opt('o2'), () => t.apply({header: {live: live(q({id: 'rq_next', title: 'Next question'}))}}));
      assert.equal(await t.card.getAttribute('data-req'), 'rq_next');
      assert.deepEqual(await t.checked(), [], 'nothing chosen on the new card');
      assert.equal(await t.submit.isDisabled(), true);
      await t.page.keyboard.press('Enter');
      await t.submit.click({force: true});
      await t.frame();
      assert.deepEqual(answers(t), [], 'nothing sent');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a choice made, then the same live state sent again during the press on Submit: Submit sends that choice for that request`, opts, async () => {
    const t = await open();
    try {
      await t.opt('o2').click();
      await t.frame();
      assert.deepEqual(await t.checked(), ['o2']);
      await t.apply({header: {live: live(q())}});
      await t.frame();
      assert.deepEqual(await t.checked(), ['o2'], 'kept across a refresh');
      await t.press(t.submit, () => t.apply({header: {live: live(q())}}));
      assert.deepEqual(answers(t), [{type: 'answer', requestId: 'rq_q', optionId: 'o2'}]);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });
}
