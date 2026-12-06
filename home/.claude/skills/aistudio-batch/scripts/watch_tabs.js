async page => {
  // Event-driven completion watcher for Google AI Studio tabs.
  // run-code template:
  //   __TARGETS__ = JSON array [{ key, targetId }] or [{ key, idx }]
  //   __TIMEOUT_MS__ = per-tab deadline in milliseconds
  //
  // A spec with targetId is resolved through the immutable CDP targetId, so a
  // shifted tab-list cannot point it at the wrong page. A spec with idx is the
  // legacy path (position from tab-list).
  // Per tab: a MutationObserver pushes state changes to Node through a binding.
  // While generation is running (Stop present) nothing is pushed, because Node
  // ignores those pushes and per-token pushes are the expensive part. Node runs
  // the 800 ms stability timer (unthrottled) and re-reads once before reporting.

  const specs = __TARGETS__;
  const timeoutMs = __TIMEOUT_MS__;
  const quietMs = 800;
  const emptyGraceMs = 10000;
  const startedAt = Date.now();
  const pages = page.context().pages();

  const readState = p => p.evaluate(() => {
    const stop = [...document.querySelectorAll('button')].some(b =>
      /stop/i.test(b.textContent || '') ||
      /stop/i.test(b.getAttribute('aria-label') || ''));
    let len = 0;
    let tail = '';
    for (const c of document.querySelectorAll('ms-prompt-chunk')) {
      // The agent-activity ("Thought") chunk carries neither marker; only answer chunks do.
      if (!c.querySelector('ms-cmark-node') && !c.querySelector('div.very-large-text-container')) continue;
      if (/(^|\s)user-prompt(\s|$)/.test(c.className || '')) continue;
      const t = c.textContent || '';
      if (!t.trim() || /^\s*THINK EXTREMELY/.test(t)) continue;
      if (c.closest('.thought-container, ms-thought-chunk')) continue;
      if (t.length > len) { len = t.length; tail = t.slice(-80); }
    }
    return { stop: stop, len: len, sig: len + '|' + tail };
  });

  const readTextLen = p => p.evaluate(() => {
    let best = '';
    for (const c of document.querySelectorAll('ms-prompt-chunk')) {
      if (!c.querySelector('ms-cmark-node') && !c.querySelector('div.very-large-text-container')) continue;
      if (/(^|\s)user-prompt(\s|$)/.test(c.className || '')) continue;
      const t = c.textContent || '';
      if (!t.trim() || /^\s*THINK EXTREMELY/.test(t)) continue;
      if (c.closest('.thought-container, ms-thought-chunk')) continue;
      if (t.length > best.length) best = t;
    }
    return best.length;
  });

  // Immutable CDP target key. Survives new_chat -> <id>, reloads and the
  // closing of any neighbouring tab; a position in tab-list does not.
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

  let byTarget = new Map();
  if (specs.some(s => s.targetId)) {
    const settled = await Promise.allSettled(pages.map(p => withTimeout(targetIdOf(p), 2000)));
    for (let i = 0; i < settled.length; i++) {
      if (settled[i].status === 'fulfilled' && settled[i].value) byTarget.set(settled[i].value, pages[i]);
    }
  }

  const watch = (p, spec, seq) => new Promise(resolve => {
    let armed = false;
    let baselineSig = '';
    let sawStop = false;
    let finished = false;
    let quietTimer = null;
    let emptyTimer = null;
    let deadlineTimer = null;
    let cdp = null;
    let disp = null;
    const name = '__aiDone_' + Math.random().toString(36).slice(2);

    const onClose = () => finish({ ok: false, error: 'tab closed' });
    const onCrash = () => finish({ ok: false, error: 'tab crashed' });

    const finish = obj => {
      if (finished) return;
      finished = true;
      obj.key = spec.key;
      obj.targetId = spec.targetId || null;
      obj.seq = seq;
      obj.ms = Date.now() - startedAt;
      clearTimeout(quietTimer);
      clearTimeout(emptyTimer);
      clearTimeout(deadlineTimer);
      try { p.off('close', onClose); p.off('crash', onCrash); } catch (e) {}
      try { if (disp && disp.dispose) Promise.resolve(disp.dispose()).catch(() => {}); } catch (e) {}
      if (cdp) { try { cdp.detach().catch(() => {}); } catch (e) {} }
      try {
        p.evaluate(n => {
          try { if (window[n + '_cleanup']) window[n + '_cleanup'](); } catch (e) {}
        }, name).catch(() => {});
      } catch (e) {}
      resolve(obj);
    };

    const clearQuiet = () => {
      if (quietTimer) { clearTimeout(quietTimer); quietTimer = null; }
    };
    const clearEmpty = () => {
      if (emptyTimer) { clearTimeout(emptyTimer); emptyTimer = null; }
    };
    const evaluateSignal = async state => {
      if (finished) return;
      if (state.stop || state.sig !== baselineSig) armed = true;
      if (state.stop) sawStop = true;
      if (!armed) return;
      clearQuiet();
      if (state.stop) { clearEmpty(); return; }
      if (state.len === 0) {
        clearEmpty();
        if (!sawStop) return;
        emptyTimer = setTimeout(async () => {
          emptyTimer = null;
          try {
            const final = await readState(p);
            if (!final.stop && final.len === 0) {
              finish({ ok: false, error: 'generation ended without answer text' });
            }
          } catch (e) {
            finish({ ok: false, error: String(e) });
          }
        }, emptyGraceMs);
        return;
      }
      clearEmpty();
      quietTimer = setTimeout(async () => {
        quietTimer = null;
        try {
          const final = await readState(p);
          if (final.stop) return;
          if (final.len === 0) {
            finish({ ok: false, error: 'generation ended without answer text' });
            return;
          }
          const chars = await readTextLen(p);
          finish({ ok: true, chars: chars });
        } catch (e) {
          finish({ ok: false, error: String(e) });
        }
      }, quietMs);
    };

    deadlineTimer = setTimeout(() => {
      finish({ ok: false, error: 'timeout after ' + Math.round(timeoutMs / 60000) + ' min' });
    }, timeoutMs);
    p.once('close', onClose);
    p.once('crash', onCrash);

    (async () => {
      try {
        cdp = await p.context().newCDPSession(p);
        await cdp.send('Emulation.setFocusEmulationEnabled', { enabled: true }).catch(() => {});
        await cdp.send('Page.setWebLifecycleState', { state: 'active' }).catch(() => {});
      } catch (e) {
        cdp = null;
      }
    })();

    (async () => {
      try {
        disp = await p.exposeBinding(name, (_src, payload) => evaluateSignal(payload));
        const init = await p.evaluate(({ n }) => {
          const read = () => {
            const stop = [...document.querySelectorAll('button')].some(b =>
              /stop/i.test(b.textContent || '') ||
              /stop/i.test(b.getAttribute('aria-label') || ''));
            let len = 0;
            let tail = '';
            for (const c of document.querySelectorAll('ms-prompt-chunk')) {
              if (!c.querySelector('ms-cmark-node') && !c.querySelector('div.very-large-text-container')) continue;
              if (/(^|\s)user-prompt(\s|$)/.test(c.className || '')) continue;
              const t = c.textContent || '';
              if (!t.trim() || /^\s*THINK EXTREMELY/.test(t)) continue;
              if (c.closest('.thought-container, ms-thought-chunk')) continue;
              if (t.length > len) { len = t.length; tail = t.slice(-80); }
            }
            return { stop: stop, len: len, sig: len + '|' + tail };
          };
          let last = read();
          const push = () => {
            const cur = read();
            // While Stop is present the tab is generating; Node ignores the
            // signal. Pushing every token would be thousands of IPC calls.
            if (cur.stop === last.stop && cur.stop === true) return;
            if (cur.stop !== last.stop || cur.sig !== last.sig) {
              last = cur;
              try { window[n](cur); } catch (e) {}
            }
          };
          const obs = new MutationObserver(push);
          const root = document.querySelector('ms-app') || document.querySelector('main') || document.body;
          obs.observe(root, { childList: true, subtree: true, characterData: true, attributes: true });
          window[n + '_cleanup'] = () => { try { obs.disconnect(); } catch (e) {} };
          return last;
        }, { n: name });
        baselineSig = init.sig;
        if (init.stop) {
          armed = true;
          evaluateSignal(init);
        } else if (init.len > 0) {
          // Answer already complete when the watcher attached: verify after
          // the quiet window instead of waiting for a mutation that never comes.
          armed = true;
          evaluateSignal(init);
        }
      } catch (e) {
        finish({ ok: false, error: String(e) });
      }
    })();
  });

  const targets = [];
  const missing = [];
  const seenTargets = new Set();
  specs.forEach((s, seq) => {
    if (s.targetId) {
      if (seenTargets.has(s.targetId)) {
        missing.push({ key: s.key, targetId: s.targetId, error: 'duplicate targetId' });
        return;
      }
      seenTargets.add(s.targetId);
    }
    const p = s.targetId ? byTarget.get(s.targetId) : pages[s.idx];
    if (p) targets.push({ spec: s, p: p, seq: seq });
    else missing.push({ key: s.key, targetId: s.targetId || null, idx: s.idx == null ? null : s.idx, error: 'tab not found' });
  });
  const pending = new Map(targets.map(t => [t.seq, watch(t.p, t.spec, t.seq)]));
  const results = [];
  while (pending.size > 0) {
    const r = await Promise.race([...pending.values()]);
    pending.delete(r.seq);
    results.push(r);
  }
  results.sort((a, b) => a.seq - b.seq);
  return JSON.stringify({ results: results, missing: missing });
}
