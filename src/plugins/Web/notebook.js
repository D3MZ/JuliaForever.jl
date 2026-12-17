import { Page, boundary, comment, prompt } from './page.js';
import { presence } from './presence.js';
import { TextWindow } from './window.js';

const find = selector => document.querySelector(selector);
const directive = text => /^[/@][^\s/@]*(?:[ \t].*)?$/.exec(text.slice(text.lastIndexOf('\n') + 1))?.[0];
const key = session => 'jf-pending:' + session;
const parsed = new WeakMap();
function original(book, row) {
  const entry = book.entries.get(row.chars[0]?.entry) ?? row.prompt;
  return (entry?.text === row.text && entry.body) || parsed.get(row.chars);
}

function rows(book, format) {
  return Array.from(book.rows.values(), row => ({
    text: row.text, order: row.order * 2, spans: authors([row]), blocks: format?.(original(book, row)),
  }));
}

// A row's character array changes only when its contents change. Reuse the
// relative color ranges when saving a snapshot after each server acknowledgement.
const colors = new WeakMap();
function authors(rows) {
  const key = rows.length === 1 ? rows[0].chars : rows;
  if (colors.has(key)) return colors.get(key);
  const spans = [];
  for (const row of rows) {
    let span;
    for (const atom of row.chars) {
      if (!atom.agent) { span = null; continue; }
      if (!span) {
        span = { start: atom.position - atom.char.length - rows[0].start };
        spans.push(span);
      }
      span.end = atom.position - rows[0].start;
    }
  }
  colors.set(key, spans);
  return spans;
}

// Match visible Markdown text to the source, excluding controls and peer labels.
function* fragments(el, source) {
  const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
  let end = 0;
  while (walker.nextNode()) {
    const node = walker.currentNode;
    if (node.parentElement.closest('button,.code-heading,.peer')) continue;
    const start = source.indexOf(node.data, end);
    if (start < 0) continue;
    end = start + node.length;
    yield { node, start, end };
  }
}

export function paint(el, source, spans) {
  // Color addresses in the display layer only. Keep textarea offsets and copy text literal.
  if (source.includes('@')) {
    const mentions = [];
    for (const match of source.matchAll(/^@\S+(?=[ \t])/gm)) {
      const start = match.index, end = start + match[0].length;
      if (!spans.some(span => span.start < end && span.end > start)) mentions.push({ start, end, mention: true });
    }
    if (mentions.length) spans = spans.concat(mentions).sort((a, b) => a.start - b.start);
  }
  if (!spans.length) return;
  for (const { node, start, end } of [...fragments(el, source)]) {
    let rest = node, at = start;
    for (const span of spans) {
      if (span.end <= at || span.start >= end) continue;
      if (span.start > at) { rest = rest.splitText(span.start - at); at = span.start; }
      const part = rest;
      if (span.end < end) rest = rest.splitText(span.end - at);
      const color = document.createElement(span.mention ? 'mark' : 'span');
      if (!span.mention) color.className = 'agent';
      part.replaceWith(color);
      color.append(part);
      at = span.end;
    }
  }
}

// Only this tab can replay its unacknowledged edits, never another paired device.
export function recovery(session, expires) {
  const entry = JSON.parse(sessionStorage.getItem(key(session)));
  if (entry?.expires === expires) return entry;
}

export function clearRecovery() {
  for (const id of Object.keys(sessionStorage)) if (id.startsWith('jf-pending:')) sessionStorage.removeItem(id);
}

export function notebook(input, client, request, changed) {
  const surface = new TextWindow(input);
  const pages = new Map(), lines = find('#lines'), editor = find('.composer-area');
  const { share, syncPeers, peers, ranges } = presence(client, request, mark, drawPeers);
  const mirror = document.createElement('div');
  mirror.className = 'measure';
  editor.querySelector('.editing').append(mirror);
  const preview = find('#reading'), expanded = new WeakSet();
  const before = find('#before'), after = find('#after');
  let page, composing, online = false, rich = false;

  function flush(book) {
    if (book.saving) return book.saving;
    if (online && book.pending.length) book.saving = save(book);
    return book.saving;
  }

  // The keystroke save and the submission can acknowledge the same prefix.
  function acknowledge(book, batch) {
    book.pending.splice(0, book.pending.indexOf(batch.at(-1)) + 1);
    if (!book.pending.length) sessionStorage.removeItem(key(book.session));
  }

  async function save(book) {
    try {
      while (book.pending.length) {
        const batch = book.pending.slice();
        const revisions = Object.create(null);
        for (const edit of batch) {
          const revision = book.revisions.get(edit);
          if (revision) revisions[revision.turn] = revision.text;
        }
        const body = JSON.stringify({ edits: batch, revisions });
        await request('/notebook', { method: 'POST', body, keepalive: document.hidden }, book.session);
        acknowledge(book, batch);
      }
    } finally { book.saving = false; }
  }

  const ink = find('#ink'), messages = find('#messages');
  const tail = document.createElement('span'), toolbar = find('.composer-toolbar');
  const content = document.createElement('span');
  tail.className = 'tail';
  ink.append(content, tail);
  let first, last, draft = '', offset = 0, stacking;
  let hosts = new Map(), blocks = new Map(), span;

  function caret() {
    share();
    drawPeers();
    ink.toggleAttribute('data-tail', surface.start === surface.end && surface.end === ink.end);
  }

  function reflow() {
    mirror.source = undefined;
    resize();
    align();
  }

  // Clip the native editing window to its active rows; surrounding passages
  // can render Markdown, galleries and tools.
  function resize() {
    if (!first) return;
    const end = ink.end === surface.offset + input.value.length && CSS.supports('field-sizing:content');
    input.toggleAttribute('data-end', end);
    if (!end) measure();
    input.scrollTop = 0;
    stack();
  }

  function measure() {
    const width = getComputedStyle(input).width;
    const length = ink.start - surface.offset;
    const prefix = length ? input.value.slice(0, length - 1) + '\u200b' : '';
    if (mirror.style.width !== width || mirror.source !== prefix) {
      mirror.style.width = width;
      mirror.textContent = mirror.source = prefix;
      input.style.setProperty('--prefix', `${mirror.getBoundingClientRect().height}px`);
    }
  }

  function stack() {
    stacking ??= requestAnimationFrame(() => {
      stacking = null;
      const needed = tail.offsetLeft + toolbar.offsetWidth + parseFloat(getComputedStyle(input).lineHeight);
      editor.classList.toggle('stacked', needed > ink.offsetWidth);
    });
  }
  editor.onpointerdown = event => {
    if (document.activeElement === input && event.target.closest('.composer-toolbar,.composer-caption')) event.preventDefault();
  };
  let width;
  const layout = new ResizeObserver(entries => {
    for (const entry of entries) {
      if (entry.target === ink && entry.contentRect.width !== width) {
        width = entry.contentRect.width;
        reflow();
      } else stack();
    }
  });
  layout.observe(ink);
  layout.observe(toolbar);
  document.documentElement.addEventListener('themechange', reflow);
  document.fonts.addEventListener('loadingdone', reflow);

  // A row can begin with blank lines or earlier paragraphs. Measure the first
  // glyph of the submitted passage in the visible Markdown or editor surface.
  const markers = new Map();
  let alignment;
  function align() {
    drawPeers();
    if (alignment || !markers.size) return;
    alignment = requestAnimationFrame(() => {
      alignment = null;
      const positions = Array.from(markers, ([id, marker]) => [marker, center(marker, page.rows.get(id))]);
      for (const [marker, top] of positions) marker.style.top = top;
    });
  }

  function center(marker, row) {
    const host = marker.parentElement;
    const at = row.start + Math.max(0, row.text.lastIndexOf(marker.prompt));
    const body = host !== editor ? host : at < ink.start ? before : at > ink.end ? after : preview.hidden ? ink : preview;
    const target = at - (host === editor ? body.start : row.start);
    for (const { node, start, end } of fragments(body, body.source)) {
      if (end <= target) continue;
      const from = Math.max(0, target - start);
      const skip = node.data.slice(from).search(/\S/);
      if (skip < 0) continue;
      const range = document.createRange();
      range.setStart(node, from + skip);
      range.setEnd(node, from + skip + 1);
      const rect = range.getBoundingClientRect();
      return `${rect.top + rect.height / 2 - host.getBoundingClientRect().top}px`;
    }
    return '';
  }

  function position(index) {
    return index - Math.min(draft.length, Math.max(0, index - offset));
  }

  function selection(start = surface.start, end = surface.end) {
    return [page.anchor(position(start)).row, page.anchor(position(end)).row];
  }

  function expose(start, end, direction) {
    const left = page.lines[Math.max(0, first.order - span - 1)].start;
    const right = page.lines[Math.min(page.lines.length, last.order + span) - 1].end + draft.length;
    const value = page.text.slice(0, offset) + draft + page.text.slice(offset);
    surface.show(value, left, right, start, end, direction);
  }

  function display(start, end = start, direction, touched) {
    if (!touched) arrange(start, end, direction);
    else {
      expose(start, end, direction);
      for (const row of touched) {
        if (row.order < first.order || row.order > last.order) render(hosts.get(row.id), row);
      }
      frame();
      write(page.lines.slice(first.order - 1, last.order));
      resize();
      if (markers.size) place();
    }
  }

  function unchanged(el, row) {
    return el.source === row.text && el.chars?.length === row.chars.length && row.chars.every((atom, i) => atom === el.chars[i]);
  }

  function format(el, body) {
    if (body.querySelector(':not(p)')) {
      el.replaceChildren(body, ...el.querySelectorAll(':scope > .activity-toggle'));
      paint(el, el.source, colors.get(el.chars));
      align();
    }
  }

  // Rows outside the viewport retain their literal text. Opening a large
  // notebook must not enqueue a Markdown request for every unseen passage.
  const visible = new IntersectionObserver(entries => {
    for (const { target, isIntersecting } of entries) if (isIntersecting) {
      visible.unobserve(target);
      const { chars, source } = target;
      request('/markdown', { method: 'POST', body: source }).then(({ html }) => {
        if (target.chars !== chars) return;
        const template = document.createElement('template');
        template.innerHTML = html;
        parsed.set(chars, template.content);
        format(target, template.content.cloneNode(true));
      });
    }
  });

  function render(el, row) {
    const { text, chars } = row;
    el.start = row.start;
    if (unchanged(el, row)) return;
    visible.unobserve(el);
    el.chars = chars;
    const toggle = el.querySelector(':scope > .activity-toggle');
    el.source = text;
    const spans = authors([row]);
    literal(el, text, spans);
    if (toggle) el.append(toggle);
    const body = original(page, row);
    if (!body && (!rich || !text)) { el.chars = null; return; }
    if (body) format(el, body.cloneNode(true));
    else visible.observe(el);
  }

  // Expose just the selected lines of an answer, keeping the rest in reading mode.
  function excerpt(row, start, end) {
    return {
      start, text: page.text.slice(start, end),
      chars: row.chars.filter(atom => atom.position > start && atom.position <= end),
    };
  }

  // Keep the complete parsed document under a collapsed caret. Only expose
  // source lines when a native selection or an actual edit needs them.
  const local = document.createElement('span');
  local.className = 'peer local-caret';
  local.setAttribute('aria-hidden', 'true');
  let formattedCaret = false;
  function frame(editing = false) {
    ink.start = first.start;
    after.length = 0;
    formattedCaret = !editing && !draft && first === last && surface.start === surface.end &&
      Boolean(original(page, first)?.querySelector(':not(p)'));
    if (!formattedCaret && first === last && first.chars.some(atom => atom.agent)) {
      const start = position(surface.start), end = position(surface.end);
      ink.start = Math.max(first.start, page.text.lastIndexOf('\n', start - 1) + 1);
      const stop = page.text.indexOf('\n', end);
      if (stop >= 0 && stop < last.end) after.length = last.end - stop;
    }
    before.hidden = ink.start === first.start;
    after.hidden = !after.length;
    if (!before.hidden) render(before, excerpt(first, first.start, ink.start - 1));
    if (!after.hidden) render(after, excerpt(last, last.end - after.length + 1, last.end));
  }

  function read() {
    preview.hidden = first !== last || !ink.source || Boolean(draft);
    if (!preview.hidden) render(preview, before.hidden && after.hidden ? first : excerpt(first, ink.start, ink.end));
  }
  input.addEventListener('blur', () => { read(); align(); });
  input.addEventListener('focus', () => { preview.hidden = !formattedCaret; stack(); align(); });
  input.addEventListener('selectionchange', () => {
    if (!page || composing || document.activeElement !== input) return;
    caret();
    const [start, end] = selection();
    if (draft && surface.start === surface.end && (surface.start < offset || surface.end > offset + draft.length)) {
      const a = position(surface.start), b = position(surface.end);
      draft = '';
      display(a, b, input.selectionDirection);
    } else if ((formattedCaret && surface.start !== surface.end) || start !== first || end !== last || surface.start < ink.start || surface.end > ink.end) {
      arrange();
      input.form.scrollIntoView({ block: 'nearest' });
    } else changed();
  });

  function arrange(start = surface.start, end = surface.end, direction = input.selectionDirection) {
    [first, last] = selection(start, end);
    const old = hosts, prior = blocks;
    hosts = new Map();
    blocks = new Map();
    span = Math.max(1, Math.ceil(lines.parentElement.clientHeight / parseFloat(getComputedStyle(ink).lineHeight)));
    expose(start, end, direction);
    const active = [];
    for (const row of page.rows.values()) {
      if (row.order >= first.order && row.order <= last.order) { active.push(row); continue; }
      const el = old.get(row.id) ?? document.createElement('div');
      old.delete(row.id);
      hosts.set(row.id, el);
      const index = Math.floor((row.order - 1) / span);
      if (!blocks.has(index)) {
        const block = prior.get(index) ?? document.createElement('div');
        prior.delete(index);
        block.style.order = row.order * 2;
        block.style.setProperty('--rows', span);
        if (!block.parentNode) lines.append(block);
        blocks.set(index, block);
      }
      const block = blocks.get(index);
      if (el.parentNode === block && el.order === row.order && unchanged(el, row)) {
        el.start = row.start;
        continue;
      }
      el.dataset.row = row.id;
      el.order = row.order;
      el.classList.add('writing', 'content-body');
      el.classList.toggle('passage', row.order > 1 && !row.chars[0]?.agent);
      const parent = origin(row);
      indent(el, parent);
      if (!el.parentNode && row.chars[0]?.agent && markers.get(parent?.prompt.id)?.disabled) el.classList.add('arriving');
      el.style.order = row.order * 2;
      render(el, row);
      if (el.parentNode !== block) block.append(el);
    }
    for (const el of old.values()) {
      visible.unobserve(el);
      el.remove();
    }
    for (const el of prior.values()) el.remove();
    indent(editor, origin(first));
    editor.style.order = first.order * 2;
    frame();
    write(active);
    resize();
    place();
  }

  function origin(row) {
    const entry = page.entries.get(row.chars[0]?.entry);
    return page.turns.get(entry?.turn);
  }

  function indent(el, anchor) {
    el.classList.toggle('annotation', Boolean(anchor?.depth));
    if (anchor?.depth) el.style.setProperty('--depth', anchor.depth);
  }

  function literal(el, text, spans) {
    const node = el.firstChild;
    if (node instanceof Text && !node.nextSibling) node.data = text;
    else el.textContent = text;
    paint(el, text, spans);
    if (spans[0]?.start === 0 && /^[-*+] /.test(text)) {
      const mark = el.firstChild.firstChild;
      mark.splitText(1);
      const bullet = document.createElement('span');
      bullet.className = 'bullet';
      mark.replaceWith(bullet);
      bullet.append(mark);
    }
  }

  function write(active) {
    editor.classList.toggle('passage', first.order > 1 && !first.chars[0]?.agent);
    ink.toggleAttribute('data-empty', !surface.value);
    ink.end = last.end - after.length + draft.length;
    if (!after.hidden) after.start = ink.end + 1;
    ink.source = input.value.slice(ink.start - surface.offset, ink.end - surface.offset);
    const rows = before.hidden && after.hidden ? active : [excerpt(first, ink.start, ink.end)];
    literal(content, ink.source, authors(rows));
    caret();
    if (formattedCaret || document.activeElement !== input) read();
    else preview.toggleAttribute('hidden', true);
    stack();
    changed();
  }

  // Turn IDs reference the original, immutable journal entries, not their current wording.
  function place() {
    const prompts = new Map(), running = new Map(), complete = new Set(), activity = new Map();
    const origins = new Map();
    const split = new Set([Math.floor((first.order - 1) / span), Math.floor((last.order - 1) / span)]);
    for (const el of messages.querySelectorAll(':scope > :not(.archived)')) {
      const { id, turn } = el.dataset;
      const entry = page.entries.get(id);
      const anchor = page.turns.get(turn);
      const row = anchor?.prompt;
      if (entry) origins.set(turn, entry.agent || !row ? entry.atoms.at(-2).row : row);
      const origin = origins.get(turn) ?? row;
      el.style.order = origin ? origin.order * 2 + 1 : '';
      indent(el, anchor);
      el.hidden = Boolean((anchor ?? page.journalBreaks.get(turn))?.deleted);
      if (el.hidden) continue;
      const tools = el.querySelector(':scope > .tool-message');
      if (row) {
        page.starting.delete(anchor);
        if (entry && !entry.agent) prompts.set(row.id, row.chars[0]?.agent ? prompt(row) : entry.text.trim());
        if (el.dataset.id.startsWith('message-stream-') || el.querySelector('[data-start-ms]')) running.set(row.id, 'Running');
        if (el.querySelector(':scope > [data-message-type="FinalResponse"]')) complete.add(row.id);
        if (tools) {
          if (!activity.has(row.id)) activity.set(row.id, []);
          activity.get(row.id).push(tools);
        }
      } else if (tools) tools.hidden = false;
      const article = el.querySelector(':scope > [data-message-type]');
      if (article && (row || page.entries.has(el.dataset.id))) {
        article.hidden = !article.querySelector('.sent-files');
        article.classList.toggle('files-only', !article.hidden);
        if (article.hidden && !tools) el.hidden = true;
      }
      if (origin && !el.hidden) split.add(Math.floor((origin.order - 1) / span));
    }
    // Keep groups containing inline outputs in the transcript's flex order.
    for (const [index, block] of blocks) block.classList.toggle('split', split.has(index));
    // The server binds the run to this same break, so its marker never restarts.
    for (const [anchor, { prompt, status }] of page.starting) {
      const row = page.anchor(anchor.position - 1).row;
      if (anchor.prompt?.prompt) { page.starting.delete(anchor); continue; }
      prompts.set(row.id, prompt);
      running.set(row.id, status);
    }
    let ordinal = 0;
    for (const id of new Set([...markers.keys(), ...running.keys(), ...activity.keys()])) {
      const items = activity.get(id);
      const active = running.has(id);
      const fold = items && complete.has(id) && !active;
      const atom = page.atom(id);
      const open = expanded.has(atom);
      for (const item of items ?? []) item.hidden = fold && !open;
      let marker = markers.get(id);
      const prompt = prompts.get(id);
      if (!active && !(fold && prompt && page.rows.get(id).text.includes(prompt))) {
        marker?.remove();
        markers.delete(id);
        continue;
      }
      if (!marker) {
        marker = document.createElement('button');
        marker.className = 'activity-toggle';
        marker.type = 'button';
        markers.set(id, marker);
      }
      const host = hosts.get(id) ?? editor;
      if (marker.parentElement !== host) host.append(marker);
      marker.prompt = prompt;
      if (marker.disabled !== active) {
        marker.disabled = active;
        if (active) marker.append(find('#spinner').content.cloneNode(true));
        else marker.replaceChildren();
      }
      marker.classList.toggle('alternate', active && ordinal++ % 2 === 1);
      const label = fold ? items.map(item => item.querySelector('summary > span')?.textContent).join(' · ') : running.get(id);
      marker.title = active && page.usage ? label + ' · ' + page.usage : label;
      marker.setAttribute('aria-label', label);
      marker.setAttribute('aria-expanded', String(open));
      marker.onclick = () => { open ? expanded.delete(atom) : expanded.add(atom); place(); };
    }
    align();
  }

  function focus(position) {
    draft = '';
    input.focus({ preventScroll: true });
    display(position);
    input.form.scrollIntoView({ block: 'nearest' });
  }

  find('#transcript').addEventListener('click', event => {
    if (event.target.id !== 'transcript' || !page || !getSelection().isCollapsed) return;
    focus(page.text.length);
  });

  lines.onclick = preview.onclick = before.onclick = after.onclick = event => {
    const el = event.target.closest('[data-row],#reading,.excerpt');
    if (!el || event.target.closest('a,button,summary') || event.button || !getSelection().isCollapsed) return;
    event.preventDefault();
    focus(point(event, el));
  };

  function startOf(el) {
    return el.dataset.row === undefined ? el.start : page.rows.get(el.dataset.row).start;
  }

  function point(event, el) {
    const text = el.source;
    const range = document.caretPositionFromPoint?.(event.clientX, event.clientY);
    const caret = range ?? document.caretRangeFromPoint?.(event.clientX, event.clientY);
    const node = range?.offsetNode ?? caret?.startContainer;
    let pos = text.length;
    if (node && el.contains(node)) {
      const start = document.createRange();
      start.selectNodeContents(el);
      start.setEnd(node, range?.offset ?? caret.startOffset);
      pos = start.toString().length;
      if (el.textContent !== text && node.nodeType === Node.TEXT_NODE) {
        for (const part of fragments(el, text)) {
          if (part.node !== node) continue;
          pos = part.start + (range?.offset ?? caret.startOffset);
          break;
        }
      }
    }
    return startOf(el) + Math.min(pos, text.length);
  }

  let insertion;
  function exposeSource() {
    if (!formattedCaret) return;
    frame(true);
    write([first]);
    resize();
  }
  function invert(event, redo) {
    event.preventDefault();
    const position = page.invert(redo);
    if (position !== undefined) {
      display(position);
      flush(page);
    }
  }

  input.addEventListener('keydown', event => {
    if (!draft && !composing && (event.metaKey || event.ctrlKey) && !event.altKey) {
      const key = event.key.toLowerCase();
      if (key === 'z' || key === 'y') invert(event, key === 'y' || event.shiftKey);
      else if (key === 'a') {
        event.preventDefault();
        display(0, page.text.length);
      } else if (key === 'home' || key === 'end' || (event.metaKey && ['arrowup', 'arrowdown'].includes(key))) {
        event.preventDefault();
        const end = key === 'home' || key === 'arrowup' ? 0 : page.text.length;
        const anchor = input.selectionDirection === 'backward' ? surface.end : surface.start;
        const start = event.shiftKey ? anchor : end;
        display(Math.min(start, end), Math.max(start, end), start > end ? 'backward' : 'forward');
        input.form.scrollIntoView({ block: end ? 'end' : 'start' });
      }
    }
  });
  input.addEventListener('compositionstart', exposeSource);
  input.addEventListener('beforeinput', event => {
    // Keep the caret solid between keystrokes and resume blinking when typing stops.
    for (const blink of tail.getAnimations({ subtree: true })) blink.currentTime = 0;
    if (!draft && !composing && event.cancelable && event.inputType.startsWith('history')) {
      invert(event, event.inputType === 'historyRedo');
      return;
    }
    exposeSource();
    insertion = event.inputType.startsWith('insert') ? surface.start : undefined;
  });

  function edit(event) {
    if (formattedCaret) { formattedCaret = false; preview.hidden = true; }
    if (composing) {
      content.textContent = surface.value.slice(ink.start, ink.end + surface.value.length - page.text.length);
      ink.removeAttribute('data-tail');
      stack();
      return;
    }
    const { value, start: caret } = surface;
    const line = directive(value.slice(0, caret));
    draft = line?.startsWith('/') && (!value[caret] || value[caret] === '\n') ? line : '';
    offset = caret - draft.length;
    page.replace(draft ? value.slice(0, offset) + value.slice(caret) : value, Math.min(insertion ?? offset, offset));
    insertion = undefined;
    if (first === last && page.anchor(offset).row === first) {
      write([first]);
      if (first.prompt || markers.has(first.id)) place();
    } else arrange();
    flush(page);
  }

  function mark() {
    if (!online || !page?.session || composing) return;
    const start = page.anchor(position(surface.start)).id;
    const end = page.anchor(position(surface.end)).id;
    const backward = input.selectionDirection === 'backward';
    return { session: page.session, anchor: backward ? end : start, caret: backward ? start : end };
  }

  // The DOM is grouped by viewport, not document order. Highlight each painted
  // fragment independently without disturbing the native textarea selection.
  function highlight(a, b) {
    const [left, right] = a.position < b.position ? [a, b] : [b, a];
    function shade(el) {
      const index = pos => pos - startOf(el) + (el === ink && pos > offset ? draft.length : 0);
      const from = index(left.position), to = index(right.position);
      for (const { node, start, end } of fragments(el, el.source)) {
        if (start >= to) break;
        if (end > from) {
          const range = document.createRange();
          range.setStart(node, Math.max(0, from - start));
          range.setEnd(node, Math.min(to, end) - start);
          ranges.add(range);
        }
      }
    }
    for (let i = left.row.order; i <= right.row.order; ++i) {
      if (i < first.order || i > last.order) shade(hosts.get(page.lines[i - 1].id));
      else {
        if (!before.hidden) shade(before);
        shade(preview.hidden ? ink : preview);
        if (!after.hidden) shade(after);
        i = last.order;
      }
    }
  }

  let drawing;
  function drawPeers() {
    if (drawing || (!peers.size && !formattedCaret && !local.parentNode)) return;
    drawing = requestAnimationFrame(() => {
      drawing = null;
      ranges.clear();
      const showLocal = formattedCaret && !preview.hidden && document.activeElement === input;
      if (!showLocal) local.remove();
      for (const cursor of showLocal ? [local, ...peers.values()] : peers.values()) {
        const atom = cursor === local ? { row: first, position: surface.start } : page.atom(cursor.caret);
        if (!atom?.row) { cursor.remove(); continue; }
        const anchor = cursor.anchor !== undefined && page.atom(cursor.anchor);
        if (anchor?.row && anchor.position !== atom.position) highlight(anchor, atom);
        const pos = atom.position;
        let el;
        if (atom.row.order < first.order || atom.row.order > last.order) {
          el = hosts.get(atom.row.id);
        } else if (pos < ink.start) el = before;
        else if (pos > position(ink.end)) el = after;
        else el = preview.hidden ? ink : preview;
        if (!el) { cursor.remove(); continue; }
        const index = pos - startOf(el) + (el === ink && pos > offset ? draft.length : 0);
        // Measure the actual painted text so wrapping and Markdown use the same layout.
        let rect;
        if (el === ink && index === ink.source.length) rect = tail.getBoundingClientRect();
        else {
          let target;
          for (const part of fragments(el, el.source)) {
            target = part;
            if (index <= part.end) break;
          }
          if (target) {
            const { node, start, end } = target;
            const range = document.createRange();
            range.setStart(node, Math.max(0, Math.min(index, end) - start));
            range.collapse(true);
            rect = range.getBoundingClientRect();
          }
        }
        const box = el.getBoundingClientRect();
        const height = rect?.height || parseFloat(getComputedStyle(el).fontSize);
        // Leave the native caret visible when both writers are at the same offset.
        const shared = el === ink && input === document.activeElement &&
          surface.start === surface.end && surface.start === ink.start + index;
        const left = rect?.height ? rect.left - box.left : 0;
        cursor.style.left = `${left + (shared ? 3 : 0)}px`;
        cursor.style.top = `${rect?.height ? rect.top - box.top : 0}px`;
        cursor.style.height = `${height}px`;
        if (cursor.parentNode !== el) el.append(cursor);
      }
    });
  }

  function merge(edits, initial, registered = false, bookmark) {
    const a = page.anchor(position(surface.start)), b = page.anchor(position(surface.end));
    const slash = page.anchor(offset);
    const touched = page.receive(edits, initial || registered);
    if (!touched || touched.size) {
      offset = slash.position;
      if (initial && bookmark) {
        const position = id => page.atom(id).position;
        display(position(bookmark.start), position(bookmark.end), bookmark.direction);
        if (bookmark.focused) input.focus({ preventScroll: true });
      } else if (initial) display(page.text.length);
      else display(a.position + draft.length, b.position + draft.length, input.selectionDirection, touched);
    }
  }

  // Run an explicit selection, otherwise the paragraph at the caret. A blank
  // line, a prior submission or a reply ends a paragraph.
  function target() {
    const { value, start, end } = surface;
    if (!page) return { text: '' };
    if (start !== end) return { text: value.slice(start, end), end };
    if (draft) return { text: draft, end: offset };
    const row = page.anchor(start).row;
    // Only send the user's insertion, not the surrounding assistant prose.
    const leftAgent = row.chars.findLast(atom => atom.agent && atom.position <= start);
    const rightAgent = row.chars.find(atom => atom.agent && atom.position > start);
    if (leftAgent || rightAgent) {
      const from = leftAgent?.position ?? row.start;
      const end = rightAgent ? rightAgent.position - rightAgent.char.length : row.end;
      const { turn } = page.entries.get((leftAgent ?? rightAgent).entry);
      return { text: comment(value.slice(from, end)), from, end, turn };
    }
    const before = value.slice(row.start, start);
    const line = directive(before);
    if (line && (start === row.end || value[start] === '\n')) return { text: line, end: start };
    if (before.endsWith('\n') && value[start] === '\n') return { text: '', end: start };
    const left = before.lastIndexOf('\n\n');
    const right = value.slice(start, row.end).indexOf('\n\n');
    const stop = right < 0 ? row.end : start + right;
    return { text: value.slice(row.start + (left < 0 ? 0 : left + 2), stop), end: stop };
  }

  input.oncompositionstart = () => { composing = { edits: [], registered: false }; };
  input.oncompositionend = () => {
    const { edits, registered } = composing;
    composing = null;
    edit();
    merge(edits, false, registered);
  };
  input.addEventListener('input', edit);
  function preserve() {
    for (const book of pages.values()) {
      if (book.pending.length) sessionStorage.setItem(key(book.session), JSON.stringify({ edits: book.pending, rows: rows(book), expires: book.expires }));
    }
  }
  window.addEventListener('beforeunload', preserve);
  document.addEventListener('visibilitychange', () => { if (document.hidden) preserve(); });

  return {
    drop(event, row) {
      if (!page || composing || draft) return;
      if (!row) return focus(page.text.length);
      if (row.dataset.row !== undefined) return focus(point(event, row));
      const part = event.target.closest('.excerpt');
      if (part) return focus(point(event, part));
      if (!event.target.closest('.editing, #reading')) return;
      // Hit-test the painted text rather than the transparent full-page textarea.
      input.style.pointerEvents = 'none';
      ink.style.pointerEvents = 'auto';
      const at = point(event, preview.hidden ? ink : preview);
      input.style.removeProperty('pointer-events');
      ink.style.removeProperty('pointer-events');
      if (at < surface.start || at > surface.end) focus(at);
    },
    async control(session, value) {
      const active = page.session === session;
      const pending = page.starting.size + page.pending.length;
      if (online && active && !composing && !draft && !pending) {
        const book = page, a = page.anchor(surface.start), b = page.anchor(surface.end);
        const result = book.control(JSON.parse(value));
        if (book.pending.length) {
          display(a.position, b.position, input.selectionDirection);
          place();
          changed();
          await flush(book);
        }
        return result;
      } else {
        return { online, active, pending, composing: Boolean(composing), draft: Boolean(draft) };
      }
    },
    begin() {
      syncPeers({});
      online = rich = false;
      page = new Page('', client);
      lines.replaceChildren();
      draft = '';
      offset = 0;
      input.disabled = false;
      display(0);
      if (!matchMedia('(pointer: coarse)').matches) input.focus({ preventScroll: true });
    },
    connect(value, formatted) {
      const resumed = formatted && !rich;
      online = value;
      rich = formatted;
      if (resumed) {
        for (const [id, el] of hosts) render(el, page.rows.get(id));
        frame();
        if (document.activeElement !== input) read();
      }
      if (value) { pages.forEach(flush); share(); }
    },
    async submit(session, anchor, payload) {
      const book = pages.get(session);
      const headers = { ...payload.headers, 'X-JF-Anchor': encodeURIComponent(anchor) };
      if (payload.body instanceof FormData) {
        await flush(book);
        return request('/runs', { method: 'POST', headers, body: payload.body }, session);
      }
      // Dispatch now, even if the last keystroke is still in flight. Fetch limits
      // keepalive bodies to 64 KiB; larger pastes need an ordinary request.
      const edits = book.pending.slice();
      const body = JSON.stringify({ text: payload.body, edits });
      headers['Content-Type'] = 'application/json';
      const result = await request('/runs', { method: 'POST', headers, body, keepalive: new Blob([body]).size <= 64 * 1024 }, session);
      acknowledge(book, edits);
      return result;
    },
    bookmark() {
      const id = index => page.anchor(position(index)).id;
      return { start: id(surface.start), end: id(surface.end), direction: input.selectionDirection, focused: document.activeElement === input };
    },
    forget() { pages.clear(); },
    rows(format) { return rows(page, format); },
    presence(session) { return pages.get(session)?.presence ?? 0; },
    revision(session) { return pages.get(session)?.revision ?? 0; },
    apply(view, expires, bookmark, rows = messages.children) {
      const initial = page?.session !== view.active;
      const typed = !page?.session && surface.value;
      const queued = page?.queued;
      const { start: selectionStart, end: selectionEnd } = surface;
      const { selectionDirection } = input;
      if (initial) {
        page = pages.get(view.active);
        if (!page) {
          page = new Page(view.active, client);
          page.expires = expires;
          const saved = recovery(view.active, expires);
          if (saved) page.pending = saved.edits.map(edit => ({ ...edit, client }));
          pages.set(view.active, page);
        }
        for (const entry of view.entries ?? []) if (!page.entries.has(entry.id)) page.add(entry);
        syncPeers({});
        lines.replaceChildren();
        composing = null;
        draft = '';
      }
      if (!('delta' in view)) page.usage = view.usage;
      const registered = !('delta' in view) && page.register(rows);
      if (composing) {
        composing.edits.push(...view.edits);
        composing.registered ||= registered;
      } else merge(initial ? view.edits.concat(page.pending) : view.edits, initial, registered, !typed && bookmark);
      if (typed) {
        const end = page.anchor(page.text.length);
        if (end.row.text) display(page.edit(end.id, [], boundary).position);
        const start = page.text.length;
        this.command(typed);
        if (queued) queued.end += start;
        surface.select(start + selectionStart, start + selectionEnd, selectionDirection);
      }
      if (view.carets) {
        page.presence = view.presence;
        syncPeers(view.carets, view.selections);
      }
      page.revision = view.revision;
      if (initial && !surface.value && !document.querySelector('dialog[open]') && !matchMedia('(pointer: coarse)').matches) input.focus({ preventScroll: true });
      if (!('delta' in view)) place();
    },
    passage() {
      const passage = target();
      if (passage.turn) {
        const { from, end } = passage, { value } = surface;
        const left = value.slice(value.lastIndexOf('\n', from - 1) + 1, from);
        const stop = value.indexOf('\n', end);
        passage.quote = (left + value.slice(end, stop < 0 ? value.length : stop)).trim();
      }
      if (!page.session) {
        page.queued = passage;
        if (draft) changed();
        else this.stage(false, 0, passage);
      }
      return passage;
    },
    get queued() { return page?.queued; },
    get text() { return target().text; },
    get atEnd() { return surface.end === surface.value.length; },
    get active() { return first?.id; },
    get position() { return surface.start - first.start; },
    command(text) {
      const start = draft ? offset : surface.start;
      const end = draft ? offset + draft.length : surface.end;
      const prefix = text && start && surface.value[start - 1] !== '\n' ? '\n' : '';
      surface.replace(prefix + text, start, end);
      input.focus();
      edit();
    },
    insert(session, row, pos, text) {
      const book = pages.get(session), line = book.rows.get(row);
      const before = line.text.slice(0, pos), after = line.text.slice(pos);
      const value = (/\S$/.test(before) ? ' ' : '') + text + (/^\S/.test(after) ? ' ' : '');
      const caret = book.edit(book.anchor(line.start + pos).id, [], value);
      if (book === page) display(caret.position);
      flush(book);
    },
    stage(command, files, { text, end }) {
      if (command) { this.command(''); return; }
      draft = '';
      page.replace(surface.value, end);
      const continued = surface.end > end && page.anchor(surface.end);
      const next = page.text[end] === '\n' ? page.anchor(end + 1) : null;
      // An answer's closing break belongs to its parent, not a comment on
      // its final line. Keep it and insert the new turn inside the answer.
      const existing = next?.char === boundary && !next.prompt && !next.entry;
      const anchor = existing ? next : page.edit(page.anchor(end).id, next?.char === '\n' ? [next.id] : [], boundary);
      page.starting.set(anchor, { prompt: text.trim(), status: files ? 'Uploading attachments' : 'Sending' });
      focus(continued ? continued.position : existing ? end : anchor.position);
      return anchor.id;
    },
    reject(session, anchor) {
      const book = pages.get(session);
      if (book.starting.delete(book.atom(anchor)) && book === page) place();
    },
    key(event) {
      if (event.key !== 'Escape') return false;
      input.blur();
      return true;
    },
  };
}
