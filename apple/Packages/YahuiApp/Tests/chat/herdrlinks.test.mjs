// node --test apple/Packages/YahuiApp/Tests/chat/herdrlinks.test.mjs
// Herdr addresses in the text of a user's or an agent's message are links (render.js herdrText): the three
// forms Copy Herdr Address writes (`machine:workspace:tab:pane`, `workspace:tab:pane`, `tab:pane`), found by
// their shape only, never inside a URL, a path, a longer word or a fenced code block; a code span that is one
// address links too. Other Markdown (plans, messages between agents) links none. Pure: no browser.
import test from 'node:test';
import assert from 'node:assert/strict';
import {createRequire} from 'node:module';

const require = createRequire(import.meta.url);
globalThis.marked = require('../../Sources/ChatHost/Resources/Chat/vendor/marked.min.js');
const R = require('../../Sources/ChatHost/Resources/Chat/render.js');

const linked = html => [...html.matchAll(/<a class="lk lk-herdr"[^>]*data-target="([^"]*)"[^>]*>(.*?)<\/a>/g)].map(m => m[1]);
const md = s => R.mdBlocks(s, null, {herdr: true}).map(b => b.html).join('');

test('the three forms, each as written', () => {
  assert.deepEqual(R.herdrAddresses('go to machine-a:w1G:t2:p4 now'), ['machine-a:w1G:t2:p4']);
  assert.deepEqual(R.herdrAddresses('see w1G:t2:p4, then t3:p10.'), ['w1G:t2:p4', 't3:p10']);
  assert.deepEqual(R.herdrAddresses('(t1:p2) and "t1:p3"'), ['t1:p2', 't1:p3']);
  assert.deepEqual(R.herdrAddresses('studio.local:w1:t1:p1'), ['studio.local:w1:t1:p1'], 'a machine name with dots');
  assert.deepEqual(R.herdrAddresses('t2:p4'), ['t2:p4'], 'the whole text');
});

test("Herdr's IDs: digits and capital letters without I, L, O, U after w, t, p", () => {
  for (const a of ['machine-a:w11:tF:p2T', 'w11:tF:p2T', 'tF:p2T', 'tA:pZ', 'w1:t0:p10']) {
    assert.deepEqual(R.herdrAddresses(`go to ${a} now`), [a], a);
    assert.deepEqual(linked(md('in `' + a + '`')), [a], 'a code span: ' + a);
  }
  for (const s of ['text:plain', 'tI:p1', 'tL:pO', 'ta:p1', 'time:pm', 'tF:p2t']) {
    assert.deepEqual(R.herdrAddresses(`go to ${s} now`), [], s);
    assert.deepEqual(linked(md('in `' + s + '`')), [], 'a code span: ' + s);
  }
});

test('boundaries: no address inside URLs, paths, times, IPv6, words or longer addresses', () => {
  for (const s of [
    'https://example.com/t1:p2', 'http://machine-a:w1:t2:p3/x', 'file:///tmp/t1:p2', '/Users/example/t1:p2', '~/t1:p2', './w1:t1:p1',
    '12:30:45', 'at 09:15', 'fe80::1:2', '2001:db8::t1:p2', 'key:value:other', 'a:b:c:d', 'xt1:p2', 't1:p2_x', 't1:p2:p3',
    'w1:t2', 'machine-a:t1:p2', 'mail@t1:p2', 't1:p2/x', 't1:p2.rs', 'tab:pane', 'w:t:p', 'one:two:t1:p2', 't1:p2-3', 'C:\\t1:p2',
  ]) assert.deepEqual(R.herdrAddresses(s), [], s);
  // `machine:t:p` is not a form (a prefix is left out only from the left), so nothing in it is taken.
  assert.deepEqual(R.herdrAddresses('machine-a:t1:p2'), []);
});

test("a user's plain text: addresses and URLs both linked, the rest escaped", () => {
  const h = R.linkifyText('<b> https://example.com/a and machine-a:w1:t2:p3', {herdr: true});
  assert.deepEqual(linked(h), ['machine-a:w1:t2:p3']);
  assert.match(h, /&lt;b&gt;/);
  assert.match(h, /class="lk lk-web"/);
  assert.match(h, /title="machine-a:w1:t2:p3"/);
  assert.match(h, /role="link" tabindex="0" data-act="herdr"/);
  assert.deepEqual(linked(R.linkifyText('t1:p2')), [], 'not asked for: not linked');
});

test('Markdown: plain text and code spans link, fenced blocks, links and other code spans do not', () => {
  assert.deepEqual(linked(md('Look at **machine-a:w1:t2:p3** and `t1:p2`.')), ['machine-a:w1:t2:p3', 't1:p2']);
  const span = md('In `w1:t2:p3`.');
  assert.match(span, /<a class="lk lk-herdr"[^>]*><code>w1:t2:p3<\/code><\/a>/, 'the link around the code');
  assert.deepEqual(linked(md('`herdr pane read w1:p3` and `t1:p2 x`')), [], 'a code span that is more than an address');
  assert.deepEqual(linked(md('```\nmachine-a:w1:t2:p3\n```')), [], 'a fenced block');
  assert.deepEqual(linked(md('    t1:p2')), [], 'an indented code block');
  assert.deepEqual(linked(md('[t1:p2](https://example.com/x) and [`t1:p3`](https://example.com/y)')), [], 'inside a link');
  assert.deepEqual(linked(md('a_t1:p2 and snake_case t1:p3')), ['t1:p3']);
  assert.deepEqual(linked(md('- t1:p2\n- w1:t1:p3\n\n| a |\n|---|\n| t2:p1 |')), ['t1:p2', 'w1:t1:p3', 't2:p1'], 'lists and tables');
  assert.deepEqual(linked(md('see https://example.com/t1:p2 and /tmp/w1:t1:p2')), [], 'URLs and paths in Markdown');
  // The same text without `herdr` (a plan, a message between agents): no address linked, and its cache apart.
  const cache = new Map();
  assert.deepEqual(linked(R.mdBlocks('Pane t1:p2', cache, {herdr: true})[0].html), ['t1:p2']);
  assert.deepEqual(linked(R.mdBlocks('Pane t1:p2', cache)[0].html), []);
  assert.deepEqual(linked(R.mdBlocks('Pane t1:p2', cache, {herdr: true})[0].html), ['t1:p2']);
  assert.deepEqual(linked(R.mdBlocks('`t1:p2`', cache)[0].html), [], 'a code span without `herdr`');
});

test("only a user's and an agent's message link addresses", () => {
  const ctx = {md: new Map(), cwd: '/w', content: () => null, request: () => {}, ui: {isOpen: () => false, more: () => 0}};
  const text = s => [{type: 'text', body: {text: s}}];
  assert.deepEqual(linked(R.answerBlocks({id: 'a1', kind: 'assistant_message', blocks: text('Done in w1:t2:p3.')}, ctx).map(b => b.html).join('')), ['w1:t2:p3']);
  assert.deepEqual(linked(R.answerBlocks({id: 'x1', kind: 'other', blocks: text('Done in w1:t2:p3.')}, ctx).map(b => b.html).join('')), []);
});
