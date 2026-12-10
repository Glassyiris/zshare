(() => {
  'use strict';

  const prefs = window.__zsharePrefs;
  const root = document.documentElement;
  const sidebar = document.getElementById('file-sidebar');
  const toastEl = document.getElementById('toast');
  let toastTimer = null;

  function showToast(message) {
    if (!toastEl) return;
    toastEl.textContent = message;
    toastEl.classList.add('is-visible');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toastEl.classList.remove('is-visible'), 2000);
  }

  async function copyText(text, successMsg) {
    try {
      await navigator.clipboard.writeText(text);
      showToast(successMsg);
      return true;
    } catch {
      const ta = document.createElement('textarea');
      ta.value = text;
      ta.className = 'visually-hidden';
      document.body.append(ta);
      ta.select();
      const ok = document.execCommand('copy');
      ta.remove();
      if (ok) {
        showToast(successMsg);
        return true;
      }
      showToast('Clipboard unavailable');
      return false;
    }
  }

  window.__zshareUI = { showToast, copyText };

  // ---------- Expiry Formatting ----------
  function formatExpiry(deadlineMs) {
    const diff = deadlineMs - Date.now();
    if (diff <= 0) return 'Expired';
    const mins = Math.round(diff / 60000);
    if (mins < 60) return `Expires in ${Math.max(1, mins)}m`;
    const hours = Math.round(diff / 3600000);
    if (hours < 48) return `Expires in ${hours}h`;
    const days = Math.round(diff / 86400000);
    return `Expires in ${days}d`;
  }

  for (const el of document.querySelectorAll('[data-expires-at]')) {
    const ms = Number(el.dataset.expiresAt);
    if (Number.isFinite(ms) && ms > 0) {
      el.textContent = formatExpiry(ms);
      el.title = `Expires ${new Date(ms).toLocaleString()}`;
    }
  }

  // ---------- Global Controls (Copy, Theme, Width, Font Size, Zen, Shortcuts) ----------
  const copyBtn = document.getElementById('copy');
  copyBtn?.addEventListener('click', () => copyText(location.href, 'Link copied'));

  for (const btn of document.querySelectorAll('[data-copy-link]')) {
    btn.addEventListener('click', () => copyText(location.href, 'Link copied'));
  }

  const mermaidCache = new Map();
  let mermaidFrame = null;
  let mermaidReady = false;
  let mermaidReqSeq = 0;
  const mermaidPending = new Map();
  const mermaidQueue = [];

  function handleThemeToggle() {
    if (!prefs) return;
    const next = prefs.toggleTheme();
    showToast(next === 'dark' ? 'Dark warm charcoal theme' : 'Warm white paper theme');
    refreshAllMermaidDiagrams();
  }

  document.getElementById('theme-toggle')?.addEventListener('click', handleThemeToggle);
  for (const btn of document.querySelectorAll('[data-toggle-theme]')) {
    btn.addEventListener('click', handleThemeToggle);
  }

  const wideBtn = document.getElementById('wide-toggle');
  function syncWideBtn() {
    if (!wideBtn || !prefs) return;
    wideBtn.setAttribute('aria-pressed', prefs.isWide() ? 'true' : 'false');
  }
  syncWideBtn();
  wideBtn?.addEventListener('click', () => {
    if (!prefs) return;
    const wide = prefs.toggleWide();
    syncWideBtn();
    showToast(wide ? 'Wide layout enabled' : 'Standard reading width');
  });

  const sizeBtn = document.getElementById('size-toggle');
  const sizeLabels = { sm: 'Compact text', md: 'Standard text', lg: 'Large presentation text' };
  sizeBtn?.addEventListener('click', () => {
    if (!prefs) return;
    const next = prefs.cycleSize();
    showToast(sizeLabels[next] || 'Text size updated');
  });

  const zenBtn = document.getElementById('zen-toggle');
  const zenDock = document.getElementById('zen-dock');
  function setZen(enabled) {
    if (enabled) root.dataset.zen = '1';
    else delete root.dataset.zen;
    if (zenBtn) zenBtn.setAttribute('aria-pressed', enabled ? 'true' : 'false');
    if (zenDock) zenDock.hidden = !enabled;
  }
  zenBtn?.addEventListener('click', () => {
    const next = root.dataset.zen !== '1';
    setZen(next);
    showToast(next ? 'Presentation mode (Esc to exit)' : 'Exited presentation mode');
  });
  document.getElementById('zen-exit')?.addEventListener('click', () => setZen(false));
  document.getElementById('zen-size-dec')?.addEventListener('click', () => {
    if (prefs) showToast(sizeLabels[prefs.stepSize(-1)]);
  });
  document.getElementById('zen-size-inc')?.addEventListener('click', () => {
    if (prefs) showToast(sizeLabels[prefs.stepSize(1)]);
  });
  document.getElementById('zen-wide')?.addEventListener('click', () => {
    if (!prefs) return;
    const wide = prefs.toggleWide();
    syncWideBtn();
    showToast(wide ? 'Wide layout enabled' : 'Standard reading width');
  });

  const shortcutsDialog = document.getElementById('shortcuts-dialog');
  document.getElementById('shortcuts-btn')?.addEventListener('click', () => shortcutsDialog?.showModal());
  document.getElementById('shortcuts-close')?.addEventListener('click', () => shortcutsDialog?.close());
  shortcutsDialog?.addEventListener('click', event => {
    if (event.target === shortcutsDialog) shortcutsDialog.close();
  });

  // ---------- Image Lightbox (Markdown) ----------
  const lightbox = document.getElementById('image-lightbox');
  const lightboxImg = document.getElementById('lightbox-img');
  const lightboxCaption = document.getElementById('lightbox-caption');
  document.getElementById('lightbox-close')?.addEventListener('click', () => lightbox?.close());
  lightbox?.addEventListener('click', event => {
    if (event.target === lightbox) lightbox.close();
  });

  // ---------- Image Studio Viewer ----------
  const imgStage = document.getElementById('image-stage');
  if (imgStage) {
    const img = imgStage.querySelector('.image-preview');
    const dims = document.getElementById('img-dims');
    const zoomBtn = document.getElementById('img-zoom-btn');
    const bgBtn = document.getElementById('img-bg-btn');
    const bgModes = ['checker', 'paper', 'dark'];
    const bgNames = { checker: 'Checkerboard backdrop', paper: 'Warm paper backdrop', dark: 'Dark backdrop' };

    function updateDims() {
      if (img && img.naturalWidth && dims) {
        dims.textContent = `${img.naturalWidth} × ${img.naturalHeight} px`;
      }
    }
    if (img?.complete) updateDims();
    else img?.addEventListener('load', updateDims);

    function toggleZoom() {
      const next = imgStage.dataset.zoom === 'actual' ? 'fit' : 'actual';
      imgStage.dataset.zoom = next;
      if (zoomBtn) zoomBtn.textContent = next === 'actual' ? 'Fit' : '100%';
    }
    zoomBtn?.addEventListener('click', toggleZoom);
    img?.addEventListener('click', toggleZoom);

    bgBtn?.addEventListener('click', () => {
      const cur = bgModes.indexOf(imgStage.dataset.bg || 'checker');
      const next = bgModes[(cur + 1) % bgModes.length];
      imgStage.dataset.bg = next;
      showToast(bgNames[next]);
    });
  }

  // ---------- Directory Filter & Summary ----------
  const dirList = document.getElementById('dir-entries');
  const dirCount = document.getElementById('dir-count');
  const dirFilter = document.getElementById('dir-filter');
  const dirEmpty = document.getElementById('dir-empty-filter');
  if (dirList) {
    const folders = Number(dirList.dataset.folders || 0);
    const files = Number(dirList.dataset.files || 0);
    const parts = [];
    if (folders) parts.push(`${folders} ${folders === 1 ? 'folder' : 'folders'}`);
    if (files) parts.push(`${files} ${files === 1 ? 'file' : 'files'}`);
    if (dirCount) dirCount.textContent = parts.join(', ');

    if (dirFilter) {
      const items = [...dirList.querySelectorAll('li[data-entry-name]')];
      dirFilter.addEventListener('input', () => {
        const q = dirFilter.value.trim().toLowerCase();
        let shown = 0;
        for (const li of items) {
          const match = !q || li.dataset.entryName.toLowerCase().includes(q);
          li.hidden = !match;
          if (match) shown++;
        }
        if (dirEmpty) dirEmpty.hidden = shown > 0;
      });
    }
  }

  // ---------- Code / Source Renderer ----------
  const source = document.querySelector('.source');
  const rawSourceText = source?.querySelector('code')?.textContent ?? null;
  if (source) renderSource(source);

  function renderSource(pre) {
    const code = pre.querySelector('code');
    const text = code.textContent;
    const wrapBtn = document.getElementById('wrap-source');
    const copyCodeBtn = document.getElementById('copy-source');
    const lineCountEl = document.getElementById('line-count');
    const codeFloatBar = document.getElementById('code-float-bar');
    const lineLinkPill = document.getElementById('line-link-pill');
    const lineCommentBtn = document.getElementById('line-comment-btn');

    wrapBtn?.addEventListener('click', () => {
      const wrapped = pre.classList.toggle('wrap');
      wrapBtn.setAttribute('aria-pressed', wrapped ? 'true' : 'false');
    });

    copyCodeBtn?.addEventListener('click', () => copyText(text, 'Code copied'));

    let lines = 1, start = 0, longest = 0;
    for (let end = text.indexOf('\n'); end !== -1; end = text.indexOf('\n', start)) {
      if (++lines > 10001) {
        if (lineCountEl) lineCountEl.textContent = '10,000+ lines';
        return;
      }
      longest = Math.max(longest, end - start);
      start = end + 1;
    }
    if (lines === 10001 && start !== text.length) {
      if (lineCountEl) lineCountEl.textContent = '10,000+ lines';
      return;
    }
    const effectiveLines = lines > 1 && text.endsWith('\n') ? lines - 1 : lines;
    if (lineCountEl) lineCountEl.textContent = `${effectiveLines} ${effectiveLines === 1 ? 'line' : 'lines'}`;

    const language = code.className.startsWith('language-') ? code.className.slice('language-'.length) : '';
    if (Math.max(longest, text.length - start) <= 4096 && language && window.hljs?.getLanguage(language)) {
      window.hljs.highlightElement(code);
    }

    // Carry token spans across newlines so syntax highlighting remains intact per line.
    const rows = document.createDocumentFragment();
    const spans = [];
    let row, content, output;
    let line = 0;

    function nextLine() {
      const id = `L${++line}`;
      row = document.createElement('span');
      row.className = 'source-line';
      row.id = id;
      row.dataset.line = String(line);
      const link = document.createElement('a');
      link.className = 'line-number';
      link.href = `#${id}`;
      link.dataset.line = String(line);
      link.setAttribute('aria-label', `Line ${line}`);
      link.textContent = line;
      content = document.createElement('span');
      content.className = 'line-code';
      row.append(link, content);
      rows.append(row);
      output = content;
      for (const span of spans) appendSpan(span);
    }

    function appendSpan(span) {
      const copy = span.cloneNode(false);
      output.append(copy);
      output = copy;
    }

    function appendText(value) {
      let s = 0;
      for (let end = value.indexOf('\n'); end !== -1; end = value.indexOf('\n', s)) {
        output.append(value.slice(s, end + 1));
        nextLine();
        s = end + 1;
      }
      if (s < value.length) output.append(value.slice(s));
    }

    function visit(node) {
      if (node.nodeType === Node.TEXT_NODE) {
        appendText(node.data);
      } else if (node.nodeName === 'SPAN') {
        spans.push(node);
        appendSpan(node);
        for (const child of node.childNodes) visit(child);
        spans.pop();
        output = output.parentElement;
      }
    }

    nextLine();
    for (const child of code.childNodes) visit(child);
    if (line > 1 && text.endsWith('\n')) row.remove();
    code.replaceChildren(rows);
    code.classList.add('numbered');

    // Single-line (#L42) and Shift+Click range (#L10-L25) selection.
    let anchorLine = null;

    function parseLineRange(hash) {
      const m = hash.match(/^#L(\d+)(?:-L(\d+))?$/);
      if (!m) return null;
      const maxLine = Math.max(1, effectiveLines);
      const a = Math.max(1, Math.min(maxLine, Number(m[1])));
      const b = m[2] ? Math.max(1, Math.min(maxLine, Number(m[2]))) : a;
      return [Math.min(a, b), Math.max(a, b)];
    }

    function applyLineSelection(scroll) {
      for (const el of code.querySelectorAll('.source-line.is-selected')) {
        el.classList.remove('is-selected');
      }
      const range = parseLineRange(location.hash);
      if (!range) {
        if (codeFloatBar) codeFloatBar.hidden = true;
        document.dispatchEvent(new CustomEvent('zshare:lines-selected', { detail: null }));
        return;
      }
      const [from, to] = range;
      anchorLine = from;
      for (let n = from; n <= to; n++) {
        document.getElementById(`L${n}`)?.classList.add('is-selected');
      }
      if (scroll) {
        document.getElementById(`L${from}`)?.scrollIntoView({ block: 'center' });
      }
      const label = from === to ? `L${from}` : `L${from}–L${to}`;
      if (lineLinkPill) lineLinkPill.textContent = `Copy #${label} link`;
      if (lineCommentBtn) lineCommentBtn.textContent = `+ Comment on ${label}`;
      if (codeFloatBar) codeFloatBar.hidden = false;
      const firstLineText = document.getElementById(`L${from}`)?.querySelector('.line-code')?.textContent?.trim() || '';
      document.dispatchEvent(new CustomEvent('zshare:lines-selected', { detail: { from, to, exact: firstLineText.slice(0, 200) } }));
    }

    code.addEventListener('click', event => {
      const num = event.target.closest('a.line-number');
      if (!num) return;
      const clicked = Number(num.dataset.line);
      if (event.shiftKey && anchorLine != null) {
        event.preventDefault();
        const from = Math.min(anchorLine, clicked);
        const to = Math.max(anchorLine, clicked);
        history.replaceState(null, '', from === to ? `#L${from}` : `#L${from}-L${to}`);
        applyLineSelection(false);
      } else {
        anchorLine = clicked;
      }
    });

    lineLinkPill?.addEventListener('click', () => copyText(location.href, 'Line link copied'));
    window.addEventListener('hashchange', () => applyLineSelection(false));
    applyLineSelection(true);
    document.dispatchEvent(new CustomEvent('zshare:source-ready', { detail: { code } }));
  }

  // ---------- Markdown Renderer ----------
  const admonitionIcons = {
    note: ['M10 3a7 7 0 1 0 0 14 7 7 0 0 0 0-14Z', 'M10 9v4', 'M10 6.5h.01'],
    tip: ['M10 3a5 5 0 0 0-2.5 9.3V14h5v-1.7A5 5 0 0 0 10 3Z', 'M8.5 16.5h3'],
    important: ['M10 3.2 17 15.8H3L10 3.2Z', 'M10 8v3.5', 'M10 13.8h.01'],
    warning: ['M10 3.2 17 15.8H3L10 3.2Z', 'M10 8v3.5', 'M10 13.8h.01'],
    caution: ['M10 3a7 7 0 1 0 0 14 7 7 0 0 0 0-14Z', 'M7.5 7.5l5 5', 'M12.5 7.5l-5 5'],
  };

  const article = document.getElementById('markdown');
  if (article) {
    if (!window.DOMPurify?.isSupported || !window.marked?.parse) {
      article.textContent = 'The Markdown preview is unavailable. Choose Source to read this file.';
    } else {
      renderMarkdown(article, document.getElementById('markdown-input').value);
    }
  }

  function makeSvg(paths) {
    const ns = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(ns, 'svg');
    svg.setAttribute('class', 'ic');
    svg.setAttribute('viewBox', '0 0 20 20');
    svg.setAttribute('width', '15');
    svg.setAttribute('height', '15');
    svg.setAttribute('aria-hidden', 'true');
    svg.setAttribute('fill', 'none');
    svg.setAttribute('stroke', 'currentColor');
    svg.setAttribute('stroke-width', '1.7');
    svg.setAttribute('stroke-linecap', 'round');
    svg.setAttribute('stroke-linejoin', 'round');
    for (const d of paths) {
      const p = document.createElementNS(ns, 'path');
      p.setAttribute('d', d);
      svg.append(p);
    }
    return svg;
  }

  function slugify(text) {
    const clean = text.trim().toLowerCase()
      .replace(/[^\p{L}\p{N}\s-]/gu, '')
      .replace(/\s+/g, '-')
      .replace(/-+/g, '-')
      .replace(/^-|-$/g, '');
    return clean || 'section';
  }

  function parseMarkdownWithFootnotes(sourceText) {
    const defs = new Map();
    const bodyLines = [];
    const lines = sourceText.replace(/\r\n?/g, '\n').split('\n');
    let inFence = false;
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      if (/^\s*(?:```|~~~)/.test(line)) inFence = !inFence;
      if (!inFence) {
        const m = line.match(/^\[\^([^\s\]]+)\]:\s*(.*)$/);
        if (m) {
          const id = m[1];
          const chunks = [m[2]];
          while (i + 1 < lines.length && /^(?: {2,4}|\t)/.test(lines[i + 1])) {
            chunks.push(lines[++i].replace(/^(?: {2,4}|\t)/, ''));
          }
          defs.set(id, chunks.join('\n').trim());
          continue;
        }
      }
      bodyLines.push(line);
    }

    let html = window.marked.parse(bodyLines.join('\n'), { gfm: true, breaks: false });
    if (defs.size > 0) {
      const used = [];
      const order = new Map();
      html = html.replace(/\[\^([^\s\]]+)\]/g, (full, id) => {
        if (!defs.has(id)) return full;
        if (!order.has(id)) {
          order.set(id, used.length + 1);
          used.push(id);
        }
        const n = order.get(id);
        return `<sup id="fnref-${n}"><a href="#fn-${n}">${n}</a></sup>`;
      });
      if (used.length > 0) {
        const items = used.map((id, idx) => {
          const n = idx + 1;
          const rendered = window.marked.parseInline(defs.get(id), { gfm: true });
          return `<li id="fn-${n}">${rendered} <a href="#fnref-${n}" aria-label="Back to content">↩</a></li>`;
        }).join('');
        html += `<section class="footnotes"><ol>${items}</ol></section>`;
      }
    }
    return html;
  }

  function extractMath(markdown) {
    const entries = [];
    if (!markdown || (!markdown.includes('$') && !markdown.includes('\\(') && !markdown.includes('\\['))) {
      return { text: markdown, entries };
    }
    const len = markdown.length;
    let out = '';
    let i = 0;

    function pushEntry(tex, display) {
      const idx = entries.length;
      entries.push({ tex, display });
      return `\uE000ZMATH${display ? 'D' : 'I'}${idx}\uE001`;
    }

    function isAtLineStart(pos) {
      return pos === 0 || markdown[pos - 1] === '\n';
    }

    while (i < len) {
      const ch = markdown[i];
      // Skip fenced code blocks (``` or ~~~) at start of line without slicing the whole remaining doc.
      if (isAtLineStart(i) && (ch === '`' || ch === '~' || ch === ' ' || ch === '\t')) {
        const lineEnd = markdown.indexOf('\n', i);
        const lineSlice = markdown.slice(i, lineEnd === -1 ? len : lineEnd + 1);
        const fenceMatch = lineSlice.match(/^[ \t]{0,3}(`{3,}|~{3,})/);
        if (fenceMatch) {
          const fenceChar = fenceMatch[1][0];
          const fenceLen = fenceMatch[1].length;
          let pos = i + lineSlice.length;
          let end = len;
          while (pos < len) {
            const nl = markdown.indexOf('\n', pos);
            const nextPos = nl === -1 ? len : nl + 1;
            const cur = markdown.slice(pos, nextPos);
            const trimmed = cur.replace(/^[ \t]{0,3}/, '');
            let run = 0;
            while (run < trimmed.length && trimmed[run] === fenceChar) run++;
            if (run >= fenceLen && /^[ \t\r\n]*$/.test(trimmed.slice(run))) {
              end = nextPos;
              break;
            }
            pos = nextPos;
          }
          out += markdown.slice(i, end);
          i = end;
          continue;
        }
      }

      // Skip inline backtick code spans
      if (ch === '`') {
        let ticks = 1;
        while (i + ticks < len && markdown[i + ticks] === '`') ticks++;
        const delim = '`'.repeat(ticks);
        const close = markdown.indexOf(delim, i + ticks);
        if (close !== -1) {
          out += markdown.slice(i, close + ticks);
          i = close + ticks;
          continue;
        }
        out += delim;
        i += ticks;
        continue;
      }

      // Escaped dollar or backslash-escaped math delimiter
      if (ch === '\\' && i + 1 < len) {
        const next = markdown[i + 1];
        if (next === '$') {
          out += '\\$';
          i += 2;
          continue;
        }
        // Display math: \[ ... \]
        if (next === '[') {
          const close = markdown.indexOf('\\]', i + 2);
          if (close !== -1) {
            const inner = markdown.slice(i + 2, close);
            const trimmed = inner.trim();
            if (trimmed && (inner.includes('\n') || /[\\=^_{}]/.test(trimmed))) {
              out += pushEntry(trimmed, true);
              i = close + 2;
              continue;
            }
          }
        }
        // Inline math: \( ... \)
        if (next === '(') {
          const close = markdown.indexOf('\\)', i + 2);
          if (close !== -1) {
            const inner = markdown.slice(i + 2, close);
            const trimmed = inner.trim();
            if (trimmed && !inner.includes('\n\n') && /[\\=^_{}]/.test(trimmed)) {
              out += pushEntry(trimmed, false);
              i = close + 2;
              continue;
            }
          }
        }
        out += ch;
        i++;
        continue;
      }

      // Display math: $$ ... $$
      if (ch === '$' && markdown[i + 1] === '$') {
        let j = i + 2;
        let found = -1;
        while (j < len) {
          if (markdown[j] === '\\' && j + 1 < len) { j += 2; continue; }
          if (markdown[j] === '$' && markdown[j + 1] === '$') { found = j; break; }
          j++;
        }
        if (found !== -1) {
          const inner = markdown.slice(i + 2, found).trim();
          if (inner) {
            out += pushEntry(inner, true);
            i = found + 2;
            continue;
          }
        }
        out += '$$';
        i += 2;
        continue;
      }

      // Inline math: $ ... $ (single-line, Pandoc / GitHub rules to avoid false positives on currency)
      if (ch === '$' && i + 1 < len) {
        const afterOpen = markdown[i + 1];
        if (afterOpen !== '$' && afterOpen !== ' ' && afterOpen !== '\t' && afterOpen !== '\n') {
          let j = i + 1;
          let found = -1;
          while (j < len) {
            if (markdown[j] === '\\' && j + 1 < len) { j += 2; continue; }
            if (markdown[j] === '\n') break;
            if (markdown[j] === '`') break;
            if (markdown[j] === '$') {
              const beforeClose = markdown[j - 1];
              const afterClose = j + 1 < len ? markdown[j + 1] : '';
              if (
                beforeClose !== ' ' &&
                beforeClose !== '\t' &&
                beforeClose !== '\n' &&
                !/[0-9]/.test(afterClose)
              ) {
                found = j;
                break;
              }
            }
            j++;
          }
          if (found !== -1) {
            const inner = markdown.slice(i + 1, found);
            if (inner.trim()) {
              out += pushEntry(inner, false);
              i = found + 1;
              continue;
            }
          }
        }
      }

      out += ch;
      i++;
    }

    return { text: out, entries };
  }

  // ---------- Sandboxed On-Demand Mermaid Renderer ----------
  function getActiveTheme() {
    const explicit = document.documentElement.dataset.theme;
    if (explicit === 'dark' || explicit === 'light') return explicit;
    return window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
  }

  function svgToDataUrl(svgXml) {
    return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svgXml)}`;
  }

  function ensureMermaidFrame() {
    if (mermaidFrame) return;
    const frame = document.createElement('iframe');
    frame.className = 'mermaid-sandbox-frame';
    frame.setAttribute('sandbox', 'allow-scripts');
    frame.setAttribute('referrerpolicy', 'no-referrer');
    frame.setAttribute('aria-hidden', 'true');
    frame.tabIndex = -1;
    frame.src = '/_zshare/mermaid-frame.html';
    window.addEventListener('message', ev => {
      if (!mermaidFrame || ev.source !== mermaidFrame.contentWindow) return;
      const msg = ev.data;
      if (!msg || typeof msg !== 'object') return;
      if (msg.type === 'zshare-mermaid-ready') {
        mermaidReady = true;
        while (mermaidQueue.length) {
          const job = mermaidQueue.shift();
          mermaidFrame.contentWindow?.postMessage(job, '*');
        }
      } else if (msg.type === 'zshare-mermaid-result') {
        const p = mermaidPending.get(msg.reqId);
        if (p) {
          mermaidPending.delete(msg.reqId);
          p.resolve({ svg: msg.svg, width: msg.width, height: msg.height });
        }
      } else if (msg.type === 'zshare-mermaid-error') {
        const p = mermaidPending.get(msg.reqId);
        if (p) {
          mermaidPending.delete(msg.reqId);
          p.reject(new Error(msg.error || 'Invalid Mermaid diagram'));
        }
      }
    });
    document.body.append(frame);
    mermaidFrame = frame;
  }

  function renderMermaidSvg(code, theme) {
    const key = `${theme}\0${code}`;
    if (mermaidCache.has(key)) return Promise.resolve(mermaidCache.get(key));
    ensureMermaidFrame();
    const reqId = ++mermaidReqSeq;
    return new Promise((resolve, reject) => {
      mermaidPending.set(reqId, {
        resolve(res) {
          mermaidCache.set(key, res);
          resolve(res);
        },
        reject,
      });
      const payload = { type: 'zshare-mermaid-render', reqId, code, theme };
      if (mermaidReady && mermaidFrame?.contentWindow) {
        mermaidFrame.contentWindow.postMessage(payload, '*');
      } else {
        mermaidQueue.push(payload);
      }
    });
  }

  function mountMermaidCard(pre, rawText) {
    const code = rawText.trim();
    const card = document.createElement('div');
    card.className = 'mermaid-card';
    card._mermaidCode = code;

    const head = document.createElement('div');
    head.className = 'code-block-head mermaid-card-head';
    head.dataset.commentIgnore = '1';

    const label = document.createElement('span');
    label.textContent = 'mermaid';

    const actions = document.createElement('div');
    actions.className = 'mermaid-card-actions';

    const toggleBtn = document.createElement('button');
    toggleBtn.type = 'button';
    toggleBtn.className = 'code-copy-btn';
    toggleBtn.textContent = 'Source';

    const zoomBtn = document.createElement('button');
    zoomBtn.type = 'button';
    zoomBtn.className = 'code-copy-btn';
    zoomBtn.textContent = 'Zoom';
    zoomBtn.hidden = true;

    const copyBtn = document.createElement('button');
    copyBtn.type = 'button';
    copyBtn.className = 'code-copy-btn';
    copyBtn.textContent = 'Copy';
    copyBtn.addEventListener('click', async () => {
      if (await copyText(rawText, 'Mermaid source copied')) {
        copyBtn.textContent = 'Copied';
        setTimeout(() => { copyBtn.textContent = 'Copy'; }, 1500);
      }
    });

    actions.append(toggleBtn, zoomBtn, copyBtn);
    head.append(label, actions);

    const stage = document.createElement('div');
    stage.className = 'mermaid-stage';
    const loading = document.createElement('p');
    loading.className = 'mermaid-status';
    loading.textContent = 'Rendering diagram…';
    stage.append(loading);

    const sourceWrap = document.createElement('div');
    sourceWrap.className = 'mermaid-source';
    sourceWrap.hidden = true;

    let showingSource = false;
    toggleBtn.addEventListener('click', () => {
      showingSource = !showingSource;
      stage.hidden = showingSource;
      sourceWrap.hidden = !showingSource;
      toggleBtn.textContent = showingSource ? 'Diagram' : 'Source';
    });

    function openDiagramLightbox(srcUrl) {
      if (!lightbox || !lightboxImg) return;
      lightboxImg.src = srcUrl;
      lightboxImg.alt = 'Mermaid diagram';
      if (lightboxCaption) lightboxCaption.textContent = 'Mermaid diagram';
      lightbox.showModal();
    }

    let renderGen = 0;
    card._renderMermaid = () => {
      const gen = ++renderGen;
      const theme = getActiveTheme();
      renderMermaidSvg(code, theme).then(res => {
        if (gen !== renderGen || !card.isConnected) return;
        const srcUrl = svgToDataUrl(res.svg);
        const img = document.createElement('img');
        img.className = 'mermaid-svg-img';
        img.alt = 'Mermaid diagram';
        img.width = res.width;
        img.height = res.height;
        img.src = srcUrl;
        img.addEventListener('click', () => openDiagramLightbox(srcUrl));
        stage.replaceChildren(img);
        zoomBtn.hidden = false;
        zoomBtn.onclick = () => openDiagramLightbox(srcUrl);
      }).catch(err => {
        if (gen !== renderGen || !card.isConnected) return;
        zoomBtn.hidden = true;
        const errBox = document.createElement('p');
        errBox.className = 'mermaid-error';
        errBox.textContent = `Mermaid syntax error: ${err.message}`;
        stage.replaceChildren(errBox);
        sourceWrap.hidden = false;
      });
    };

    pre.replaceWith(card);
    sourceWrap.append(pre);
    card.append(head, stage, sourceWrap);
    card._renderMermaid();
  }

  function refreshAllMermaidDiagrams() {
    for (const card of document.querySelectorAll('.mermaid-card')) {
      card._renderMermaid?.();
    }
  }

  window.matchMedia('(prefers-color-scheme: dark)').addEventListener?.('change', () => {
    if (!document.documentElement.dataset.theme) refreshAllMermaidDiagrams();
  });

  function renderKatexSafe(tex, el, displayMode) {
    if (!window.katex) {
      el.textContent = displayMode ? `$$${tex}$$` : `$${tex}$`;
      return;
    }
    try {
      window.katex.render(tex, el, {
        displayMode,
        throwOnError: true,
        strict: 'ignore',
        trust: false,
      });
    } catch (err) {
      const span = document.createElement('span');
      span.className = 'katex-error';
      span.title = err?.message || 'Invalid LaTeX expression';
      span.textContent = displayMode ? `$$${tex}$$` : `$${tex}$`;
      el.replaceChildren(span);
    }
  }

  function renderMathInTarget(target, entries) {
    if (!entries.length) return;
    const walker = document.createTreeWalker(target, NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        if (!node.data.includes('\uE000ZMATH')) return NodeFilter.FILTER_REJECT;
        if (node.parentElement?.closest('code, pre')) return NodeFilter.FILTER_REJECT;
        return NodeFilter.FILTER_ACCEPT;
      },
    });
    const textNodes = [];
    for (let n = walker.nextNode(); n; n = walker.nextNode()) textNodes.push(n);

    const mathSentinelRe = /\uE000ZMATH([ID])(\d+)\uE001/g;
    for (const node of textNodes) {
      const str = node.data;
      mathSentinelRe.lastIndex = 0;
      let match;
      let cursor = 0;
      const frag = document.createDocumentFragment();
      let singleBlockEl = null;

      while ((match = mathSentinelRe.exec(str)) !== null) {
        if (match.index > cursor) {
          frag.append(document.createTextNode(str.slice(cursor, match.index)));
        }
        const entry = entries[Number(match[2])];
        if (entry) {
          const el = document.createElement(entry.display ? 'div' : 'span');
          el.className = entry.display ? 'math-block' : 'math-inline';
          renderKatexSafe(entry.tex, el, entry.display);
          frag.append(el);
          if (entry.display && match.index === 0 && match[0].length === str.length) {
            singleBlockEl = el;
          }
        }
        cursor = match.index + match[0].length;
      }
      if (cursor < str.length) {
        frag.append(document.createTextNode(str.slice(cursor)));
      }

      // Unwrap <p> when it solely contains a display math block
      const parent = node.parentElement;
      if (singleBlockEl && parent?.tagName === 'P' && parent.childNodes.length === 1) {
        parent.replaceWith(singleBlockEl);
      } else {
        node.replaceWith(frag);
      }
    }
  }

  function renderMarkdownInto(target, rawMarkdown, opts = {}) {
    if (!window.marked || !window.DOMPurify) {
      target.textContent = rawMarkdown;
      return;
    }
    const { text: mathSafeMarkdown, entries: mathEntries } = extractMath(rawMarkdown);
    const html = parseMarkdownWithFootnotes(mathSafeMarkdown);
    const rawUrl = opts.rawUrl || target.dataset.rawUrl || location.href;
    const prefix = opts.sharePrefix || target.dataset.sharePrefix || '/';
    const raw = new URL(rawUrl, location.href);
    const rawPrefix = raw.pathname.startsWith(`/raw${prefix}`) ? `/raw${prefix}` : prefix;
    const fragment = window.DOMPurify.sanitize(html, {
      RETURN_DOM_FRAGMENT: true,
      SANITIZE_NAMED_PROPS: true,
      ALLOW_DATA_ATTR: false,
      ALLOWED_TAGS: [
        'a', 'abbr', 'b', 'blockquote', 'br', 'caption', 'cite', 'code', 'dd', 'del', 'details',
        'dfn', 'div', 'dl', 'dt', 'em', 'figcaption', 'figure', 'h1', 'h2', 'h3', 'h4', 'h5',
        'h6', 'hr', 'i', 'img', 'input', 'kbd', 'li', 'mark', 'ol', 'p', 'pre', 'q', 's',
        'samp', 'section', 'small', 'span', 'strong', 'sub', 'summary', 'sup', 'table', 'tbody',
        'td', 'tfoot', 'th', 'thead', 'time', 'tr', 'u', 'ul', 'var', 'wbr',
      ],
      ALLOWED_ATTR: [
        'align', 'alt', 'checked', 'class', 'colspan', 'disabled', 'height', 'href', 'id',
        'open', 'rowspan', 'scope', 'src', 'start', 'title', 'type', 'width',
      ],
    });

    function resolve(value) {
      try { return new URL(value, raw); } catch { return null; }
    }
    function withinShare(url) {
      return url.origin === raw.origin && url.pathname.startsWith(rawPrefix);
    }

    for (const image of fragment.querySelectorAll('img[src]')) {
      const value = image.getAttribute('src');
      const url = value.trim() && resolve(value);
      if (url && withinShare(url)) {
        image.src = url.href;
      } else if (!/^data:image\/(?:png|jpeg|gif|webp|avif|bmp|x-icon|vnd\.microsoft\.icon)[;,]/i.test(value)) {
        image.removeAttribute('src');
      }
      image.loading = 'lazy';
      image.decoding = 'async';
    }

    for (const link of fragment.querySelectorAll('a[href]')) {
      const value = link.getAttribute('href').trim();
      const url = resolve(value);
      if (value.startsWith('#')) {
        link.href = url?.hash ? `#user-content-${url.hash.slice(1)}` : '#';
      } else if (url && withinShare(url)) {
        const cleanPath = rawPrefix !== prefix ? url.pathname.slice(4) : url.pathname;
        const path = cleanPath === prefix ? prefix : cleanPath.replace(/\/+$/, '');
        const hash = url.hash ? `#user-content-${url.hash.slice(1)}` : '';
        link.href = `${path}${hash}`;
      } else if (url && /^[a-z][a-z+.-]*:/i.test(value) && ['http:', 'https:', 'mailto:'].includes(url.protocol)) {
        link.href = url.href;
        link.rel = 'noreferrer noopener';
      } else {
        link.removeAttribute('href');
      }
    }

    for (const input of fragment.querySelectorAll('input')) {
      if (input.type === 'checkbox') {
        input.disabled = true;
        input.setAttribute('aria-label', input.checked ? 'Completed task' : 'Incomplete task');
        if (input.parentElement?.matches('li')) input.parentElement.classList.add('task');
      } else {
        input.remove();
      }
    }

    for (const quote of fragment.querySelectorAll('blockquote')) {
      const paragraph = quote.firstElementChild;
      const first = paragraph?.firstChild;
      if (!paragraph?.matches('p') || first?.nodeType !== Node.TEXT_NODE) continue;
      const marker = first.data.match(/^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\](?:[ \t]*\n|[ \t]*$)/);
      if (!marker) continue;
      first.data = first.data.slice(marker[0].length);
      if (!first.data && first.nextSibling?.nodeName === 'BR') first.nextSibling.remove();
      if (!paragraph.textContent.trim() && !paragraph.children.length) paragraph.remove();
      const kind = marker[1].toLowerCase();
      const title = document.createElement('p');
      title.className = 'admonition-title';
      title.append(makeSvg(admonitionIcons[kind] || admonitionIcons.note), document.createTextNode(`${kind[0].toUpperCase()}${kind.slice(1)}`));
      quote.classList.add('admonition', `admonition-${kind}`);
      quote.prepend(title);
    }

    for (const table of fragment.querySelectorAll('table')) {
      const wrap = document.createElement('div');
      wrap.className = 'table-wrap';
      table.replaceWith(wrap);
      wrap.append(table);
    }

    target.replaceChildren(fragment);
    renderMathInTarget(target, mathEntries);

    // Highlight fenced code blocks & wrap each with a crisp language + Copy header.
    for (const pre of target.querySelectorAll('pre')) {
      const code = pre.querySelector(':scope > code');
      if (!code) continue;
      const rawText = code.textContent;
      const language = [...code.classList].find(name => name.startsWith('language-'))?.slice(9) || '';
      if (language === 'mermaid') {
        mountMermaidCard(pre, rawText);
        continue;
      }
      if (window.katex && (language === 'math' || language === 'latex' || language === 'tex')) {
        const block = document.createElement('div');
        block.className = 'math-block';
        renderKatexSafe(rawText.trim(), block, true);
        pre.replaceWith(block);
        continue;
      }
      if (window.hljs && rawText.length <= 64 * 1024 && language && window.hljs.getLanguage(language)) {
        window.hljs.highlightElement(code);
      }
      const wrapper = document.createElement('div');
      wrapper.className = 'code-block';
      const head = document.createElement('div');
      head.className = 'code-block-head';
      head.dataset.commentIgnore = '1';
      const langLabel = document.createElement('span');
      langLabel.textContent = language || 'text';
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'code-copy-btn';
      btn.textContent = 'Copy';
      btn.addEventListener('click', async () => {
        if (await copyText(rawText, 'Snippet copied')) {
          btn.textContent = 'Copied';
          setTimeout(() => { btn.textContent = 'Copy'; }, 1500);
        }
      });
      head.append(langLabel, btn);
      pre.replaceWith(wrapper);
      wrapper.append(head, pre);
    }
  }

  function renderMarkdown(target, rawMarkdown) {
    renderMarkdownInto(target, rawMarkdown);

    // Reading time (handles both CJK characters and space-delimited words).
    const rt = document.getElementById('reading-time');
    if (rt) {
      const plain = target.textContent || '';
      const cjk = (plain.match(/[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]/g) || []).length;
      const latin = plain.replace(/[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]/g, ' ').trim().split(/\s+/).filter(Boolean).length;
      const mins = Math.max(1, Math.round(cjk / 350 + latin / 220));
      rt.textContent = `~${mins} min read`;
      rt.hidden = false;
    }

    // Heading anchor links & Sticky TOC.
    const usedSlugs = new Map();
    const tocItems = [];
    for (const h of target.querySelectorAll('h1, h2, h3, h4')) {
      const headingText = h.textContent.trim();
      if (!headingText) continue;
      if (!h.id) {
        const base = slugify(headingText);
        const count = usedSlugs.get(base) || 0;
        usedSlugs.set(base, count + 1);
        h.id = `user-content-${count === 0 ? base : `${base}-${count}`}`;
      }
      const level = Number(h.tagName.slice(1));
      if (level <= 3) tocItems.push({ id: h.id, text: headingText, level, el: h });

      const anchor = document.createElement('a');
      anchor.className = 'heading-anchor';
      anchor.dataset.commentIgnore = '1';
      anchor.href = `#${h.id}`;
      anchor.setAttribute('aria-label', `Copy link to ${headingText}`);
      anchor.textContent = '#';
      anchor.addEventListener('click', event => {
        event.preventDefault();
        const url = new URL(location.href);
        url.hash = h.id;
        history.replaceState(null, '', `#${h.id}`);
        copyText(url.href, 'Section link copied');
      });
      h.append(anchor);
    }

    const tocList = document.getElementById('toc-list');
    const tocEmpty = document.getElementById('toc-empty');
    const tocMobileSlot = document.getElementById('toc-mobile-slot');
    if (tocList && tocItems.length >= 2) {
      const minLevel = Math.min(...tocItems.map(item => item.level));
      const linkMap = new Map();
      const mobileNav = document.createElement('nav');

      for (const item of tocItems) {
        const norm = Math.min(3, Math.max(1, item.level - minLevel + 1));
        const a = document.createElement('a');
        a.className = 'toc-link';
        a.href = `#${item.id}`;
        a.dataset.level = String(norm);
        a.textContent = item.text;
        tocList.append(a);
        linkMap.set(item.id, a);

        const ma = a.cloneNode(true);
        mobileNav.append(ma);
      }

      if (tocMobileSlot && tocItems.length >= 3) {
        const details = document.createElement('details');
        details.className = 'toc-mobile';
        const summary = document.createElement('summary');
        summary.textContent = `On this page (${tocItems.length})`;
        details.append(summary, mobileNav);
        tocMobileSlot.replaceChildren(details);
      }

      let activeId = tocItems[0].id;
      function setActive(id) {
        activeId = id;
        for (const [k, link] of linkMap) {
          link.classList.toggle('is-active', k === id);
        }
      }
      setActive(activeId);

      const observer = new IntersectionObserver(entries => {
        const visible = entries.filter(e => e.isIntersecting).sort((a, b) => a.boundingClientRect.top - b.boundingClientRect.top);
        if (visible.length > 0) setActive(visible[0].target.id);
      }, { rootMargin: '-12% 0px -74% 0px', threshold: 0 });

      for (const item of tocItems) observer.observe(item.el);
    } else if (tocEmpty) {
      tocEmpty.hidden = false;
    }

    // Expose shared toast/copy helpers for comments.js and signal DOM ready.
    window.__zshareUI = { showToast, copyText };
    document.dispatchEvent(new CustomEvent('zshare:markdown-ready', { detail: { article: target } }));

    // Lightbox for Markdown images.
    if (lightbox && lightboxImg) {
      for (const img of target.querySelectorAll('img[src]')) {
        img.addEventListener('click', () => {
          lightboxImg.src = img.currentSrc || img.src;
          lightboxImg.alt = img.alt || '';
          if (lightboxCaption) lightboxCaption.textContent = img.alt || '';
          lightbox.showModal();
        });
      }
    }

    // Deep hash navigation.
    if (location.hash) {
      try {
        const id = decodeURIComponent(location.hash.slice(1));
        (document.getElementById(id) ?? document.getElementById(`user-content-${id}`))?.scrollIntoView();
      } catch (err) {
        if (!(err instanceof URIError)) throw err;
      }
    }
  }

  // ---------- CSV / TSV Interactive Table Workbench ----------
  const csvStage = document.getElementById('csv-stage');
  const csvInput = document.getElementById('csv-input');
  const csvFilter = document.getElementById('csv-filter');
  const csvStats = document.getElementById('csv-stats');
  const csvWrapBtn = document.getElementById('csv-wrap');
  const csvCopyBtn = document.getElementById('csv-copy');
  const csvFoot = document.getElementById('csv-foot');

  function parseDelimited(rawText, delim) {
    const text = rawText.charCodeAt(0) === 0xfeff ? rawText.slice(1) : rawText;
    const rows = [];
    let row = [];
    let field = '';
    let inQuotes = false;

    for (let i = 0; i < text.length; i++) {
      const ch = text[i];
      if (inQuotes) {
        if (ch === '"') {
          if (text[i + 1] === '"') {
            field += '"';
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          field += ch;
        }
      } else if (ch === '"' && field.length === 0) {
        inQuotes = true;
      } else if (ch === delim) {
        row.push(field);
        field = '';
      } else if (ch === '\r' || ch === '\n') {
        if (ch === '\r' && text[i + 1] === '\n') i++;
        row.push(field);
        rows.push(row);
        row = [];
        field = '';
      } else {
        field += ch;
      }
    }
    if (field.length > 0 || row.length > 0) {
      row.push(field);
      rows.push(row);
    }
    while (rows.length > 0 && rows[rows.length - 1].length === 1 && rows[rows.length - 1][0] === '') {
      rows.pop();
    }
    return rows;
  }

  function parseNumericValue(cell) {
    const s = cell.trim();
    if (!s) return null;
    const stripped = s.replace(/^[+$€£¥]/, '').replace(/%$/, '');
    const normalized = /^-?\d{1,3}(?:,\d{3})+(?:\.\d+)?$/.test(stripped)
      ? stripped.replace(/,/g, '')
      : stripped;
    if (!/^-?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?$/.test(normalized)) return null;
    const n = Number(normalized);
    return Number.isFinite(n) ? n : null;
  }

  function serializeDelimited(rows, delim) {
    const needsQuote = val => val.includes(delim) || val.includes('"') || val.includes('\n') || val.includes('\r');
    const encodeCell = val => {
      const s = String(val ?? '');
      return needsQuote(s) ? `"${s.replace(/"/g, '""')}"` : s;
    };
    return rows.map(r => r.map(encodeCell).join(delim)).join('\n') + (rows.length ? '\n' : '');
  }

  function detectDelimiter(rawText, defaultDelim) {
    let delim = defaultDelim === 'tab' ? '\t' : ',';
    if (delim === ',') {
      const firstLine = rawText.split(/\r?\n/, 1)[0] || '';
      if (!firstLine.includes(',')) {
        if (firstLine.includes('\t')) delim = '\t';
        else if (firstLine.includes(';')) delim = ';';
      }
    }
    return delim;
  }

  if (csvStage && csvInput) {
    const rawCsv = csvInput.value;
    const delim = detectDelimiter(rawCsv, csvStage.dataset.delim);

    const parsed = parseDelimited(rawCsv, delim);
    if (parsed.length === 0) {
      const empty = document.createElement('p');
      empty.className = 'notice-inline';
      empty.textContent = 'This file is empty.';
      csvStage.replaceChildren(empty);
      if (csvStats) csvStats.textContent = '0 rows';
    } else {
      const colCount = parsed.reduce((max, r) => Math.max(max, r.length), 0);
      const headers = Array.from({ length: colCount }, (_, i) => (parsed[0][i] ?? '').trim() || `Column ${i + 1}`);
      const allRows = parsed.slice(1).map((r, idx) => ({
        idx: idx + 1,
        cells: Array.from({ length: colCount }, (_, i) => r[i] ?? ''),
      }));

      // Detect numeric columns from up to first 200 non-empty rows.
      const isNumericCol = Array.from({ length: colCount }, (_, col) => {
        let nonEmpty = 0;
        let numeric = 0;
        const limit = Math.min(allRows.length, 200);
        for (let i = 0; i < limit; i++) {
          const v = allRows[i].cells[col].trim();
          if (!v) continue;
          nonEmpty++;
          if (parseNumericValue(v) !== null) numeric++;
        }
        return nonEmpty > 0 && numeric / nonEmpty >= 0.85;
      });

      const PAGE_SIZE = 400;
      let sortCol = -1;
      let sortDir = 0; // 0 = none, 1 = asc, -1 = desc
      let query = '';
      let visibleLimit = PAGE_SIZE;
      let currentRows = allRows;

      const table = document.createElement('table');
      table.className = 'csv-table';
      const thead = document.createElement('thead');
      const headRow = document.createElement('tr');
      const numTh = document.createElement('th');
      numTh.className = 'csv-row-num';
      numTh.scope = 'col';
      numTh.textContent = '#';
      headRow.append(numTh);

      const sortButtons = headers.map((label, col) => {
        const th = document.createElement('th');
        th.scope = 'col';
        if (isNumericCol[col]) th.classList.add('csv-num');
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.className = 'csv-sort-btn';
        const txt = document.createElement('span');
        txt.textContent = label;
        const ind = document.createElement('span');
        ind.className = 'csv-sort-ind';
        ind.setAttribute('aria-hidden', 'true');
        btn.append(txt, ind);
        btn.addEventListener('click', () => {
          if (sortCol !== col) {
            sortCol = col;
            sortDir = 1;
          } else if (sortDir === 1) {
            sortDir = -1;
          } else {
            sortCol = -1;
            sortDir = 0;
          }
          visibleLimit = PAGE_SIZE;
          refreshCsv();
        });
        th.append(btn);
        headRow.append(th);
        return { th, ind };
      });
      thead.append(headRow);

      const tbody = document.createElement('tbody');
      table.append(thead, tbody);
      csvStage.replaceChildren(table);

      function computeRows() {
        let rows = allRows;
        if (query) {
          rows = rows.filter(r => r.cells.some(c => c.toLowerCase().includes(query)));
        }
        if (sortCol >= 0 && sortDir !== 0) {
          const numeric = isNumericCol[sortCol];
          rows = [...rows].sort((a, b) => {
            const av = a.cells[sortCol];
            const bv = b.cells[sortCol];
            const aEmpty = av.trim() === '';
            const bEmpty = bv.trim() === '';
            if (aEmpty && bEmpty) return a.idx - b.idx;
            if (aEmpty) return 1;
            if (bEmpty) return -1;
            if (numeric) {
              const an = parseNumericValue(av);
              const bn = parseNumericValue(bv);
              if (an !== null && bn !== null && an !== bn) return (an - bn) * sortDir;
            }
            const cmp = av.localeCompare(bv, undefined, { numeric: true, sensitivity: 'base' });
            return cmp !== 0 ? cmp * sortDir : a.idx - b.idx;
          });
        }
        return rows;
      }

      function renderFooter(total) {
        if (!csvFoot) return;
        if (total <= visibleLimit) {
          csvFoot.hidden = true;
          csvFoot.replaceChildren();
          return;
        }
        csvFoot.hidden = false;
        const info = document.createElement('span');
        info.className = 'meta-item';
        info.textContent = `Showing ${visibleLimit.toLocaleString()} of ${total.toLocaleString()} rows`;
        const actions = document.createElement('div');
        actions.className = 'csv-foot-actions';

        const moreBtn = document.createElement('button');
        moreBtn.type = 'button';
        moreBtn.className = 'tool-btn';
        moreBtn.textContent = `Load ${Math.min(PAGE_SIZE, total - visibleLimit)} more`;
        moreBtn.addEventListener('click', () => {
          visibleLimit += PAGE_SIZE;
          renderCsvBody();
        });

        const allBtn = document.createElement('button');
        allBtn.type = 'button';
        allBtn.className = 'tool-btn';
        allBtn.textContent = 'Show all';
        allBtn.addEventListener('click', () => {
          visibleLimit = total;
          renderCsvBody();
        });

        actions.append(moreBtn, allBtn);
        csvFoot.replaceChildren(info, actions);
      }

      function renderCsvBody() {
        const frag = document.createDocumentFragment();
        const slice = currentRows.slice(0, visibleLimit);
        if (slice.length === 0) {
          const tr = document.createElement('tr');
          const td = document.createElement('td');
          td.colSpan = colCount + 1;
          td.className = 'csv-empty-cell';
          td.textContent = query ? 'No matching rows.' : 'No data rows.';
          tr.append(td);
          frag.append(tr);
        } else {
          for (const r of slice) {
            const tr = document.createElement('tr');
            const numTd = document.createElement('td');
            numTd.className = 'csv-row-num';
            numTd.textContent = String(r.idx);
            tr.append(numTd);
            for (let c = 0; c < colCount; c++) {
              const td = document.createElement('td');
              const val = r.cells[c];
              if (isNumericCol[c]) td.className = 'csv-num';
              td.textContent = val;
              if (val.length > 48) td.title = val;
              tr.append(td);
            }
            frag.append(tr);
          }
        }
        tbody.replaceChildren(frag);
        renderFooter(currentRows.length);
      }

      function refreshCsv() {
        currentRows = computeRows();
        for (let i = 0; i < sortButtons.length; i++) {
          const { th, ind } = sortButtons[i];
          if (i === sortCol && sortDir !== 0) {
            th.setAttribute('aria-sort', sortDir === 1 ? 'ascending' : 'descending');
            ind.textContent = sortDir === 1 ? '↑' : '↓';
          } else {
            th.removeAttribute('aria-sort');
            ind.textContent = '';
          }
        }
        if (csvStats) {
          const rowText = query
            ? `${currentRows.length.toLocaleString()} / ${allRows.length.toLocaleString()} rows`
            : `${allRows.length.toLocaleString()} ${allRows.length === 1 ? 'row' : 'rows'}`;
          csvStats.textContent = `${rowText} · ${colCount} ${colCount === 1 ? 'col' : 'cols'}`;
        }
        renderCsvBody();
      }

      csvFilter?.addEventListener('input', () => {
        query = csvFilter.value.trim().toLowerCase();
        visibleLimit = PAGE_SIZE;
        refreshCsv();
      });

      csvWrapBtn?.addEventListener('click', () => {
        const next = !csvStage.classList.contains('is-wrap');
        csvStage.classList.toggle('is-wrap', next);
        csvWrapBtn.setAttribute('aria-pressed', String(next));
      });

      csvCopyBtn?.addEventListener('click', () => {
        const escapeTsv = v => String(v).replace(/\t/g, ' ').replace(/\r?\n/g, ' ');
        const lines = [headers.map(escapeTsv).join('\t')];
        for (const r of currentRows) lines.push(r.cells.map(escapeTsv).join('\t'));
        copyText(lines.join('\n'), `Copied ${currentRows.length} rows as TSV`);
      });

      refreshCsv();
    }
  }

  window.__zshareView = {
    rawSourceText,
    renderMarkdownInto,
    parseDelimited,
    serializeDelimited,
    detectDelimiter,
    parseNumericValue,
  };

  // ---------- Keyboard Shortcuts ----------
  document.addEventListener('keydown', event => {
    if (event.metaKey || event.ctrlKey || event.altKey) return;
    const tag = event.target?.tagName;
    if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || event.target?.isContentEditable) {
      if (event.key === 'Escape') event.target.blur();
      return;
    }

    if (event.key === 'Escape') {
      if (root.dataset.zen === '1') setZen(false);
      return;
    }
    if ((event.key === '[' || event.key === 'b') && sidebar) {
      event.preventDefault();
      sidebar.togglePopover();
    } else if (event.key === 'e' && window.__zshareEditor?.isEditable) {
      event.preventDefault();
      window.__zshareEditor.open();
    } else if (event.key === 't') {
      event.preventDefault();
      handleThemeToggle();
    } else if (event.key === 'c') {
      event.preventDefault();
      copyText(location.href, 'Link copied');
    } else if (event.key === 'w') {
      if (document.body.classList.contains('diff-view')) return;
      if (source) {
        event.preventDefault();
        document.getElementById('wrap-source')?.click();
      } else if (wideBtn) {
        event.preventDefault();
        wideBtn.click();
      }
    } else if (event.key === 'f' && zenBtn) {
      event.preventDefault();
      zenBtn.click();
    } else if (event.key === '/' && (dirFilter || csvFilter)) {
      event.preventDefault();
      (dirFilter || csvFilter).focus();
    } else if (event.key === '?' && shortcutsDialog) {
      event.preventDefault();
      if (shortcutsDialog.open) shortcutsDialog.close();
      else shortcutsDialog.showModal();
    }
  });
})();
