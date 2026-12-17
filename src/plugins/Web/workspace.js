export function plainMessage(text, user) {
  const row = document.createElement('article');
  row.className = user ? 'message plain user' : 'message plain assistant';
  row.setAttribute('aria-label', user ? 'Your message' : 'Assistant response');
  row.textContent = text;
  return row;
}

export function workspace(transcript) {
  const messages = transcript.querySelector('#messages');
  const stream = transcript.querySelector('#streaming');
  const prefix = row => row.querySelector('[data-stream-prefix]');
  const tail = row => row.querySelector('[data-stream-tail]');
  const conversation = transcript.querySelector('#conversation-content');
  const turns = new Map();
  let session, clockFrame;

  window.addEventListener('message', event => {
    const height = event.data?.jfViewHeight;
    if (event.origin !== 'null' || !Number.isFinite(height) || height <= 0) return;
    const frame = [...transcript.querySelectorAll('iframe.agent-view')].find(node => node.contentWindow === event.source);
    frame?.style.setProperty('--view-height', `${height}px`);
  });

  function reconcile(items, previous) {
    const after = previous.at(-1)?.nextElementSibling ?? null;
    // Retire stale rows first: reinserting the following iframes restarts playback.
    const rows = new Map(items.map(({ id }) => [id, null]));
    for (const child of previous) {
      const { id } = child.dataset;
      if (rows.has(id)) rows.set(id, child);
      else child.remove();
    }
    let position = previous.find(row => row.parentNode) ?? after;
    const updated = [];
    for (const { id, html, turn } of items) {
      let node = rows.get(id);
      if (!node) {
        node = document.createElement('div');
        node.dataset.id = id;
      }
      node.dataset.turn = turn;
      if (node.html !== html) {
        const expanded = new Set([...node.querySelectorAll('[data-tool][open]')].map(row => row.dataset.tool));
        node.html = html;
        node.innerHTML = html;
        if (id.startsWith('message-stream-')) positionCursor(node.firstElementChild);
        for (const row of node.querySelectorAll('[data-tool]')) row.open = expanded.has(row.dataset.tool);
      }
      if (node !== position) messages.insertBefore(node, position);
      position = node.nextElementSibling;
      updated.push(node);
    }
    return updated;
  }

  function group(id, rows) {
    turns.set(id, rows);
    // Plain journal text lives in #lines. Only mixed groups need placement
    // alongside the editor (streams, tools, attachments and custom outputs).
    const plain = rows.every(row => row.matches(':has(> [data-message-type]:only-child .message-copy:not([data-copy=""])):not(:has(.sent-files))'));
    for (const row of rows) {
      row.classList.toggle('archived', plain);
      row.hidden = plain;
    }
  }

  function clocks(now) {
    cancelAnimationFrame(clockFrame);
    const active = messages.querySelectorAll('[data-start-ms]');
    if (!active.length) return;
    const offset = now - performance.now();
    function draw() {
      const time = performance.now() + offset;
      for (const node of active) {
        const tenths = Math.floor((time - node.dataset.startMs) / 100);
        if (node.tenths === tenths) continue;
        node.tenths = tenths;
        node.textContent = (tenths / 10).toFixed(1);
      }
      clockFrame = requestAnimationFrame(draw);
    }
    draw();
  }

  function positionCursor(row) {
    const block = prefix(row).lastElementChild;
    const end = block?.matches('ul,ol') ? block.lastElementChild.lastElementChild : block;
    const line = !tail(row).textContent && end?.matches('p,h1,h2,h3,h4,h5,h6');
    (line ? end : row).append(row.cursor ??= row.querySelector('.streaming-cursor'));
  }

  function streamContent(row, { html, text }) {
    const body = prefix(row);
    const changed = body.html !== html || tail(row).textContent !== text;
    if (body.html !== html) {
      body.html = html;
      // Preserve completed blocks (and their scroll state) across frames.
      row.cursor?.remove();
      const template = document.createElement('template');
      template.innerHTML = html;
      const next = template.content;
      let old = body.firstChild;
      while (old && old.isEqualNode(next.firstChild)) {
        old = old.nextSibling;
        next.firstChild.remove();
      }
      while (old) {
        const sibling = old.nextSibling;
        old.remove();
        old = sibling;
      }
      body.append(next);
    }
    tail(row).textContent = text;
    if (changed) positionCursor(row);
    return changed;
  }

  return {
    clear() {
      cancelAnimationFrame(clockFrame);
      turns.clear();
      messages.replaceChildren();
      conversation.hidden = true;
    },
    show(view) {
      if (session !== view.active) {
        session = view.active;
        this.clear();
      }
      const streamed = streamContent(stream, view.streaming);
      const moved = messages.childElementCount !== view.timeline.length || streamed;
      turns.clear();
      for (const row of reconcile(view.timeline, [...messages.children])) {
        const id = row.dataset.turn.split(':', 1)[0];
        if (!turns.has(id)) turns.set(id, []);
        turns.get(id).push(row);
      }
      for (const [id, rows] of turns) group(id, rows);
      clocks(view.now_ms);
      stream.hidden = !prefix(stream).childElementCount && !tail(stream).textContent;
      conversation.hidden = !view.timeline.length && stream.hidden;
      return moved;
    },
    update({ updates, now_ms }) {
      const changed = [];
      for (const { id, timeline } of updates) {
        const rows = reconcile(timeline, turns.get(id) ?? []);
        group(id, rows);
        changed.push(...rows);
      }
      clocks(now_ms);
      conversation.hidden = !messages.childElementCount && stream.hidden;
      return changed;
    },
    append(delta, id) {
      const row = id ? document.getElementById(`message-stream-${id}`) : stream;
      if (row) {
        if (typeof delta === 'string') {
          const text = tail(row);
          if (text.lastChild) text.lastChild.appendData(delta);
          else text.textContent = delta;
        } else streamContent(row, delta);
        row.hidden = conversation.hidden = false;
      }
    },
  };
}
