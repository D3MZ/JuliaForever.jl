// Presence is ephemeral. Coalesce motion while a request is in flight;
// the next publication reads the live selection rather than a stale queue.
export function presence(client, request, current, draw) {
  const peers = new Map(), ranges = new Highlight();
  CSS.highlights.set('jf-selection', ranges);
  let sent, publishing, pending;
  function share() {
    if (publishing) { pending = true; return; }
    const mark = current();
    if (!mark || document.hidden) return;
    const { session, anchor, caret } = mark;
    if (sent?.session === session && sent.anchor === anchor && sent.caret === caret) return;
    sent = mark;
    const headers = anchor === caret ? {} : { 'X-JF-Anchor': encodeURIComponent(anchor) };
    publishing = request('/caret', { method: 'POST', headers, body: JSON.stringify(caret) }, session)
      .finally(() => {
        publishing = null;
        if (pending) { pending = false; share(); }
      });
  }
  function heartbeat() { sent = null; share(); }
  setInterval(heartbeat, Number(document.body.dataset.heartbeat) * 1000);
  document.addEventListener('visibilitychange', heartbeat);
  window.addEventListener('pagehide', () => {
    const mark = current();
    if (mark) request('/caret', { method: 'POST', body: 'null', keepalive: true }, mark.session);
  });

  function syncPeers(carets, selections) {
    for (const [id, cursor] of peers) if (!Object.hasOwn(carets, id)) {
      cursor.remove();
      peers.delete(id);
    }
    for (const [id, caret] of Object.entries(carets)) {
      if (id === client) continue;
      if (!peers.has(id)) {
        const cursor = document.createElement('span');
        cursor.className = 'peer';
        cursor.setAttribute('aria-hidden', 'true');
        cursor.style.setProperty('--hue', parseInt(id.slice(0, 4), 16) % 360);
        peers.set(id, cursor);
      }
      const cursor = peers.get(id);
      cursor.anchor = selections[id];
      cursor.caret = caret;
    }
    ranges.clear();
    draw();
  }

  return { share, syncPeers, peers, ranges };
}
