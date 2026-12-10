// node --test apple/Packages/YahuiApp/Tests/chat/noticefold-page.test.mjs
// Notices of the same task in a row are one row on the page (03.03 §3, `task_notice`): the latest notice and how
// many there are; its disclosure (click or keyboard) opens the earlier ones in their order and closes them again.
// A notice arriving while it is open adds to the same row element: still open, the newest drawn, the one before
// it among the earlier ones, and the reading position unmoved. A run that crosses a page boundary, opened and read,
// keeps its key when the earlier page brings its first notices: the same row element, still open, the reading
// position unmoved. On the phone its disclosure is a 44 pt touch at any zoom, as the task row's ↑. Constructed protocol data;
// Chromium and WebKit. The rule itself in node: noticefold.test.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, load, longConversation, skip, skipWebKit} from './pagekit.mjs';

/** The row at the top of the view and how far down it is drawn. */
const reading = page => page.evaluate(() => {
  const sc = document.getElementById('scroller'), top = sc.getBoundingClientRect().top;
  const row = [...document.querySelectorAll('#rows > .row')].find(r => r.getBoundingClientRect().bottom > top + 1);
  return {key: row.dataset.key, y: Math.round(row.getBoundingClientRect().top - top)};
});
const ROW = '#rows > .row[data-key="n1"]';
/** The notice row as drawn: its header's words, the count, open or not, the earlier notices' words, where it is. */
const noticeRow = page => page.$eval(ROW, el => {
  const sc = document.getElementById('scroller').getBoundingClientRect(), r = el.getBoundingClientRect();
  const more = el.querySelector(':scope > .nl [data-act="ev"]');
  return {head: el.querySelector(':scope > .nl').textContent.replace(/\s+/g, ' '), n: more ? more.textContent.trim() : null,
    open: more ? more.getAttribute('aria-expanded') : null,
    earlier: [...el.querySelectorAll('.nt-earlier .nl')].map(n => /(\w+) report/.exec(n.textContent)[1]),
    top: Math.round(r.top - sc.top), inView: r.top >= sc.top && r.bottom <= sc.bottom, probe: el.__probe === 1};
});

/** Thirty ended turns; after turn T27's answer, two notices of one sub-agent (as its interim reports land after an
 *  ended turn). `note(id, k, word)`: a notice of that sub-agent k slots after T27's answer. */
function conversation() {
  const c = longConversation(30);
  const base = +c.items.find(i => i.id === 'a27').position;
  const note = (id, k, word) => ({id, kind: 'task_notice', position: String(base + k * 16), revision: '1', created_at: '2026-01-01T10:00:00Z', turn_id: 'T27',
    task_id: 'a1', state: 'waiting_background', summary: {text: word + ' report'}});
  c.items.push(note('n1', 1, 'first'), note('n2', 2, 'second'));
  c.live = {activity: {state: 'idle'}, requests: [], queue: [], schedules: [], settings: [],
    tasks: [{id: 'a1', kind: 'subagent', state: 'waiting_background', title: 'Run the suite'}]};
  return {c, note};
}

for (const engine of ['chromium', 'webkit']) {
  test(`${engine}: notices of one task in a row: one row with the count; opened, the earlier ones; a notice arriving while open keeps the row and the reading position`,
    {skip: engine === 'webkit' ? skipWebKit : skip}, async () => {
      const t = await openPage({engine, width: 800, height: 700});
      try {
        const {c, note} = conversation();
        await load(t.page, c);
        await t.frame(); await t.frame();
        assert.equal(await t.page.locator('#rows > .row[data-key="n2"]').count(), 0, 'no row of its own for the second notice');
        // Read a little above the bottom: not following, the notice row on the screen.
        await t.page.mouse.move(400, 300);
        for (let i = 0; i < 2; i++) { await t.page.mouse.wheel(0, -150); await t.frame(); }
        await t.page.waitForTimeout(300);
        assert.equal((await t.dbg()).following, false);
        let r = await noticeRow(t.page);
        assert.ok(r.inView, 'the notice row is on the screen: ' + JSON.stringify(r));
        assert.match(r.head, /^Run the suite · Waiting on background work · second report/);
        assert.deepEqual([r.n, r.open, r.earlier], ['2', 'false', []]);
        // Opened: the earlier one under it.
        await t.page.click(`${ROW} > .nl [data-act="ev"]`);
        await t.frame();
        r = await noticeRow(t.page);
        assert.deepEqual([r.n, r.open, r.earlier], ['2', 'true', ['first']]);
        // A notice of the same task arrives while it is open.
        await t.page.$eval(ROW, el => { el.__probe = 1; });
        const before = await reading(t.page), top = r.top;
        await t.page.evaluate(n => yahuiChat.apply({header: {}, upserts: [JSON.stringify(n)]}), note('n3', 3, 'third'));
        for (let i = 0; i < 4; i++) await t.frame();
        r = await noticeRow(t.page);
        assert.ok(r.probe, 'the same row element');
        assert.match(r.head, /· third report/);
        assert.deepEqual([r.n, r.open, r.earlier], ['3', 'true', ['first', 'second']]);
        assert.equal(await t.page.locator('#rows > .row[data-key="n3"]').count(), 0);
        const after = await reading(t.page);
        assert.equal(after.key, before.key, 'the same row at the top');
        assert.ok(Math.abs(after.y - before.y) <= 2, `the reading position moved ${after.y - before.y}px`);
        assert.ok(Math.abs(r.top - top) <= 2, `the notice row moved ${r.top - top}px`);
        // Closed again by keyboard: the earlier ones go.
        await t.page.focus(`${ROW} > .nl [data-act="ev"]`);
        await t.page.keyboard.press('Enter');
        await t.frame();
        r = await noticeRow(t.page);
        assert.deepEqual([r.n, r.open, r.earlier], ['3', 'false', []]);
        assert.deepEqual(t.errors, []);
      } finally { await t.browser.close(); }
    });
}

// The run's turn TN: its prompt, a tool, its answer and two notices of the sub-agent come with the earlier page;
// the held page starts with the run's last two notices, then twenty more turns.
const text = s => [{type: 'text', body: {text: s}}];
const tn = (id, p, extra) => Object.assign({id, position: String(p), revision: '1', created_at: '2026-01-01T09:00:00Z', turn_id: 'TN'}, extra);
const tnNote = (id, p, word) => tn(id, p, {kind: 'task_notice', task_id: 'a1', state: 'waiting_background', summary: {text: word + ' report'}});
const EARLIER = [tn('u0', 10, {kind: 'user_message', blocks: text('Run the suite in the background')}),
  tn('c0', 20, {kind: 'tool_call', name: 'Agent', tool_kind: 'agent', state: 'succeeded', call_id: 'k0', locations: [], display: {type: 'task', task_id: 'a1'}}),
  tn('a0', 30, {kind: 'assistant_message', phase: 'answer', final: true, blocks: text('Started.')}),
  tnNote('n1', 40, 'first'), tnNote('n2', 50, 'second')];
function pagedConversation() {
  const c = longConversation(20);
  c.items.unshift(tnNote('n3', 60, 'third'), tnNote('n4', 70, 'fourth'));
  c.turns.unshift({id: 'TN', position: '10', revision: '1', state: 'ended', outcome: 'completed', duration_ms: 3000});
  c.live = {activity: {state: 'idle'}, requests: [], queue: [], schedules: [], settings: [], tasks: [{id: 'a1', kind: 'subagent', state: 'waiting_background', title: 'Run the suite'}]};
  return c;
}
/** The row being read (the list's own rule): the first row whose top is on the screen, and where it is drawn. */
const readRow = page => page.evaluate(() => {
  const top = document.getElementById('scroller').getBoundingClientRect().top;
  const row = [...document.querySelectorAll('#rows > .row')].find(r => r.getBoundingClientRect().top >= top - 0.5);
  return {key: row.dataset.key, y: Math.round(row.getBoundingClientRect().top - top)};
});
const ROW3 = '#rows > .row[data-key="n3"]';

for (const engine of ['chromium', 'webkit']) {
  test(`${engine}: a run of notices across a page boundary, opened and read: the earlier page keeps its key, open, and the reading position`,
    {skip: engine === 'webkit' ? skipWebKit : skip}, async () => {
      const t = await openPage({engine, width: 800, height: 700, media: {reducedMotion: 'reduce'}});
      try {
        await load(t.page, pagedConversation());
        await t.page.evaluate(() => yahuiChat.apply({header: {has_more: true}}));
        await t.frame(); await t.frame();
        // The row 20 px below the view's top (scrolled again until the list has settled there).
        for (let i = 0; i < 8; i++) {
          const off = await t.page.evaluate(sel => { const sc = document.getElementById('scroller'), r = document.querySelector(sel);
            return r ? r.getBoundingClientRect().top - sc.getBoundingClientRect().top : null; }, ROW3);
          if (off != null && Math.abs(off - 20) < 1) break;
          await t.page.evaluate(([sel, want]) => { const sc = document.getElementById('scroller'), r = document.querySelector(sel);
            sc.scrollTop += r ? r.getBoundingClientRect().top - sc.getBoundingClientRect().top - want : -100000; }, [ROW3, 20]);
          await t.frame(); await t.frame();
        }
        assert.equal((await t.dbg()).following, false);
        await t.page.click(`${ROW3} > .nl [data-act="ev"]`);
        await t.frame(); await t.frame();
        const open = () => t.page.$eval(ROW3, el => ({open: el.querySelector(':scope > .nl [data-act="ev"]').getAttribute('aria-expanded'),
          n: el.querySelector(':scope > .nl .yx-badge').textContent, probe: el.__probe === 1,
          earlier: [...el.querySelectorAll('.nt-earlier .nl')].map(n => /(\w+) report/.exec(n.textContent)[1])}));
        assert.deepEqual(await open(), {open: 'true', n: '2', probe: false, earlier: ['third']});
        await t.page.$eval(ROW3, el => { el.__probe = 1; });
        const before = await readRow(t.page);
        assert.equal(before.key, 'n3', 'the notice row is the row being read');
        // The earlier page arrives: the run's first notices, and what came before them in its turn.
        await t.page.evaluate(items => { yahuiChat.apply({header: {has_more: false}, upserts: items.map(i => JSON.stringify(i))}); yahuiChat.setLoading(false); }, EARLIER);
        for (let i = 0; i < 4; i++) await t.frame();
        assert.equal(await t.page.locator('#rows > .row[data-key="n1"]').count(), 0, 'no row under the first notice\'s key');
        assert.equal(await t.page.locator(ROW3).count(), 1, 'the row keeps its key');
        assert.deepEqual(await open(), {open: 'true', n: '4', probe: true, earlier: ['first', 'second', 'third']}, 'the same row element, still open');
        const after = await readRow(t.page);
        assert.equal(after.key, before.key, 'the same row being read');
        assert.ok(Math.abs(after.y - before.y) <= 2, `the reading position moved ${after.y - before.y}px`);
        assert.deepEqual(t.errors, []);
      } finally { await t.browser.close(); }
    });

  // On the phone the count and the disclosure are a 44 pt touch, in screen points at any zoom of the page (the task
  // row's ↑ has the same: 44 CSS px over the page's zoom when it draws smaller): a tap just beside them still opens the row.
  for (const zoom of [1, 0.85]) test(`${engine}: on the phone, zoom ${zoom}: the notices' disclosure is a 44 pt touch`, {skip: engine === 'webkit' ? skipWebKit : skip}, async () => {
    const t = await openPage({engine, width: 390, height: 760, touch: true, media: {reducedMotion: 'reduce'}});
    try {
      await t.page.evaluate(z => new Promise(r => {
        document.getElementById('pane').classList.add('v-body', 'phone');
        document.documentElement.dataset.platform = 'phone';
        document.documentElement.style.zoom = String(z);
        const l = document.createElement('link'); l.rel = 'stylesheet'; l.href = 'phone.css'; l.onload = r; document.head.appendChild(l);
      }), zoom);
      // One short turn, all of it on the screen: the launch, the answer, two notices of the sub-agent.
      const c = pagedConversation();
      await load(t.page, {items: EARLIER, turns: c.turns.slice(0, 1), live: c.live});
      await t.frame(); await t.frame();
      const more = t.page.locator('#rows > .row[data-key="n1"] > .nl .nt-more');
      const hit = await more.evaluate(el => { const a = getComputedStyle(el, '::after'); return [parseFloat(a.width), parseFloat(a.height)]; });
      assert.ok(hit[0] * zoom >= 43.5 && hit[1] * zoom >= 43.5, `44 pt to tap at zoom ${zoom} (${hit} CSS px)`);
      if (zoom !== 1) { assert.deepEqual(t.errors, []); return; }
      const box = await more.boundingBox();
      assert.ok(box.height < 30, 'its look unchanged: ' + box.height);
      // Just above its drawn box, inside the touch area.
      const at = {x: box.x + box.width / 2, y: box.y - 6};
      assert.equal(await t.page.evaluate(p => { const e = document.elementFromPoint(p.x, p.y); return !!(e && e.closest('.nt-more')); }, at), true, 'the touch area is the disclosure\'s');
      await t.page.touchscreen.tap(at.x, at.y);
      await t.frame();
      assert.equal(await more.getAttribute('aria-expanded'), 'true');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });
}
