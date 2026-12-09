export function themes(open, save, notify, deviceOnly) {
  const root = document.documentElement;
  const meta = document.querySelector('meta[name=theme-color]');
  const dialog = document.querySelector('#themes-dialog');
  const choice = dialog.querySelector('#theme-select');
  const apply = dialog.querySelector('button[type=submit]');
  const key = 'juliaforever.theme';
  const saved = deviceOnly ? localStorage.getItem(key) : null;
  let override = [...choice.options].some(option => option.value === saved) ? saved : '';
  let committed = root.dataset.theme;
  const active = () => override || committed;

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
    meta.content = getComputedStyle(root).getPropertyValue('--bg').trim();
    document.querySelectorAll('iframe.agent-view').forEach(syncFrame);
  }

  document.addEventListener('load', event => {
    if (event.target.matches?.('iframe.agent-view')) syncFrame(event.target);
  }, true);

  paint(active());
  choice.addEventListener('input', () => paint(choice.value || committed));
  dialog.addEventListener('close', () => { if (!dialog.open) paint(active()); });
  dialog.querySelector('#close-themes').onclick = () => dialog.close();
  dialog.querySelector('form').onsubmit = async event => {
    event.preventDefault();
    apply.disabled = true;
    try {
      if (deviceOnly) {
        localStorage.setItem(key, choice.value);
        override = choice.value;
      } else await save(choice.value);
      dialog.close();
    } catch (error) { notify(error.message, true); }
    finally { apply.disabled = false; }
  };

  return {
    show() {
      choice.value = deviceOnly ? override : committed;
      open(dialog);
      choice.focus();
    },
    sync(theme) {
      committed = theme;
      if (!dialog.open) paint(active());
    },
  };
}
