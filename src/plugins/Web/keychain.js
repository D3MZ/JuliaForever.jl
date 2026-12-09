export function keychain(request, notify, open) {
  const find = id => document.getElementById(id);
  const dialog = find('keychain-dialog'), button = find('keychain-button'), form = find('keychain-form');
  const actions = find('keychain-actions'), unlock = find('keychain-unlock'), access = find('keychain-code');
  const details = find('keychain-details'), fields = find('keychain-fields'), manage = find('keychain-manage');
  const account = find('keychain-account'), secret = find('keychain-secret'), lifetime = find('keychain-lifetime');
  const minutes = find('keychain-minutes'), name = find('keychain-label');
  let session = '', entries = [], active, code = '';

  function clear() {
    account.value = secret.value = access.value = minutes.value = name.value = '';
    lifetime.value = 'once';
    find('keychain-duration').hidden = true;
    fields.hidden = true;
    actions.hidden = !active;
  }
  dialog.addEventListener('close', clear);
  window.addEventListener('pagehide', () => { code = ''; clear(); dialog.close(); });

  function show() {
    const entry = active;
    details.hidden = actions.hidden = !entry;
    manage.hidden = Boolean(entry);
    unlock.hidden = Boolean(code);
    if (entry) {
      find('keychain-name').textContent = entry.name;
      find('keychain-operation').textContent = entry.operation;
      find('keychain-target').textContent = entry.destination;
      find('keychain-purpose').textContent = entry.purpose;
      find('keychain-username').hidden = !entry.username;
    }
    open(dialog);
  }

  lifetime.onchange = () => { find('keychain-duration').hidden = lifetime.value !== 'expires'; };
  find('keychain-enter').onclick = () => {
    fields.hidden = false;
    actions.hidden = true;
    (active?.username ? account : secret).focus();
  };

  form.onsubmit = async event => {
    event.preventDefault();
    const choice = event.submitter?.value;
    if (!choice || (choice !== 'forget' && !active) || (choice === 'new' && fields.hidden)) return;
    const supplied = code || access.value.trim();
    if (!supplied) { access.focus(); return; }
    if (choice === 'new' && (!secret.value || (active.username && !account.value))) {
      (active.username && !account.value ? account : secret).focus();
      return;
    }
    if (choice === 'new' && lifetime.value === 'expires' && !(Number.isSafeInteger(minutes.valueAsNumber) && minutes.valueAsNumber > 0)) {
      minutes.focus();
      return;
    }
    if (choice === 'forget' && !name.value.trim()) { name.focus(); return; }
    const id = choice === 'forget' ? 'forget' : active.id;
    const data = choice === 'new' ? { choice: 'enter', account: account.value, secret: secret.value, lifetime: lifetime.value, minutes: minutes.valueAsNumber } :
      choice === 'forget' ? { name: name.value.trim() } : { choice };
    const body = JSON.stringify(data);
    clear();
    find('keychain-content').disabled = true;
    try {
      const result = await request(`/keychain/${id}`, { method: 'POST', headers: {
        'Content-Type': 'application/json', 'X-JuliaForever-Keychain': supplied
      }, body }, session);
      code = supplied;
      entries = entries.filter(entry => entry.id !== id);
      dialog.close();
      notify(result.message);
    } catch (error) {
      if (error.status === 403) { code = ''; unlock.hidden = false; access.focus(); }
      notify(error.message, true);
    } finally { find('keychain-content').disabled = false; }
  };

  button.onclick = () => { clear(); active = entries[0]; show(); };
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
