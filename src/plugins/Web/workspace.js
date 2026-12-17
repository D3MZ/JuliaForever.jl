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
  let session, clockFrame;

  window.addEventListener('message', event => {
    const height = event.data?.jfViewHeight;
    if (event.origin !== 'null' || !Number.isFinite(height) || height <= 0) return;
    const frame = [...transcript.querySelectorAll('iframe.agent-view')].find(node => node.contentWindow === event.source);
    frame?.style.setProperty('--view-height', `${height}px`);
  });

  function reconcile(items) {
    // Retire stale rows first: reinserting the following iframes restarts playback.
    const rows = new Map(items.map(({ id }) => [id, null]));
    for (const child of [...messages.children]) {
      const { id } = child.dataset;
      if (rows.has(id)) rows.set(id, child);
      else child.remove();
    }
    let position = messages.firstElementChild;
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
      reconcile(view.timeline);
      clocks(view.now_ms);
      stream.hidden = !prefix(stream).childElementCount && !tail(stream).textContent;
      conversation.hidden = !view.timeline.length && stream.hidden;
      return moved;
    },
    append(delta, id) {
      const row = id ? document.getElementById(`message-stream-${id}`) : stream;
      if (row) {
        if (typeof delta === 'string') tail(row).append(document.createTextNode(delta));
        else streamContent(row, delta);
        row.hidden = conversation.hidden = false;
      }
    },
  };
}
