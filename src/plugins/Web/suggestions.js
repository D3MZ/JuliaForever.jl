const find = selector => document.querySelector(selector);

function matches(items, query) {
  const words = query.toLowerCase().split(/\s+/);
  const starts = [], others = [];
  for (const item of items) {
    const name = item.name.toLowerCase();
    const text = `${name} ${item.description ?? ''} ${item.value}`.toLowerCase();
    if (!words.every(word => text.includes(word))) continue;
    const key = item.value.startsWith('/') ? item.value : name;
    (key.replace(/^[/@]/, '').startsWith(words[0].replace(/^[/@]/, '')) ? starts : others).push(item);
  }
  return starts.concat(others);
}

// Keep focus (and the phone keyboard) in the editor while navigating options.
function listbox(input, menu) {
  let selected, preview;
  function clear() {
    selected = null;
    input.removeAttribute('aria-activedescendant');
    menu.replaceChildren();
  }
  function choose(item) {
    if (item === selected) return;
    if (selected) selected.ariaSelected = 'false';
    selected = item;
    item.ariaSelected = 'true';
    input.setAttribute('aria-activedescendant', item.id);
    item.scrollIntoView({ block: 'nearest' });
    preview?.(item.value);
  }
  function show(items, accept, highlight, initial = false) {
    clear();
    preview = highlight;
    const rows = document.createDocumentFragment();
    for (const [index, option] of items.entries()) {
      const { name, description, checked } = option;
      const item = document.createElement('button');
      item.type = 'button';
      item.tabIndex = -1;
      item.role = 'option';
      item.id = `${menu.id}-${index}`;
      const text = document.createElement('span');
      text.className = 'option-name';
      text.textContent = name;
      item.append(text);
      item.value = option.value;
      if (description) {
        const label = document.createElement('span');
        label.className = 'option-detail';
        label.textContent = description;
        item.append(label);
      }
      if (checked !== undefined) item.ariaChecked = String(checked);
      item.onpointermove = event => { if (event.pointerType === 'mouse') choose(item); };
      item.onmousedown = event => event.preventDefault();
      item.onclick = () => accept(option, item);
      rows.append(item);
    }
    menu.append(rows);
    menu.scrollTop = 0;
    if (items.length) choose((initial && menu.querySelector('[aria-checked=true]')) || menu.firstElementChild);
  }
  function key(event) {
    if (!selected || event.isComposing) return false;
    switch (event.key) {
      case 'ArrowDown': choose(selected.nextElementSibling ?? menu.firstElementChild); break;
      case 'ArrowUp': choose(selected.previousElementSibling ?? menu.lastElementChild); break;
      case 'Enter': selected.click(); break;
      default: return false;
    }
    return true;
  }
  return { show, clear, key };
}

export function quickPick(open) {
  const dialog = find('#commands-dialog'), input = find('#command-search');
  const menu = find('#command-list'), list = listbox(input, menu);
  const label = find('#commands-title'), status = find('#command-status'), apply = find('#apply-choices');
  let generation = 0, cancel;
  dialog.onclose = () => {
    if (!dialog.open) { cancel?.(); cancel = null; }
  };
  function notice(text) {
    status.hidden = !text;
    status.textContent = text;
  }
  input.onkeydown = event => { if (list.key(event)) event.preventDefault(); };
  return async (title, source) => {
    cancel?.();
    cancel = null;
    const revision = ++generation;
    input.value = '';
    input.oninput = null;
    label.textContent = title;
    apply.hidden = true;
    list.clear();
    notice('Loading…');
    open(dialog);
    input.focus();
    try {
      const options = typeof source === 'function' ? await source() : source;
      if (!dialog.open || revision !== generation) return;
      const { items, accept, extra, selected } = options;
      cancel = options.cancel;
      if (options.title) label.textContent = options.title;
      function finish(value) {
        cancel = null;
        dialog.close();
        accept(value);
      }
      function choose({ value }, item) {
        if (!selected) return finish(value);
        if (selected.has(value)) selected.delete(value); else selected.add(value);
        item.ariaChecked = String(selected.has(value));
      }
      function filter() {
        const query = input.value.trim();
        const results = matches(items, query);
        const custom = extra?.(query, results);
        if (custom) results.push(custom);
        if (selected) for (const item of results) item.checked = selected.has(item.value);
        list.show(results, choose, options.preview, !query);
        notice(results.length ? '' : query ? 'No matches' : options.empty);
      }
      if (selected && items.length) {
        apply.hidden = false;
        apply.onclick = () => finish([...selected]);
      }
      input.oninput = filter;
      filter();
    } catch (error) {
      if (dialog.open && revision === generation) notice(error.message);
    }
  };
}

export function suggestions(input, run, view) {
  const menu = find('#suggestions'), list = listbox(input, menu);
  let completingGuest = false;
  function hide() {
    completingGuest = false;
    menu.hidden = true;
    list.clear();
  }
  function show(items, accept, align = 'left') {
    if (!items.length) return hide();
    menu.dataset.align = align;
    menu.hidden = false;
    list.show(items, ({ value }) => { hide(); accept(value); });
    const rect = input.form.getBoundingClientRect();
    const below = visualViewport.height + visualViewport.offsetTop - rect.bottom;
    menu.classList.toggle('above', below < menu.offsetHeight && rect.top > below);
  }
  function complete() {
    completingGuest = false;
    const left = input.value.slice(0, input.selectionStart);
    const line = left.slice(left.lastIndexOf('\n') + 1);
    if (/^\/[\w-]*$/.test(line) && (!input.value[left.length] || input.value[left.length] === '\n')) {
      show(matches(view(line).commands, line.slice(1)), run);
    } else if (/^@[^\s@]*$/.test(line)) {
      const targets = matches(view().targets, line).map(item => ({ name: item.description, description: item.name, value: item.value }));
      show(targets, value => {
        const end = input.selectionStart, start = end - line.length;
        if (end !== input.selectionEnd || input.value.slice(start, end) !== line) return;
        input.setRangeText(value + ' ', start, end, 'end');
        input.dispatchEvent(new Event('input'));
        input.focus();
      });
    } else hide();
  }
  input.addEventListener('input', event => { if (!event.isComposing) complete(); });
  input.addEventListener('compositionend', complete);
  document.addEventListener('pointerdown', event => { if (!menu.contains(event.target)) hide(); });
  return {
    hide,
    get completingGuest() { return completingGuest; },
    completeGuest(guests, accept) {
      completingGuest = true;
      show(guests.map(({ name, joined }) => ({ name, value: name, description: new Date(joined).toLocaleString() })), accept);
    },
    microphone() { show(view().commands.filter(item => ['/dictate', '/voice'].includes(item.value)), run, 'right'); },
    key(event) {
      if (menu.hidden) return false;
      if (event.key === 'Escape') hide();
      else if (event.key === 'Tab') menu.querySelector('[aria-selected=true]').click();
      else return list.key(event);
      return true;
    },
  };
}
