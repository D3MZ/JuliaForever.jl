import { Page } from './page.js';

const find = selector => document.querySelector(selector);
const boundary = '\u2029';
const directive = text => /(?:^|\n)([/@][^\s/@]*(?:[ \t].*)?)$/.exec(text)?.[1];
const writing = text => {
  const tail = directive(text);
  return tail?.startsWith('/') ? text.slice(0, -tail.length) : text;
};
const key = session => 'jf-pending:' + session;
const rows = book => Array.from(book.rows.values(), ({ text, order }) => ({ text, order: order * 2 }));

// Only this tab can replay its unacknowledged edits, never another paired device.
export function recovery(session, expires) {
  const entry = JSON.parse(sessionStorage.getItem(key(session)));
  if (entry?.expires === expires) return entry;
}

export function clearRecovery() {
  for (const id of Object.keys(sessionStorage)) if (id.startsWith('jf-pending:')) sessionStorage.removeItem(id);
}

export function notebook(input, client, request, notify, changed, disconnected) {
  const pages = new Map(), lines = find('#lines'), editor = find('.composer-area');
  const peers = new Map(), mirror = document.createElement('div');
  mirror.className = 'measure';
  editor.append(mirror);
  const preview = find('#reading'), expanded = new WeakSet();
  let page, composing = false, deferred = [], online = false;

  async function flush(book) {
    if (!online || book.saving || !book.pending.length) return;
    book.saving = true;
    try {
      while (book.pending.length && online) {
        const batch = book.pending.slice();
        await request('/notebook', { method: 'POST', body: JSON.stringify(batch), keepalive: document.hidden }, book.session);
        book.pending.splice(0, batch.length);
        if (!book.pending.length) sessionStorage.removeItem(key(book.session));
      }
    } catch (error) {
      if (!error.status && error instanceof TypeError) disconnected();
      else notify(`Notebook changes not saved: ${error.message}`, true);
    } finally { book.saving = false; }
  }

  function resize() {
    input.style.height = 'auto';
    input.style.height = `${input.scrollHeight}px`;
  }
  editor.querySelector('.composer-toolbar').onpointerdown = event => {
    if (document.activeElement === input) event.preventDefault();
  };
  window.addEventListener('resize', resize);

  function display(position, end = position) {
    if (input.value !== page.row.text) input.value = page.row.text;
    if (position !== undefined) input.setSelectionRange(position, end);
    if (document.activeElement !== input) read();
    resize();
    changed();
  }

  // Plain text stays in the native editor, including its line breaks and selection.
  function render(el, text) {
    if (el.source === text) return;
    if (el === preview) el.hidden = true;
    else el.replaceChildren(text, ...el.querySelectorAll(':scope > .activity-toggle'));
    el.source = online ? text : null;
    if (!online || !text) return;
    request('/markdown', { method: 'POST', body: text }).then(({ html }) => {
      if (el.source !== text) return;
      const template = document.createElement('template');
      template.innerHTML = html;
      if (!template.content.querySelector(':not(p)')) return;
      el.replaceChildren(template.content, ...el.querySelectorAll(':scope > .activity-toggle'));
      el.hidden = false;
    }).catch(error => {
      if (el.source !== text) return;
      delete el.source;
      if (online && navigator.onLine) notify(error.message, true);
    });
  }

  function read() {
    render(preview, input.value === page.row.text ? input.value : '');
  }
  input.addEventListener('blur', read);
  input.addEventListener('focus', () => { preview.hidden = true; delete preview.source; resize(); });

  function arrange() {
    const old = new Map([...lines.children].map(el => [el.dataset.row, el]));
    for (const row of page.rows.values()) {
      if (row.id === page.active) continue;
      const el = old.get(row.id) ?? document.createElement('div');
      old.delete(row.id);
      el.dataset.row = row.id;
      el.className = 'writing content-body';
      el.style.order = row.order * 2;
      render(el, row.text);
      if (!el.parentNode) lines.append(el);
    }
    for (const el of old.values()) el.remove();
    editor.style.order = page.row.order * 2;
    find('#live-call').style.order = editor.style.order;
    place();
  }

  // Turn IDs reference the original, immutable journal entries, not their current wording.
  function place() {
    const invoked = new Set(), running = new Set(), complete = new Set(), activity = new Map();
    for (const el of find('#messages').children) {
      const anchor = page.turns.get(el.dataset.turn);
      const row = page.atoms.get(anchor)?.row;
      el.style.order = row ? row.order * 2 + 1 : '';
      const tools = el.querySelector(':scope > .tool-message');
      if (row) {
        invoked.add(row.id);
        if (el.dataset.id.startsWith('message-stream-') || el.querySelector('[data-start-ms]')) running.add(row.id);
        if (el.querySelector(':scope > [data-message-type="FinalResponse"]')) complete.add(row.id);
        if (tools) {
          if (!activity.has(row.id)) activity.set(row.id, []);
          activity.get(row.id).push(tools);
        }
      } else if (tools) tools.hidden = false;
      const prompt = el.querySelector(':scope > [data-message-type="UserMessage"]');
      if (prompt) {
        const duplicate = row && prompt.querySelector('.message-copy').dataset.copy === row.text;
        prompt.hidden = duplicate && !prompt.querySelector('.sent-files');
        prompt.classList.toggle('files-only', Boolean(duplicate && !prompt.hidden));
      }
    }
    for (const el of [editor, ...lines.children]) {
      const id = el === editor ? page.active : el.dataset.row;
      el.classList.toggle('invoked', invoked.has(id));
      el.classList.toggle('running', running.has(id));
      const items = activity.get(id);
      const fold = items && complete.has(id) && !running.has(id);
      const atom = page.atoms.get(id);
      const open = expanded.has(atom);
      for (const item of items ?? []) item.hidden = fold && !open;
      let toggle = el.querySelector(':scope > .activity-toggle');
      if (!fold) { toggle?.remove(); continue; }
      if (!toggle) {
        toggle = document.createElement('button');
        toggle.className = 'activity-toggle';
        toggle.type = 'button';
        el.append(toggle);
      }
      toggle.title = items.map(item => item.querySelector('summary > span')?.textContent).join(' · ');
      toggle.setAttribute('aria-label', toggle.title);
      toggle.setAttribute('aria-expanded', String(open));
      toggle.onclick = () => { open ? expanded.delete(atom) : expanded.add(atom); place(); };
    }
  }

  function focus(id, position) {
    page.active = id;
    arrange();
    input.focus({ preventScroll: true });
    display(position ?? page.row.text.length);
    editor.scrollIntoView({ block: 'nearest' });
  }

  find('#transcript').addEventListener('click', event => {
    if (event.target.id !== 'transcript' || !page || !getSelection().isCollapsed) return;
    focus([...page.rows.keys()].at(-1));
  });

  lines.onclick = preview.onclick = event => {
    const el = event.target.closest('[data-row],#reading');
    if (!el || event.target.closest('a,button,summary') || event.button || !getSelection().isCollapsed) return;
    event.preventDefault();
    const range = document.caretPositionFromPoint?.(event.clientX, event.clientY);
    const caret = range ?? document.caretRangeFromPoint?.(event.clientX, event.clientY);
    const node = range?.offsetNode ?? caret?.startContainer;
    let offset;
    if (node && el.contains(node)) {
      const start = document.createRange();
      start.selectNodeContents(el);
      start.setEnd(node, range?.offset ?? caret.startOffset);
      const source = node.nodeType === Node.TEXT_NODE ? el.source?.indexOf(node.data) : -1;
      offset = source >= 0 ? source + (range?.offset ?? caret.startOffset) : start.toString().length;
    }
    focus(el.dataset.row ?? page.active, offset);
  };

  function edit() {
    if (composing) return;
    page.replace(writing(input.value));
    resize();
    changed();
    flush(page);
  }

  function peer(edit, atom) {
    let cursor = peers.get(edit.client);
    if (!cursor) {
      cursor = document.createElement('span');
      cursor.className = 'peer';
      cursor.setAttribute('aria-hidden', 'true');
      cursor.textContent = edit.mobile ? 'Mobile' : 'Desktop';
      cursor.style.setProperty('--hue', parseInt(edit.client.slice(0, 4), 16) % 360);
      peers.set(edit.client, cursor);
    }
    const active = atom.row === page.row;
    const el = active ? editor : [...lines.children].find(el => el.dataset.row === atom.row.id);
    if (!el) return;
    const style = getComputedStyle(active ? input : el);
    Object.assign(mirror.style, { font: style.font, letterSpacing: style.letterSpacing, width: style.width, paddingRight: style.paddingRight });
    const marker = document.createElement('span');
    marker.textContent = '\u200b';
    mirror.replaceChildren(atom.row.text.slice(0, atom.position), marker);
    cursor.style.left = `${marker.offsetLeft}px`;
    cursor.style.top = `${marker.offsetTop}px`;
    cursor.style.height = `${marker.offsetHeight}px`;
    el.append(cursor);
    clearTimeout(cursor.timer);
    cursor.timer = setTimeout(() => cursor.remove(), 2000);
  }

  function merge(edits, initial) {
    const start = page.anchor(input.selectionStart), end = page.anchor(input.selectionEnd);
    const latest = new Map();
    for (const edit of edits) {
      if (page.apply(edit) && edit.client !== client) latest.set(edit.client, [edit, page.atoms.get(page.caret)]);
    }
    if (initial || latest.size) {
      page.layout();
      if (initial) page.active = [...page.rows.keys()].at(-1);
      else page.active = start.row.id;
      arrange();
      if (initial) display(page.row.text.length);
      else if (input.value !== page.row.text) {
        display(start.position, end.row === start.row ? end.position : start.position);
      }
      if (!initial) for (const [edit, atom] of latest.values()) peer(edit, atom);
    }
  }

  input.oncompositionstart = () => { composing = true; };
  input.oncompositionend = () => { composing = false; edit(); merge(deferred, false); deferred = []; };
  input.addEventListener('input', edit);
  function preserve(event) {
    for (const book of pages.values()) {
      if (!book.pending.length) continue;
      try {
        sessionStorage.setItem(key(book.session), JSON.stringify({ edits: book.pending, rows: rows(book), expires: book.expires }));
      } catch (error) {
        event.preventDefault();
        event.returnValue = true;
        notify(error.message, true);
      }
    }
  }
  window.addEventListener('beforeunload', preserve);
  document.addEventListener('visibilitychange', event => { if (document.hidden) preserve(event); });

  return {
    connect(value) {
      const resumed = value && !online;
      online = value;
      if (resumed) {
        for (const el of lines.children) render(el, page.rows.get(el.dataset.row).text);
        if (document.activeElement !== input) read();
      }
      if (value) pages.forEach(flush);
    },
    forget() { pages.clear(); },
    get rows() { return rows(page); },
    revision(session) { return pages.get(session)?.revision ?? 0; },
    apply(view, expires) {
      const initial = page?.session !== view.active;
      if (initial) {
        page = pages.get(view.active);
        if (!page) {
          page = new Page(view.active, client);
          page.expires = expires;
          const saved = recovery(view.active, expires);
          if (saved) page.pending = saved.edits.map(edit => ({ ...edit, client }));
          pages.set(view.active, page);
        }
        peers.forEach(cursor => cursor.remove());
        lines.replaceChildren();
        deferred = [];
        composing = false;
      }
      if (composing) deferred.push(...view.edits);
      else merge(initial ? view.edits.concat(page.pending) : view.edits, initial);
      page.revision = view.revision;
      if (initial && !input.value && !document.querySelector('dialog[open]') && !matchMedia('(pointer: coarse)').matches) input.focus({ preventScroll: true });
      if (!('delta' in view)) place();
    },
    get text() { return directive(input.value) ?? input.value; },
    get active() { return page?.active; },
    get position() { return input.selectionStart; },
    command(text) {
      const before = writing(input.value);
      input.value = before + (text && before && !before.endsWith('\n') ? '\n' : '') + text;
      input.focus();
      edit();
    },
    insert(session, row, pos, text) {
      const book = pages.get(session), line = book.rows.get(row);
      if (!line) throw new Error('The insertion point was deleted.');
      const before = line.text.slice(0, pos), after = line.text.slice(pos);
      const value = (/\S$/.test(before) ? ' ' : '') + text + (/^\S/.test(after) ? ' ' : '');
      const anchor = line.chars.findLast(atom => atom.position <= pos) ?? book.atoms.get(row);
      const caret = book.edit(anchor.id, [], value);
      if (book === page) { arrange(); if (row === page.active) display(caret.position); }
      flush(book);
    },
    stage(command) {
      const book = page;
      let anchor = page.active;
      if (command) this.command('');
      else {
        const text = this.text;
        page.replace(input.value);
        if (text !== input.value) {
          const offset = input.value.length - text.length;
          anchor = page.edit(page.anchor(offset - 1).id, [page.anchor(offset).id], boundary).id;
          page.active = anchor;
        }
        const next = page.edit(page.anchor(text.length).id, [], boundary);
        focus(next.id, 0);
        flush(book);
      }
      return turn => {
        if (!turn || command) return;
        book.edit(anchor, [], '', turn);
        if (book === page) place();
        flush(book);
      };
    },
    key(event) {
      const { key } = event, { selectionStart: start, selectionEnd: end } = input;
      if (key === 'Escape') input.blur();
      else if (key === 'Backspace' && !end && page.active) {
        const join = page.edit(page.active, [page.active], '');
        focus(join.row.id, join.position);
        flush(page);
      } else if (start === end && !event.shiftKey && !event.metaKey && !event.ctrlKey && !event.altKey) {
        const backward = (key === 'ArrowLeft' || key === 'ArrowUp') && !input.selectionStart;
        const forward = (key === 'ArrowRight' || key === 'ArrowDown' || key === 'Delete') && end === page.row.text.length;
        if (!backward && !forward) return false;
        const next = [...page.rows.keys()][page.row.order - (backward ? 2 : 0)];
        if (next === undefined) return false;
        if (key === 'Delete') {
          page.edit(page.anchor(end).id, [next], '');
          arrange();
          display(end);
          flush(page);
        } else focus(next, backward ? undefined : 0);
      } else return false;
      return true;
    },
  };
}
