const imageTypes = new Set(['image/png', 'image/jpeg', 'image/gif', 'image/webp', 'image/heic', 'image/heif']);

export function composer(form, message, changed, announce, open) {
  const picker = form.querySelector('#attachment-input');
  const list = form.querySelector('#draft-files');
  const preview = document.querySelector('#attachment-dialog');
  const drafts = new Map();
  let active = '', attachments = false, resizeFrame = 0;

  function draft(id = active) {
    if (!drafts.has(id)) drafts.set(id, { text: '', files: [] });
    return drafts.get(id);
  }

  function measure() {
    changed();
    if (!resizeFrame) resizeFrame = requestAnimationFrame(() => {
      resizeFrame = 0;
      message.style.height = 'auto';
      message.style.height = `${message.scrollHeight}px`;
    });
  }

  function render() {
    const { files } = draft();
    const fragment = document.createDocumentFragment();
    for (const [index, entry] of files.entries()) {
      const chip = document.createElement('li');
      const show = document.createElement('button');
      show.type = 'button';
      show.className = 'draft-preview';
      show.setAttribute('aria-label', `Preview ${entry.file.name}`);
      if (entry.url) {
        const thumbnail = document.createElement('img');
        thumbnail.src = entry.url;
        thumbnail.alt = '';
        thumbnail.decoding = 'async';
        show.append(thumbnail);
      }
      const label = document.createElement('span');
      label.textContent = entry.file.name;
      show.append(label);
      show.onclick = () => {
        preview.querySelector('h2').textContent = entry.file.name;
        const body = preview.querySelector('#attachment-preview');
        body.textContent = `${entry.file.type || 'File'} · ${entry.file.size.toLocaleString()} bytes`;
        if (entry.url) {
          const image = document.createElement('img');
          image.src = entry.url;
          image.alt = entry.file.name;
          body.replaceChildren(image);
        }
        open(preview);
      };
      const remove = document.createElement('button');
      remove.type = 'button';
      remove.className = 'draft-remove';
      remove.textContent = '×';
      remove.setAttribute('aria-label', `Remove ${entry.file.name}`);
      remove.onclick = () => {
        draft().files.splice(index, 1);
        release([entry]);
        render();
        (list.querySelectorAll('.draft-remove')[Math.min(index, files.length - 1)] ?? form.querySelector('#attach-file')).focus();
      };
      chip.append(show, remove);
      fragment.append(chip);
    }
    list.replaceChildren(fragment);
    list.hidden = !files.length;
    measure();
  }

  function release(files) {
    for (const { url } of files) if (url) URL.revokeObjectURL(url);
  }

  function add(files) {
    if (!attachments || !files.length) return;
    draft().files.push(...Array.from(files, file => ({ file, url: imageTypes.has(file.type) ? URL.createObjectURL(file) : null })));
    render();
    announce(files.length === 1 ? 'File attached to draft.' : `${files.length} files attached to draft.`);
  }

  message.addEventListener('input', () => { draft().text = message.value; measure(); });
  picker.onchange = () => { add(picker.files); picker.value = ''; };
  form.ondragover = event => {
    if (attachments && event.dataTransfer.types.includes('Files')) {
      event.preventDefault();
      event.dataTransfer.dropEffect = 'copy';
      form.dataset.drag = 'true';
    }
  };
  form.ondragleave = event => { if (!form.contains(event.relatedTarget)) delete form.dataset.drag; };
  form.ondrop = event => { event.preventDefault(); delete form.dataset.drag; add(event.dataTransfer.files); };
  message.addEventListener('paste', event => {
    if (attachments && event.clipboardData.files.length) { event.preventDefault(); add(event.clipboardData.files); }
  });

  return {
    select(id, adopt = false) {
      if (active !== id) {
        if (adopt && !drafts.has(id)) { drafts.set(id, draft()); drafts.delete(active); }
        active = id;
        message.value = draft().text;
        render();
      }
    },
    enable(enabled) { attachments = enabled; },
    pick() { picker.click(); },
    value: draft,
    insert(id, text) {
      if (active === id && document.activeElement === message) {
        const position = message.selectionStart;
        const prefix = position && !/\s/.test(message.value[position - 1]) ? ' ' : '';
        const suffix = message.selectionEnd < message.value.length && !/\s/.test(message.value[message.selectionEnd]) ? ' ' : '';
        message.setRangeText(prefix + text + suffix, position, message.selectionEnd, 'end');
        draft().text = message.value;
      } else {
        const saved = draft(id);
        saved.text += (saved.text && !/\s$/.test(saved.text) ? ' ' : '') + text;
        if (active === id) message.value = saved.text;
      }
      if (active === id) measure();
    },
    replace(text) { message.value = draft().text = text; measure(); },
    stage(id) {
      const staged = draft(id);
      const next = { text: '', files: [] };
      drafts.set(id, next);
      if (active === id) { message.value = next.text; render(); }
      return staged;
    },
    restore(id, staged) {
      const next = draft(id);
      next.text = [staged.text, next.text].filter(Boolean).join('\n');
      next.files.unshift(...staged.files);
      if (active === id) { message.value = next.text; render(); }
    },
    release(staged) { release(staged.files); },
    measure,
  };
}

export function submission(draft) {
  if (!draft.files.length) return { headers: { 'Content-Type': 'text/plain; charset=utf-8' }, body: draft.text };
  const body = new FormData();
  body.set('text', draft.text);
  for (const { file } of draft.files) body.append('file', file);
  return { body };
}
