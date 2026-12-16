export function accounts(request, pick, open, notify, refresh) {
  const dialog = document.querySelector('#login-dialog');
  const form = dialog.querySelector('form'), field = form.querySelector('input');
  const link = dialog.querySelector('a'), code = dialog.querySelector('code');
  const detail = dialog.querySelector('p'), title = dialog.querySelector('h2');
  const post = (step, body = '') => request(`/login/${step}`, { method: 'POST', body });
  dialog.querySelector('.icon-button').onclick = () => dialog.close();
  code.parentElement.onclick = () => navigator.clipboard.writeText(code.textContent);

  return function login(command, provider = '') {
    let id, cancelled = false;
    function cancel() {
      cancelled = true;
      field.value = '';
      if (id) return post(`cancel/${id}`);
    }
    function load(step, body) {
      title.textContent = 'Connecting…';
      form.hidden = link.hidden = code.parentElement.hidden = detail.hidden = true;
      open(dialog);
      return next(post(step, body));
    }
    dialog.onclose = () => { if (!dialog.open) cancel(); };
    async function next(pending) {
      const result = await pending;
      if (cancelled) return id ? undefined : post(`cancel/${result.id}`);
      id = result.id;
      const { kind, title: name, label, items, url, code: userCode, detail: note } = result.page;
      if (kind === 'done') {
        dialog.onclose = null;
        dialog.close();
        if (name) notify(name);
        return refresh();
      }
      if (kind === 'options' || kind === 'models') {
        dialog.onclose = null;
        return pick(name, { items, cancel, empty: 'No saved accounts',
          extra: (value, results) => kind === 'models' && !results.length && /^\S+$/.test(value) && { name: `Use “${value}”`, value },
          accept: value => {
            dialog.onclose = () => { if (!dialog.open) cancel(); };
            return load(`answer/${id}`, value);
          },
        });
      }
      const browser = kind === 'browser', device = kind === 'device';
      title.textContent = name;
      detail.textContent = note;
      detail.hidden = !note;
      link.hidden = !url;
      link.href = url;
      link.textContent = browser || device ? 'Open sign-in page ↗' : 'Get API key ↗';
      code.parentElement.hidden = !userCode;
      code.textContent = userCode;
      form.hidden = device;
      form.querySelector('label').textContent = browser ? 'On another device? Paste the final URL' : label;
      field.type = kind === 'text' ? 'text' : 'password';
      field.value = '';
      form.onsubmit = event => {
        event.preventDefault();
        const value = field.value.trim();
        field.value = '';
        if (browser) {
          form.hidden = true;
          return post(`redirect/${id}`, value);
        }
        return load(`answer/${id}`, value);
      };
      if (browser || device) {
        link.focus();
        return next(post(`wait/${id}`));
      }
      field.focus();
    }
    return load(command.slice(1), provider);
  };
}
