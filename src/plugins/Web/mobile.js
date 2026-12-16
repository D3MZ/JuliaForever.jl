import { clearRecovery, recovery, paint } from './notebook.js';

const find = selector => document.querySelector(selector);

export function mobile(sidebar, scrolldown) {
  if ('serviceWorker' in navigator) navigator.serviceWorker.register('/worker.js').catch(console.error);
  const viewport = window.visualViewport;
  const resize = () => {
    if (viewport.scale !== 1) return;
    const style = document.documentElement.style;
    style.setProperty('--app-height', `${viewport.height}px`);
    style.setProperty('--app-top', `${viewport.offsetTop}px`);
    requestAnimationFrame(scrolldown);
  };
  if (viewport) {
    viewport.addEventListener('resize', resize);
    viewport.addEventListener('scroll', resize);
    resize();
  }
  let start;
  document.addEventListener('touchstart', event => {
    start = event.touches.length === 1 && !event.target.closest('input,textarea,pre,.table-scroll,dialog') ? event.touches[0] : null;
  }, { passive: true });
  document.addEventListener('touchend', event => {
    if (!start || event.touches.length) return;
    const end = event.changedTouches[0];
    const dx = end.clientX - start.clientX, dy = end.clientY - start.clientY;
    if (Math.abs(dx) > Math.max(innerWidth * .15, 2 * Math.abs(dy)) && (dx < 0 || start.clientX < innerWidth * .2)) sidebar(dx > 0);
    start = null;
  }, { passive: true });
}

// Preserve the server's block structure without replaying HTML, links or actions.
const elements = new Set('p br hr h1 h2 h3 h4 h5 h6 blockquote aside strong em sup code pre div span ul ol li table thead tbody tr th td figure figcaption meter'.split(' '));
const styles = new Set('table-scroll code-block code-heading markdown-note reply-visual reply-bars visual-reading visual-source visual-notice'.split(' '));
const outlines = new WeakMap();

function outline(node) {
  if (node.nodeType === Node.TEXT_NODE) return node.data;
  if (node.localName === 'img') return node.alt;
  if (node.localName === 'button') return '';
  if (node.localName === 'meter') return { tag: 'meter', max: node.max, value: node.value };
  return { tag: node.localName, classes: [...node.classList], children: Array.from(node.childNodes, outline) };
}

function blocks(body) {
  if (!body?.querySelector(':not(p)')) return;
  if (!outlines.has(body)) outlines.set(body, Array.from(body.childNodes, outline));
  return outlines.get(body);
}

function restore(node) {
  if (typeof node === 'string') return node;
  const el = document.createElement(elements.has(node.tag) ? node.tag : 'span');
  if (node.tag === 'meter') {
    el.max = node.max;
    el.value = node.value;
  } else {
    el.classList.add(...node.classes.filter(name => styles.has(name)));
    el.append(...node.children.map(restore));
  }
  return el;
}

const store = 'jf-conversations';
const key = id => `/cached/${encodeURIComponent(id)}`;
// Legacy snapshots stored replies separately, even after deletion from the notebook.
const readable = entry => entry?.rows && !entry.messages?.length && (!entry.expires || entry.expires * 1000 > Date.now());
export async function forget() {
  clearRecovery();
  if ('caches' in window) await caches.delete(store);
}
export async function remember(view, expires, book, switched) {
  if (!('caches' in window)) return;
  const { active, title, theme } = view;
  const snapshot = Response.json({ active, title, theme, rows: book.rows(blocks), expires });
  const cache = await caches.open(store);
  await cache.put(key(active), snapshot);
  if (switched) await cache.put('/last', Response.json(active));
}
export async function lastChat() {
  if ('caches' in window) return (await (await caches.open(store)).match('/last'))?.json();
}
export async function reopen(id, show) {
  if (!('caches' in window)) return;
  const cache = await caches.open(store);
  const active = id || await lastChat();
  if (!active) return;
  const entry = await (await cache.match(key(active)))?.json();
  if (!readable(entry)) return;
  // An online reload only needs this page. The live view supplies the sidebar.
  if (navigator.onLine) return show(entry, [entry]);
  const keys = await cache.keys();
  const chats = await Promise.all(keys.filter(item => item.url.includes('/cached/')).map(async item => (await cache.match(item)).json()));
  show(entry, chats.filter(readable));
}
export function preview(entry, chats, select) {
  find('#session-count').textContent = chats.length;
  const list = find('#sessions');
  list.replaceChildren();
  for (const chat of chats) {
    const button = document.createElement('button');
    button.className = 'session-button';
    const title = document.createElement('span');
    title.className = 'session-name';
    title.textContent = chat.title;
    button.append(title);
    button.setAttribute('aria-current', String(entry.active === chat.active));
    button.onclick = () => select(chat.active);
    list.append(button);
  }
  find('#session-title').textContent = entry.title;
  const reader = document.createElement('div');
  reader.className = 'messages';
  reader.id = 'cached';
  for (const { text, order, spans, blocks } of recovery(entry.active, entry.expires)?.rows ?? entry.rows) {
    const el = document.createElement('div');
    el.className = 'writing content-body';
    el.classList.toggle('passage', order > 2 && spans?.[0]?.start !== 0);
    if (blocks) el.append(...blocks.map(restore));
    else el.textContent = text;
    if (spans) paint(el, text, spans);
    el.style.order = order;
    reader.append(el);
  }
  find('#cached')?.remove();
  find('#message').disabled = true;
  find('#conversation-content').hidden = true;
  find('#screen-panels').hidden = true;
  find('#transcript').prepend(reader);
}
