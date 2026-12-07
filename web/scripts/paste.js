(() => {
  'use strict';

  const prefs = window.__zsharePrefs;
  const form = document.getElementById('paste');
  const status = document.getElementById('paste-status');
  const button = document.getElementById('publish-btn');
  const textarea = form.elements.content;
  const nameInput = form.elements.name;
  const formatSelect = form.elements.format;
  const entryInput = form.elements.entry;
  const languageField = document.getElementById('language-field');
  const entryField = document.getElementById('entry-field');
  const writePane = document.getElementById('write-pane');
  const uploadPane = document.getElementById('upload-pane');
  const modeWriteBtn = document.getElementById('mode-write');
  const modeUploadBtn = document.getElementById('mode-upload');
  const editorCard = document.getElementById('editor-card');
  const editorMetrics = document.getElementById('editor-metrics');
  const detectBadge = document.getElementById('detect-badge');
  const fileInput = document.getElementById('file-input');
  const selectedFileBox = document.getElementById('selected-file');
  const selectedFileName = document.getElementById('selected-file-name');
  const selectedFileMeta = document.getElementById('selected-file-meta');
  const clearFileBtn = document.getElementById('clear-file');
  const dropOverlay = document.getElementById('drop-overlay');
  const toastEl = document.getElementById('toast');

  const MAX_TEXT = 2 * 1024 * 1024;
  const MAX_WIRE = 128 * 1024 * 1024;
  const SECRET_KEY = 'zshare-client-secret';

  function getClientSecret() {
    try {
      let s = localStorage.getItem(SECRET_KEY) || '';
      if (s.length >= 32) return s;
      const bytes = new Uint8Array(24);
      crypto.getRandomValues(bytes);
      s = [...bytes].map(b => b.toString(16).padStart(2, '0')).join('');
      localStorage.setItem(SECRET_KEY, s);
      return s;
    } catch {
      return '';
    }
  }

  let mode = 'write';
  let chosenFile = null;
  let manualFormat = false;
  let toastTimer = null;

  form.hidden = false;
  if (matchMedia('(pointer: fine)').matches) textarea.focus();

  function showToast(message) {
    if (!toastEl) return;
    toastEl.textContent = message;
    toastEl.classList.add('is-visible');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toastEl.classList.remove('is-visible'), 2000);
  }

  document.getElementById('theme-toggle')?.addEventListener('click', () => {
    if (!prefs) return;
    const next = prefs.toggleTheme();
    showToast(next === 'dark' ? 'Dark warm charcoal theme' : 'Warm white paper theme');
  });

  function formatBytes(bytes) {
    if (bytes < 1024) return `${bytes} B`;
    if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KiB`;
    return `${(bytes / (1024 * 1024)).toFixed(1)} MiB`;
  }

  function uploadKind(filename) {
    const lower = filename.toLowerCase();
    if (lower.endsWith('.tar.gz') || lower.endsWith('.tgz')) return { mime: 'application/gzip', archive: true, label: 'TAR.GZ archive' };
    if (lower.endsWith('.tar')) return { mime: 'application/x-tar', archive: true, label: 'TAR archive' };
    if (lower.endsWith('.zip')) return { mime: 'application/zip', archive: true, label: 'ZIP archive' };
    return { mime: 'application/octet-stream', archive: false, label: 'Single file' };
  }

  function setStatus(message, isError = false) {
    status.hidden = !message;
    status.textContent = message || '';
    status.classList.toggle('is-error', !!isError);
  }

  function setMode(next) {
    mode = next;
    const isUpload = mode === 'upload';
    writePane.hidden = isUpload;
    uploadPane.hidden = !isUpload;
    modeWriteBtn.setAttribute('aria-selected', String(!isUpload));
    modeUploadBtn.setAttribute('aria-selected', String(isUpload));
    if (isUpload) {
      modeWriteBtn.removeAttribute('aria-current');
      modeUploadBtn.setAttribute('aria-current', 'page');
    } else {
      modeUploadBtn.removeAttribute('aria-current');
      modeWriteBtn.setAttribute('aria-current', 'page');
    }
    languageField.hidden = isUpload;
    entryField.hidden = !(isUpload && chosenFile && uploadKind(chosenFile.name).archive);
    detectBadge.hidden = isUpload || !detectBadge.textContent;
    updateMetrics();
    if (!isUpload) textarea.focus();
  }

  modeWriteBtn.addEventListener('click', () => setMode('write'));
  modeUploadBtn.addEventListener('click', () => setMode('upload'));

  function updateMetrics() {
    if (mode === 'upload') {
      editorMetrics.textContent = chosenFile ? `${formatBytes(chosenFile.size)} / 128 MiB` : 'No file selected';
      return;
    }
    const text = textarea.value;
    const lines = text.length === 0 ? 0 : text.split('\n').length;
    const bytes = new TextEncoder().encode(text).length;
    editorMetrics.textContent = `${lines} ${lines === 1 ? 'line' : 'lines'} · ${formatBytes(bytes)}`;
  }

  function detectFormat(text) {
    const trimmed = text.trim();
    if (trimmed.length < 12) return null;
    if (/^<!doctype\s+html|^<html[\s>]/i.test(trimmed)) return { value: 'paste.html', label: 'Auto: HTML' };
    if ((trimmed.startsWith('{') && trimmed.endsWith('}')) || (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
      try {
        JSON.parse(trimmed);
        return { value: 'paste.json', label: 'Auto: JSON' };
      } catch {}
    }
    if (/^diff --git |^--- .+\n\+\+\+ /m.test(trimmed)) return { value: 'paste.diff', label: 'Auto: Diff' };
    if (/^#!\s*\/(?:usr\/bin\/env\s+)?(?:ba|z|da)?sh\b/.test(trimmed)) return { value: 'paste.sh', label: 'Auto: Shell' };
    if (/^\s*const\s+std\s*=\s*@import\("std"\)/m.test(trimmed)) return { value: 'paste.zig', label: 'Auto: Zig' };
    if (/^package\s+\w+\n[\s\S]*\bfunc\s+/m.test(trimmed)) return { value: 'paste.go', label: 'Auto: Go' };
    if (/^\s*(?:SELECT|INSERT|UPDATE|DELETE|CREATE\s+TABLE|WITH)\b[\s\S]*\bFROM\b/im.test(trimmed)) return { value: 'paste.sql', label: 'Auto: SQL' };
    if (/^#{1,3}\s+\S/m.test(trimmed) && (/\n```|\n[-*]\s+\S|\n\|.+\|/.test(trimmed) || /^#{1,2}\s+\S/m.test(trimmed))) {
      return { value: 'paste.md', label: 'Auto: Markdown' };
    }
    const sampleLines = trimmed.split(/\r?\n/).filter(l => l.trim().length > 0).slice(0, 6);
    if (sampleLines.length >= 3) {
      const tabCounts = sampleLines.map(l => (l.match(/\t/g) || []).length);
      if (tabCounts[0] >= 2 && tabCounts.every(n => n === tabCounts[0])) {
        return { value: 'paste.tsv', label: 'Auto: TSV' };
      }
      const commaCounts = sampleLines.map(l => (l.match(/,/g) || []).length);
      if (commaCounts[0] >= 2 && commaCounts.every(n => n === commaCounts[0]) && !/[;{}()]/.test(sampleLines[0])) {
        return { value: 'paste.csv', label: 'Auto: CSV' };
      }
    }
    return null;
  }

  formatSelect.addEventListener('change', () => {
    manualFormat = true;
    detectBadge.hidden = true;
    detectBadge.textContent = '';
  });

  textarea.addEventListener('input', () => {
    updateMetrics();
    if (!manualFormat && textarea.value.length > 0) {
      const detected = detectFormat(textarea.value);
      if (detected) {
        formatSelect.value = detected.value;
        detectBadge.textContent = detected.label;
        detectBadge.hidden = false;
      }
    }
  });

  // Tab / Shift+Tab indentation inside textarea.
  textarea.addEventListener('keydown', event => {
    if (event.key !== 'Tab' || event.ctrlKey || event.metaKey || event.altKey) return;
    event.preventDefault();
    const start = textarea.selectionStart;
    const end = textarea.selectionEnd;
    const val = textarea.value;
    if (event.shiftKey) {
      const lineStart = val.lastIndexOf('\n', start - 1) + 1;
      if (val.slice(lineStart, lineStart + 2) === '  ') {
        textarea.value = val.slice(0, lineStart) + val.slice(lineStart + 2);
        textarea.selectionStart = Math.max(lineStart, start - 2);
        textarea.selectionEnd = Math.max(lineStart, end - 2);
      }
    } else {
      textarea.value = val.slice(0, start) + '  ' + val.slice(end);
      textarea.selectionStart = textarea.selectionEnd = start + 2;
    }
    updateMetrics();
  });

  function selectFile(file) {
    if (!file) return;
    chosenFile = file;
    const info = uploadKind(file.name);
    selectedFileName.textContent = file.name;
    selectedFileMeta.textContent = `${info.label} · ${formatBytes(file.size)}`;
    selectedFileBox.hidden = false;
    if (!nameInput.value.trim()) {
      nameInput.value = file.name.replace(/\.(?:tar\.gz|tgz|tar|zip|md|markdown|txt|html)$/i, '') || file.name;
    }
    setMode('upload');
    setStatus('');
  }

  fileInput.addEventListener('change', () => {
    if (fileInput.files?.[0]) selectFile(fileInput.files[0]);
  });

  clearFileBtn.addEventListener('click', () => {
    chosenFile = null;
    fileInput.value = '';
    selectedFileBox.hidden = true;
    entryField.hidden = true;
    updateMetrics();
  });

  // Global drag-and-drop file upload.
  let dragDepth = 0;
  window.addEventListener('dragenter', event => {
    if (!event.dataTransfer?.types?.includes('Files')) return;
    event.preventDefault();
    dragDepth++;
    dropOverlay.hidden = false;
    editorCard.classList.add('is-dragging');
  });
  window.addEventListener('dragover', event => {
    if (!event.dataTransfer?.types?.includes('Files')) return;
    event.preventDefault();
  });
  window.addEventListener('dragleave', event => {
    if (!event.dataTransfer?.types?.includes('Files')) return;
    dragDepth = Math.max(0, dragDepth - 1);
    if (dragDepth === 0) {
      dropOverlay.hidden = true;
      editorCard.classList.remove('is-dragging');
    }
  });
  window.addEventListener('drop', event => {
    if (!event.dataTransfer?.files?.length) return;
    event.preventDefault();
    dragDepth = 0;
    dropOverlay.hidden = true;
    editorCard.classList.remove('is-dragging');
    selectFile(event.dataTransfer.files[0]);
  });

  form.addEventListener('keydown', event => {
    if (event.key === 'Enter' && (event.ctrlKey || event.metaKey) && !event.isComposing) {
      event.preventDefault();
      if (!button.disabled) form.requestSubmit();
    }
  });

  form.addEventListener('submit', async event => {
    event.preventDefault();
    if (button.disabled) return;
    const fields = new FormData(form);
    const shareName = (fields.get('name') || '').trim() || 'Untitled';
    const expiresIn = fields.get('expires-in') ?? '0';
    const ownerOnly = fields.get('owner-only') === '1';

    let body;
    const headers = {
      'X-Zshare-Name': encodeURIComponent(shareName),
      'X-Zshare-Expires-In': expiresIn,
    };
    if (ownerOnly) {
      headers['X-Zshare-Edit-Policy'] = 'owner';
      const secret = getClientSecret();
      if (secret) headers['X-Zshare-Client-Secret'] = secret;
    }

    if (mode === 'upload') {
      if (!chosenFile) {
        setStatus('Choose or drop a file first.', true);
        return;
      }
      if (chosenFile.size > MAX_WIRE) {
        setStatus('This file exceeds the 128 MiB upload limit.', true);
        return;
      }
      const kind = uploadKind(chosenFile.name);
      headers['Content-Type'] = kind.mime;
      if (!kind.archive) {
        headers['X-Zshare-Filename'] = encodeURIComponent(chosenFile.name);
      } else {
        const entry = (entryInput.value || '').trim();
        if (entry) headers['X-Zshare-Entry'] = encodeURIComponent(entry).replaceAll('%2F', '/');
      }
      body = chosenFile;
    } else {
      const content = fields.get('content') || '';
      if (!content.trim()) {
        setStatus('Paste or type some content before publishing.', true);
        textarea.focus();
        return;
      }
      body = new Blob([content], { type: 'application/octet-stream' });
      if (body.size > MAX_TEXT) {
        setStatus('This paste exceeds 2 MiB. Switch to Upload file or use the CLI for larger files.', true);
        return;
      }
      headers['Content-Type'] = 'application/octet-stream';
      headers['X-Zshare-Filename'] = encodeURIComponent(fields.get('format'));
    }

    button.disabled = true;
    setStatus('Publishing…');
    try {
      const response = await fetch('/api/v1/shares', {
        method: 'POST',
        mode: 'same-origin',
        redirect: 'error',
        headers,
        body,
      });
      if (response.status !== 201) {
        const problem = await response.json().catch(() => null);
        throw new Error(problem?.error || `Publish failed (HTTP ${response.status})`);
      }
      const result = await response.json();
      const entry = new URL(result.entry_url);
      if (entry.origin !== location.origin) throw new Error('Unexpected share URL');
      location.assign(entry.href);
    } catch (error) {
      setStatus(error.message, true);
      button.disabled = false;
    }
  });
})();
