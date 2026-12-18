// node --test apple/Packages/YahuiApp/Tests/chat/sendtip.test.mjs
// Send's tooltip is the page's own, as the context ring's is (contextring.test.mjs): it shows a moment after
// the pointer comes over Send, above it, and while the pointer rests there it follows Send's state, so
// "Sending the previous message…" becomes "Send (↩)" once sending is possible again, without the pointer
// moving. No system tooltip (`title`), whose words a browser keeps from when the pointer last moved. Gone when
// the pointer leaves, Send off or on. CONSTRUCTED data, Chromium and WebKit.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, load, longConversation, skip, skipWebKit} from './pagekit.mjs';

const BUSY = {mode: 'send', canSend: false, sendReason: 'input_busy'};
const SEND = {mode: 'send', canSend: true, sendReason: null};

for (const engine of ['chromium', 'webkit']) {
  test(`${engine}: Send's own tooltip follows its state while the pointer rests on it`, {skip: engine === 'webkit' ? skipWebKit : skip}, async () => {
    const t = await openPage({engine, width: 900, height: 700});
    try {
      const c = longConversation(2);
      c.capabilities = {available: [], unavailable: {'prompt.submit': 'input_busy'}};
      await load(t.page, c);
      await t.page.evaluate(c => yahuiChat.setComposer(c), BUSY);
      await t.page.fill('#composer-input', 'Please also list the largest file.');
      await t.frame();
      const tip = () => t.page.evaluate(() => {
        const b = document.querySelector('#composer-send'), el = document.querySelector('[role="tooltip"]');
        if (!el || !el.checkVisibility()) return null;
        const r = el.getBoundingClientRect(), s = b.getBoundingClientRect();
        return {text: el.textContent, above: r.bottom <= s.top + 1, inWindow: r.left >= 0 && r.right <= innerWidth && r.top >= 0,
          described: b.getAttribute('aria-describedby') === el.id};
      });
      const send = () => t.page.$eval('#composer-send', b => ({disabled: b.disabled, title: b.title, label: b.getAttribute('aria-label')}));
      assert.deepEqual(await send(), {disabled: true, title: '', label: 'Send'}, 'off, labelled, no system tooltip');

      // The pointer comes over Send while the previous message is on its way: nothing at once, then the reason.
      await t.page.hover('#composer-send', {force: true});
      assert.equal(await tip(), null, 'not at once');
      await t.page.waitForTimeout(350);
      const a = await tip();
      assert.ok(a && a.above && a.inWindow && a.described, JSON.stringify(a));
      assert.equal(a.text, 'Sending the previous message…');

      // The pointer rests; sending becomes possible: the shown tooltip says so.
      await t.page.evaluate(c => { yahuiChat.apply({header: {capabilities: {available: ['prompt.submit'], unavailable: {}}}}); yahuiChat.setComposer(c); }, SEND);
      await t.frame();
      assert.equal((await send()).disabled, false);
      const b = await tip();
      assert.ok(b && b.above && b.inWindow && b.described, JSON.stringify(b));
      assert.equal(b.text, 'Send (↩)');
      assert.equal((await send()).title, '');

      // Gone when the pointer leaves, Send on; and Send off.
      await t.page.mouse.move(5, 5);
      await t.frame();
      assert.equal(await tip(), null, 'gone when the pointer leaves');
      await t.page.evaluate(c => yahuiChat.setComposer(c), BUSY);
      await t.page.hover('#composer-send', {force: true});
      await t.page.waitForTimeout(350);
      assert.equal((await tip()).text, 'Sending the previous message…');
      await t.page.mouse.move(5, 5);
      await t.frame();
      assert.equal(await tip(), null, 'gone when the pointer leaves an off Send');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });
}
