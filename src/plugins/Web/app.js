import { composer, submission } from './composer.js';
import { notebook } from './notebook.js';
import { suggestions } from './suggestions.js';
import { workspace } from './workspace.js';
import { audio } from './audio.js';
import { remote, claim, showAuthorized, showLocked } from './access.js';
import { themes } from './themes.js';
import { controlsPanel } from './controls.js';
import { mobile, remember, reopen, preview, forget, lastChat } from './mobile.js';

const find = selector => document.querySelector(selector);
const message = find('#message');
const transcript = find('#transcript');
const dialogs = [...document.querySelectorAll('dialog')];
const patches = new Map(), outbox = new Map();
let selected = new URLSearchParams(location.search).get('session') ?? '';
let cursor = 0, revision = 0, filter = 'All', connected = false, closing = false, following = true, switching = false;
let current = { running: false, model: {}, interactions: [] }, subscription, toastTimer;
let streamFrame = 0;
const pendingDelta = new Map();
const drafts = composer(find('#composer'), message, controls, notify, open);
const screen = workspace(transcript);
const client = crypto.randomUUID();
let expires, instance, expiryTimer;
const book = notebook(message, client, request, notify, controls, disconnect);
const sound = audio(request, book, notify, controls, client);
const palette = suggestions(message, command, () => current);
const panel = controlsPanel(request, send, open, select, notify, refresh);
const appearance = themes(open, async theme => { await send(`/themes ${theme}`); await refresh(); }, notify);
drafts.select(selected);

async function request(path, options = {}, target = selected) {
  const response = await fetch(path, { ...options, headers: { 'X-JuliaForever': 'web', 'X-JF-Client': client, ...(instance && path.startsWith('/view/') ? { 'X-JF-Instance': instance } : {}), ...(target ? { 'X-JuliaForever-Session': encodeURIComponent(target) } : {}), ...options.headers } });
  if (!response.ok) {
    const result = await response.json().catch(() => ({}));
    const text = result.error ?? `Request failed (${response.status}).`;
    if (remote && response.status === 401) await lock(text);
    throw Object.assign(new Error(text), { status: response.status });
  }
  if (remote) {
    const expiry = Number(response.headers.get('X-JF-Expires'));
    if (expires !== expiry) expireAt(expiry);
  }
  return response.json();
}

function notify(text, error = false) {
  const toast = find('#toast');
  toast.textContent = text;
  toast.dataset.error = String(error);
  toast.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { toast.hidden = true; }, error ? 6000 : 2600);
}

function controls() {
  const draft = drafts.value(selected);
  const pending = outbox.get(selected);
  const running = current.active === selected && current.running;
  find('#send-button').disabled = !(book.text.trim() || draft.files.length) || !connected || switching || Boolean(pending) || (draft.files.length > 0 && !current.assets);
  find('#stop-button').hidden = !running;
  find('#attach-file').hidden = !current.assets;
  find('#microphone').hidden = !connected || Boolean(sound.status) || !find('#live-call').hidden || (find('#dictate-button').hidden && find('#voice-button').hidden);
  const context = find('#composer-context');
  const status = sound.status || (pending?.files.length ? 'Uploading attachments…' : '');
  if (context.textContent !== status) context.textContent = status;
}

function disconnect() {
  subscription?.abort();
  connect(false);
}

function connect(value) {
  connected = value;
  book.connect(value);
  const status = navigator.onLine ? 'Reconnecting…' : 'Offline';
  find('#connection-label').textContent = value ? 'Connected' : status;
  find('#connection-dot').dataset.status = value ? 'connected' : 'reconnecting';
  find('#notice-bar').hidden = value;
  find('#notice-bar').textContent = status;
  sound.configure(current.interactions, value);
}

function scrolldown() { if (following) transcript.scrollTop = transcript.scrollHeight; }

function applyDelta(view) {
  if (view.active !== current.active) return;
  cursor = view.cursor;
  if (!connected) connect(true);
  const append = (id, text) => {
    const pending = pendingDelta.get(id);
    pendingDelta.set(id, pending?.html !== undefined ? { html: pending.html, text: pending.text + text } : (pending ?? '') + text);
  };
  book.apply(view, expires);
  if (view.edits.length) cachePage(false);
  if (view.delta) append('', view.delta);
  for (const { id, text } of view.deltas ?? []) append(id, text);
  for (const { id, html, text } of view.visuals ?? []) pendingDelta.set(id, { html, text });
  if (!pendingDelta.size) return;
  if (!streamFrame) streamFrame = requestAnimationFrame(() => {
    streamFrame = 0;
    for (const [id, text] of pendingDelta) screen.append(text, id);
    const status = find('#run-status');
    if (pendingDelta.has('') && status && status.textContent !== 'Stopping') {
      status.textContent = 'Streaming';
      find('#run-dot').dataset.status = 'Streaming';
    }
    pendingDelta.clear();
    scrolldown();
  });
}

function apply(view) {
  if ('delta' in view) { applyDelta(view); return; }
  if (find('#cached')) { find('#cached').remove(); patches.clear(); }
  const switched = view.active !== current.active;
  const initial = current.active === undefined;
  if (streamFrame) cancelAnimationFrame(streamFrame);
  streamFrame = 0;
  pendingDelta.clear();
  for (const [id, html] of Object.entries(view.patches)) {
    const target = document.getElementById(id);
    if (!target || patches.get(id) === html) continue;
    const focused = id === 'component-list' && document.activeElement?.closest('[data-component]')?.dataset.component;
    target.innerHTML = html;
    if (focused) target.querySelector(`[data-component="${CSS.escape(focused)}"] [role=switch]`)?.focus();
    patches.set(id, html);
  }
  selected = view.active;
  cursor = view.cursor;
  current = view;
  instance = view.instance;
  showAuthorized();
  switching = false;
  transcript.removeAttribute('aria-busy');
  transcript.removeAttribute('data-switching');
  if (switched) {
    palette.hide();
    if (!initial) sound.stop();
    const url = new URL(location.href);
    url.searchParams.set('session', selected);
    history.replaceState(history.state, '', url);
  }
  document.title = view.title || 'Julia Forever';
  appearance.sync(view.theme);
  drafts.enable(view.assets);
  drafts.select(selected, initial);
  const changed = screen.show(view);
  message.disabled = false;
  book.apply(view, expires);
  for (const notice of view.notices ?? []) notify(notice);
  panel.apply(view);
  if (switched || changed) scrolldown();
  find('#jump-bottom').hidden = following || transcript.scrollHeight <= transcript.clientHeight;
  connect(true);
  cachePage(switched);
}

function cachePage(switched) {
  if (!remote || expires) remember(current, expires, book, switched).catch(console.error);
}

function viewpath(waiting = false, bootstrap = false) {
  const query = new URLSearchParams({ sessions: find('#session-search').value, components: find('#component-search').value, filter, commands: find('#command-search').value });
  query.set('revision', book.revision(selected));
  if (waiting) query.set('wait', 'true');
  return `/view${bootstrap ? '' : `/${cursor}`}?${query}`;
}

async function refresh(bootstrap = false) {
  const version = ++revision;
  subscription?.abort();
  const view = await request(viewpath(false, bootstrap));
  if (version === revision && view.cursor >= cursor) apply(view);
}

async function bootstrap() {
  cursor = 0;
  instance = undefined;
  try { await refresh(true); }
  catch (error) {
    if (error.status !== 400 || !selected) throw error;
    selected = '';
    await refresh(true);
  }
}

async function select(session) {
  if (session === selected) return;
  selected = session;
  if (!connected) { await cached(session); return; }
  switching = following = true;
  transcript.setAttribute('aria-busy', 'true');
  transcript.dataset.switching = '';
  message.disabled = true;
  controls();
  try { await refresh(); }
  catch (error) { notify(error.message, true); await bootstrap(); }
}

async function send(command) {
  const target = selected;
  const { session } = await request('/runs', { method: 'POST', ...submission({ text: command, files: [] }) }, target);
  if (selected === target && session && session !== target) await select(session);
}

async function submit(event) {
  event?.preventDefault();
  if (find('#send-button').disabled) return;
  palette.hide();
  const target = selected, text = book.text;
  const local = localAction(text.trim());
  if (local && !drafts.value().files.length) {
    book.command('');
    await local();
    return;
  }
  const action = !drafts.value().files.length && current.commands.some(item => item.name === text.trim().split(/\s/)[0]);
  const staged = drafts.stage(target, text);
  const anchor = book.stage(action);
  outbox.set(target, staged);
  following = book.atEnd;
  controls();
  scrolldown();
  try {
    const payload = submission(staged);
    if (anchor) {
      await book.save(target);
      payload.headers = { ...payload.headers, 'X-JF-Anchor': encodeURIComponent(anchor) };
    }
    const { session } = await request('/runs', { method: 'POST', ...payload }, target);
    drafts.release(staged);
    if (selected === target && session && session !== target) await select(session).catch(error => notify(error.message, true));
  } catch (error) {
    if (anchor) book.reject(target, anchor);
    drafts.restore(target, staged);
    if (action && selected === target && !book.text.startsWith('/')) book.command(text);
    notify(error.message, true);
  } finally {
    outbox.delete(target);
    controls();
  }
}

function sidebar(open) {
  find('#sidebar').dataset.open = String(open);
  find('#sidebar').inert = !open;
  find('#sidebar-scrim').hidden = !open;
  if (open) find('#new-session').focus();
}
function open(dialog) {
  sidebar(false);
  dialogs.filter(other => other !== dialog && other.open).forEach(other => other.close());
  if (!dialog.open) dialog.showModal();
}
function catalogue() { open(find('#components-dialog')); find('#close-components').focus(); }
function commands() { open(find('#commands-dialog')); find('#command-search').focus(); }
function newSession() { sidebar(false); return send('/new'); }
function model() { find('#model-input').value = current.model.id || ''; open(find('#model-dialog')); }

function localAction(text) {
  if (text === '/switch') return () => sidebar(true);
  if (['/schedules', '/devices', '/connections', '/policy', '/controls'].includes(text)) return panel.show;
  if (text === '/themes') return appearance.show;
  if (text === '/attach' && current.assets) return () => drafts.pick();
  if (text === '/dictate' && !find('#dictate-button').hidden) return () => sound.record(selected);
  if (text === '/voice' && !find('#voice-button').hidden) return () => sound.start(selected);
  if (text === '/components') return catalogue;
}

function command(value) {
  find('#commands-dialog').close();
  const action = localAction(value.trim());
  if (action || !value.endsWith(' ')) {
    if (book.text.startsWith('/')) book.command('');
    if (action) return action();
    return send(value).catch(error => notify(error.message, true));
  }
  book.command(value);
}

const actions = {
  session(button) { sidebar(false); return select(button.dataset.session); },
  async component(button) {
    const row = button.closest('[data-component]');
    const before = row.dataset.enabled;
    row.dataset.enabled = String(before !== 'true');
    button.setAttribute('aria-checked', row.dataset.enabled);
    button.setAttribute('aria-busy', 'true');
    button.disabled = true;
    try {
      await request(`/components/${encodeURIComponent(row.dataset.component)}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ enabled: row.dataset.enabled === 'true' }) });
      await refresh();
    } catch (error) {
      row.dataset.enabled = before;
      button.setAttribute('aria-checked', before);
      throw error;
    } finally { button.disabled = false; button.removeAttribute('aria-busy'); }
  },
  filter(button) {
    filter = button.dataset.filter;
    for (const choice of button.parentElement.children) choice.ariaPressed = String(choice === button);
    return refresh();
  },
  command(button) { return command(button.dataset.command); },
  async copy(button) { button.setAttribute('aria-busy', 'true'); try { await navigator.clipboard.writeText(button.dataset.copy); notify('Copied.'); } finally { button.removeAttribute('aria-busy'); } },
};
const buttons = {
  'new-session': newSession,
  'stop-button': () => { find('#run-status').textContent = 'Stopping'; return send('/cancel'); },
  'close-sidebar': () => sidebar(false), 'sidebar-scrim': () => sidebar(false),
  'components-button': catalogue, 'close-components': () => find('#components-dialog').close(),
  'commands-button': commands, microphone: palette.microphone, 'close-commands': () => find('#commands-dialog').close(),
  'model-button': model, 'close-model': () => find('#model-dialog').close(),
  'attach-file': () => drafts.pick(), 'close-attachment': () => find('#attachment-dialog').close(),
  'dictate-button': () => sound.record(selected), 'voice-button': () => sound.start(selected),
  'jump-bottom': () => { following = true; scrolldown(); find('#jump-bottom').hidden = true; },
};
document.addEventListener('click', async event => {
  const button = event.target.closest('button');
  if (!button || button.disabled) return;
  try { await (actions[button.dataset.action] ?? buttons[button.id])?.(button); }
  catch (error) { notify(error.message, true); refresh().catch(() => connect(false)); }
});
find('#composer').onsubmit = submit;
message.onkeydown = event => {
  if (event.isComposing) return;
  if (event.key === 'Enter' && (event.ctrlKey || event.metaKey)) { event.preventDefault(); submit(); }
  else if (palette.key(event) || book.key(event)) event.preventDefault();
};
for (const id of ['session-search', 'component-search', 'command-search']) find(`#${id}`).oninput = () => refresh().catch(error => notify(error.message, true));
find('#command-search').onkeydown = event => { if (['ArrowDown', 'Enter'].includes(event.key)) { event.preventDefault(); find('.command-option')?.focus(); } };
find('#model-form').onsubmit = async event => {
  event.preventDefault();
  find('#model-dialog').close();
  notify('Saving model…');
  try { await send(`/model ${find('#model-input').value.trim()}`); }
  catch (error) { notify(error.message, true); }
};
transcript.onscroll = () => { following = transcript.scrollHeight - transcript.scrollTop - transcript.clientHeight < 80; find('#jump-bottom').hidden = following; };
document.addEventListener('keydown', event => {
  const shortcut = event.metaKey || event.ctrlKey;
  if (event.key === 'Escape') {
    palette.hide();
    const dialog = dialogs.find(value => value.open);
    if (dialog) { event.preventDefault(); dialog.close(); return; }
    if (document.activeElement === find('#microphone') || !find('#sidebar').inert) message.focus({ preventScroll: true });
    sidebar(false);
  }
  if (shortcut && event.key.toLowerCase() === 'a' && !event.altKey && !event.shiftKey && !message.disabled &&
      (event.target === message || event.target === document.body || event.target === transcript)) {
    event.preventDefault();
    palette.hide();
    message.focus({ preventScroll: true });
    message.select();
  }
  if (shortcut && event.key === '\\' && !dialogs.some(dialog => dialog.open)) {
    event.preventDefault();
    palette.hide();
    sidebar(find('#sidebar').inert);
  }
  if (shortcut && event.key.toLowerCase() === 'k') { event.preventDefault(); commands(); }
  if (shortcut && event.key.toLowerCase() === 'n' && !event.shiftKey) { event.preventDefault(); newSession().catch(error => notify(error.message, true)); }
});
dialogs.forEach(dialog => dialog.addEventListener('click', event => {
  const bounds = dialog.getBoundingClientRect();
  if (event.target === dialog && (event.clientX < bounds.left || event.clientX > bounds.right || event.clientY < bounds.top || event.clientY > bounds.bottom)) dialog.close();
}));
mobile(sidebar, scrolldown);
function resume() {
  if (connected && !closing && !document.hidden) bootstrap().catch(disconnect);
}
window.addEventListener('offline', disconnect);
document.addEventListener('visibilitychange', resume);
window.addEventListener('pagehide', () => { closing = true; subscription?.abort(); });
window.addEventListener('pageshow', event => { if (event.persisted) { closing = false; start(); } });

async function follow() {
  let delay = 300;
  while (!closing) {
    if (!navigator.onLine) {
      await new Promise(resolve => window.addEventListener('online', resolve, { once: true }));
      continue;
    }
    try {
      if (!connected) await bootstrap();
      const version = revision, offset = cursor;
      subscription = new AbortController();
      const view = await request(viewpath(true), { signal: subscription.signal });
      if (version === revision && offset === cursor && view.cursor >= cursor) apply(view);
      delay = 300;
    } catch (error) {
      if (closing) break;
      if (error.name === 'AbortError' || !navigator.onLine) continue;
      connect(false);
      await new Promise(resolve => setTimeout(resolve, delay));
      delay = Math.min(delay * 2, 5000);
    }
  }
}
async function lock(text) {
  closing = true;
  sound.stop();
  disconnect();
  book.forget();
  showLocked(text);
  await forget();
}

function expireAt(deadline) {
  clearTimeout(expiryTimer);
  expires = deadline;
  const expire = () => {
    const wait = expires * 1000 - Date.now();
    if (wait > 0) expiryTimer = setTimeout(expire, Math.min(wait, 2147483647));
    else lock('Pair this device again.');
  };
  expire();
}
async function cached(id) {
  await reopen(id, (entry, chats) => {
    if (connected || closing || selected !== id) return;
    selected = entry.active;
    drafts.select(selected);
    if (!navigator.onLine && entry.theme) appearance.sync(entry.theme);
    preview(entry, chats, id => { sidebar(false); select(id); });
    if (entry.expires) expireAt(entry.expires);
    showAuthorized();
    scrolldown();
  });
}
async function start() {
  if (!navigator.onLine) {
    connect(false);
    cached(selected).catch(console.error);
    window.addEventListener('online', start, { once: true });
    return;
  }
  try {
    await claim();
    if (!selected) selected = await lastChat().catch(() => '') || '';
    if (!remote && selected && !find('#cached')) cached(selected).catch(console.error);
    await bootstrap();
    follow();
  } catch (error) {
    if (!closing) {
      if (navigator.onLine) notify(error.message, true);
      connect(false);
      if (!find('#cached') && !error.status) cached(selected).catch(console.error);
      setTimeout(start, 1500);
    }
  }
}
start();
