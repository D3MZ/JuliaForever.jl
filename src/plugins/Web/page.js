export const boundary = '\u2029';

// Offsets inside a row survive edits to earlier rows.
class Atom {
  constructor(id, char, clock) {
    this.id = id;
    this.char = char;
    this.clock = clock;
    this.children = [];
  }

  get position() { return this.row.start + this.offset; }
}

export const comment = text => text.trim().replace(/^<\s+/, '');

export function prompt(row) {
  const agent = row.chars.findLast(atom => atom.agent);
  const paragraph = row.text.lastIndexOf('\n\n');
  return agent ? comment(row.text.slice(agent.position - row.start)) : row.text.slice(paragraph < 0 ? 0 : paragraph + 2).trim();
}

// Replicated growable array. Journal text has stable character addresses too, so
// editing a reply never rewrites the run or copies its contents into the edit log.
export class Page {
  revision = 0;
  clock = 0;
  insertions = new Map();
  pending = [];
  revisions = new WeakMap();
  turns = new Map();
  journalBreaks = new Map();
  starting = new Map();
  boundaries = new Map();
  entries = new Map();
  undo = [];
  redo = [];
  root = new Atom('');
  atoms = new Map([['', this.root]]);
  rows = new Map();

  constructor(session, client) {
    this.session = session;
    this.client = client;
    this.layout();
  }

  // Snapshot tokens bind an edit to the exact layout seen in this tab. Reuse
  // the native deletion sets so undo preserves original authors and anchors.
  control(command) {
    if (!Object.keys(command).length) {
      this.snapshot = crypto.randomUUID();
      return { snapshot: this.snapshot, rows: this.lines.map(row => [row.order, row.text]) };
    } else if (Object.hasOwn(command, 'undo')) {
      const prior = this.inverse;
      const restored = Boolean(prior && command.undo === prior.id);
      if (restored) {
        this.record(prior.after, prior.erase, '', prior.restore);
        this.layout();
      }
      return { restored };
    } else {
      const { snapshot, start, count, rows } = command;
      const current = Boolean(this.snapshot && snapshot === this.snapshot);
      const range = Number.isSafeInteger(start) && Number.isSafeInteger(count) &&
        start >= 1 && count >= 0 && start - 1 + count <= this.lines.length;
      const valid = Array.isArray(rows) && rows.every(text => typeof text === 'string' && !/[\r\u2029]/.test(text));
      return current && range && valid ? this.replaceRows(start - 1, count, rows) : { current, range, valid };
    }
  }

  replaceRows(i, count, rows) {
    const end = i + count;
    const removed = this.lines.slice(i, end);
    if (count === rows.length && removed.every((row, j) => row.text === rows[j])) return { unchanged: true };
    const erase = removed.flatMap((row, j) => [...(j ? [row.id] : []), ...row.chars.map(atom => atom.id)]);
    let position = this.lines[i]?.start ?? this.text.length;
    let text = rows.join(boundary);
    if (!count) text = i === this.lines.length ? boundary + text : text + boundary;
    else if (!rows.length) {
      if (end < this.lines.length) erase.push(this.lines[end].id);
      else if (i) {
        erase.push(this.lines[i].id);
        position = this.lines[i - 1].end;
      }
    }
    const after = this.anchor(position).id;
    const added = this.record(after, erase, text);
    this.layout();
    const id = this.pending.at(-1).id;
    this.inverse = { id, after, restore: erase.length ? id : null, erase: added.map(atom => atom.id) };
    return { undo: id, total: this.lines.length };
  }

  add({ id, turn, agent, text }) {
    this.snapshot = this.inverse = null;
    const atoms = Array.from(boundary + text + boundary, (char, i) => {
      const atom = new Atom(`${id}:${i}`, char);
      atom.entry = id;
      atom.agent = agent;
      this.atoms.set(atom.id, atom);
      return atom;
    });
    const entry = { turn, agent, atoms, text };
    this.entries.set(id, entry);
    if (!this.journalBreaks.has(turn)) this.journalBreaks.set(turn, atoms.at(-1));
    return entry;
  }

  register(rows) {
    let changed = false;
    for (const el of rows) {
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

  targets(id) {
    return id.includes(':') ? [this.atoms.get(id)] : this.insertions.get(id).added;
  }

  apply(edit, added = []) {
    if (this.insertions.has(edit.id)) return false;
    this.snapshot = this.inverse = null;
    let parent = this.atoms.get(edit.after);
    for (const id of edit.erase) {
      for (const atom of this.targets(id)) (atom.deleted ??= new Set()).add(edit.id);
    }
    if (edit.restore) {
      for (const id of this.insertions.get(edit.restore).erase) {
        for (const atom of this.targets(id)) atom.deleted.delete(edit.restore);
      }
    }
    if (edit.turn) {
      // Older clients tagged the start of a prompt just after creating its break.
      if (edit.turn.startsWith('before:')) this.turns.set(edit.turn.slice(7), parent);
      else this.turns.set(edit.turn, this.boundaries.get(edit.client));
    }
    let offset = 0;
    for (const char of edit.text) {
      const atom = new Atom(`${edit.id}:${offset++}`, char, edit.clock);
      added.push(atom);
      const siblings = parent.children;
      const before = siblings.findIndex(other => other.clock < atom.clock || other.clock === atom.clock && other.id < atom.id);
      siblings.splice(before < 0 ? siblings.length : before, 0, atom);
      this.atoms.set(atom.id, atom);
      if (char === boundary) this.boundaries.set(edit.client, atom);
      parent = atom;
    }
    this.insertions.set(edit.id, { added, erase: edit.erase });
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
    this.lines = [];
    const line = atom => {
      const row = { id: atom.id, start: this.text.length, order: this.rows.size + 1, chars: [] };
      this.rows.set(row.id, row);
      this.lines.push(row);
      return row;
    };
    let row = line(this.root);
    const visit = (atom, anchor = false) => {
      if (anchor) (row.anchors ??= []).push(atom);
      else if (!atom.deleted?.size) {
        if (atom.char === boundary) {
          this.text += '\n';
          row = line(atom);
        } else {
          row.chars.push(atom);
          this.text += atom.char;
        }
      }
      atom.row = row;
      atom.offset = this.text.length - row.start;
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
        const source = this.entries.get(row.chars[0]?.entry);
        atom.depth = source?.agent ? 1 + (this.turns.get(source.turn)?.depth ?? 0) : 0;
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
    const row = this.lines.findLast(row => row.start <= position);
    return row?.anchors?.findLast(atom => atom.position === position) ??
      row?.chars.findLast(atom => atom.position <= position) ?? this.atoms.get(row?.id) ?? this.root;
  }

  record(after, erase, text, restore = null) {
    const edit = { after, erase, text, restore, turn: '', id: crypto.randomUUID(), clock: this.clock + 1,
      client: this.client, mobile: matchMedia('(pointer: coarse)').matches };
    const added = [];
    this.apply(edit, added);
    this.pending.push(edit);
    return added;
  }

  edit(after, erase, text) {
    this.record(after, erase, text);
    this.layout();
    return this.atoms.get(this.caret);
  }

  // A remote merge replaces the textarea's value and clears native undo.
  // Invert only this client's operation, not a stale copy of the document.
  invert(redo) {
    const [from, to] = redo ? [this.redo, this.undo] : [this.undo, this.redo];
    const prior = from.pop();
    if (prior) {
      const erase = prior.text ? [prior.id] : [];
      if (prior.restore) for (const id of this.insertions.get(prior.restore).erase) erase.push(id);
      const restore = prior.erase.length ? prior.id : null;
      this.record(prior.after, erase, '', restore);
      this.layout();
      const edit = this.pending.at(-1);
      to.push(edit);
      const caret = restore ? this.targets(prior.erase.at(-1)).at(-1) : this.atoms.get(prior.after);
      if (caret.row.prompt) this.revisions.set(edit, { turn: caret.row.prompt.turn, text: prompt(caret.row) });
      return caret.position;
    }
  }

  replace(value, caret) {
    if (this.text === value) return;
    const row = this.anchor(caret).row;
    const delta = value.length - this.text.length;
    const local = row.end + delta >= row.start &&
      value.startsWith(this.text.slice(0, row.start)) && value.endsWith(this.text.slice(row.end));
    const chars = local ? row.chars : this.lines.flatMap(line => line.order === 1 ? line.chars : [this.atoms.get(line.id), ...line.chars]);
    const next = Array.from(local ? value.slice(row.start, row.end + delta) : value);
    let start = 0, end = chars.length, stop = next.length;
    const same = (atom, char) => (atom.char === boundary ? '\n' : atom.char) === char;
    while (start < end && chars[start].position <= caret && same(chars[start], next[start])) ++start;
    while (start < end && start < stop && same(chars[end - 1], next[stop - 1])) { --end; --stop; }
    const after = this.anchor(chars[start - 1]?.position ?? (local ? row.start : 0));
    const erase = chars.slice(start, end).map(atom => atom.id);
    const inserted = next.slice(start, stop).join('');
    const paragraph = row.text.lastIndexOf('\n\n');
    const agent = row.prompt && row.chars.findLast(atom => atom.agent);
    const revise = local && row.prompt && after.position >= (agent?.position ?? row.start + (paragraph < 0 ? 0 : paragraph + 2));
    const added = this.record(after.id, erase, inserted);
    this.undo.push(this.pending.at(-1));
    this.redo.length = 0;

    // Structural edits can reunite turns and change their anchors. A text edit
    // only moves the suffix of this row and the origins of the following rows.
    if (!local || inserted.includes(boundary) || row.anchors?.at(-1).offset) this.layout();
    else this.revise(row, start, end, added, value);
    if (revise) {
      const { turn } = row.prompt;
      this.revisions.set(this.pending.at(-1), { turn, text: prompt(this.turns.get(turn).prompt) });
    }
  }

  revise(row, start, end, added, value) {
    const delta = value.length - this.text.length;
    this.text = value;
    row.end += delta;
    row.text = value.slice(row.start, row.end);
    row.chars = row.chars.slice(0, start).concat(added, row.chars.slice(end));
    let offset = row.chars[start - 1]?.offset ?? 0;
    for (let i = start; i < row.chars.length; ++i) {
      const atom = row.chars[i];
      offset += atom.char.length;
      atom.row = row;
      atom.offset = offset;
    }
    for (let i = row.order; i < this.lines.length; ++i) {
      this.lines[i].start += delta;
      this.lines[i].end += delta;
    }
  }
}
