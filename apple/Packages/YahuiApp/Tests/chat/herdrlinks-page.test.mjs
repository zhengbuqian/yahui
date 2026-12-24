// node --test apple/Packages/YahuiApp/Tests/chat/herdrlinks-page.test.mjs
// A Herdr address in a user's or an agent's message is a link with its own mark; a click, a tap or Enter on it
// posts `herdrAddress {address}` with the address as written (the host finds the pane and asks before the
// jump). The same text in a tool's output is no link. Constructed protocol data. Chromium and WebKit.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, load, skip, skipWebKit} from './pagekit.mjs';

const text = s => [{type: 'text', body: {text: s}}];
function conversation() {
  return {
    info: {cwd: '/w/proj'},
    items: [
      {id: 'u1', kind: 'user_message', turn_id: 'T1', position: '256', revision: '1', blocks: text('Read machine-a:w11:tF:p2T please')},
      {id: 'c1', kind: 'tool_call', turn_id: 'T1', position: '384', revision: '1', name: 'Bash', state: 'succeeded',
        display: {type: 'shell', command: 'echo w1:t9:p9', exit_code: 0}, output: {text: 'w1:t9:p9'}},
      {id: 'a1', kind: 'assistant_message', phase: 'answer', final: true, turn_id: 'T1', position: '512', revision: '1',
        blocks: text('It waits in `tA:pZ`; the other one is w1G:t2:p5.')},
    ],
    turns: [{id: 'T1', position: '128', revision: '1', state: 'ended', outcome: 'completed', duration_ms: 1000}],
  };
}
const posts = t => t.posted.map(m => typeof m === 'string' ? JSON.parse(m) : m).filter(m => m.type === 'herdrAddress');

for (const engine of ['chromium', 'webkit']) {
  const sk = engine === 'webkit' ? skipWebKit : skip;

  test(`${engine}: addresses in messages are links that post the address`, {skip: sk}, async () => {
    const t = await openPage({engine, width: 900, height: 700});
    try {
      await load(t.page, conversation());
      await t.frame();
      const links = await t.page.evaluate(() => [...document.querySelectorAll('a.lk-herdr')].map(a => {
        const c = getComputedStyle(a), b = getComputedStyle(a, '::before');
        return {address: a.dataset.target, text: a.textContent, title: a.title, underline: c.textDecorationLine,
          icon: (b.webkitMaskImage || b.maskImage || '').includes('svg'), user: !!a.closest('.node-user')};
      }));
      assert.deepEqual(links.map(l => [l.address, l.user]), [['machine-a:w11:tF:p2T', true], ['tA:pZ', false], ['w1G:t2:p5', false]],
        "the user's and the agent's; the tool's output has none");
      for (const l of links) {
        assert.equal(l.text, l.address);
        assert.equal(l.title, l.address);
        assert.equal(l.underline, 'underline', l.address);
        assert.ok(l.icon, `${l.address}: its mark`);
      }
      assert.equal(await t.page.locator('a.lk-herdr code').count(), 1, 'the code span keeps its code');
      t.posted.length = 0;
      await t.page.click('a.lk-herdr[data-target="machine-a:w11:tF:p2T"]');
      await t.page.click('a.lk-herdr[data-target="tA:pZ"]');
      await t.page.focus('a.lk-herdr[data-target="w1G:t2:p5"]');
      await t.page.keyboard.press('Enter');
      await t.frame();
      assert.deepEqual(posts(t), [
        {type: 'herdrAddress', address: 'machine-a:w11:tF:p2T'},
        {type: 'herdrAddress', address: 'tA:pZ'},
        {type: 'herdrAddress', address: 'w1G:t2:p5'},
      ]);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: phone: a tap on an address posts it`, {skip: sk}, async () => {
    const t = await openPage({engine, width: 390, height: 700, touch: true});
    try {
      await t.page.evaluate(() => { document.documentElement.dataset.input = 'touch'; });
      await load(t.page, conversation());
      await t.frame();
      t.posted.length = 0;
      await t.page.tap('a.lk-herdr[data-target="w1G:t2:p5"]');
      await t.frame();
      assert.deepEqual(posts(t), [{type: 'herdrAddress', address: 'w1G:t2:p5'}]);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });
}
