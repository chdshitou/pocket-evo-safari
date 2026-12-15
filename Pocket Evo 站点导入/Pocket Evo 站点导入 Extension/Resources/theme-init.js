(() => {
  try {
    const saved = localStorage.getItem('pocketEvo.theme');
    const mode = saved === 'light' || saved === 'dark' ? saved : 'system';
    const systemDark = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
    document.documentElement.dataset.theme = mode === 'system' ? (systemDark ? 'dark' : 'light') : mode;
    document.documentElement.dataset.themeMode = mode;
  } catch {
    /* ignore */
  }
})();
