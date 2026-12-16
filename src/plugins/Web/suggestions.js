export function suggestions(input, run, view) {
  const menu = document.querySelector('#suggestions');
  let selected = 0;

  function hide() {
    menu.hidden = true;
    input.removeAttribute('aria-activedescendant');
  }

  function choose(index) {
    const items = menu.children;
    selected = (index + items.length) % items.length;
    for (const item of items) item.ariaSelected = String(item === items[selected]);
    input.setAttribute('aria-activedescendant', items[selected].id);
    items[selected].scrollIntoView({ block: 'nearest' });
  }

  function show(items, accept, align = 'left') {
    menu.replaceChildren();
    if (!items.length) { hide(); return; }
    items.forEach(({ name, description, value }, index) => {
      const item = document.createElement('button');
      item.type = 'button';
      item.role = 'option';
      item.id = `match-${index}`;
      item.textContent = description;
      const label = document.createElement('span');
      label.textContent = name;
      item.append(label);
      item.onpointermove = () => { if (selected !== index) choose(index); };
      item.onmousedown = event => event.preventDefault();
      item.onclick = () => { hide(); accept(value); };
      menu.append(item);
    });
    menu.dataset.align = align;
    menu.hidden = false;
    menu.scrollTop = 0;
    const rect = input.form.getBoundingClientRect();
    const below = visualViewport.height + visualViewport.offsetTop - rect.bottom;
    menu.classList.toggle('above', below < menu.offsetHeight && rect.top > below);
    choose(0);
  }

  function complete() {
    const left = input.value.slice(0, input.selectionStart);
    const line = left.slice(left.lastIndexOf('\n') + 1);
    const token = line.match(/^@([^\s@]*)$/);
    const { commands, targets } = view();
    if (/^\/[\w-]*$/.test(line) && (!input.value[left.length] || input.value[left.length] === '\n')) {
      const query = line.slice(1).toLowerCase();
      show(commands.filter(item => `${item.name} ${item.description}`.toLowerCase().includes(query))
        .sort((a, b) => Number(b.name.startsWith(line)) - Number(a.name.startsWith(line))), run);
    } else if (token) {
      show(targets.filter(item => item.name.toLowerCase().includes(token[1].toLowerCase())), value => {
        // A reply above this line can move the caret while the menu is open.
        const end = input.selectionStart, start = end - token[0].length;
        if (end !== input.selectionEnd || input.value.slice(start, end) !== token[0]) return;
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
    microphone() { show(view().commands.filter(item => ['/dictate', '/voice'].includes(item.name)), run, 'right'); },
    key(event) {
      if (menu.hidden) return false;
      switch (event.key) {
        case 'Escape': hide(); break;
        case 'ArrowDown': choose(selected + 1); break;
        case 'ArrowUp': choose(selected - 1); break;
        case 'Tab': case 'Enter': menu.children[selected].click(); break;
        default: return false;
      }
      return true;
    },
  };
}
