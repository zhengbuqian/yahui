// node --test apple/Packages/YahuiApp/Tests/chat/readagain-page.test.mjs
// What was read on demand counts as read only while the page holds it (03.03 §8.3 "Read counts while held").
// A new snapshot of the same generation (the machine's connection came back) holds only what the surface view
// carries: the host removes the members an open fold or "Edited N files" card had read, and pushes as its head an
// item whose whole item an open row had read. The open fold then reads its run again (Loading…, then its rows),
// the open card its runs with edits and the open file its edits, and the open row its whole item, each once; a
// closed fold reads nothing. CONSTRUCTED protocol data, Chromium and WebKit.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, load, skip, skipWebKit} from './pagekit.mjs';

const text = s => [{type: 'text', body: {text: s}}];
const at = (id, kind, p, extra) => Object.assign({id, kind, position: String(p), revision: '1', turn_id: 'T1', created_at: '2026-12-07T10:00:00Z'}, extra);
const shellHead = (id, p, rev, command) => at(id, 'tool_call', p, {revision: rev, head: true, name: 'Bash', tool_kind: 'execute', state: 'succeeded', call_id: 'c' + id,
  summary: command, display: {type: 'shell', command}, duration_ms: 1200});
const shellWhole = (h, output) => Object.assign({}, h, {head: undefined, input: {command: h.display.command}, output: {text: output}, display: Object.assign({}, h.display, {exit_code: 0})});
const DIFF = '@@ -1,2 +1,2 @@\n line one\n-old two\n+new two';
const editHead = (id, p, rev, path) => at(id, 'tool_call', p, {revision: rev, head: true, name: 'Edit', tool_kind: 'edit', state: 'succeeded', call_id: 'c' + id,
  display: {type: 'diff', files: [{path, op: 'modify', added: 1, removed: 1}]}});
const editWhole = h => Object.assign({}, h, {head: undefined, input: {file_path: h.display.files[0].path},
  display: {type: 'diff', files: h.display.files.map(f => Object.assign({}, f, {diff: {text: DIFF}}))}});
/** One ended turn in the surface view: prompt, one run (a shell call, an edit, a shell call), answer. */
const members = () => [shellHead('i2', 200, '2', 'go build ./...'), editHead('i3', 300, '3', '/w/src/pages.go'), shellHead('i4', 400, '4', 'go test ./cache/...')];
const conversation = () => ({
  info: {cwd: '/w'},
  items: [at('p1', 'user_message', 100, {blocks: text('Fix the cache test')}),
    at('w:i2', 'work', 200, {revision: '4', last_position: '400', tool_calls: 3, files_changed: 1, added_lines: 1, removed_lines: 1}),
    at('a5', 'assistant_message', 500, {phase: 'answer', final: true, blocks: text('Fixed.')})],
  turns: [{id: 'T1', position: '100', revision: '5', state: 'ended', outcome: 'completed', duration_ms: 62000,
    summary: {tool_calls: 3, files_changed: 1, added_lines: 1, removed_lines: 1}}],
});

const loads = t => t.posted.filter(m => m.type === 'loadItems').map(({req, ...m}) => m);
const lastReq = t => t.posted.filter(m => m.type === 'loadItems').at(-1).req;
const push = (t, items) => t.page.evaluate(items => yahuiChat.apply({upserts: items.map(i => JSON.stringify(i))}), items);
const answer = (t, req) => t.page.evaluate(req => yahuiChat.itemsResult({req}), req);
/** What the host pushes after the new snapshot: its header, and the items the view held that the new state does not. */
const snapshotWithout = (t, ids) => t.page.evaluate(ids => yahuiChat.apply({header: {has_more: false}, removed: ids}), ids);
const toolRows = t => t.page.locator('#rows .wk .wk-r').count();

/** The fold opened, its members read as heads, their whole items read ahead, row i4 opened while that read is on
 *  its way, and its output drawn once it came. */
async function foldRead(t) {
  await load(t.page, conversation());
  await t.frame();
  await t.page.click('#rows .wk-h');
  await t.frame();
  assert.deepEqual(loads(t), [{type: 'loadItems', runs: ['w:i2'], head: true}]);
  let req = lastReq(t);
  await push(t, members());
  await answer(t, req);
  await t.frame();
  assert.deepEqual(loads(t).at(-1), {type: 'loadItems', ids: ['i2', 'i3', 'i4']}, 'read ahead of a click');
  await t.page.click('#rows .wk-r[data-target="i4"]');
  await t.frame();
  assert.equal(loads(t).length, 2, 'the read on its way is not asked again');
  req = lastReq(t);
  await push(t, [shellWhole(members()[0], 'built'), editWhole(members()[1]), shellWhole(members()[2], 'ok  example.com/cache  0.41s')]);
  await answer(t, req);
  await t.frame();
  assert.equal(await toolRows(t), 3);
  assert.match(await t.page.locator('#rows .yx-tterm').innerText(), /ok {2}example\.com\/cache/);
  assert.equal(loads(t).length, 2, 'nothing more read');
}

for (const engine of ['chromium', 'webkit']) {
  test(`${engine}: members a new snapshot left out are read again by their open fold, and the open row its whole item`, {skip: engine === 'webkit' ? skipWebKit : skip}, async () => {
    const t = await openPage({engine});
    try {
      await foldRead(t);
      t.posted.length = 0;
      await snapshotWithout(t, ['i2', 'i3', 'i4']);
      await t.frame();
      assert.deepEqual(loads(t), [{type: 'loadItems', runs: ['w:i2'], head: true}], 'the open fold reads its run again');
      assert.match(await t.page.locator('#rows .wk').innerText(), /Loading…/);
      await push(t, members());
      await answer(t, lastReq(t));
      await t.frame();
      assert.equal(await toolRows(t), 3, 'its rows again');
      assert.deepEqual(loads(t).slice(1), [{type: 'loadItems', ids: ['i4']}], 'the open row first, its whole item');
      await push(t, [shellWhole(members()[2], 'ok  example.com/cache  0.41s')]);
      await answer(t, lastReq(t));
      await t.frame();
      assert.match(await t.page.locator('#rows .yx-tterm').innerText(), /ok {2}example\.com\/cache/);
      assert.deepEqual(loads(t).slice(2), [{type: 'loadItems', ids: ['i2', 'i3']}], 'then the rest ahead of a click, once');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: an item held whole that comes again as its head is read again while its row is open`, {skip: engine === 'webkit' ? skipWebKit : skip}, async () => {
    const t = await openPage({engine});
    try {
      await foldRead(t);
      t.posted.length = 0;
      // The new snapshot carries i4 as its head at the same revision (a carried member, 03.03 §8.1).
      await push(t, [members()[2]]);
      await t.frame();
      assert.deepEqual(loads(t), [{type: 'loadItems', ids: ['i4']}]);
      assert.match(await t.page.locator('#rows .wk-b').innerText(), /Loading…/);
      assert.doesNotMatch(await t.page.locator('#rows .wk-b').innerText(), /Couldn't load/);
      await push(t, [shellWhole(members()[2], 'ok  example.com/cache  0.41s')]);
      await answer(t, lastReq(t));
      await t.frame();
      assert.match(await t.page.locator('#rows .yx-tterm').innerText(), /ok {2}example\.com\/cache/);
      assert.equal(loads(t).length, 1, 'once');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: the open "Edited N files" card reads its runs again after a new snapshot left its edits out, and the open file its diff`, {skip: engine === 'webkit' ? skipWebKit : skip}, async () => {
    const t = await openPage({engine, width: 760});
    try {
      await load(t.page, conversation());
      await t.frame();
      await t.page.click('#rows .chg .hd');
      await t.frame();
      await push(t, members());
      await answer(t, lastReq(t));
      await t.frame();
      await t.page.click('#rows .chg .f >> nth=0');
      await t.frame();
      assert.deepEqual(loads(t), [{type: 'loadItems', runs: ['w:i2'], head: true}, {type: 'loadItems', ids: ['i3']}]);
      await push(t, [editWhole(members()[1])]);
      await answer(t, lastReq(t));
      await t.frame();
      assert.equal(await t.page.locator('#rows .chg .yx-diff tr.add').count(), 1);
      t.posted.length = 0;
      await snapshotWithout(t, ['i2', 'i3', 'i4']);
      await t.frame();
      assert.deepEqual(loads(t), [{type: 'loadItems', runs: ['w:i2'], head: true}], 'the open card reads its run again');
      assert.match(await t.page.locator('#rows .chg').innerText(), /Loading…/);
      await push(t, members());
      await answer(t, lastReq(t));
      await t.frame();
      assert.match(await t.page.locator('#rows .chg .f').first().innerText(), /src\/pages\.go/);
      assert.deepEqual(loads(t).slice(1), [{type: 'loadItems', ids: ['i3']}], 'the open file reads its edit again');
      await push(t, [editWhole(members()[1])]);
      await answer(t, lastReq(t));
      await t.frame();
      assert.equal(await t.page.locator('#rows .chg .yx-diff tr.add').count(), 1, 'its diff again');
      assert.equal(loads(t).length, 2);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a closed fold whose members a new snapshot left out reads nothing until it opens`, {skip: engine === 'webkit' ? skipWebKit : skip}, async () => {
    const t = await openPage({engine});
    try {
      await foldRead(t);
      await t.page.click('#rows .wk-h');
      await t.frame();
      t.posted.length = 0;
      await snapshotWithout(t, ['i2', 'i3', 'i4']);
      await t.frame();
      assert.deepEqual(loads(t), [], 'closed: nothing');
      await t.page.click('#rows .wk-h');
      await t.frame();
      assert.deepEqual(loads(t), [{type: 'loadItems', runs: ['w:i2'], head: true}], 'opened: its run');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });
}
