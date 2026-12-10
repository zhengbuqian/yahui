// node --test apple/Packages/YahuiApp/Tests/chat/taskgroups-page.test.mjs
// Task states in three groups (03.03 §7.1) on the page: the Work card lists the running tasks,
// then those waiting on background work ("Waiting on background work", ahead of what it did last;
// no spinner, no ✕), then the finished ones (✕; Dismiss Completed takes only them); a running row
// says how long it has run, a finished one how long it ran, or nothing when that was not recorded.
// A background shell (a sub-agent's too, `parent_task_id`) is a row like any task, with its Output
// link. The collapsed strip's ✓ only when every task has finished. The sub-agent panel's head says
// the state in the task's words. The iPhone's tasks button counts the running ones only. And the
// composer: while the main session works and Stop is not available, the line above the box says
// `agent.interrupt`'s reason; the button is Send (03.03 §7.3). Constructed protocol data; the
// page in Chromium and WebKit. The groups themselves in node: taskgroups.test.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import {createRequire} from 'node:module';
import {openPage, load, skip, skipWebKit} from './pagekit.mjs';

const require = createRequire(import.meta.url);
const P = require('../../Sources/ChatHost/Resources/Chat/projection.js');

const ago = s => new Date(Date.now() - s * 1000).toISOString();
const live = (tasks, activity = 'idle') => ({activity: {state: activity, observed_at: ago(0), freshness: 'live'}, requests: [], queue: [], schedules: [], settings: [], tasks});
// A sub-agent waiting on the background work it started (a shell of its own, still running); a sub-agent that
// finished; a shell that ended with the agent's process (no ended_at, no duration_ms). Times from now.
const tasksNow = () => [
  {id: 'a1', kind: 'background_agent', state: 'waiting_background', title: 'Run the integration suite', started_at: ago(1800),
    progress: {current: 'Reading logs', tool_calls: 4}, child_conversation: 'conv-a1'},
  {id: 'd1', kind: 'subagent', state: 'completed', title: 'Read the docs', started_at: ago(3600), duration_ms: 125000},
  {id: 'sh', kind: 'background_shell', state: 'running', title: 'npm test', parent_task_id: 'a1', started_at: ago(600),
    output: {id: 'out-sh', version: '1', size: 10, mime: 'text/plain'}},
  {id: 'i1', kind: 'background_shell', state: 'interrupted', title: 'make serve', started_at: ago(7200)},
];
const CLAUDE = {provider: 'claude', agentName: 'Claude Code'};
// The host's composer state (AppState ComposerState): Send on, Stop not offered.
const HOST = {mode: 'send', canSend: true, sendReason: null, canStop: false, stopReason: 'status_unknown'};
const posts = (t, type) => t.posted.map(m => typeof m === 'string' ? JSON.parse(m) : m).filter(m => m.type === type);
const phoneLayout = page => page.evaluate(() => new Promise(r => {
  document.getElementById('pane').classList.add('v-body', 'phone');
  document.documentElement.dataset.platform = 'phone';
  const l = document.createElement('link'); l.rel = 'stylesheet'; l.href = 'phone.css'; l.onload = r; document.head.appendChild(l);
}));

for (const engine of ['chromium', 'webkit']) {
  const sk = engine === 'webkit' ? skipWebKit : skip;

  test(`${engine}: the Work card: running, then waiting on background work, then finished; times; ✕ and Dismiss Completed for the finished only`, {skip: sk}, async () => {
    const t = await openPage({engine, width: 900});
    const TASKS = tasksNow();
    try {
      await load(t.page, Object.assign({items: [], turns: [], live: live(TASKS)}, CLAUDE));
      await t.frame();
      const bar = t.page.locator('#dock-activity .tb.work');
      assert.match(await bar.textContent(), /4 tasks\s*· 1 running\s*npm test/);
      assert.equal(await t.page.locator('#dock-activity .tb.work > .yx-spin').count(), 1, 'one runs: the spinner');
      await bar.click();
      await t.frame();
      const card = t.page.locator('#dock-activity .dockc[data-strip="work"]');
      assert.match((await card.locator('.yx-kicker').innerText()).replace(/\s+/g, ' ').trim(), /^Work · 4 · 1 running Dismiss Completed/);
      assert.equal(await card.locator('.sa-fold').count(), 0, 'no fold');
      const rows = await card.locator('.sa-list > .sarow').evaluateAll(rs => rs.map(r => {
        const m = r.firstElementChild;
        return {task: r.dataset.task, sub: r.querySelector('small').textContent,
          mark: m.classList.contains('yx-spin') ? 'spin' : m.classList.contains('st-run') ? 'wait' : m.classList.contains('st-ok') ? 'ok' : m.classList.contains('st-int') ? 'int' : m.className,
          facts: r.querySelector('.meta2').textContent, clock: !!r.querySelector('.meta2 [data-elapsed]'),
          x: r.querySelector('.sa-x') ? r.querySelector('.sa-x').dataset.target : null, out: !!r.querySelector('.sa-out')};
      }));
      // The shell (a sub-agent's): its title, kind, how long it has run, its Output.
      assert.equal(rows[0].task, 'sh');
      assert.match(rows[0].facts, /^1\dm \d\ds$/, 'counted from its start, ten minutes ago: ' + rows[0].facts);
      assert.deepEqual(rows.map(r => Object.assign({}, r, {facts: r.task === 'sh' ? null : r.facts})), [
        {task: 'sh', sub: 'Background shell', mark: 'spin', facts: null, clock: true, x: null, out: true},
        {task: 'a1', sub: 'Background agent · Waiting on background work', mark: 'wait', facts: '4 tools', clock: false, x: null, out: false},
        {task: 'd1', sub: 'Sub-agent · Finished', mark: 'ok', facts: '2m 05s', clock: false, x: P.taskKey(TASKS[1]), out: false},
        {task: 'i1', sub: 'Background shell · Interrupted', mark: 'int', facts: '', clock: false, x: P.taskKey(TASKS[3]), out: false},
      ]);
      await card.locator('[data-act="dismiss-tasks"]').click();
      await t.frame();
      assert.deepEqual(posts(t, 'dismissTasks').at(-1).ids, [P.taskKey(TASKS[1]), P.taskKey(TASKS[3])], 'the finished ones only');
      assert.deepEqual(await t.page.$$eval('#dock-activity .sarow', rs => rs.map(r => r.dataset.task)), ['sh', 'a1']);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: the collapsed strip: ✓ only when every task has finished; none running, one waiting: its mark, Dismiss Completed`, {skip: sk}, async () => {
    const t = await openPage({engine, width: 900});
    const TASKS = tasksNow();
    try {
      const strip = () => t.page.$eval('#dock-activity .tb.work', b => ({text: b.innerText.replace(/\s+/g, ' ').trim(), mark: b.firstElementChild.className,
        fin: b.classList.contains('fin'), dismiss: (b.querySelector('[data-act="dismiss-tasks"]') || {}).textContent || null}));
      await load(t.page, Object.assign({items: [], turns: [], live: live([TASKS[0], TASKS[1]])}, CLAUDE));
      await t.frame();
      let s = await strip();
      assert.doesNotMatch(s.text, /running/);
      assert.match(s.text, /^2 tasks/);
      assert.deepEqual([s.mark, s.fin, s.dismiss], ['st-ic st-int st-run', false, 'Dismiss Completed']);
      await t.page.evaluate(l => yahuiChat.apply({header: {live: l}}), live([TASKS[1], TASKS[3]]));
      await t.frame();
      s = await strip();
      assert.deepEqual([s.mark, s.fin, s.dismiss], ['ok', true, 'Dismiss All']);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: the sub-agent panel's head: waiting on background work, no spinner; a state unknown, in words, with the spinner`, {skip: sk}, async () => {
    const t = await openPage({engine, width: 1200});
    const TASKS = tasksNow();
    try {
      await load(t.page, Object.assign({items: [], turns: [], live: live(TASKS)}, CLAUDE));
      await t.frame();
      await t.page.click('#dock-activity .tb.work');
      await t.frame();
      await t.page.click('#dock-activity .sarow[data-task="a1"]');
      await t.frame();
      const head = () => t.page.$eval('#child .hd .sa-state', e => ({text: e.textContent, spin: !!e.querySelector('.yx-spin')}));
      assert.deepEqual(await head(), {text: 'Waiting on background work', spin: false});
      await t.page.evaluate(l => yahuiChat.apply({header: {live: l}}), live([Object.assign({}, TASKS[0], {state: 'unknown'})]));
      await t.frame();
      assert.deepEqual(await head(), {text: 'State unknown', spin: true});
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: Stop not available while the main session works: Send, and the line above the box says why`, {skip: sk}, async () => {
    const t = await openPage({engine, width: 900});
    try {
      const caps = why => ({available: ['prompt.submit'].concat(why ? [] : ['agent.interrupt']), unavailable: why ? {'agent.interrupt': why} : {}});
      await load(t.page, Object.assign({items: [], turns: [], live: live([], 'working'), capabilities: caps('status_unknown')}, CLAUDE));
      await t.page.evaluate(c => yahuiChat.setComposer(c), HOST);
      await t.frame();
      const btn = () => t.page.$eval('#composer-send', b => ({stop: b.classList.contains('stop'), label: b.getAttribute('aria-label'), disabled: b.disabled}));
      const hints = () => t.page.$$eval('#tray .tb.hint', es => es.map(e => e.textContent.trim()));
      assert.deepEqual(await btn(), {stop: false, label: 'Send', disabled: true});
      assert.deepEqual(await hints(), ["Claude Code's status is unknown"]);
      // A draft: Send on; the line stays (Stop is still not available).
      await t.page.fill('#composer-input', 'and then?');
      await t.frame();
      assert.deepEqual(await btn(), {stop: false, label: 'Send', disabled: false});
      assert.deepEqual(await hints(), ["Claude Code's status is unknown"]);
      await t.page.fill('#composer-input', '');
      // The main session idle (nothing to stop): no line.
      await t.page.evaluate(([l, c]) => yahuiChat.apply({header: {live: l, capabilities: c}}), [live([]), caps('not_working')]);
      await t.frame();
      assert.deepEqual(await hints(), []);
      // Working with Stop available: Stop, no line.
      await t.page.evaluate(([l, c]) => yahuiChat.apply({header: {live: l, capabilities: c}}), [live([], 'working'), caps(null)]);
      await t.frame();
      assert.deepEqual(await btn(), {stop: true, label: 'Stop response', disabled: false});
      assert.deepEqual(await hints(), []);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: the iPhone's box: the tasks button counts the running ones; a task waiting on background work has no running time`, {skip: sk}, async () => {
    const t = await openPage({engine, width: 390, height: 760, touch: true});
    const TASKS = tasksNow();
    try {
      await phoneLayout(t.page);
      await load(t.page, Object.assign({items: [], turns: [], live: live(TASKS, 'working'), meta: {nativeComposer: true},
        capabilities: {available: ['prompt.submit'], unavailable: {'agent.interrupt': 'status_unknown'}}}, CLAUDE));
      await t.page.evaluate(c => yahuiChat.setComposer(c), HOST);
      await t.frame(); await t.frame();
      const s = JSON.parse(posts(t, 'composerState').at(-1).json);
      assert.equal(s.tasks.running, 1);
      assert.deepEqual(s.tasks.rows.map(r => [r.id, r.state, r.done, r.since, r.duration]), [
        ['a1', 'waiting_background', false, null, null],
        ['d1', 'completed', true, null, '2m 05s'],
        ['sh', 'running', false, TASKS[2].started_at, null],
        ['i1', 'interrupted', true, null, null],
      ]);
      // Stop not available while it works: Send, and the box's line says why.
      assert.equal(s.send.kind, 'send');
      assert.equal(s.hint && s.hint.text, "Claude Code's status is unknown");
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });
}
