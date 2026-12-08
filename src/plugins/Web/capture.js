class Capture extends AudioWorkletProcessor {
  constructor({ processorOptions: { rate } }) {
    super();
    this.step = rate / sampleRate;
    this.phase = 0;
    this.sum = 0;
    this.count = 0;
    this.index = 0;
    this.length = Math.round(rate / 50);
    this.frame = new DataView(new ArrayBuffer(this.length * Int16Array.BYTES_PER_ELEMENT));
  }

  process([channels]) {
    if (channels.length) {
      for (let i = 0; i < channels[0].length; i++) {
        let input = 0;
        for (const channel of channels) input += channel[i];
        this.sum += input / channels.length;
        this.count++;
        this.phase += this.step;
        while (this.phase >= 1) {
          const value = Math.max(-1, Math.min(1, this.count ? this.sum / this.count : input / channels.length));
          this.frame.setInt16(this.index * 2, Math.round(value * (value < 0 ? 32768 : 32767)), true);
          this.phase -= 1;
          this.sum = this.count = 0;
          if (++this.index === this.length) {
            this.port.postMessage(this.frame.buffer, [this.frame.buffer]);
            this.frame = new DataView(new ArrayBuffer(this.length * Int16Array.BYTES_PER_ELEMENT));
            this.index = 0;
          }
        }
      }
    }
    return true;
  }
}

registerProcessor('capture', Capture);
