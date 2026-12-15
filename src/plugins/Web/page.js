// Replicated growable array. Each insertion extends its predecessor; simultaneous
// siblings sort by descending logical time and UUID, independent of delivery order.
export class Page {
  revision = 0;
  clock = 0;
  seen = new Set();
  pending = [];
  turns = new Map();
  root = { id: '', children: [] };
  atoms = new Map([['', this.root]]);
  rows = new Map();
  active = '';

  constructor(session, client) {
    this.session = session;
    this.client = client;
    this.layout();
  }

  apply(edit) {
    if (this.seen.has(edit.id)) return false;
    let parent = this.atoms.get(edit.after);
    if (!parent) throw new Error('Missing notebook predecessor.');
    for (const id of edit.erase) this.atoms.get(id).deleted = true;
    if (edit.turn) this.turns.set(edit.turn, edit.after);
    let offset = 0;
    for (const char of edit.text) {
      const atom = { char, id: `${edit.id}:${offset++}`, clock: edit.clock, children: [] };
      const siblings = parent.children;
      const before = siblings.findIndex(other => other.clock < atom.clock || other.clock === atom.clock && other.id < atom.id);
      siblings.splice(before < 0 ? siblings.length : before, 0, atom);
      this.atoms.set(atom.id, atom);
      parent = atom;
    }
    this.seen.add(edit.id);
    this.clock = Math.max(this.clock, edit.clock);
    this.caret = parent.id;
    return true;
  }

  // Deleted characters remain addressable by edits from a disconnected device.
  layout() {
    this.rows.clear();
    const stack = [this.root];
    let row;
    while (stack.length) {
      const atom = stack.pop();
      for (let i = atom.children.length - 1; i >= 0; --i) stack.push(atom.children[i]);
      if (!atom.deleted) {
        if (atom === this.root || atom.char === '\u2029') {
          row = { id: atom.id, chars: [], text: '', order: this.rows.size + 1 };
          this.rows.set(atom.id, row);
        } else {
          row.chars.push(atom);
          row.text += atom.char;
        }
      }
      atom.row = row;
      atom.position = row.text.length;
    }
    this.active = this.atoms.get(this.active).row.id;
  }

  get row() { return this.rows.get(this.active); }

  anchor(position) {
    const chars = this.row.chars;
    return chars.findLast(atom => atom.position <= position) ?? this.atoms.get(this.active);
  }

  edit(after, erase, text, turn = '') {
    const edit = { after, erase, text, turn, id: crypto.randomUUID(), clock: this.clock + 1,
      client: this.client, mobile: matchMedia('(pointer: coarse)').matches };
    this.apply(edit);
    this.pending.push(edit);
    this.layout();
    return this.atoms.get(this.caret);
  }

  replace(value) {
    const { chars, id, text } = this.row;
    if (text === value) return;
    const next = Array.from(value);
    let start = 0, end = chars.length, stop = next.length;
    while (start < end && chars[start].char === next[start]) ++start;
    while (start < end && start < stop && chars[end - 1].char === next[stop - 1]) { --end; --stop; }
    this.edit(start ? chars[start - 1].id : id, chars.slice(start, end).map(a => a.id), next.slice(start, stop).join(''));
  }
}
