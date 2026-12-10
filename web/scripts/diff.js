(() => {
  'use strict';

  const body = document.body;
  const editApi = body.dataset.editApi || '';
  const editFile = body.dataset.commentFile || '';
  const editPolicy = body.dataset.editPolicy || 'open';
  const fileRev = body.dataset.fileRev || '';
  const ui = window.__zshareUI || {};

  const currentInput = document.getElementById('diff-current-input');
  const fromSelect = document.getElementById('diff-from');
  const toSelect = document.getElementById('diff-to');
  const swapBtn = document.getElementById('diff-swap');
  const statsEl = document.getElementById('diff-stats');
  const splitBtn = document.getElementById('diff-layout-split');
  const unifiedBtn = document.getElementById('diff-layout-unified');
  const contextBtn = document.getElementById('diff-context-btn');
  const wrapBtn = document.getElementById('diff-wrap-btn');
  const restoreBtn = document.getElementById('diff-restore-btn');
  const policyNote = document.getElementById('diff-policy-note');
  const metaStrip = document.getElementById('diff-meta-strip');
  const pasteBox = document.getElementById('diff-paste-box');
  const pasteInput = document.getElementById('diff-paste-input');
  const pasteClearBtn = document.getElementById('diff-paste-clear');
  const stage = document.getElementById('diff-stage');

  const unlockBar = document.getElementById('unlock-bar');
  const unlockForm = document.getElementById('unlock-form');
  const unlockInput = document.getElementById('unlock-token-input');
  const unlockCloseBtn = document.getElementById('unlock-close');

  if (!editApi || !editFile || !currentInput || !stage) return;

  const currentText = currentInput.value;
  const revCache = new Map();
  let revisions = [];
  let canEdit = editPolicy !== 'owner';
  let layout = (() => {
    try {
      const saved = localStorage.getItem('zshare-diff-layout');
      if (saved === 'split' || saved === 'unified') return saved;
    } catch {}
    return window.innerWidth >= 900 ? 'split' : 'unified';
  })();
  let showFullFile = false;
  let wrapLines = false;
  let expandedGaps = new Set();

  function showToast(msg) {
    ui.showToast?.(msg);
  }

  // ---------- Auth Helpers (shared localStorage keys with editor.js) ----------
  function getClientSecret() {
    try {
      let s = localStorage.getItem('zshare-client-secret') || '';
      if (s.length >= 32) return s;
      const bytes = new Uint8Array(24);
      crypto.getRandomValues(bytes);
      s = [...bytes].map(b => b.toString(16).padStart(2, '0')).join('');
      localStorage.setItem('zshare-client-secret', s);
      return s;
    } catch {
      return '';
    }
  }
  function editTokenKey() { return `zshare-edit-token:${editApi}`; }
  function getEditToken() {
    try { return localStorage.getItem(editTokenKey()) || ''; } catch { return ''; }
  }
  function setEditToken(tok) {
    try {
      const clean = tok.trim();
      if (clean) localStorage.setItem(editTokenKey(), clean);
    } catch {}
  }
  function getStoredAuthor() {
    try { return (localStorage.getItem('zshare-author-name') || '').trim(); } catch { return ''; }
  }
  function getAuthHeaders(extra = {}) {
    const headers = new Headers(extra);
    const secret = getClientSecret();
    if (secret) headers.set('X-Zshare-Client-Secret', secret);
    const token = getEditToken();
    if (token) headers.set('X-Zshare-Edit-Token', token);
    return headers;
  }

  function formatRelTime(ts) {
    const diff = Math.max(0, Math.floor((Date.now() - ts) / 1000));
    if (diff < 45) return 'just now';
    const mins = Math.floor(diff / 60);
    if (mins < 60) return `${mins}m ago`;
    const hours = Math.floor(mins / 60);
    if (hours < 24) return `${hours}h ago`;
    const days = Math.floor(hours / 24);
    if (days < 14) return `${days}d ago`;
    return new Date(ts).toLocaleDateString();
  }

  function formatBytes(bytes) {
    if (bytes < 1024) return `${bytes} B`;
    if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KiB`;
    return `${(bytes / (1024 * 1024)).toFixed(1)} MiB`;
  }

  function splitLines(text) {
    if (!text) return [];
    const norm = text.replace(/\r\n/g, '\n');
    const arr = norm.split('\n');
    if (arr.length > 0 && arr[arr.length - 1] === '') arr.pop();
    return arr;
  }

  // ---------- Myers O(ND) Line Diff Algorithm ----------
  function computeDiffOps(a, b) {
    let prefix = 0;
    while (prefix < a.length && prefix < b.length && a[prefix] === b[prefix]) prefix++;
    let suffix = 0;
    while (
      suffix < a.length - prefix &&
      suffix < b.length - prefix &&
      a[a.length - 1 - suffix] === b[b.length - 1 - suffix]
    ) suffix++;

    const midA = a.slice(prefix, a.length - suffix);
    const midB = b.slice(prefix, b.length - suffix);
    const ops = [];

    for (let i = 0; i < prefix; i++) {
      ops.push({ type: 'eq', oldLine: i + 1, newLine: i + 1, text: a[i] });
    }

    if (midA.length > 0 || midB.length > 0) {
      const midOps = myersDiff(midA, midB, prefix + 1, prefix + 1);
      for (const op of midOps) ops.push(op);
    }

    const oldTail = a.length - suffix;
    const newTail = b.length - suffix;
    for (let i = 0; i < suffix; i++) {
      ops.push({ type: 'eq', oldLine: oldTail + i + 1, newLine: newTail + i + 1, text: a[oldTail + i] });
    }
    return ops;
  }

  function myersDiff(a, b, oldBase, newBase) {
    const n = a.length;
    const m = b.length;
    if (n === 0) return b.map((t, j) => ({ type: 'add', oldLine: null, newLine: newBase + j, text: t }));
    if (m === 0) return a.map((t, i) => ({ type: 'del', oldLine: oldBase + i, newLine: null, text: t }));

    const max = Math.min(n + m, 2200);
    const offset = max;
    const v = new Int32Array(2 * max + 1);
    const trace = [];
    let foundD = -1;

    outer: for (let d = 0; d <= max; d++) {
      trace.push(v.slice());
      for (let k = -d; k <= d; k += 2) {
        let x;
        if (k === -d || (k !== d && v[offset + k - 1] < v[offset + k + 1])) {
          x = v[offset + k + 1];
        } else {
          x = v[offset + k - 1] + 1;
        }
        let y = x - k;
        while (x < n && y < m && a[x] === b[y]) {
          x++;
          y++;
        }
        v[offset + k] = x;
        if (x >= n && y >= m) {
          foundD = d;
          break outer;
        }
      }
    }

    if (foundD === -1) {
      // Fallback for huge wholesale rewrites so UI remains instant
      const out = [];
      for (let i = 0; i < n; i++) out.push({ type: 'del', oldLine: oldBase + i, newLine: null, text: a[i] });
      for (let j = 0; j < m; j++) out.push({ type: 'add', oldLine: null, newLine: newBase + j, text: b[j] });
      return out;
    }

    const rev = [];
    let x = n;
    let y = m;
    for (let d = foundD; d > 0; d--) {
      const prev = trace[d];
      const k = x - y;
      let prevK;
      if (k === -d || (k !== d && prev[offset + k - 1] < prev[offset + k + 1])) {
        prevK = k + 1;
      } else {
        prevK = k - 1;
      }
      const prevX = prev[offset + prevK];
      const prevY = prevX - prevK;
      while (x > prevX && y > prevY) {
        rev.push({ type: 'eq', oldLine: oldBase + x - 1, newLine: newBase + y - 1, text: a[x - 1] });
        x--;
        y--;
      }
      if (x === prevX) {
        rev.push({ type: 'add', oldLine: null, newLine: newBase + y - 1, text: b[y - 1] });
        y--;
      } else {
        rev.push({ type: 'del', oldLine: oldBase + x - 1, newLine: null, text: a[x - 1] });
        x--;
      }
    }
    while (x > 0 && y > 0) {
      rev.push({ type: 'eq', oldLine: oldBase + x - 1, newLine: newBase + y - 1, text: a[x - 1] });
      x--;
      y--;
    }
    rev.reverse();
    return rev;
  }

  // ---------- Intra-Line Word Diff Highlighting ----------
  function tokenizeLine(str) {
    return str.match(/[A-Za-z0-9_]+|\s+|[^\sA-Za-z0-9_]+/g) || [];
  }

  function diffWords(oldStr, newStr) {
    if (oldStr.length > 600 || newStr.length > 600) return null;
    const a = tokenizeLine(oldStr);
    const b = tokenizeLine(newStr);
    if (a.length * b.length > 40000) return null;

    const n = a.length;
    const m = b.length;
    const dp = Array.from({ length: n + 1 }, () => new Uint16Array(m + 1));
    for (let i = n - 1; i >= 0; i--) {
      for (let j = m - 1; j >= 0; j--) {
        dp[i][j] = a[i] === b[j] ? dp[i + 1][j + 1] + 1 : Math.max(dp[i + 1][j], dp[i][j + 1]);
      }
    }
    if (dp[0][0] === 0) return null; // Totally different lines; whole-line tint is cleaner

    const oldSegs = [];
    const newSegs = [];
    let i = 0;
    let j = 0;
    function push(arr, changed, text) {
      if (arr.length && arr[arr.length - 1].changed === changed) arr[arr.length - 1].text += text;
      else arr.push({ changed, text });
    }
    while (i < n && j < m) {
      if (a[i] === b[j]) {
        push(oldSegs, false, a[i]);
        push(newSegs, false, b[j]);
        i++;
        j++;
      } else if (dp[i + 1][j] >= dp[i][j + 1]) {
        push(oldSegs, true, a[i++]);
      } else {
        push(newSegs, true, b[j++]);
      }
    }
    while (i < n) push(oldSegs, true, a[i++]);
    while (j < m) push(newSegs, true, b[j++]);
    return { oldSegs, newSegs };
  }

  function appendHighlightedText(container, text, segs, markClass) {
    if (!segs) {
      container.textContent = text;
      return;
    }
    for (const seg of segs) {
      if (seg.changed) {
        const m = document.createElement('mark');
        m.className = markClass;
        m.textContent = seg.text;
        container.append(m);
      } else {
        container.append(document.createTextNode(seg.text));
      }
    }
  }

  // ---------- Build Display Blocks (Hunks + Collapsible Gaps) ----------
  function buildRowsWithContext(ops) {
    const context = 3;
    if (showFullFile) return [{ kind: 'ops', ops }];

    const changedIndices = [];
    for (let i = 0; i < ops.length; i++) {
      if (ops[i].type !== 'eq') changedIndices.push(i);
    }
    if (changedIndices.length === 0) return [];

    // Mark visible lines within context radius
    const visible = new Uint8Array(ops.length);
    for (const idx of changedIndices) {
      const lo = Math.max(0, idx - context);
      const hi = Math.min(ops.length - 1, idx + context);
      for (let k = lo; k <= hi; k++) visible[k] = 1;
    }

    const blocks = [];
    let i = 0;
    let gapId = 0;
    while (i < ops.length) {
      if (visible[i]) {
        const start = i;
        while (i < ops.length && visible[i]) i++;
        blocks.push({ kind: 'ops', ops: ops.slice(start, i) });
      } else {
        const start = i;
        while (i < ops.length && !visible[i]) i++;
        const id = gapId++;
        if (expandedGaps.has(id) || i - start <= 2) {
          blocks.push({ kind: 'ops', ops: ops.slice(start, i) });
        } else {
          blocks.push({ kind: 'gap', id, count: i - start, start, end: i, ops: ops.slice(start, i) });
        }
      }
    }
    return blocks;
  }

  // Pair consecutive del/add runs for Split view & word-level highlights
  function buildPairedRows(ops) {
    const rows = [];
    let i = 0;
    let wordDiffBudget = 300;
    while (i < ops.length) {
      if (ops[i].type === 'eq') {
        rows.push({ kind: 'eq', left: ops[i], right: ops[i] });
        i++;
        continue;
      }
      const dels = [];
      const adds = [];
      while (i < ops.length && ops[i].type === 'del') dels.push(ops[i++]);
      while (i < ops.length && ops[i].type === 'add') adds.push(ops[i++]);
      const pairCount = Math.max(dels.length, adds.length);
      for (let k = 0; k < pairCount; k++) {
        const l = dels[k] || null;
        const r = adds[k] || null;
        let words = null;
        if (l && r && wordDiffBudget > 0) {
          wordDiffBudget--;
          words = diffWords(l.text, r.text);
        }
        rows.push({ kind: 'change', left: l, right: r, words });
      }
    }
    return rows;
  }

  // ---------- Renderers ----------
  function renderGapRow(colSpan, block, onExpand) {
    const tr = document.createElement('tr');
    tr.className = 'diff-hunk-row';
    const td = document.createElement('td');
    td.colSpan = colSpan;
    const first = block.ops[0];
    const last = block.ops[block.ops.length - 1];
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'diff-expand-btn';
    btn.textContent = `⋯ Show ${block.count} unchanged ${block.count === 1 ? 'line' : 'lines'} (L${first.oldLine}–L${last.oldLine})`;
    btn.addEventListener('click', () => {
      expandedGaps.add(block.id);
      onExpand();
    });
    td.append(btn);
    tr.append(td);
    return tr;
  }

  function renderSplitTable(blocks, onExpand) {
    const table = document.createElement('table');
    table.className = `diff-table diff-table-split${wrapLines ? ' is-wrap' : ''}`;
    const colgroup = document.createElement('colgroup');
    for (const cls of ['col-num', 'col-code', 'col-num', 'col-code']) {
      const col = document.createElement('col');
      col.className = cls;
      colgroup.append(col);
    }
    table.append(colgroup);

    const tbody = document.createElement('tbody');
    for (const block of blocks) {
      if (block.kind === 'gap') {
        tbody.append(renderGapRow(4, block, onExpand));
        continue;
      }
      const paired = buildPairedRows(block.ops);
      for (const row of paired) {
        const tr = document.createElement('tr');
        // Left cells
        const lNum = document.createElement('td');
        const lCode = document.createElement('td');
        if (row.left) {
          const isDel = row.left.type === 'del';
          lNum.className = `diff-num${isDel ? ' is-del' : ''}`;
          lNum.textContent = String(row.left.oldLine);
          lCode.className = `diff-code${isDel ? ' is-del' : ''}`;
          const sign = document.createElement('span');
          sign.className = 'diff-sign';
          sign.textContent = isDel ? '−' : ' ';
          const txt = document.createElement('span');
          txt.className = 'diff-text';
          appendHighlightedText(txt, row.left.text, row.words?.oldSegs || null, 'diff-word-del');
          lCode.append(sign, txt);
        } else {
          lNum.className = 'diff-num is-empty';
          lCode.className = 'diff-code is-empty';
        }

        // Right cells
        const rNum = document.createElement('td');
        const rCode = document.createElement('td');
        if (row.right) {
          const isAdd = row.right.type === 'add';
          rNum.className = `diff-num diff-num-right${isAdd ? ' is-add' : ''}`;
          rNum.textContent = String(row.right.newLine);
          rCode.className = `diff-code${isAdd ? ' is-add' : ''}`;
          const sign = document.createElement('span');
          sign.className = 'diff-sign';
          sign.textContent = isAdd ? '+' : ' ';
          const txt = document.createElement('span');
          txt.className = 'diff-text';
          appendHighlightedText(txt, row.right.text, row.words?.newSegs || null, 'diff-word-add');
          rCode.append(sign, txt);
        } else {
          rNum.className = 'diff-num diff-num-right is-empty';
          rCode.className = 'diff-code is-empty';
        }

        tr.append(lNum, lCode, rNum, rCode);
        tbody.append(tr);
      }
    }
    table.append(tbody);
    return table;
  }

  function renderUnifiedTable(blocks, onExpand) {
    const table = document.createElement('table');
    table.className = `diff-table diff-table-unified${wrapLines ? ' is-wrap' : ''}`;
    const colgroup = document.createElement('colgroup');
    for (const cls of ['col-num', 'col-num', 'col-code-full']) {
      const col = document.createElement('col');
      col.className = cls;
      colgroup.append(col);
    }
    table.append(colgroup);

    const tbody = document.createElement('tbody');
    for (const block of blocks) {
      if (block.kind === 'gap') {
        tbody.append(renderGapRow(3, block, onExpand));
        continue;
      }
      const paired = buildPairedRows(block.ops);
      for (const row of paired) {
        if (row.kind === 'eq') {
          const tr = document.createElement('tr');
          const n1 = document.createElement('td');
          n1.className = 'diff-num';
          n1.textContent = String(row.left.oldLine);
          const n2 = document.createElement('td');
          n2.className = 'diff-num';
          n2.textContent = String(row.right.newLine);
          const code = document.createElement('td');
          code.className = 'diff-code';
          const sign = document.createElement('span');
          sign.className = 'diff-sign';
          sign.textContent = ' ';
          const txt = document.createElement('span');
          txt.className = 'diff-text';
          txt.textContent = row.left.text;
          code.append(sign, txt);
          tr.append(n1, n2, code);
          tbody.append(tr);
          continue;
        }
        if (row.left) {
          const tr = document.createElement('tr');
          const n1 = document.createElement('td');
          n1.className = 'diff-num is-del';
          n1.textContent = String(row.left.oldLine);
          const n2 = document.createElement('td');
          n2.className = 'diff-num is-del';
          const code = document.createElement('td');
          code.className = 'diff-code is-del';
          const sign = document.createElement('span');
          sign.className = 'diff-sign';
          sign.textContent = '−';
          const txt = document.createElement('span');
          txt.className = 'diff-text';
          appendHighlightedText(txt, row.left.text, row.words?.oldSegs || null, 'diff-word-del');
          code.append(sign, txt);
          tr.append(n1, n2, code);
          tbody.append(tr);
        }
        if (row.right) {
          const tr = document.createElement('tr');
          const n1 = document.createElement('td');
          n1.className = 'diff-num is-add';
          const n2 = document.createElement('td');
          n2.className = 'diff-num is-add';
          n2.textContent = String(row.right.newLine);
          const code = document.createElement('td');
          code.className = 'diff-code is-add';
          const sign = document.createElement('span');
          sign.className = 'diff-sign';
          sign.textContent = '+';
          const txt = document.createElement('span');
          txt.className = 'diff-text';
          appendHighlightedText(txt, row.right.text, row.words?.newSegs || null, 'diff-word-add');
          code.append(sign, txt);
          tr.append(n1, n2, code);
          tbody.append(tr);
        }
      }
    }
    table.append(tbody);
    return table;
  }

  // ---------- Revision Fetching & State ----------
  async function loadTextForRef(ref) {
    if (ref === 'current') return currentText;
    if (ref === 'paste') return pasteInput?.value || '';
    if (revCache.has(ref)) return revCache.get(ref);
    const res = await fetch(`${editApi}/revisions/${encodeURIComponent(ref)}`, {
      method: 'GET',
      mode: 'same-origin',
      headers: getAuthHeaders(),
    });
    const data = await res.json().catch(() => null);
    if (!res.ok) throw new Error(data?.error || `Failed to load ${ref} (HTTP ${res.status})`);
    revCache.set(ref, data.content);
    return data.content;
  }

  function describeRef(ref) {
    if (ref === 'current') {
      const lines = splitLines(currentText).length;
      return `Current · ${lines} lines · ${formatBytes(new TextEncoder().encode(currentText).length)}`;
    }
    if (ref === 'paste') {
      const txt = pasteInput?.value || '';
      return `Pasted text · ${splitLines(txt).length} lines · ${formatBytes(new TextEncoder().encode(txt).length)}`;
    }
    const r = revisions.find(x => x.id === ref);
    if (!r) return ref;
    return `${r.id} · Before "${r.summary || 'Edit'}" by ${r.author} · ${formatRelTime(r.ts)} · ${formatBytes(r.size)}`;
  }

  function syncUrlParams() {
    const fromVal = fromSelect?.value || '';
    const toVal = toSelect?.value || '';
    const params = new URLSearchParams();
    params.set('view', 'diff');
    if (fromVal && fromVal !== 'paste') params.set('from', fromVal);
    if (toVal && toVal !== 'paste') params.set('to', toVal);
    const next = `${location.pathname}?${params.toString()}`;
    try { history.replaceState(null, '', next); } catch {}
  }

  function updateToolbarState() {
    splitBtn?.setAttribute('aria-pressed', String(layout === 'split'));
    if (layout === 'split') {
      splitBtn?.setAttribute('aria-current', 'page');
      unifiedBtn?.removeAttribute('aria-current');
    } else {
      unifiedBtn?.setAttribute('aria-current', 'page');
      splitBtn?.removeAttribute('aria-current');
    }
    unifiedBtn?.setAttribute('aria-pressed', String(layout === 'unified'));
    contextBtn?.setAttribute('aria-pressed', String(showFullFile));
    wrapBtn?.setAttribute('aria-pressed', String(wrapLines));

    const fromVal = fromSelect?.value || '';
    const toVal = toSelect?.value || '';
    const canRestore = Boolean(fromVal && fromVal !== 'current' && fromVal !== 'paste' && toVal === 'current');
    if (restoreBtn) {
      restoreBtn.hidden = !canRestore;
      if (canRestore) restoreBtn.textContent = `Restore ${fromVal}`;
    }
    if (pasteBox) {
      pasteBox.hidden = fromVal !== 'paste' && toVal !== 'paste';
    }
  }

  let lastPair = null; // { leftText, rightText, ops }

  function renderComputedDiff() {
    if (!lastPair) return;
    const { ops } = lastPair;
    let added = 0;
    let removed = 0;
    for (const op of ops) {
      if (op.type === 'add') added++;
      else if (op.type === 'del') removed++;
    }

    if (statsEl) {
      statsEl.replaceChildren();
      const addBadge = document.createElement('span');
      addBadge.className = 'diff-stat-add';
      addBadge.textContent = `+${added}`;
      const delBadge = document.createElement('span');
      delBadge.className = 'diff-stat-del';
      delBadge.textContent = `−${removed}`;
      statsEl.append(addBadge, delBadge);
    }

    if (added === 0 && removed === 0) {
      stage.replaceChildren();
      const empty = document.createElement('div');
      empty.className = 'diff-empty-state';
      const title = document.createElement('p');
      title.className = 'diff-empty-title';
      title.textContent = 'No differences between the selected versions.';
      const sub = document.createElement('p');
      sub.className = 'diff-empty-sub';
      sub.textContent = 'Choose another revision pair above or paste text to compare against this file.';
      empty.append(title, sub);
      stage.append(empty);
      return;
    }

    const blocks = buildRowsWithContext(ops);
    const table = layout === 'split'
      ? renderSplitTable(blocks, renderComputedDiff)
      : renderUnifiedTable(blocks, renderComputedDiff);
    stage.replaceChildren(table);
  }

  let renderSeq = 0;
  async function refreshComparison(resetGaps = true) {
    const seq = ++renderSeq;
    updateToolbarState();
    syncUrlParams();

    const fromVal = fromSelect?.value || 'current';
    const toVal = toSelect?.value || 'current';

    if (metaStrip) {
      metaStrip.replaceChildren();
      const leftSpan = document.createElement('span');
      leftSpan.className = 'diff-meta-side';
      leftSpan.textContent = describeRef(fromVal);
      const arrow = document.createElement('span');
      arrow.className = 'diff-meta-arrow';
      arrow.textContent = '→';
      const rightSpan = document.createElement('span');
      rightSpan.className = 'diff-meta-side';
      rightSpan.textContent = describeRef(toVal);
      metaStrip.append(leftSpan, arrow, rightSpan);
      metaStrip.hidden = false;
    }

    stage.replaceChildren();
    const loading = document.createElement('p');
    loading.className = 'rail-empty';
    loading.textContent = 'Computing diff…';
    stage.append(loading);

    try {
      const [leftText, rightText] = await Promise.all([loadTextForRef(fromVal), loadTextForRef(toVal)]);
      if (seq !== renderSeq) return;
      if (resetGaps) expandedGaps = new Set();
      const ops = computeDiffOps(splitLines(leftText), splitLines(rightText));
      lastPair = { leftText, rightText, ops };
      renderComputedDiff();
    } catch (err) {
      if (seq !== renderSeq) return;
      stage.replaceChildren();
      const p = document.createElement('p');
      p.className = 'rail-empty';
      p.textContent = err.message;
      stage.append(p);
    }
  }

  function populateSelects(initialFrom, initialTo) {
    const options = [];
    for (const r of revisions) {
      const sum = (r.summary || 'Edit').slice(0, 48);
      options.push({ value: r.id, label: `${r.id} · ${sum} (${r.author}, ${formatRelTime(r.ts)})` });
    }
    options.push({ value: 'current', label: 'Current (latest)' });
    options.push({ value: 'paste', label: 'Pasted text…' });

    for (const sel of [fromSelect, toSelect]) {
      if (!sel) continue;
      sel.replaceChildren();
      for (const opt of options) {
        const el = document.createElement('option');
        el.value = opt.value;
        el.textContent = opt.label;
        sel.append(el);
      }
    }

    const validValues = new Set(options.map(o => o.value));
    if (fromSelect) {
      fromSelect.value = validValues.has(initialFrom)
        ? initialFrom
        : (revisions[0]?.id || 'current');
    }
    if (toSelect) {
      toSelect.value = validValues.has(initialTo)
        ? initialTo
        : 'current';
    }
  }

  function renderNoRevisionsEmpty() {
    if (statsEl) statsEl.replaceChildren();
    if (metaStrip) metaStrip.hidden = true;
    stage.replaceChildren();
    const empty = document.createElement('div');
    empty.className = 'diff-empty-state';
    const title = document.createElement('p');
    title.className = 'diff-empty-title';
    title.textContent = 'No saved revisions yet for this file.';
    const sub = document.createElement('p');
    sub.className = 'diff-empty-sub';
    sub.textContent = 'Snapshots are created automatically whenever this file is edited in the browser or updated with zshare update.';
    const actions = document.createElement('div');
    actions.className = 'diff-empty-actions';

    const backLink = document.createElement('a');
    backLink.className = 'btn-primary';
    backLink.href = location.pathname;
    backLink.textContent = 'Open document';

    const pasteBtn = document.createElement('button');
    pasteBtn.type = 'button';
    pasteBtn.className = 'tool-btn';
    pasteBtn.textContent = 'Compare with pasted text…';
    pasteBtn.addEventListener('click', () => {
      if (fromSelect) fromSelect.value = 'current';
      if (toSelect) toSelect.value = 'paste';
      refreshComparison(true);
      pasteInput?.focus();
    });

    actions.append(backLink, pasteBtn);
    empty.append(title, sub, actions);
    stage.append(empty);
  }

  // ---------- Inline Owner-Only Unlock ----------
  let pendingUnlockCb = null;
  function openUnlock(cb) {
    if (!unlockBar) return;
    pendingUnlockCb = cb || null;
    if (unlockInput) unlockInput.value = getEditToken();
    unlockBar.hidden = false;
    unlockInput?.focus();
  }
  function closeUnlock() {
    if (unlockBar) unlockBar.hidden = true;
    pendingUnlockCb = null;
  }
  unlockCloseBtn?.addEventListener('click', closeUnlock);
  unlockForm?.addEventListener('submit', async ev => {
    ev.preventDefault();
    const tok = (unlockInput?.value || '').trim();
    if (!tok) return;
    setEditToken(tok);
    try {
      const res = await fetch(`${editApi}/revisions?file=${encodeURIComponent(editFile)}`, {
        method: 'GET',
        mode: 'same-origin',
        headers: getAuthHeaders(),
      });
      const data = await res.json().catch(() => null);
      if (data?.can_edit) {
        canEdit = true;
        if (policyNote) policyNote.textContent = 'Owner-only · Unlocked';
        const cb = pendingUnlockCb;
        closeUnlock();
        showToast('Owner edit access unlocked');
        if (cb) cb();
      } else {
        showToast('Invalid edit token');
        unlockInput?.select();
      }
    } catch {
      showToast('Failed to verify token');
    }
  });

  // ---------- Event Wiring ----------
  fromSelect?.addEventListener('change', () => refreshComparison(true));
  toSelect?.addEventListener('change', () => refreshComparison(true));

  swapBtn?.addEventListener('click', () => {
    if (!fromSelect || !toSelect) return;
    const a = fromSelect.value;
    fromSelect.value = toSelect.value;
    toSelect.value = a;
    refreshComparison(true);
  });

  splitBtn?.addEventListener('click', () => {
    layout = 'split';
    try { localStorage.setItem('zshare-diff-layout', layout); } catch {}
    updateToolbarState();
    renderComputedDiff();
  });

  unifiedBtn?.addEventListener('click', () => {
    layout = 'unified';
    try { localStorage.setItem('zshare-diff-layout', layout); } catch {}
    updateToolbarState();
    renderComputedDiff();
  });

  contextBtn?.addEventListener('click', () => {
    showFullFile = !showFullFile;
    updateToolbarState();
    renderComputedDiff();
  });

  wrapBtn?.addEventListener('click', () => {
    wrapLines = !wrapLines;
    updateToolbarState();
    renderComputedDiff();
  });

  let pasteTimer = null;
  pasteInput?.addEventListener('input', () => {
    clearTimeout(pasteTimer);
    pasteTimer = setTimeout(() => refreshComparison(false), 120);
  });
  pasteClearBtn?.addEventListener('click', () => {
    if (pasteInput) pasteInput.value = '';
    refreshComparison(true);
  });

  async function runRestore() {
    const revId = fromSelect?.value || '';
    if (!revId || revId === 'current' || revId === 'paste') return;
    if (editPolicy === 'owner' && !canEdit) {
      openUnlock(() => runRestore());
      return;
    }
    if (!restoreBtn) return;
    restoreBtn.disabled = true;
    restoreBtn.textContent = 'Restoring…';
    try {
      const r = await fetch(`${editApi}/revisions/${encodeURIComponent(revId)}/restore`, {
        method: 'POST',
        mode: 'same-origin',
        headers: getAuthHeaders({ 'Content-Type': 'application/json' }),
        body: JSON.stringify({
          base_rev: fileRev,
          author: getStoredAuthor() || 'Anonymous',
        }),
      });
      const out = await r.json().catch(() => null);
      if (r.status === 403) {
        restoreBtn.disabled = false;
        restoreBtn.textContent = `Restore ${revId}`;
        openUnlock(() => runRestore());
        return;
      }
      if (!r.ok) throw new Error(out?.error || `Restore failed (HTTP ${r.status})`);
      showToast(`Restored ${revId}`);
      location.href = location.pathname;
    } catch (err) {
      showToast(err.message);
      restoreBtn.disabled = false;
      restoreBtn.textContent = `Restore ${revId}`;
    }
  }
  restoreBtn?.addEventListener('click', () => runRestore());

  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && unlockBar && !unlockBar.hidden) {
      closeUnlock();
    } else if (event.key === 'w' && !event.metaKey && !event.ctrlKey && !event.altKey) {
      const target = event.target;
      const tag = target?.tagName;
      if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || target?.isContentEditable) return;
      event.preventDefault();
      wrapLines = !wrapLines;
      updateToolbarState();
      renderComputedDiff();
    }
  });

  // ---------- Bootstrap ----------
  async function init() {
    try {
      const res = await fetch(`${editApi}/revisions?file=${encodeURIComponent(editFile)}`, {
        method: 'GET',
        mode: 'same-origin',
        headers: getAuthHeaders(),
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data?.error || `HTTP ${res.status}`);
      revisions = Array.isArray(data.revisions) ? data.revisions : [];
      canEdit = Boolean(data.can_edit);

      if (policyNote) {
        policyNote.textContent = data.policy === 'owner'
          ? (canEdit ? 'Owner-only · Unlocked' : 'Owner-only · Read-only')
          : `${revisions.length} ${revisions.length === 1 ? 'snapshot' : 'snapshots'}`;
      }

      const params = new URLSearchParams(location.search);
      const urlFrom = params.get('from') || '';
      const urlTo = params.get('to') || '';
      populateSelects(urlFrom, urlTo);
      updateToolbarState();

      if (revisions.length === 0 && urlFrom !== 'paste' && urlTo !== 'paste') {
        renderNoRevisionsEmpty();
      } else {
        await refreshComparison(true);
      }
    } catch (err) {
      stage.replaceChildren();
      const p = document.createElement('p');
      p.className = 'rail-empty';
      p.textContent = err.message;
      stage.append(p);
    }
  }

  init();
})();
