export function themes(open, save, notify) {
  const root = document.documentElement;
  const meta = document.querySelector('meta[name=theme-color]');
  const dialog = document.querySelector('#themes-dialog');
  const choice = dialog.querySelector('#theme-select');
  const apply = dialog.querySelector('button[type=submit]');
  let committed = root.dataset.theme;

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

  choice.addEventListener('input', () => paint(choice.value));
  dialog.addEventListener('close', () => { if (!dialog.open) paint(committed); });
  dialog.querySelector('#close-themes').onclick = () => dialog.close();
  dialog.querySelector('form').onsubmit = async event => {
    event.preventDefault();
    apply.disabled = true;
    try {
      await save(choice.value);
      dialog.close();
    } catch (error) { notify(error.message, true); }
    finally { apply.disabled = false; }
  };

  return {
    show() {
      choice.value = committed;
      open(dialog);
      choice.focus();
    },
    sync(theme) {
      committed = theme;
      if (!dialog.open) paint(committed);
    },
  };
}
