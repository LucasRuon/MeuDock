// The dock of the page: magnification, the Liquid opening of each panel, and what the panels do.
(function () {
  'use strict';

  const Motion = window.MeuDockMotion;
  const hero = document.getElementById('top');
  const dock = document.getElementById('dock');
  const rim = dock.querySelector('.dock-rim');
  const probe = dock.querySelector('.probe');
  const items = [...dock.querySelectorAll('.item')];
  const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');

  // The static dock becomes a row of buttons.
  for (const item of items) {
    if (item.dataset.kind === 'separator') continue;
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'item-button';
    button.append(...item.childNodes);
    item.append(button);
  }

  // MARK: Layout and magnification

  let pointer = null; // Pointer position in the window, kept after it leaves.
  let amount = 0; // 0 is the resting dock, 1 the fully magnified one.
  let magnifying = null; // Animation of `amount`.

  const iconSize = () => probe.getBoundingClientRect().width;
  const shown = () => items.filter((item) => item.offsetParent !== null);

  // Centers and widths as if nothing were magnified, measured from the middle of the bar.
  function resting() {
    const size = iconSize();
    const slots = shown().map((item) => {
      if (item.dataset.kind === 'separator') return { item, width: Motion.SEPARATOR };
      if (item.dataset.kind === 'app') return { item, width: size };
      return { item, width: item.getBoundingClientRect().width };
    });
    const total = slots.reduce((sum, slot) => sum + slot.width, 0) + Motion.SPACING * (slots.length - 1);
    let cursor = -total / 2;
    for (const slot of slots) {
      slot.center = cursor + slot.width / 2;
      cursor += slot.width + Motion.SPACING;
    }
    return { size, slots, width: total + Motion.PADDING * 2, height: size + Motion.PADDING * 2 };
  }

  function magnify() {
    const layout = resting();
    const bar = dock.getBoundingClientRect();
    const along = pointer === null ? 0 : pointer - (bar.left + bar.width / 2);
    for (const { item, center } of layout.slots) {
      if (item.dataset.kind !== 'app') continue;
      const scale = 1 + (Motion.scale(along - center, layout.size) - 1) * amount;
      if (scale > 1) item.style.setProperty('--scale', scale.toFixed(4));
      else item.style.removeProperty('--scale');
    }
    dock.dataset.magnification = amount.toFixed(3);
    drawSeam();
  }

  function animateMagnification(to, duration) {
    magnifying = { from: amount, to, start: performance.now(), duration };
    schedule();
  }

  function endMagnification() {
    if (amount === 0 && !magnifying) return;
    animateMagnification(0, Motion.LEAVE);
  }

  dock.addEventListener('pointerenter', (event) => {
    if (event.pointerType === 'touch' || reducedMotion.matches) return;
    pointer = event.clientX;
    animateMagnification(1, Motion.ENTER);
  });
  dock.addEventListener('pointermove', (event) => {
    if (event.pointerType === 'touch' || reducedMotion.matches) return;
    pointer = event.clientX;
    magnify();
  });
  dock.addEventListener('pointerleave', (event) => {
    if (event.pointerType !== 'touch') endMagnification();
  });

  // MARK: Panels

  const panels = new Map();
  for (const element of document.querySelectorAll('.panel')) {
    const name = element.dataset.panel;
    const opener = dock.querySelector(`[data-widget="${name}"] .item-button`);
    opener.setAttribute('aria-expanded', 'false');
    opener.setAttribute('aria-controls', element.id);
    panels.set(name, {
      name, element, opener,
      body: element.querySelector('.panel-body'),
      content: element.querySelector('.panel-content'),
      line: element.querySelector('.panel-line path'),
      state: 'closed',
    });
  }

  let opened = null; // The panel that is open or opening.

  // Size and position, joined to the straight stretch of the bar when it fits there.
  function place(panel) {
    const layout = resting();
    const stage = hero.getBoundingClientRect();
    const bar = dock.getBoundingClientRect();
    const barLeft = bar.left - stage.left + (bar.width - layout.width) / 2;
    const barTop = bar.top - stage.top;
    const slot = layout.slots.find((entry) => entry.item.dataset.widget === panel.name);
    const corner = Math.min(layout.width, layout.height) * 0.3; // The whole radius: a CSS corner is round up to there.
    const natural = parseFloat(getComputedStyle(panel.element).getPropertyValue('--panel-width'));
    const width = Math.floor(Math.min(natural + Motion.FOOT * 2, layout.width - corner * 2, stage.width - 16));
    panel.element.style.width = width + 'px';
    panel.content.style.maxHeight = Math.floor(barTop - 8) + 'px';
    const height = panel.content.offsetHeight;
    panel.element.style.height = height + 'px';
    let left = Motion.clamp(barLeft + layout.width / 2 + slot.center - width / 2, 8, stage.width - 8 - width);
    const joined = width <= layout.width - corner * 2;
    if (joined) left = Motion.clamp(left, barLeft + corner, barLeft + layout.width - corner - width);
    const top = barTop + 1 + Motion.LIP - height;
    panel.element.style.left = left + 'px';
    panel.element.style.top = top + 'px';
    Object.assign(panel, { width, height, joined, left });
  }

  // The outline at instant `t` of the opening.
  function outlineAt(panel, t, size) {
    const outline = {
      half: (panel.width / 2 - Motion.FOOT) * size.width,
      height: (panel.height - Motion.LIP) * size.height,
      radius: Motion.PANEL_RADIUS,
      foot: panel.joined ? -Motion.FOOT : Motion.PANEL_RADIUS,
    };
    const rise = Math.abs(Motion.fittedFoot(outline.half, outline.height, outline.foot));
    outline.radius = Motion.topRadius(t, outline.half, outline.height, rise, Motion.PANEL_RADIUS);
    return outline;
  }

  function draw(panel, outline) {
    panel.outline = outline;
    const center = panel.width / 2;
    const floor = panel.height - Motion.LIP;
    const clip = Motion.outlinePath(outline, center, (u, v) => [u, floor - v], true);
    panel.body.style.clipPath = `path("${clip}")`;
    panel.line.setAttribute('d', Motion.outlinePath(Motion.lineOutline(outline), center,
      (u, v) => [u, floor - v - 0.5], false));
    panel.element.dataset.width = (outline.half / (panel.width / 2 - Motion.FOOT)).toFixed(4);
    panel.element.dataset.height = (outline.height / floor).toFixed(4);
  }

  // The bar's border opens between the feet of the open panel.
  function drawSeam() {
    const panel = opened;
    if (!panel || !panel.joined || !panel.outline) {
      rim.style.clipPath = '';
      return;
    }
    const bar = dock.getBoundingClientRect();
    const stage = hero.getBoundingClientRect();
    const [first, last] = Motion.base(Motion.lineOutline(panel.outline), panel.width / 2);
    const offset = panel.left - (bar.left - stage.left);
    const from = Math.max(offset + first, 0);
    const to = Math.min(offset + last, bar.width);
    if (from >= to) {
      rim.style.clipPath = '';
      return;
    }
    rim.style.clipPath = `polygon(evenodd, 0 0, 100% 0, 100% 100%, 0 100%, 0 0, ${from}px 0, ${to}px 0, `
      + `${to}px 2px, ${from}px 2px, ${from}px 0)`;
  }

  function frameOpening(panel, now) {
    const elapsed = (now - panel.start) / 1000;
    if (panel.reduced) {
      const fade = Math.min(elapsed / Motion.REDUCED_FADE, 1);
      draw(panel, outlineAt(panel, 1, { width: 1, height: 1 }));
      panel.element.style.opacity = fade;
      panel.content.style.opacity = 1;
      return fade >= 1;
    }
    const t = Motion.clamp(elapsed / Motion.DURATION, 0, 1);
    draw(panel, outlineAt(panel, t, Motion.liquidSize(t)));
    panel.element.dataset.progress = t.toFixed(4);
    panel.element.style.opacity = Math.min(elapsed / Motion.WINDOW_FADE, 1);
    // The content comes in from 60% to 85% of the opening.
    panel.content.style.opacity = Motion.easeOut((elapsed - Motion.DURATION * Motion.CONTENT_DELAY)
      / (Motion.DURATION * Motion.CONTENT_FADE));
    return t >= 1;
  }

  function frameClosing(panel, now) {
    const x = Motion.clamp((now - panel.start) / 1000 / Motion.CLOSING, 0, 1);
    if (!panel.reduced) {
      draw(panel, Motion.mixOutline(panel.from, Motion.closedOutline(panel.from), Motion.easeIn(x)));
    }
    panel.element.style.opacity = panel.fromOpacity * (1 - x);
    return x >= 1;
  }

  function hide(panel) {
    panel.state = 'closed';
    panel.element.dataset.state = 'closed';
    panel.element.hidden = true;
    panel.element.classList.remove('closing');
    panel.outline = null;
  }

  function open(panel, byKeyboard) {
    if (opened) close(opened);
    panel.element.hidden = false;
    panel.element.classList.remove('closing');
    panel.element.style.opacity = 0;
    panel.opener.setAttribute('aria-expanded', 'true');
    dock.dataset.open = panel.name;
    opened = panel;
    place(panel);
    panel.reduced = reducedMotion.matches;
    panel.start = performance.now();
    panel.state = 'opening';
    panel.element.dataset.state = 'opening';
    frameOpening(panel, panel.start);
    drawSeam();
    schedule();
    // The keyboard lands on the panel's first control; a pointer or finger stays on the panel itself.
    const first = byKeyboard && panel.content.querySelector('[data-autofocus]');
    (first || panel.element).focus({ preventScroll: true });
  }

  function close(panel) {
    if (panel.state === 'closed' || panel.state === 'closing') return;
    panel.opener.setAttribute('aria-expanded', 'false');
    panel.from = panel.outline;
    panel.fromOpacity = Number(panel.element.style.opacity || 1);
    panel.start = performance.now();
    panel.state = 'closing';
    panel.element.dataset.state = 'closing';
    panel.element.classList.add('closing');
    if (opened === panel) {
      opened = null;
      dock.dataset.open = '';
      drawSeam();
    }
    schedule();
  }

  // MARK: One loop for every motion, on wall clock time

  let scheduled = false;

  function schedule() {
    if (scheduled) return;
    scheduled = true;
    requestAnimationFrame(step);
  }

  function step() {
    scheduled = false;
    const now = performance.now();
    let more = false;
    if (magnifying) {
      const x = Motion.clamp((now - magnifying.start) / 1000 / magnifying.duration, 0, 1);
      amount = magnifying.from + (magnifying.to - magnifying.from) * Motion.easeOut(x);
      if (x >= 1) magnifying = null;
      else more = true;
      magnify();
    }
    for (const panel of panels.values()) {
      if (panel.state === 'opening') {
        if (frameOpening(panel, now)) {
          panel.state = 'open';
          panel.element.dataset.state = 'open';
        } else {
          more = true;
        }
        drawSeam();
      } else if (panel.state === 'closing') {
        if (frameClosing(panel, now)) hide(panel);
        else more = true;
      }
    }
    if (more) schedule();
  }

  // MARK: Opening and closing by the person

  for (const panel of panels.values()) {
    panel.opener.addEventListener('click', (event) => {
      if (opened === panel) close(panel);
      else open(panel, event.detail === 0);
    });
  }

  let pressedInside = false;
  document.addEventListener('pointerdown', (event) => {
    pressedInside = Boolean(opened && opened.element.contains(event.target));
  }, true);
  document.addEventListener('pointercancel', () => { pressedInside = false; }, true);
  document.addEventListener('click', (event) => {
    const startedInside = pressedInside;
    pressedInside = false;
    if (!opened || startedInside) return;
    const target = event.target;
    if (opened.element.contains(target) || target.closest('[data-widget], [data-keeps-panel]')) return;
    close(opened);
  });
  document.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape' || !opened) return;
    const panel = opened;
    close(panel);
    panel.opener.focus({ preventScroll: true });
  });

  function reshape() {
    if (amount > 0) magnify();
    if (!opened) return;
    place(opened);
    const t = opened.state === 'open' ? 1 : Number(opened.element.dataset.progress || 0);
    draw(opened, outlineAt(opened, t, Motion.liquidSize(t)));
    drawSeam();
  }
  window.addEventListener('resize', reshape);
  document.addEventListener('site-language', reshape);
  reducedMotion.addEventListener('change', () => {
    if (!reducedMotion.matches) return;
    magnifying = null;
    amount = 0;
    magnify();
  });

  // MARK: Apps: a click hops the icon and marks it as running, as the dock does on launch.

  for (const item of items.filter((entry) => entry.dataset.kind === 'app')) {
    const face = item.querySelector('.face');
    item.querySelector('.item-button').addEventListener('click', () => {
      item.classList.add('running');
      if (reducedMotion.matches || item.dataset.hopping) return;
      item.dataset.hopping = 'true';
      const start = performance.now();
      const hop = () => {
        const seconds = (performance.now() - start) / 1000;
        if (seconds >= 2 / 1.8) {
          face.style.transform = '';
          delete item.dataset.hopping;
          return;
        }
        const height = Math.abs(Math.sin(seconds * Math.PI * 1.8)) * iconSize() * 0.4;
        face.style.transform = `translateY(${-height}px)`;
        requestAnimationFrame(hop);
      };
      requestAnimationFrame(hop);
    });
  }

  // MARK: Music

  (function () {
    const panel = panels.get('music').element;
    const tracks = [...panel.querySelectorAll('.tracks li')].map((track) => track.dataset);
    const button = panel.querySelector('[data-music="toggle"]');
    const faceState = dock.querySelector('.face-state use');
    let index = 0;
    let position = Number(tracks[0].start || 0);
    let playing = false;
    let last = 0;
    let timer = null;

    const clock = (seconds) => `${Math.floor(seconds / 60)}:${String(Math.floor(seconds % 60)).padStart(2, '0')}`;

    function show() {
      const track = tracks[index];
      panel.querySelector('.track-title').textContent = track.title;
      panel.querySelector('.track-artist').textContent = track.artist;
      panel.querySelector('.cover use').setAttribute('href', track.cover);
      panel.querySelector('.elapsed').textContent = clock(position);
      panel.querySelector('.total').textContent = clock(Number(track.length));
      panel.querySelector('.progress i').style.width = `${(position / track.length) * 100}%`;
      dock.querySelector('.face-title').textContent = track.title;
      dock.querySelector('.widget-music .face-sub').textContent = track.artist;
      dock.querySelector('.face-cover use').setAttribute('href', track.cover);
    }

    function skip(by) {
      index = (index + by + tracks.length) % tracks.length;
      position = 0;
      last = performance.now();
      show();
    }

    function tick() {
      const now = performance.now();
      position += (now - last) / 1000;
      last = now;
      // A tab in the background ticks late: what is left over goes to the next tracks.
      while (position >= Number(tracks[index].length)) {
        position -= Number(tracks[index].length);
        index = (index + 1) % tracks.length;
      }
      show();
    }

    function toggle() {
      playing = !playing;
      button.dataset.playing = String(playing);
      faceState.setAttribute('href', playing ? '#ic-pause' : '#ic-play');
      if (playing) {
        last = performance.now();
        timer = window.setInterval(tick, 200);
      } else {
        window.clearInterval(timer);
        tick();
      }
    }

    button.addEventListener('click', toggle);
    panel.querySelector('[data-music="prev"]').addEventListener('click', () => skip(-1));
    panel.querySelector('[data-music="next"]').addEventListener('click', () => skip(1));
    show();
  }());

  // MARK: Calendar

  (function () {
    const panel = panels.get('calendar').element;
    const grid = panel.querySelector('.days');
    const agenda = [...panel.querySelectorAll('.agenda-day')];
    const free = panel.querySelector('.agenda-day[data-day="free"]');
    const busy = new Set(agenda.map((day) => day.dataset.day));

    function choose(day) {
      for (const other of grid.querySelectorAll('button')) {
        const chosen = other.dataset.day === day;
        other.setAttribute('aria-pressed', String(chosen));
        if (chosen) other.setAttribute('data-autofocus', '');
        else other.removeAttribute('data-autofocus');
      }
      const listed = busy.has(day);
      for (const block of agenda) block.hidden = block.dataset.day !== (listed ? day : 'free');
      free.querySelector('.agenda-number').textContent = day;
    }

    // December 2026 starts on a Tuesday.
    for (let blank = 0; blank < 2; blank++) grid.append(document.createElement('span'));
    for (let number = 1; number <= 31; number++) {
      const button = document.createElement('button');
      button.type = 'button';
      button.textContent = String(number);
      button.dataset.day = String(number);
      button.classList.toggle('busy', busy.has(String(number)));
      button.addEventListener('click', () => choose(button.dataset.day));
      grid.append(button);
    }
    choose('26');
  }());

  // MARK: Terminal

  (function () {
    const panel = panels.get('terminal').element;
    const output = panel.querySelector('.term-output');
    const form = panel.querySelector('.term-form');
    const input = form.querySelector('input');
    const answers = panel.querySelector('.term-source');
    const commands = [...answers.querySelectorAll('[data-cmd]')].map((answer) => answer.dataset.cmd)
      .filter((command) => command !== 'unknown');

    form.addEventListener('submit', (event) => {
      event.preventDefault();
      const typed = input.value.trim();
      input.value = '';
      if (!typed) return;
      const command = typed.toLowerCase();
      if (command === 'clear') {
        output.replaceChildren();
        return;
      }
      // What the person typed only ever goes in as text.
      const echo = document.createElement('p');
      echo.className = 'echo';
      echo.setAttribute('translate', 'no');
      echo.textContent = '$ ' + typed;
      const known = commands.includes(command);
      const answer = answers.querySelector(`[data-cmd="${known ? command : 'unknown'}"]`).cloneNode(true);
      if (!known) answer.querySelector('.typed').textContent = typed;
      output.append(echo, answer);
      output.scrollTop += echo.getBoundingClientRect().top - output.getBoundingClientRect().top;
    });
  }());

  // MARK: Clipboard

  (function () {
    const panel = panels.get('clipboard').element;
    const buttons = [...panel.querySelectorAll('.clips button')];
    const value = (button) => button.querySelector('.clip-value').textContent;
    for (const button of buttons) {
      button.addEventListener('click', () => {
        for (const other of buttons) other.setAttribute('aria-pressed', String(other === button));
        button.dataset.copied = value(button);
        copy(value(button)).catch(() => {
          // The browser refused: the item is still marked, as in the demonstration.
        });
      });
    }
    // Another language rewrites the items: a text that was not copied loses the mark.
    document.addEventListener('site-language', () => {
      for (const button of buttons) {
        if (value(button) !== button.dataset.copied) button.setAttribute('aria-pressed', 'false');
      }
    });
  }());

  async function copy(value) {
    await navigator.clipboard.writeText(value);
  }

  // MARK: Themes of the dock in the appearance section

  (function () {
    const wardrobe = document.querySelector('.wardrobe');
    const choices = [...wardrobe.querySelectorAll('[data-theme-choice]')];
    for (const choice of choices) {
      choice.addEventListener('click', () => {
        wardrobe.dataset.theme = choice.dataset.themeChoice;
        for (const other of choices) other.setAttribute('aria-pressed', String(other === choice));
      });
    }
  }());

  // MARK: Copying the installation command

  (function () {
    const button = document.querySelector('.copy');
    const command = document.getElementById('command');
    let timer = null;
    button.addEventListener('click', () => {
      const show = (state) => {
        button.dataset.state = state;
        window.clearTimeout(timer);
        timer = window.setTimeout(() => { delete button.dataset.state; }, 2500);
      };
      copy(command.textContent).then(() => show('done'), () => {
        window.getSelection().selectAllChildren(command);
        show('manual');
      });
    });
  }());

  dock.dataset.open = '';
}());
