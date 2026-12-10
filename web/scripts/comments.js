(() => {
  'use strict';

  const body = document.body;
  const apiUrl = body.dataset.commentApi;
  if (!apiUrl) return;

  const commentFile = body.dataset.commentFile || '';
  const isHtmlView = body.classList.contains('html-view');
  const isCodeView = body.classList.contains('code-view');
  const root = document.documentElement;
  const article = document.getElementById('markdown');
  const sourcePre = document.querySelector('.source');
  const sourceCode = sourcePre?.querySelector('code');
  const docCard = document.querySelector('.paper-sheet, .code-shell');
  const rightRail = document.getElementById('right-rail');
  const tabOutline = document.getElementById('tab-outline');
  const tabComments = document.getElementById('tab-comments');
  const outlinePane = document.getElementById('outline-pane');
  const commentsPane = document.getElementById('comments-pane');
  const drawer = document.getElementById('comments-drawer');
  const drawerBody = document.getElementById('comments-drawer-body');
  const drawerClose = document.getElementById('comments-drawer-close');
  const peekBtn = document.getElementById('comments-peek-btn');
  const toggleBtn = document.getElementById('comments-toggle');
  const topBadge = document.getElementById('comments-badge');
  const railBadge = document.getElementById('rail-comments-badge');
  const marginAddBtn = document.getElementById('margin-add-btn');
  const marginAddLabel = document.getElementById('margin-add-label');
  const selBubble = document.getElementById('selection-bubble');
  const selCommentBtn = document.getElementById('sel-comment-btn');
  const selQuoteBtn = document.getElementById('sel-quote-btn');
  const lineCommentBtn = document.getElementById('line-comment-btn');

  const NAME_KEY = 'zshare-author-name';
  const SECRET_KEY = 'zshare-client-secret';

  const state = {
    seq: 0,
    threads: [],
    filter: 'open', // 'open' | 'resolved'
    focusedId: null,
    draft: null, // { anchor, quote }
    panelOpen: false,
    railTab: tabOutline ? 'outline' : 'comments',
    editingName: false,
    selectedLines: null,
    pendingSelection: null, // { anchor, quote, rect, label }
    pollTimer: null,
    pollDelay: 15000,
    lastActivityAt: Date.now(),
    initialSyncDone: false,
  };

  let stageResizeObserver = null;

  function uiToast(msg) {
    window.__zshareUI?.showToast?.(msg);
  }

  function uiCopy(text, msg) {
    return window.__zshareUI?.copyText?.(text, msg);
  }

  // ---------- Identity (One-time name + secret token in localStorage) ----------
  function readStorage(key) {
    try { return localStorage.getItem(key) || ''; } catch { return ''; }
  }
  function writeStorage(key, value) {
    try { localStorage.setItem(key, value); } catch {}
  }

  function getAuthorName() {
    return readStorage(NAME_KEY).trim();
  }
  function setAuthorName(name) {
    const clean = name.trim().slice(0, 64);
    if (clean) writeStorage(NAME_KEY, clean);
    return clean;
  }

  function getClientSecret() {
    let secret = readStorage(SECRET_KEY);
    if (secret && secret.length >= 32) return secret;
    const bytes = new Uint8Array(24);
    crypto.getRandomValues(bytes);
    secret = [...bytes].map(b => b.toString(16).padStart(2, '0')).join('');
    writeStorage(SECRET_KEY, secret);
    return secret;
  }

  function avatarClass(name) {
    let h = 0;
    for (let i = 0; i < name.length; i++) h = (h * 31 + name.charCodeAt(i)) >>> 0;
    return `av-${h % 6}`;
  }

  function avatarInitial(name) {
    const ch = [...(name || '?').trim()][0] || '?';
    return ch.toUpperCase();
  }

  function formatRelativeTime(ts) {
    const diffSec = Math.max(0, Math.floor((Date.now() - ts) / 1000));
    if (diffSec < 45) return 'just now';
    const mins = Math.floor(diffSec / 60);
    if (mins < 60) return `${mins}m ago`;
    const hours = Math.floor(mins / 60);
    if (hours < 24) return `${hours}h ago`;
    const days = Math.floor(hours / 24);
    if (days < 14) return `${days}d ago`;
    return new Date(ts).toLocaleDateString();
  }

  // ---------- Layout Mode: Google Docs Right Margin Rail vs Slide-Over Drawer ----------
  function usesInlineRail() {
    if (!rightRail || !commentsPane) return false;
    if (root.dataset.wide === '1') return false;
    return window.matchMedia('(min-width: 74rem)').matches;
  }

  function isMarginAlignedMode() {
    return usesInlineRail() && isCommentsVisible() && state.filter === 'open';
  }

  function activeHost() {
    return usesInlineRail() ? commentsPane : drawerBody;
  }

  function isCommentsVisible() {
    if (usesInlineRail()) {
      if (tabOutline) return state.railTab === 'comments';
      return state.panelOpen;
    }
    return state.panelOpen;
  }

  function syncContainers() {
    const inline = usesInlineRail();
    if (inline) {
      if (drawer) drawer.hidden = true;
      const showComments = tabOutline ? state.railTab === 'comments' : state.panelOpen;
      if (outlinePane) outlinePane.hidden = showComments;
      if (commentsPane) commentsPane.hidden = !showComments;
      const hasOutline = Boolean(tabOutline && document.querySelector('#toc-list a'));
      const hideRail = !showComments && (isCodeView || !hasOutline);
      rightRail?.classList.toggle('is-empty-rail', hideRail);
      rightRail?.classList.toggle('is-margin-mode', showComments && state.filter === 'open');
      tabOutline?.classList.toggle('is-active', !showComments);
      tabOutline?.setAttribute('aria-selected', String(!showComments));
      tabComments?.classList.toggle('is-active', showComments);
      tabComments?.setAttribute('aria-selected', String(showComments));
      toggleBtn?.setAttribute('aria-pressed', String(showComments));
      toggleBtn?.classList.toggle('is-active', showComments);
    } else {
      if (drawer) {
        drawer.hidden = !state.panelOpen;
        if (isHtmlView && state.panelOpen && drawer.dataset.peek == null) {
          drawer.dataset.peek = '1';
          peekBtn?.setAttribute('aria-pressed', 'true');
        }
      }
      rightRail?.classList.remove('is-margin-mode');
      toggleBtn?.setAttribute('aria-pressed', String(state.panelOpen));
      toggleBtn?.classList.toggle('is-active', state.panelOpen);
    }
  }

  function openComments() {
    state.lastActivityAt = Date.now();
    if (usesInlineRail()) {
      if (tabOutline) state.railTab = 'comments';
      state.panelOpen = true;
    } else {
      state.panelOpen = true;
    }
    syncContainers();
    renderPanel();
    resetPolling();
  }

  function closeComments() {
    if (usesInlineRail()) {
      if (tabOutline) state.railTab = 'outline';
      state.panelOpen = false;
    } else {
      state.panelOpen = false;
    }
    state.draft = null;
    clearDraftHighlight();
    syncContainers();
    stopPolling();
  }

  function toggleComments() {
    if (isCommentsVisible()) closeComments();
    else openComments();
  }

  tabOutline?.addEventListener('click', () => {
    state.railTab = 'outline';
    state.panelOpen = false;
    syncContainers();
    stopPolling();
  });
  tabComments?.addEventListener('click', () => openComments());
  toggleBtn?.addEventListener('click', () => toggleComments());
  drawerClose?.addEventListener('click', () => closeComments());

  // Fullscreen HTML ONLY: toggle translucent hover-to-solid vs pinned solid.
  peekBtn?.addEventListener('click', () => {
    if (!drawer) return;
    const peeking = drawer.dataset.peek === '1';
    if (peeking) drawer.dataset.peek = '0';
    else drawer.dataset.peek = '1';
    peekBtn.setAttribute('aria-pressed', String(!peeking));
    peekBtn.textContent = !peeking ? 'Translucent' : 'Solid';
    uiToast(!peeking ? 'Translucent mode (hover to focus)' : 'Pinned solid panel');
  });

  window.addEventListener('resize', () => {
    syncContainers();
    if (isCommentsVisible()) renderPanel();
    hideSelectionTriggers();
  });

  // ---------- API Layer ----------
  function buildQuery(extra) {
    const parts = [`file=${encodeURIComponent(commentFile)}`];
    if (extra?.since != null) parts.push(`since=${encodeURIComponent(String(extra.since))}`);
    return `${apiUrl}?${parts.join('&')}`;
  }

  async function apiRequest(url, options = {}) {
    const baseHeaders = window.__zshareEditor?.getAuthHeaders
      ? window.__zshareEditor.getAuthHeaders(options.headers || {})
      : new Headers(options.headers || {});
    if (!baseHeaders.has('X-Zshare-Client-Secret')) {
      baseHeaders.set('X-Zshare-Client-Secret', getClientSecret());
    }
    if (options.body != null && !baseHeaders.has('Content-Type')) {
      baseHeaders.set('Content-Type', 'application/json');
    }
    const res = await fetch(url, {
      ...options,
      mode: 'same-origin',
      redirect: 'error',
      headers: baseHeaders,
    });
    if (res.status === 204) return { unchanged: true };
    const data = await res.json().catch(() => null);
    if (!res.ok) {
      const err = new Error(data?.error || `Request failed (HTTP ${res.status})`);
      err.status = res.status;
      throw err;
    }
    return data;
  }

  async function fetchComments(silent = false) {
    try {
      const data = await apiRequest(buildQuery(silent && state.initialSyncDone ? { since: state.seq } : null), { method: 'GET' });
      if (data.unchanged) return false;
      state.seq = data.seq || 0;
      state.threads = Array.isArray(data.threads) ? data.threads : [];
      state.pollDelay = 15000;
      updateBadges();
      applyDocumentHighlights();

      // Google Docs direct-render experience: if open comments exist on initial load,
      // show them immediately on the right (solid on MD/Code; translucent-on-rest on HTML).
      const hasOpen = state.threads.some(t => !t.resolved);
      if (!state.initialSyncDone) {
        state.initialSyncDone = true;
        if (hasOpen) {
          if (usesInlineRail()) {
            if (tabOutline) state.railTab = 'comments';
            state.panelOpen = true;
          } else if (isHtmlView) {
            state.panelOpen = true;
            if (drawer) drawer.dataset.peek = '1';
          }
        }
        syncContainers();
      }
      if (isCommentsVisible()) renderPanel();
      return true;
    } catch (err) {
      if (!silent) uiToast(err.message);
      return false;
    }
  }

  function updateBadges() {
    const openCount = state.threads.filter(t => !t.resolved).length;
    for (const badge of [topBadge, railBadge]) {
      if (!badge) continue;
      badge.textContent = String(openCount);
      badge.hidden = openCount === 0;
    }
  }

  // ---------- Silent Polling with Exponential Backoff ----------
  function stopPolling() {
    clearTimeout(state.pollTimer);
    state.pollTimer = null;
  }

  function schedulePoll() {
    stopPolling();
    if (document.visibilityState !== 'visible' || !isCommentsVisible()) return;
    if (Date.now() - state.lastActivityAt > 10 * 60 * 1000) return;
    state.pollTimer = setTimeout(async () => {
      const changed = await fetchComments(true);
      if (!changed) state.pollDelay = Math.min(60000, state.pollDelay * 2);
      schedulePoll();
    }, state.pollDelay);
  }

  function resetPolling() {
    state.pollDelay = 15000;
    state.lastActivityAt = Date.now();
    schedulePoll();
  }

  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'visible' && isCommentsVisible()) {
      fetchComments(true).then(() => resetPolling());
    } else {
      stopPolling();
    }
  });

  // ---------- Single-Source Annotatable Text Walker (Markdown) ----------
  function walkAnnotatableText(container) {
    const nodes = [];
    let offset = 0;
    const walker = document.createTreeWalker(container, NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        if (!node.data) return NodeFilter.FILTER_REJECT;
        let el = node.parentElement;
        while (el && el !== container) {
          if (el.dataset?.commentIgnore === '1') return NodeFilter.FILTER_REJECT;
          const tag = el.tagName;
          if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'TEXTAREA' || tag === 'NOSCRIPT') {
            return NodeFilter.FILTER_REJECT;
          }
          el = el.parentElement;
        }
        return NodeFilter.FILTER_ACCEPT;
      },
    });
    let current;
    while ((current = walker.nextNode())) {
      const len = current.data.length;
      nodes.push({ node: current, start: offset, end: offset + len });
      offset += len;
    }
    return { nodes, length: offset };
  }

  function fullTextOf(walk) {
    return walk.nodes.map(n => n.node.data).join('');
  }

  function unwrapMarks(container, className) {
    const marks = container.querySelectorAll(`mark.${className}`);
    if (!marks.length) return;
    const parents = new Set();
    for (const mark of marks) {
      const parent = mark.parentNode;
      if (!parent) continue;
      parents.add(parent);
      while (mark.firstChild) parent.insertBefore(mark.firstChild, mark);
      mark.remove();
    }
    for (const p of parents) p.normalize();
  }

  function resolveTextRange(text, anchor) {
    if (!anchor || anchor.kind !== 'text' || !anchor.exact) return null;
    const exact = anchor.exact;
    if (Number.isInteger(anchor.start) && Number.isInteger(anchor.end) &&
        anchor.start >= 0 && anchor.end <= text.length &&
        text.slice(anchor.start, anchor.end) === exact) {
      return [anchor.start, anchor.end];
    }
    const prefix = anchor.prefix || '';
    const suffix = anchor.suffix || '';
    if (prefix || suffix) {
      const needle = prefix + exact + suffix;
      const idx = text.indexOf(needle);
      if (idx !== -1) return [idx + prefix.length, idx + prefix.length + exact.length];
    }
    const fallback = text.indexOf(exact);
    if (fallback !== -1) return [fallback, fallback + exact.length];
    return null;
  }

  function applyMarkdownHighlights() {
    if (!article) return;
    unwrapMarks(article, 'cm');
    const walk = walkAnnotatableText(article);
    if (!walk.nodes.length) return;
    const fullText = fullTextOf(walk);

    const ranges = [];
    for (const t of state.threads) {
      if (t.anchor?.kind !== 'text') continue;
      const resolved = resolveTextRange(fullText, t.anchor);
      if (!resolved) continue;
      ranges.push({ start: resolved[0], end: resolved[1], id: t.id, resolved: !!t.resolved, draft: false });
    }
    if (state.draft?.anchor?.kind === 'text') {
      const resolved = resolveTextRange(fullText, state.draft.anchor);
      if (resolved) ranges.push({ start: resolved[0], end: resolved[1], id: '__draft__', resolved: false, draft: true });
    }
    if (!ranges.length) return;

    const points = new Set();
    for (const r of ranges) {
      points.add(r.start);
      points.add(r.end);
    }
    const sorted = [...points].sort((a, b) => a - b);
    const segments = [];
    for (let i = 0; i < sorted.length - 1; i++) {
      const a = sorted[i], b = sorted[i + 1];
      if (b <= a) continue;
      const covering = ranges.filter(r => r.start <= a && r.end >= b);
      if (!covering.length) continue;
      segments.push({ start: a, end: b, covering });
    }
    if (!segments.length) return;

    let segIdx = 0;
    for (const entry of walk.nodes) {
      while (segIdx < segments.length && segments[segIdx].end <= entry.start) segIdx++;
      if (segIdx >= segments.length) break;
      if (segments[segIdx].start >= entry.end) continue;

      const textNode = entry.node;
      const str = textNode.data;
      const frag = document.createDocumentFragment();
      let cursor = entry.start;
      let k = segIdx;

      while (k < segments.length && segments[k].start < entry.end) {
        const seg = segments[k];
        const s = Math.max(seg.start, entry.start);
        const e = Math.min(seg.end, entry.end);
        if (s > cursor) frag.append(document.createTextNode(str.slice(cursor - entry.start, s - entry.start)));
        if (e > s) {
          const mark = document.createElement('mark');
          const openThreads = seg.covering.filter(r => !r.resolved && !r.draft);
          const hasDraft = seg.covering.some(r => r.draft);
          const allResolved = !hasDraft && openThreads.length === 0;
          const isFocused = state.focusedId && seg.covering.some(r => r.id === state.focusedId);
          mark.className = 'cm';
          if (hasDraft) mark.classList.add('is-draft');
          if (allResolved) mark.classList.add('is-resolved');
          if (openThreads.length > 1) mark.classList.add('is-overlap');
          if (isFocused) mark.classList.add('is-focused');
          const ids = seg.covering.filter(r => !r.draft).map(r => r.id);
          if (ids.length) mark.dataset.threads = ids.join(' ');
          mark.textContent = str.slice(s - entry.start, e - entry.start);
          frag.append(mark);
        }
        cursor = e;
        if (seg.end <= entry.end) k++;
        else break;
      }
      if (cursor < entry.end) frag.append(document.createTextNode(str.slice(cursor - entry.start)));
      textNode.replaceWith(frag);
    }
  }

  function clearDraftHighlight() {
    applyDocumentHighlights();
  }

  function applyCodeHighlights() {
    if (!sourceCode) return;
    for (const el of sourceCode.querySelectorAll('.source-line.has-comment, .source-line.is-draft-line')) {
      el.classList.remove('has-comment', 'is-comment-focused', 'is-draft-line');
    }
    for (const badge of sourceCode.querySelectorAll('.line-comment-badge')) badge.remove();

    // Highlight active draft lines while composing.
    if (state.draft?.anchor?.kind === 'lines') {
      for (let n = state.draft.anchor.line_start; n <= state.draft.anchor.line_end; n++) {
        document.getElementById(`L${n}`)?.classList.add('is-draft-line');
      }
    }

    const byStart = new Map();
    for (const t of state.threads) {
      if (t.resolved || t.anchor?.kind !== 'lines') continue;
      const from = t.anchor.line_start;
      const to = t.anchor.line_end;
      if (!from || !to) continue;
      for (let n = from; n <= to; n++) {
        const row = document.getElementById(`L${n}`);
        if (row) {
          row.classList.add('has-comment');
          if (t.id === state.focusedId) row.classList.add('is-comment-focused');
        }
      }
      const list = byStart.get(from) || [];
      list.push(t);
      byStart.set(from, list);
    }

    for (const [lineNum, list] of byStart) {
      const row = document.getElementById(`L${lineNum}`);
      if (!row) continue;
      const count = list.reduce((sum, t) => sum + 1 + (t.replies?.length || 0), 0);
      const badge = document.createElement('button');
      badge.type = 'button';
      badge.className = 'line-comment-badge';
      badge.textContent = `💬 ${count}`;
      badge.title = 'Focus comment';
      badge.addEventListener('click', event => {
        event.stopPropagation();
        focusThread(list[0].id, false);
      });
      row.append(badge);
    }
  }

  function applyDocumentHighlights() {
    applyMarkdownHighlights();
    applyCodeHighlights();
  }

  // ---------- Selection Capture: Markdown Text AND Direct Code Drag-Selection ----------
  function computeMarkdownSelection() {
    if (!article || root.dataset.zen === '1') return null;
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed || sel.rangeCount === 0) return null;
    const range = sel.getRangeAt(0);
    if (!article.contains(range.commonAncestorContainer)) return null;

    const walk = walkAnnotatableText(article);
    let start = null;
    let end = null;
    for (const entry of walk.nodes) {
      if (!range.intersectsNode(entry.node)) continue;
      const nodeStart = entry.node === range.startContainer ? range.startOffset : 0;
      const nodeEnd = entry.node === range.endContainer ? range.endOffset : entry.node.data.length;
      if (nodeEnd <= nodeStart) continue;
      if (start == null) start = entry.start + nodeStart;
      end = entry.start + nodeEnd;
    }
    if (start == null || end == null || end <= start) return null;
    const text = fullTextOf(walk);
    const exact = text.slice(start, end);
    if (!exact.trim()) return null;

    const leadTrim = exact.length - exact.trimStart().length;
    const trailTrim = exact.length - exact.trimEnd().length;
    const cleanStart = start + leadTrim;
    const cleanEnd = end - trailTrim;
    if (cleanEnd <= cleanStart) return null;
    const cleanExact = text.slice(cleanStart, cleanEnd);
    const encoder = new TextEncoder();
    let boundedExact = cleanExact;
    let boundedEnd = cleanEnd;
    while (encoder.encode(boundedExact).length > 480 && boundedExact.length > 1) {
      boundedExact = boundedExact.slice(0, -1);
      boundedEnd--;
    }

    const prefix = text.slice(Math.max(0, cleanStart - 32), cleanStart);
    const suffix = text.slice(boundedEnd, Math.min(text.length, boundedEnd + 32));
    const rect = range.getBoundingClientRect();
    return {
      anchor: { kind: 'text', start: cleanStart, end: boundedEnd, exact: boundedExact, prefix, suffix },
      quote: boundedExact,
      rect,
      label: 'Add comment',
    };
  }

  function findSourceLine(node) {
    const el = node?.nodeType === Node.ELEMENT_NODE ? node : node?.parentElement;
    return el?.closest?.('.source-line[data-line]') || null;
  }

  function computeCodeDragSelection() {
    if (!sourceCode) return null;
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed || sel.rangeCount === 0) return null;
    const range = sel.getRangeAt(0);
    if (!sourceCode.contains(range.commonAncestorContainer)) return null;
    if (!sel.toString().trim()) return null;

    let startLineEl = findSourceLine(range.startContainer);
    let endLineEl = findSourceLine(range.endContainer);

    if (!startLineEl || !endLineEl) {
      const intersecting = [...sourceCode.querySelectorAll('.source-line[data-line]')].filter(row => range.intersectsNode(row));
      if (!intersecting.length) return null;
      startLineEl = intersecting[0];
      endLineEl = intersecting[intersecting.length - 1];
    }

    const a = Number(startLineEl.dataset.line);
    const b = Number(endLineEl.dataset.line);
    if (!Number.isFinite(a) || !Number.isFinite(b)) return null;
    const from = Math.min(a, b);
    const to = Math.max(a, b);
    const firstText = document.getElementById(`L${from}`)?.querySelector('.line-code')?.textContent?.trim() || '';
    const lineLabel = from === to ? `L${from}` : `L${from}–L${to}`;
    const rect = range.getBoundingClientRect();
    return {
      anchor: { kind: 'lines', line_start: from, line_end: to, exact: firstText.slice(0, 200) || lineLabel },
      quote: `${from === to ? 'Line' : 'Lines'} ${lineLabel}${firstText ? ` · ${firstText.slice(0, 120)}` : ''}`,
      rect,
      label: `Comment ${lineLabel}`,
    };
  }

  function hideSelectionTriggers() {
    if (marginAddBtn) marginAddBtn.hidden = true;
    if (selBubble) selBubble.hidden = true;
    state.pendingSelection = null;
  }

  function showMarginTrigger(info) {
    state.pendingSelection = info;
    const docRect = docCard?.getBoundingClientRect();
    const canPlaceInRightMargin = marginAddBtn && docRect && (window.innerWidth - docRect.right) >= 145;

    if (canPlaceInRightMargin) {
      if (selBubble) selBubble.hidden = true;
      if (marginAddLabel) marginAddLabel.textContent = info.label || 'Add comment';
      marginAddBtn.hidden = false;
      const btnRect = marginAddBtn.getBoundingClientRect();
      const left = Math.min(window.innerWidth - btnRect.width - 12, docRect.right + 16);
      const midY = info.rect.top + Math.min(info.rect.height / 2, 48) - btnRect.height / 2;
      const top = Math.max(64, Math.min(window.innerHeight - btnRect.height - 14, midY));
      marginAddBtn.style.left = `${Math.round(left)}px`;
      marginAddBtn.style.top = `${Math.round(top)}px`;
    } else if (selBubble && article) {
      if (marginAddBtn) marginAddBtn.hidden = true;
      selBubble.hidden = false;
      const bubbleRect = selBubble.getBoundingClientRect();
      const centerX = info.rect.left + info.rect.width / 2;
      const left = Math.max(12, Math.min(window.innerWidth - bubbleRect.width - 12, centerX - bubbleRect.width / 2));
      const top = info.rect.top > bubbleRect.height + 16 ? info.rect.top - bubbleRect.height - 10 : info.rect.bottom + 10;
      selBubble.style.left = `${Math.round(left)}px`;
      selBubble.style.top = `${Math.round(top)}px`;
    } else if (marginAddBtn) {
      // Narrow code view fallback: floating right-edge pill near selection.
      if (marginAddLabel) marginAddLabel.textContent = info.label || 'Add comment';
      marginAddBtn.hidden = false;
      const btnRect = marginAddBtn.getBoundingClientRect();
      const left = Math.max(12, window.innerWidth - btnRect.width - 16);
      const top = Math.max(64, Math.min(window.innerHeight - btnRect.height - 16, info.rect.top));
      marginAddBtn.style.left = `${Math.round(left)}px`;
      marginAddBtn.style.top = `${Math.round(top)}px`;
    }
  }

  function handleSelectionChange() {
    const info = article ? computeMarkdownSelection() : computeCodeDragSelection();
    if (!info || (info.rect.width === 0 && info.rect.height === 0)) {
      hideSelectionTriggers();
      return;
    }
    showMarginTrigger(info);
  }

  if (article) {
    article.addEventListener('mouseup', () => setTimeout(handleSelectionChange, 10));
    article.addEventListener('keyup', () => setTimeout(handleSelectionChange, 10));
    article.addEventListener('click', event => {
      const mark = event.target.closest('mark.cm[data-threads]');
      if (!mark) return;
      const sel = window.getSelection();
      if (sel && !sel.isCollapsed) return;
      const ids = mark.dataset.threads.split(' ').filter(Boolean);
      if (ids.length) focusThread(ids[0], false);
    });
  }

  if (sourcePre) {
    sourcePre.addEventListener('mouseup', () => setTimeout(handleSelectionChange, 10));
    sourcePre.addEventListener('keyup', () => setTimeout(handleSelectionChange, 10));
  }

  document.addEventListener('mousedown', event => {
    const insideMargin = marginAddBtn && !marginAddBtn.hidden && marginAddBtn.contains(event.target);
    const insideBubble = selBubble && !selBubble.hidden && selBubble.contains(event.target);
    if (!insideMargin && !insideBubble) {
      hideSelectionTriggers();
    }
  });
  window.addEventListener('scroll', hideSelectionTriggers, { passive: true });

  function acceptPendingSelection() {
    const pending = state.pendingSelection;
    if (!pending) return;
    hideSelectionTriggers();
    window.getSelection()?.removeAllRanges();
    startDraft(pending.anchor, pending.quote);
  }

  marginAddBtn?.addEventListener('click', acceptPendingSelection);
  selCommentBtn?.addEventListener('click', acceptPendingSelection);

  selQuoteBtn?.addEventListener('click', () => {
    const pending = state.pendingSelection;
    if (!pending) return;
    uiCopy(`> ${pending.quote}`, 'Quote copied');
    hideSelectionTriggers();
  });

  // Also support line-number click / Shift+Click selection from view.js.
  document.addEventListener('zshare:lines-selected', event => {
    state.selectedLines = event.detail;
    if (!event.detail) return;
    const { from, to, exact } = event.detail;
    const row = document.getElementById(`L${from}`);
    if (!row) return;
    const label = from === to ? `L${from}` : `L${from}–L${to}`;
    showMarginTrigger({
      anchor: { kind: 'lines', line_start: from, line_end: to, exact: exact || label },
      quote: `${from === to ? 'Line' : 'Lines'} ${label}${exact ? ` · ${exact}` : ''}`,
      rect: row.getBoundingClientRect(),
      label: `Comment ${label}`,
    });
  });

  lineCommentBtn?.addEventListener('click', () => {
    if (!state.selectedLines) return;
    const { from, to, exact } = state.selectedLines;
    const label = from === to ? `L${from}` : `L${from}–L${to}`;
    hideSelectionTriggers();
    startDraft({ kind: 'lines', line_start: from, line_end: to, exact: exact || label }, `${from === to ? 'Line' : 'Lines'} ${label}${exact ? ` · ${exact}` : ''}`);
  });

  function startDraft(anchor, quote) {
    state.draft = { anchor, quote };
    state.focusedId = '__draft__';
    state.filter = 'open';
    openComments();
    applyDocumentHighlights();
    requestAnimationFrame(() => {
      layoutMarginCards();
      const host = activeHost();
      const focusEl = host?.querySelector('.composer-card input[name="author"], .composer-card textarea');
      focusEl?.focus({ preventScroll: true });
      host?.querySelector('.composer-card')?.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
    });
  }

  // ---------- Google Docs Vertical Margin Alignment Engine ----------
  function getAnchorElement(anchor, id) {
    if (!anchor) return null;
    if (anchor.kind === 'lines' && anchor.line_start) {
      return document.getElementById(`L${anchor.line_start}`);
    }
    if (anchor.kind === 'text' && article) {
      if (id === '__draft__') return article.querySelector('mark.cm.is-draft');
      return article.querySelector(`mark.cm[data-threads~="${CSS.escape(id)}"]`);
    }
    return null;
  }

  function layoutMarginCards() {
    const host = activeHost();
    const stage = host?.querySelector('.thread-stage');
    if (!stage) return;

    const aligned = isMarginAlignedMode();
    stage.classList.toggle('is-aligned', aligned);

    const cards = [...stage.querySelectorAll(':scope > .thread-card, :scope > .composer-card')];
    if (!aligned || !cards.length) {
      stage.style.minHeight = '';
      for (const c of cards) c.style.top = '';
      return;
    }

    const stageTop = stage.getBoundingClientRect().top + window.scrollY;
    const gap = 12;

    const items = cards.map((card, idx) => {
      const id = card.dataset.threadCard || '__draft__';
      const anchor = id === '__draft__'
        ? state.draft?.anchor
        : state.threads.find(t => t.id === id)?.anchor;
      const targetEl = getAnchorElement(anchor, id);
      let idealTop = 0;
      if (targetEl) {
        const targetDocY = targetEl.getBoundingClientRect().top + window.scrollY;
        idealTop = Math.max(0, Math.round(targetDocY - stageTop - 6));
      }
      return { card, id, idealTop, height: card.offsetHeight, top: idealTop, order: idx };
    });

    items.sort((a, b) => (a.idealTop - b.idealTop) || (a.order - b.order));

    // Anchor focused card at its exact line/paragraph, push neighbors cleanly without overlap.
    const focusIdx = items.findIndex(it => it.id === state.focusedId);
    if (focusIdx !== -1) {
      items[focusIdx].top = items[focusIdx].idealTop;
      for (let i = focusIdx + 1; i < items.length; i++) {
        items[i].top = Math.max(items[i].idealTop, items[i - 1].top + items[i - 1].height + gap);
      }
      for (let i = focusIdx - 1; i >= 0; i--) {
        items[i].top = Math.min(items[i].idealTop, items[i + 1].top - items[i].height - gap);
      }
      if (items[0].top < 0) {
        items[0].top = 0;
        for (let i = 1; i < items.length; i++) {
          items[i].top = Math.max(items[i].top, items[i - 1].top + items[i - 1].height + gap);
        }
      }
    } else {
      let cursor = 0;
      for (const it of items) {
        it.top = Math.max(it.idealTop, cursor);
        cursor = it.top + it.height + gap;
      }
    }

    let maxBottom = 0;
    for (const it of items) {
      it.card.style.top = `${Math.round(it.top)}px`;
      maxBottom = Math.max(maxBottom, it.top + it.height);
    }
    stage.style.minHeight = `${Math.round(maxBottom + 24)}px`;
  }

  // ---------- Bidirectional Focus & Scroll ----------
  function focusThread(threadId, scrollToDoc = true) {
    const thread = state.threads.find(t => t.id === threadId);
    if (!thread) return;
    state.focusedId = threadId;
    state.filter = thread.resolved ? 'resolved' : 'open';
    openComments();
    applyDocumentHighlights();

    if (scrollToDoc) {
      const target = getAnchorElement(thread.anchor, thread.id);
      target?.scrollIntoView({ behavior: 'smooth', block: 'center' });
    }

    requestAnimationFrame(() => {
      layoutMarginCards();
      const card = activeHost()?.querySelector(`[data-thread-card="${CSS.escape(threadId)}"]`);
      if (!scrollToDoc) card?.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
    });
  }

  // ---------- Panel Rendering (100% textContent, zero innerHTML XSS) ----------
  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text != null) node.textContent = text;
    return node;
  }

  function renderPanel() {
    const host = activeHost();
    if (!host) return;
    host.replaceChildren();
    stageResizeObserver?.disconnect();
    syncContainers();

    const openThreads = state.threads.filter(t => !t.resolved);
    const resolvedThreads = state.threads.filter(t => t.resolved);
    const visibleThreads = state.filter === 'resolved' ? resolvedThreads : openThreads;

    // Sticky compact control bar (filters, refresh, add general comment, identity chip)
    const headWrap = el('div', 'comments-rail-head');

    const subbar = el('div', 'comments-subbar');
    const pills = el('div', 'filter-pills');
    const openPill = el('button', `fpill${state.filter === 'open' ? ' is-active' : ''}`, `Open (${openThreads.length})`);
    openPill.type = 'button';
    openPill.addEventListener('click', () => { state.filter = 'open'; renderPanel(); });
    const resPill = el('button', `fpill${state.filter === 'resolved' ? ' is-active' : ''}`, `Resolved (${resolvedThreads.length})`);
    resPill.type = 'button';
    resPill.addEventListener('click', () => { state.filter = 'resolved'; renderPanel(); });
    pills.append(openPill, resPill);

    const actions = el('div', 'comments-sub-actions');
    const refreshBtn = el('button', 'mini-btn', '↻');
    refreshBtn.type = 'button';
    refreshBtn.title = 'Refresh comments';
    refreshBtn.addEventListener('click', async () => {
      await fetchComments(false);
      uiToast('Comments refreshed');
    });
    const addGeneralBtn = el('button', 'mini-btn mini-btn-accent', '+ Comment');
    addGeneralBtn.type = 'button';
    addGeneralBtn.title = 'Add a general comment';
    addGeneralBtn.addEventListener('click', () => startDraft({ kind: 'file' }, 'General comment'));
    actions.append(refreshBtn, addGeneralBtn);
    subbar.append(pills, actions);
    headWrap.append(subbar);

    const authorName = getAuthorName();
    const idBar = el('div', 'identity-bar');
    if (authorName && !state.editingName) {
      const left = el('div', 'identity-chip');
      const av = el('span', `avatar avatar-sm ${avatarClass(authorName)}`, avatarInitial(authorName));
      const label = el('span', null, 'As ');
      const strong = el('strong', null, authorName);
      left.append(av, label, strong);
      const changeBtn = el('button', 'link-btn', 'Change');
      changeBtn.type = 'button';
      changeBtn.addEventListener('click', () => { state.editingName = true; renderPanel(); });
      idBar.append(left, changeBtn);
    } else if (state.editingName) {
      const form = el('form', 'name-edit-form');
      const input = document.createElement('input');
      input.type = 'text';
      input.maxLength = 64;
      input.value = authorName;
      input.placeholder = 'Your name';
      input.className = 'name-input';
      const saveBtn = el('button', 'send-btn', 'Save');
      saveBtn.type = 'submit';
      const cancelBtn = el('button', 'mini-btn', 'Cancel');
      cancelBtn.type = 'button';
      cancelBtn.addEventListener('click', () => { state.editingName = false; renderPanel(); });
      form.addEventListener('submit', event => {
        event.preventDefault();
        if (!setAuthorName(input.value)) return;
        state.editingName = false;
        uiToast(`Name saved as ${getAuthorName()}`);
        renderPanel();
      });
      form.append(input, saveBtn, cancelBtn);
      idBar.append(form);
    } else {
      idBar.append(el('span', 'identity-hint', 'Enter your name once — auto-remembered.'));
    }
    headWrap.append(idBar);
    host.append(headWrap);

    if (!visibleThreads.length && !state.draft) {
      const empty = el('div', 'comments-empty');
      if (state.filter === 'resolved') {
        empty.append(el('p', null, 'No resolved comments yet.'));
      } else {
        const hint = article
          ? 'Select text to comment beside the paragraph, or click "+ Comment".'
          : sourceCode
            ? 'Drag-select any code lines (or click line numbers) to comment right beside them.'
            : 'No comments yet. Click "+ Comment" above to start a discussion.';
        empty.append(el('p', null, hint));
      }
      host.append(empty);
      return;
    }

    const stage = el('div', 'thread-stage');
    if (state.draft) {
      stage.append(buildComposerCard(state.draft));
    }
    for (const thread of visibleThreads) {
      stage.append(buildThreadCard(thread));
    }
    host.append(stage);

    requestAnimationFrame(() => layoutMarginCards());
    if (window.ResizeObserver && isMarginAlignedMode()) {
      stageResizeObserver = new ResizeObserver(() => layoutMarginCards());
      for (const child of stage.children) stageResizeObserver.observe(child);
    }
  }

  function canReplaceAnchor(anchor) {
    return Boolean(window.__zshareEditor?.isEditable && anchor && (anchor.kind === 'lines' || anchor.kind === 'text'));
  }

  function extractOriginalSnippet(anchor) {
    if (!anchor) return '';
    if (anchor.kind === 'lines') {
      const raw = window.__zshareEditor?.getRawText?.();
      if (raw != null && Number.isInteger(anchor.line_start) && Number.isInteger(anchor.line_end)) {
        const lines = raw.replace(/\r\n/g, '\n').split('\n');
        const start = Math.max(0, anchor.line_start - 1);
        const end = Math.min(lines.length, anchor.line_end);
        if (end > start) return lines.slice(start, end).join('\n');
      }
      return anchor.exact || '';
    }
    if (anchor.kind === 'text') return anchor.exact || '';
    return '';
  }

  function buildSuggestionDiff(originalText, suggestedText) {
    const pre = el('pre', 'diff-block suggestion-diff');
    const origLines = (originalText || '').replace(/\r\n/g, '\n').split('\n');
    const nextLines = (suggestedText || '').replace(/\r\n/g, '\n').split('\n');
    if (originalText) {
      for (const l of origLines.slice(0, 12)) {
        pre.append(el('div', 'diff-line diff-del', `- ${l}`));
      }
      if (origLines.length > 12) pre.append(el('div', 'diff-line diff-ctx', `  … ${origLines.length - 12} more lines`));
    }
    for (const l of nextLines.slice(0, 16)) {
      pre.append(el('div', 'diff-line diff-add', `+ ${l}`));
    }
    if (nextLines.length > 16) pre.append(el('div', 'diff-line diff-ctx', `  … ${nextLines.length - 16} more lines`));
    return pre;
  }

  async function applyReplacement(thread, replacementText, triggerBtn) {
    const editor = window.__zshareEditor;
    if (!editor?.isEditable) return;
    if (triggerBtn) triggerBtn.disabled = true;
    try {
      await apiRequest(`${apiUrl}/${encodeURIComponent(thread.id)}/apply`, {
        method: 'POST',
        body: JSON.stringify({
          replacement: replacementText,
          base_rev: editor.getFileRev(),
          author: getAuthorName() || 'Anonymous',
          resolve: true,
        }),
      });
      uiToast('Applied replacement to document');
      editor.reloadPreservingScroll();
    } catch (err) {
      if (triggerBtn) triggerBtn.disabled = false;
      if (err.status === 403 && editor.openUnlock) {
        editor.openUnlock(() => applyReplacement(thread, replacementText, triggerBtn));
        return;
      }
      if (err.status === 409 && editor.openWithContext) {
        uiToast(err.message);
        editor.openWithContext({
          banner: 'Could not auto-locate exact source slice — review and apply this replacement manually:',
          suggestedText: replacementText,
          searchHint: thread.anchor?.exact || '',
          summary: `Applied comment ${thread.id}`,
        });
        return;
      }
      uiToast(err.message);
    }
  }

  function buildComposerCard(draft) {
    const card = el('form', 'composer-card');
    card.dataset.threadCard = '__draft__';
    const banner = el('div', 'composer-banner');
    banner.append(el('span', null, 'New comment'));
    const close = el('button', 'mini-btn', '×');
    close.type = 'button';
    close.addEventListener('click', () => {
      state.draft = null;
      state.focusedId = null;
      clearDraftHighlight();
      renderPanel();
    });
    banner.append(close);

    const inner = el('div', 'composer-body');
    if (draft.quote) {
      const quoteRow = el('div', 'thread-quote');
      quoteRow.append(el('span', 'quote-bar quote-bar-accent'), el('span', null, draft.quote));
      inner.append(quoteRow);
    }

    const savedName = getAuthorName();
    let nameInput = null;
    if (!savedName) {
      const nameRow = el('div', 'name-row');
      nameRow.append(el('label', null, 'Name'));
      nameInput = document.createElement('input');
      nameInput.type = 'text';
      nameInput.name = 'author';
      nameInput.maxLength = 64;
      nameInput.required = true;
      nameInput.placeholder = 'Enter once, remembered';
      nameInput.className = 'name-input';
      nameRow.append(nameInput);
      inner.append(nameRow);
    }

    const ta = document.createElement('textarea');
    ta.name = 'body';
    ta.rows = 3;
    ta.required = true;
    ta.maxLength = 4096;
    ta.className = 'reply-input';
    ta.placeholder = savedName ? `Comment as ${savedName}…` : 'Write a comment…';
    ta.addEventListener('keydown', event => {
      if (event.key === 'Enter' && (event.ctrlKey || event.metaKey) && !event.isComposing) {
        event.preventDefault();
        card.requestSubmit();
      }
    });
    inner.append(ta);

    let suggestBox = null;
    let suggestTa = null;
    let suggestActive = false;
    const canSuggest = canReplaceAnchor(draft.anchor);

    if (canSuggest) {
      suggestBox = el('div', 'suggest-editor');
      suggestBox.hidden = true;
      suggestBox.append(el('div', 'suggest-label', 'Suggested replacement'));
      suggestTa = document.createElement('textarea');
      suggestTa.rows = 4;
      suggestTa.maxLength = 8192;
      suggestTa.spellcheck = false;
      suggestTa.className = 'reply-input suggest-input';
      suggestTa.value = extractOriginalSnippet(draft.anchor);
      suggestTa.addEventListener('keydown', event => {
        if (event.key === 'Enter' && (event.ctrlKey || event.metaKey) && !event.isComposing) {
          event.preventDefault();
          card.requestSubmit();
        }
      });
      suggestBox.append(suggestTa);
      inner.append(suggestBox);
    }

    const foot = el('div', 'reply-foot');
    const footLeft = el('div', 'reply-foot-left');
    if (canSuggest) {
      const toggleSuggest = el('button', 'mini-btn', '± Suggest edit');
      toggleSuggest.type = 'button';
      toggleSuggest.addEventListener('click', () => {
        suggestActive = !suggestActive;
        if (suggestBox) suggestBox.hidden = !suggestActive;
        toggleSuggest.classList.toggle('mini-btn-accent', suggestActive);
        ta.required = !suggestActive;
        if (suggestActive) {
          ta.rows = 2;
          ta.placeholder = 'Optional note for this suggestion…';
          suggestTa?.focus();
        } else {
          ta.rows = 3;
          ta.placeholder = savedName ? `Comment as ${savedName}…` : 'Write a comment…';
        }
        requestAnimationFrame(() => layoutMarginCards());
      });
      footLeft.append(toggleSuggest);
    } else {
      footLeft.append(el('span', 'reply-hint', '⌘/Ctrl + Enter'));
    }
    const submitBtn = el('button', 'send-btn', 'Comment');
    submitBtn.type = 'submit';
    foot.append(footLeft, submitBtn);

    inner.append(foot);
    card.append(banner, inner);

    card.addEventListener('submit', async event => {
      event.preventDefault();
      if (submitBtn.disabled) return;
      const author = nameInput ? setAuthorName(nameInput.value) : getAuthorName();
      if (!author) {
        uiToast('Please enter your name');
        nameInput?.focus();
        return;
      }
      const text = ta.value.trim();
      const suggestion = suggestActive && suggestTa ? suggestTa.value : null;
      if (!text && suggestion === null) return;

      submitBtn.disabled = true;
      try {
        const payload = {
          file: commentFile,
          anchor: draft.anchor,
          author,
          body: text,
        };
        if (suggestion !== null) payload.suggestion = suggestion;
        const res = await apiRequest(apiUrl, {
          method: 'POST',
          body: JSON.stringify(payload),
        });
        state.seq = Math.max(state.seq, res.seq || 0);
        if (res.thread) {
          state.threads.push(res.thread);
          state.focusedId = res.thread.id;
        }
        state.draft = null;
        updateBadges();
        applyDocumentHighlights();
        renderPanel();
        resetPolling();
        uiToast(suggestion !== null ? 'Suggestion posted' : 'Comment posted');
      } catch (err) {
        uiToast(err.message);
        submitBtn.disabled = false;
      }
    });

    return card;
  }

  function anchorLabel(anchor) {
    if (!anchor) return 'General comment';
    if (anchor.kind === 'lines') {
      const range = anchor.line_start === anchor.line_end
        ? `L${anchor.line_start}`
        : `L${anchor.line_start}–L${anchor.line_end}`;
      return anchor.exact ? `${range} · ${anchor.exact}` : range;
    }
    if (anchor.kind === 'text' && anchor.exact) return anchor.exact;
    return 'General comment';
  }

  function buildThreadCard(thread) {
    const card = el('section', `thread-card${thread.id === state.focusedId ? ' is-focused' : ''}${thread.resolved ? ' is-resolved' : ''}`);
    card.dataset.threadCard = thread.id;
    card.addEventListener('click', event => {
      if (event.target.closest('button, input, textarea, a')) return;
      if (state.focusedId !== thread.id) {
        state.focusedId = thread.id;
        applyDocumentHighlights();
        for (const c of activeHost()?.querySelectorAll('.thread-card.is-focused') || []) {
          c.classList.toggle('is-focused', c === card);
        }
        layoutMarginCards();
      }
    });

    const replaceable = !thread.resolved && canReplaceAnchor(thread.anchor);
    let replacePanel = null;
    let replaceTa = null;

    function openReplacePanel(initialText) {
      if (!replacePanel || !replaceTa) return;
      replaceTa.value = initialText;
      replacePanel.hidden = false;
      replaceTa.focus();
      requestAnimationFrame(() => layoutMarginCards());
    }

    const head = el('div', 'thread-head');
    const quoteBtn = el('button', 'thread-quote');
    quoteBtn.type = 'button';
    quoteBtn.title = 'Jump to highlighted range';
    quoteBtn.append(el('span', 'quote-bar'), el('span', null, anchorLabel(thread.anchor)));
    quoteBtn.addEventListener('click', () => focusThread(thread.id, true));

    const actions = el('div', 'thread-actions');
    if (thread.applied) {
      actions.append(el('span', 'applied-badge', 'Applied'));
    }
    if (replaceable) {
      const replaceBtn = el('button', 'mini-btn', 'Replace');
      replaceBtn.type = 'button';
      replaceBtn.title = 'Replace selected content with comment text';
      replaceBtn.addEventListener('click', () => {
        if (replacePanel && !replacePanel.hidden) {
          replacePanel.hidden = true;
          requestAnimationFrame(() => layoutMarginCards());
        } else {
          openReplacePanel(thread.suggestion ?? thread.body);
        }
      });
      actions.append(replaceBtn);
    }

    const linkBtn = el('button', 'mini-btn', '#');
    linkBtn.type = 'button';
    linkBtn.title = 'Copy comment link';
    linkBtn.addEventListener('click', () => {
      const url = new URL(location.href);
      url.hash = `comment-${thread.id}`;
      uiCopy(url.href, 'Comment link copied');
    });

    const resolveBtn = el('button', `mini-btn${thread.resolved ? '' : ' mini-btn-resolve'}`, thread.resolved ? 'Reopen' : '✓ Resolve');
    resolveBtn.type = 'button';
    resolveBtn.addEventListener('click', async () => {
      resolveBtn.disabled = true;
      try {
        const res = await apiRequest(`${apiUrl}/${encodeURIComponent(thread.id)}`, {
          method: 'PATCH',
          body: JSON.stringify({ resolved: !thread.resolved, author: getAuthorName() }),
        });
        state.seq = Math.max(state.seq, res.seq || 0);
        thread.resolved = !!res.resolved;
        thread.resolved_by = res.resolved_by || null;
        if (state.focusedId === thread.id) state.focusedId = null;
        updateBadges();
        applyDocumentHighlights();
        renderPanel();
        uiToast(thread.resolved ? 'Resolved' : 'Reopened');
      } catch (err) {
        uiToast(err.message);
        resolveBtn.disabled = false;
      }
    });

    actions.append(linkBtn, resolveBtn);
    head.append(quoteBtn, actions);
    card.append(head);

    const bodyBox = el('div', 'thread-body');
    bodyBox.append(buildCommentItem(thread, {
      id: thread.comment_id,
      author: thread.author,
      body: thread.body,
      suggestion: thread.suggestion ?? null,
      ts: thread.ts,
      is_mine: thread.is_mine,
    }, true, replaceable ? openReplacePanel : null));

    for (const reply of (thread.replies || [])) {
      bodyBox.append(buildCommentItem(thread, reply, false, replaceable ? openReplacePanel : null));
    }

    if (replaceable) {
      replacePanel = el('div', 'replace-panel');
      replacePanel.hidden = true;
      replacePanel.append(el('div', 'suggest-label', 'Replace target selection with:'));
      replaceTa = document.createElement('textarea');
      replaceTa.rows = 3;
      replaceTa.maxLength = 8192;
      replaceTa.spellcheck = false;
      replaceTa.className = 'reply-input suggest-input';
      const rFoot = el('div', 'reply-foot');
      const rCancel = el('button', 'mini-btn', 'Cancel');
      rCancel.type = 'button';
      rCancel.addEventListener('click', () => {
        replacePanel.hidden = true;
        requestAnimationFrame(() => layoutMarginCards());
      });
      const rApply = el('button', 'send-btn', 'Apply to doc');
      rApply.type = 'button';
      rApply.addEventListener('click', () => applyReplacement(thread, replaceTa.value, rApply));
      rFoot.append(rCancel, rApply);
      replacePanel.append(replaceTa, rFoot);
      bodyBox.append(replacePanel);
    }

    card.append(bodyBox);

    if (!thread.resolved) {
      const replyForm = el('form', 'reply-box');
      const savedName = getAuthorName();
      let nameInput = null;
      if (!savedName) {
        const row = el('div', 'name-row');
        row.append(el('label', null, 'Name'));
        nameInput = document.createElement('input');
        nameInput.type = 'text';
        nameInput.maxLength = 64;
        nameInput.required = true;
        nameInput.placeholder = 'Your name (saved once)';
        nameInput.className = 'name-input';
        row.append(nameInput);
        replyForm.append(row);
      }

      const ta = document.createElement('textarea');
      ta.rows = 1;
      ta.required = true;
      ta.maxLength = 4096;
      ta.className = 'reply-input';
      ta.placeholder = savedName ? `Reply as ${savedName}…` : 'Reply…';
      ta.addEventListener('focus', () => {
        ta.rows = 2;
        requestAnimationFrame(() => layoutMarginCards());
      });
      ta.addEventListener('keydown', event => {
        if (event.key === 'Enter' && (event.ctrlKey || event.metaKey) && !event.isComposing) {
          event.preventDefault();
          replyForm.requestSubmit();
        }
      });

      const foot = el('div', 'reply-foot');
      foot.append(el('span', 'reply-hint', '⌘/Ctrl + Enter'));
      const sendBtn = el('button', 'send-btn', 'Reply');
      sendBtn.type = 'submit';
      foot.append(sendBtn);
      replyForm.append(ta, foot);

      replyForm.addEventListener('submit', async event => {
        event.preventDefault();
        if (sendBtn.disabled) return;
        const author = nameInput ? setAuthorName(nameInput.value) : getAuthorName();
        if (!author) {
          uiToast('Please enter your name');
          nameInput?.focus();
          return;
        }
        const text = ta.value.trim();
        if (!text) return;
        sendBtn.disabled = true;
        try {
          const res = await apiRequest(`${apiUrl}/${encodeURIComponent(thread.id)}/replies`, {
            method: 'POST',
            body: JSON.stringify({ author, body: text }),
          });
          state.seq = Math.max(state.seq, res.seq || 0);
          if (res.reply) {
            thread.replies = thread.replies || [];
            thread.replies.push(res.reply);
          }
          state.focusedId = thread.id;
          renderPanel();
          resetPolling();
          uiToast('Reply posted');
        } catch (err) {
          uiToast(err.message);
          sendBtn.disabled = false;
        }
      });

      card.append(replyForm);
    }

    return card;
  }

  function buildCommentItem(thread, item, isRoot, onUseReplace) {
    const threadId = thread.id;
    const row = el('div', 'comment-item');
    const av = el('div', `avatar ${avatarClass(item.author)}`, avatarInitial(item.author));
    const main = el('div', 'comment-main');
    const meta = el('div', 'comment-meta');

    const authorWrap = el('span', 'comment-author');
    authorWrap.append(document.createTextNode(item.author));
    if (item.is_mine) authorWrap.append(el('span', 'you-tag', 'You'));

    const rightMeta = el('span', 'comment-meta-right');
    rightMeta.append(el('span', 'comment-time', formatRelativeTime(item.ts)));
    if (onUseReplace && !isRoot) {
      const useBtn = el('button', 'del-btn', 'Use');
      useBtn.type = 'button';
      useBtn.title = 'Use this reply text to replace selection';
      useBtn.addEventListener('click', () => onUseReplace(item.suggestion ?? item.body));
      rightMeta.append(useBtn);
    }
    if (item.is_mine) {
      const delBtn = el('button', 'del-btn', 'Delete');
      delBtn.type = 'button';
      delBtn.title = isRoot ? 'Delete thread' : 'Delete reply';
      delBtn.addEventListener('click', async () => {
        delBtn.disabled = true;
        try {
          const res = await apiRequest(`${apiUrl}/${encodeURIComponent(threadId)}/${encodeURIComponent(item.id)}`, { method: 'DELETE' });
          state.seq = Math.max(state.seq, res.seq || 0);
          if (isRoot) {
            state.threads = state.threads.filter(t => t.id !== threadId);
            if (state.focusedId === threadId) state.focusedId = null;
          } else {
            const t = state.threads.find(x => x.id === threadId);
            if (t) t.replies = (t.replies || []).filter(r => r.id !== item.id);
          }
          updateBadges();
          applyDocumentHighlights();
          renderPanel();
          uiToast('Deleted');
        } catch (err) {
          uiToast(err.message);
          delBtn.disabled = false;
        }
      });
      rightMeta.append(delBtn);
    }

    meta.append(authorWrap, rightMeta);
    const bodyP = el('p', 'comment-text', item.body);
    main.append(meta, bodyP);

    if (item.suggestion != null) {
      const box = el('div', 'suggestion-card');
      box.append(buildSuggestionDiff(extractOriginalSnippet(thread.anchor), item.suggestion));
      if (!thread.resolved && canReplaceAnchor(thread.anchor)) {
        const foot = el('div', 'suggestion-foot');
        const applyBtn = el('button', 'mini-btn mini-btn-accent', 'Apply suggestion');
        applyBtn.type = 'button';
        applyBtn.addEventListener('click', () => applyReplacement(thread, item.suggestion, applyBtn));
        foot.append(applyBtn);
        box.append(foot);
      }
      main.append(box);
    }

    row.append(av, main);
    return row;
  }

  // ---------- Keyboard Shortcuts ----------
  document.addEventListener('keydown', event => {
    if (event.metaKey || event.ctrlKey || event.altKey) return;
    const tag = event.target?.tagName;
    if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || event.target?.isContentEditable) return;

    if (event.key === 'm') {
      event.preventDefault();
      if (state.pendingSelection) {
        acceptPendingSelection();
      } else {
        toggleComments();
      }
    } else if (event.key === 'Escape') {
      hideSelectionTriggers();
      if (!usesInlineRail() && state.panelOpen) closeComments();
    }
  });

  // ---------- Bootstrap ----------
  async function init() {
    syncContainers();
    await fetchComments(true);

    const m = location.hash.match(/^#comment-([a-zA-Z0-9_-]+)$/);
    if (m) {
      focusThread(m[1], true);
    } else if (isCommentsVisible()) {
      requestAnimationFrame(() => layoutMarginCards());
      resetPolling();
    }
  }

  init();
})();
