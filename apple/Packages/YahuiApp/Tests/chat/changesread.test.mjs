// node --test apple/Packages/YahuiApp/Tests/chat/changesread.test.mjs
// "Edited N files" in the surface view (03.03 §8.1 "Opening"): the turn's edits are members of its runs,
// which the view does not carry. The card's title and counts come from `turn.summary`; it opens whenever
// the summary says files were edited and there are runs to read the list from. Opened, it reads the runs
// that hold edits (`files_changed`) as heads (paths and per-file counts); a file opened, the whole items of
// its edits (their diffs). A card never opened reads nothing. Plain node (projection only): no browser.
import test from 'node:test';
import assert from 'node:assert/strict';
import {createRequire} from 'node:module';

const require = createRequire(import.meta.url);
const P = require('../../Sources/ChatHost/Resources/Chat/projection.js');

const text = s => [{type: 'text', body: {text: s}}];
const at = (id, kind, p, extra) => Object.assign({id, kind, position: String(p), revision: '1', turn_id: 'T1'}, extra);
const SUMMARY = {tool_calls: 4, files_changed: 3, added_lines: 5, removed_lines: 1};
const turn = () => ({id: 'T1', position: '100', revision: '9', state: 'ended', outcome: 'completed', duration_ms: 62000, summary: SUMMARY});
// Two runs with edits and one without, split by a working message.
const runs = () => [
  at('w:i2', 'work', 200, {revision: '3', last_position: '300', tool_calls: 2, files_changed: 2, added_lines: 3, removed_lines: 1}),
  at('a4', 'assistant_message', 400, {phase: 'commentary', blocks: text('Now the cache.')}),
  at('w:i5', 'work', 500, {revision: '6', last_position: '600', tool_calls: 1, reasoning: 1}),
  at('w:i7', 'work', 700, {revision: '7', last_position: '700', tool_calls: 1, files_changed: 1, added_lines: 2, removed_lines: 0}),
];
// In the store's order (position, then id).
const conversation = extra => [at('p1', 'user_message', 100, {blocks: text('Cache the pages')}), ...runs(), ...(extra || []),
  at('a8', 'assistant_message', 800, {phase: 'answer', final: true, blocks: text('Pages are cached.')})].sort(P.cmpItem);
const editHead = (id, p, rev, files) => at(id, 'tool_call', p, {revision: rev, head: true, name: 'Edit', tool_kind: 'edit', state: 'succeeded', call_id: 'c' + id,
  display: {type: 'diff', files}});
// The members with edits as heads: each file's path, op and counts, no diff text.
const heads = () => [
  editHead('i2', 200, '2', [{path: '/w/src/pages.go', op: 'modify', added: 2, removed: 1}]),
  editHead('i3', 300, '3', [{path: '/w/src/pages.go', op: 'modify', added: 1, removed: 0}]),
  editHead('i7', 700, '7', [{path: '/w/src/cache.go', op: 'add', added: 2, removed: 0}]),
];
const changes = items => P.project({items, turns: {T1: turn()}}).rows.find(r => r.type === 'changes');
const asked = () => ({runs: new Map(), whole: new Map()});

test('surface view, members not read: the card has the summary\'s counts, no list, and the runs with edits to read it from', () => {
  const ch = changes(conversation());
  assert.ok(ch, 'a changes row');
  assert.deepEqual([ch.files_changed, ch.add, ch.del], [3, 5, 1], 'the title from the turn\'s summary');
  assert.deepEqual(ch.files, []);
  assert.deepEqual(ch.runs, ['w:i2', 'w:i7'], 'only the runs that hold edits');
  // Its heads read: the list, in first-touched order, with the per-file counts the heads carry.
  const loaded = changes(conversation(heads()));
  assert.deepEqual(loaded.files.map(f => [f.path, f.status, f.added, f.removed, f.parts.map(p => p.id)]),
    [['/w/src/pages.go', 'M', 3, 1, ['i2', 'i3']], ['/w/src/cache.go', 'A', 2, 0, ['i7']]]);
  assert.deepEqual(loaded.runs, ['w:i2', 'w:i7']);
  assert.notEqual(loaded.ver, ch.ver, 'drawn again when the heads come');
  // A head becoming whole draws the card again (same revision): its diff can be drawn.
  const whole = conversation(heads().map(h => h.id === 'i7' ? Object.assign({}, h, {head: undefined}) : h));
  assert.notEqual(changes(whole).ver, loaded.ver);
});

test('loadNeeds: a closed card reads nothing; open, its runs with edits as heads once; a file open, its edits whole', () => {
  const a = asked(), open = new Set(), isOpen = k => open.has(k);
  let rows = P.project({items: conversation(), turns: {T1: turn()}}).rows;
  assert.deepEqual(P.loadNeeds(rows, isOpen, a), {runs: [], since: [], ids: []}, 'never opened: nothing');
  const ch = rows.find(r => r.type === 'changes');
  open.add('ev:' + P.changesTarget(ch));
  assert.deepEqual(P.loadNeeds(rows, isOpen, a), {runs: ['w:i2', 'w:i7'], since: [], ids: []});
  assert.deepEqual(P.loadNeeds(rows, isOpen, a), {runs: [], since: [], ids: []}, 'asked once');
  // The heads came: nothing whole is read ahead for the card.
  rows = P.project({items: conversation(heads()), turns: {T1: turn()}}).rows;
  assert.deepEqual(P.loadNeeds(rows, isOpen, a), {runs: [], since: [], ids: []}, 'no whole item until a file opens');
  // pages.go opened: both its edits whole, once.
  const loaded = rows.find(r => r.type === 'changes');
  open.add('ev:' + P.changesTarget(loaded, '/w/src/pages.go'));
  assert.deepEqual(P.loadNeeds(rows, isOpen, a), {runs: [], since: [], ids: ['i2', 'i3']});
  assert.deepEqual(P.loadNeeds(rows, isOpen, a), {runs: [], since: [], ids: []}, 'asked once');
  // The Worked fold opened afterwards reads only the run the card did not.
  open.add(rows.find(r => r.type === 'fold').key);
  assert.deepEqual(P.loadNeeds(rows, isOpen, a).runs, ['w:i5']);
});

test('loadNeeds: while the card is open and a run of its moves, that run again since the newest edit held', () => {
  const a = asked(), open = new Set(), isOpen = k => open.has(k);
  let rows = P.project({items: conversation(heads()), turns: {T1: turn()}}).rows;
  open.add('ev:' + P.changesTarget(rows.find(r => r.type === 'changes')));
  assert.deepEqual(P.loadNeeds(rows, isOpen, a).runs, ['w:i2', 'w:i7']);
  const moved = conversation(heads()).map(m => m.id === 'w:i7' ? Object.assign({}, m, {revision: '10'}) : m);
  rows = P.project({items: moved, turns: {T1: turn()}}).rows;
  assert.deepEqual(P.loadNeeds(rows, isOpen, a), {runs: [], since: [{run: 'w:i7', since: '7'}], ids: []});
});

test('the full view: the list from the edits on record, nothing to read', () => {
  const edits = heads().map(h => Object.assign({}, h, {head: undefined}));
  const items = [at('p1', 'user_message', 100, {blocks: text('Cache the pages')}), ...edits, at('a8', 'assistant_message', 800, {phase: 'answer', final: true, blocks: text('Done.')})].sort(P.cmpItem);
  const ch = changes(items);
  assert.deepEqual(ch.files.map(f => f.path), ['/w/src/pages.go', '/w/src/cache.go']);
  assert.deepEqual(ch.runs, []);
  const open = new Set(['ev:' + P.changesTarget(ch), 'ev:' + P.changesTarget(ch, '/w/src/pages.go')]);
  assert.deepEqual(P.loadNeeds([ch], k => open.has(k), asked()), {runs: [], since: [], ids: []});
});

// A file opened whose edits are held as heads (render.js changesHtml): what the card says under it goes by the loader's
// state for those edits: Loading… while one is being read; failed, or not being read at all (a read that ended and
// left it a head), that the diff could not be loaded, with Retry. Never Loading… for a read that is not on its way.
test('a file opened, its edit a head: Loading… only while it is read; failed or not being read: Couldn\'t load the diff, with Retry', () => {
  const R = require('../../Sources/ChatHost/Resources/Chat/render.js');
  const items = conversation(heads());
  const ch = changes(items);
  const byId = new Map(items.map(i => [i.id, i]));
  const open = new Set(['ev:' + P.changesTarget(ch), 'ev:' + P.changesTarget(ch, '/w/src/cache.go')]);
  const wait = (busy, failed) => {
    const html = R.renderRow(ch, {ui: {isOpen: k => open.has(k)}, item: id => byId.get(id), cwd: '/w',
      loads: {busy: id => busy.includes(id), failed: id => failed.includes(id)}});
    return [...html.matchAll(/<div class="cw"[^>]*>(.*?)<\/div>/g)].map(m => m[1].replace(/<[^>]+>/g, '').replace(/\s+/g, ' ').trim());
  };
  assert.deepEqual(wait(['i7'], []), ['Loading…'], 'being read');
  assert.deepEqual(wait([], ['i7']), ["Couldn't load the diff · Retry"], 'failed');
  assert.deepEqual(wait([], []), ["Couldn't load the diff · Retry"], 'neither being read nor failed');
});

// The same for a row of the Worked fold opened while it is held as its head (render.js headWait): a tool call, a
// thinking row or a peer message. Loading… only while its whole item is being read; failed, or not being read at all,
// that its details could not be loaded, with Retry (`head-retry`, the item).
test('a fold row opened, held as its head: Loading… only while it is read; failed or not being read: Couldn\'t load the details, with Retry', () => {
  const R = require('../../Sources/ChatHost/Resources/Chat/render.js');
  const think = at('k6', 'reasoning', 550, {revision: '6', head: true, visibility: 'full'});
  const items = conversation([...heads(), think]);
  const fold = P.project({items, turns: {T1: turn()}}).rows.find(r => r.type === 'fold');
  assert.ok(fold && fold.items.some(m => m.id === 'i7') && fold.items.some(m => m.id === 'k6'), 'the fold holds the heads');
  const open = new Set([fold.key, 'tool:i7', 'think:k6']);
  const wait = (busy, failed) => {
    const html = R.renderRow(fold, {ui: {isOpen: k => open.has(k), more: () => 0}, cwd: '/w',
      loads: {busy: id => busy.includes(id), failed: id => failed.includes(id)}});
    return [...html.matchAll(/<div class="more"[^>]*>(.*?)<\/div>/g)].map(m => [m[1].replace(/<[^>]+>/g, '').replace(/\s+/g, ' ').trim(),
      (m[1].match(/data-act="head-retry" data-target="([^"]+)"/) || [])[1] || null]);
  };
  // In the fold's order: the thinking row (k6), then the edit (i7).
  assert.deepEqual(wait(['i7', 'k6'], []), [['Loading…', null], ['Loading…', null]], 'being read');
  assert.deepEqual(wait(['k6'], ['i7']), [['Loading…', null], ["Couldn't load the details · Retry", 'i7']], 'failed');
  assert.deepEqual(wait([], []), [["Couldn't load the details · Retry", 'k6'], ["Couldn't load the details · Retry", 'i7']], 'neither being read nor failed');
});
