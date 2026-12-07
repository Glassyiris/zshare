(() => {
  'use strict';

  const body = document.body;
  const editApi = body.dataset.editApi || '';
  const editFile = body.dataset.commentFile || '';
  const editPolicy = body.dataset.editPolicy || 'open';
  const fileRev = body.dataset.fileRev || '';
  const ui = window.__zshareUI || {};
  const view = window.__zshareView || {};

  if (!editApi || !editFile || !fileRev) return;

  const editToggleBtn = document.getElementById('edit-toggle');
  const historyToggleBtn = document.getElementById('history-toggle');
  const editBar = document.getElementById('edit-bar');
  const editBarTitle = document.getElementById('edit-bar-title');
  const editDirtyDot = document.getElementById('edit-dirty-dot');
  const editPolicyPill = document.getElementById('edit-policy-pill');
  const editModeSlot = document.getElementById('edit-mode-slot');
  const editMetrics = document.getElementById('edit-metrics');
  const editSummary = document.getElementById('edit-summary');
  const editCancelBtn = document.getElementById('edit-cancel');
  const editSaveBtn = document.getElementById('edit-save');
  const editContextBanner = document.getElementById('edit-context-banner');
  const unlockBar = document.getElementById('unlock-bar');
  const unlockForm = document.getElementById('unlock-form');
  const unlockInput = document.getElementById('unlock-token-input');
  const unlockCloseBtn = document.getElementById('unlock-close');
  const historyDrawer = document.getElementById('history-drawer');
  const historyBody = document.getElementById('history-body');
  const historyCloseBtn = document.getElementById('history-close');
  const stage = document.querySelector('main.stage');

  function showToast(msg) {
    ui.showToast?.(msg);
  }
  function copyText(text, msg) {
    return ui.copyText?.(text, msg);
  }

  // Restore scroll position cleanly after save / apply / restore reload.
  try {
    const scrollKey = `zshare-scroll:${location.pathname}${location.search}`;
    const savedScroll = sessionStorage.getItem(scrollKey);
    if (savedScroll !== null) {
      sessionStorage.removeItem(scrollKey);
      const y = Number(savedScroll);
      if (Number.isFinite(y) && y > 0) requestAnimationFrame(() => window.scrollTo(0, y));
    }
  } catch {}

  function reloadPreservingScroll() {
    try {
      sessionStorage.setItem(`zshare-scroll:${location.pathname}${location.search}`, String(Math.round(window.scrollY)));
    } catch {}
    location.reload();
  }

  // ---------- Auth & Identity Helpers ----------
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

  function editTokenKey() {
    return `zshare-edit-token:${editApi}`;
  }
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

  function encodeRelativePath(rel) {
    return rel.split('/').map(seg => encodeURIComponent(seg)).join('/');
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

  function getRawText() {
    const mdIn = document.getElementById('markdown-input');
    if (mdIn) return mdIn.value;
    const csvIn = document.getElementById('csv-input');
    if (csvIn) return csvIn.value;
    if (view.rawSourceText !== null && view.rawSourceText !== undefined) return view.rawSourceText;
    return null;
  }

  function detectEditorKind() {
    if (body.classList.contains('md-view')) return 'md';
    if (body.classList.contains('csv-view')) return 'csv';
    if (body.classList.contains('code-view') && body.dataset.kind === 'html') return 'html';
    return 'code';
  }

  // ---------- Line Diff Renderer ----------
  function buildDiffNode(oldText, newText) {
    const oldLines = oldText.replace(/\r\n/g, '\n').split('\n');
    const newLines = newText.replace(/\r\n/g, '\n').split('\n');
    let prefix = 0;
    while (prefix < oldLines.length && prefix < newLines.length && oldLines[prefix] === newLines[prefix]) prefix++;
    let suffix = 0;
    while (
      suffix < oldLines.length - prefix &&
      suffix < newLines.length - prefix &&
      oldLines[oldLines.length - 1 - suffix] === newLines[newLines.length - 1 - suffix]
    ) suffix++;

    const pre = document.createElement('pre');
    pre.className = 'diff-block inpage-diff';
    const delLines = oldLines.slice(prefix, oldLines.length - suffix);
    const addLines = newLines.slice(prefix, newLines.length - suffix);

    if (delLines.length === 0 && addLines.length === 0) {
      const div = document.createElement('div');
      div.className = 'diff-line diff-ctx';
      div.textContent = 'No changes yet.';
      pre.append(div);
      return pre;
    }

    function addLine(cls, mark, line) {
      const div = document.createElement('div');
      div.className = `diff-line ${cls}`;
      div.textContent = `${mark}${line}`;
      pre.append(div);
    }

    const ctxStart = Math.max(0, prefix - 3);
    const ctxEnd = Math.min(oldLines.length, oldLines.length - suffix + 3);
    for (let i = ctxStart; i < prefix; i++) addLine('diff-ctx', '  ', oldLines[i]);
    const cap = 120;
    for (let i = 0; i < Math.min(delLines.length, cap); i++) addLine('diff-del', '- ', delLines[i]);
    if (delLines.length > cap) addLine('diff-ctx', '  ', `… ${delLines.length - cap} more removed lines`);
    for (let i = 0; i < Math.min(addLines.length, cap); i++) addLine('diff-add', '+ ', addLines[i]);
    if (addLines.length > cap) addLine('diff-ctx', '  ', `… ${addLines.length - cap} more added lines`);
    for (let i = oldLines.length - suffix; i < ctxEnd; i++) addLine('diff-ctx', '  ', oldLines[i]);
    return pre;
  }

  // ---------- Inline Unlock Bar (No Modal) ----------
  let pendingUnlockCallback = null;

  function openUnlock(onUnlocked) {
    if (!unlockBar) return;
    pendingUnlockCallback = onUnlocked || null;
    if (unlockInput) unlockInput.value = getEditToken();
    unlockBar.hidden = false;
    unlockInput?.focus();
  }

  function closeUnlock() {
    if (unlockBar) unlockBar.hidden = true;
    pendingUnlockCallback = null;
  }

  unlockCloseBtn?.addEventListener('click', closeUnlock);
  unlockForm?.addEventListener('submit', async event => {
    event.preventDefault();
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
        const cb = pendingUnlockCallback;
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

  async function checkCanEdit() {
    if (editPolicy !== 'owner') return true;
    try {
      const res = await fetch(`${editApi}/revisions?file=${encodeURIComponent(editFile)}`, {
        method: 'GET',
        mode: 'same-origin',
        headers: getAuthHeaders(),
      });
      const data = await res.json().catch(() => null);
      return Boolean(data?.can_edit);
    } catch {
      return false;
    }
  }

  // ---------- Editor Session State ----------
  let activeSession = null; // { kind, initialText, getDraftText(), setMode(m), destroy(), focusSearch?(hint) }

  function isDirty() {
    return Boolean(activeSession && activeSession.getDraftText() !== activeSession.initialText);
  }

  function updateBarMetrics() {
    if (!activeSession) return;
    const text = activeSession.getDraftText();
    const dirty = text !== activeSession.initialText;
    if (editDirtyDot) editDirtyDot.hidden = !dirty;
    if (editMetrics) {
      const lines = text.length === 0 ? 0 : text.split('\n').length;
      const bytes = new TextEncoder().encode(text).length;
      editMetrics.textContent = `${lines} lines · ${formatBytes(bytes)}`;
    }
  }

  function buildModeTabs(modes, initialMode, onSelect) {
    if (!editModeSlot) return;
    editModeSlot.replaceChildren();
    const buttons = modes.map(m => {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'seg-btn';
      btn.setAttribute('role', 'tab');
      btn.textContent = m.label;
      btn.dataset.mode = m.id;
      const setActive = id => {
        for (const b of buttons) {
          const active = b.dataset.mode === id;
          b.setAttribute('aria-selected', String(active));
          if (active) b.setAttribute('aria-current', 'page');
          else b.removeAttribute('aria-current');
        }
      };
      btn.addEventListener('click', () => {
        setActive(m.id);
        onSelect(m.id);
      });
      editModeSlot.append(btn);
      return btn;
    });
    for (const b of buttons) {
      const active = b.dataset.mode === initialMode;
      b.setAttribute('aria-selected', String(active));
      if (active) b.setAttribute('aria-current', 'page');
    }
  }

  function attachTextareaHelpers(ta, onChange) {
    ta.addEventListener('input', onChange);
    ta.addEventListener('keydown', event => {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 's') {
        event.preventDefault();
        saveActiveEdit();
        return;
      }
      if (event.key === 'Tab' && !event.ctrlKey && !event.metaKey && !event.altKey) {
        event.preventDefault();
        const s = ta.selectionStart;
        const e = ta.selectionEnd;
        const val = ta.value;
        if (event.shiftKey) {
          const lineStart = val.lastIndexOf('\n', s - 1) + 1;
          if (val.slice(lineStart, lineStart + 2) === '  ') {
            ta.value = val.slice(0, lineStart) + val.slice(lineStart + 2);
            ta.selectionStart = Math.max(lineStart, s - 2);
            ta.selectionEnd = Math.max(lineStart, e - 2);
            onChange();
          }
        } else {
          ta.value = val.slice(0, s) + '  ' + val.slice(e);
          ta.selectionStart = ta.selectionEnd = s + 2;
          onChange();
        }
      } else if (event.key === 'Enter' && !event.ctrlKey && !event.metaKey && !event.altKey && !event.isComposing) {
        const s = ta.selectionStart;
        const e = ta.selectionEnd;
        if (s === e) {
          const val = ta.value;
          const lineStart = val.lastIndexOf('\n', s - 1) + 1;
          const indent = val.slice(lineStart, s).match(/^[ \t]+/)?.[0] || '';
          if (indent) {
            event.preventDefault();
            ta.value = val.slice(0, s) + '\n' + indent + val.slice(e);
            ta.selectionStart = ta.selectionEnd = s + 1 + indent.length;
            onChange();
          }
        }
      }
    });
  }

  // ---------- 1. Markdown Split Live Preview Editor ----------
  function mountMarkdownEditor(initialText) {
    const mdLayout = document.querySelector('.md-layout');
    const origArticle = document.getElementById('markdown');
    const rawUrl = origArticle?.dataset.rawUrl || location.href;
    const sharePrefix = origArticle?.dataset.sharePrefix || '/';
    if (mdLayout) mdLayout.hidden = true;

    const wb = document.createElement('section');
    wb.className = 'inpage-wb md-edit-wb';
    wb.dataset.mode = 'split';

    // Write pane
    const writePane = document.createElement('div');
    writePane.className = 'md-write-pane';

    const fmtBar = document.createElement('div');
    fmtBar.className = 'md-fmt-bar';
    const ta = document.createElement('textarea');
    ta.className = 'md-edit-area';
    ta.spellcheck = false;
    ta.value = initialText;

    function wrapSelection(before, after, placeholder) {
      const s = ta.selectionStart;
      const e = ta.selectionEnd;
      const selected = ta.value.slice(s, e) || placeholder;
      ta.value = ta.value.slice(0, s) + before + selected + after + ta.value.slice(e);
      ta.focus();
      ta.setSelectionRange(s + before.length, s + before.length + selected.length);
      onDraftChange();
    }

    const fmtTools = [
      { label: 'H2', title: 'Heading', fn: () => wrapSelection('\n## ', '\n', 'Heading') },
      { label: 'B', title: 'Bold', cls: 'fmt-strong', fn: () => wrapSelection('**', '**', 'bold') },
      { label: 'I', title: 'Italic', cls: 'fmt-italic', fn: () => wrapSelection('*', '*', 'italic') },
      { label: '</>', title: 'Inline code', fn: () => wrapSelection('`', '`', 'code') },
      { label: 'Code', title: 'Code block', fn: () => wrapSelection('\n```\n', '\n```\n', 'code') },
      { label: 'Quote', title: 'Blockquote', fn: () => wrapSelection('\n> ', '\n', 'quote') },
      { label: 'List', title: 'Bullet list', fn: () => wrapSelection('\n- ', '\n', 'item') },
      { label: 'Link', title: 'Link', fn: () => wrapSelection('[', '](https://)', 'label') },
      { label: 'Table', title: 'Insert table', fn: () => wrapSelection('\n| Col A | Col B |\n| --- | --- |\n| ', ' | value |\n', 'value') },
    ];
    for (const tool of fmtTools) {
      const b = document.createElement('button');
      b.type = 'button';
      b.className = `fmt-btn${tool.cls ? ` ${tool.cls}` : ''}`;
      b.title = tool.title;
      b.textContent = tool.label;
      b.addEventListener('click', tool.fn);
      fmtBar.append(b);
    }
    writePane.append(fmtBar, ta);

    // Live Preview pane
    const previewPane = document.createElement('div');
    previewPane.className = 'md-preview-pane';
    const previewHead = document.createElement('div');
    previewHead.className = 'md-preview-head';
    previewHead.textContent = 'Live preview';
    const previewArticle = document.createElement('article');
    previewArticle.className = 'md-live-article';
    previewPane.append(previewHead, previewArticle);

    // Diff pane
    const diffPane = document.createElement('div');
    diffPane.className = 'inpage-diff-pane';
    diffPane.hidden = true;

    wb.append(writePane, previewPane, diffPane);
    stage.append(wb);

    let previewTimer = null;
    function refreshPreview() {
      view.renderMarkdownInto?.(previewArticle, ta.value, { rawUrl, sharePrefix });
    }
    function onDraftChange() {
      updateBarMetrics();
      if (wb.dataset.mode === 'split') {
        clearTimeout(previewTimer);
        previewTimer = setTimeout(refreshPreview, 140);
      } else if (wb.dataset.mode === 'diff') {
        diffPane.replaceChildren(buildDiffNode(initialText, ta.value));
      }
    }

    attachTextareaHelpers(ta, onDraftChange);
    refreshPreview();

    function setMode(mode) {
      wb.dataset.mode = mode;
      writePane.hidden = mode === 'diff';
      previewPane.hidden = mode !== 'split';
      diffPane.hidden = mode !== 'diff';
      if (mode === 'split') refreshPreview();
      if (mode === 'diff') diffPane.replaceChildren(buildDiffNode(initialText, ta.value));
      if (mode !== 'diff') ta.focus();
    }

    buildModeTabs([
      { id: 'split', label: 'Split' },
      { id: 'write', label: 'Write' },
      { id: 'diff', label: 'Diff' },
    ], 'split', setMode);

    ta.focus();
    return {
      kind: 'md',
      initialText,
      getDraftText: () => ta.value,
      setMode,
      focusSearch(hint) {
        if (!hint) return;
        const idx = ta.value.indexOf(hint);
        if (idx !== -1) ta.setSelectionRange(idx, idx + hint.length);
      },
      destroy() {
        clearTimeout(previewTimer);
        wb.remove();
        if (mdLayout) mdLayout.hidden = false;
      },
    };
  }

  // ---------- 2. CSV / TSV In-Page Spreadsheet Editor ----------
  function mountCsvEditor(initialText) {
    const csvShell = document.querySelector('.csv-shell');
    const csvStage = document.getElementById('csv-stage');
    const csvFoot = document.getElementById('csv-foot');
    const csvBarActions = document.querySelector('.csv-bar-actions');
    const csvFilter = document.getElementById('csv-filter');
    const csvStats = document.getElementById('csv-stats');
    const csvWrapBtn = document.getElementById('csv-wrap');
    const csvCopyBtn = document.getElementById('csv-copy');

    const delim = view.detectDelimiter
      ? view.detectDelimiter(initialText, csvStage?.dataset.delim)
      : (csvStage?.dataset.delim === 'tab' ? '\t' : ',');

    function parseToGrid(text) {
      const parsed = view.parseDelimited ? view.parseDelimited(text, delim) : [];
      if (parsed.length === 0) return [['Column 1', 'Column 2'], ['', '']];
      const cols = Math.max(1, parsed.reduce((m, r) => Math.max(m, r.length), 0));
      return parsed.map(r => Array.from({ length: cols }, (_, i) => r[i] ?? ''));
    }

    let grid = parseToGrid(initialText);
    const origGrid = grid.map(r => [...r]);
    let mode = 'table';

    if (csvStage) csvStage.hidden = true;
    if (csvFoot) csvFoot.hidden = true;
    if (csvCopyBtn) csvCopyBtn.hidden = true;

    const addRowBtn = document.createElement('button');
    addRowBtn.type = 'button';
    addRowBtn.className = 'tool-btn';
    addRowBtn.textContent = '+ Row';

    const addColBtn = document.createElement('button');
    addColBtn.type = 'button';
    addColBtn.className = 'tool-btn';
    addColBtn.textContent = '+ Col';

    if (csvBarActions) {
      csvBarActions.insertBefore(addColBtn, csvWrapBtn || null);
      csvBarActions.insertBefore(addRowBtn, addColBtn);
    }

    const editHost = document.createElement('div');
    editHost.className = 'csv-stage csv-edit-stage';
    if (csvStage?.classList.contains('is-wrap')) editHost.classList.add('is-wrap');

    const rawTa = document.createElement('textarea');
    rawTa.className = 'csv-raw-area';
    rawTa.spellcheck = false;
    rawTa.hidden = true;

    const diffPane = document.createElement('div');
    diffPane.className = 'inpage-diff-pane';
    diffPane.hidden = true;

    csvShell?.append(editHost, rawTa, diffPane);

    function currentSerialized() {
      if (mode === 'raw') return rawTa.value;
      return view.serializeDelimited ? view.serializeDelimited(grid, delim) : '';
    }

    function updateCsvStats() {
      if (!csvStats) return;
      const rows = Math.max(0, grid.length - 1);
      const cols = grid[0]?.length || 0;
      csvStats.textContent = `${rows} ${rows === 1 ? 'row' : 'rows'} · ${cols} ${cols === 1 ? 'col' : 'cols'} · Editing`;
    }

    function onGridChange() {
      updateCsvStats();
      updateBarMetrics();
    }

    function activateCell(td, rowIdx, colIdx, isHeader) {
      if (td.classList.contains('is-active-cell')) return;
      const prevVal = grid[rowIdx][colIdx] ?? '';
      td.classList.add('is-active-cell');
      const inp = document.createElement('input');
      inp.type = 'text';
      inp.className = 'csv-cell-input';
      inp.value = prevVal;
      td.replaceChildren(inp);
      inp.focus();
      inp.select();

      let closed = false;
      function commit(move) {
        if (closed) return;
        closed = true;
        const nextVal = inp.value;
        grid[rowIdx][colIdx] = nextVal;
        td.classList.remove('is-active-cell');
        const origVal = origGrid[rowIdx]?.[colIdx];
        td.classList.toggle('is-edited', origVal === undefined || origVal !== nextVal);
        td.textContent = nextVal;
        if (nextVal.length > 48) td.title = nextVal;
        onGridChange();

        if (move) {
          const nextRow = Math.max(0, Math.min(grid.length - 1, rowIdx + move.dr));
          const nextCol = Math.max(0, Math.min((grid[0]?.length || 1) - 1, colIdx + move.dc));
          const target = editHost.querySelector(`[data-r="${nextRow}"][data-c="${nextCol}"]`);
          if (target) activateCell(target, nextRow, nextCol, nextRow === 0);
        }
      }

      function cancel() {
        if (closed) return;
        closed = true;
        td.classList.remove('is-active-cell');
        td.textContent = prevVal;
      }

      inp.addEventListener('blur', () => commit(null));
      inp.addEventListener('keydown', event => {
        if (event.isComposing) return;
        if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 's') {
          event.preventDefault();
          commit(null);
          saveActiveEdit();
        } else if (event.key === 'Escape') {
          event.preventDefault();
          event.stopPropagation();
          cancel();
        } else if (event.key === 'Enter') {
          event.preventDefault();
          commit({ dr: isHeader ? 1 : 1, dc: 0 });
        } else if (event.key === 'Tab') {
          event.preventDefault();
          commit({ dr: 0, dc: event.shiftKey ? -1 : 1 });
        }
      });
    }

    function renderGrid() {
      const q = (csvFilter?.value || '').trim().toLowerCase();
      const cols = grid[0]?.length || 0;
      const table = document.createElement('table');
      table.className = 'csv-table csv-edit-table';

      const thead = document.createElement('thead');
      const htr = document.createElement('tr');
      const numTh = document.createElement('th');
      numTh.className = 'csv-row-num';
      numTh.textContent = '#';
      htr.append(numTh);

      for (let c = 0; c < cols; c++) {
        const th = document.createElement('th');
        th.className = 'csv-edit-th';
        th.dataset.r = '0';
        th.dataset.c = String(c);
        th.title = 'Click to rename column';
        const val = grid[0][c] ?? '';
        if (origGrid[0]?.[c] !== val) th.classList.add('is-edited');
        th.textContent = val || `Column ${c + 1}`;
        th.addEventListener('click', () => activateCell(th, 0, c, true));
        htr.append(th);
      }
      thead.append(htr);

      const tbody = document.createElement('tbody');
      const maxRender = 500;
      let rendered = 0;
      for (let r = 1; r < grid.length; r++) {
        if (q && !grid[r].some(cell => cell.toLowerCase().includes(q))) continue;
        if (rendered >= maxRender) break;
        rendered++;

        const tr = document.createElement('tr');
        const numTd = document.createElement('td');
        numTd.className = 'csv-row-num csv-row-num-edit';
        const numSpan = document.createElement('span');
        numSpan.className = 'row-idx';
        numSpan.textContent = String(r);
        const delBtn = document.createElement('button');
        delBtn.type = 'button';
        delBtn.className = 'row-del-btn';
        delBtn.title = `Delete row ${r}`;
        delBtn.textContent = '×';
        delBtn.addEventListener('click', event => {
          event.stopPropagation();
          grid.splice(r, 1);
          renderGrid();
          onGridChange();
        });
        numTd.append(numSpan, delBtn);
        tr.append(numTd);

        for (let c = 0; c < cols; c++) {
          const td = document.createElement('td');
          td.className = 'csv-edit-cell';
          td.dataset.r = String(r);
          td.dataset.c = String(c);
          const val = grid[r][c] ?? '';
          if (origGrid[r]?.[c] === undefined || origGrid[r][c] !== val) td.classList.add('is-edited');
          td.textContent = val;
          if (val.length > 48) td.title = val;
          td.addEventListener('click', () => activateCell(td, r, c, false));
          tr.append(td);
        }
        tbody.append(tr);
      }

      if (grid.length > maxRender + 1 && !q) {
        const tr = document.createElement('tr');
        const td = document.createElement('td');
        td.colSpan = cols + 1;
        td.className = 'csv-empty-cell';
        td.textContent = `Showing first ${maxRender} rows in grid editor. Filter rows or switch to Raw mode for bulk edits.`;
        tr.append(td);
        tbody.append(tr);
      }

      table.append(thead, tbody);
      editHost.replaceChildren(table);
      updateCsvStats();
    }

    addRowBtn.addEventListener('click', () => {
      if (mode !== 'table') setMode('table');
      const cols = grid[0]?.length || 1;
      grid.push(Array.from({ length: cols }, () => ''));
      renderGrid();
      onGridChange();
      const target = editHost.querySelector(`[data-r="${grid.length - 1}"][data-c="0"]`);
      if (target) {
        target.scrollIntoView({ block: 'nearest' });
        activateCell(target, grid.length - 1, 0, false);
      }
    });

    addColBtn.addEventListener('click', () => {
      if (mode !== 'table') setMode('table');
      const nextIdx = (grid[0]?.length || 0) + 1;
      grid[0].push(`Column ${nextIdx}`);
      for (let r = 1; r < grid.length; r++) grid[r].push('');
      renderGrid();
      onGridChange();
      const target = editHost.querySelector(`[data-r="0"][data-c="${nextIdx - 1}"]`);
      if (target) activateCell(target, 0, nextIdx - 1, true);
    });

    const onFilterInput = () => {
      if (mode === 'table') renderGrid();
    };
    csvFilter?.addEventListener('input', onFilterInput);

    const onWrapClick = () => {
      requestAnimationFrame(() => {
        editHost.classList.toggle('is-wrap', Boolean(csvStage?.classList.contains('is-wrap')));
      });
    };
    csvWrapBtn?.addEventListener('click', onWrapClick);

    attachTextareaHelpers(rawTa, updateBarMetrics);

    function setMode(next) {
      if (mode === 'raw' && next !== 'raw') {
        grid = parseToGrid(rawTa.value);
      }
      if (mode !== 'raw' && next === 'raw') {
        rawTa.value = view.serializeDelimited ? view.serializeDelimited(grid, delim) : '';
      }
      mode = next;
      editHost.hidden = mode !== 'table';
      rawTa.hidden = mode !== 'raw';
      diffPane.hidden = mode !== 'diff';
      addRowBtn.hidden = mode !== 'table';
      addColBtn.hidden = mode !== 'table';
      if (mode === 'table') renderGrid();
      if (mode === 'raw') rawTa.focus();
      if (mode === 'diff') diffPane.replaceChildren(buildDiffNode(initialText, currentSerialized()));
      updateBarMetrics();
    }

    buildModeTabs([
      { id: 'table', label: 'Table' },
      { id: 'raw', label: 'Raw' },
      { id: 'diff', label: 'Diff' },
    ], 'table', setMode);

    renderGrid();
    return {
      kind: 'csv',
      initialText,
      getDraftText: currentSerialized,
      setMode,
      destroy() {
        csvFilter?.removeEventListener('input', onFilterInput);
        csvWrapBtn?.removeEventListener('click', onWrapClick);
        addRowBtn.remove();
        addColBtn.remove();
        editHost.remove();
        rawTa.remove();
        diffPane.remove();
        if (csvStage) csvStage.hidden = false;
        if (csvCopyBtn) csvCopyBtn.hidden = false;
      },
    };
  }

  // ---------- 3 & 4. Code / Source & HTML Source In-Page Editor ----------
  function mountCodeEditor(initialText, isHtmlSource) {
    const codeShell = document.querySelector('.code-shell');
    const sourcePre = codeShell?.querySelector('pre.source');
    const wrapBtn = document.getElementById('wrap-source');
    const copyCodeBtn = document.getElementById('copy-source');

    if (sourcePre) sourcePre.hidden = true;
    if (copyCodeBtn) copyCodeBtn.hidden = true;

    const wb = document.createElement('div');
    wb.className = `code-edit-wb${isHtmlSource ? ' is-html-split' : ''}`;
    wb.dataset.mode = isHtmlSource ? 'split' : 'edit';

    const editWrap = document.createElement('div');
    editWrap.className = 'code-edit-wrap';
    if (sourcePre?.classList.contains('wrap')) editWrap.classList.add('is-wrap');

    const gutter = document.createElement('div');
    gutter.className = 'code-edit-gutter';
    gutter.setAttribute('aria-hidden', 'true');

    const ta = document.createElement('textarea');
    ta.className = 'code-edit-area';
    ta.spellcheck = false;
    ta.autocomplete = 'off';
    ta.autocapitalize = 'off';
    ta.value = initialText;

    editWrap.append(gutter, ta);

    let htmlPreviewPane = null;
    let htmlFrame = null;
    let htmlFrameReady = false;
    const onFrameMessage = ev => {
      if (htmlFrame && ev.source === htmlFrame.contentWindow && ev.data?.type === 'zshare-html-preview-ready') {
        htmlFrameReady = true;
        refreshHtmlPreview();
      }
    };
    if (isHtmlSource) {
      htmlPreviewPane = document.createElement('div');
      htmlPreviewPane.className = 'html-preview-pane';
      const pHead = document.createElement('div');
      pHead.className = 'md-preview-head';
      pHead.textContent = 'Sandboxed live preview';
      htmlFrame = document.createElement('iframe');
      htmlFrame.className = 'html-live-frame';
      htmlFrame.setAttribute('sandbox', 'allow-scripts');
      htmlFrame.setAttribute('referrerpolicy', 'no-referrer');
      htmlFrame.src = '/_zshare/preview-frame.html';
      htmlFrame.title = 'Live HTML preview';
      htmlFrame.addEventListener('load', () => {
        htmlFrameReady = true;
        refreshHtmlPreview();
      });
      window.addEventListener('message', onFrameMessage);
      htmlPreviewPane.append(pHead, htmlFrame);
    }

    const diffPane = document.createElement('div');
    diffPane.className = 'inpage-diff-pane';
    diffPane.hidden = true;

    wb.append(editWrap);
    if (htmlPreviewPane) wb.append(htmlPreviewPane);
    wb.append(diffPane);
    codeShell?.append(wb);

    let lastLineCount = -1;
    function syncGutter() {
      const count = ta.value.length === 0 ? 1 : ta.value.split('\n').length;
      if (count === lastLineCount) return;
      lastLineCount = count;
      const lines = [];
      for (let i = 1; i <= count; i++) lines.push(String(i));
      gutter.textContent = lines.join('\n');
    }

    ta.addEventListener('scroll', () => {
      gutter.scrollTop = ta.scrollTop;
    });

    let htmlTimer = null;
    function refreshHtmlPreview() {
      if (htmlFrame && htmlFrameReady && htmlFrame.contentWindow) {
        htmlFrame.contentWindow.postMessage({ type: 'zshare-html-preview', html: ta.value }, '*');
      }
    }

    function onDraftChange() {
      syncGutter();
      updateBarMetrics();
      if (isHtmlSource && wb.dataset.mode === 'split') {
        clearTimeout(htmlTimer);
        htmlTimer = setTimeout(refreshHtmlPreview, 220);
      } else if (wb.dataset.mode === 'diff') {
        diffPane.replaceChildren(buildDiffNode(initialText, ta.value));
      }
    }

    attachTextareaHelpers(ta, onDraftChange);
    syncGutter();
    if (isHtmlSource) refreshHtmlPreview();

    const onWrapClick = () => {
      requestAnimationFrame(() => {
        editWrap.classList.toggle('is-wrap', Boolean(sourcePre?.classList.contains('wrap')));
      });
    };
    wrapBtn?.addEventListener('click', onWrapClick);

    function setMode(mode) {
      wb.dataset.mode = mode;
      editWrap.hidden = mode === 'diff';
      if (htmlPreviewPane) htmlPreviewPane.hidden = mode !== 'split';
      diffPane.hidden = mode !== 'diff';
      if (mode === 'split') refreshHtmlPreview();
      if (mode === 'diff') diffPane.replaceChildren(buildDiffNode(initialText, ta.value));
      if (mode !== 'diff') ta.focus();
    }

    const tabs = isHtmlSource
      ? [{ id: 'split', label: 'Split' }, { id: 'code', label: 'Code' }, { id: 'diff', label: 'Diff' }]
      : [{ id: 'edit', label: 'Edit' }, { id: 'diff', label: 'Diff' }];
    buildModeTabs(tabs, isHtmlSource ? 'split' : 'edit', setMode);

    ta.focus();
    return {
      kind: isHtmlSource ? 'html' : 'code',
      initialText,
      getDraftText: () => ta.value,
      setMode,
      focusSearch(hint) {
        if (!hint) return;
        const idx = ta.value.indexOf(hint);
        if (idx !== -1) ta.setSelectionRange(idx, idx + hint.length);
      },
      destroy() {
        clearTimeout(htmlTimer);
        window.removeEventListener('message', onFrameMessage);
        wrapBtn?.removeEventListener('click', onWrapClick);
        wb.remove();
        if (sourcePre) sourcePre.hidden = false;
        if (copyCodeBtn) copyCodeBtn.hidden = false;
      },
    };
  }

  // ---------- Open / Close / Save Lifecycle ----------
  async function openInPageEditor(context = null) {
    if (activeSession) {
      if (context) showContextBanner(context);
      return;
    }
    const raw = getRawText();
    if (raw === null) return;

    if (editPolicy === 'owner') {
      const allowed = await checkCanEdit();
      if (!allowed) {
        openUnlock(() => openInPageEditor(context));
        return;
      }
    }

    closeUnlock();
    const kind = detectEditorKind();
    body.classList.add('is-editing');
    if (editBar) editBar.hidden = false;
    if (editBarTitle) editBarTitle.textContent = `Editing ${editFile.split('/').pop()}`;
    if (editPolicyPill) editPolicyPill.hidden = editPolicy !== 'owner';
    if (editSummary) editSummary.value = context?.summary || '';
    if (editToggleBtn) {
      editToggleBtn.setAttribute('aria-pressed', 'true');
      editToggleBtn.classList.add('is-active');
    }

    if (kind === 'md') activeSession = mountMarkdownEditor(raw);
    else if (kind === 'csv') activeSession = mountCsvEditor(raw);
    else activeSession = mountCodeEditor(raw, kind === 'html');

    showContextBanner(context);
    if (context?.searchHint) activeSession.focusSearch?.(context.searchHint);
    updateBarMetrics();
    window.scrollTo({ top: 0, behavior: 'smooth' });
  }

  function showContextBanner(context) {
    if (!editContextBanner) return;
    editContextBanner.replaceChildren();
    if (!context || (!context.banner && !context.suggestedText)) {
      editContextBanner.hidden = true;
      return;
    }
    const head = document.createElement('div');
    head.className = 'edit-ctx-head';
    const title = document.createElement('span');
    title.className = 'edit-ctx-title';
    title.textContent = context.banner || 'Comment replacement ready to apply manually:';
    const actions = document.createElement('div');
    actions.className = 'edit-ctx-actions';
    if (context.suggestedText) {
      const copyBtn = document.createElement('button');
      copyBtn.type = 'button';
      copyBtn.className = 'mini-btn';
      copyBtn.textContent = 'Copy replacement';
      copyBtn.addEventListener('click', () => copyText(context.suggestedText, 'Replacement copied'));
      actions.append(copyBtn);
    }
    const dismissBtn = document.createElement('button');
    dismissBtn.type = 'button';
    dismissBtn.className = 'mini-btn';
    dismissBtn.textContent = '×';
    dismissBtn.addEventListener('click', () => { editContextBanner.hidden = true; });
    actions.append(dismissBtn);
    head.append(title, actions);
    editContextBanner.append(head);

    if (context.suggestedText) {
      const pre = document.createElement('pre');
      pre.className = 'edit-ctx-snippet';
      pre.textContent = context.suggestedText;
      editContextBanner.append(pre);
    }
    editContextBanner.hidden = false;
  }

  function closeInPageEditor(force = false) {
    if (!activeSession) return;
    if (!force && isDirty() && !window.confirm('Discard unsaved changes?')) return;
    activeSession.destroy();
    activeSession = null;
    body.classList.remove('is-editing');
    if (editBar) editBar.hidden = true;
    if (editContextBanner) editContextBanner.hidden = true;
    if (editToggleBtn) {
      editToggleBtn.setAttribute('aria-pressed', 'false');
      editToggleBtn.classList.remove('is-active');
    }
  }

  async function saveActiveEdit() {
    if (!activeSession || !editSaveBtn || editSaveBtn.disabled) return;
    const content = activeSession.getDraftText();
    editSaveBtn.disabled = true;
    editSaveBtn.textContent = 'Saving…';
    try {
      const res = await fetch(`${editApi}/files/${encodeRelativePath(editFile)}`, {
        method: 'PUT',
        mode: 'same-origin',
        redirect: 'error',
        headers: getAuthHeaders({ 'Content-Type': 'application/json' }),
        body: JSON.stringify({
          content,
          base_rev: fileRev,
          author: getStoredAuthor() || 'Anonymous',
          summary: (editSummary?.value || '').trim() || 'Manual edit',
        }),
      });
      const data = await res.json().catch(() => null);
      if (res.status === 403) {
        editSaveBtn.disabled = false;
        editSaveBtn.textContent = 'Save';
        openUnlock(() => saveActiveEdit());
        return;
      }
      if (!res.ok) throw new Error(data?.error || `Save failed (HTTP ${res.status})`);
      activeSession.initialText = content;
      showToast('Saved changes');
      reloadPreservingScroll();
    } catch (err) {
      showToast(err.message);
      editSaveBtn.disabled = false;
      editSaveBtn.textContent = 'Save';
    }
  }

  editToggleBtn?.addEventListener('click', () => {
    if (activeSession) closeInPageEditor(false);
    else openInPageEditor();
  });
  editCancelBtn?.addEventListener('click', () => closeInPageEditor(false));
  editSaveBtn?.addEventListener('click', () => saveActiveEdit());

  window.addEventListener('beforeunload', event => {
    if (isDirty()) {
      event.preventDefault();
      event.returnValue = '';
    }
  });

  // ---------- History Right Drawer (No Modal Backdrop) ----------
  async function openHistoryDrawer() {
    if (!historyDrawer || !historyBody) return;
    if (!historyDrawer.hidden) {
      historyDrawer.hidden = true;
      historyToggleBtn?.setAttribute('aria-pressed', 'false');
      historyToggleBtn?.classList.remove('is-active');
      return;
    }
    historyDrawer.hidden = false;
    historyToggleBtn?.setAttribute('aria-pressed', 'true');
    historyToggleBtn?.classList.add('is-active');
    historyBody.replaceChildren();
    const loading = document.createElement('p');
    loading.className = 'rail-empty';
    loading.textContent = 'Loading revision history…';
    historyBody.append(loading);

    try {
      const res = await fetch(`${editApi}/revisions?file=${encodeURIComponent(editFile)}`, {
        method: 'GET',
        mode: 'same-origin',
        headers: getAuthHeaders(),
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data?.error || `HTTP ${res.status}`);
      historyBody.replaceChildren();

      const metaBar = document.createElement('div');
      metaBar.className = 'history-meta-bar';
      const policySpan = document.createElement('span');
      policySpan.className = 'meta-item';
      policySpan.textContent = data.policy === 'owner'
        ? (data.can_edit ? 'Owner-only · Unlocked' : 'Owner-only · Read-only')
        : 'Collaborative edits';
      metaBar.append(policySpan);
      const metaActions = document.createElement('div');
      metaActions.className = 'history-actions';
      const openDiffPage = document.createElement('a');
      openDiffPage.className = 'mini-btn';
      openDiffPage.href = `${location.pathname}?view=diff`;
      openDiffPage.textContent = 'Open diff page ↗';
      metaActions.append(openDiffPage);
      if (data.policy === 'owner' && !data.can_edit) {
        const unlockBtn = document.createElement('button');
        unlockBtn.type = 'button';
        unlockBtn.className = 'mini-btn mini-btn-accent';
        unlockBtn.textContent = 'Unlock';
        unlockBtn.addEventListener('click', () => openUnlock(() => {
          historyDrawer.hidden = true;
          openHistoryDrawer();
        }));
        metaActions.append(unlockBtn);
      }
      metaBar.append(metaActions);
      historyBody.append(metaBar);

      const revs = Array.isArray(data.revisions) ? data.revisions : [];
      if (!revs.length) {
        const empty = document.createElement('div');
        empty.className = 'comments-empty';
        const p = document.createElement('p');
        p.textContent = 'No previous revisions yet. Snapshots are saved automatically whenever this file is updated.';
        empty.append(p);
        historyBody.append(empty);
        return;
      }

      const currentText = getRawText() || '';
      const list = document.createElement('div');
      list.className = 'history-list';
      for (const rev of revs) {
        const item = document.createElement('div');
        item.className = 'history-item';

        const row = document.createElement('div');
        row.className = 'history-row';
        const info = document.createElement('div');
        info.className = 'history-info';
        const title = document.createElement('div');
        title.className = 'history-title';
        const idChip = document.createElement('span');
        idChip.className = 'lang-pill';
        idChip.textContent = rev.id;
        const sumSpan = document.createElement('span');
        sumSpan.textContent = rev.summary || 'Edit';
        title.append(idChip, sumSpan);

        const sub = document.createElement('div');
        sub.className = 'history-sub';
        sub.textContent = `Before edit by ${rev.author} · ${formatRelTime(rev.ts)} · ${formatBytes(rev.size)}`;
        info.append(title, sub);

        const btns = document.createElement('div');
        btns.className = 'history-actions';
        const diffBtn = document.createElement('button');
        diffBtn.type = 'button';
        diffBtn.className = 'mini-btn';
        diffBtn.textContent = 'Diff';

        const diffWrap = document.createElement('div');
        diffWrap.className = 'history-diff-wrap';
        diffWrap.hidden = true;

        diffBtn.addEventListener('click', async () => {
          if (!diffWrap.hidden) {
            diffWrap.hidden = true;
            diffBtn.textContent = 'Diff';
            return;
          }
          diffBtn.disabled = true;
          try {
            const r = await fetch(`${editApi}/revisions/${encodeURIComponent(rev.id)}`, {
              method: 'GET',
              mode: 'same-origin',
              headers: getAuthHeaders(),
            });
            const snap = await r.json();
            if (!r.ok) throw new Error(snap?.error || `HTTP ${r.status}`);
            diffWrap.replaceChildren(buildDiffNode(snap.content, currentText));
            diffWrap.hidden = false;
            diffBtn.textContent = 'Hide';
          } catch (err) {
            showToast(err.message);
          } finally {
            diffBtn.disabled = false;
          }
        });

        const restoreBtn = document.createElement('button');
        restoreBtn.type = 'button';
        restoreBtn.className = 'mini-btn mini-btn-accent';
        restoreBtn.textContent = 'Restore';
        restoreBtn.addEventListener('click', async () => {
          if (data.policy === 'owner' && !data.can_edit) {
            openUnlock(() => {
              historyDrawer.hidden = true;
              openHistoryDrawer();
            });
            return;
          }
          restoreBtn.disabled = true;
          try {
            const r = await fetch(`${editApi}/revisions/${encodeURIComponent(rev.id)}/restore`, {
              method: 'POST',
              mode: 'same-origin',
              headers: getAuthHeaders({ 'Content-Type': 'application/json' }),
              body: JSON.stringify({
                base_rev: fileRev,
                author: getStoredAuthor() || 'Anonymous',
              }),
            });
            const out = await r.json().catch(() => null);
            if (!r.ok) throw new Error(out?.error || `Restore failed (HTTP ${r.status})`);
            showToast(`Restored ${rev.id}`);
            reloadPreservingScroll();
          } catch (err) {
            showToast(err.message);
            restoreBtn.disabled = false;
          }
        });

        const fullDiffLink = document.createElement('a');
        fullDiffLink.className = 'mini-btn';
        fullDiffLink.href = `${location.pathname}?view=diff&from=${encodeURIComponent(rev.id)}&to=current`;
        fullDiffLink.title = 'Open standalone side-by-side diff page';
        fullDiffLink.textContent = 'Full ↗';

        btns.append(diffBtn, fullDiffLink, restoreBtn);
        row.append(info, btns);
        item.append(row, diffWrap);
        list.append(item);
      }
      historyBody.append(list);
    } catch (err) {
      historyBody.replaceChildren();
      const p = document.createElement('p');
      p.className = 'rail-empty';
      p.textContent = err.message;
      historyBody.append(p);
    }
  }

  function closeHistoryDrawer() {
    if (historyDrawer) historyDrawer.hidden = true;
    historyToggleBtn?.setAttribute('aria-pressed', 'false');
    historyToggleBtn?.classList.remove('is-active');
  }

  historyToggleBtn?.addEventListener('click', () => openHistoryDrawer());
  historyCloseBtn?.addEventListener('click', () => closeHistoryDrawer());

  document.addEventListener('keydown', event => {
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 's' && activeSession) {
      event.preventDefault();
      saveActiveEdit();
    } else if (event.key === 'Escape') {
      if (unlockBar && !unlockBar.hidden) {
        closeUnlock();
      } else if (historyDrawer && !historyDrawer.hidden) {
        closeHistoryDrawer();
      }
    }
  });

  window.__zshareEditor = {
    isEditable: true,
    policy: editPolicy,
    getFileRev: () => fileRev,
    getRawText,
    getAuthHeaders,
    open: () => openInPageEditor(),
    openWithContext: ctx => openInPageEditor(ctx),
    openUnlock,
    reloadPreservingScroll,
  };
})();
