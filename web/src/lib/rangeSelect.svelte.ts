// Selecting ranges of tiles with a finger or a mouse, shared by the photo grid and the
// face sheets (People & pets), so both behave the same way.
//
// Touch: hold a tile to select it. Keep holding and slide: everything from that tile to
// the one under the finger is selected, in order (sliding back shrinks it), and the view
// scrolls near the top and bottom edges. Starting on a selected tile deselects instead.
// A new hold keeps what was already selected, so separate ranges add up. When exactly
// one tile is selected, holding another and letting go without sliding also selects
// everything between the two; sliding instead starts a separate range. Taps are left to
// the view (they add or remove single tiles).
//
// A view with a menu for its tiles (`holdMenu`) works the other way round: a hold that
// is let go without sliding onto another tile opens the menu (the selection stays as it
// was), and only sliding selects, from the held tile to the one under the finger.
//
// Mouse: dragging (from a tile or the gaps between them) draws a selection rectangle.
// Plain: just the tiles it touches. Shift: added to the selection. Ctrl/Cmd: toggled.
// Near the top or bottom edge the view scrolls.
//
// The view supplies the geometry (in its own content coordinates, the space the band is
// drawn in) and the selection operations; this module owns the gestures.

export type MarqueeMode = 'replace' | 'add' | 'toggle';

export interface RangeHost<K> {
  /** The element that scrolls. */
  scroller(): HTMLElement | null | undefined;
  /** Client coordinates to content coordinates. */
  toContent(cx: number, cy: number): { x: number; y: number };
  /** Keeps the band's moving corner inside the content (content coordinates). */
  clamp?(x: number, y: number): [number, number];
  /** The tile under (or nearest to) a point in content coordinates. */
  indexAt(x: number, y: number): number | null;
  /** The tiles a rectangle in content coordinates touches, in order. */
  hitTest(x0: number, y0: number, x1: number, y1: number): number[];
  /** Called after this module scrolled the scroller. */
  scrolled?(): void;

  /** The current selection, and the key of tile `i` / the tile of a key. */
  selected(): Set<K>;
  keyAt(i: number): K | undefined;
  indexOf(key: K): number | undefined;
  /** `base` plus the tiles from `anchor` to `to` (both included), or minus them when
   * `remove`. */
  pressRange(anchor: number, to: number, base: Set<K>, remove: boolean): void;
  /** A hold has just selected tile `i`. */
  held?(i: number): void;
  /** The selection a Shift or Ctrl band starts from. */
  marqueeBase(): Set<K>;
  /** `hits` are the tiles inside the band. */
  marquee(hits: number[], mode: MarqueeMode, base: Set<K>): void;
  /** A band ended near tile `i` (null: it touched no selected tile there). */
  marqueeEnd?(i: number | null): void;
  /** Tile `i` was held and let go without sliding (at client x, y): open its menu. With
   * this, a hold selects nothing until the finger slides to another tile. */
  holdMenu?(i: number, x: number, y: number): void;
}

const HOLD_MS = 450;
const SLOP = 10; // px the finger may wander before the hold counts as a scroll
const TOUCH_EDGE = 52;
const EDGE = 48;
const DRAG_START = 5; // px the mouse moves before a press becomes a band

type Press<K> = {
  pointer: number;
  i: number;
  sx: number;
  sy: number;
  cx: number;
  cy: number;
  timer: ReturnType<typeof setTimeout>;
  held: boolean;
  anchor: number;
  to: number;
  base: Set<K>;
  remove: boolean;
  /** The one tile selected before this hold: letting go without sliding fills the gap
   * from it. Cleared as soon as the finger slides onto another tile. */
  fill: number | null;
  /** With `holdMenu`: held, but the finger hasn't left the held tile yet (nothing is
   * selected yet; letting go opens the menu). */
  still: boolean;
  raf: number;
};

type Drag<K> = {
  x0: number;
  y0: number;
  cx: number;
  cy: number;
  sx: number;
  sy: number;
  mode: MarqueeMode;
  base: Set<K>;
  active: boolean;
  raf: number;
  last: number[];
};

export class RangeSelect<K> {
  /** The selection rectangle being drawn, in content coordinates. */
  band = $state<{ x: number; y: number; w: number; h: number } | null>(null);
  /** The tile being held (to show that the hold registered), while the finger is down. */
  pressed = $state<number | null>(null);

  private press: Press<K> | null = null;
  private drag: Drag<K> | null = null;
  private longPressed = false;
  private swallow = false;
  private lastPointer = '';

  constructor(private host: RangeHost<K>) {}

  /** Is a hold-and-slide selection on (the finger selects instead of scrolling)? */
  get holding(): boolean {
    return !!this.press?.held;
  }

  /** Stops the scroller from panning during a hold. Call once the scroller exists; returns
   * the cleanup. (A touchmove listener must be non-passive and exist before the touch.) */
  attach(scroller: HTMLElement): () => void {
    const noPan = (e: TouchEvent) => {
      if (this.press?.held && e.cancelable) e.preventDefault();
    };
    scroller.addEventListener('touchmove', noPan, { passive: false });
    return () => {
      scroller.removeEventListener('touchmove', noPan);
      this.endPress();
      this.endDrag();
      this.drag = null;
    };
  }

  /** The view scrolled (a wheel, a fling): the band or the held range follows the
   * pointer to what is under it now. */
  refresh() {
    this.updateBand();
    this.updatePress();
  }

  /** True once, for the click that ends a hold: the view should ignore it. */
  consumeLongPress(): boolean {
    const was = this.longPressed;
    this.longPressed = false;
    return was;
  }

  /** The next click (after a drag of the view's own, say) is not a click. */
  swallowNextClick() {
    this.swallow = true;
  }

  /** Was the last press on the view a touch or a pen (a long press, not a right click)? */
  get lastWasTouch(): boolean {
    return this.lastPointer === 'touch' || this.lastPointer === 'pen';
  }

  // ---------------------------------------------------------------- touch

  /** pointerdown on tile `i`. Mouse presses are ignored (they go to `mouseDown`). */
  tileDown(i: number, e: PointerEvent) {
    this.lastPointer = e.pointerType;
    if (e.pointerType === 'mouse') return;
    this.longPressed = false;
    // A second finger (a pinch) ends a hold that hasn't fired yet.
    if (this.press) {
      if (!this.press.held) this.endPress();
      return;
    }
    this.press = {
      pointer: e.pointerId,
      i,
      sx: e.clientX,
      sy: e.clientY,
      cx: e.clientX,
      cy: e.clientY,
      timer: setTimeout(this.onHold, HOLD_MS),
      held: false,
      anchor: i,
      to: i,
      base: new Set(),
      remove: false,
      fill: null,
      still: false,
      raf: 0,
    };
    window.addEventListener('pointermove', this.onPressMove);
    window.addEventListener('pointerup', this.onPressUp);
    window.addEventListener('pointercancel', this.onPressUp);
    window.addEventListener('blur', this.endPress);
  }

  private onHold = () => {
    const p = this.press;
    if (!p) return;
    const h = this.host;
    const key = h.keyAt(p.i);
    if (key === undefined) return this.endPress();
    p.held = true;
    this.longPressed = true;
    this.pressed = p.i;
    const sel = h.selected();
    const only = sel.size === 1 ? [...sel][0] : undefined;
    const from = only !== undefined && only !== key ? h.indexOf(only) : undefined;
    p.fill = from ?? null;
    p.anchor = p.i;
    p.base = new Set(sel);
    p.remove = sel.has(key);
    p.to = p.i;
    navigator.vibrate?.(15);
    document.body.classList.add('no-select');
    if (h.holdMenu) {
      // Nothing changes until the finger slides on (or lets go: the menu).
      p.fill = null;
      p.still = true;
      return;
    }
    h.pressRange(p.anchor, p.to, p.base, p.remove);
    h.held?.(p.i);
  };

  private onPressMove = (e: PointerEvent) => {
    const p = this.press;
    if (!p || e.pointerId !== p.pointer) return;
    p.cx = e.clientX;
    p.cy = e.clientY;
    if (!p.held) {
      // Moved before the hold fired: it's a scroll, not a selection.
      if (Math.hypot(p.cx - p.sx, p.cy - p.sy) > SLOP) this.endPress();
      return;
    }
    this.updatePress();
    this.pressScroll();
  };

  private onPressUp = (e: PointerEvent) => {
    const p = this.press;
    if (!p || e.pointerId !== p.pointer) return;
    // Held and let go on the same tile: its menu.
    if (e.type === 'pointerup' && p.held && p.still && this.host.holdMenu) {
      const { i, cx, cy } = p;
      this.endPress();
      this.host.holdMenu(i, cx, cy);
      return;
    }
    // Held a second tile and let go without sliding: fill the gap from the first.
    if (e.type === 'pointerup' && p.held && p.fill != null && p.to === p.i) {
      this.host.pressRange(p.fill, p.i, new Set(), false);
      navigator.vibrate?.([12, 40, 12]);
    }
    this.endPress();
  };

  private endPress = () => {
    window.removeEventListener('pointermove', this.onPressMove);
    window.removeEventListener('pointerup', this.onPressUp);
    window.removeEventListener('pointercancel', this.onPressUp);
    window.removeEventListener('blur', this.endPress);
    const p = this.press;
    if (p) {
      clearTimeout(p.timer);
      if (p.raf) cancelAnimationFrame(p.raf);
      if (p.held) document.body.classList.remove('no-select');
    }
    this.press = null;
    this.pressed = null;
  };

  private updatePress() {
    const p = this.press;
    if (!p?.held || !this.host.scroller()) return;
    const at = this.host.toContent(p.cx, p.cy);
    const to = this.host.indexAt(at.x, at.y);
    if (to == null || to === p.to) return;
    p.to = to;
    p.fill = null;
    if (p.still) {
      // Slid off the held tile: a range after all, from the held tile.
      p.still = false;
      this.host.held?.(p.anchor);
    }
    this.pressed = null;
    this.host.pressRange(p.anchor, to, p.base, p.remove);
  }

  /** Scrolls while the finger is near (or past) the top or bottom edge, faster the
   * closer it gets. */
  private pressScroll() {
    const p = this.press;
    if (!p || p.raf || !this.host.scroller()) return;
    const tick = () => {
      const q = this.press;
      const s = this.host.scroller();
      if (!q || !s) return;
      q.raf = 0;
      if (this.scrollBy(s, q.cy, TOUCH_EDGE, 0.35)) {
        this.updatePress();
        q.raf = requestAnimationFrame(tick);
      }
    };
    p.raf = requestAnimationFrame(tick);
  }

  /** One step of edge scrolling; true when the scroller moved. */
  private scrollBy(s: HTMLElement, cy: number, edge: number, speed: number): boolean {
    const r = s.getBoundingClientRect();
    let v = 0;
    if (cy < r.top + edge) v = -Math.min(edge, r.top + edge - cy);
    else if (cy > r.bottom - edge) v = Math.min(edge, cy - (r.bottom - edge));
    if (!v) return false;
    const before = s.scrollTop;
    s.scrollTop += v * speed;
    if (s.scrollTop === before) return false;
    this.host.scrolled?.();
    return true;
  }

  // ---------------------------------------------------------------- mouse

  /** Every pointerdown on the view (call it first): resets the click swallowing. */
  viewDown(e: PointerEvent) {
    this.swallow = false;
    this.lastPointer = e.pointerType;
  }

  /** Prepares a left mouse press on the view: no text selection, out of any text field
   * (so the keys drive the view again). False when it isn't one (or it's on the
   * scrollbar). */
  mousePress(e: PointerEvent): boolean {
    const s = this.host.scroller();
    if (e.pointerType !== 'mouse' || e.button !== 0 || !s) return false;
    const r = s.getBoundingClientRect();
    if (e.clientX >= r.left + s.clientWidth) return false; // the scrollbar
    e.preventDefault();
    const ae = document.activeElement as HTMLElement | null;
    if (ae && (ae.tagName === 'INPUT' || ae.tagName === 'TEXTAREA' || ae.isContentEditable)) ae.blur();
    return true;
  }

  /** Starts a (possible) band from a mouse press that `mousePress` accepted. */
  startBand(e: PointerEvent) {
    const p = this.host.toContent(e.clientX, e.clientY);
    const mode: MarqueeMode = e.ctrlKey || e.metaKey ? 'toggle' : e.shiftKey ? 'add' : 'replace';
    this.drag = { x0: p.x, y0: p.y, cx: e.clientX, cy: e.clientY, sx: e.clientX, sy: e.clientY, mode, base: new Set(), active: false, raf: 0, last: [] };
    window.addEventListener('pointermove', this.onDragMove);
    window.addEventListener('pointerup', this.onDragUp);
    window.addEventListener('pointercancel', this.onDragUp);
    window.addEventListener('blur', this.cancelDrag);
  }

  private onDragMove = (e: PointerEvent) => {
    const d = this.drag;
    if (!d) return;
    d.cx = e.clientX;
    d.cy = e.clientY;
    if (!d.active) {
      if (Math.hypot(e.clientX - d.sx, e.clientY - d.sy) < DRAG_START) return;
      d.active = true;
      d.base = d.mode === 'replace' ? new Set() : this.host.marqueeBase();
      document.body.classList.add('no-select');
    }
    this.updateBand();
    this.autoScroll();
  };

  private updateBand() {
    const d = this.drag;
    if (!d?.active || !this.host.scroller()) return;
    const p = this.host.toContent(d.cx, d.cy);
    const [x1, y1] = this.host.clamp ? this.host.clamp(p.x, p.y) : [p.x, p.y];
    this.band = { x: Math.min(d.x0, x1), y: Math.min(d.y0, y1), w: Math.abs(x1 - d.x0), h: Math.abs(y1 - d.y0) };
    const hits = this.host.hitTest(d.x0, d.y0, x1, y1);
    const prev = d.last;
    const same = hits.length === prev.length && hits.every((h, j) => h === prev[j]);
    if (!same) {
      d.last = hits;
      this.host.marquee(hits, d.mode, d.base);
    }
  }

  private autoScroll() {
    const d = this.drag;
    if (!d || d.raf || !this.host.scroller()) return;
    const tick = () => {
      const q = this.drag;
      const s = this.host.scroller();
      if (!q || !s) return;
      q.raf = 0;
      if (this.scrollBy(s, q.cy, EDGE, 0.6)) {
        this.updateBand();
        q.raf = requestAnimationFrame(tick);
      }
    };
    d.raf = requestAnimationFrame(tick);
  }

  private endDrag() {
    window.removeEventListener('pointermove', this.onDragMove);
    window.removeEventListener('pointerup', this.onDragUp);
    window.removeEventListener('pointercancel', this.onDragUp);
    window.removeEventListener('blur', this.cancelDrag);
    document.body.classList.remove('no-select');
    if (this.drag?.raf) cancelAnimationFrame(this.drag.raf);
    this.band = null;
  }

  private onDragUp = () => {
    const d = this.drag;
    this.endDrag();
    this.drag = null;
    if (!d?.active) return;
    // The click that follows the drag must not reselect the tile under the pointer.
    this.swallow = true;
    const hits = d.last;
    // The end goes to the tile nearest where the band ended (it is on screen).
    const end = this.host.toContent(d.cx, d.cy);
    const at = hits.length ? (end.y >= d.y0 ? hits[hits.length - 1] : hits[0]) : null;
    const key = at != null ? this.host.keyAt(at) : undefined;
    this.host.marqueeEnd?.(key !== undefined && this.host.selected().has(key) ? at : null);
  };

  private cancelDrag = () => {
    this.endDrag();
    this.drag = null;
  };

  /** click, capture phase, on the view: swallows the click that ends a band. */
  clickCapture = (e: MouseEvent) => {
    if (this.swallow) {
      this.swallow = false;
      e.stopPropagation();
      e.preventDefault();
    }
  };
}
