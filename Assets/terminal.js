'use strict';
const canvas = document.querySelector('canvas');
const transcript = document.querySelector('pre');
const context = canvas.getContext('2d', { alpha: false });
const font = '"SF Mono", Menlo, monospace';
context.font = '100px ' + font;
const ratio = context.measureText('M').width / 100;
const palette = ['#17191f','#ee686a','#9bd27c','#edc778','#81aaff','#c69af0','#77d3d8','#e1e5eb',
                 '#686f7d','#ff8d8e','#b5ec98','#ffe096','#a6c3ff','#e0baff','#a2eff2','#fff'];
let foreground = '#e1e5eb', background = '#101216', colors = palette;
let timeline, duration = 0, complete = false, playing = false, position = 0;
let indexTimer = 0, clockFallback = 0, lastFrame = 0;
let rate = 1;
let anchor = 0, frame = 0, reported = -Infinity, generation = 0, replayable = false;

function color(value, fallback) {
  if (typeof value === 'number') return colors[value] ?? BeeCastVT.color256(value) ?? fallback;
  return value || fallback;
}

function paint() {
  if (!timeline) return;
  const term = timeline.term;
  const width = Math.round(canvas.clientWidth * devicePixelRatio);
  const height = Math.round(canvas.clientHeight * devicePixelRatio);
  if (!width || !height) return;
  if (canvas.width !== width) canvas.width = width;
  if (canvas.height !== height) canvas.height = height;
  const padding = 32 * devicePixelRatio;
  const size = Math.max(1, Math.min((width - padding) / (term.cols * ratio), (height - padding) / (term.rows * 1.25)));
  const cell = size * ratio, line = size * 1.25;
  const left = (width - cell * term.cols) / 2, top = (height - line * term.rows) / 2;
  context.fillStyle = background;
  context.fillRect(0, 0, width, height);
  context.textBaseline = 'top';
  for (let row = 0; row < term.rows; row++) {
    for (let col = 0; col < term.cols; col++) {
      const { attrs, fg, bg } = term.screen[row][col];
      const paper = attrs & BeeCastVT.A_INVERSE ? color(fg, foreground) : color(bg, background);
      if (paper === background) continue;
      const x = left + col * cell, y = top + row * line;
      context.fillStyle = paper;
      context.fillRect(Math.floor(x), Math.floor(y), Math.ceil(x + cell) - Math.floor(x), Math.ceil(y + line) - Math.floor(y));
    }
  }
  let lastAttributes = -1;
  for (let row = 0; row < term.rows; row++) {
    for (let col = 0; col < term.cols; col++) {
      const { ch, attrs, fg, bg } = term.screen[row][col];
      const ink = attrs & BeeCastVT.A_INVERSE ? color(bg, background) : color(fg, foreground);
      const x = left + col * cell, y = top + row * line;
      if (!ch || ch === ' ') continue;
      if (attrs !== lastAttributes) {
        context.font = (attrs & BeeCastVT.A_ITALIC ? 'italic ' : '') +
          (attrs & BeeCastVT.A_BOLD ? 'bold ' : '') + size + 'px ' + font;
        lastAttributes = attrs;
      }
      context.globalAlpha = attrs & BeeCastVT.A_DIM ? 0.55 : 1;
      context.fillStyle = ink;
      context.fillText(ch, x, y + (line - size) / 2);
      if (attrs & BeeCastVT.A_UNDER) context.fillRect(x, y + line * 0.92, cell, Math.max(1, size / 16));
      if (attrs & BeeCastVT.A_STRIKE) context.fillRect(x, y + line * 0.53, cell, Math.max(1, size / 16));
      context.globalAlpha = 1;
    }
  }
  if (term.cursorVisible) {
    context.fillStyle = foreground;
    context.fillRect(left + Math.min(term.x, term.cols - 1) * cell, top + (term.y + 1) * line - 2, cell, 2);
  }
}

function report() {
  reported = performance.now();
  transcript.textContent = timeline.term.textLines().join('\n');
  const state = { position, duration: complete ? duration : null, playing, generation, replayable };
  if (!playing && !seekTimer) {
    state.fontRatio = ratio;
    state.cells = timeline.term.screen.map(row => row.map(cell => cell.ch));
  }
  webkit.messageHandlers.playback.postMessage(state);
}

let seekTimer = 0;
function indexSlice() {
  indexTimer = 0;
  if (timeline.indexSlice()) indexTimer = setTimeout(indexSlice, 8);
}

function updateClock(now) {
  if (!playing) return;
  position = Math.min(duration, Math.max(0, (now - anchor) * rate / 1000));
  if (timeline.advance(position)) paint();
  if (position >= duration) {
    if (complete) playing = false;
    else anchor = now - position * 1000 / rate;
  }
  if (!playing || now - reported >= 100) report();
}

function tick(now) {
  lastFrame = now;
  updateClock(now);
  if (playing) frame = requestAnimationFrame(tick);
  else stopClock();
}

function startClock() {
  lastFrame = performance.now();
  frame = requestAnimationFrame(tick);
  clockFallback = setInterval(() => {
    const now = performance.now();
    if (now - lastFrame >= 100) updateClock(now);
    if (!playing) stopClock();
  }, 100);
}

function stopClock() {
  cancelAnimationFrame(frame);
  clearInterval(clockFallback);
}

new ResizeObserver(paint).observe(canvas);
globalThis.recording = {
  load(header) {
    timeline = new Timeline(header.cols, header.rows);
    foreground = header.fg || foreground;
    background = header.bg || background;
    colors = header.palette || palette;
    paint();
    playing = true;
    anchor = performance.now();
    startClock();
    report();
  },
  append(events, end) {
    timeline.append(events);
    if (events.length) duration = events.at(-1)[0];
    replayable ||= events.length > 0;
    if (!indexTimer && events.length) indexTimer = setTimeout(indexSlice, 8);
    if (!seekTimer && timeline.advance(position)) {
      paint();
      if (!playing && !end) report();
    }
    complete = end;
    if (end) {
      if (position >= duration) { playing = false; stopClock(); }
      report();
    }
  },
  control(time, play, token, nextRate) {
    if (!timeline || token < generation) return;
    generation = token;
    const now = performance.now();
    if (time === null && playing) position = Math.min(duration, Math.max(0, (now - anchor) * rate / 1000));
    rate = nextRate;
    stopClock();
    if (time !== null) position = Math.min(duration, Math.max(0, time));
    if (play && complete && position >= duration && time === null) position = 0;
    playing = false;
    clearTimeout(seekTimer);
    function resumeAtTarget() {
      if (!timeline.seekSlice(position)) {
        seekTimer = setTimeout(resumeAtTarget, 0);
        return;
      }
      seekTimer = 0;
      paint();
      playing = play && (!complete || position < duration);
      anchor = performance.now() - position * 1000 / rate;
      if (playing) startClock();
      report();
    }
    resumeAtTarget();
  },
  dispose() { clearTimeout(seekTimer); stopClock(); clearTimeout(indexTimer); playing = false; }
};
