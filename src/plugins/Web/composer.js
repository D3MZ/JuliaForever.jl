const imageTypes = new Set(['image/png', 'image/jpeg', 'image/gif', 'image/webp', 'image/heic', 'image/heif']);

export function composer(form, message, changed, announce, open, place) {
  const picker = form.querySelector('#attachment-input');
  const list = form.querySelector('#draft-files');
  const preview = document.querySelector('#attachment-dialog');
  const drafts = new Map();
  let active = '', attachments = false;

  function draft(id = active) {
    if (!drafts.has(id)) drafts.set(id, { files: [] });
    return drafts.get(id);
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
    changed();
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

  picker.onchange = () => { add(picker.files); picker.value = ''; };
  const transcript = form.closest('#transcript');
  let highlighted;
  function highlight(element) {
    if (highlighted === element) return;
    if (highlighted) delete highlighted.dataset.drag;
    highlighted = element;
    if (element) element.dataset.drag = 'true';
  }

  function drag(event) {
    const transfer = event.dataTransfer;
    if (!transfer.types.includes('Files') && !transfer.files.length) return;
    event.preventDefault();
    const enabled = attachments && !message.disabled;
    const row = event.target.closest('[data-row], #composer');
    if (event.type === 'drop') {
      highlight(null);
      if (!enabled || !transfer.files.length) return;
      place(event, row);
      add(transfer.files);
    } else {
      transfer.dropEffect = enabled ? 'copy' : 'none';
      highlight(enabled ? row ?? transcript : null);
    }
  }
  transcript.addEventListener('dragover', drag);
  transcript.addEventListener('drop', drag);
  transcript.addEventListener('dragleave', event => {
    if (!transcript.contains(event.relatedTarget)) highlight(null);
  });
  document.addEventListener('dragend', () => highlight(null));
  message.addEventListener('paste', event => {
    if (attachments && event.clipboardData.files.length) { event.preventDefault(); add(event.clipboardData.files); }
  });

  return {
    select(id, adopt = false) {
      if (active !== id) {
        if (adopt && !drafts.has(id)) { drafts.set(id, draft()); drafts.delete(active); }
        active = id;
        render();
      }
    },
    enable(enabled) { attachments = enabled; },
    pick() { picker.click(); },
    value: draft,
    stage(id, text) {
      const { files } = draft(id);
      drafts.set(id, { files: [] });
      render();
      return { text, files };
    },
    restore(id, staged) {
      draft(id).files.unshift(...staged.files);
      if (active === id) render();
    },
    release(staged) { release(staged.files); },
  };
}

export function submission(draft) {
  if (!draft.files.length) return { headers: { 'Content-Type': 'text/plain; charset=utf-8' }, body: draft.text };
  const body = new FormData();
  body.set('text', draft.text);
  for (const { file } of draft.files) body.append('file', file);
  return { body };
}
