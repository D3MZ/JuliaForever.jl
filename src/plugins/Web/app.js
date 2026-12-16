import { composer, submission } from './composer.js';
import { notebook } from './notebook.js';
import { suggestions, quickPick } from './suggestions.js';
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
let current = { running: false, model: {}, interactions: [], targets: [] }, subscription, toastTimer;
let streamFrame = 0, refreshing;
const bookmark = history.state?.notebook;
const pendingDelta = new Map();
const drafts = composer(find('#composer'), message, controls, notify, open);
const screen = workspace(transcript);
const client = crypto.randomUUID();
let expires, instance, expiryTimer;
const book = notebook(message, client, request, notify, controls, disconnect);
const sound = audio(request, book, notify, controls, client);
const pick = quickPick(open, notify);
const palette = suggestions(message, command, line => ({ commands: menu(line), targets: current.targets }));
const panel = controlsPanel(request, send, open, select, notify, refresh);
const appearance = themes(pick, async theme => { await send(`/themes ${theme}`); await refresh(); });
drafts.select(selected);

async function request(path, options = {}, target = selected) {
  const response = await fetch(path, { ...options, headers: { 'X-JuliaForever': 'web', 'X-JF-Client': client, ...(instance && path.startsWith('/view') ? { 'X-JF-Instance': instance } : {}), ...(target ? { 'X-JuliaForever-Session': encodeURIComponent(target) } : {}), ...options.headers } });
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
  const status = sound.status;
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
    pendingDelta.clear();
    scrolldown();
  });
}

function restoreScroll() {
  following = bookmark.following;
  transcript.scrollTop = following ? transcript.scrollHeight : bookmark.top;
}

function apply(view) {
  if ('delta' in view) { applyDelta(view); return; }
  if (find('#cached')) { find('#cached').remove(); patches.clear(); }
  const switched = view.active !== current.active;
  const initial = current.active === undefined;
  const restoring = initial && bookmark?.session === view.active && bookmark.instance === view.instance;
  if (streamFrame) cancelAnimationFrame(streamFrame);
  streamFrame = 0;
  pendingDelta.clear();
  for (const [id, html] of Object.entries(view.patches)) {
    const target = document.getElementById(id);
    if (!target || patches.get(id) === html) continue;
    const focused = id === 'component-list' && document.activeElement?.closest('[data-component]')?.dataset.component;
    target.innerHTML = html;
    if (focused) target.querySelector(`[data-component="${CSS.escape(focused)}"] [role=switch]`)?.focus();
    if (id === 'sessions') filterSessions();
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
    history.replaceState(null, '', url);
  }
  document.title = view.title || 'Julia Forever';
  appearance.sync(view.theme);
  drafts.enable(view.assets);
  drafts.select(selected, initial);
  const changed = screen.show(view);
  message.disabled = false;
  book.apply(view, expires, restoring && bookmark.selection);
  for (const notice of view.notices ?? []) notify(notice);
  panel.apply(view);
  if (restoring) restoreScroll();
  else if (switched || changed) scrolldown();
  find('#jump-bottom').hidden = following || transcript.scrollHeight <= transcript.clientHeight;
  connect(true);
  cachePage(switched);
}

function cachePage(switched) {
  if (!remote || expires) remember(current, expires, book, switched).catch(console.error);
}

function viewpath(waiting = false, bootstrap = false) {
  const query = new URLSearchParams({ components: find('#component-search').value, filter });
  query.set('revision', book.revision(selected));
  if (bootstrap && !selected) query.set('notebook', 'true');
  if (waiting) query.set('wait', 'true');
  return `/view${bootstrap ? '' : `/${cursor}`}?${query}`;
}

function refresh(bootstrap = false) {
  const version = ++revision;
  subscription?.abort();
  refreshing = request(viewpath(false, bootstrap)).then(async view => {
    if (version === revision && view.entries) {
      selected = view.active;
      instance = view.instance;
      drafts.select(selected);
      message.disabled = false;
      book.apply(view, expires);
      scrolldown();
      view = await request(viewpath(false, true));
    }
    if (version === revision) apply(view);
  }).finally(() => { if (version === revision) refreshing = undefined; });
  return refreshing;
}

async function bootstrap() {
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
  if (!drafts.value().files.length && current.commands.some(item => item.name === text.trim())) return command(text.trim());
  const action = !drafts.value().files.length && current.commands.some(item => item.name === text.trim().split(/\s/)[0]);
  const staged = drafts.stage(target, text);
  const anchor = book.stage(action, staged.files.length);
  outbox.set(target, staged);
  following = book.atEnd;
  controls();
  scrolldown();
  try {
    const payload = submission(staged);
    const { session } = await (anchor ? book.submit(target, anchor, payload) : request('/runs', { method: 'POST', ...payload }, target));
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
function newSession() { sidebar(false); return send('/new'); }

function menu(line) {
  const { model, questions, running } = current;
  const hidden = new Set(['/answer', '/help']);
  if (!running) hidden.add('/cancel');
  if (!questions?.length) hidden.add('/questions');
  if (!model.reasoning) hidden.add('/thinking');
  if (!model.reasoning || !model.fast?.model) hidden.add('/fastthinking');
  return (current.commands ?? []).filter(({ name }) => name === line || !hidden.has(name))
    .map(({ name, description }) => ({ name: description, description: name, value: name }));
}

function commands() {
  palette.hide();
  return pick('Commands', { items: menu(), accept: command });
}

function settings() {
  const { model, theme, policy } = current;
  const values = {
    '/model': model.id, '/thinking': model.thinking || 'Default',
    '/fastmodel': model.fast.model || 'Off', '/fastthinking': model.fast.thinking || 'Default',
    '/themes': theme, '/policy': policy, '/skills': '', '/components': '', '/controls': '',
  };
  const items = menu().filter(item => item.value in values).map(item => ({ ...item, description: values[item.value] }));
  return pick('Settings', { items, accept: command });
}

function model(name = '/model') {
  const fast = name.startsWith('/fast'), thinking = name.endsWith('thinking');
  const title = (fast ? 'Fast ' : '') + (thinking ? 'Thinking' : 'Model');
  return pick(title, async () => {
    const data = await request(fast ? '/models/fast' : '/models');
    const current = thinking ? data.thinking : data.current;
    const choices = thinking ? ['', ...(data.efforts ?? (current ? [current] : []))] : data.ids;
    const off = thinking ? 'Default' : 'Off';
    const items = choices.map(value => ({
      name: value || off, value: value || (thinking ? '--default' : 'off'), checked: value === current,
      description: thinking && !value ? data.default : '',
    }));
    const custom = !thinking || data.efforts === null;
    return {
      title: `${title} · ${thinking ? data.current : data.provider}`, items, message: data.message,
      extra: (value, results) => custom && !results.length && /^\S+$/.test(value) && { name: `Use “${value}”`, value },
      accept: value => send(`${name} ${value}`),
    };
  });
}

function skills() {
  return pick('Skills', async () => {
    const { names, selected, message } = await request('/skills');
    return { items: names.map(name => ({ name, value: name })), message, selected: new Set(selected),
      accept: names => send(`/skills ${names.join(' ')}`) };
  });
}

function filterSessions() {
  const query = find('#session-search').value.toLowerCase();
  for (const item of find('#sessions').children) {
    item.hidden = !`${item.textContent} ${item.dataset.session}`.toLowerCase().includes(query);
  }
}

function sessions(resume) {
  const items = [...document.querySelectorAll('#sessions [data-session]')].map(button => ({
    name: button.title, description: button.querySelector('.session-preview').textContent,
    value: button.dataset.session, checked: !resume && button.dataset.session === selected,
  }));
  return pick(resume ? 'Restore history' : 'Switch session', {
    items, accept: resume ? id => send(`/resume ${id}`) : select,
    extra: (value, results) => resume && value && !results.length && { name: `Restore “${value}”`, value },
  });
}

function argument(name, title) {
  return pick(title, { items: [], extra: value => value && { name: `Create “${value}”`, value }, accept: value => send(`${name} ${value}`) });
}

const local = {
  '/new': newSession, '/switch': () => sessions(false), '/resume': () => sessions(true),
  '/fork': () => argument('/fork', 'Branch name'), '/project': () => argument('/project', 'Project name'),
  '/emit': () => pick('Trigger event', async () => {
    const { jobs } = await request('/controls');
    const events = new Set(jobs?.schedules.filter(job => job.enabled && job.event).map(job => job.event));
    return { items: Array.from(events, name => ({ name, value: name })), empty: 'No active event triggers.',
      extra: (value, results) => value && !results.length && { name: `Trigger “${value}”`, value },
      accept: value => send(`/emit ${value}`) };
  }),
  '/model': model, '/fastmodel': model, '/thinking': model, '/fastthinking': model,
  '/settings': settings, '/skills': skills, '/themes': appearance.show, '/help': commands,
  '/questions': panel.questions, '/answer': panel.questions,
  '/policy': () => pick('Tool approvals', async () => ({
    items: (await request('/controls')).policies.map(name => ({ name, value: name, checked: name === current.policy })),
    accept: value => send(`/policy ${value}`),
  })),
  '/agents': () => pick('Agents', async () => ({ items: await request('/agents'), empty: 'No agent runs.', accept: select })),
  '/schedules': panel.show, '/connections': panel.show, '/devices': panel.show, '/controls': panel.show,
  '/components': catalogue, '/attach': () => drafts.pick(),
  '/dictate': () => sound.record(selected), '/voice': () => sound.start(selected),
};

async function command(name) {
  if (book.text.startsWith('/')) book.command('');
  try { await (local[name] ?? send)(name); }
  catch (error) { notify(error.message, true); }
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
  async copy(button) { button.setAttribute('aria-busy', 'true'); try { await navigator.clipboard.writeText(button.dataset.copy); notify('Copied.'); } finally { button.removeAttribute('aria-busy'); } },
};
const buttons = {
  'new-session': newSession,
  'stop-button': () => send('/cancel'),
  'close-sidebar': () => sidebar(false), 'sidebar-scrim': () => sidebar(false),
  'components-button': catalogue, 'close-components': () => find('#components-dialog').close(),
  'commands-button': commands, microphone: palette.microphone, 'close-commands': () => find('#commands-dialog').close(),
  'model-button': () => model(),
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
function emphasis(mark) {
  const { value, selectionStart: start, selectionEnd: end, selectionDirection } = message;
  const text = value.slice(start, end);
  const unwrap = value.slice(0, start).endsWith(mark) && value.startsWith(mark, end);
  const shift = unwrap ? -mark.length : mark.length;
  if (unwrap) message.setSelectionRange(start + shift, end - shift);
  // Keep Markdown edits in the textarea's native undo history.
  document.execCommand('insertText', false, unwrap ? text : mark + text + mark);
  message.setSelectionRange(start + shift, end + shift, selectionDirection);
}

message.onkeydown = event => {
  if (event.isComposing || event.shiftKey || event.altKey) return;
  const shortcut = event.ctrlKey || event.metaKey;
  const key = event.key.toLowerCase();
  if (!shortcut && (palette.key(event) || book.key(event))) event.preventDefault();
  else if (key === 'enter') {
    event.preventDefault();
    if (!event.repeat) submit();
  } else if (shortcut && (key === 'b' || key === 'i')) {
    event.preventDefault();
    emphasis(key === 'b' ? '**' : '*');
  }
};
find('#session-search').oninput = filterSessions;
find('#component-search').oninput = () => refresh().catch(error => notify(error.message, true));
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
  if (shortcut && (event.key.toLowerCase() === 'k' || (event.shiftKey && event.key.toLowerCase() === 'p'))) { event.preventDefault(); commands(); }
  if (shortcut && event.key === ',') { event.preventDefault(); settings(); }
  if (shortcut && event.key.toLowerCase() === 'n' && !event.shiftKey) { event.preventDefault(); newSession().catch(error => notify(error.message, true)); }
});
dialogs.forEach(dialog => dialog.addEventListener('click', event => {
  const bounds = dialog.getBoundingClientRect();
  if (event.target === dialog && (event.clientX < bounds.left || event.clientX > bounds.right || event.clientY < bounds.top || event.clientY > bounds.bottom)) dialog.close();
}));
mobile(sidebar, scrolldown);
window.addEventListener('offline', disconnect);
// Resume the single change feed at its last applied cursor, never from zero.
document.addEventListener('visibilitychange', () => {
  if (!document.hidden) subscription?.abort();
});
window.addEventListener('beforeunload', () => {
  if (current.active === selected) {
    const notebook = { session: selected, instance, following, top: transcript.scrollTop, selection: book.bookmark() };
    history.replaceState({ notebook }, '');
  }
});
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
      if (refreshing) { await refreshing; continue; }
      if (!connected) await bootstrap();
      const version = revision, offset = cursor;
      subscription = new AbortController();
      const view = await request(viewpath(true), { signal: subscription.signal });
      if (version === revision && offset === cursor) apply(view);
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
    if (bookmark?.session === selected) restoreScroll();
    else scrolldown();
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
