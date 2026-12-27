#!/usr/bin/env python3
"""Check the site in a real browser, opened from file://. Needs Playwright for Python with Chromium.

Expected values come from the plan, the app's Swift sources, the disk image read me and the recording
of the app, never from the site's own code.
"""
import base64
import datetime
import json
import math
from pathlib import Path
import re
import subprocess
import time
import unittest

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[2]
SITE = ROOT / 'site'
PAGE = (SITE / 'index.html').as_uri()
OPENING = ROOT / 'Sources/MeuDock/PanelOpening.swift'
DOCK_VIEW = ROOT / 'Sources/MeuDock/DockView.swift'
INSTALLER = ROOT / 'scripts/install.sh'
READ_ME = ROOT / 'scripts/dmg/Read Me - Leia-me.txt'
# Measured on a recording of the app. Format: {"open": [{"t", "width", "height"}],
# "enter": [{"t", "progress"}], "leave": [{"t", "progress"}]}; t = 0 is the event that starts the motion.
REFERENCE = ROOT / 'Tests/scripts/site-reference.json'
WORKFLOW = ROOT / '.github/workflows/pages.yml'

REPOSITORY = 'https://github.com/LucasRuon/MeuDock'
INSTALL_COMMAND = f'curl -fsSL {REPOSITORY}/releases/latest/download/install.sh | bash'
WIDGETS = ['music', 'calendar', 'weather', 'terminal', 'clipboard']
SECTIONS = ['top', 'widgets', 'looks', 'agents', 'install', 'permissions', 'requirements', 'footer']
VIEWPORTS = {1440: 900, 768: 1024, 375: 812}
LANGUAGES = {'en': 'en', 'pt': 'pt-BR'}

# The app's dock: icon 64, magnified 72, cosine curve up to 2.4 icons; 0.23 s in and 0.20 s out.
ICON, MAGNIFIED, RANGE, ENTER, LEAVE = 64, 72, 2.4, 0.23, 0.20
TOLERANCE = 0.08
REDUCED_FADE = 0.12
# Corner radius of the bar: (64 + 2 * 8) * 0.3. A panel stands at most this far from either end.
BAR_RADIUS = 24
NAMES = {'en': ['Now playing', 'Calendar', 'Weather', 'Terminal', 'Clipboard'],
         'pt': ['Tocando agora', 'Calendário', 'Clima', 'Terminal', 'Área de transferência']}
WEEKDAYS = {'en': ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'],
            'pt': ['Segunda', 'Terça', 'Quarta', 'Quinta', 'Sexta', 'Sábado', 'Domingo']}
# Column headers of a month that starts its weeks on Sunday.
COLUMNS = {'en': ['S', 'M', 'T', 'W', 'T', 'F', 'S'], 'pt': ['D', 'S', 'T', 'Q', 'Q', 'S', 'S']}
# The conditions that keep the Pages workflow from publishing while the repository is private.
PAGES_CONDITIONS = {
    'build': '${{ !github.event.repository.private }}',
    'deploy': "${{ !github.event.repository.private && github.ref == 'refs/heads/main' }}",
}

# Texts that read the same in both languages: names, commands, and the weekday letters that coincide.
SAME_IN_BOTH = {
    'MeuDock', 'Widgets', 'EN', 'PT', 'English', 'Cardboard Sea', 'The Folding Tides', 'Paperton', 'Terminal',
    'Apple Silicon', 'GitHub', 'Bluetooth', 'Lumno', 'Neon Rain', 'Pixel', 'design', '.dmg', 'Bagel Fat One',
    'Onest', 'Café', 'help', 'widgets', 'themes', 'date', 'clear', '>_', '$', '#FFC23D', 'S', 'T',
    INSTALL_COMMAND,
    'xattr -dr com.apple.quarantine /Applications/MeuDock.app',
    '/Applications/MeuDock.app/Contents/MacOS/MeuDock --restore-native-dock',
}
BRANDS = ['apple', 'google', 'microsoft', 'spotify', 'safari', 'finder', 'chrome', 'firefox', 'slack', 'gmail',
          'outlook', 'youtube', 'netflix', 'github', 'figma', 'notion', 'zoom', 'whatsapp', 'instagram',
          'facebook', 'itunes', 'deezer', 'adobe', 'amazon', 'dropbox', 'discord']


def guide_commands():
    """The settings path, the xattr command and the restore command of each language part of the read me."""
    parts = re.split(r'^Portugu\S+s$', READ_ME.read_text(encoding='utf-8'), flags=re.M)
    found = {}
    for language, part in zip(('en', 'pt'), parts):
        lines = [line.strip() for line in part.splitlines()]
        found[language] = [next(line for line in lines if '›' in line),
                           next(line for line in lines if line.startswith('xattr ')),
                           next(line for line in lines if line.endswith('--restore-native-dock'))]
    return found


def ease_out(x):
    """SwiftUI's easeOut, the cubic Bezier (0, 0, 0.58, 1), solved for the progress at time `x`."""
    x = min(max(x, 0), 1)
    low, high = 0, 1
    for _ in range(50):
        middle = (low + high) / 2
        if 3 * (1 - middle) * middle ** 2 * 0.58 + middle ** 3 < x:
            low = middle
        else:
            high = middle
    return 3 * (1 - low) * low ** 2 + low ** 3


def app_magnification():
    """Seconds of the entry and of the exit of the magnification, as DockView.swift animates them."""
    found = re.search(r'\.animation\(\.easeOut\(duration: layout\.pointer == nil \? ([\d.]+) : ([\d.]+)\), '
                      r'value: layout\.pointer == nil\)', DOCK_VIEW.read_text(encoding='utf-8'))
    leave, enter = map(float, found.groups())
    return enter, leave


def readme_facts(language):
    """What a README says, by section: paragraphs, list items and table rows, without Markdown marks."""
    name, features, permissions, back = {
        'en': ('README.md', 'Features', 'Permissions', "How Apple's Dock comes back"),
        'pt': ('README.pt-BR.md', 'Recursos', 'Permissões', 'Como o Dock da Apple volta'),
    }[language]
    parts = re.split(r'^## (.+)$', (ROOT / name).read_text(encoding='utf-8'), flags=re.M)
    sections = dict(zip(parts[1::2], parts[2::2]))
    plain = lambda text: re.sub(r'[*`]', '', text).strip()
    groups, group = {}, None
    for line in sections[features].splitlines():
        if line.startswith('**'):
            group = plain(line)
        elif line.startswith('- '):
            groups.setdefault(group, []).append(plain(line[2:]))
    table = [[plain(cell) for cell in line.strip('|').split('|')]
             for line in sections[permissions].splitlines() if line.startswith('|')][2:]
    paragraphs = [plain(line) for line in sections[permissions].splitlines()
                  if line.strip() and not line.startswith('|')]
    ways = [line[2:] for line in sections[back].splitlines() if line.startswith('- ')]
    return {'groups': groups, 'permissions': table, 'paragraphs': paragraphs, 'ways': ways}


def swift_block(source, name):
    """The body of a computed property or function of PanelOpening."""
    start = source.index(name)
    end = source.find('\n    }\n', start)
    return source[start:end]


def app_opening():
    """The Liquid opening as the app's source has it."""
    source = OPENING.read_text(encoding='utf-8')
    keyframes = swift_block(source, 'var keyframes:')
    liquid = keyframes[keyframes.index('case .liquid:'):keyframes.index('case .popover:')]
    number = r'(\d+(?:\.\d+)?)'

    def value(block, pattern):
        return float(re.search(pattern, swift_block(source, block)).group(1))

    return {
        'keyframes': [tuple(map(float, frame))
                      for frame in re.findall(rf'\({number}, {number}, {number}\)', liquid)],
        'duration': value('var duration:', r'case \.liquid: return ' + number),
        'contentDelay': value('var contentDelay:', r'case \.liquid: return ' + number),
        'contentFade': value('func timing(', r'self == \.liquid \? duration \* ' + number),
        'reducedFade': value('func timing(', r'if reduceMotion .*fade: ' + number),
        'domeUntil': value('func topRadius(', r'\(t - ' + number + r'\) / '),
        'flatSpan': value('func topRadius(', r'\(t - [\d.]+\) / ' + number),
        'closing': float(re.search(r'closingDuration: TimeInterval = ' + number, source).group(1)),
        'lip': float(re.search(r'static let lip: CGFloat = ' + number, source).group(1)),
        'closedWidth': float(re.search(r'outline\.half \*= ' + number, source).group(1)),
        'closedHeight': float(re.search(r'outline\.height \*= ' + number, source).group(1)),
    }


def interpolate(frames, t, column):
    """Straight line between keyframes, as the app does."""
    for a, b in zip(frames, frames[1:]):
        if a[0] <= t <= b[0]:
            return a[column] + (b[column] - a[column]) * (t - a[0]) / (b[0] - a[0])
    return frames[0 if t <= 0 else -1][column]


def outline(clip):
    """Body width and height of a clip path: between the two straight sides, and from the bar to the top."""
    commands = [(command, [float(n) for n in re.findall(r'-?\d+(?:\.\d+)?', numbers)])
                for command, numbers in re.findall(r'([MQLZ])([^MQLZ]*)', clip[clip.index('M'):])]
    lines = [numbers for command, numbers in commands if command == 'L']
    ys = [y for _, numbers in commands for y in numbers[1::2]]
    return {'width': lines[-1][0] - lines[0][0], 'height': max(ys) - min(ys), 'base': max(ys)}


def crossing(points, level):
    """Instant at which a curve of (t, value) has covered `level` of the way from its first to its last value."""
    start, end = points[0][1], points[-1][1]
    target = start + (end - start) * level
    for (t0, v0), (t1, v1) in zip(points, points[1:]):
        if (v1 - target) * (end - start) >= 0:
            return t1 if v1 == v0 else t0 + (t1 - t0) * min(max((target - v0) / (v1 - v0), 0), 1)
    return points[-1][0]


def first_time(samples, condition):
    return next((sample['t'] for sample in samples if condition(sample)), math.inf)


# Samples a reading on every frame, from the event that starts the motion, on wall clock time. The loop
# starts after the page's own handler, so each frame is read after it has been drawn.
RECORD = '''([selector, type, reader, milliseconds]) => {
  const source = document.querySelector(selector);
  const read = eval(reader);
  window.samples = [];
  let start = null;
  source.addEventListener(type, () => { start = performance.now(); }, { capture: true, once: true });
  (type === 'click' ? document : source).addEventListener(type, () => {
    const loop = () => {
      const t = (performance.now() - start) / 1000;
      window.samples.push(Object.assign({ t }, read()));
      if (t * 1000 < milliseconds) requestAnimationFrame(loop);
    };
    loop();
  }, { once: true });
}'''

PANEL_READER = '''() => {
  const panel = document.getElementById('panel-NAME');
  return { clip: panel.querySelector('.panel-body').style.clipPath, hidden: panel.hidden,
           opacity: Number(getComputedStyle(panel).opacity),
           content: Number(getComputedStyle(panel.querySelector('.panel-content')).opacity) };
}'''

# Every text a person can meet, hidden or not, in document order.
ALL_TEXTS = '''() => {
  const texts = [];
  const walker = document.createTreeWalker(document.documentElement, NodeFilter.SHOW_TEXT);
  while (walker.nextNode()) {
    const node = walker.currentNode;
    if (node.parentElement.closest('script, style, svg')) continue;
    const text = node.textContent.replace(/\\s+/g, ' ').trim();
    if (/[\\p{L}]/u.test(text)) texts.push(text);
  }
  for (const element of document.querySelectorAll('[alt], [aria-label], [title], [placeholder], meta[content]')) {
    if (element.matches('meta') && element.name !== 'description') continue;
    for (const name of ['alt', 'aria-label', 'title', 'placeholder', 'content']) {
      const value = element.getAttribute(name);
      if (value) texts.push(value);
    }
  }
  return texts;
}'''

# Boxes of the visible text inside `scope`, with the color each is painted in.
TEXT_BOXES = '''(scope) => {
  const boxes = [];
  const clipped = (element, rect) => {
    let { left, top, right, bottom } = rect;
    for (let parent = element; parent && parent !== document.body; parent = parent.parentElement) {
      const style = getComputedStyle(parent);
      if (style.overflowX === 'visible' && style.overflowY === 'visible') continue;
      const box = parent.getBoundingClientRect();
      left = Math.max(left, box.left); top = Math.max(top, box.top);
      right = Math.min(right, box.right); bottom = Math.min(bottom, box.bottom);
    }
    return { left, top, right, bottom };
  };
  const add = (element, rect, color, label) => {
    const box = clipped(element, rect);
    // The glyph box of a font can be taller than the line that holds it.
    const own = element.getBoundingClientRect();
    box.top = Math.max(box.top, own.top);
    box.bottom = Math.min(box.bottom, own.bottom);
    if (box.right - box.left < 2 || box.bottom - box.top < 4) return;
    if (scope !== 'body' && getComputedStyle(element).pointerEvents !== 'none') {
      // Under an open panel, only what is on top counts. A hit test cannot see what ignores the pointer.
      const hit = document.elementFromPoint((box.left + box.right) / 2, (box.top + box.bottom) / 2);
      if (hit && !element.contains(hit) && !hit.contains(element)) return;
    }
    let opacity = 1;
    for (let parent = element; parent; parent = parent.parentElement) opacity *= Number(getComputedStyle(parent).opacity);
    boxes.push({ label, color, opacity, x: box.left + window.scrollX, y: box.top + window.scrollY,
                 width: box.right - box.left, height: box.bottom - box.top });
  };
  const visible = (element) => element.checkVisibility({ opacityProperty: true, visibilityProperty: true })
    && !element.closest('svg, .sr, .probe') && !element.closest('.name:not(.shown-name)');
  for (const root of document.querySelectorAll(scope)) {
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) {
      const node = walker.currentNode;
      const element = node.parentElement;
      if (!/[\\p{L}\\p{N}]/u.test(node.textContent) || !visible(element)) continue;
      const range = document.createRange();
      range.selectNodeContents(node);
      for (const rect of range.getClientRects()) {
        add(element, rect, getComputedStyle(element).color, node.textContent.trim());
      }
    }
    for (const input of root.querySelectorAll('input')) {
      if (!visible(input)) continue;
      const pseudo = input.value ? null : '::placeholder';
      const rect = input.getBoundingClientRect();
      const span = { left: rect.left, top: rect.top, right: Math.min(rect.right, rect.left + 40), bottom: rect.bottom };
      add(input, span, getComputedStyle(input, pseudo).color, input.value || input.placeholder);
    }
  }
  return boxes;
}'''

# Reads the background pixels under each box, and returns the boxes under 4.5:1.
LOW_CONTRAST = '''async ([picture, boxes]) => {
  const image = new Image();
  image.src = 'data:image/png;base64,' + picture;
  await image.decode();
  const canvas = document.createElement('canvas');
  canvas.width = image.width;
  canvas.height = image.height;
  const context = canvas.getContext('2d', { willReadFrequently: true });
  context.drawImage(image, 0, 0);
  const linear = (c) => (c /= 255) <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  const light = (r, g, b) => 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b);
  const failures = [];
  for (const box of boxes) {
    const [r, g, b, a = 1] = box.color.match(/[\\d.]+/g).map(Number);
    const alpha = a * box.opacity;
    const x = Math.max(Math.floor(box.x) + 1, 0);
    const y = Math.max(Math.floor(box.y) + 2, 0);
    const width = Math.min(Math.floor(box.width) - 2, canvas.width - x);
    const height = Math.min(Math.floor(box.height) - 4, canvas.height - y);
    if (width < 1 || height < 1) continue;
    const data = context.getImageData(x, y, width, height).data;
    const ratios = [];
    for (let i = 0; i < data.length; i += 4) {
      const under = data.slice(i, i + 3);
      const front = light(...[r, g, b].map((c, n) => c * alpha + under[n] * (1 - alpha)));
      const back = light(...under);
      ratios.push((Math.max(front, back) + 0.05) / (Math.min(front, back) + 0.05));
    }
    ratios.sort((p, q) => p - q);
    // Two pixels in a hundred may be a hairline that crosses the box.
    const worst = ratios[Math.floor(ratios.length * 0.02)];
    if (worst < 4.5) failures.push(box.label + ' ' + box.color + ' ' + worst.toFixed(2));
  }
  return failures;
}'''

HIDE_TEXT = '''*, *::before, *::after, *::placeholder { color: transparent !important;
  -webkit-text-fill-color: transparent !important; text-shadow: none !important;
  text-decoration-color: transparent !important; caret-color: transparent !important; transition: none !important; }'''


class SiteTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.playwright = sync_playwright().start()
        cls.browser = cls.playwright.chromium.launch()

    @classmethod
    def tearDownClass(cls):
        cls.browser.close()
        cls.playwright.stop()

    def open(self, width=1440, query='?lang=en', script=None, **options):
        """A page of its own, which must end the test without a script or console error."""
        context = self.browser.new_context(viewport={'width': width, 'height': VIEWPORTS[width]}, **options)
        self.addCleanup(context.close)
        if script:
            context.add_init_script(script)
        page = context.new_page()
        page.errors = []
        page.on('pageerror', lambda error: page.errors.append(str(error)))
        page.on('console', lambda message: page.errors.append(message.text) if message.type == 'error' else None)
        self.addCleanup(lambda: self.assertEqual(page.errors, []))
        page.goto(PAGE + query)
        page.evaluate('document.fonts.ready.then(() => true)')
        return page

    def record(self, page, selector, event, reader, action, milliseconds=1200):
        page.evaluate(RECORD, [selector, event, reader, milliseconds])
        action()
        page.wait_for_timeout(milliseconds + 250)
        return page.evaluate('window.samples')

    def button(self, page, name):
        return page.locator(f'#dock [data-widget="{name}"] button')

    def app(self, page, name):
        return page.locator(f'#dock [data-app="{name}"] button')

    def shown_panels(self, page):
        return page.evaluate("[...document.querySelectorAll('.panel')].filter(p => !p.hidden).map(p => p.dataset.panel)")

    def app_widths(self, page):
        return page.evaluate("[...document.querySelectorAll('#dock .app')].filter(i => i.offsetParent)"
                             ".map(i => i.getBoundingClientRect().width)")

    def rest_center(self, locator):
        box = locator.bounding_box()
        return box['x'] + box['width'] / 2, box['y'] + box['height'] / 2

    def open_panel(self, page, name):
        self.button(page, name).click()
        page.wait_for_timeout(950)

    # MARK: Page

    def test_sections_in_order(self):
        page = self.open()
        tops = page.evaluate('(ids) => ids.map(id => document.getElementById(id).getBoundingClientRect().top)', SECTIONS)
        self.assertEqual(tops, sorted(tops))
        expected = {
            'top': ['MeuDock', 'A dock that does things.'],
            'widgets': ['Widgets that do things', 'calendar', 'terminal', 'Clipboard'],
            'looks': ['themes', 'Icon packs', 'Pets', 'Dock sets'],
            'agents': ['AI agents', 'GitHub', 'Terminal'],
            'install': ['Terminal', '.dmg', 'First launch'],
            'permissions': ['Accessibility', "How Apple's Dock comes back"],
            'requirements': ['macOS 14 or newer', 'Apple Silicon'],
            'footer': ['GitHub', 'not affiliated'],
        }
        for section, texts in expected.items():
            element = page.locator('#' + section)
            self.assertTrue(element.is_visible(), section)
            found = element.inner_text().lower()
            for text in texts:
                self.assertIn(text.lower(), found, section)
        self.assertEqual(page.locator('#top #dock').count(), 1)
        self.assertEqual(page.locator(f'#footer a[href="{REPOSITORY}"]').count(), 1)
        for width in (1440, 375):
            for language in LANGUAGES:
                page = self.open(width, f'?lang={language}')
                for selector in ('#top h1', '#dock'):
                    box = page.locator(selector).bounding_box()
                    self.assertGreaterEqual(box['y'], 0, (width, language, selector))
                    self.assertLessEqual(box['y'] + box['height'], VIEWPORTS[width], (width, language, selector))
                heading, dock = page.locator('#top h1').bounding_box(), page.locator('#dock').bounding_box()
                self.assertLess(heading['y'] + heading['height'], dock['y'])

    def test_facts_match_the_readme(self):
        for language in LANGUAGES:
            facts = readme_facts(language)
            page = self.open(query=f'?lang={language}')
            texts = lambda selector: [' '.join(t.split()) for t in page.locator(selector).all_text_contents()]
            end = lambda text: text.rstrip('.')
            lower = lambda text: text[0].lower() + text[1:]
            with self.subTest(language=language, facts='permissions'):
                rows = list(zip(texts('#permissions .permissions-list dt'),
                                map(end, texts('#permissions .permissions-list dd'))))
                self.assertEqual(len(rows), 11)
                for tag in ('dt', 'dd'):
                    self.assertEqual(len(texts(f'#permissions .permissions-list {tag}')), 11, tag)
                self.assertEqual(rows, [(name, end(purpose)) for name, purpose in facts['permissions']])
                self.assertEqual(texts('#permissions > .wrap > .intro'), facts['paragraphs'][:1])
                self.assertEqual(texts('#permissions > .wrap > .fine'), facts['paragraphs'][1:2])
            groups = facts['groups']
            dock, widgets, agents, look = (groups[name] for name in {
                'en': ('The dock', 'Widgets', 'AI agents', 'Look'),
                'pt': ('O dock', 'Widgets', 'Agentes de IA', 'Visual')}[language])
            with self.subTest(language=language, facts='widgets'):
                listed = [item.split(': ', 1) for item in widgets]
                # The last one, widgets of your own, is told with the terminal.
                expected = [(name, lower(end(what))) for name, what in listed[:-1]]
                self.assertEqual(len(expected), 6)
                for tag in ('dt', 'dd'):
                    self.assertEqual(len(texts(f'#widgets {tag}')), 6, tag)
                self.assertEqual([(name, lower(end(what))) for name, what in zip(texts('#widgets dt'),
                                                                                texts('#widgets dd'))], expected)
            with self.subTest(language=language, facts='agents'):
                sessions, approvals, limits = agents
                names = re.search({'en': r'from (.+?):', 'pt': r'do (.+?):'}[language], sessions).group(1)
                first, second, third = texts('#agents .agents-text p')[:3]
                self.assertIn({'en': f'of {names} is doing', 'pt': f'do {names} está fazendo'}[language], first)
                self.assertEqual((end(second), end(third)), (end(approvals), end(limits)))
            with self.subTest(language=language, facts='ways back'):
                quit_way, signal, watchdog, setting = facts['ways']
                bold = lambda line: re.search(r'\*\*(.+?)\*\*', line).group(1)
                expected = [bold(quit_way), re.search(r'SIG\w+.*SIG\w+', signal).group(),
                            watchdog.split(', ', 1)[1], bold(setting)]
                said = texts('#permissions .returns p')
                self.assertEqual(len(said), len(expected))
                for text, fact in zip(said, expected):
                    self.assertIn(fact, text)
            with self.subTest(language=language, facts='dock sets and pets'):
                *sets, last = texts('#looks .tags li')
                joined = ', '.join(sets) + {'en': ' and ', 'pt': ' e '}[language] + last
                self.assertTrue(dock[-1].endswith(joined), (dock[-1], joined))
                pets = look[-1].split(': ', 1)[1]
                self.assertIn(lower(pets), lower(texts('#looks .wardrobe-notes p')[-1]))

    def test_install_has_the_first_launch_steps(self):
        commands = guide_commands()
        # The five points of criterion 18, each a whole sentence. The block of macOS is for a .dmg that a
        # browser downloaded; the Terminal line leaves the app open.
        sentences = {
            'en': ['MeuDock is not notarized by Apple, so macOS refuses to open it the first time when you download '
                   'the .dmg with a browser.',
                   'The Terminal line above removes the download mark and opens the app itself, so it needs none of '
                   'the next two steps.',
                   'It disappears while MeuDock is running and comes back when you quit MeuDock.'],
            'pt': ['O MeuDock não é notarizado pela Apple, por isso o macOS se recusa a abri-lo na primeira vez '
                   'quando você baixa o .dmg pelo navegador.',
                   'A linha do Terminal acima retira a marca de download e já abre o app, então não precisa dos dois '
                   'passos seguintes.',
                   'Ele some enquanto o MeuDock está rodando e volta quando você encerra o MeuDock.'],
        }
        installer = INSTALLER.read_text(encoding='utf-8')
        self.assertIn('/usr/bin/xattr -dr com.apple.quarantine "$STAGE/MeuDock.app"', installer)
        self.assertIn('open "$APP"', installer)
        for language in LANGUAGES:
            page = self.open(query=f'?lang={language}')
            self.assertEqual(page.locator('#install #command').inner_text(), INSTALL_COMMAND)
            self.assertEqual(page.locator('#install a', has_text='.dmg').get_attribute('href'),
                             REPOSITORY + '/releases/latest')
            steps = page.locator('#install .first-launch').inner_text()
            for expected in commands[language] + sentences[language]:
                self.assertIn(expected, steps, language)

    # MARK: Magnification

    def test_magnification_curve(self):
        page = self.open()
        peak = MAGNIFIED / ICON
        scale = lambda distance: page.evaluate('d => MeuDockMotion.scale(d, 64)', distance)
        self.assertAlmostEqual(scale(0), peak)
        for distance in (RANGE * ICON, RANGE * ICON + 1, 500, -RANGE * ICON):
            self.assertEqual(scale(distance), 1)
        for distance in (1.2 * ICON, -1.2 * ICON):
            self.assertAlmostEqual(scale(distance), 1 + (peak - 1) / 2)
        # On the page: the icon under a still pointer reaches 72, its neighbor follows the cosine.
        x, y = self.rest_center(self.app(page, 'lantern'))
        neighbor = self.rest_center(self.app(page, 'teapot'))[0]
        page.mouse.move(x, y)
        page.wait_for_timeout(450)
        widths = self.app_widths(page)
        self.assertAlmostEqual(widths[2], MAGNIFIED, delta=0.2)
        expected = ICON * (1 + (peak - 1) * (math.cos(math.pi * (x - neighbor) / (RANGE * ICON)) + 1) / 2)
        self.assertAlmostEqual(widths[1], expected, delta=0.2)
        # Widgets do not magnify, even with the pointer on them.
        widgets = "[...document.querySelectorAll('#dock .widget')].map(i => [i, ...i.querySelectorAll(':not(.name)')].map(" \
                  "e => e.getBoundingClientRect()).map(r => [r.width, r.height].map(Math.round)))"
        page.mouse.move(5, 5)
        page.wait_for_timeout(400)
        rest = page.evaluate(widgets)
        box = self.button(page, 'music').bounding_box()
        page.mouse.move(box['x'] + 6, box['y'] + box['height'] / 2)
        page.wait_for_timeout(450)
        self.assertEqual(page.evaluate(widgets), rest)
        self.assertGreater(max(self.app_widths(page)), ICON)

    def test_magnification_timing(self):
        entry, leaving = app_magnification()
        self.assertEqual((entry, leaving), (ENTER, LEAVE))
        page = self.open()
        self.assertEqual(page.evaluate('[MeuDockMotion.ENTER, MeuDockMotion.LEAVE]'), [entry, leaving])
        for x in (0, 0.1, 0.25, 0.5, 0.75, 0.9, 1):
            self.assertAlmostEqual(page.evaluate('x => MeuDockMotion.easeOut(x)', x), ease_out(x), delta=0.001)
        reader = """() => ({ icon: document.querySelector('[data-app=lantern]').getBoundingClientRect().width,
          bar: document.getElementById('dock').getBoundingClientRect().width,
          apps: [...document.querySelectorAll('#dock .app')].reduce((s, i) => s + i.getBoundingClientRect().width, 0) })"""
        x, y = self.rest_center(self.app(page, 'lantern'))
        page.mouse.move(5, 5)
        enter = self.record(page, '#dock', 'pointerenter', reader, lambda: page.mouse.move(x, y), 600)
        rest, full = enter[0], enter[-1]
        self.assertAlmostEqual(rest['icon'], ICON, delta=1.5)
        self.assertAlmostEqual(full['icon'], MAGNIFIED, delta=0.2)
        ended = first_time(enter, lambda s: abs(s['icon'] - full['icon']) < 0.1)
        self.assertAlmostEqual(ended, ENTER, delta=TOLERANCE)
        self.assertLess(first_time(enter, lambda s: s['icon'] > ICON + 1), ENTER / 2)
        for sample in enter:
            # The bar grows together with the icons.
            self.assertAlmostEqual(sample['bar'] - sample['apps'], full['bar'] - full['apps'], delta=1)
        self.assertGreater(full['bar'], rest['bar'] + 8)
        leave = self.record(page, '#dock', 'pointerleave', reader, lambda: page.mouse.move(5, 5), 600)
        ended = first_time(leave, lambda s: abs(s['icon'] - ICON) < 0.1)
        self.assertAlmostEqual(ended, LEAVE, delta=TOLERANCE)
        self.assertGreater(leave[1]['icon'], ICON + 4)
        # What is drawn on each frame follows the app's curve over the app's duration, to 5% of the way.
        for samples, seconds, start, finish in ((enter, entry, ICON, MAGNIFIED), (leave, leaving, MAGNIFIED, ICON)):
            self.assertGreater(len(samples), 10)
            for sample in samples:
                expected = start + (finish - start) * ease_out(sample['t'] / seconds)
                self.assertAlmostEqual(sample['icon'], expected, delta=0.4, msg=(seconds, sample['t']))

    # MARK: Opening

    def test_opening_matches_the_app_source(self):
        app = app_opening()
        self.assertEqual(len(app['keyframes']), 7)
        page = self.open()
        times = [frame[0] for frame in app['keyframes']]
        times += [(a + b) / 2 for a, b in zip(times, times[1:])] + [0.1, 0.4, 0.9]
        for t in times:
            size = page.evaluate('t => MeuDockMotion.liquidSize(t)', t)
            self.assertAlmostEqual(size['width'], interpolate(app['keyframes'], t, 1), msg=t)
            self.assertAlmostEqual(size['height'], interpolate(app['keyframes'], t, 2), msg=t)
        half, height, foot, theme = 150, 100, 16, 24
        for t in (0, 0.3, app['domeUntil'], 0.8, 0.9, 1):
            dome = max(min(half, height - foot), 0)
            flat = min(max((t - app['domeUntil']) / app['flatSpan'], 0), 1)
            radius = page.evaluate('a => MeuDockMotion.topRadius(...a)', [t, half, height, foot, theme])
            self.assertAlmostEqual(radius, dome + (theme - dome) * flat, msg=t)
        constants = {'DURATION': 'duration', 'CONTENT_DELAY': 'contentDelay', 'CONTENT_FADE': 'contentFade',
                     'CLOSING': 'closing', 'LIP': 'lip', 'REDUCED_FADE': 'reducedFade',
                     'CLOSED_WIDTH': 'closedWidth', 'CLOSED_HEIGHT': 'closedHeight'}
        for name, key in constants.items():
            self.assertEqual(page.evaluate('name => MeuDockMotion[name]', name), app[key], name)

    def test_each_widget_opens_its_panel(self):
        # The button keeps its name while its own panel is open over the label.
        for language in LANGUAGES:
            page = self.open(query=f'?lang={language}')
            dock = page.locator('#dock')
            for widget, label in zip(WIDGETS, NAMES[language]):
                named = dock.get_by_role('button', name=label, exact=True)
                self.assertEqual(named.count(), 1, label)
                self.assertEqual(named.evaluate('e => e.closest(".item").dataset.widget'), widget)
                self.open_panel(page, widget)
                self.assertEqual(dock.get_by_role('button', name=label, exact=True, expanded=True).count(), 1, label)
                self.assertFalse(dock.locator(f'[data-widget="{widget}"] .name').evaluate(
                    'e => e.checkVisibility({ opacityProperty: true })'), 'the label stays out of sight')
                named.click()
                page.wait_for_timeout(300)
                self.assertEqual(named.count(), 1, label)
        page = self.open()
        # Where each widget and the bar stand before the pointer magnifies anything.
        widgets = {name: self.button(page, name).bounding_box() for name in WIDGETS}
        bar = page.locator('#dock').bounding_box()
        for name in WIDGETS:
            button = self.button(page, name)
            self.assertEqual(button.get_attribute('aria-expanded'), 'false')
            self.open_panel(page, name)
            self.assertEqual(self.shown_panels(page), [name])
            self.assertEqual(button.get_attribute('aria-expanded'), 'true')
            self.assertEqual(button.get_attribute('aria-controls'), 'panel-' + name)
            panel = page.locator('#panel-' + name)
            box = panel.bounding_box()
            shape = outline(panel.locator('.panel-body').evaluate('e => e.style.clipPath'))
            # Fully open, standing on the bar, one point into it.
            self.assertAlmostEqual(shape['height'], box['height'] - 2, delta=0.5, msg=name)
            self.assertAlmostEqual(shape['width'], box['width'] - 32, delta=0.5, msg=name)
            self.assertAlmostEqual(box['y'] + shape['base'], page.locator('#dock').bounding_box()['y'] + 1,
                                   delta=1.5, msg=name)
            self.assertGreater(len(panel.inner_text()), 10, name)
            # Over its own widget, or held at the end of the straight stretch of the bar, on the widget's side.
            over = widgets[name]['x'] + widgets[name]['width'] / 2
            center = box['x'] + box['width'] / 2
            self.assertTrue(box['x'] <= over <= box['x'] + box['width'], (name, over, box))
            if abs(center - over) > 1:
                if over > center:
                    end, limit = box['x'] + box['width'], bar['x'] + bar['width']
                    self.assertTrue(limit - BAR_RADIUS - 1 <= end <= limit, (name, end, limit))
                else:
                    end, limit = box['x'], bar['x']
                    self.assertTrue(limit <= end <= limit + BAR_RADIUS + 1, (name, end, limit))
            # The border of the bar opens between the two feet.
            rim = page.locator('.dock-rim')
            clip = rim.evaluate('e => e.style.clipPath')
            self.assertIn('evenodd', clip, name)
            hole = sorted({float(x) for x in re.findall(r'(-?[\d.]+)px 2px', clip)})
            self.assertEqual(len(hole), 2, clip)
            left = box['x'] - rim.bounding_box()['x']
            self.assertAlmostEqual(hole[0], left, delta=1.5, msg=name)
            self.assertAlmostEqual(hole[1], left + box['width'], delta=1.5, msg=name)
            button.click()
            page.wait_for_timeout(300)
            self.assertEqual(self.shown_panels(page), [])
            self.assertEqual(rim.evaluate('e => e.style.clipPath'), '', name)

    def test_panel_feet_stand_on_the_straight_edge(self):
        # The round corner of the bar starts one radius before each end; a foot past it leaves a notch.
        read = """name => [document.querySelector('#panel-' + name), document.querySelector('#dock')]
            .map(e => e.getBoundingClientRect()).map(r => [r.left, r.right])"""
        for width in (1440, 768, 375):
            page = self.open(width=width)
            bar = page.locator('#dock').bounding_box()
            radius = float(page.locator('.dock-rim').evaluate('e => parseFloat(getComputedStyle(e).borderTopLeftRadius)'))
            self.assertAlmostEqual(radius, bar['height'] * 0.3, delta=0.5)
            for name in WIDGETS:
                with self.subTest(width=width, widget=name):
                    self.open_panel(page, name)
                    left, right = page.evaluate(read, name)[0]
                    self.assertGreaterEqual(left, bar['x'] + radius - 0.5)
                    self.assertLessEqual(right, bar['x'] + bar['width'] - radius + 0.5)

    def test_opening_timing(self):
        app = app_opening()
        duration = app['duration']
        page = self.open()
        samples = self.record(page, '#dock [data-widget="calendar"] button', 'click',
                              PANEL_READER.replace('NAME', 'calendar'), self.button(page, 'calendar').click)
        heights = [outline(sample['clip'])['height'] for sample in samples]
        full = heights[-1]
        self.assertAlmostEqual(first_time(samples, lambda s: outline(s['clip'])['height'] >= full - 0.5),
                               duration, delta=TOLERANCE)
        self.assertEqual(heights, sorted(heights))
        bases = {round(outline(sample['clip'])['base']) for sample in samples}
        self.assertEqual(len(bases), 1, 'the panel rises from the dock')
        points = [(sample['t'], height / full) for sample, height in zip(samples, heights)]
        frames = app['keyframes']
        expected = [(i / 1000 * duration, interpolate(frames, i / 1000, 2)) for i in range(1001)]
        for level in (0.25, 0.5, 0.75):
            self.assertAlmostEqual(crossing(points, level), crossing(expected, level), delta=TOLERANCE, msg=level)
        delay, fade = duration * app['contentDelay'], duration * app['contentFade']
        for sample in samples:
            if sample['t'] < delay - TOLERANCE:
                self.assertEqual(sample['content'], 0, sample['t'])
        self.assertAlmostEqual(first_time(samples, lambda s: s['content'] > 0.05), delay, delta=TOLERANCE)
        self.assertAlmostEqual(first_time(samples, lambda s: s['content'] > 0.99), delay + fade, delta=TOLERANCE)

    def test_panel_closes(self):
        page = self.open()
        calendar = self.button(page, 'calendar')

        def closed():
            page.wait_for_timeout(300)
            self.assertEqual(self.shown_panels(page), [])
            self.assertEqual(calendar.get_attribute('aria-expanded'), 'false')

        # Clicking outside, with the outline shrinking to 0.9 x 0.6 in 0.09 s.
        self.open_panel(page, 'calendar')
        samples = self.record(page, '#top h1', 'click', PANEL_READER.replace('NAME', 'calendar'),
                              page.locator('#top h1').click, 400)
        full = outline(samples[0]['clip'])
        self.assertAlmostEqual(first_time(samples, lambda s: s['hidden']), 0.09, delta=TOLERANCE)
        shrinking = [outline(s['clip']) for s in samples if not s['hidden'] and s['clip']]
        self.assertLess(shrinking[-1]['height'], full['height'])
        self.assertGreaterEqual(shrinking[-1]['height'], full['height'] * 0.6 - 1)
        self.assertGreaterEqual(shrinking[-1]['width'], full['width'] * 0.9 - 1)
        closed()
        # Escape, with the focus back on the widget.
        self.open_panel(page, 'calendar')
        page.keyboard.press('Escape')
        closed()
        self.assertTrue(calendar.evaluate('e => document.activeElement === e'))
        # Clicking the widget again.
        self.open_panel(page, 'calendar')
        calendar.click()
        closed()
        # Clicks inside the panel do not close it.
        self.open_panel(page, 'calendar')
        page.locator('#panel-calendar .days button', has_text='27').click()
        page.locator('#panel-calendar .month-name').click()
        page.wait_for_timeout(200)
        self.assertEqual(self.shown_panels(page), ['calendar'])
        # Nor does a press that starts inside and is let go outside.
        inside = page.locator('#panel-calendar .month-name').bounding_box()
        page.mouse.move(inside['x'] + inside['width'] / 2, inside['y'] + inside['height'] / 2)
        page.mouse.down()
        page.mouse.move(120, 120, steps=4)
        page.mouse.up()
        page.wait_for_timeout(250)
        self.assertEqual(self.shown_panels(page), ['calendar'])
        # The empty room beside the feet is outside the outline, also halfway through the opening.
        box = page.locator('#panel-calendar').bounding_box()
        page.mouse.click(box['x'] + 5, box['y'] + 60)
        closed()
        calendar.click()
        page.wait_for_timeout(200)
        page.mouse.click(box['x'] + 40, box['y'] + 20)
        closed()
        self.open_panel(page, 'calendar')
        # A press that the system cancels does not hold the next click, here from the keyboard.
        page.locator('#panel-calendar .month-name').dispatch_event('pointerdown')
        page.locator('#panel-calendar .month-name').dispatch_event('pointercancel')
        page.locator('#top h1').evaluate('e => e.click()')
        closed()
        self.open_panel(page, 'calendar')
        # A click on the bar, between items, is outside.
        page.locator('#dock .separator').click(force=True)
        closed()

    def test_only_one_panel_is_open(self):
        page = self.open()
        self.button(page, 'music').click()
        page.wait_for_timeout(250)
        self.button(page, 'calendar').click()
        page.wait_for_timeout(200)
        self.assertEqual(self.shown_panels(page), ['calendar'])
        for name in WIDGETS:
            self.open_panel(page, name)
            self.assertEqual(self.shown_panels(page), [name])
            self.assertEqual(page.locator('#dock [aria-expanded="true"]').count(), 1)
        # Back and forth, faster than the closing.
        for name in ('music', 'weather', 'music'):
            self.button(page, name).click()
        page.wait_for_timeout(950)
        self.assertEqual(self.shown_panels(page), ['music'])
        panel = page.locator('#panel-music')
        self.assertEqual(panel.evaluate('e => getComputedStyle(e).opacity'), '1')

    # MARK: Panels

    def test_music_controls(self):
        for language, (play, pause) in {'en': ('Play', 'Pause'), 'pt': ('Tocar', 'Pausar')}.items():
            page = self.open(query=f'?lang={language}')
            self.open_panel(page, 'music')
            panel = page.locator('#panel-music')
            elapsed = lambda: panel.locator('.elapsed').inner_text()
            seconds = lambda: sum(int(part) * unit for part, unit in zip(elapsed().split(':'), (60, 1)))
            bar = lambda: panel.locator('.progress i').bounding_box()['width']
            before = elapsed()
            page.wait_for_timeout(1200)
            self.assertEqual(elapsed(), before)
            start, width, clock = seconds(), bar(), time.monotonic()
            panel.get_by_role('button', name=play, exact=True).click()
            self.assertEqual(panel.get_by_role('button', name=play, exact=True).count(), 0)
            page.wait_for_timeout(2200)
            self.assertAlmostEqual(seconds() - start, time.monotonic() - clock, delta=1.2)
            self.assertGreater(bar(), width)
            panel.get_by_role('button', name=pause, exact=True).click()
            self.assertEqual(panel.get_by_role('button', name=pause, exact=True).count(), 0)
            stopped = elapsed()
            page.wait_for_timeout(1200)
            self.assertEqual(elapsed(), stopped)
        page = self.open()
        self.open_panel(page, 'music')
        title = lambda: page.locator('#panel-music .track-title').inner_text()
        first = title()
        page.get_by_role('button', name='Next track').click()
        self.assertNotEqual(title(), first)
        page.get_by_role('button', name='Previous track').click()
        self.assertEqual(title(), first)

    def test_calendar_changes_day(self):
        page = self.open()
        self.open_panel(page, 'calendar')
        panel = page.locator('#panel-calendar')
        pressed = lambda: panel.locator('.days [aria-pressed="true"]').all_inner_texts()
        day = lambda number: panel.locator('.days button', has_text=re.compile(f'^{number}$'))
        self.assertEqual(pressed(), ['26'])
        self.assertIn('Product meeting', panel.locator('.agenda').inner_text())
        day(27).click()
        self.assertEqual(pressed(), ['27'])
        agenda = panel.locator('.agenda').inner_text()
        self.assertIn("Pedro's birthday", agenda)
        self.assertNotIn('Product meeting', agenda)
        day(7).click()
        self.assertEqual(pressed(), ['7'])
        agenda = panel.locator('.agenda').inner_text()
        self.assertIn('December 7', agenda)
        self.assertIn('Nothing planned.', agenda)
        page.locator('[data-lang="pt"]').click()
        self.assertIn('7 de dezembro', panel.locator('.agenda').inner_text())
        for language in LANGUAGES:
            page = self.open(query=f'?lang={language}')
            self.open_panel(page, 'calendar')
            panel = page.locator('#panel-calendar')
            headers = panel.locator('.weekdays span')
            self.assertEqual(headers.all_inner_texts(), COLUMNS[language])
            columns = [self.rest_center(headers.nth(i))[0] for i in range(7)]
            for number in range(1, 32):
                date = datetime.date(2026, 12, number)
                button = panel.locator('.days button', has_text=re.compile(f'^{number}$'))
                self.assertAlmostEqual(self.rest_center(button)[0], columns[(date.weekday() + 1) % 7], delta=2,
                                       msg=(language, number))
                button.click()
                said = panel.locator('.agenda-day:visible .agenda-date').inner_text()
                written = {'en': f'December {number}', 'pt': f'{number} de dezembro'}[language]
                if panel.locator('.agenda-day:visible .event').count():
                    written = f'{WEEKDAYS[language][date.weekday()]}, {written}'
                self.assertEqual(said, written)
            # The forecast is for the three days after the day of the demonstration.
            self.assertEqual(page.locator('#panel-weather .forecast li > span:first-child').all_text_contents(),
                             [WEEKDAYS[language][datetime.date(2026, 12, n).weekday()] for n in (27, 28, 29)])

    def test_terminal_commands(self):
        page = self.open()
        self.open_panel(page, 'terminal')
        output = page.locator('#panel-terminal .term-output')
        entry = page.locator('#panel-terminal input')

        def run(command):
            entry.fill(command)
            entry.press('Enter')
            return output.inner_text()

        listed = run('help').split('$ help', 1)[1]
        commands = [line.split()[0] for line in listed.splitlines() if line.strip()]
        self.assertIn('help', commands)
        self.assertGreaterEqual(len(commands), 3)
        demonstration = page.eval_on_selector_all('#panel-terminal .term-source [data-cmd]',
                                                  'e => e.map(a => a.dataset.cmd)')
        self.assertEqual(sorted(commands), sorted(set(demonstration) - {'unknown'}))
        for command in commands:
            before = output.inner_text()
            after = run(command)
            if command == 'clear':
                self.assertEqual(after.strip(), '')
                continue
            answer = after.split('$ ' + command)[-1].strip()
            self.assertTrue(answer, command)
            self.assertNotIn('not found', answer, command)
            self.assertNotEqual(after, before)
        typed = '<b id="injected">boom</b>'
        after = run(typed)
        self.assertIn('Command not found', after)
        self.assertIn(typed, after)
        self.assertEqual(page.locator('#injected').count(), 0)

    def test_clipboard_marks_the_item(self):
        refuses = "navigator.clipboard.writeText = () => Promise.reject(new DOMException('no', 'NotAllowedError'));"
        accepts = 'window.copied = []; navigator.clipboard.writeText = (t) => { window.copied.push(t); return Promise.resolve(); };'
        for script in (accepts, refuses):
            page = self.open(script=script)
            self.open_panel(page, 'clipboard')
            items = page.locator('#panel-clipboard .clips button')
            self.assertGreaterEqual(items.count(), 3)
            for index in (1, 2, 0):
                items.nth(index).click()
                page.wait_for_timeout(50)
                marked = [i for i in range(items.count()) if items.nth(i).get_attribute('aria-pressed') == 'true']
                self.assertEqual(marked, [index])
                labelled = [i for i in range(items.count()) if 'Copied' in items.nth(i).inner_text()]
                self.assertEqual(labelled, [index])
            if script == accepts:
                values = [items.nth(i).locator('.clip-value').inner_text() for i in (1, 2, 0)]
                self.assertEqual(page.evaluate('window.copied'), values)
        # The mark stays with the text that was copied, not with its row.
        page = self.open(script=accepts)
        self.open_panel(page, 'clipboard')
        items = page.locator('#panel-clipboard .clips button')

        def marked():
            return [i for i in range(items.count()) if items.nth(i).get_attribute('aria-pressed') == 'true']

        def switch(language):
            page.locator(f'[data-lang="{language}"]').click()
            self.assertEqual(self.shown_panels(page), ['clipboard'])

        # A sentence reads otherwise in Portuguese, and coming back does not copy it again.
        for index in (0, 2, 3):
            items.nth(index).click()
            self.assertEqual(marked(), [index])
            switch('pt')
            self.assertEqual(marked(), [], index)
            self.assertNotIn('Copiado', page.locator('#panel-clipboard .clips').inner_text())
            switch('en')
            self.assertEqual(marked(), [], index)
        # The color reads the same in both.
        items.nth(1).click()
        for language, mark in (('pt', 'Copiado'), ('en', 'Copied')):
            switch(language)
            self.assertEqual(marked(), [1], language)
            self.assertIn(mark, items.nth(1).inner_text())

    # MARK: Motion, input and devices

    def test_motion_follows_the_recording(self):
        self.assertTrue(REFERENCE.is_file(), f'{REFERENCE} holds the measurement of the app and does not exist')
        reference = json.loads(REFERENCE.read_text(encoding='utf-8'))
        page = self.open()
        samples = self.record(page, '#dock [data-widget="calendar"] button', 'click',
                              PANEL_READER.replace('NAME', 'calendar'), self.button(page, 'calendar').click)
        shapes = [outline(sample['clip']) for sample in samples]
        measured = {name: [(sample['t'], shape[name] / shapes[-1][name]) for sample, shape in zip(samples, shapes)]
                    for name in ('width', 'height')}
        recorded = {name: [(point['t'], point[name]) for point in reference['open']] for name in measured}

        # As in the recording, magnification is read from how far the calendar widget moves.
        page = self.open()
        reader = "() => ({ x: document.querySelector('[data-widget=calendar]').getBoundingClientRect().x })"
        x, y = self.rest_center(self.app(page, 'lantern'))
        page.mouse.move(5, 5)
        enter = self.record(page, '#dock', 'pointerenter', reader, lambda: page.mouse.move(x, y), 600)
        leave = self.record(page, '#dock', 'pointerleave', reader, lambda: page.mouse.move(5, 5), 600)
        rest, full = leave[-1]['x'], enter[-1]['x']
        self.assertGreater(full - rest, 4)
        for name, samples in (('enter', enter), ('leave', leave)):
            measured[name] = [(sample['t'], (sample['x'] - rest) / (full - rest)) for sample in samples]
            recorded[name] = [(point['t'], point['progress']) for point in reference[name]]

        for name, curve in measured.items():
            expected = recorded[name]
            direction = math.copysign(1, expected[-1][1] - expected[0][1])
            self.assertEqual(math.copysign(1, curve[-1][1] - curve[0][1]), direction, name)
            for (_, before), (_, after) in zip(curve, curve[1:]):
                self.assertGreaterEqual((after - before) * direction, -0.005, name)
            for level in (0.1, 0.25, 0.5, 0.75, 0.9):
                with self.subTest(curve=name, level=level):
                    self.assertAlmostEqual(crossing(curve, level), crossing(expected, level), delta=TOLERANCE)

    def test_reduced_motion(self):
        page = self.open(reduced_motion='reduce')
        samples = self.record(page, '#dock [data-widget="calendar"] button', 'click',
                              PANEL_READER.replace('NAME', 'calendar'), self.button(page, 'calendar').click, 500)
        shapes = [outline(sample['clip']) for sample in samples]
        self.assertTrue(all(shape == shapes[-1] for shape in shapes), 'the panel opens at its final size')
        self.assertGreater(shapes[0]['height'], 100)
        self.assertLess(samples[0]['opacity'], 0.3)
        self.assertEqual({sample['content'] for sample in samples}, {1})
        self.assertAlmostEqual(first_time(samples, lambda s: s['opacity'] > 0.99), REDUCED_FADE, delta=TOLERANCE)
        closing = self.record(page, '#top h1', 'click', PANEL_READER.replace('NAME', 'calendar'),
                              page.locator('#top h1').click, 300)
        self.assertEqual({outline(s['clip'])['height'] for s in closing if not s['hidden'] and s['clip']},
                         {shapes[-1]['height']})
        x, y = self.rest_center(self.app(page, 'lantern'))
        page.mouse.move(x, y)
        page.wait_for_timeout(450)
        self.assertEqual(set(self.app_widths(page)), {ICON})
        self.app(page, 'lantern').click()
        page.wait_for_timeout(150)
        self.assertEqual(page.locator('[data-app="lantern"] .face').evaluate('e => getComputedStyle(e).transform'), 'none')

    def test_keyboard(self):
        page = self.open()
        focused = """() => { const e = document.activeElement; const item = e.closest('#dock .item');
          const style = getComputedStyle(e);
          return { item: item && (item.dataset.app || item.dataset.widget), visible: e.matches(':focus-visible'),
                   outline: style.outlineStyle !== 'none' && parseFloat(style.outlineWidth) >= 2 }; }"""
        items = page.eval_on_selector_all('#dock .item:not(.separator)',
                                          'e => e.filter(i => i.offsetParent).map(i => i.dataset.app || i.dataset.widget)')
        self.assertEqual(len(items), 10)
        reached = []
        for _ in range(40):
            page.keyboard.press('Tab')
            state = page.evaluate(focused)
            if state['item']:
                self.assertTrue(state['visible'] and state['outline'], state)
                reached.append(state['item'])
                if state['item'] == items[-1]:
                    break
        self.assertEqual(reached, items)
        for name in WIDGETS:
            button = self.button(page, name)
            button.focus()
            page.keyboard.press('Enter')
            page.wait_for_timeout(900)
            self.assertEqual(self.shown_panels(page), [name])
            self.assertTrue(page.evaluate('(id) => document.getElementById(id).contains(document.activeElement)',
                                          'panel-' + name), name)
            ring = page.evaluate("""() => { const e = document.activeElement;
              const shown = e.matches('.panel') ? e.querySelector('.panel-content') : e;
              return getComputedStyle(shown).outlineStyle !== 'none'; }""")
            self.assertTrue(ring, name)
            page.keyboard.press('Escape')
            page.wait_for_timeout(250)
            self.assertEqual(self.shown_panels(page), [])
            self.assertTrue(button.evaluate('e => document.activeElement === e && e.matches(":focus-visible")'), name)
        # An app answers Return too.
        self.app(page, 'kite').focus()
        page.keyboard.press('Enter')
        self.assertIn('running', page.locator('[data-app="kite"]').get_attribute('class'))

    def test_touch(self):
        for width in (1440, 375):
            page = self.open(width, has_touch=True, is_mobile=True)
            rest = self.app_widths(page)
            self.button(page, 'calendar').tap()
            page.wait_for_timeout(950)
            self.assertEqual(self.shown_panels(page), ['calendar'])
            self.assertEqual(self.app_widths(page), rest)
            self.button(page, 'weather').tap()
            page.wait_for_timeout(950)
            self.assertEqual(self.shown_panels(page), ['weather'])
            self.app(page, 'lantern').tap()
            page.wait_for_timeout(400)
            self.assertEqual(self.app_widths(page), rest)
            # A finger that rests on an icon and slides a little: no frame may show a wider icon.
            page.evaluate("""() => {
              window.widest = [];
              const look = () => {
                [...document.querySelectorAll('#dock .app')].filter(i => i.offsetParent).forEach((item, n) => {
                  window.widest[n] = Math.max(window.widest[n] || 0, item.getBoundingClientRect().width);
                });
                window.looked = (window.looked || 0) + 1;
                requestAnimationFrame(look);
              };
              look();
            }""")
            finger = page.context.new_cdp_session(page)
            x, y = self.rest_center(self.app(page, 'lantern'))
            for kind, point, wait in (('touchStart', x, 300), ('touchMove', x + 6, 300), ('touchEnd', None, 400)):
                finger.send('Input.dispatchTouchEvent', {
                    'type': kind, 'touchPoints': [] if point is None else [{'x': point, 'y': y}]})
                page.wait_for_timeout(wait)
            self.assertGreater(page.evaluate('window.looked'), 20)
            self.assertEqual(page.evaluate('window.widest'), rest)

    # MARK: Language

    def test_language_choice(self):
        def languages(tags):
            return f"Object.defineProperty(navigator, 'languages', {{ get: () => {json.dumps(tags)} }});"

        def shown(page):
            return page.evaluate('document.documentElement.lang')

        for tags, query, expected in [(['de', 'pt-PT'], '', 'pt-BR'), (['es'], '', 'en'), (['pt-BR'], '', 'pt-BR'),
                                      (['en-GB', 'pt-BR'], '', 'en'), (['es'], '?lang=pt', 'pt-BR'),
                                      (['pt-BR'], '?lang=en', 'en'), (['pt-BR'], '?lang=de', 'pt-BR')]:
            with self.subTest(tags=tags, query=query):
                self.assertEqual(shown(self.open(query=query, script=languages(tags))), expected)
        for saved, query, expected in [('pt', '', 'pt-BR'), ('pt', '?lang=de', 'pt-BR'), ('pt', '?lang=en', 'en'),
                                       ('en', '', 'en'), ('en', '?lang=pt', 'pt-BR')]:
            with self.subTest(saved=saved, query=query):
                # The choice is saved by the switcher itself; the browser prefers the other language.
                other = 'en' if saved == 'pt' else 'pt-BR'
                page = self.open(query='', script=languages([other]))
                page.locator(f'[data-lang="{saved}"]').click()
                page.goto(PAGE + query)
                self.assertEqual(shown(page), expected)
        blocked = "Object.defineProperty(window, 'localStorage', { get: () => { throw new DOMException('blocked', 'SecurityError'); } });"
        page = self.open(query='', script=languages(['pt-BR']) + blocked)
        self.assertEqual(shown(page), 'pt-BR')
        page.locator('[data-lang="en"]').click()
        self.assertEqual(shown(page), 'en')
        self.open_panel(page, 'calendar')

    def test_language_switch(self):
        page = self.open(query='')
        page.locator('[data-lang="en"]').click()
        self.open_panel(page, 'terminal')
        entry = page.locator('#panel-terminal input')
        entry.fill('help')
        entry.press('Enter')
        page.evaluate('window.scrollTo(0, 8); window.visit = "same"')
        page.locator('[data-lang="pt"]').click()
        page.wait_for_timeout(200)

        def check(language, heading, listed, theme):
            self.assertEqual(page.evaluate('document.documentElement.lang'), LANGUAGES[language])
            self.assertEqual(page.evaluate('window.visit'), 'same', 'the page did not reload')
            self.assertIn(heading, page.locator('#top h1').inner_text())
            self.assertIn(listed, page.locator('#panel-terminal .term-output').inner_text())
            self.assertIn(theme, page.locator('.theme-note').inner_text())
            sources = page.eval_on_selector_all('img', 'e => e.map(i => i.getAttribute("src"))')
            self.assertGreaterEqual(len(sources), 5)
            folder = f'images/{LANGUAGES[language]}/'
            for source in sources:
                self.assertTrue(source.startswith(folder), source)
                self.assertTrue((SITE / source).is_file(), source)
            self.assertEqual(page.locator(f'[data-lang="{language}"]').get_attribute('aria-pressed'), 'true')

        self.assertEqual(page.evaluate('window.scrollY'), 8)
        self.assertEqual(self.shown_panels(page), ['terminal'])
        check('pt', 'Um dock que faz coisas.', 'lista os comandos', 'O vidro do macOS')
        # Far down the page the reader stays in place, and the choice survives a new visit.
        for language in ('en', 'pt'):
            page.evaluate('window.scrollTo(0, 3000)')
            page.evaluate('(l) => document.querySelector(`[data-lang="${l}"]`).click()', language)
            page.wait_for_timeout(100)
            self.assertEqual(page.evaluate('window.scrollY'), 3000, language)
        page.evaluate('(l) => document.querySelector(`[data-lang="${l}"]`).click()', 'en')
        check('en', 'A dock that does things.', 'list the commands', 'The macOS glass')
        page.locator('[data-lang="pt"]').evaluate('e => e.click()')
        page.reload()
        self.assertEqual(page.evaluate('document.documentElement.lang'), 'pt-BR')
        self.assertEqual(self.shown_panels(page), [])

    def test_every_text_has_portuguese(self):
        page = self.open()
        keys = set(page.evaluate("""() => [...document.querySelectorAll('[data-i18n]')].map(e => e.dataset.i18n)
          .concat([...document.querySelectorAll('[data-i18n-attr]')]
            .flatMap(e => e.dataset.i18nAttr.split(';').map(pair => pair.split(':')[1])))"""))
        translated = set(page.evaluate('Object.keys(window.MeuDockPT)'))
        self.assertEqual(sorted(keys - translated), [], 'keys without Portuguese')
        self.assertEqual(sorted(translated - keys), [], 'Portuguese nobody uses')
        # With the texts that only scripts put on the page.
        self.open_panel(page, 'terminal')
        entry = page.locator('#panel-terminal input')
        for command in ('help', 'widgets', 'themes', 'date', 'nothing'):
            entry.fill(command)
            entry.press('Enter')
        english = page.evaluate(ALL_TEXTS)
        page.locator('[data-lang="pt"]').click()
        portuguese = page.evaluate(ALL_TEXTS)
        # Two texts are empty in one language only: the halves of a date.
        self.assertGreater(len(english), 150)
        english = [t for t in english if t != 'December']
        portuguese = [t for t in portuguese if t != 'de dezembro']
        self.assertEqual(len(english), len(portuguese))
        left = {e for e, p in zip(english, portuguese) if e == p} - SAME_IN_BOTH - {'nothing', '$ nothing'}
        left = {t for t in left if not t.startswith('$ ')}
        self.assertEqual(sorted(left), [], 'still in English')

    def test_without_javascript(self):
        page = self.open(query='?lang=pt', java_script_enabled=False)
        self.assertEqual(page.locator('html').get_attribute('lang'), 'en')
        for section in SECTIONS:
            self.assertTrue(page.locator('#' + section).is_visible(), section)
        for text in ('A dock that does things.', 'Widgets that do things', 'Change the whole look', 'AI agents',
                     'First launch', 'What it asks for', "How Apple's Dock comes back", 'What you need'):
            self.assertTrue(page.get_by_text(text).first.is_visible(), text)
        self.assertEqual(page.locator('button:visible, input:visible, select:visible').count(), 0)
        self.assertEqual(page.locator('#dock .item:visible').count(), 11)
        self.assertEqual(page.locator('.panel:visible').count(), 0)
        self.assertNotIn('Click a widget', page.locator('#top').inner_text())
        for image in page.locator('img').all():
            self.assertTrue(image.get_attribute('src').startswith('images/en/'))
        for link in page.locator('a[href^="#"]').all():
            self.assertEqual(page.locator(link.get_attribute('href')).count(), 1)
        self.assertEqual(page.get_by_role('link', name='Download the .dmg').get_attribute('href'),
                         REPOSITORY + '/releases/latest')
        command = page.locator('#install #command')
        self.assertTrue(command.is_visible())
        self.assertEqual(command.inner_text(), INSTALL_COMMAND)

    # MARK: Whole page

    def test_no_external_requests(self):
        context = self.browser.new_context(viewport={'width': 1440, 'height': 900})
        self.addCleanup(context.close)
        page = context.new_page()
        requests, failures, errors = [], [], []
        page.on('request', lambda request: requests.append(request.url))
        page.on('requestfailed', lambda request: failures.append(request.url))
        page.on('pageerror', lambda error: errors.append(str(error)))
        page.on('console', lambda message: errors.append(message.text) if message.type in ('error', 'warning') else None)
        page.goto(PAGE)
        page.evaluate('document.querySelectorAll("img").forEach(i => i.loading = "eager")')
        for name in WIDGETS:
            self.open_panel(page, name)
        for theme in page.locator('[data-theme-choice]').all():
            theme.click()
        page.locator('[data-lang="pt"]').click()
        page.locator('[data-lang="en"]').click()
        page.wait_for_timeout(500)
        self.assertEqual(page.evaluate('[...document.images].filter(i => !i.naturalWidth).length'), 0)
        self.assertEqual(page.evaluate('[...document.fonts].filter(f => f.status !== "loaded").length'), 0)
        self.assertGreater(len(requests), 10)
        self.assertEqual([url for url in requests if not url.startswith(('file:', 'data:'))], [])
        self.assertEqual(failures, [])
        self.assertEqual(errors, [])
        # A preconnect or a prefetch reaches another domain without a request of the page.
        addresses = page.evaluate("""() => [...document.querySelectorAll(
          'link, script, img, source, iframe, video, audio, object, embed')].flatMap(e =>
          ['href', 'src', 'srcset', 'data', 'poster', 'data-src-pt'].map(name => e.getAttribute(name))
            .filter(value => value !== null))""")
        for path in [*SITE.rglob('*.css'), *SITE.rglob('*.html')]:
            for match in re.finditer(r"""url\(\s*(?:"([^"]*)"|'([^']*)'|([^)"'\s]*))|@import\s+["']([^"']*)""",
                                     path.read_text(encoding='utf-8')):
                addresses.append(next(group for group in match.groups() if group is not None))
        self.assertGreater(len(addresses), 15)
        for address in addresses:
            if not address.startswith('data:'):
                self.assertNotRegex(address.strip(), r'^(?:[A-Za-z][A-Za-z0-9+.-]*:|//|\\)', address)

    def test_no_horizontal_scroll(self):
        fits = """(width) => [...document.querySelectorAll('a, button, input, h1, h2, h3, p, li, dt, dd, code, img')]
          .filter(e => e.checkVisibility() && !e.closest('svg, .sr, .term-output') && e.getClientRects().length)
          .filter(e => { const r = e.getBoundingClientRect(); return r.width > 1 && (r.left < -1 || r.right > width + 1); })
          .map(e => e.tagName + ' ' + e.textContent.trim().slice(0, 40))"""
        for width, height in VIEWPORTS.items():
            for language in LANGUAGES:
                page = self.open(width, f'?lang={language}')
                self.assertLessEqual(page.evaluate('document.documentElement.scrollWidth'), width, (width, language))
                for theme in page.locator('[data-theme-choice]').all():
                    theme.click()
                    self.assertEqual(page.evaluate(fits, width), [], (width, language))
                page.evaluate('window.scrollTo(0, 0)')
                for name in WIDGETS:
                    with self.subTest(width=width, language=language, panel=name):
                        self.open_panel(page, name)
                        box = page.locator('#panel-' + name).bounding_box()
                        self.assertGreaterEqual(box['x'], 0)
                        self.assertLessEqual(box['x'] + box['width'], width)
                        self.assertGreaterEqual(box['y'], 0)
                        self.assertLessEqual(box['y'] + box['height'], height)
                        content = page.locator(f'#panel-{name} .panel-content')
                        self.assertLessEqual(content.evaluate('e => e.scrollWidth - e.clientWidth'), 0)
                        self.assertLessEqual(content.evaluate('e => e.scrollHeight - e.clientHeight'), 0)
                        self.assertLessEqual(page.evaluate('document.documentElement.scrollWidth'), width)
                        self.assertEqual(page.evaluate(fits, width), [])
                        page.keyboard.press('Escape')
                        page.wait_for_timeout(200)
                for item in page.locator('#dock .item button:visible').all():
                    item.focus()
                    self.assertLessEqual(page.evaluate('document.documentElement.scrollWidth'), width)

    def low_contrast(self, page, scope, full_page):
        boxes = page.evaluate(TEXT_BOXES, scope)
        if not full_page:
            left, top = page.evaluate('[scrollX, scrollY]')
            boxes = [dict(box, x=box['x'] - left, y=box['y'] - top) for box in boxes]
        style = page.add_style_tag(content=HIDE_TEXT)
        picture = base64.b64encode(page.screenshot(full_page=full_page)).decode()
        style.evaluate('e => e.remove()')
        return len(boxes), page.evaluate(LOW_CONTRAST, [picture, boxes])

    def hovered_contrast(self, page, element):
        """Texts measured, and those under 4.5:1, while the pointer is over `element`."""
        element.scroll_into_view_if_needed()
        element.hover()
        page.wait_for_timeout(250)
        element.evaluate("""e => { e.setAttribute('data-hovered', '');
          const name = e.querySelector('.name'); if (name) name.classList.add('shown-name'); }""")
        found = self.low_contrast(page, '[data-hovered]', False)
        element.evaluate("""e => { e.removeAttribute('data-hovered');
          const name = e.querySelector('.name'); if (name) name.classList.remove('shown-name'); }""")
        return found

    def test_contrast(self):
        # Under the pointer: every button and link of the page, then the buttons of the panels.
        for language in LANGUAGES:
            page = self.open(1440, f'?lang={language}', reduced_motion='reduce')
            page.evaluate('document.querySelectorAll("img").forEach(i => i.loading = "eager")')
            page.wait_for_timeout(400)
            targets = page.locator('a:visible, button:visible').all()
            self.assertGreater(len(targets), 25)
            measured = 0
            for target in targets:
                with self.subTest(language=language, hover=target.evaluate('e => e.textContent.trim() || e.className')):
                    count, failures = self.hovered_contrast(page, target)
                    measured += count
                    self.assertEqual(failures, [])
            self.assertGreater(measured, 30)
            page.evaluate('window.scrollTo(0, 0)')
            for name in WIDGETS:
                self.open_panel(page, name)
                panel = page.locator('#panel-' + name)
                if name == 'calendar':
                    # A plain day, a day with events and the chosen one.
                    targets = [panel.locator('.days button', has_text=re.compile(f'^{n}$')) for n in (7, 27, 26)]
                else:
                    if name == 'clipboard':
                        panel.locator('.clips button').nth(1).click()
                    targets = panel.locator('button:visible').all()
                for target in targets:
                    with self.subTest(language=language, panel=name, hover=target.evaluate('e => e.textContent.trim()')):
                        self.assertEqual(self.hovered_contrast(page, target)[1], [])
                page.keyboard.press('Escape')
                page.wait_for_timeout(200)
        for width in (1440, 375):
            for language in LANGUAGES:
                page = self.open(width, f'?lang={language}', reduced_motion='reduce')
                page.evaluate('document.querySelectorAll("img").forEach(i => i.loading = "eager")')
                page.wait_for_timeout(400)
                with self.subTest(width=width, language=language):
                    count, failures = self.low_contrast(page, 'body', True)
                    self.assertGreater(count, 150)
                    self.assertEqual(failures, [])
                if width == 1440:
                    for theme in page.locator('[data-theme-choice]').all():
                        theme.click()
                        page.mouse.move(0, 0)
                        with self.subTest(width=width, language=language, theme=theme.inner_text()):
                            count, failures = self.low_contrast(page, '.wardrobe', True)
                            self.assertGreater(count, 8)
                            self.assertEqual(failures, [])
                    page.evaluate('window.scrollTo(0, 0)')
                for name in WIDGETS:
                    self.open_panel(page, name)
                    if name == 'terminal':
                        entry = page.locator('#panel-terminal input')
                        entry.fill('help')
                        entry.press('Enter')
                    if name == 'clipboard':
                        page.locator('#panel-clipboard .clips button').nth(1).click()
                    page.mouse.move(0, 0)
                    with self.subTest(width=width, language=language, panel=name):
                        count, failures = self.low_contrast(page, '#panel-' + name + ', #dock', False)
                        self.assertGreater(count, 5)
                        self.assertEqual(failures, [])
                    page.keyboard.press('Escape')
                    page.wait_for_timeout(200)
                # The name of an item, as keyboard focus shows it.
                self.app(page, 'kite').focus()
                page.keyboard.press('Tab')
                page.evaluate("document.activeElement.querySelector('.name').classList.add('shown-name')")
                with self.subTest(width=width, language=language, name=True):
                    count, failures = self.low_contrast(page, '#dock .shown-name', False)
                    self.assertEqual((count, failures), (1, []))

    def test_dock_uses_own_icons(self):
        page = self.open()
        self.assertEqual(page.locator('#dock img, #dock image, .panels img, .panels image').count(), 0)
        references = page.eval_on_selector_all('#dock use, .panels use', 'e => e.map(u => u.getAttribute("href"))')
        self.assertGreater(len(references), 10)
        for reference in references:
            self.assertTrue(reference.startswith('#'), reference)
            self.assertEqual(page.locator(f'symbol{reference}').count(), 1, reference)
        for item in page.locator('#dock .app').all():
            self.assertEqual(item.locator('svg use').count(), 1)
        pictures = page.evaluate("""() => [...document.querySelectorAll('#dock, #dock *, .panels, .panels *')]
          .map(e => getComputedStyle(e).backgroundImage).filter(v => v.includes('url('))""")
        self.assertEqual(pictures, [])
        # Texts, and every attribute of the dock, the panels and the icons they use: tracks live in data-*.
        data = """() => {
          const roots = [document.querySelector('#dock'), document.querySelector('.panels')];
          for (const use of document.querySelectorAll('#dock use, .panels use')) {
            roots.push(document.querySelector(use.getAttribute('href')));
          }
          return roots.flatMap(root => [root.textContent, ...[root, ...root.querySelectorAll('*')]
            .flatMap(element => [...element.attributes].map(attribute => attribute.value))]).join(' \\n ');
        }"""
        for language in LANGUAGES:
            page.locator(f'[data-lang="{language}"]').click()
            text = page.evaluate(data).lower()
            for brand in BRANDS:
                self.assertIsNone(re.search(rf'\b{brand}\b', text), brand)

    def test_download_link(self):
        # Both buttons carry the release address in the HTML itself.
        for scripts in (True, False):
            page = self.open(java_script_enabled=scripts)
            links = page.locator('[data-download], #download')
            self.assertEqual(links.count(), 2, scripts)
            for link in links.all():
                self.assertTrue(link.is_visible(), scripts)
                self.assertEqual(link.get_attribute('href'), REPOSITORY + '/releases/latest', scripts)
        # The address is written in one file only. Without JavaScript each use needs its own copy: the two
        # download buttons, the Terminal command and the repository link of the footer.
        written = {}
        for path in SITE.rglob('*'):
            if path.suffix in ('.html', '.js', '.css'):
                found = re.findall(r'https?://(?:www\.)?github\.com/[^\s"\'<|)]+', path.read_text(encoding='utf-8'))
                if found:
                    written[path.relative_to(SITE).as_posix()] = sorted(found)
        self.assertEqual(written, {'index.html': sorted([
            REPOSITORY, REPOSITORY + '/releases/latest', REPOSITORY + '/releases/latest',
            REPOSITORY + '/releases/latest/download/install.sh'])})
        for address in written['index.html']:
            self.assertTrue(address == REPOSITORY or address.startswith(REPOSITORY + '/'), address)

    def test_pages_workflow_is_manual(self):
        # Read as YAML, so that a comment cannot stand for a condition.
        result = subprocess.run(['/usr/bin/ruby', '-ryaml', '-rjson', '-e',
                                 'puts JSON.generate(YAML.load_file(ARGV[0]))', str(WORKFLOW)],
                                capture_output=True, text=True, check=True)
        workflow = json.loads(result.stdout)
        self.assertEqual(set(workflow.get('on', workflow.get('true'))), {'workflow_dispatch'})
        self.assertEqual(workflow['permissions'], {'contents': 'read'})
        self.assertNotIn('defaults', workflow)
        self.assertEqual(set(workflow['jobs']), set(PAGES_CONDITIONS))
        for name, job in workflow['jobs'].items():
            self.assertEqual(job.get('if'), PAGES_CONDITIONS[name], name)
            self.assertNotIn('continue-on-error', json.dumps(job), name)
        build, deploy = workflow['jobs']['build'], workflow['jobs']['deploy']
        self.assertNotIn('permissions', build)
        self.assertEqual(deploy['needs'], 'build')
        self.assertEqual(deploy['permissions'], {'pages': 'write', 'id-token': 'write'})
        uploads = [step for step in build['steps'] if step.get('uses', '').startswith('actions/upload-pages-artifact@')]
        self.assertEqual([step['with'] for step in uploads], [{'path': 'site'}])
        self.assertEqual([step['uses'].split('@')[0] for step in deploy['steps']], ['actions/deploy-pages'])
        for step in [*uploads, *deploy['steps']]:
            self.assertRegex(step['uses'], r'@v\d+$')
        self.assertNotIn('deploy-pages', json.dumps(build))


if __name__ == '__main__':
    unittest.main()
