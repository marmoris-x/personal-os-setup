async page => {
  return await page.evaluate(() => {
    const chunks = [...document.querySelectorAll('ms-prompt-chunk')];
    let best = null, bestLen = 0;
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
      const clone = c.cloneNode(true);
      removeUi(clone);
      const t = clone.textContent || '';
      if (!t.trim()) return;
      if (/^\s*THINK EXTREMELY/.test(t)) return;  // the prompt echo, not an answer
      texts.push(t);
      if (t.length > bestLen) { bestLen = t.length; best = c; }
    });
    // Fallback for an UI that renders answers without ms-cmark-node: use the
    // old filter, but never accept the agent-activity ("Thought") chunk.
    if (texts.length === 0) {
      chunks.forEach(c => {
        if (c.querySelector('ms-agent-activity-steps')) return;
        const clone = c.cloneNode(true);
        removeUi(clone);
        const t = clone.textContent || '';
        if (!t.trim()) return;
        if (/^\s*THINK EXTREMELY/.test(t)) return;
        if (c.closest('.thought-container, ms-thought-chunk')) return;
        texts.push(t);
        if (t.length > bestLen) { bestLen = t.length; best = c; }
      });
    }
    const text = texts.join('\n\n');
    const html = best ? best.outerHTML : '';
    return JSON.stringify({ url: location.href, title: document.title, text, sources, html });
  });
}
