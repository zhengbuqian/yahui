// node --test apple/Packages/YahuiApp/Tests/chat/childopening.test.mjs
// The sub-agent panel holds one opening of one record. Each opening (Open,
// Try Again) has its own number, sent with `openChild` and given back by the
// host with every push for it (`child.apply`, `child.failed`, `child.reset`):
// a push for an earlier opening changes nothing, and an earlier opening's
// wait for a record still being read ends with it. The host's `child.reset`
// (the record replaced) empties the panel's record before the next push.
// The panel's rows read their bodies from the sub-agent (`readContent` with
// `child: true`). Constructed data. Chromium and WebKit.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, skip, skipWebKit} from './pagekit.mjs';

const text = s => [{type: 'text', body: {text: s}}];

/** A parent whose one turn launched a running sub-agent (conversation `child-1`). */
function parent() {
  let p = 0;
  const at = x => Object.assign({position: String(++p * 256), revision: '1', created_at: '2026-01-01T10:00:00Z', turn_id: 'T1'}, x);
  const items = [
    at({id: 'u1', kind: 'user_message', blocks: text('Count the files')}),
    at({id: 't:call_s', kind: 'tool_call', name: 'spawn_agent', tool_kind: 'agent', state: 'succeeded', call_id: 'call_s', locations: [],
      summary: 'inventory', display: {type: 'task', task_id: 'call_s', agent_type: 'explorer', description: 'inventory'}}),
    at({id: 'a1', kind: 'assistant_message', phase: 'answer', blocks: text('Started.')}),
  ];
  const turns = [{id: 'T1', position: '256', revision: '1', state: 'ended', outcome: 'completed', duration_ms: 3000}];
  const live = {activity: {state: 'idle', observed_at: '2026-01-01T10:00:00Z', freshness: 'live'}, requests: [], queue: [], schedules: [], settings: [],
    tasks: [{id: 'call_s', kind: 'subagent', state: 'running', title: 'inventory', agent: {name: 'Robie', agent_type: 'explorer'}, launched_by: 't:call_s',
      child_conversation: 'child-1', started_at: '2026-01-01T10:00:00Z'}]};
  return {items, turns, live};
}

const HEADER = {turns: [{id: 'C1', position: '0', revision: '1', state: 'running'}], info: {}, live: null, capabilities: {}, has_more: false};
const BUILDING = {turns: [], info: {}, live: null, capabilities: {}, has_more: false, index_state: 'building'};
const step = n => ({id: 'c' + n, kind: 'assistant_message', phase: 'commentary', turn_id: 'C1', position: String(n * 256), revision: '1', blocks: text('Step ' + n)});

for (const engine of ['chromium', 'webkit']) {
  const opt = {skip: engine === 'webkit' ? skipWebKit : skip};

  async function setUp() {
    const t = await openPage({engine, width: 900, height: 800});
    const c = parent();
    await t.page.evaluate(c => {
      yahuiChat.setMeta({agentName: 'Codex', agentKind: 'codex', provider: 'codex', machine: 'm', home: '/h', markHtml: ''});
      yahuiChat.reset({});
      yahuiChat.apply({header: {turns: c.turns, info: {}, live: c.live, capabilities: {}, has_more: false}, upserts: c.items.map(i => JSON.stringify(i))});
    }, c);
    await t.frame();
    await t.page.click('.wk-h');
    await t.frame();
    const open = async () => { await t.page.click('.wk-r[data-target="t:call_s"] .sa-open'); await t.frame(); };
    const opens = () => t.posted.filter(m => m.type === 'openChild');
    const apply = async (p, n) => { await t.page.evaluate(([p, n]) => yahuiChat.child.apply(p, n), [p, n]); await t.frame(); };
    const body = () => t.page.textContent('#child .bd');
    return Object.assign(t, {open, opens, apply, body});
  }

  test(`${engine}: a push for an earlier opening of the panel changes nothing`, opt, async () => {
    const t = await setUp();
    try {
      await t.open();
      await t.page.evaluate(() => yahuiChat.child.close());
      await t.open();
      const [first, second] = t.opens().map(m => m.open);
      assert.ok(first != null && second != null && first !== second, JSON.stringify(t.opens()));
      // The first opening's patch and its watch's end, late: the second opening still loads.
      await t.apply({header: HEADER, upserts: [JSON.stringify(step(1))]}, first);
      await t.page.evaluate(n => yahuiChat.child.failed('runtime_offline', n), first);
      await t.frame();
      assert.match(await t.body(), /Loading…/);
      assert.doesNotMatch(await t.body(), /Step 1|Couldn't load/);
      // Its own: drawn.
      await t.apply({header: HEADER, upserts: [JSON.stringify(step(2))]}, second);
      assert.match(await t.body(), /Step 2/);
      assert.doesNotMatch(await t.body(), /Step 1/);
      // Try Again is an opening of its own: a late push of the one it replaced changes nothing.
      await t.page.evaluate(() => yahuiChat.child.close());
      await t.open();
      const third = t.opens().at(-1).open;
      await t.page.evaluate(n => yahuiChat.child.failed('runtime_offline', n), third);
      await t.frame();
      await t.page.click('#child [data-act="retry-child"]');
      await t.frame();
      const fourth = t.opens().at(-1).open;
      assert.equal(t.opens().length, 4);
      assert.notEqual(fourth, third);
      await t.apply({header: HEADER, upserts: [JSON.stringify(step(3))]}, third);
      assert.match(await t.body(), /Loading…/);
      await t.apply({header: HEADER, upserts: [JSON.stringify(step(4))]}, fourth);
      assert.match(await t.body(), /Step 4/);
      assert.doesNotMatch(await t.body(), /Step 3/);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: an earlier opening's wait for a record being read ends with it; the opening's own still ends`, opt, async () => {
    const t = await setUp();
    try {
      await t.open();
      // A record not read yet: the panel loads, for at most a while.
      await t.apply({header: BUILDING, upserts: []}, t.opens().at(-1).open);
      assert.match(await t.body(), /Loading…/);
      await t.page.evaluate(() => yahuiChat.child.close());
      await t.open();
      await t.page.waitForTimeout(8500);
      await t.frame();
      assert.match(await t.body(), /Loading…/, 'nothing came for this opening: still loading');
      // This opening's own record not read yet: after a while it is shown as it is.
      await t.apply({header: BUILDING, upserts: []}, t.opens().at(-1).open);
      await t.page.waitForTimeout(8500);
      await t.frame();
      assert.doesNotMatch(await t.body(), /Loading…/);
      assert.match(await t.body(), /Working…/);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: the record replaced: the panel keeps none of the earlier one's items`, opt, async () => {
    const t = await setUp();
    try {
      await t.open();
      const n = t.opens().at(-1).open;
      await t.apply({header: HEADER, upserts: [step(1), step(2)].map(x => JSON.stringify(x))}, n);
      assert.match(await t.body(), /Step 1[\s\S]*Step 2/);
      await t.page.evaluate(n => yahuiChat.child.reset(n), n);
      await t.apply({header: HEADER, upserts: [JSON.stringify(step(3))], removed: []}, n);
      assert.match(await t.body(), /Step 3/);
      assert.doesNotMatch(await t.body(), /Step 1|Step 2/);
      // A reset for an earlier opening changes nothing.
      await t.page.evaluate(n => yahuiChat.child.reset(n - 1), n);
      await t.apply({header: HEADER, upserts: [JSON.stringify(step(4))]}, n);
      assert.match(await t.body(), /Step 3[\s\S]*Step 4/);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: the panel's rows read their bodies from the sub-agent`, opt, async () => {
    const t = await setUp();
    try {
      await t.open();
      const img = {id: 'cu', kind: 'user_message', turn_id: 'C1', position: '256', revision: '1', blocks: [
        {type: 'text', body: {text: 'look'}},
        {type: 'image', name: 'one.png', size: 70, mime: 'image/png', path: '/h/.yahui/attachments/att_1/one.png', attachment_id: 'att_1'}]};
      await t.apply({header: HEADER, upserts: [JSON.stringify(img)]}, t.opens().at(-1).open);
      await t.page.waitForTimeout(200);
      const reads = t.posted.filter(m => m.type === 'readContent' && m.id === 'att:/h/.yahui/attachments/att_1/one.png');
      assert.equal(reads.length, 1, JSON.stringify(t.posted.filter(m => m.type === 'readContent')));
      assert.equal(reads[0].child, true, 'the read names the sub-agent');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });
}
