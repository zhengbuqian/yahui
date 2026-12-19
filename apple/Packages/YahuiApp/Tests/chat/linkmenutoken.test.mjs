// node --test apple/Packages/YahuiApp/Tests/chat/linkmenutoken.test.mjs
// The host's answer to a link's menu (`linkMenuAdd {token, items}`) belongs
// to the one opening of the menu that asked: it adds its rows to that menu
// while it is open, and to no other menu, however late it comes. A menu that
// never asks the host (a plain web link's, the touch "+" menu) takes no
// answer. Constructed protocol data. Chromium and WebKit.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, load, skip, skipWebKit} from './pagekit.mjs';

const text = s => [{type: 'text', body: {text: s}}];
const FORWARDED = 'a[data-link*="localhost:3000"]';
const WEB = 'a[data-link="https://example.org/docs"]';

async function setUp(engine) {
  const t = await openPage({engine, width: 900, height: 700});
  await load(t.page, {
    info: {cwd: '/w/proj'},
    capabilities: {available: ['prompt.submit'], unavailable: {}},
    items: [
      {id: 'a1', kind: 'assistant_message', phase: 'answer', final: true, turn_id: 'T1', position: '512', revision: '1',
        blocks: text('Open http://localhost:3000/app or https://example.org/docs to see it.')},
    ],
    turns: [{id: 'T1', position: '128', revision: '1', state: 'ended', outcome: 'completed', duration_ms: 1000}],
  });
  await t.page.evaluate(() => yahuiChat.setMeta({agentName: 'Codex', agentKind: 'codex', machine: 'machine-a', machineLocal: false, markHtml: ''}));
  await t.page.evaluate(() => yahuiChat.setComposer({mode: 'send', canSend: true, sendReason: null}));
  await t.page.evaluate(() => yahuiChat.setAttachments({chips: [], policy: {maxBytes: 1024 * 1024, maxCount: 10}}));
  await t.page.waitForSelector(FORWARDED);
  await t.frame();
  const rows = () => t.page.$$eval('.lkm .r b', e => e.map(x => x.textContent));
  const answer = token => t.page.evaluate(token => yahuiChat.linkMenuAdd({token, items: ['forwardCopy', 'forwardStop']}), token);
    // Opens the forwarded link's menu and returns the token it asked the host with.
  const askingMenu = async () => {
    await t.page.click(FORWARDED, {button: 'right'});
    return t.posted.filter(m => m.type === 'linkMenu').pop().token;
  };
  const close = async () => {
    await t.page.keyboard.press('Escape');
    assert.equal(await t.page.locator('.lkm').count(), 0, 'closed');
  };
  return Object.assign(t, {rows, answer, askingMenu, close});
}

for (const engine of ['chromium', 'webkit']) {
  const skipEngine = engine === 'webkit' ? skipWebKit : skip;

  test(`${engine}: the answer adds its rows to the menu that asked, while it is open`, {skip: skipEngine}, async () => {
    const t = await setUp(engine);
    try {
      const token = await t.askingMenu();
      assert.ok(token);
      await t.answer(token);
      assert.deepEqual(await t.rows(), ['Copy Link Address', 'Open Through Forward', 'Copy Forwarded Address', 'Stop Forwarding']);
      await t.close();
      await t.answer(token);
      assert.equal(await t.page.locator('.lkm').count(), 0, 'no menu opens for a late answer');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a late answer goes to no other menu: a plain web link's`, {skip: skipEngine}, async () => {
    const t = await setUp(engine);
    try {
      const token = await t.askingMenu();
      await t.close();
      await t.page.click(WEB, {button: 'right'});
      assert.equal(t.posted.filter(m => m.type === 'linkMenu').length, 1, 'a web link\'s menu asks nothing');
      await t.answer(token);
      assert.deepEqual(await t.rows(), ['Copy Link Address', 'Open Link']);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a late answer goes to no other menu: the touch "+" menu`, {skip: skipEngine}, async () => {
    const t = await setUp(engine);
    try {
      const token = await t.askingMenu();
      await t.close();
      await t.page.evaluate(() => { document.documentElement.dataset.input = 'touch'; });
      await t.page.click('#composer-add');
      assert.deepEqual(await t.rows(), ['Photo Library', 'Choose Files']);
      await t.answer(token);
      assert.deepEqual(await t.rows(), ['Photo Library', 'Choose Files']);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });
}
