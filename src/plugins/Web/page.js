export const boundary = '\u2029';

// Replicated growable array. Journal text has stable character addresses too, so
// editing a reply never rewrites the run or copies its contents into the edit log.
export class Page {
  revision = 0;
  clock = 0;
  seen = new Set();
  pending = [];
  turns = new Map();
  starting = new Map();
  boundaries = new Map();
  entries = new Map();
  deletions = new Map();
  history = [];
  root = { id: '', children: [] };
  atoms = new Map([['', this.root]]);
  rows = new Map();

  constructor(session, client) {
    this.session = session;
    this.client = client;
    this.layout();
  }

  add({ id, turn, agent, text }) {
    const atoms = Array.from(boundary + text + boundary, (char, i) => {
      const atom = { id: `${id}:${i}`, entry: id, char, agent, children: [] };
      this.atoms.set(atom.id, atom);
      return atom;
    });
    const entry = { turn, agent, atoms, text };
    this.entries.set(id, entry);
    return entry;
  }

  register(messages) {
    let changed = false;
    for (const el of messages.children) {
      const { id, turn } = el.dataset;
      const article = el.querySelector(':scope > [data-message-type]');
      if (!article || this.entries.get(id)?.body) continue;
      const text = article.querySelector('.message-copy').dataset.copy;
      if (!text) continue;
      const agent = article.dataset.messageType !== 'UserMessage';
      const entry = this.entries.get(id) ?? this.add({ id, turn, agent, text });
      entry.body = article.querySelector('.content-body').cloneNode(true);
      entry.body.querySelector('.sent-files')?.remove();
      changed = true;
    }
    return changed;
  }

  apply(edit) {
    if (this.seen.has(edit.id)) return false;
    let parent = this.atoms.get(edit.after);
    if (!parent) throw new Error('Missing notebook predecessor.');
    if (edit.erase.length) {
      const removed = edit.erase.map(id => this.atoms.get(id));
      this.deletions.set(edit.id, removed);
      for (const atom of removed) (atom.deleted ??= new Set()).add(edit.id);
    }
    if (edit.restore) {
      for (const atom of this.deletions.get(edit.restore)) atom.deleted.delete(edit.restore);
    }
    if (edit.turn) {
      // Older clients tagged the start of a prompt just after creating its break.
      if (edit.turn.startsWith('before:')) {
        this.turns.set(edit.turn.slice(7), parent);
        if (edit.client === this.client) this.starting.delete(parent);
      } else this.turns.set(edit.turn, this.boundaries.get(edit.client));
    }
    let offset = 0;
    for (const char of edit.text) {
      const atom = { char, id: `${edit.id}:${offset++}`, clock: edit.clock, children: [] };
      const siblings = parent.children;
      const before = siblings.findIndex(other => other.clock < atom.clock || other.clock === atom.clock && other.id < atom.id);
      siblings.splice(before < 0 ? siblings.length : before, 0, atom);
      this.atoms.set(atom.id, atom);
      if (char === boundary) this.boundaries.set(edit.client, atom);
      parent = atom;
    }
    this.seen.add(edit.id);
    this.clock = Math.max(this.clock, edit.clock);
    this.caret = parent.id;
    return true;
  }

  // Lay out each completed answer immediately before its submission break.
  // Deleted characters remain addressable by edits from a disconnected device.
  layout() {
    const replies = new Map(), prompts = new Map(), prefix = [];
    for (const atom of this.turns.values()) replies.set(atom, []);
    for (const entry of this.entries.values()) {
      const anchor = this.turns.get(entry.turn);
      if (!anchor) prefix.push(entry);
      else if (entry.agent) replies.get(anchor).push(entry);
      else prompts.set(anchor, entry);
    }
    this.rows.clear();
    this.text = '';
    this.chars = [];
    this.anchors = new Map();
    const line = atom => {
      const row = { id: atom.id, start: this.text.length, order: this.rows.size + 1, chars: [] };
      this.rows.set(row.id, row);
      return row;
    };
    let row = line(this.root);
    const visit = (atom, anchor = false) => {
      if (anchor) this.anchors.set(this.text.length, atom);
      else if (!atom.deleted?.size) {
        this.chars.push(atom);
        if (atom.char === boundary) {
          this.text += '\n';
          row = line(atom);
        } else {
          row.chars.push(atom);
          this.text += atom.char;
        }
      }
      atom.row = row;
      atom.position = this.text.length;
    };
    const stack = [this.root];
    function push(entry, bound) {
      const { atoms } = entry;
      for (let i = atoms.length - (bound ? 2 : 1); i >= 0; --i) stack.push(atoms[i]);
      atoms[0].anchor = !bound;
    }
    for (let i = prefix.length - 1; i >= 0; --i) push(prefix[i], false);
    while (stack.length) {
      const atom = stack.pop();
      const entries = replies.get(atom);
      if (entries) {
        atom.prompt = row;
        row.prompt = prompts.get(atom);
        replies.delete(atom);
        stack.push(atom);
        for (let i = entries.length - 1; i >= 0; --i) push(entries[i], true);
      } else {
        visit(atom, atom === this.root || atom.anchor);
        for (let i = atom.children.length - 1; i >= 0; --i) stack.push(atom.children[i]);
      }
    }
    for (const row of this.rows.values()) {
      row.end = row.chars.at(-1)?.position ?? row.start;
      row.text = this.text.slice(row.start, row.end);
    }
  }

  anchor(position) {
    return this.anchors.get(position) ?? this.chars.findLast(atom => atom.position <= position) ?? this.root;
  }

  edit(after, erase, text, restore = null) {
    const edit = { after, erase, text, restore, turn: '', id: crypto.randomUUID(), clock: this.clock + 1,
      client: this.client, mobile: matchMedia('(pointer: coarse)').matches };
    this.apply(edit);
    this.pending.push(edit);
    this.layout();
    return this.atoms.get(this.caret);
  }

  replace(value, caret, history = false) {
    if (this.text === value) return;
    const { chars } = this, next = Array.from(value);
    let start = 0, end = chars.length, stop = next.length;
    const same = (atom, char) => (atom.char === boundary ? '\n' : atom.char) === char;
    while (start < end && chars[start].position <= caret && same(chars[start], next[start])) ++start;
    while (start < end && start < stop && same(chars[end - 1], next[stop - 1])) { --end; --stop; }
    const after = this.anchor(chars[start - 1]?.position ?? 0);
    const erase = chars.slice(start, end).map(atom => atom.id);
    const inserted = next.slice(start, stop).join('');
    // A native undo can restore a turn boundary or agent text, not just its spelling.
    const prior = this.history.at(-1);
    const restore = history && prior?.after === after.id && prior.text === inserted ? this.history.pop().id : null;
    this.edit(after.id, erase, restore ? '' : inserted, restore);
    if (erase.length) this.history.push({ id: this.pending.at(-1).id, after: after.id,
      text: chars.slice(start, end).map(a => a.char === boundary ? '\n' : a.char).join('') });
  }
}
