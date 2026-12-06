async page => {
  // One run-code call extracts every chapter from the pages named by their
  // immutable CDP targetId. run-code template:
  //   __SPECS__ = JSON array [{ n, targetId }]
  //
  // A missing or closed tab is reported for that chapter only; the other
  // chapters are still extracted. Nothing here throws away siblings and
  // nothing touches tab-select or the tab position.

  const specs = __SPECS__;
  const pages = page.context().pages();

  const targetIdOf = async p => {
    const cdp = await p.context().newCDPSession(p);
    try {
      const info = await cdp.send('Target.getTargetInfo');
      return info.targetInfo.targetId;
    } finally {
      try { await cdp.detach(); } catch (e) {}
    }
  };
  const withTimeout = (promise, ms) => Promise.race([
    promise,
    new Promise((_, reject) => setTimeout(() => reject(new Error('timeout after ' + ms + ' ms')), ms))
  ]);

  const settled = await Promise.allSettled(pages.map(p => withTimeout(targetIdOf(p), 2000)));
  const byTarget = new Map();
  for (let i = 0; i < settled.length; i++) {
    if (settled[i].status === 'fulfilled' && settled[i].value) byTarget.set(settled[i].value, pages[i]);
  }

  const extract = () => {
    const chunks = [...document.querySelectorAll('ms-prompt-chunk')];
    let best = null;
    let bestLen = 0;
    let sources = [];
    const texts = [];
    const removeUi = clone => clone.querySelectorAll(
      'ms-grounding-sources, ms-search-entry-point, ms-thought-chunk, ms-chat-turn-options, ms-agent-activity-steps'
    ).forEach(e => e.remove());
    const isAnswer = c => !!(c.querySelector('ms-cmark-node') || c.querySelector('div.very-large-text-container'));
    chunks.forEach(c => {
      const g = c.querySelector('ms-grounding-sources');
      if (g) {
        const seen = new Set();
        const list = [...g.querySelectorAll('a')]
          .map(a => ({ title: (a.textContent || '').trim(), href: a.getAttribute('href') }))
          .filter(x => x.href && !seen.has(x.href) && seen.add(x.href))
          .map((x, i) => ({ n: i + 1, title: x.title, href: x.href }));
        if (list.length) sources = list;
      }
      if (!isAnswer(c)) return;
      if (/(^|\s)user-prompt(\s|$)/.test(c.className || '')) return;
      if (c.closest('.thought-container, ms-thought-chunk')) return;
      const clone = c.cloneNode(true);
      removeUi(clone);
      const t = clone.textContent || '';
      if (!t.trim()) return;
      if (/^\s*THINK EXTREMELY/.test(t)) return;  // the prompt echo, not an answer
      texts.push(t);
      if (t.length > bestLen) { bestLen = t.length; best = c; }
    });
    const text = texts.join('\n\n');
    return { url: location.href, title: document.title, text: text, sources: sources, html: best ? best.outerHTML : '' };
  };

  const results = [];
  for (const s of specs) {
    const p = byTarget.get(s.targetId);
    if (!p) {
      results.push({ n: s.n, targetId: s.targetId, ok: false, error: 'tab not found' });
      continue;
    }
    try {
      const data = await p.evaluate(extract);
      results.push({ n: s.n, targetId: s.targetId, ok: true, data: data });
    } catch (e) {
      results.push({ n: s.n, targetId: s.targetId, ok: false, error: 'extract failed: ' + String(e).slice(0, 200) });
    }
  }
  return JSON.stringify({ results: results });
}
