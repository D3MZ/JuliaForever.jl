export function keychain(request, notify, open) {
  const find = id => document.getElementById(id);
  const dialog = find('keychain-dialog'), button = find('keychain-button'), form = find('keychain-form');
  const actions = find('keychain-actions'), access = find('keychain-access'), fields = find('keychain-fields');
  const details = find('keychain-details'), manage = find('keychain-manage'), name = find('keychain-name');
  const account = find('keychain-account'), secret = find('keychain-secret'), duration = find('keychain-duration'), minutes = find('keychain-minutes');
  let session = '', entries = [], active, code = '', entering = false;

  function showFields() {
    access.hidden = Boolean(code);
    details.hidden = !active;
    find('keychain-name-field').hidden = !code;
    actions.hidden = !code || !active || entering;
    fields.hidden = !code || !active || !entering;
    manage.hidden = !code || Boolean(active);
    find('keychain-expires').hidden = duration.value !== 'expires';
  }

  function pair() {
    const candidate = new URLSearchParams(location.hash.slice(1)).get('keychain');
    if (!candidate || !window.isSecureContext) return;
    history.replaceState(history.state, '', location.pathname + location.search);
    if (/^[a-f0-9-]{36}$/i.test(candidate)) code = candidate;
    showFields();
  }
  pair();
  window.addEventListener('hashchange', pair);
  window.addEventListener('pagehide', () => { code = ''; form.reset(); dialog.close(); });
  dialog.addEventListener('close', () => form.reset());

  button.onclick = () => {
    form.reset();
    active = entries[0];
    entering = false;
    if (active) {
      const { draft } = active;
      find('keychain-operation').textContent = active.operation;
      find('keychain-target').textContent = active.destination;
      find('keychain-purpose').textContent = active.purpose;
      find('keychain-username').hidden = !active.username;
      name.value = draft.name;
      account.value = active.username ? draft.username : '';
      duration.value = draft.duration;
      minutes.value = draft.minutes ?? '';
    }
    showFields();
    open(dialog);
  };

  duration.onchange = showFields;
  find('keychain-enter').onclick = () => {
    entering = true;
    showFields();
    (active?.username && !account.value ? account : secret).focus();
  };

  form.onsubmit = async event => {
    event.preventDefault();
    const choice = event.submitter?.value;
    if (!code || !choice || (active ? choice === 'forget' : choice !== 'forget') || (choice === 'new' && !entering)) return;
    if (choice === 'new') {
      const required = [active.username && account, secret, duration].find(field => field && !field.value);
      if (required) { required.focus(); return; }
      if (duration.value === 'expires' && !(Number.isSafeInteger(minutes.valueAsNumber) && minutes.valueAsNumber > 0)) {
        minutes.focus();
        return;
      }
    }
    if (choice === 'forget' && !name.value.trim()) { name.focus(); return; }
    const id = active?.id ?? 'forget';
    const payload = { choice, name: name.value.trim() };
    if (choice === 'new') Object.assign(payload, {
      choice: 'enter', account: account.value, secret: secret.value, duration: duration.value, minutes: minutes.valueAsNumber
    });
    const body = JSON.stringify(payload);
    secret.value = '';
    find('keychain-content').disabled = true;
    try {
      const result = await request(`/keychain/${id}`, { method: 'POST', headers: {
        'Content-Type': 'application/json', 'X-JuliaForever-Keychain': code
      }, body }, session);
      entries = entries.filter(entry => entry.id !== id);
      dialog.close();
      notify(result.message);
    } catch (error) {
      if (error.status === 403) { code = ''; showFields(); }
      notify(error.message, true);
    } finally { find('keychain-content').disabled = false; }
  };

  find('close-keychain').onclick = () => dialog.close();
  return function configure(requests, selected) {
    const available = Array.isArray(requests) && window.isSecureContext;
    if (dialog.open && (!available || selected !== session || (active && !requests.some(entry => entry.id === active.id)))) dialog.close();
    session = selected;
    entries = available ? requests : [];
    button.hidden = !available;
    button.dataset.pending = String(entries.length > 0);
    const label = entries.length ? `Keychain requests: ${entries.length}` : 'Keychain';
    button.setAttribute('aria-label', label);
    button.title = label;
  };
}
