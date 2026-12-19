// node --test apple/Packages/YahuiApp/Tests/chat/uploadwait.test.mjs
// A send pressed while uploads run waits for them (docs/01-overview/01.07),
// and it belongs to the conversation and the chips it was pressed with: the
// page reset to another conversation (a carried draft included) ends it, and
// an attachment push that no longer holds those chips ends it. The host shows
// another conversation as reset, launch, then that conversation's chips (an
// empty list when it has none). Constructed data. Chromium and WebKit.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, longConversation, skip, skipWebKit} from './pagekit.mjs';

const SEND = {mode: 'send', canSend: true, sendReason: null};
const POLICY = {maxBytes: 20 * 1024 * 1024, maxCount: 10};
const UPLOADING = {id: 'a1', name: 'shot.png', size: 4000, sent: 1000, state: 'uploading'};
const READY = {id: 'a1', name: 'shot.png', size: 4000, sent: 4000, state: 'ready'};

for (const engine of ['chromium', 'webkit']) {
  const opt = {skip: engine === 'webkit' ? skipWebKit : skip};

  async function setUp() {
    const t = await openPage({engine, width: 800, height: 700});
    await t.page.evaluate(c => { window.__conv = c; }, longConversation(1));
    // The host's order for a conversation shown: reset, then the record, the composer and the chips.
    const show = async (o, chips = []) => {
      await t.page.evaluate(([o, comp, chips, policy]) => {
        const c = window.__conv;
        yahuiChat.setMeta({agentName: 'Codex', agentKind: 'codex', provider: 'codex', machine: 'm', home: '/h', markHtml: ''});
        yahuiChat.reset(o);
        yahuiChat.apply({header: {turns: c.turns, info: {}, live: null, capabilities: {available: ['prompt.submit'], unavailable: {}}, has_more: false}, upserts: c.items.map(i => JSON.stringify(i))});
        yahuiChat.setComposer(comp);
        yahuiChat.setAttachments({chips, policy});
      }, [o, SEND, chips, POLICY]);
      await t.frame();
    };
    const push = async chips => { await t.page.evaluate(([chips, policy]) => yahuiChat.setAttachments({chips, policy}), [chips, POLICY]); await t.frame(); };
    const sends = () => t.posted.filter(m => m.type === 'send');
    const queued = async () => JSON.parse(await t.page.evaluate(() => yahuiChat.attachments())).queued;
    const box = () => t.page.$eval('#composer-input', ta => ({value: ta.value, readOnly: ta.readOnly}));
    // Conversation A: text, an upload running, Return: the send waits for it.
    const pressInA = async () => {
      await show({draftKey: 'm/a', draft: ''}, [UPLOADING]);
      await t.page.click('#composer-input');
      await t.page.keyboard.insertText('For A');
      await t.page.keyboard.press('Enter');
      await t.frame();
      assert.equal(sends().length, 0);
      assert.equal(await queued(), true, 'waits for the upload');
    };
    return Object.assign(t, {show, push, sends, queued, box, pressInA});
  }

  test(`${engine}: a waiting send ends when the pane shows another conversation`, opt, async () => {
    const t = await setUp();
    try {
      await t.pressInA();
      await t.show({draftKey: 'm/b', draft: 'B draft'}, []);
      assert.equal(t.sends().length, 0, 'nothing sent in B without a press there');
      assert.equal(await t.queued(), false);
      assert.deepEqual(await t.box(), {value: 'B draft', readOnly: false}, 'B\'s draft, still editable');
      // A's upload ends after the switch: still nothing.
      await t.push([READY]);
      assert.equal(t.sends().length, 0, 'the late completion sends nothing');
      await t.page.click('#composer-input');
      await t.page.keyboard.press('End');
      await t.page.keyboard.insertText(' more');
      assert.equal((await t.box()).value, 'B draft more');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a waiting send ends when the upload's completion comes after the switch`, opt, async () => {
    const t = await setUp();
    try {
      await t.pressInA();
      await t.page.evaluate(() => yahuiChat.reset({draftKey: 'm/b', draft: 'B draft'}));
      await t.push([READY]);
      assert.equal(t.sends().length, 0);
      assert.deepEqual(await t.box(), {value: 'B draft', readOnly: false});
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a waiting send ends when the draft is carried to another conversation`, opt, async () => {
    const t = await setUp();
    try {
      await t.pressInA();
      await t.show({draftKey: 'm/c', draft: '', carry: true}, [{...UPLOADING, id: 'a2'}]);
      await t.push([{...READY, id: 'a2'}]);
      assert.equal(t.sends().length, 0, 'the carried draft waits for a press');
      assert.deepEqual(await t.box(), {value: 'For A', readOnly: false});
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a waiting send ends when its chip is gone; it goes when its upload finishes`, opt, async () => {
    const t = await setUp();
    try {
      await t.pressInA();
      // A list without the chip it waited for (removed, another one in its place).
      await t.push([{...READY, id: 'a2'}]);
      assert.equal(t.sends().length, 0, 'not sent with other chips');
      assert.equal(await t.queued(), false);
      // The normal case: queued again with a chip uploading, sent when it is ready.
      await t.push([{...UPLOADING, id: 'a3'}]);
      await t.page.click('#composer-input');
      await t.page.keyboard.press('Enter');
      await t.push([{...READY, id: 'a3'}]);
      assert.deepEqual(t.sends().map(m => [m.text, m.attachments]), [['For A', ['a3']]]);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });
}
