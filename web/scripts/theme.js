(() => {
  'use strict';

  const THEME_KEY = 'zshare-theme';
  const SIZE_KEY = 'zshare-size';
  const WIDE_KEY = 'zshare-wide';
  const root = document.documentElement;

  function read(key) {
    try {
      return localStorage.getItem(key);
    } catch {
      return null;
    }
  }

  function write(key, value) {
    try {
      if (value == null) localStorage.removeItem(key);
      else localStorage.setItem(key, value);
    } catch {}
  }

  function effectiveTheme(mode) {
    if (mode === 'light' || mode === 'dark') return mode;
    return matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
  }

  function syncHighlight(mode) {
    const light = document.getElementById('hljs-light');
    const dark = document.getElementById('hljs-dark');
    if (!light || !dark) return;
    if (mode === 'light') {
      light.media = 'all';
      dark.media = 'not all';
    } else if (mode === 'dark') {
      light.media = 'not all';
      dark.media = 'all';
    } else {
      light.media = '(prefers-color-scheme: light)';
      dark.media = '(prefers-color-scheme: dark)';
    }
  }

  function applyTheme(mode) {
    const valid = mode === 'light' || mode === 'dark' ? mode : 'auto';
    if (valid === 'auto') delete root.dataset.theme;
    else root.dataset.theme = valid;
    root.dataset.resolvedTheme = effectiveTheme(valid);
    syncHighlight(valid);
    return valid;
  }

  function applySize(size) {
    const valid = size === 'sm' || size === 'lg' ? size : 'md';
    root.dataset.size = valid;
    return valid;
  }

  function applyWide(wide) {
    if (wide) root.dataset.wide = '1';
    else delete root.dataset.wide;
    return !!wide;
  }

  const initialTheme = applyTheme(read(THEME_KEY));
  applySize(read(SIZE_KEY));
  applyWide(read(WIDE_KEY) === '1');

  // Re-sync highlight stylesheets once parsed if head links appear after this script.
  document.addEventListener('DOMContentLoaded', () => syncHighlight(read(THEME_KEY) || initialTheme));
  matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => {
    const mode = read(THEME_KEY) || 'auto';
    if (mode === 'auto') root.dataset.resolvedTheme = effectiveTheme('auto');
  });

  window.__zsharePrefs = {
    getTheme: () => read(THEME_KEY) || 'auto',
    resolvedTheme: () => effectiveTheme(read(THEME_KEY) || 'auto'),
    setTheme(mode) {
      const valid = applyTheme(mode);
      write(THEME_KEY, valid === 'auto' ? null : valid);
      return valid;
    },
    toggleTheme() {
      const next = effectiveTheme(read(THEME_KEY) || 'auto') === 'dark' ? 'light' : 'dark';
      return this.setTheme(next);
    },
    getSize: () => root.dataset.size || 'md',
    cycleSize() {
      const order = ['sm', 'md', 'lg'];
      const cur = order.indexOf(root.dataset.size || 'md');
      const next = order[(cur + 1) % order.length];
      applySize(next);
      write(SIZE_KEY, next === 'md' ? null : next);
      return next;
    },
    stepSize(delta) {
      const order = ['sm', 'md', 'lg'];
      const cur = Math.max(0, order.indexOf(root.dataset.size || 'md'));
      const next = order[Math.min(order.length - 1, Math.max(0, cur + delta))];
      applySize(next);
      write(SIZE_KEY, next === 'md' ? null : next);
      return next;
    },
    isWide: () => root.dataset.wide === '1',
    toggleWide() {
      const next = !this.isWide();
      applyWide(next);
      write(WIDE_KEY, next ? '1' : null);
      return next;
    },
  };
})();
