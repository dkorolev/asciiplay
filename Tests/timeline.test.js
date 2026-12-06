'use strict';
const assert = require('node:assert/strict');
require('../Assets/vt.js');
require('../Assets/timeline.js');

const events = [
  [0, 'o', 'start\r\n'],
  [4, 'o', '\x1b[?1049h\x1b[3'],
  [5, 'o', '1malt'],
  [5, 'o', '!'],
  [6, 'r', [16, 8]],
  [8, 'o', '\x1b[?1049l'],
  [10, 'i', 'secret'],
  [11, 'x', '0']
];
const timeline = new Timeline(20, 6);
timeline.events = events;
timeline.advance(11);
assert.ok(timeline.checkpoints.length > 0);
for (const time of [5, 0, 8, 4, 6, 11, 5, 3.999, 10]) {
  const linear = new Timeline(20, 6);
  linear.events = events;
  linear.advance(time);
  timeline.advance(time);
  assert.deepEqual(timeline.term.snapshot(), linear.term.snapshot(), 'seek at ' + time);
  assert.equal(JSON.stringify(timeline.term), JSON.stringify(linear.term), 'parser state at ' + time);
  assert.ok(!timeline.term.textLines().join('').includes('secret'));
}
console.log('Timeline and checkpoint fidelity passed');
const unicode = new BeeCastVT.Term(10, 2);
unicode.write('界e');
unicode.write('\u0301🙂');
assert.equal(unicode.x, 5);
assert.equal(unicode.screen[0][1].ch, '');
assert.equal(unicode.screen[0][2].ch, 'e\u0301');
unicode.write('\x1b[?1049h');
unicode.resize(15, 4);
unicode.write('\x1b[?1049l');
assert.equal(unicode.screen[3].length, 15);

const large = new Timeline(80, 24);
large.append(Array.from({length: 12800}, (_, i) => [i, 'o', 'a'.repeat(4096)]));
assert.equal(large.seekSlice(12799), false);
assert.ok(large.index <= 128);
assert.equal(large.seekSlice(0), true);
assert.equal(large.index, 2);
