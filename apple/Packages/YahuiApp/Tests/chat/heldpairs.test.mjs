// node --test apple/Packages/YahuiApp/Tests/chat/heldpairs.test.mjs
// The agent's held messages (`live.queue`) and this page's sends are paired at most one to one. A held
// message that names its command (`command_id`) pairs with that send only; one that names none pairs by its
// exact text (white space run together, no prefix), with one send at most. So one send never hides several
// held messages of the same text, a held message whose text only starts the same never marks a send as held,
// a send the record already shows is never drawn again as Queued, and a held message whose `delivery` is
// neither `queued` nor `steer` is not drawn. Constructed protocol data only. Chromium and WebKit.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, load, longConversation, skip, skipWebKit} from './pagekit.mjs';

const SEND = {mode: 'send', canSend: true, sendReason: null};
const TEXT = 'Please also list the largest file.';
const entry = x => Object.assign({commandId: 'c1', kind: 'prompt.submit', text: TEXT, receipt: 'delivered', resolved: false, unseen: false}, x);
const live = queue => ({activity: {state: 'working'}, requests: [], queue, schedules: [], settings: [], tasks: []});

async function setUp(engine) {
  const t = await openPage({engine, width: 900, height: 800});
  const c = longConversation(2);
  c.live = live([]);
  c.capabilities = {available: ['prompt.submit', 'agent.interrupt'], unavailable: {}};
  await load(t.page, c);
  await t.page.evaluate(m => yahuiChat.setMeta(m), {agentName: 'Codex', agentKind: 'codex', provider: 'codex', machine: 'm', home: '/h', markHtml: ''});
  await t.page.evaluate(c => yahuiChat.setComposer(c), SEND);
  await t.frame();
  const flat = s => s.replace(/\s+/g, ' ').trim();
  const tray = async () => { await t.frame(); return flat(await t.page.$eval('#tray', e => e.innerText)); };
  const dock = async () => { await t.frame(); return t.page.$$eval('#dock-activity .yx-qi', es => es.map(e => e.querySelector('.state').textContent + ' ' + e.querySelector('.tx').textContent)); };
  const sent = async () => { await t.frame(); return t.page.evaluate(() => [...document.querySelectorAll('#rows [data-sent]')].map(e => [e.closest('.row').dataset.key, e.dataset.sent])); };
  const set = async o => { await t.page.evaluate(o => yahuiChat.setOutbox(o), o); await t.frame(); };
  const agentQueue = async q => { await t.page.evaluate(l => yahuiChat.apply({header: {live: l}}), live(q)); await t.frame(); };
  return Object.assign(t, {tray, dock, sent, set, agentQueue});
}

for (const engine of ['chromium', 'webkit']) {
  const opts = {skip: engine === 'webkit' ? skipWebKit : skip};

  test(`${engine}: two held messages of the same text and one send: the send takes one, the other stays in the dock`, opts, async () => {
    const t = await setUp(engine);
    try {
      await t.set([entry({})]);
      await t.agentQueue([{id: 'screen:0', text: {text: TEXT}, delivery: 'queued'}, {id: 'screen:1', text: {text: TEXT}, delivery: 'queued'}]);
      assert.match(await t.tray(), /^Queued Please also list the largest file\./);
      assert.deepEqual(await t.dock(), [`At agent ${TEXT}`]);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a held message whose text only starts the same does not mark the send as held`, opts, async () => {
    const t = await setUp(engine);
    try {
      await t.set([entry({})]);
      await t.agentQueue([{id: 'screen:0', text: {text: 'Please also list'}, delivery: 'queued'}]);
      assert.equal(await t.tray(), '');
      assert.deepEqual(await t.sent(), [['sent:c1', 'delivered']]);
      assert.deepEqual(await t.dock(), ['At agent Please also list']);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a held message that names a command pairs by it alone`, opts, async () => {
    const t = await setUp(engine);
    try {
      await t.set([entry({})]);
      // Another command's message with the same text: not this send's.
      await t.agentQueue([{id: 'q0', text: {text: TEXT}, delivery: 'queued', command_id: 'c-other'}]);
      assert.equal(await t.tray(), '');
      assert.deepEqual(await t.sent(), [['sent:c1', 'delivered']]);
      assert.deepEqual(await t.dock(), [`At agent ${TEXT}`]);
      // Its own, whatever text the agent shows: held, and not in the dock.
      await t.agentQueue([{id: 'q0', text: {text: 'Please also…'}, delivery: 'steer', command_id: 'c1'}]);
      assert.match(await t.tray(), /^Steering /);
      assert.deepEqual(await t.dock(), []);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a send the record already shows is not drawn again as Queued`, opts, async () => {
    const t = await setUp(engine);
    try {
      await t.set([entry({})]);
      assert.deepEqual(await t.sent(), [['sent:c1', 'delivered']]);
      // The record shows it; the agent's queue shows a message of the same text (another one, or a stale read).
      await t.page.evaluate(([text, l]) => yahuiChat.apply({header: {live: l},
        upserts: [JSON.stringify({id: 'u9', kind: 'user_message', position: String(99 * 256), revision: '1', blocks: [{type: 'text', body: {text}}]})]}),
        [TEXT, live([{id: 'screen:0', text: {text: TEXT}, delivery: 'queued'}])]);
      assert.equal(await t.tray(), '');
      assert.deepEqual(await t.sent(), [], 'the record\'s message stands for it');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: a held message with a delivery word other than queued or steer is not drawn`, opts, async () => {
    const t = await setUp(engine);
    try {
      await t.agentQueue([{id: 'q0', text: {text: 'then run the linters'}, delivery: 'queue'}, {id: 'q1', text: {text: 'and the tests'}}]);
      assert.deepEqual(await t.dock(), []);
      // Nor does it mark a send as held.
      await t.set([entry({text: 'then run the linters'})]);
      assert.equal(await t.tray(), '');
      assert.deepEqual(await t.sent(), [['sent:c1', 'delivered']]);
      await t.agentQueue([{id: 'q0', text: {text: 'then run the linters'}, delivery: 'queued'}]);
      assert.match(await t.tray(), /^Queued then run the linters/);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  // Held messages the agent takes together and records as one user message (their texts, one per paragraph): the
  // message shows each of them. In the frame of the one update that records it with its answer and empties the
  // outbox, no bubble is left, the message is drawn once and the answer under it.
  const NOTES = ['Alpha note: the kite is blue.', 'Bravo note: the lantern is green.', 'Charlie note: the boat is red.'];
  const user = (id, pos, text) => JSON.stringify({id, kind: 'user_message', position: String(pos * 256), revision: '1', blocks: [{type: 'text', body: {text}}]});
  const answer = (id, pos, text) => JSON.stringify({id, kind: 'assistant_message', position: String(pos * 256), revision: '1', blocks: [{type: 'text', body: {text}}]});
  const keys = t => t.page.$$eval('#rows .row', es => es.map(e => e.dataset.key));
  /** Held (Queued), then taken by the agent: no longer held, not recorded yet. */
  async function taken(t, texts) {
    await t.set(texts.map((text, i) => entry({commandId: 'c' + i, text, queue: 'queued'})));
    await t.agentQueue(texts.map((text, i) => ({id: 'q' + i, text: {text}, delivery: 'queued', command_id: 'c' + i})));
    assert.equal((await t.tray()).match(/Queued/g).length, texts.length);
    await t.agentQueue([]);
    await t.set(texts.map((text, i) => entry({commandId: 'c' + i, text})));
    assert.deepEqual(await t.sent(), texts.map((_, i) => ['sent:c' + i, 'delivered']));
  }

  for (const n of [2, 3]) {
    test(`${engine}: one message that holds ${n} sends takes all their places in the frame that draws it`, opts, async () => {
      const t = await setUp(engine);
      try {
        const texts = NOTES.slice(0, n);
        await taken(t, texts);
        await t.page.evaluate(([u, a, l]) => { yahuiChat.apply({header: {live: l}, upserts: [u, a]}); yahuiChat.setOutbox([]); },
          [user('u-joined', 1000, texts.join('\n\n')), answer('a-joined', 1001, 'All of them noted.'), live([])]);
        assert.deepEqual(await t.sent(), []);
        assert.doesNotMatch(await t.tray(), /Queued/);
        const k = await keys(t);
        assert.equal(k.filter(x => x === 'u-joined').length, 1);
        assert.ok(k.indexOf('u-joined') < k.indexOf('a-joined'), k.join(' '));
        assert.deepEqual(t.errors, []);
      } finally { await t.browser.close(); }
    });
  }

  test(`${engine}: a message that holds one of two sends releases that one; the other stays Queued`, opts, async () => {
    const t = await setUp(engine);
    try {
      await t.set([entry({commandId: 'c0', text: NOTES[0]}), entry({commandId: 'c1', text: NOTES[1], queue: 'queued'})]);
      await t.agentQueue([{id: 'q1', text: {text: NOTES[1]}, delivery: 'queued', command_id: 'c1'}]);
      assert.deepEqual(await t.sent(), [['sent:c0', 'delivered']]);
      await t.page.evaluate(([u, l]) => yahuiChat.apply({header: {live: l}, upserts: [u]}),
        [user('u-one', 1000, NOTES[0] + '\nAnd one more line typed in the terminal.'), live([{id: 'q1', text: {text: NOTES[1]}, delivery: 'queued', command_id: 'c1'}])]);
      assert.deepEqual(await t.sent(), []);
      assert.match(await t.tray(), /^Queued Bravo note/);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: an unrelated message releases nothing, and is drawn under the bubbles that wait for their record`, opts, async () => {
    const t = await setUp(engine);
    try {
      await taken(t, NOTES.slice(0, 2));
      await t.set([]);
      await t.page.evaluate(([u, a]) => yahuiChat.apply({upserts: [u, a]}), [user('u-other', 1000, 'Something else entirely.'), answer('a-other', 1001, 'Noted the other thing.')]);
      assert.deepEqual(await t.sent(), [['sent:c0', 'delivered'], ['sent:c1', 'delivered']]);
      const k = await keys(t);
      assert.ok(k.indexOf('sent:c1') < k.indexOf('u-other') && k.indexOf('u-other') < k.indexOf('a-other'), k.join(' '));
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  // A long message the agent shows cut: the source ties its held message to the send (`command_id`, the send's
  // whole text): one entry, the whole text, Queued with Edit and Send now. One shown cut that no send is known
  // for (`text_cut`): in the dock as shown, Send now without Edit (its text is not the message's).
  test(`${engine}: a held message tied to its send is one entry; a cut one offers no Edit`, opts, async () => {
    const t = await setUp(engine);
    try {
      const whole = 'Tidy the drawer: pens on the left, pencils in the middle, erasers on the right, and the clips in the box.';
      await t.page.evaluate(() => yahuiChat.apply({header: {capabilities: {available: ['prompt.submit', 'agent.interrupt', 'agent.steer', 'agent.edit_queued'], unavailable: {}}}}));
      await t.set([entry({text: whole})]);
      await t.agentQueue([{id: 'screen:0', text: {text: whole}, delivery: 'queued', command_id: 'c1'}]);
      assert.match(await t.tray(), new RegExp(`^Queued ${whole.replace(/[.]/g, '\\.')}`));
      const acts = sel => t.page.$$eval(sel, es => es.map(e => e.dataset.act));
      assert.deepEqual(await acts('#tray .yx-qi [data-act]'), ['edit-queued', 'steer']);
      assert.deepEqual(await t.dock(), []);
      assert.deepEqual(await t.sent(), []);
      const cut = 'Water the plants on the sill and th...';
      await t.agentQueue([{id: 'screen:0', text: {text: whole}, delivery: 'queued', command_id: 'c1'}, {id: 'screen:1', text: {text: cut}, delivery: 'queued', text_cut: true}]);
      assert.deepEqual(await t.dock(), [`At agent ${cut}`]);
      assert.deepEqual(await acts('#dock-activity .yx-qi [data-act]'), ['steer']);
      // The same row not cut: Edit too.
      await t.agentQueue([{id: 'screen:1', text: {text: cut}, delivery: 'queued'}]);
      assert.deepEqual(await acts('#dock-activity .yx-qi [data-act]'), ['edit-queued', 'steer']);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });
}
