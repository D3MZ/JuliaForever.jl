export function workspace(transcript) {
  const messages = transcript.querySelector('#messages');
  const panels = transcript.querySelector('#screen-panels');
  const stream = transcript.querySelector('#streaming');
  const text = stream.querySelector('#stream-text').appendChild(document.createTextNode(''));
  const conversation = transcript.querySelector('#conversation-content');
  const outbox = transcript.querySelector('#outbox');
  const resetView = document.querySelector('#reset-workspace');
  let session, timeline = [], panelViews = [];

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
        node.html = html;
        node.innerHTML = html;
      }
      if (node !== position) target.insertBefore(node, position);
      position = node.nextElementSibling;
    }
    for (const node of old.values()) node.remove();
  }

  function visibility() {
    const takeover = panelViews.some(view => view.name === 'workspace');
    const populated = Boolean(timeline.length || text.length || outbox.childElementCount);
    panels.hidden = !panelViews.length;
    panels.dataset.takeover = String(takeover);
    conversation.hidden = takeover || !populated;
    resetView.hidden = !panelViews.length && !timeline.some(item => !item.id.startsWith('message-'));
    stream.hidden = !text.length;
  }

  return {
    show(view) {
      if (session !== view.active) {
        session = view.active;
        messages.replaceChildren();
        panels.replaceChildren();
      }
      const moved = timeline.length !== view.timeline.length || text.data !== view.streaming;
      timeline = view.timeline;
      panelViews = view.panels;
      reconcile(messages, timeline);
      reconcile(panels, panelViews);
      text.data = view.streaming;
      visibility();
      return moved;
    },
    append(delta, id) {
      const row = id ? document.getElementById(`message-stream-${id}`) : stream;
      if (row) {
        if (id) row.querySelector('[data-stream]').append(document.createTextNode(delta));
        else text.appendData(delta);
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
