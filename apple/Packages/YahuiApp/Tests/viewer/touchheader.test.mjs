// node --test apple/Packages/YahuiApp/Tests/viewer/touchheader.test.mjs
// The iPad's file viewer plate (platform 'pad'): the tab row as tall as a plate
// header (`touch-plate-header-height`), every shown header control a 44 pt
// target that takes a tap anywhere in it (no neighbour's target and no
// decoration, such as the active tab's underline, over it), a tab's × only on
// the active tab.
// The Mac's header keeps its sizes. CONSTRUCTED data, Chromium and WebKit.
import test from 'node:test';
import assert from 'node:assert/strict';
import {openViewer, engines, lines} from './viewerkit.mjs';

const files = {'docs/a.md': {text: '# A\n\nText.\n'}};
const diffs = {'src/lib.rs': {old: lines(40), new: lines(40).replace('line 20 ', 'line twenty '), meta: {status: 'modified', section: 'unstaged', additions: 1, deletions: 1}}};
const pad = {theme: 'light', platform: 'pad', fontSize: 12, intents: []};

/** Every shown header control (the tools, the active tab's ×): its id or label, and which probes of its
 *  target miss it. The target is the control's box grown to 44 × 44 pt around its centre (wider controls
 *  keep their width); it is probed at its centre, 1 pt inside each edge and 1 pt inside each corner. A miss
 *  is a point that hits something else: a neighbour, or a decoration drawn over the control. */
const targets = page => page.evaluate(() => {
  const shown = e => e.offsetParent !== null && getComputedStyle(e).visibility !== 'hidden';
  return [...document.querySelectorAll('.vw-tools button, .vw-tab .x')].filter(shown).map(e => {
    const r = e.getBoundingClientRect(), cx = r.left + r.width / 2, cy = r.top + r.height / 2;
    const l = Math.min(r.left, cx - 22), rt = Math.max(r.right, cx + 22), t = Math.min(r.top, cy - 22), b = Math.max(r.bottom, cy + 22);
    const probes = {centre: [cx, cy], top: [cx, t + 1], bottom: [cx, b - 1], left: [l + 1, cy], right: [rt - 1, cy],
      'top left': [l + 1, t + 1], 'top right': [rt - 1, t + 1], 'bottom left': [l + 1, b - 1], 'bottom right': [rt - 1, b - 1]};
    const misses = Object.entries(probes).filter(([, [x, y]]) => {
      const hit = document.elementFromPoint(x, y);
      return !hit || !e.contains(hit);
    }).map(([where, [x, y]]) => `${where} (${Math.round(x)}, ${Math.round(y)}) hits ${(document.elementFromPoint(x, y) || {className: 'nothing'}).className}`);
    return {name: e.id || e.textContent || e.getAttribute('aria-label'), misses};
  });
});

for (const [engine, skip] of engines) {
  test(`${engine}: iPad: the header is a plate header's height and every control a 44 pt target`, {skip}, async () => {
    const t = await openViewer({engine, files, diffs, width: 1000, height: 700, touch: true, init: pad});
    try {
      assert.equal(await t.page.$eval('#bar', e => getComputedStyle(e).height), '44px');
      // A diff tab: the layout switch, previous and next change, Open File, Maximize.
      await t.open({tabId: 'a', path: 'docs/a.md', preview: false});
      await t.loaded();
      await t.openDiff({tabId: 'd', path: 'src/lib.rs', section: 'unstaged', status: 'modified', preview: false});
      await t.diffReady();
      let shown = await targets(t.page);
      for (const id of ['dprev', 'dnext', 'dopen', 'max', 'Unified', 'Side by Side']) {
        assert.ok(shown.some(s => s.name === id), `${id} is shown: ${JSON.stringify(shown.map(s => s.name))}`);
      }
      for (const s of shown) assert.deepEqual(s.misses, [], `${s.name}: a 44 pt target of its own`);
      // A Markdown tab: Source and Preview, Wrap Lines, Copy File, Maximize; the diff tab's × is not shown.
      await t.page.evaluate(() => yahuiViewer.activateTab('a'));
      await t.loaded();
      shown = await targets(t.page);
      for (const id of ['wrap', 'copyfile', 'max', 'Source', 'Preview']) {
        assert.ok(shown.some(s => s.name === id), `${id} is shown: ${JSON.stringify(shown.map(s => s.name))}`);
      }
      for (const s of shown) assert.deepEqual(s.misses, [], `${s.name}: a 44 pt target of its own`);
      assert.equal(await t.page.$eval('[data-tab="d"] .x', e => getComputedStyle(e).visibility), 'hidden', 'no × on an inactive tab');
      assert.equal(await t.page.$eval('[data-tab="a"] .x', e => getComputedStyle(e).visibility), 'visible');
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });

  test(`${engine}: the Mac's header keeps its sizes`, {skip}, async () => {
    const t = await openViewer({engine, files, width: 1000, height: 700});
    try {
      await t.open({tabId: 'a', path: 'docs/a.md', preview: false});
      await t.loaded();
      assert.equal(await t.page.$eval('#bar', e => getComputedStyle(e).height), '34px');
      assert.equal(await t.page.$eval('#wrap', e => e.getBoundingClientRect().width), 24);
      assert.equal(await t.page.$eval('.vw-tools', e => getComputedStyle(e).columnGap), '4px');
      assert.equal(await t.page.$eval('[data-tab="a"] .x', e => e.getBoundingClientRect().width), 18);
      assert.deepEqual(t.errors, []);
    } finally { await t.browser.close(); }
  });
}
