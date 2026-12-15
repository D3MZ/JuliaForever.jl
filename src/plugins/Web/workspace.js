export function workspace(transcript) {
  const messages = transcript.querySelector('#messages');
  const panels = transcript.querySelector('#screen-panels');
  const stream = transcript.querySelector('#streaming');
  const prefix = row => row.querySelector('[data-stream-prefix]');
  const tail = row => row.querySelector('[data-stream-tail]');
  const conversation = transcript.querySelector('#conversation-content');
  const outbox = transcript.querySelector('#outbox');
  const resetView = document.querySelector('#reset-workspace');
  let session, clockFrame, timeline = [], panelViews = [];

  window.addEventListener('message', event => {
    const height = event.data?.jfViewHeight;
    if (event.origin !== 'null' || !Number.isFinite(height) || height <= 0) return;
    const frame = [...transcript.querySelectorAll('iframe.agent-view')].find(node => node.contentWindow === event.source);
    frame?.style.setProperty('--view-height', `${height}px`);
  });

  function reconcile(target, items) {
    const old = new Map([...target.children].map(child => [child.dataset.id, child]));
    let position = target.firstElementChild;
    for (const { id, html, name } of items) {
      let node = old.get(id);
      if (node) old.delete(id);
      else {
        node = document.createElement('div');
        node.dataset.id = id;
        if (name) node.dataset.panel = name;
      }
      if (node.html !== html) {
        const expanded = new Set([...node.querySelectorAll('[data-tool][open]')].map(row => row.dataset.tool));
        node.html = html;
        node.innerHTML = html;
        for (const row of node.querySelectorAll('[data-tool]')) row.open = expanded.has(row.dataset.tool);
      }
      if (node !== position) target.insertBefore(node, position);
      position = node.nextElementSibling;
    }
    for (const node of old.values()) node.remove();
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

  function streamContent(row, { html, text }) {
    const body = prefix(row);
    const changed = body.html !== html || tail(row).textContent !== text;
    if (body.html !== html) {
      body.html = html;
      body.innerHTML = html;
    }
    tail(row).textContent = text;
    return changed;
  }

  function visibility() {
    const takeover = panelViews.some(view => view.name === 'workspace');
    const streaming = Boolean(prefix(stream).childElementCount || tail(stream).textContent);
    const populated = Boolean(timeline.length || streaming || outbox.childElementCount);
    panels.hidden = !panelViews.length;
    panels.dataset.takeover = String(takeover);
    conversation.hidden = takeover || !populated;
    resetView.hidden = !panelViews.length && !timeline.some(item => !item.id.startsWith('message-'));
    stream.hidden = !streaming;
  }

  return {
    show(view) {
      if (session !== view.active) {
        session = view.active;
        messages.replaceChildren();
        panels.replaceChildren();
      }
      const streamed = streamContent(stream, view.streaming);
      const moved = timeline.length !== view.timeline.length || streamed;
      timeline = view.timeline;
      panelViews = view.panels;
      reconcile(messages, timeline);
      clocks(view.now_ms);
      reconcile(panels, panelViews);
      visibility();
      return moved;
    },
    append(delta, id) {
      const row = id ? document.getElementById(`message-stream-${id}`) : stream;
      if (row) {
        if (typeof delta === 'string') tail(row).append(document.createTextNode(delta));
        else streamContent(row, delta);
        row.hidden = false;
        conversation.hidden = panels.dataset.takeover === 'true';
      }
    },
    pending(staged) {
      outbox.replaceChildren();
      if (staged) {
        const row = document.createElement('article');
        row.className = 'pending-message';
        const label = document.createElement('strong');
        label.textContent = staged.files.length ? 'Uploading…' : 'Sending…';
        const content = document.createElement('span');
        content.textContent = staged.text || staged.files.map(entry => entry.file.name).join(', ');
        row.append(label, content);
        outbox.append(row);
      }
      visibility();
    },
    reset() {
      timeline = timeline.filter(item => item.id.startsWith('message-'));
      panelViews = [];
      reconcile(messages, timeline);
      reconcile(panels, panelViews);
      visibility();
    },
  };
}
