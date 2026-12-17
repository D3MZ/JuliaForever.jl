// Keep native editing, IME and selection in the active passage and its
// neighboring screens. Positions exposed to the notebook stay absolute.
export class TextWindow {
  prefix = '';
  suffix = '';

  constructor(input) { this.input = input; }

  get offset() { return this.prefix.length; }
  get start() { return this.offset + this.input.selectionStart; }
  get end() { return this.offset + this.input.selectionEnd; }
  get value() { return this.prefix + this.input.value + this.suffix; }

  show(value, left, right, start, end, direction) {
    this.prefix = value.slice(0, left);
    this.suffix = value.slice(right);
    const text = value.slice(left, right);
    if (this.input.value !== text) this.input.value = text;
    this.select(start, end, direction);
  }

  select(start, end, direction) {
    this.input.setSelectionRange(start - this.offset, end - this.offset, direction);
  }

  replace(text, start, end) {
    this.input.setRangeText(text, start - this.offset, end - this.offset, 'end');
  }
}
