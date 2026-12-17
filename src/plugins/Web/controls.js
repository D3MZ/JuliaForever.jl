import { remote } from './access.js';

const find = selector => document.querySelector(selector);
function node(tag, text) {
  const element = document.createElement(tag);
  if (text !== undefined) element.textContent = text;
  return element;
}

// Ask the originating tab for rendered, unclipped text. Never inspect drafts or input values.
function visible(sound) {
  const root = find('dialog[open]') || (find('#sidebar').dataset.open === 'true' ? find('#sidebar') : find('.app-shell'));
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  const lines = [];
  while (walker.nextNode()) {
    const text = walker.currentNode, parent = text.parentElement;
    if (!text.data.trim() || parent.closest('textarea,input,select,script,style,[hidden],.visually-hidden,#draft-files,#toast')) continue;
    const range = new Range();
    range.selectNodeContents(text);
    const rects = [...range.getClientRects()];
    const rendered = rects.filter(r => {
      const x = (Math.max(0, r.left) + Math.min(innerWidth, r.right)) / 2;
      const y = (Math.max(0, r.top) + Math.min(innerHeight, r.bottom)) / 2;
      return r.width && r.height && parent.contains(document.elementFromPoint(x, y));
    });
    if (!rendered.length) continue;
    const caption = parent.closest('#call-captions');
    if (caption) lines.push(`[Live caption: ${caption.ariaLabel}]`);
    if (rendered.length === rects.length) lines.push(text.data.trim());
    else for (const rect of rendered) {
      const y = rect.y + rect.height / 2;
      const point = x => document.caretPositionFromPoint?.(x, y) ?? document.caretRangeFromPoint?.(x, y);
      const start = point(rect.left + 1), end = point(rect.right - 1);
      const offset = pos => pos?.offset ?? pos?.startOffset;
      if (start && end) lines.push(text.data.slice(offset(start), offset(end)));
    }
  }
  if (sound.log.length) lines.push('[Audio log]', ...sound.log);
  return lines.join('\n');
}

export function controlsPanel(request, send, open, select, notify, refresh, book, sound) {
  const operations = new Set();
  const panel = find('#controls-dialog'), inbox = find('#questions');
  const policy = find('#approval-policy');
  let current, generation = 0;
  function button(label, action) {
    const button = node('button', label);
    button.type = 'button';
    button.onclick = async () => {
      button.disabled = true;
      try { await action(); }
      finally { button.disabled = false; }
    };
    return button;
  }
  function question(item) {
    const card = node('form');
    card.dataset.id = item.id;
    card.append(node('strong', `${item.kind === 'approval' ? 'Approval' : 'Question'} · ${item.chat}`), node('p', item.prompt));
    const submit = async value => {
      await send(`/answer ${item.id} ${value}`);
      await refresh();
    };
    if (item.choices.length) {
      item.choices.forEach((choice, index) => card.append(button(choice, () => submit(index + 1))));
    } else {
      const input = node('input');
      input.setAttribute('aria-label', item.prompt);
      input.required = true;
      input.autocomplete = 'off';
      card.append(input, node('button', 'Reply'));
      card.onsubmit = event => { event.preventDefault(); submit(input.value); };
    }
    return card;
  }
  const change = async command => { await send(command); await refresh(); await load(); };
  policy.onchange = () => change(`/policy ${policy.value}`);
  function row(label, detail, ...actions) {
    const article = node('article');
    article.append(node('strong', label), node('p', detail), ...actions);
    return article;
  }
  function schedule(job) {
    const trigger = job.event || [job.next, job.every ? `every ${job.every}s` : 'once', `missed: ${job.missed}`].join(' · ');
    const edit = action => change(`/schedules ${action} ${job.id}`);
    return row(job.name, `${trigger}\n${job.prompt}`, button('Run', () => edit('run')),
      button(job.enabled ? 'Pause' : 'Resume', () => edit(job.enabled ? 'pause' : 'resume')),
      button('Delete', () => { if (confirm(`Delete ${job.name}?`)) return edit('delete'); }));
  }
  function history(run) {
    const actions = run.chat && run.status !== 'interrupted' ? [button('Open', () => { panel.close(); return select(run.chat); })] : [];
    return row(run.name, `${run.status} · ${run.due}`, ...actions);
  }
  async function load() {
    const revision = ++generation;
    const { jobs, devices, saved, policies } = await request('/controls');
    if (generation !== revision) return;
    policy.replaceChildren(...policies.map(value => new Option(value, value)));
    policy.value = current.policy;
    find('#schedules').replaceChildren(...(jobs?.schedules.map(schedule) ?? []));
    find('#schedule-history').replaceChildren(...(jobs?.history.map(history) ?? []));
    find('#devices').replaceChildren(...devices.map(device => row(device.label, `Expires ${device.expires} · ${device.id}`,
      button('Revoke', () => change(`/devices revoke ${device.id}`)))));
    find('#connections').replaceChildren(...saved.map(item => row(item.name, `${item.method} ${item.url}`)));
    find('#pair-device').hidden = remote;
  }
  find('#pair-device').onclick = async () => {
    const { url } = await request('/invitation', { method: 'POST' });
    const link = new URL(url);
    link.searchParams.set('session', current.active);
    await navigator.clipboard.writeText(link.href);
    notify('Device link copied. Opens this notebook.');
  };
  function show(command) {
    const section = panel.querySelector(`[data-command="${command}"]`);
    find('#controls-title').textContent = section ? section.querySelector('h3').textContent : 'Controls';
    policy.parentElement.hidden = Boolean(section);
    for (const item of panel.querySelectorAll('section')) {
      item.hidden = section && item !== section;
      item.querySelector('h3').hidden = Boolean(section);
    }
    open(panel);
    panel.scrollTop = 0;
    load();
  }
  find('#controls-button').onclick = () => show();
  find('#close-controls').onclick = () => panel.close();
  return {
    show,
    questions() {
      const first = inbox.querySelector('input, button');
      if (first) first.focus();
      else notify('No pending requests.');
    },
    apply(view) {
      current = view;
      const pending = view.questions ?? [];
      for (const card of [...inbox.children]) if (!pending.some(q => q.id === card.dataset.id)) card.remove();
      for (const item of pending) if (!inbox.querySelector(`[data-id="${item.id}"]`)) inbox.append(question(item));
      inbox.hidden = !pending.length;
      if (panel.open) load();
      const jobs = view.notebooks ?? [];
      for (const id of operations.keys()) if (!jobs.some(job => job.id === id)) operations.delete(id);
      for (const job of jobs) {
        if (!operations.has(job.id)) {
          operations.add(job.id);
          book.control(job.session, job.value).then(body => request(`/screen/${job.id}`, { method: 'POST', body: JSON.stringify(body) }));
        }
      }
      for (const id of view.screens ?? []) requestAnimationFrame(() => {
        request(`/screen/${id}`, { method: 'POST', body: visible(sound) });
      });
      if (view.navigation?.length) queueMicrotask(() => select(view.navigation.at(-1)));
    },
  };
}
