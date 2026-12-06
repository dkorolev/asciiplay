'use strict';
class Timeline {
  constructor(cols, rows) {
    this.initial = [cols, rows];
    this.term = new BeeCastVT.Term(cols, rows);
    this.events = [];
    this.index = 0;
    this.checkpoints = [];
    this.indexer = null;
    this.bytes = 0;
    this.interval = 4;
  }

  append(events) {
    for (const event of events) {
      const [time, kind, data] = event;
      if (kind !== 'o' || data.length <= 2048) { this.events.push(event); continue; }
      for (let start = 0; start < data.length;) {
        let end = Math.min(start + 2048, data.length);
        if (end < data.length && /[\uD800-\uDBFF]/.test(data[end - 1])) end--;
        this.events.push([time, kind, data.slice(start, end)]);
        start = end;
      }
    }
  }

  seekSlice(time) {
    this.advance(time, 128);
    return this.index >= this.events.length || this.events[this.index][0] > time;
  }

  advance(time, limit = Infinity) {
    let changed = false;
    const point = this.checkpoints.findLast(point => point.time <= time);
    if ((this.index && this.events[this.index - 1][0] > time) || point?.index > this.index) {
      this.term = new BeeCastVT.Term(...this.initial);
      this.index = point?.index ?? 0;
      if (point) Object.assign(this.term, JSON.parse(point.state));
      changed = true;
    }
    const end = Math.min(this.events.length, this.index + limit);
    const deadline = limit === Infinity ? Infinity : Date.now() + 4;
    while (this.index < end && this.events[this.index][0] <= time) {
      const [at, kind, value] = this.events[this.index++];
      if (kind === 'o') { this.term.write(value); changed = true; }
      if (kind === 'r') { this.term.resize(...value); changed = true; }
      if (!this.indexer && at - (this.checkpoints.at(-1)?.time ?? 0) >= this.interval) this.checkpoint(at);
      if (limit !== Infinity && Date.now() >= deadline) break;
    }
    return changed;
  }

  indexSlice() {
    if (!this.indexer) {
      this.indexer = new Timeline(...this.initial);
      this.indexer.events = this.events;
    }
    this.indexer.advance(Infinity, 128);
    this.checkpoints = this.indexer.checkpoints;
    return this.indexer.index < this.events.length;
  }

  checkpoint(time) {
    const state = JSON.stringify(this.term);
    this.checkpoints.push({ time, state, index: this.index });
    this.bytes += state.length * 2;
    if (this.bytes > 64 * 1024 * 1024) {
      this.interval *= 2;
      this.checkpoints = this.checkpoints.filter((_, index) => index % 2 === 1);
      this.bytes = this.checkpoints.reduce((sum, point) => sum + point.state.length * 2, 0);
    }
  }
}
globalThis.Timeline = Timeline;
