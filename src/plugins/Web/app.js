import { composer, submission } from './composer.js';
import { notebook } from './notebook.js';
import { suggestions, quickPick } from './suggestions.js';
import { workspace } from './workspace.js';
import { audio } from './audio.js';
import { remote, claim, showAuthorized, showLocked } from './access.js';
import { themes } from './themes.js';
import { accounts } from './accounts.js';
import { controlsPanel } from './controls.js';
import { mobile, remember, reopen, preview, forget, lastChat } from './mobile.js';

const find = selector => document.querySelector(selector);
const message = find('#message');
const transcript = find('#transcript');
const dialogs = [...document.querySelectorAll('dialog')];
const patches = new Map();
let selected = new URLSearchParams(location.search).get('session') ?? '';
let cursor = 0, revision = 0, filter = 'All', connected = false, closing = false, following = true;
let current = { running: false, model: {}, interactions: [], targets: [] }, subscription, toastTimer;
let streamFrame = 0, opening;
const bookmark = history.state?.notebook;
const pendingDelta = new Map();
const drafts = composer(find('#composer'), message, controls, notify, open, (event, row) => book.drop(event, row));
const screen = workspace(transcript);
const client = crypto.randomUUID();
let expires, instance, expiryTimer;
const book = notebook(message, client, request, controls);
const sound = audio(request, book, notify, controls, client);
const pick = quickPick(open);
const login = accounts(request, pick, open, notify, refresh);
const palette = suggestions(message, command, line => ({ commands: menu(line), targets: current.targets ?? [] }));
const panel = controlsPanel(request, send, open, select, notify, refresh, book, sound);
const appearance = themes(pick, async theme => { await send(`/themes ${theme}`); await refresh(); });
drafts.select(selected);

async function request(path, options = {}, target = selected) {
  const response = await fetch(path, { ...options, headers: { 'X-JuliaForever': 'web', 'X-JF-Client': client, ...(instance && path.startsWith('/view') ? { 'X-JF-Instance': instance } : {}), ...(target ? { 'X-JuliaForever-Session': encodeURIComponent(target) } : {}), ...options.headers } });
  const result = await response.json();
  if (remote && response.status === 401) await lock();
  else if (remote && response.ok) {
    const expiry = Number(response.headers.get('X-JF-Expires'));
    if (expires !== expiry) expireAt(expiry);
  }
  return result;
}

window.addEventListener('unhandledrejection', ({ reason }) => { if (!closing) notify(reason.message, true); });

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
  const running = current.active === selected && current.running;
  find('#send-button').disabled = !(book.text.trim() || draft.files.length) || !navigator.onLine || message.disabled || Boolean(book.queued) || (draft.files.length > 0 && !current.assets);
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
  book.connect(value, value && !current.entries);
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

const usages = new Map();
function applyTurns(view) {
  cursor = view.cursor;
  for (const target of view.targets) if (!usages.has(target.id)) current.targets.push(target);
  for (const { id, usage } of view.updates) {
    pendingDelta.delete(id);
    const previous = usages.get(id);
    for (const key of ['input', 'output', 'cached']) current.totals[key] += usage[key] - (previous?.[key] ?? 0);
    usages.set(id, usage);
  }
  const { input, output, cached } = current.totals;
  const usage = input + output ? `${input} in · ${output} out${cached ? ` · ${cached} cached` : ''}` : '';
  Object.assign(current, { running: view.running, title: view.title, usage });
  document.title = find('#session-title').textContent = view.title;
  find('#announcements').textContent = view.announcement;
  patches.delete('session-title');
  patches.delete('announcements');
  find('#sessions [aria-current="true"]').outerHTML = view.session;
  patches.delete('sessions');
  filterSessions();
  book.apply({ ...view, usage }, expires, null, screen.update(view));
  controls();
  scrolldown();
  cachePage(false);
}

function apply(view) {
  if ('delta' in view) { applyDelta(view); return; }
  if (view.updates) { applyTurns(view); return; }
  usages.clear();
  for (const target of view.targets ?? []) if (target.usage) usages.set(target.id, target.usage);
  if (find('#cached')) { find('#cached').remove(); patches.clear(); }
  const switched = view.active !== current.active, opened = Boolean(current.entries);
  const initial = current.active === undefined;
  const restoring = initial && bookmark?.session === view.active && bookmark.instance === view.instance;
  if (streamFrame) cancelAnimationFrame(streamFrame);
  streamFrame = 0;
  pendingDelta.clear();
  for (const [id, html] of Object.entries(view.patches ?? {})) {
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
  transcript.removeAttribute('aria-busy');
  if (switched) {
    palette.hide();
    if (!initial) sound.stop();
    const url = new URL(location.href);
    url.searchParams.set('session', selected);
    history.replaceState(null, '', url);
  }
  drafts.enable(view.assets);
  drafts.select(selected, initial);
  const changed = !view.entries && screen.show(view);
  message.disabled = false;
  book.apply(view, expires, restoring && bookmark.selection);
  if (!view.entries) {
    document.title = view.title || 'Julia Forever';
    appearance.sync(view.theme);
    for (const notice of view.notices ?? []) notify(notice);
    panel.apply(view);
  }
  if (restoring) restoreScroll();
  else if (switched || changed) scrolldown();
  find('#jump-bottom').hidden = following || transcript.scrollHeight <= transcript.clientHeight;
  connect(true);
  if (!view.entries) cachePage(switched || opened);
}

function cachePage(switched) {
  if (!remote || expires) remember(current, expires, book, switched);
}

function viewpath(waiting = false, bootstrap = false) {
  const query = new URLSearchParams({ components: find('#component-search').value, filter });
  query.set('revision', book.revision(selected));
  query.set('presence', book.presence(selected));
  if (waiting) {
    query.set('wait', 'true');
    query.set('turns', 'true');
  }
  return `/view${bootstrap ? '' : `/${cursor}`}?${query}`;
}

async function refresh(bootstrap = false) {
  const version = ++revision;
  subscription?.abort();
  const view = await request(viewpath(false, bootstrap));
  if (version === revision) {
    apply(view);
    follow(version);
  }
}

function navigate(destination) {
  const version = ++revision;
  subscription?.abort();
  following = true;
  transcript.setAttribute('aria-busy', 'true');
  find('#cached')?.remove();
  screen.clear();
  book.begin();
  opening = Promise.resolve(destination).then(async id => {
    if (version !== revision) return;
    selected = id;
    drafts.select(id);
    if (!remote && id) cached(id);
    const view = await request('/notebook');
    if (version !== revision) return;
    apply(view);
    if (view.entries) refresh();
    else follow(version);
  });
  return opening;
}

function select(session) {
  if (session === selected) return;
  if (navigator.onLine) return navigate(session);
  selected = session;
  return cached(session);
}

function run(command) {
  return request('/runs', { method: 'POST', ...submission({ text: command, files: [] }) });
}

async function send(command) {
  const target = selected;
  const { session } = await run(command);
  if (selected === target && session && session !== target) await select(session);
}

function recipient(turn) {
  return current.targets?.find(item => !item.peer && (turn === item.id || turn.startsWith(`${item.id}:`)));
}

find('#messages').addEventListener('click', event => {
  const stream = event.target.closest('[data-id^="message-stream-"]');
  if (stream && !event.target.closest('a,button,summary') && getSelection().isCollapsed) {
    const target = recipient(stream.dataset.turn);
    if (target) book.command(`${target.name} `);
  }
});

async function submit(event) {
  event?.preventDefault();
  if (find('#send-button').disabled) return;
  palette.hide();
  if (book.text.trim() === '/new' && !drafts.value().files.length) return command('/new');
  const passage = book.passage();
  const { text } = passage;
  if (book.queued) {
    const destination = opening;
    await destination;
    if (opening !== destination) return;
  }
  const target = selected;
  const access = text.trim().match(/^\/(invite|drop)(?:\s+(.+))?$/);
  if (access) {
    book.command('');
    return access[1] === 'invite' ? invite(access[2]) : drop(access[2]);
  }
  const account = text.trim().match(/^(\/log(?:in|out))\s+(.+)$/);
  if (account) {
    book.command('');
    return login(account[1], account[2]);
  }
  if (!drafts.value().files.length && current.commands.some(item => item.name === text.trim())) return command(text.trim());
  const action = !drafts.value().files.length && current.commands.some(item => item.name === text.trim().split(/\s/)[0]);
  if (!action && current.model.login) return login('/login');
  // Only an explicit @address continues an agent's queue. A note on a line
  // gets its own run, with the quoted line and a reference to the original.
  const comment = passage.quote && !action && !text.startsWith('@');
  const source = comment && recipient(passage.turn);
  const context = source ? `> ${source.name}: ${source.description}\n` : '';
  const staged = drafts.stage(target, comment ? `${text}\n\n${context}> ${passage.quote}` : text);
  const anchor = book.stage(action, staged.files.length, passage);
  following = book.atEnd;
  controls();
  scrolldown();
  let result;
  try {
    const payload = submission(staged);
    result = await (anchor ? book.submit(target, anchor, payload) : request('/runs', { method: 'POST', ...payload }, target));
    drafts.release(staged);
  } finally {
    if (!result) {
      if (anchor) book.reject(target, anchor);
      drafts.restore(target, staged);
      if (action && selected === target && !book.text.startsWith('/')) book.command(text);
    }
    controls();
  }
  if (selected === target && result.session && result.session !== target) await select(result.session);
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
function newSession() {
  sidebar(false);
  return navigate(run('/new').then(result => result.session));
}

function menu(line) {
  const { model, questions, running } = current;
  const hidden = new Set(['/answer', '/help']);
  if (!running) hidden.add('/cancel');
  if (!questions?.length) hidden.add('/questions');
  if (!model.reasoning) hidden.add('/thinking');
  if (!model.reasoning || !model.fast?.model) hidden.add('/fastthinking');
  const commands = [...(current.commands ?? [])];
  commands.push({ name: '/invite', description: 'Invite with full access' }, { name: '/drop', description: 'Remove a guest' });
  return commands.filter(({ name }) => name === line || !hidden.has(name))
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
  items.unshift({ name: 'Provider', description: model.provider, value: '/login' });
  return pick('Settings', { items, accept: command });
}

function model(name = '/model') {
  const fast = name.startsWith('/fast'), thinking = name.endsWith('thinking');
  const title = (fast ? 'Fast ' : '') + (thinking ? 'Thinking' : 'Model');
  return pick(title, async () => {
    const data = await request(fast ? '/models/fast' : '/models');
    if (data.login) return login('/login');
    const current = thinking ? data.thinking : data.current;
    const choices = thinking ? ['', ...(data.efforts ?? (current ? [current] : []))] : data.ids;
    const off = thinking ? 'Default' : 'Off';
    const items = choices.map(value => ({
      name: value || off, value: value || (thinking ? '--default' : 'off'), checked: value === current,
      description: thinking && !value ? data.default : '',
    }));
    const custom = !thinking || data.efforts === null;
    return {
      title: `${title} · ${thinking ? data.current : data.provider}`, items,
      extra: (value, results) => custom && !results.length && /^\S+$/.test(value) && { name: `Use “${value}”`, value },
      accept: value => send(`${name} ${value}`),
    };
  });
}

function skills() {
  return pick('Skills', async () => {
    const { names, selected } = await request('/skills');
    return { items: names.map(name => ({ name, value: name })), selected: new Set(selected),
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

function guests(action, body = '', session = selected) {
  return request(`/guests/${action}`, { method: 'POST', body }, session);
}

async function invite(label) {
  const { name, expires, url, available } = await guests('invite', label);
  if (!available) return panel.show('/devices');
  const dialog = find('#invite-dialog');
  find('#invite-title').textContent = `Invite ${name}`;
  find('#invite-expiry').textContent = `Full workspace access · One use · Expires ${new Date(expires).toLocaleString()}`;
  const link = find('#invite-url');
  link.value = url;
  message.blur();
  dialog.onclose = () => {
    link.value = '';
    message.focus({ preventScroll: true });
  };
  find('#invite-copy').onclick = async () => {
    await navigator.clipboard.writeText(link.value);
    dialog.close();
    notify('Invite link copied.');
  };
  open(dialog);
  find('#invite-copy').focus();
}

async function drop(label) {
  const session = selected;
  async function remove(name) {
    const { dropped } = await guests('drop', name, session);
    if (dropped) notify(`Dropped ${name}.`);
  }
  if (label) return remove(label);
  return pick('Drop guest', async () => ({
    items: (await guests('list', '', session)).map(({ name, joined }) => ({ name, value: name, description: `Joined ${new Date(joined).toLocaleString()}` })),
    empty: 'No guests have joined.', accept: remove,
  }));
}

const local = {
  '/invite': () => invite(), '/drop': () => drop(),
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
  '/login': login, '/logout': login,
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

function command(name) {
  if (book.text.startsWith('/')) book.command('');
  return (local[name] ?? send)(name);
}

const actions = {
  session(button) { sidebar(false); return select(button.dataset.session); },
  async component(button) {
    const row = button.closest('[data-component]');
    const enabled = row.dataset.enabled !== 'true';
    button.setAttribute('aria-busy', 'true');
    button.disabled = true;
    try {
      await request(`/components/${encodeURIComponent(row.dataset.component)}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ enabled }) });
      await refresh();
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
  'invite-close': () => find('#invite-dialog').close(),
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
  await (actions[button.dataset.action] ?? buttons[button.id])?.(button);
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
  if (event.key === 'Tab' && !event.shiftKey && !palette.completingGuest && /^\/drop(?:\s|$)/.test(book.text)) {
    event.preventDefault();
    palette.hide();
    const text = book.text, session = selected;
    const prefix = text.slice(5).trim().toLowerCase();
    guests('list').then(items => {
      if (session !== selected || book.text !== text) return;
      const matches = items.filter(item => item.name.toLowerCase().startsWith(prefix));
      if (matches.length === 1) book.command(`/drop ${matches[0].name}`);
      else palette.completeGuest(matches, name => book.command(`/drop ${name}`));
    });
    return;
  }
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
find('#component-search').oninput = () => refresh();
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
  if (shortcut && event.key.toLowerCase() === 'n' && !event.shiftKey) { event.preventDefault(); newSession(); }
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

async function follow(version) {
  let delay = 300;
  while (!closing && version === revision) {
    if (!navigator.onLine) {
      await new Promise(resolve => window.addEventListener('online', resolve, { once: true }));
      continue;
    }
    if (!connected) return refresh(true);
    const offset = cursor;
    subscription = new AbortController();
    let view;
    try {
      view = await request(viewpath(true), { signal: subscription.signal });
    } catch (error) {
      if (closing) break;
      if (error.name === 'AbortError' || !navigator.onLine) continue;
      connect(false);
      await new Promise(resolve => setTimeout(resolve, delay));
      delay = Math.min(delay * 2, 5000);
      continue;
    }
    if (version === revision && offset === cursor) apply(view);
    delay = 300;
  }
}
async function lock() {
  ++revision;
  closing = true;
  sound.stop();
  disconnect();
  book.forget();
  showLocked();
  await forget();
}

function expireAt(deadline) {
  clearTimeout(expiryTimer);
  expires = deadline;
  const expire = () => {
    const wait = expires * 1000 - Date.now();
    if (wait > 0) expiryTimer = setTimeout(expire, Math.min(wait, 2147483647));
    else lock();
  };
  expire();
}
async function cached(id) {
  await reopen(id, (entry, chats) => {
    if (connected || closing || selected !== id || message.value && navigator.onLine) return;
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
async function initialSession(access) {
  const invited = access && (await access.json()).session;
  return invited || selected || await lastChat() || '';
}

async function start() {
  if (navigator.onLine) {
    const access = await claim();
    if (access?.status === 401) showLocked();
    else navigate(initialSession(access));
  } else {
    connect(false);
    cached(selected);
    window.addEventListener('online', start, { once: true });
  }
}
start();
