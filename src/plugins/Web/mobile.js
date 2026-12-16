import { plainMessage } from './workspace.js';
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

// The offline reader stores plain notebook text and completed messages, not HTML,
// tool arguments, pending decisions, command drafts, pairing links or event cursors.
const store = 'jf-conversations';
const key = id => `/cached/${encodeURIComponent(id)}`;
export async function forget() {
  clearRecovery();
  if ('caches' in window) await caches.delete(store);
}
export async function remember(view, expires, rows, switched) {
  if (!('caches' in window)) return;
  const { active, title } = view;
  const messages = [...document.querySelectorAll('#messages > div > [data-message-type]:not([hidden],.files-only)')].map(article => ({
    user: article.dataset.messageType === 'UserMessage', text: article.querySelector('.content-body')?.textContent,
    order: article.parentElement.style.order,
  })).filter(message => message.text);
  const cache = await caches.open(store);
  await cache.put(key(active), Response.json({ active, title, theme: view.theme, messages, rows, expires }));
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
  if (!entry || entry.expires && entry.expires * 1000 <= Date.now()) return;
  const keys = await cache.keys();
  const chats = await Promise.all(keys.filter(item => item.url.includes('/cached/')).map(async item => (await cache.match(item)).json()));
  show(entry, chats.filter(chat => !chat.expires || chat.expires * 1000 > Date.now()));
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
  for (const { text, user, order } of entry.messages) {
    const el = plainMessage(text, user);
    el.style.order = order;
    reader.append(el);
  }
  for (const { text, order, spans } of recovery(entry.active, entry.expires)?.rows ?? entry.rows ?? []) {
    const el = document.createElement('div');
    el.className = 'writing';
    el.classList.toggle('passage', order > 2 && spans?.[0]?.start !== 0);
    el.textContent = text;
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
