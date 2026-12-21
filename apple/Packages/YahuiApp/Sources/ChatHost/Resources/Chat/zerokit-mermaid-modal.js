(function () {
  'use strict';

  const viewport = document.getElementById('viewport');
  const canvas = document.getElementById('canvas');
  let seq = 0;
  let initializedTheme = null;
  let naturalW = 600;
  let naturalH = 400;
  let scale = 1.0;
  let panX = 0;
  let panY = 0;
  let panning = null;
  let gestureBaseScale = 1.0;

  function postMessage(msg) {
    try {
      const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mermaidModal;
      if (h) h.postMessage(msg);
    } catch (e) { /* ignore */ }
  }

  function applyTransform() {
    canvas.style.transform = `translate(${panX}px, ${panY}px) scale(${scale})`;
    postMessage({ type: 'zoom', zoom: Math.max(15, Math.min(1000, Math.round(scale * 100))) });
  }

  function fitToViewport() {
    const r = viewport.getBoundingClientRect();
    if (r.width < 10 || r.height < 10 || naturalW < 1 || naturalH < 1) return;
    const pad = 40;
    const fit = Math.min(2.0, Math.max(0.2, Math.min((r.width - pad) / naturalW, (r.height - pad) / naturalH)));
    scale = fit;
    panX = (r.width - naturalW * scale) * 0.5;
    panY = (r.height - naturalH * scale) * 0.5;
    applyTransform();
  }

  function zoomAround(nextScale, cx, cy) {
    const r = viewport.getBoundingClientRect();
    const clamped = Math.max(0.15, Math.min(10.0, nextScale));
    const px = cx != null ? (cx - r.left) : r.width * 0.5;
    const py = cy != null ? (cy - r.top) : r.height * 0.5;
    const factor = clamped / scale;
    panX = px - (px - panX) * factor;
    panY = py - (py - panY) * factor;
    scale = clamped;
    applyTransform();
  }

  function zoomBy(factor) {
    zoomAround(scale * factor, null, null);
  }

  function resetZoom() {
    const r = viewport.getBoundingClientRect();
    scale = 1.0;
    panX = (r.width - naturalW) * 0.5;
    panY = (r.height - naturalH) * 0.5;
    applyTransform();
  }

  async function render(opts) {
    const source = String((opts && opts.source) || '');
    const isDark = !!(opts && opts.isDark);
    const theme = isDark ? 'dark' : 'default';

    canvas.innerHTML = '';
    if (!window.mermaid) {
      return { ok: false, error: 'mermaid unavailable' };
    }
    if (initializedTheme !== theme) {
      window.mermaid.initialize({
        startOnLoad: false,
        securityLevel: 'strict',
        theme,
        themeVariables: { background: 'transparent' },
        fontFamily: '-apple-system, BlinkMacSystemFont, sans-serif'
      });
      initializedTheme = theme;
    }

    const id = 'zk_mmd_modal_' + (++seq);
    try {
      const res = await window.mermaid.render(id, source);
      canvas.innerHTML = res.svg;
      const svg = canvas.querySelector('svg');
      if (!svg) return { ok: false, error: 'missing svg' };
      svg.style.background = 'transparent';
      svg.style.maxWidth = 'none';

      let w = 0, h = 0;
      const vb = svg.getAttribute('viewBox');
      if (vb) {
        const parts = vb.trim().split(/[\s,]+/).map(Number);
        if (parts.length === 4 && parts[2] > 0 && parts[3] > 0) {
          w = parts[2];
          h = parts[3];
        }
      }
      if (!w || !h) {
        const b = svg.getBoundingClientRect();
        w = b.width || 640;
        h = b.height || 420;
      }
      naturalW = w;
      naturalH = h;
      svg.setAttribute('width', String(Math.ceil(naturalW)));
      svg.setAttribute('height', String(Math.ceil(naturalH)));
      fitToViewport();
      return { ok: true, width: naturalW, height: naturalH };
    } catch (e) {
      for (const n of [document.getElementById(id), document.getElementById('d' + id)]) {
        if (n && !n.closest('#canvas')) n.remove();
      }
      canvas.textContent = String((e && e.message) || e);
      return { ok: false, error: String((e && e.message) || e) };
    }
  }

  viewport.addEventListener('pointerdown', ev => {
    if (ev.button !== 0) return;
    if (ev.target && ev.target.closest && ev.target.closest('text, tspan, foreignObject, .nodeLabel, .edgeLabel')) {
      return;
    }
    const sel = window.getSelection();
    if (sel) sel.removeAllRanges();
    panning = { startX: ev.clientX - panX, startY: ev.clientY - panY, pointerId: ev.pointerId };
    viewport.classList.add('panning');
    try { viewport.setPointerCapture(ev.pointerId); } catch (e) { /* ignore */ }
  });

  viewport.addEventListener('pointermove', ev => {
    if (!panning) return;
    panX = ev.clientX - panning.startX;
    panY = ev.clientY - panning.startY;
    applyTransform();
  });

  function endPan(ev) {
    if (!panning) return;
    try { viewport.releasePointerCapture(ev.pointerId); } catch (e) { /* ignore */ }
    panning = null;
    viewport.classList.remove('panning');
  }
  viewport.addEventListener('pointerup', endPan);
  viewport.addEventListener('pointercancel', endPan);

  viewport.addEventListener('wheel', ev => {
    ev.preventDefault();
    const dy = ev.deltaY;
    if (Math.abs(dy) < 0.01 && Math.abs(ev.deltaX) > 0.01 && !ev.ctrlKey && !ev.metaKey) {
      panX -= ev.deltaX;
      applyTransform();
      return;
    }
    const factor = Math.exp(-dy / 240);
    zoomAround(scale * factor, ev.clientX, ev.clientY);
  }, { passive: false });

  viewport.addEventListener('dblclick', ev => {
    if (ev.target && ev.target.closest && ev.target.closest('text, tspan, foreignObject, .nodeLabel, .edgeLabel')) return;
    fitToViewport();
  });

  viewport.addEventListener('gesturestart', ev => { ev.preventDefault(); gestureBaseScale = scale; });
  viewport.addEventListener('gesturechange', ev => { ev.preventDefault(); zoomAround(gestureBaseScale * ev.scale, ev.clientX, ev.clientY); });

  window.addEventListener('keydown', ev => {
    if (ev.metaKey || ev.ctrlKey || ev.altKey) return;
    if (ev.key === 'Escape') {
      ev.preventDefault();
      postMessage({ type: 'key', key: 'escape' });
    } else if (ev.key === 'ArrowLeft') {
      ev.preventDefault();
      postMessage({ type: 'key', key: 'prev' });
    } else if (ev.key === 'ArrowRight') {
      ev.preventDefault();
      postMessage({ type: 'key', key: 'next' });
    }
  });

  window.ZeroKitMermaidModal = { render, zoomBy, resetZoom, fitToViewport };
})();
