// Keyboard shortcuts. The default preset mirrors FastRawViewer's default bindings;
// plain 0-5 / 6-9 work as in Lightroom and Excire. A Lightroom preset swaps in P/X/U
// for pick/reject/unflag. On top of either preset, the user's own bindings
// (settings.keyOverrides): the full key list of each action they changed. Edits keep a
// key on one action only.

export type Action =
  | 'next' | 'prev' | 'first' | 'last' | 'next2' | 'prev2' | 'next3' | 'prev3' | 'pageDown' | 'pageUp' | 'up' | 'down'
  | 'open' | 'escape' | 'toggleGrid' | 'compare' | 'zoomToggle' | 'zoomCycle' | 'fit' | 'zoomIn' | 'zoomOut' | 'fullscreen'
  | 'source' | 'peaking' | 'sharpen' | 'shadows' | 'highlights' | 'linear' | 'invert' | 'over' | 'under' | 'wb'
  | 'evToggle' | 'evUp' | 'evDown' | 'evUpBig' | 'evDownBig' | 'evReset'
  | 'rate0' | 'rate1' | 'rate2' | 'rate3' | 'rate4' | 'rate5' | 'rateReject' | 'rateUp' | 'rateDown'
  | 'rate1Next' | 'rate2Next' | 'rate3Next' | 'rate4Next' | 'rate5Next'
  | 'labelRed' | 'labelYellow' | 'labelGreen' | 'labelBlue' | 'labelPurple'
  | 'labelRedNext' | 'labelYellowNext' | 'labelGreenNext' | 'labelBlueNext'
  | 'pick' | 'unflag' | 'reject' | 'editTitle' | 'keywords' | 'location' | 'albumAdd' | 'albumPick' | 'albumRemove'
  | 'selectToggle' | 'selectNext' | 'selectPrev' | 'selectRight' | 'selectLeft' | 'selectDown' | 'selectUp'
  | 'selectFirst' | 'selectLast' | 'selectPageDown' | 'selectPageUp' | 'selectAll' | 'selectNone' | 'selectInvert'
  | 'rotateCcw' | 'rotateCw' | 'rotate180'
  | 'histogram' | 'info' | 'filmstrip' | 'folders' | 'hidePanels' | 'help' | 'search' | 'undo' | 'map' | 'faces' | 'people'
  | 'cull' | 'stack' | 'closeups' | 'keepBest' | 'review' | 'editIn' | 'revealFile';

type Bindings = Partial<Record<Action, string[]>>;
export type KeyOverrides = Partial<Record<Action, string[]>>;
export type Preset = 'frv' | 'lr';

const FRV: Bindings = {
  next: ['ArrowRight', 'Ctrl+ArrowRight'],
  prev: ['ArrowLeft', 'Backspace', 'Ctrl+ArrowLeft'],
  first: ['Home', 'Ctrl+Shift+ArrowLeft'],
  last: ['End', 'Ctrl+Shift+ArrowRight'],
  next2: ['Ctrl+Alt+ArrowRight'],
  prev2: ['Ctrl+Alt+ArrowLeft'],
  next3: ['Ctrl+Alt+Shift+ArrowRight'],
  prev3: ['Ctrl+Alt+Shift+ArrowLeft'],
  pageDown: ['PageDown'],
  pageUp: ['PageUp'],
  up: ['ArrowUp'],
  down: ['ArrowDown'],
  open: ['Enter'],
  escape: ['Escape'],
  toggleGrid: ['G'],
  compare: ['C', 'N'],
  zoomToggle: ['Z'],
  // Space steps the zoom fit → 100% → fit in the single and compare views, about the
  // mouse like Z; in the grid it opens the photo.
  zoomCycle: ['Space'],
  fit: ['Ctrl+0'],
  zoomIn: ['Ctrl+Equal', 'Ctrl+Shift+Equal', 'Ctrl+NumpadAdd'],
  zoomOut: ['Ctrl+Minus', 'Ctrl+NumpadSubtract'],
  fullscreen: ['F'],
  source: ['J'],
  peaking: ['P'],
  sharpen: ['S'],
  shadows: ['Shift+S'],
  highlights: ['Shift+H'],
  // Linear mode takes plain L (FastRawViewer has it on Shift+L); Set location moves to
  // Shift+L.
  linear: ['L'],
  // FastRawViewer has no default key for "Invert image colors".
  invert: ['Shift+I'],
  over: ['O'],
  under: ['U'],
  wb: ['W'],
  evToggle: ['A'],
  evReset: ['Shift+A'],
  evUp: ['Alt+Equal'],
  evDown: ['Alt+Minus'],
  evUpBig: ['Ctrl+Alt+Equal'],
  evDownBig: ['Ctrl+Alt+Minus'],
  rate0: ['0', 'Alt+0'],
  rate1: ['1', 'Alt+1'],
  rate2: ['2', 'Alt+2'],
  rate3: ['3', 'Alt+3'],
  rate4: ['4', 'Alt+4'],
  rate5: ['5', 'Alt+5'],
  rateReject: ['Alt+Delete'],
  rateDown: ['Alt+Comma'],
  rateUp: ['Alt+Period'],
  labelRed: ['6', 'Alt+6'],
  labelYellow: ['7', 'Alt+7'],
  labelGreen: ['8', 'Alt+8'],
  labelBlue: ['9', 'Alt+9'],
  labelPurple: ['Alt+Shift+9'],
  // Lightroom's Shift+number: rate (or label) and go on to the next photo, in one key,
  // whatever "Next photo after rating" is set to.
  rate1Next: ['Shift+1'],
  rate2Next: ['Shift+2'],
  rate3Next: ['Shift+3'],
  rate4Next: ['Shift+4'],
  rate5Next: ['Shift+5'],
  labelRedNext: ['Shift+6'],
  labelYellowNext: ['Shift+7'],
  labelGreenNext: ['Shift+8'],
  labelBlueNext: ['Shift+9'],
  pick: ['Alt+P', 'Backquote'],
  unflag: ['Alt+U'],
  reject: ['Ctrl+Shift+Delete', 'Delete'],
  editTitle: ['Alt+D'],
  keywords: ['K'],
  location: ['Shift+L'],
  // Lightroom's "add to target collection".
  albumAdd: ['B'],
  albumPick: ['Shift+B'],
  albumRemove: ['Alt+B'],
  selectToggle: ['Ctrl+Slash'],
  // FastRawViewer puts "select and next" on Shift+arrows too; here Shift extends the
  // selection as in every file manager, and select-and-next keeps its Ctrl keys.
  selectNext: ['Ctrl+Period'],
  selectPrev: ['Ctrl+Comma'],
  selectRight: ['Shift+ArrowRight'],
  selectLeft: ['Shift+ArrowLeft'],
  selectDown: ['Shift+ArrowDown'],
  selectUp: ['Shift+ArrowUp'],
  selectFirst: ['Shift+Home'],
  selectLast: ['Shift+End'],
  selectPageDown: ['Shift+PageDown'],
  selectPageUp: ['Shift+PageUp'],
  selectAll: ['Ctrl+A'],
  selectNone: ['Ctrl+D'],
  selectInvert: ['Ctrl+I'],
  rotateCcw: ['Ctrl+BracketLeft'],
  rotateCw: ['Ctrl+BracketRight'],
  rotate180: ['Ctrl+Shift+BracketRight'],
  histogram: ['F2', 'H'],
  info: ['F3', 'F5', 'I'],
  filmstrip: ['F6'],
  folders: ['F7'],
  hidePanels: ['Tab'],
  help: ['F1', 'Shift+Slash'],
  search: ['Ctrl+F', 'Slash'],
  undo: ['Ctrl+Z'],
  map: ['M'],
  faces: ['Shift+F'],
  people: ['Shift+P'],
  cull: ['Shift+C'],
  stack: ['Shift+G'],
  closeups: ['V'],
  keepBest: ['Shift+K', 'Ctrl+Shift+K'],
  review: ['R'],
  // Lightroom's "Edit in Photoshop"; Show in Finder has no default key (Lightroom's ⌘R
  // reloads the page in a browser).
  editIn: ['Ctrl+E'],
};

const LR: Bindings = {
  ...FRV,
  pick: ['P'],
  unflag: ['U'],
  reject: ['X', 'Delete', 'Ctrl+Shift+Delete'],
  peaking: ['Shift+P'],
  under: ['Shift+U'],
  people: ['Shift+Y'],
};

export const PRESETS = { frv: FRV, lr: LR };

export const ACTION_LABELS: [string, [Action, string][]][] = [
  ['Navigation', [
    ['next', 'Next photo'], ['prev', 'Previous photo'], ['first', 'First photo'], ['last', 'Last photo'],
    ['next2', 'Jump +2'], ['prev2', 'Jump −2'], ['next3', 'Jump +3'], ['prev3', 'Jump −3'],
    ['pageDown', 'Page down (single view: +10)'], ['pageUp', 'Page up (single view: −10)'], ['up', 'Row up (single view: exposure +⅓ EV; compare: previous photo in the pane; series review: previous series)'], ['down', 'Row down (single view: exposure −⅓ EV; compare: next photo in the pane; series review: next series)'],
    ['toggleGrid', 'Grid / single view'], ['compare', 'Compare the selected photos (2–4)'], ['open', 'Open photo'],
    ['escape', 'Back · twice quickly in the library: leave full screen'], ['fullscreen', 'Full screen'],
  ]],
  ['View', [
    ['source', 'Switch RAW / embedded JPEG'], ['zoomToggle', 'Fit / 100% at the mouse'], ['zoomCycle', 'Fit / 100% at the mouse (grid: open photo)'], ['fit', 'Fit to window'], ['zoomIn', 'Zoom in'], ['zoomOut', 'Zoom out'],
    ['sharpen', 'Screen sharpening (off / 1 / 2)'], ['peaking', 'Focus peaking (edges / details / both)'],
    ['over', 'Show overexposed areas'], ['under', 'Show underexposed areas'],
    ['shadows', 'Shadow boost'], ['highlights', 'Highlight inspection'], ['linear', 'Linear mode'], ['invert', 'Invert colours'],
    ['wb', 'White balance (as shot / daylight / auto)'], ['evToggle', 'Exposure correction on/off'],
    ['evUp', 'Exposure +⅓ EV'], ['evDown', 'Exposure −⅓ EV'], ['evUpBig', 'Exposure +1 EV'], ['evDownBig', 'Exposure −1 EV'], ['evReset', 'Reset exposure'],
    ['histogram', 'Histogram'], ['info', 'Info & metadata panel'], ['filmstrip', 'Filmstrip'], ['folders', 'Sidebar (library, albums, folders)'], ['hidePanels', 'Hide all panels'],
    ['faces', 'Show faces and pets on the photo'], ['closeups', 'Faces side by side (across the series)'],
  ]],
  ['Culling & metadata', [
    ['rate1', 'Rating 1'], ['rate2', 'Rating 2'], ['rate3', 'Rating 3'], ['rate4', 'Rating 4'], ['rate5', 'Rating 5'], ['rate0', 'Clear rating'], ['rateUp', 'Rating +1'], ['rateDown', 'Rating −1'],
    ['labelRed', 'Red label'], ['labelYellow', 'Yellow label'], ['labelGreen', 'Green label'], ['labelBlue', 'Blue label'], ['labelPurple', 'Purple label'],
    ['rate1Next', 'Rating 1 and next photo'], ['rate2Next', 'Rating 2 and next photo'], ['rate3Next', 'Rating 3 and next photo'], ['rate4Next', 'Rating 4 and next photo'], ['rate5Next', 'Rating 5 and next photo'],
    ['labelRedNext', 'Red label and next photo'], ['labelYellowNext', 'Yellow label and next photo'], ['labelGreenNext', 'Green label and next photo'], ['labelBlueNext', 'Blue label and next photo'],
    ['pick', 'Pick flag'], ['unflag', 'Clear flag'], ['reject', 'Move to reject folder (restore when rejected)'], ['rateReject', 'Reject rating (−1)'],
    ['editTitle', 'Edit title & caption'], ['keywords', 'Add keywords'], ['location', 'Set location on map'],
    ['albumAdd', 'Add to the target album (the last one used)'], ['albumPick', 'Add to an album…'], ['albumRemove', 'Take out of the album shown'],
    ['rotateCcw', 'Rotate left'], ['rotateCw', 'Rotate right'], ['rotate180', 'Rotate 180°'], ['undo', 'Undo last change'],
    ['editIn', 'Open in your editor (Mac, Settings → Open in)'], ['revealFile', 'Show in Finder (Mac)'],
    ['cull', 'Culling on / off (stacks, possible rejects)'], ['stack', 'Unfold / fold the series'], ['keepBest', 'Keep the best of the series, reject the others'], ['review', 'Review the series frame by frame (←/→ frames, ↑/↓ series, Esc back)'],
  ]],
  ['Selection & search', [
    ['selectToggle', 'Select / deselect'], ['selectNext', 'Select / deselect and next'], ['selectPrev', 'Previous and select / deselect'],
    ['selectRight', 'Extend selection right'], ['selectLeft', 'Extend selection left'], ['selectDown', 'Extend selection a row down'], ['selectUp', 'Extend selection a row up'],
    ['selectFirst', 'Extend selection to the first photo'], ['selectLast', 'Extend selection to the last photo'], ['selectPageDown', 'Extend selection a page down'], ['selectPageUp', 'Extend selection a page up'], ['selectAll', 'Select all'], ['selectNone', 'Select none'], ['selectInvert', 'Invert selection'],
    ['search', 'Search'], ['map', 'Locations (map) / back to the photos'], ['people', 'People & pets'], ['help', 'Keyboard shortcuts'],
  ]],
];

const CODE_NAMES: Record<string, string> = {
  Space: 'Space', Backspace: 'Backspace', Delete: 'Delete', Enter: 'Enter', NumpadEnter: 'Enter', Escape: 'Escape', Tab: 'Tab',
  ArrowLeft: 'ArrowLeft', ArrowRight: 'ArrowRight', ArrowUp: 'ArrowUp', ArrowDown: 'ArrowDown', Home: 'Home', End: 'End',
  PageUp: 'PageUp', PageDown: 'PageDown', Equal: 'Equal', Minus: 'Minus', Comma: 'Comma', Period: 'Period', Slash: 'Slash',
  BracketLeft: 'BracketLeft', BracketRight: 'BracketRight', Backquote: 'Backquote', NumpadAdd: 'NumpadAdd', NumpadSubtract: 'NumpadSubtract',
  Semicolon: 'Semicolon', Quote: 'Quote', Backslash: 'Backslash', IntlBackslash: 'Backslash', NumpadMultiply: 'NumpadMultiply',
  NumpadDivide: 'NumpadDivide', NumpadDecimal: 'NumpadDecimal', Insert: 'Insert',
};

/** Normalised key string for an event, e.g. "Ctrl+Shift+Delete", "Alt+5", "J". */
export function keyOf(e: KeyboardEvent): string {
  let k: string | undefined;
  const c = e.code;
  if (c.startsWith('Key')) k = c.slice(3);
  else if (c.startsWith('Digit')) k = c.slice(5);
  else if (c.startsWith('Numpad') && /\d$/.test(c)) k = c.slice(6);
  else if (/^F\d{1,2}$/.test(c)) k = c;
  else k = CODE_NAMES[c];
  if (!k) return '';
  const mods = [];
  if (e.ctrlKey || e.metaKey) mods.push('Ctrl');
  if (e.altKey) mods.push('Alt');
  if (e.shiftKey) mods.push('Shift');
  return [...mods, k].join('+');
}

/** The bindings in effect: the preset with the user's changes. A key an override takes
 * is dropped from the actions the user did not change (edits already keep keys unique;
 * this guards against hand-edited settings). */
export function bindings(preset: Preset, ov?: KeyOverrides): Bindings {
  const base = PRESETS[preset];
  if (!ov || !Object.keys(ov).length) return base;
  const taken = new Set<string>();
  for (const keys of Object.values(ov)) for (const k of keys ?? []) taken.add(k);
  const out: Bindings = {};
  for (const [a, keys] of Object.entries(base) as [Action, string[]][]) out[a] = ov[a] ?? keys.filter((k) => !taken.has(k));
  for (const [a, keys] of Object.entries(ov) as [Action, string[]][]) if (!(a in out)) out[a] = keys;
  return out;
}

let cached: { sig: string; map: Map<string, Action> } | null = null;

function keyMap(preset: Preset, ov?: KeyOverrides): Map<string, Action> {
  const sig = preset + JSON.stringify(ov ?? {});
  if (cached?.sig === sig) return cached.map;
  const map = new Map<string, Action>();
  for (const [a, keys] of Object.entries(bindings(preset, ov)) as [Action, string[]][]) {
    for (const k of keys) if (!map.has(k)) map.set(k, a);
  }
  cached = { sig, map };
  return map;
}

export function actionFor(e: KeyboardEvent, preset: Preset, ov?: KeyOverrides): Action | null {
  const key = keyOf(e);
  return key ? (keyMap(preset, ov).get(key) ?? null) : null;
}

export function keysFor(a: Action, preset: Preset, ov?: KeyOverrides): string[] {
  return bindings(preset, ov)[a] ?? [];
}

/** The action a key is bound to. */
export function ownerOf(key: string, preset: Preset, ov?: KeyOverrides): Action | null {
  return keyMap(preset, ov).get(key) ?? null;
}

const same = (a: string[], b: string[]) => a.length === b.length && a.every((k) => b.includes(k));

/** Overrides with `keys` as the keys of `a` (dropped when they equal the preset's). */
function put(preset: Preset, ov: KeyOverrides, a: Action, keys: string[]): KeyOverrides {
  const out = { ...ov };
  if (same(keys, PRESETS[preset][a] ?? [])) delete out[a];
  else out[a] = keys;
  return out;
}

/** Binds `key` to `a` (in addition to its other keys), taking it from any other action. */
export function assignKey(preset: Preset, ov: KeyOverrides, a: Action, key: string): KeyOverrides {
  let out = { ...ov };
  const owner = ownerOf(key, preset, ov);
  if (owner === a) return out;
  if (owner) out = put(preset, out, owner, keysFor(owner, preset, ov).filter((k) => k !== key));
  return put(preset, out, a, [...keysFor(a, preset, out), key]);
}

export function removeKey(preset: Preset, ov: KeyOverrides, a: Action, key: string): KeyOverrides {
  return put(preset, ov, a, keysFor(a, preset, ov).filter((k) => k !== key));
}

/** Gives `a` its preset keys again, taking them from actions the user gave them to. */
export function resetAction(preset: Preset, ov: KeyOverrides, a: Action): KeyOverrides {
  let out: KeyOverrides = { ...ov };
  delete out[a];
  const mine = new Set(PRESETS[preset][a] ?? []);
  for (const [b, keys] of Object.entries(out) as [Action, string[]][]) {
    if (keys.some((k) => mine.has(k))) out = put(preset, out, b, keys.filter((k) => !mine.has(k)));
  }
  return out;
}

/** Keys that cannot be bound: they belong to the browser or close the key editor. */
export const RESERVED = new Set(['Escape']);

export function prettyKey(k: string): string {
  const mac = navigator.platform.toLowerCase().includes('mac');
  return k
    .replace('Ctrl', mac ? '⌘' : 'Ctrl')
    .replace('Alt', mac ? '⌥' : 'Alt')
    .replace('Shift', '⇧')
    .replace('ArrowLeft', '←').replace('ArrowRight', '→').replace('ArrowUp', '↑').replace('ArrowDown', '↓')
    .replace('Equal', '=').replace('Minus', '−').replace('Comma', ',').replace('Period', '.').replace('Slash', '/')
    .replace('BracketLeft', '[').replace('BracketRight', ']').replace('Backquote', '`').replace('Delete', 'Del')
    .replace('NumpadAdd', 'Num+').replace('NumpadSubtract', 'Num−').replace('NumpadMultiply', 'Num*').replace('NumpadDivide', 'Num/')
    .replace('NumpadDecimal', 'Num.').replace('Semicolon', ';').replace('Quote', "'").replace('Backslash', '\\').replace('Insert', 'Ins');
}
