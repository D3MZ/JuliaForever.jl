export function themes(pick, save) {
  const root = document.documentElement;
  const meta = document.querySelector('meta[name=theme-color]');
  const options = document.querySelector('#theme-select').options;
  let committed = root.dataset.theme, previewing = false;

  function syncFrame(frame) {
    const style = getComputedStyle(root);
    frame.contentWindow?.postMessage({ jfViewTheme: {
      background: style.getPropertyValue('--bg').trim(),
      text: style.getPropertyValue('--text').trim(),
      scheme: style.colorScheme,
    } }, '*');
  }

  function paint(theme) {
    if (root.dataset.theme === theme) return;
    root.dataset.theme = theme;
    root.dispatchEvent(new Event('themechange'));
    meta.content = getComputedStyle(root).getPropertyValue('--bg').trim();
    document.querySelectorAll('iframe.agent-view').forEach(syncFrame);
  }

  document.addEventListener('load', event => {
    if (event.target.matches?.('iframe.agent-view')) syncFrame(event.target);
  }, true);

  function restore() {
    previewing = false;
    paint(committed);
  }

  return {
    show() {
      const items = Array.from(options, option => ({
        name: option.label, description: option.parentElement.label, value: option.value, checked: option.value === committed,
      }));
      previewing = true;
      return pick('Theme', { items, preview: paint, cancel: restore, accept: theme => save(theme).finally(restore) });
    },
    sync(theme) {
      committed = theme;
      if (!previewing) paint(theme);
    },
  };
}
