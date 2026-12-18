// node --test apple/Packages/YahuiApp/Tests/chat/imageshape.test.mjs
// An image whose size is known keeps its thumbnail's shape in every state: while its bytes are read, at the moment
// they arrive and the image is not yet decoded, and once it is shown. The image's row never changes height, so the
// list following the bottom stays at the bottom, and a row being read in the history does not move, nor does anything
// below the image. Before, the box lost its shape when the bytes arrived (the 72 px square until the image decoded):
// the row shrank and grew back, and the list ended above the bottom. A message's image (its size in the record) and a
// Markdown image (its size stated by the read's first chunk). Every redraw is sampled as it happens (a mutation
// observer, before the frame is painted) and on every frame. CONSTRUCTED data, image bytes made in the page;
// Chromium and WebKit.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openPage, load, longConversation, skip, skipWebKit} from './pagekit.mjs';

const BIG = {id: 'c-big', version: '1', size: 400000, mime: 'image/png'};
const PLOT = '/work/app/out/plot.png';
// The thumbnails' boxes: the image's shape at most 160 px high, and the 1 px border (800×1100, 600×300).
const BOXES = [[118, 162], [322, 162]];

/** `before` turns, the turn with the images (a user's 800×1100 image, an answer with a 600×300 Markdown image),
 *  then `after` turns. */
function conversation(before, after) {
  const c = longConversation(before + 1 + after);
  const i = c.items.findIndex(x => x.id === 'p' + before);
  c.items[i] = Object.assign({}, c.items[i], {blocks: [{type: 'text', body: {text: 'This one'}},
    {type: 'image', name: 'big.png', mime: 'image/png', size: BIG.size, width: 800, height: 1100, content: BIG}]});
  const a = c.items.findIndex(x => x.id === 'a' + before);
  c.items[a] = Object.assign({}, c.items[a], {blocks: [{type: 'text', body: {text: 'The plot:\n\n![plot](out/plot.png)\n\n' + 'More text. '.repeat(20)}}]});
  return Object.assign(c, {info: {cwd: '/work/app'}});
}

/** Until no row slides and the rows stand still for three frames (the shimmer runs on); at most 3 s. */
const atRest = t => t.page.evaluate(() => new Promise(done => {
  let last = null, same = 0, n = 0;
  const tick = () => {
    const rows = [...document.querySelectorAll('#rows > .row')];
    const now = JSON.stringify(rows.map(r => { const b = r.getBoundingClientRect(); return [b.top, b.height]; }));
    const sliding = rows.some(r => r.getAnimations().length);
    same = !sliding && now === last ? same + 1 : 0; last = now;
    if (same >= 3 || ++n > 180) done(); else requestAnimationFrame(tick);
  };
  requestAnimationFrame(tick);
}));

/** From now on the page is sampled at every change of the rows (a mutation observer: the state the next frame
 *  paints) and at every frame: each row's top in the list and its height, the list's distance from its bottom, each
 *  thumbnail's box and whether its image is there and decoded. */
const watch = page => page.evaluate(() => {
  const sc = document.getElementById('scroller');
  window.__samples = [];
  const sample = why => {
    const top = sc.getBoundingClientRect().top, rows = {};
    for (const r of document.querySelectorAll('#rows > .row')) { const b = r.getBoundingClientRect(); rows[r.dataset.key] = [b.top - top, b.height]; }
    window.__samples.push({why, rows, gap: sc.scrollHeight - sc.scrollTop - sc.clientHeight,
      thumbs: [...document.querySelectorAll('.yx-thumb[data-act="img"]')].map(el => {
        const b = el.getBoundingClientRect(), img = el.querySelector('img');
        return {box: [Math.round(b.width), Math.round(b.height)], img: !!img, decoded: !!img && img.naturalWidth > 0};
      })});
  };
  sample('before');
  window.__mo = new MutationObserver(() => sample('mutation'));
  window.__mo.observe(document.getElementById('rows'), {childList: true, subtree: true, attributes: true, characterData: true});
  window.__frames = true;
  const tick = () => { if (!window.__frames) return; sample('frame'); requestAnimationFrame(tick); };
  requestAnimationFrame(tick);
});
const samples = page => page.evaluate(() => { window.__mo.disconnect(); window.__frames = false; return window.__samples; });

/** Once both thumbnails are drawn: the Markdown image's size stated by its read, then at rest. The two requests and
 *  the keys of the images' rows. */
async function sized(t) {
  await t.page.waitForFunction(() => document.querySelectorAll('.yx-thumb[data-act="img"]').length === 2, null, {timeout: 5000})
    .catch(async e => { throw new Error(`both thumbnails drawn: ${await t.page.evaluate(() => yahuiChat.debug())}`, {cause: e}); });
  const reads = t.posted.filter(m => m.type === 'readContent');
  const big = reads.find(m => m.id === BIG.id), plot = reads.find(m => m.id === 'att:' + PLOT);
  assert.ok(big && plot, 'both images are read');
  await t.page.evaluate(req => yahuiChat.contentSize(req, {width: 600, height: 300}), plot.req);
  await atRest(t);
  const keys = await t.page.evaluate(() => [...document.querySelectorAll('.yx-thumb[data-act="img"]')].map(el => el.closest('.row').dataset.key));
  return {big: big.req, plot: plot.req, keys};
}
/** The bytes of both images arrive (canvases of their sizes), in one task; then until both are decoded and drawn,
 *  at rest. Every sample taken meanwhile. */
async function deliver(t, s) {
  await watch(t.page);
  await t.page.evaluate(([big, plot, size]) => {
    const png = (w, h) => { const cv = document.createElement('canvas'); cv.width = w; cv.height = h; const g = cv.getContext('2d'); g.fillStyle = '#3a7'; g.fillRect(0, 0, w, h); return cv.toDataURL('image/png'); };
    yahuiChat.content(big, {eof: true, size, dataUrl: png(800, 1100)});
    yahuiChat.content(plot, {eof: true, size: 9000, dataUrl: png(600, 300)});
  }, [s.big, s.plot, BIG.size]);
  await t.page.waitForFunction(() => document.querySelectorAll('.yx-thumb img[data-fit]').length === 2 && !document.querySelector('.img-l'));
  await atRest(t);
  const all = await samples(t.page);
  // The redraw that put the images in was sampled as it happened; how many samples caught an image not yet decoded.
  assert.ok(all.some(x => x.why === 'mutation' && x.thumbs.some(th => th.img)), 'the redraw with the images was sampled');
  assert.ok(all[all.length - 1].thumbs.every(th => th.img && th.decoded), 'the images shown');
  const undecoded = all.filter(x => x.thumbs.some(th => th.img && !th.decoded));
  console.log(`# samples ${all.length}; with an image not yet decoded: ${undecoded.length} (${undecoded.map(x => x.why).join(',')})`);
  return all;
}

for (const engine of ['chromium', 'webkit']) {
  const sk = engine === 'webkit' ? skipWebKit : skip;

  test(`${engine}: at the bottom, large images' bytes arriving change no row's height and the list stays at the bottom`, {skip: sk}, async () => {
    const t = await openPage({engine, width: 800, height: 700});
    try {
      await load(t.page, conversation(8, 0));
      const s = await sized(t);
      const d = await t.dbg();
      assert.ok(d.following && d.scrollHeight - d.scrollTop - d.clientHeight < 2, `at the bottom before ${JSON.stringify(d)}`);
      const all = await deliver(t, s);
      const height = x => s.keys.map(k => x.rows[k] && Math.round(x.rows[k][1]));
      const want = height(all[0]);
      for (const [i, x] of all.entries()) {
        assert.deepEqual(x.thumbs.map(th => th.box), BOXES, `${x.why} ${i}: the thumbnails keep their shape ${JSON.stringify(x.thumbs)}`);
        assert.deepEqual(height(x), want, `${x.why} ${i}: the images' rows keep their height`);
        assert.ok(x.gap < 2, `${x.why} ${i}: at the bottom (${x.gap} px above it)`);
      }
      const e = await t.dbg();
      assert.ok(e.following && e.scrollHeight - e.scrollTop - e.clientHeight < 2, `at the bottom after ${JSON.stringify(e)}`);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: reading the history, large images' bytes arriving move neither the row being read nor anything below the image`, {skip: sk}, async () => {
    const t = await openPage({engine, width: 800, height: 700});
    try {
      await load(t.page, conversation(8, 8));
      for (let i = 0; i < 3; i++) await t.frame();
      // The answer before the images' turn at the top of the view, the image's message below it.
      await t.page.evaluate(() => yahuiChat.reveal('a7'));
      const s = await sized(t);
      const d = await t.dbg();
      assert.ok(!(d.scrollHeight - d.scrollTop - d.clientHeight < 2), `reading above the bottom ${JSON.stringify(d)}`);
      const all = await deliver(t, s);
      // Every row on the screen before the bytes came: the row being read at the top, the image's, those below it.
      const shown = Object.entries(all[0].rows).filter(([, [top, h]]) => top + h > 0 && top < d.clientHeight).map(([k]) => k);
      assert.ok(s.keys.every(k => shown.includes(k)) && shown.length >= 4, `the images' rows on the screen ${JSON.stringify(all[0].rows)}`);
      for (const [i, x] of all.entries()) {
        assert.deepEqual(x.thumbs.map(th => th.box), BOXES, `${x.why} ${i}: the thumbnails keep their shape ${JSON.stringify(x.thumbs)}`);
        for (const k of shown) {
          assert.ok(x.rows[k] && Math.abs(x.rows[k][0] - all[0].rows[k][0]) <= 1 && Math.abs(x.rows[k][1] - all[0].rows[k][1]) <= 0.5,
            `${x.why} ${i}: row ${k} stays (${JSON.stringify(all[0].rows[k])} → ${JSON.stringify(x.rows[k])})`);
        }
      }
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: an image of known size whose read fails, or too large to read for a thumbnail, keeps the image's shape`, {skip: sk}, async () => {
    const t = await openPage({engine, width: 800, height: 700});
    try {
      const img = (n, size) => ({type: 'image', name: n + '.png', mime: 'image/png', size, width: 400, height: 100, content: {id: 'c-' + n, version: '1', size, mime: 'image/png'}});
      await load(t.page, {items: [{id: 'u1', kind: 'user_message', turn_id: 'T1', position: '256', revision: '1', created_at: '2026-01-01T10:00:00Z',
        blocks: [{type: 'text', body: {text: 'These'}}, img('broken', 400000), img('huge', 8 * 1024 * 1024)]}],
      turns: [{id: 'T1', position: '256', revision: '1', state: 'ended', outcome: 'completed'}]});
      await t.page.waitForFunction(() => document.querySelectorAll('.yx-thumb[data-act="img"]').length === 2);
      const boxes = () => t.page.evaluate(() => [...document.querySelectorAll('.yx-thumb[data-act="img"]')].map(el => {
        const b = el.getBoundingClientRect();
        return [Math.round(b.width), Math.round(b.height), el.getAttribute('aria-busy'), !!el.querySelector('.img-a')];
      }));
      // Being read; not read at all (over the thumbnail cap): its fill.
      assert.deepEqual(await boxes(), [[402, 102, 'true', false], [402, 102, null, true]]);
      assert.ok(!t.posted.some(m => m.type === 'readContent' && m.id === 'c-huge'), 'over the cap: not read');
      const req = t.posted.find(m => m.type === 'readContent' && m.id === 'c-broken').req;
      await t.page.evaluate(req => yahuiChat.content(req, {error: 'not an image'}), req);
      await t.page.waitForFunction(() => !document.querySelector('.img-l'));
      assert.deepEqual(await boxes(), [[402, 102, null, true], [402, 102, null, true]], 'the failed read: its fill in the same box');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });
}
