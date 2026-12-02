// Browser bridge: Julia owns views, Markdown, filtering, and run/session state.
const find = selector => document.querySelector(selector);
const message = find('#message');
const transcript = find('#transcript');
const dialogs = [...document.querySelectorAll('dialog')];
const patches = new Map();
let selected = sessionStorage.getItem('juliaforever.session') ?? '';
let cursor = 0, revision = 0, filter = 'All', connected = false, sending = false, closing = false, following = true;
let current = { running: false, model: {} }, subscription, toastTimer;

async function request(path, options = {}, target = selected) {
  const response = await fetch(path, { ...options, headers: { 'X-JuliaForever': 'web', ...(target ? { 'X-JuliaForever-Session': target } : {}), ...options.headers } });
  const result = await response.json();
  if (!response.ok) throw Object.assign(new Error(result.error ?? `Request failed (${response.status}).`), { status: response.status });
  return result;
}

function notify(text, isError = false) {
  const toast = find('#toast');
  toast.textContent = text;
  toast.dataset.error = String(isError);
  toast.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { toast.hidden = true; }, isError ? 6000 : 3000);
}

function composer() {
  find('#send-button').disabled = !message.value.trim() || !connected || sending;
  find('#send-button').hidden = current.running && !message.value.trim();
  find('#stop-button').hidden = !current.running;
  find('#composer-context').textContent = sending ? 'Sending…' : current.running ? 'Run in progress' : 'Julia Forever';
}

function connect(value) {
  connected = value;
  find('#connection-label').textContent = value ? 'Connected' : 'Reconnecting';
  find('#connection-dot').dataset.status = value ? 'connected' : 'reconnecting';
  find('#notice-bar').hidden = value;
  find('#notice-bar').textContent = 'Connection lost. Reconnecting… Your draft is preserved.';
  composer();
}

function apply(view) {
  const switched = view.active !== current.active;
  let scroll = switched;
  for (const [id, html] of Object.entries(view.patches)) {
    const target = document.getElementById(id);
    if (!target || patches.get(id) === html) continue;
    const expanded = id === 'messages' && !switched ? [...target.querySelectorAll('details[open]')] : [];
    const focused = id === 'component-list' && document.activeElement?.closest('[data-component]')?.dataset.component;
    target.innerHTML = html; // Only escaped HTML rendered by the Julia view module.
    for (const { dataset } of expanded) target.querySelector(`[data-event-index="${CSS.escape(dataset.eventIndex)}"]`)?.setAttribute('open', '');
    if (focused) target.querySelector(`[data-component="${CSS.escape(focused)}"] [role=switch]`)?.focus();
    scroll ||= id === 'messages' || id === 'streaming';
    patches.set(id, html);
  }
  if (switched) sessionStorage.setItem('juliaforever.session', view.active);
  selected = view.active;
  cursor = Math.max(cursor, view.cursor);
  current = view;
  document.title = view.title;
  find('#empty-state').hidden = !view.empty;
  find('#conversation-content').hidden = view.empty;
  (view.notices ?? []).forEach(text => notify(text));
  if (following && scroll) transcript.scrollTo({ top: transcript.scrollHeight, behavior: 'instant' });
  find('#jump-bottom').hidden = following || view.empty;
  connect(true);
}

function viewpath(waiting = false, bootstrap = false) {
  const query = new URLSearchParams({ sessions: find('#session-search').value, components: find('#component-search').value, filter, commands: find('#command-search').value });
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
  try { await refresh(true); }
  catch (error) {
    if (error.status !== 400 || !selected) throw error;
    selected = '';
    await refresh(true);
  }
}

async function send(text) {
  const target = selected;
  const { session } = await request('/runs', { method: 'POST', headers: { 'Content-Type': 'text/plain; charset=utf-8' }, body: text });
  if (session && session !== target) { selected = session; refresh().catch(() => {}); }
}

async function submit(event) {
  event?.preventDefault();
  const text = message.value.trim();
  if (!text || sending || !connected) return;
  sending = following = true;
  composer();
  try {
    await send(text);
    if (message.value.trim() === text) message.value = '';
    resize();
  } catch (error) { notify(error.message, true); }
  finally { sending = false; composer(); message.focus(); }
}

function resize() { message.style.height = 'auto'; message.style.height = `${Math.min(message.scrollHeight, 180)}px`; composer(); }
function sidebar(open) {
  find('#sidebar').dataset.open = String(open);
  find('#sidebar-scrim').hidden = !open;
  find('#open-sidebar').setAttribute('aria-expanded', String(open));
  if (open) find('#new-session').focus();
}
function open(dialog) {
  sidebar(false);
  dialogs.filter(other => other !== dialog && other.open).forEach(other => other.close());
  if (!dialog.open) dialog.showModal();
}
async function catalogue() { open(find('#components-dialog')); find('#component-search').focus(); await refresh(); }
async function commands() { find('#command-search').value = ''; open(find('#commands-dialog')); find('#command-search').focus(); await refresh(); }
async function newSession() { await send('/new'); following = true; sidebar(false); message.focus(); }
function model() {
  find('#model-input').value = current.model.id || '';
  open(find('#model-dialog'));
}

const actions = {
  async session(button) { following = true; await send(`/switch ${button.dataset.session}`); sidebar(false); },
  async component(button) {
    const row = button.closest('[data-component]');
    button.disabled = true;
    button.setAttribute('aria-busy', 'true');
    try {
      await request(`/components/${encodeURIComponent(row.dataset.component)}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ enabled: row.dataset.enabled !== 'true' }) });
      await refresh();
    } finally { button.disabled = false; button.removeAttribute('aria-busy'); }
  },
  filter(button) {
    filter = button.dataset.filter;
    for (const choice of button.parentElement.children) choice.ariaPressed = String(choice === button);
    return refresh();
  },
  command(button) { find('#commands-dialog').close(); message.value = button.dataset.command; resize(); message.focus(); message.setSelectionRange(message.value.length, message.value.length); },
  async copy(button) { await navigator.clipboard.writeText(button.dataset.copy); notify('Copied.'); },
};
const buttons = {
  'new-session': newSession, 'stop-button': () => send('/cancel'),
  'open-sidebar': () => sidebar(true), 'close-sidebar': () => sidebar(false), 'sidebar-scrim': () => sidebar(false),
  'components-button': catalogue, 'mobile-components': catalogue, 'empty-components': catalogue, 'close-components': () => find('#components-dialog').close(),
  'commands-button': commands, 'empty-commands': commands, 'composer-commands': commands, 'close-commands': () => find('#commands-dialog').close(),
  'model-button': model, 'close-model': () => find('#model-dialog').close(),
  'jump-bottom': () => { following = true; transcript.scrollTop = transcript.scrollHeight; find('#jump-bottom').hidden = true; },
};
document.addEventListener('click', async event => {
  const button = event.target.closest('button');
  if (!button || button.disabled) return;
  try { await (actions[button.dataset.action] ?? buttons[button.id])?.(button); }
  catch (error) { notify(error.message, true); await refresh().catch(() => connect(false)); }
});
find('#composer').onsubmit = submit;
message.oninput = resize;
message.onkeydown = event => { if (event.key === 'Enter' && !event.shiftKey && !event.isComposing) { event.preventDefault(); submit(); } };
for (const id of ['session-search', 'component-search', 'command-search']) find(`#${id}`).oninput = () => refresh().catch(error => notify(error.message, true));
find('#command-search').onkeydown = event => { if (['ArrowDown', 'Enter'].includes(event.key)) { event.preventDefault(); find('.command-option')?.focus(); } };
find('#model-form').onsubmit = async event => {
  event.preventDefault();
  try { await send(`/model ${find('#model-input').value.trim()}`); find('#model-dialog').close(); }
  catch (error) { notify(error.message, true); }
};
transcript.onscroll = () => { following = transcript.scrollHeight - transcript.scrollTop - transcript.clientHeight < 80; find('#jump-bottom').hidden = following; };
document.addEventListener('keydown', event => {
  if (event.key === 'Escape') {
    const dialog = dialogs.find(value => value.open);
    if (dialog) { event.preventDefault(); dialog.close(); return; }
    sidebar(false);
  }
  if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k') { event.preventDefault(); commands().catch(error => notify(error.message, true)); }
  if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'n' && !event.shiftKey) { event.preventDefault(); newSession().catch(error => notify(error.message, true)); }
});
dialogs.forEach(dialog => dialog.addEventListener('click', event => {
  const bounds = dialog.getBoundingClientRect();
  if (event.target === dialog && (event.clientX < bounds.left || event.clientX > bounds.right || event.clientY < bounds.top || event.clientY > bounds.bottom)) dialog.close();
}));
window.addEventListener('pagehide', () => { closing = true; subscription?.abort(); });

async function follow() {
  let delay = 300;
  while (!closing) {
    const version = revision;
    subscription = new AbortController();
    try {
      const view = await request(viewpath(true), { signal: subscription.signal });
      if (version === revision && view.cursor >= cursor) apply(view);
      delay = 300;
    } catch (error) {
      if (error.name === 'AbortError') continue;
      connect(false);
      await new Promise(resolve => setTimeout(resolve, delay));
      delay = Math.min(delay * 2, 5000);
      if (error.status === 400) await bootstrap().catch(() => {});
    }
  }
}
async function start() {
  try { await bootstrap(); follow(); }
  catch (error) { connect(false); notify(error.message, true); setTimeout(start, 1500); }
}
start();
