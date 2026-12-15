import { Page } from './page.js';

const find = selector => document.querySelector(selector);
const heading = text => /^(#{1,6}) /.exec(text)?.[0] ?? '';
const split = '\u2029';

export function notebook(input, client, request, notify, changed) {
  const pages = new Map(), lines = find('#lines'), editor = find('.composer-area');
  const peers = new Map(), mirror = document.createElement('div');
  mirror.className = 'measure';
  editor.append(mirror);
  let page, prefix = '', composing = false, deferred = [], online = false;

  async function flush(book) {
    if (!online || book.saving || !book.pending.length) return;
    book.saving = true;
    try {
      while (book.pending.length && online) {
        const batch = book.pending.slice();
        await request('/notebook', { method: 'POST', body: JSON.stringify(batch), keepalive: document.hidden }, book.session);
        book.pending.splice(0, batch.length);
      }
    } catch (error) {
      notify(`Notebook changes not saved: ${error.message}`, true);
    } finally { book.saving = false; }
  }

  function resize() {
    input.style.height = 'auto';
    input.style.height = `${input.scrollHeight}px`;
  }
  new ResizeObserver(resize).observe(editor.querySelector('.composer-toolbar'));
  window.addEventListener('resize', resize);

  function display(position, end = position) {
    const raw = page.row.text;
    prefix = heading(raw);
    editor.dataset.level = prefix ? prefix.length - 1 : 0;
    if (input.value !== raw.slice(prefix.length)) input.value = raw.slice(prefix.length);
    if (position !== undefined) input.setSelectionRange(Math.max(0, position - prefix.length), Math.max(0, end - prefix.length));
    resize();
    changed();
  }

  function render(el, text) {
    if (el.source === text) return;
    el.source = text;
    el.textContent = text;
    if (!text) return;
    request('/markdown', { method: 'POST', body: text }).then(({ html }) => {
      if (el.source === text) el.innerHTML = html;
    }).catch(error => notify(error.message, true));
  }

  function arrange() {
    const old = new Map([...lines.children].map(el => [el.dataset.row, el]));
    for (const row of page.rows.values()) {
      if (row.id === page.active) continue;
      const el = old.get(row.id) ?? document.createElement('div');
      old.delete(row.id);
      el.dataset.row = row.id;
      el.className = 'paragraph content-body';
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
    const invoked = new Set(), running = new Set();
    for (const el of find('#messages').children) {
      const anchor = page.turns.get(el.dataset.turn);
      const row = page.atoms.get(anchor)?.row;
      el.style.order = row ? row.order * 2 + 1 : '';
      if (row) {
        invoked.add(row.id);
        if (el.dataset.id.startsWith('message-stream-')) running.add(row.id);
      }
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
    }
  }

  function focus(id, position) {
    page.active = id;
    arrange();
    display(position ?? page.row.text.length);
    input.focus({ preventScroll: true });
    editor.scrollIntoView({ block: 'nearest' });
  }

  find('#transcript').addEventListener('click', event => {
    if (event.target.id !== 'transcript' || !page || !getSelection().isCollapsed) return;
    focus([...page.rows.keys()].at(-1));
  });

  lines.onclick = event => {
    const el = event.target.closest('[data-row]');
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
      offset = start.toString().length + heading(el.source).length;
    }
    focus(el.dataset.row, offset);
  };

  function edit() {
    if (composing) return;
    const raw = prefix + input.value, pos = prefix.length + input.selectionStart;
    if (raw.startsWith('/') && !page.row.text) { resize(); changed(); return; }
    page.replace(raw);
    if (prefix !== heading(raw)) display(pos);
    else { resize(); changed(); }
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
    const target = active ? input : el.firstElementChild ?? el;
    const style = getComputedStyle(target);
    Object.assign(mirror.style, { font: style.font, letterSpacing: style.letterSpacing, width: style.width, paddingRight: style.paddingRight });
    const marker = document.createElement('span');
    marker.textContent = '\u200b';
    mirror.replaceChildren(atom.row.text.slice(heading(atom.row.text).length, atom.position), marker);
    cursor.style.left = `${marker.offsetLeft}px`;
    cursor.style.top = `${marker.offsetTop}px`;
    cursor.style.height = `${marker.offsetHeight}px`;
    el.append(cursor);
    clearTimeout(cursor.timer);
    cursor.timer = setTimeout(() => cursor.remove(), 2000);
  }

  function merge(edits, initial) {
    const start = page.anchor(prefix.length + input.selectionStart), end = page.anchor(prefix.length + input.selectionEnd);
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
      else if (input.value !== page.row.text.slice(heading(page.row.text).length) || prefix !== heading(page.row.text)) {
        display(start.position, end.row === start.row ? end.position : start.position);
      }
      if (!initial) for (const [edit, atom] of latest.values()) peer(edit, atom);
    }
  }

  input.oncompositionstart = () => { composing = true; };
  input.oncompositionend = () => { composing = false; edit(); merge(deferred, false); deferred = []; };
  input.addEventListener('input', edit);
  window.addEventListener('beforeunload', event => {
    if ([...pages.values()].some(book => book.pending.length)) { event.preventDefault(); event.returnValue = true; }
  });

  function newline(position, end) {
    page.replace(prefix + input.value);
    const anchor = page.anchor(position);
    const erase = page.row.chars.filter(a => a.position > position && a.position <= end).map(a => a.id);
    const next = page.edit(anchor.id, erase, split);
    focus(next.id, 0);
    flush(page);
  }

  return {
    connect(value) { online = value; if (value) pages.forEach(flush); },
    revision(session) { return pages.get(session)?.revision ?? 0; },
    apply(view) {
      const initial = page?.session !== view.active;
      if (initial) {
        pages.set(view.active, pages.get(view.active) ?? new Page(view.active, client));
        page = pages.get(view.active);
        peers.forEach(cursor => cursor.remove());
        lines.replaceChildren();
        deferred = [];
        composing = false;
      }
      if (composing) deferred.push(...view.edits);
      else merge(view.edits, initial);
      page.revision = view.revision;
      if (initial && !document.querySelector('dialog[open]') && !matchMedia('(pointer: coarse)').matches) input.focus({ preventScroll: true });
      if (!('delta' in view)) place();
    },
    get text() { return prefix + input.value; },
    get active() { return page?.active; },
    get position() { return prefix.length + input.selectionStart; },
    command(text) {
      if (page.row.text) newline(page.row.text.length, page.row.text.length);
      this.replace(text);
    },
    replace(text) { prefix = ''; input.value = text; edit(); input.focus(); },
    insert(session, row, pos, text) {
      const book = pages.get(session), line = book.rows.get(row);
      if (!line) throw new Error('The recorded paragraph was deleted.');
      const before = line.text.slice(0, pos), after = line.text.slice(pos);
      const value = (/\S$/.test(before) ? ' ' : '') + text + (/^\S/.test(after) ? ' ' : '');
      const anchor = line.chars.findLast(atom => atom.position <= pos) ?? book.atoms.get(row);
      const caret = book.edit(anchor.id, [], value);
      if (book === page) { arrange(); if (row === page.active) display(caret.position); }
      flush(book);
    },
    stage(command) {
      const book = page, anchor = page.active;
      if (command) { input.value = ''; edit(); }
      else newline(page.row.text.length, page.row.text.length);
      return turn => {
        if (!turn || command) return;
        book.edit(anchor, [], '', turn);
        if (book === page) place();
        flush(book);
      };
    },
    key(event) {
      const { key } = event, start = input.selectionStart + prefix.length, end = input.selectionEnd + prefix.length;
      if (key === 'Enter' && !event.shiftKey) {
        newline(start, end);
      } else if (key === 'Backspace' && input.selectionStart === 0 && !input.selectionEnd) {
        if (prefix) { prefix = ''; edit(); }
        else if (page.active) {
          const join = page.edit(page.atoms.get(page.active).id, [page.active], '');
          focus(join.row.id, join.position);
          flush(page);
        }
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
