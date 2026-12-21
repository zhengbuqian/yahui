(function () {
  'use strict';

  const stage = document.getElementById('stage');
  let mermaidLoading = null;
  let initializedTheme = null;
  let seq = 0;
  let allFontsPromise = null;

  function ensureAllKaTeXFonts() {
    if (!allFontsPromise) {
      allFontsPromise = (async () => {
        if (!document.fonts) return;
        try {
          const loads = [];
          for (const f of document.fonts) {
            if (f.status !== 'loaded') {
              loads.push(f.load().catch(() => null));
            }
          }
          if (loads.length) await Promise.all(loads);
          await document.fonts.ready;
        } catch (e) { /* best effort */ }
      })();
    }
    return allFontsPromise;
  }

  ensureAllKaTeXFonts();

  function loadMermaid() {
    if (!mermaidLoading) {
      mermaidLoading = new Promise((resolve, reject) => {
        const s = document.createElement('script');
        s.src = 'vendor/mermaid.min.js';
        s.onload = () => (window.mermaid ? resolve(window.mermaid) : reject(new Error('mermaid missing')));
        s.onerror = () => reject(new Error('failed to load mermaid'));
        document.head.appendChild(s);
      });
    }
    return mermaidLoading;
  }

  async function renderMath(opts) {
    const tex = String((opts && opts.tex) || '');
    const display = !!(opts && opts.display);
    const color = (opts && opts.color) || '#ffffff';
    const fontSizePx = Number((opts && opts.fontSizePx) || 14);
    const errorColor = (opts && opts.errorColor) || '#e5484d';

    stage.style.maxWidth = 'none';
    stage.style.color = color;
    stage.style.fontSize = fontSizePx + 'px';
    stage.style.padding = display ? '8px 10px' : '4px 5px';
    stage.innerHTML = '';

    if (!window.katex) {
      return { ok: false, error: 'katex unavailable' };
    }

    await ensureAllKaTeXFonts();

    try {
      const html = window.katex.renderToString(tex, {
        displayMode: display,
        throwOnError: false,
        errorColor,
        output: 'html',
        strict: false
      });
      stage.innerHTML = html;
      void stage.offsetHeight;
      await ensureAllKaTeXFonts();
      if (document.fonts && document.fonts.ready) {
        await document.fonts.ready;
      }
      await new Promise(resolve => setTimeout(resolve, 20));

      const sr = stage.getBoundingClientRect();
      let minLeft = sr.left;
      let minTop = sr.top;
      let maxRight = sr.right;
      let maxBottom = sr.bottom;
      for (const el of stage.querySelectorAll('.katex, .katex-html, .base, .strut, .mfrac, .mop, .vlist')) {
        const b = el.getBoundingClientRect();
        if (b.width <= 0 && b.height <= 0) continue;
        if (b.left < minLeft) minLeft = b.left;
        if (b.top < minTop) minTop = b.top;
        if (b.right > maxRight) maxRight = b.right;
        if (b.bottom > maxBottom) maxBottom = b.bottom;
      }
      const w = Math.max(sr.width, maxRight - Math.min(0, minLeft), stage.scrollWidth);
      const h = Math.max(sr.height, maxBottom - Math.min(0, minTop), stage.scrollHeight);
      return {
        ok: true,
        width: Math.max(8, Math.ceil(w + 4)),
        height: Math.max(8, Math.ceil(h + 4))
      };
    } catch (e) {
      return { ok: false, error: String((e && e.message) || e) };
    }
  }

  async function renderMermaid(opts) {
    const source = String((opts && opts.source) || '');
    const isDark = !!(opts && opts.isDark);
    const maxWidthPx = Math.max(200, Number((opts && opts.maxWidthPx) || 760));

    stage.style.maxWidth = 'none';
    stage.style.padding = '4px';
    stage.innerHTML = '';

    let mermaid;
    try {
      mermaid = await loadMermaid();
    } catch (e) {
      return { ok: false, error: String((e && e.message) || e) };
    }

    const theme = isDark ? 'dark' : 'default';
    if (initializedTheme !== theme) {
      mermaid.initialize({
        startOnLoad: false,
        securityLevel: 'strict',
        theme,
        themeVariables: { background: 'transparent' },
        fontFamily: '-apple-system, BlinkMacSystemFont, sans-serif'
      });
      initializedTheme = theme;
    }

    const id = 'zk_mmd_' + (++seq);
    try {
      const res = await mermaid.render(id, source);
      stage.innerHTML = res.svg;
      const svg = stage.querySelector('svg');
      if (!svg) {
        return { ok: false, error: 'missing svg' };
      }
      svg.style.background = 'transparent';
      svg.style.maxWidth = 'none';

      let naturalW = 0;
      let naturalH = 0;
      const vb = svg.getAttribute('viewBox');
      if (vb) {
        const parts = vb.trim().split(/[\s,]+/).map(Number);
        if (parts.length === 4 && parts[2] > 0 && parts[3] > 0) {
          naturalW = parts[2];
          naturalH = parts[3];
        }
      }
      if (!naturalW || !naturalH) {
        const rect = svg.getBoundingClientRect();
        naturalW = rect.width || 400;
        naturalH = rect.height || 240;
      }
      if (naturalW > maxWidthPx) {
        const scale = maxWidthPx / naturalW;
        naturalW = maxWidthPx;
        naturalH = Math.max(40, naturalH * scale);
      }
      svg.setAttribute('width', String(Math.ceil(naturalW)));
      svg.setAttribute('height', String(Math.ceil(naturalH)));
      const r = stage.getBoundingClientRect();
      return {
        ok: true,
        width: Math.max(40, Math.ceil(Math.max(naturalW + 8, r.width))),
        height: Math.max(30, Math.ceil(Math.max(naturalH + 8, r.height)))
      };
    } catch (e) {
      for (const node of [document.getElementById(id), document.getElementById('d' + id)]) {
        if (node && !node.closest('#stage')) node.remove();
      }
      return { ok: false, error: String((e && e.message) || e) };
    }
  }

  async function renderSvg(opts) {
    const b64 = String((opts && opts.svgBase64) || '');
    const maxWidthPx = Math.max(120, Number((opts && opts.maxWidthPx) || 760));
    stage.style.padding = '0';
    stage.innerHTML = '';

    const img = document.createElement('img');
    img.src = 'data:image/svg+xml;base64,' + b64;
    img.style.display = 'block';
    img.style.maxWidth = maxWidthPx + 'px';
    img.style.height = 'auto';
    stage.appendChild(img);

    try {
      await img.decode();
    } catch (e) {
      return { ok: false, error: String((e && e.message) || e) };
    }
    const r = img.getBoundingClientRect();
    return {
      ok: true,
      width: Math.max(8, Math.ceil(r.width)),
      height: Math.max(8, Math.ceil(r.height))
    };
  }

  window.ZeroKitRaster = { renderMath, renderMermaid, renderSvg };
})();
