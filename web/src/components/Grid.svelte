<script lang="ts">
  import { onMount, untrack } from 'svelte';
  import { store, activeFilterCount } from '../lib/store.svelte';
  import { api, urls, type Folder } from '../lib/api';
  import { aspectOf, hitTest, indexAt, justify, rowAt } from '../lib/layout';
  import { RangeSelect } from '../lib/rangeSelect.svelte';
  import { gridCtl } from '../lib/ctl';
  import { thumb, thumbs } from '../lib/thumbs';
  import { bump, reduced } from '../lib/motion';
  import { albums } from '../lib/albums.svelte';
  import { cull, ISSUES } from '../lib/cull.svelte';
  import { SvelteSet } from 'svelte/reactivity';
  import Icon from './Icon.svelte';
  import { contextMenu, type MenuBuilder } from '../lib/menu.svelte';
  import { photoMenu } from '../lib/photoMenu';

  let scroller: HTMLDivElement | undefined = $state();
  let width = $state(0);
  let viewH = $state(0);
  let scrollTop = $state(0);
  const PAD = 12;
  /** A list this long is laid out again only now and then while a side panel is resized. */
  const BIG_LIST = 20_000;
  const RELAYOUT_MS = 200;

  const gap = $derived(store.mobile ? 3 : 6);
  const target = $derived(store.mobile ? Math.round(store.settings.rowHeight * 0.62) : store.settings.rowHeight);

  const aspects = $derived.by(() => {
    void store.rev;
    const L = store.list;
    const a = new Float32Array(L.id.length);
    for (let i = 0; i < a.length; i++) a[i] = aspectOf(L.w[i], L.h[i], L.o[i]);
    return a;
  });

  const pad = $derived(store.mobile ? 4 : PAD);
  const layout = $derived(justify(aspects, Math.max(0, width - pad * 2), target, gap));

  // Tiles glide to their new places after a change that reflows the grid (a reject, a
  // restore): `store.reflow` is bumped, and for a moment positions are transitioned.
  let gliding = $state(false);
  let glideTimer: ReturnType<typeof setTimeout> | undefined;
  $effect(() => {
    if (!store.reflow) return;
    gliding = true;
    clearTimeout(glideTimer);
    glideTimer = setTimeout(() => (gliding = false), 520);
  });

  const OVER = 1.2;
  const visible = $derived.by(() => {
    const rows = layout.rows;
    if (!rows.length) return [];
    const over = viewH * OVER;
    const a = rowAt(rows, Math.max(0, scrollTop - pad - over));
    const out = [];
    for (let r = a; r < rows.length; r++) {
      if (rows[r].top > scrollTop - pad + viewH + over) break;
      out.push(rows[r]);
    }
    return out;
  });

  /** The tiles to render (the visible rows, flattened), keyed by photo: a tile keeps its
   * element when the grid reflows, so it can glide to its new place. */
  const tiles = $derived.by(() => {
    const out: { i: number; x: number; y: number; w: number; h: number }[] = [];
    for (const row of visible) {
      for (let k = 0; k < row.end - row.start; k++) out.push({ i: row.start + k, x: pad + row.x[k], y: pad + row.top, w: row.w[k], h: row.height });
    }
    return out;
  });

  // ------------------------------------------------------------ thumbnail order
  // Thumbnails load nearest the viewport first: the rows on screen (from the middle
  // out), then the ones scrolling into view, then the ones behind. While scrolling
  // very fast nothing new starts; once it settles, the next screens ahead are fetched.

  let dir = 1;
  let lastTop = 0;
  let lastT = 0;

  function rank(i: number): number {
    const r = layout.rows[layout.rowOf[i]];
    if (!r || !viewH) return Infinity;
    const top = r.top + pad;
    const bot = top + r.height;
    const vt = scrollTop;
    const vb = scrollTop + viewH;
    if (bot > vt && top < vb) return Math.abs((top + bot) / 2 - (vt + vb) / 2) / viewH / 2;
    const below = top >= vb;
    const gap = below ? top - vb : vt - bot;
    return 1 + (gap / viewH) * (below === dir > 0 ? 1 : 2.5);
  }

  function onScrollSpeed(top: number) {
    const now = performance.now();
    const dt = now - lastT;
    if (top !== lastTop) dir = top > lastTop ? 1 : -1;
    // Faster than about three screens a second (a fling, the scroll bar dragged).
    if (dt > 0 && dt < 200 && viewH && Math.abs(top - lastTop) / dt > (3 * viewH) / 1000) thumbs.hold(60);
    lastTop = top;
    lastT = now;
  }

  // The next two screens ahead of the rendered rows, once scrolling settles.
  $effect(() => {
    const rows = layout.rows;
    const st = scrollTop;
    const h = viewH;
    const d = dir;
    const L = store.list;
    void store.rev;
    if (!rows.length || !h) return;
    const t = setTimeout(() => {
      const out: { url: string; i: number }[] = [];
      const from = d > 0 ? st - pad + h * (1 + OVER) : st - pad - h * (OVER + 2);
      const to = from + h * 2;
      for (let r = rowAt(rows, Math.max(0, from)); r < rows.length && rows[r].top <= to; r++) {
        for (let i = rows[r].start; i < rows[r].end; i++) out.push({ url: urls.thumb(L.id[i], L.v[i], store.thumbRev[L.id[i]]), i });
      }
      thumbs.ahead(out);
    }, 150);
    return () => clearTimeout(t);
  });

  onMount(() => {
    thumbs.rank = rank;
    // While a side panel's edge is dragged, a big list is laid out again at most every
    // RELAYOUT_MS (a layout of 300,000 photos takes ~50 ms), and once more at the end.
    let relayout: ReturnType<typeof setTimeout> | undefined;
    let laidAt = 0;
    const measure = () => {
      if (!scroller) return;
      clearTimeout(relayout);
      laidAt = performance.now();
      width = scroller.clientWidth;
      viewH = scroller.clientHeight;
    };
    const ro = new ResizeObserver(() => {
      if (!scroller) return;
      const dragging = document.documentElement.classList.contains('col-resizing');
      if (!dragging || store.list.id.length < BIG_LIST) return measure();
      clearTimeout(relayout);
      const wait = Math.max(0, RELAYOUT_MS - (performance.now() - laidAt));
      relayout = setTimeout(measure, Math.max(wait, 60));
    });
    if (scroller) ro.observe(scroller);
    // While a hold-and-slide selection is on, the finger selects instead of scrolling.
    const detachRanges = scroller ? ranges.attach(scroller) : () => {};
    gridCtl.rowNeighbor = (i: number, d: number) => {
      const r = layout.rowOf[i] ?? 0;
      const row = layout.rows[r];
      const next = layout.rows[r + d];
      if (!row || !next) return null;
      const cx = row.x[i - row.start] + row.w[i - row.start] / 2;
      let best = next.start;
      let bd = Infinity;
      for (let k = next.start; k < next.end; k++) {
        const c = next.x[k - next.start] + next.w[k - next.start] / 2;
        if (Math.abs(c - cx) < bd) {
          bd = Math.abs(c - cx);
          best = k;
        }
      }
      return best;
    };
    gridCtl.vertical = (d: number) => {
      const to = gridCtl.rowNeighbor(store.cursor, d);
      if (to != null) store.moveCursor(to);
    };
    gridCtl.pageTarget = (d: number) => {
      if (!scroller) return null;
      const rows = layout.rows;
      const from = rows[layout.rowOf[store.cursor] ?? 0];
      if (!from) return null;
      // The photo a screenful above/below the cursor, in the same column (nearest centre).
      const step = d * Math.max(target, viewH - target);
      const r = Math.max(0, Math.min(rows.length - 1, rowAt(rows, Math.max(0, from.top + from.height / 2 + step))));
      scroller.scrollBy({ top: step });
      if (r === layout.rowOf[store.cursor]) return d > 0 ? store.list.id.length - 1 : 0;
      const k = store.cursor - from.start;
      const cx = from.x[k] + from.w[k] / 2;
      const row = rows[r];
      let best = row.start;
      let bd = Infinity;
      for (let j = row.start; j < row.end; j++) {
        const dist = Math.abs(row.x[j - row.start] + row.w[j - row.start] / 2 - cx);
        if (dist < bd) {
          bd = dist;
          best = j;
        }
      }
      return best;
    };
    gridCtl.page = (d: number) => {
      const to = gridCtl.pageTarget(d);
      if (to != null) store.moveCursor(to);
    };
    gridCtl.reveal = reveal;
    return () => {
      ro.disconnect();
      clearTimeout(relayout);
      detachRanges();
      thumbs.ahead([]);
      if (thumbs.rank === rank) thumbs.rank = (i) => i;
    };
  });

  function reveal(i: number) {
    if (!scroller) return;
    const r = layout.rows[layout.rowOf[i]];
    if (!r) return;
    const top = r.top + pad;
    if (top < scroller.scrollTop) scroller.scrollTop = top - 8;
    else if (top + r.height > scroller.scrollTop + viewH) scroller.scrollTop = top + r.height - viewH + 8;
  }

  // Keep the keyboard cursor in view when it moves to another photo, and land on the photo
  // the single view was showing. Not when the grid is only laid out again (a list
  // reloaded because the scan changed a folder, a resize): that pulled you back to the
  // cursor whenever you had scrolled away from it.
  let shownId: number | undefined;
  let wasLoupe = false;
  $effect(() => {
    const c = store.cursor;
    const loupe = store.loupe;
    const rows = layout.rows;
    const id = store.list.id[c];
    untrack(() => {
      const back = wasLoupe && !loupe;
      wasLoupe = loupe;
      // Not laid out yet (no width): once it is.
      if (loupe || !rows.length) return;
      if (id !== shownId || back) {
        shownId = id;
        queueMicrotask(() => reveal(c));
      }
    });
  });

  // What is on screen stays on screen when the grid is laid out again: the first photo
  // at the top and how far it is from the top, kept as you scroll, and put back after a
  // resize or a reload that keeps the position (photos added or gone above it).
  let anchor: { id: number; off: number } | null = null;
  function noteAnchor() {
    const rows = layout.rows;
    if (!rows.length) return;
    const row = rows[rowAt(rows, Math.max(0, scrollTop - pad))];
    if (!row) return;
    anchor = { id: store.list.id[row.start], off: row.top + pad - scrollTop };
  }
  let laid: typeof layout | null = null;
  let laidList: typeof store.list | null = null;
  $effect(() => {
    const L = layout;
    const list = store.list;
    untrack(() => {
      const prev = laid;
      const sameList = list === laidList;
      laid = L;
      laidList = list;
      if (!prev || !prev.rows.length || !L.rows.length || !scroller || store.loupe) return;
      if (!sameList && !store.listKept) {
        anchor = null;
        return;
      }
      const a = anchor;
      const i = a ? store.index.get(a.id) : undefined;
      if (!a || i == null) return;
      const row = L.rows[L.rowOf[i]];
      if (!row) return;
      const top = Math.max(0, row.top + pad - a.off);
      if (Math.abs(top - scroller.scrollTop) > 1) {
        scroller.scrollTop = top;
        scrollTop = scroller.scrollTop;
      }
    });
  });

  // Scroll to top on folder change.
  let lastFolder: number | null = null;
  $effect(() => {
    const f = store.folderId;
    void store.query;
    if (f !== lastFolder && scroller) {
      scroller.scrollTop = 0;
      scrollTop = 0;
      anchor = null;
    }
    lastFolder = f;
  });

  // ------------------------------------------------------------ selecting ranges
  // Hold and slide with a finger, a rubber band with the mouse: see rangeSelect.svelte.ts
  // (the face sheets share it).
  const ranges = new RangeSelect<number>({
    scroller: () => scroller,
    toContent: (cx, cy) => toLayout(cx, cy),
    clamp: (x, y) => [Math.max(-pad, Math.min(Math.max(0, width - pad * 2) + pad, x)), Math.max(-pad, Math.min(layout.height + pad, y))],
    indexAt: (x, y) => indexAt(layout.rows, x, y),
    hitTest: (x0, y0, x1, y1) => hitTest(layout.rows, x0, y0, x1, y1),
    scrolled: () => {
      if (scroller) scrollTop = scroller.scrollTop;
    },
    selected: () => store.selected,
    keyAt: (i) => store.list.id[i],
    indexOf: (id) => store.index.get(id),
    pressRange: (a, to, base, remove) => store.pressRange(a, to, base, remove),
    held: (i) => (store.cursor = i),
    marqueeBase: () => store.marqueeBase(),
    marquee: (hits, mode, base) => store.marquee(hits, mode, base),
    marqueeEnd: (i) => store.marqueeEnd(i),
  });

  function onClick(i: number, e: MouseEvent) {
    if (ranges.consumeLongPress()) return;
    if (store.mobile) {
      if (store.tapSelects()) store.select(i, 'toggle');
      else store.openLoupe(i);
      return;
    }
    // As in Finder / Explorer: Shift selects a range from the last clicked photo,
    // Ctrl/Cmd adds or removes one, a plain click selects just that one.
    if (e.shiftKey) store.extendTo(i);
    else if (e.ctrlKey || e.metaKey) store.select(i, 'toggle', true);
    else store.clickSelect(i);
  }

  /** A right-click on a photo: its menu. On a photo outside the selection, that photo
   * alone is selected first (as in Finder); on a selected one, the menu is for all of
   * them. Anywhere else, nothing (not the browser's menu either). */
  function tileMenu(el: HTMLElement): MenuBuilder | null {
    const id = Number(el.dataset.id);
    const i = store.index.get(id);
    if (!el.classList.contains('tile') || i == null || albums.arranging) return null;
    if (!store.selected.has(id)) store.clickSelect(i);
    return () => photoMenu('grid');
  }

  const EDGE = 48;

  /** Client coordinates to layout coordinates (row.x / row.top space). */
  function toLayout(cx: number, cy: number) {
    const r = scroller!.getBoundingClientRect();
    return { x: cx - r.left - pad + scroller!.scrollLeft, y: cy - r.top - pad + scroller!.scrollTop };
  }

  // ------------------------------------------------------------ arranging an album
  // In an album shown in its own order, a photo dragged by the mouse (with the rest of
  // the selection, when it is selected) lifts out as a small stack; a marker shows where
  // it will land, and the grid glides into the new order on release.
  interface Arrange {
    sx: number;
    sy: number;
    cx: number;
    cy: number;
    id: number;
    ids: number[];
    active: boolean;
    raf: number;
    ghost: HTMLElement | null;
    before: number | null | undefined;
  }
  let arrange: Arrange | null = null;
  const lifted = new SvelteSet<number>();
  let marker = $state<{ x: number; y: number; h: number } | null>(null);

  function startArrange(e: PointerEvent, id: number) {
    arrange = { sx: e.clientX, sy: e.clientY, cx: e.clientX, cy: e.clientY, id, ids: [], active: false, raf: 0, ghost: null, before: undefined };
    window.addEventListener('pointermove', onArrangeMove);
    window.addEventListener('pointerup', onArrangeUp);
    window.addEventListener('pointercancel', cancelArrange);
    window.addEventListener('blur', cancelArrange);
  }

  function makeGhost(ids: number[]): HTMLElement {
    const g = document.createElement('div');
    g.className = 'arrange-ghost';
    ids.slice(0, 3).forEach((id, k) => {
      const i = store.index.get(id);
      if (i == null) return;
      const img = document.createElement('img');
      img.src = urls.thumb(id, store.list.v[i], store.thumbRev[id]);
      img.alt = '';
      img.style.setProperty('--k', String(k));
      img.style.zIndex = String(3 - k);
      g.appendChild(img);
    });
    if (ids.length > 1) {
      const n = document.createElement('span');
      n.className = 'n';
      n.textContent = ids.length.toLocaleString();
      g.appendChild(n);
    }
    document.body.appendChild(g);
    return g;
  }

  /** Where a photo dropped at a point would land: before which photo (null: at the
   * end), and the marker between the tiles. */
  function slotAt(cx: number, cy: number): { before: number | null; x: number; y: number; h: number } | null {
    const rows = layout.rows;
    if (!rows.length || !scroller) return null;
    const p = toLayout(cx, cy);
    const row = rows[Math.max(0, Math.min(rows.length - 1, rowAt(rows, p.y)))];
    const n = row.end - row.start;
    let k = n;
    for (let j = 0; j < n; j++) {
      if (p.x < row.x[j] + row.w[j] / 2) {
        k = j;
        break;
      }
    }
    const idx = row.start + k;
    const before = idx < store.list.id.length ? store.list.id[idx] : null;
    const x = k < n ? row.x[k] - gap / 2 : row.x[n - 1] + row.w[n - 1] + gap / 2;
    return { before, x, y: row.top, h: row.height };
  }

  function onArrangeMove(e: PointerEvent) {
    const a = arrange;
    if (!a) return;
    a.cx = e.clientX;
    a.cy = e.clientY;
    if (!a.active) {
      if (Math.hypot(e.clientX - a.sx, e.clientY - a.sy) < 6) return;
      a.active = true;
      // The selection moves together when the photo is part of it.
      a.ids = store.selected.has(a.id) ? store.list.id.filter((id) => store.selected.has(id)) : [a.id];
      for (const id of a.ids) lifted.add(id);
      a.ghost = makeGhost(a.ids);
      document.body.classList.add('arranging');
    }
    if (a.ghost) a.ghost.style.transform = `translate(${e.clientX + 14}px, ${e.clientY + 10}px)`;
    updateSlot();
    arrangeScroll();
  }

  function updateSlot() {
    const a = arrange;
    if (!a?.active) return;
    const s = slotAt(a.cx, a.cy);
    a.before = s?.before;
    marker = s ? { x: s.x, y: s.y, h: s.h } : null;
  }

  function arrangeScroll() {
    const a = arrange;
    if (!a || !scroller || a.raf) return;
    const tick = () => {
      if (!arrange || !scroller) return;
      arrange.raf = 0;
      const r = scroller.getBoundingClientRect();
      let v = 0;
      if (arrange.cy < r.top + EDGE) v = -Math.min(EDGE, r.top + EDGE - arrange.cy);
      else if (arrange.cy > r.bottom - EDGE) v = Math.min(EDGE, arrange.cy - (r.bottom - EDGE));
      if (!v) return;
      const before = scroller.scrollTop;
      scroller.scrollTop += v * 0.6;
      if (scroller.scrollTop !== before) {
        scrollTop = scroller.scrollTop;
        updateSlot();
        arrange.raf = requestAnimationFrame(tick);
      }
    };
    a.raf = requestAnimationFrame(tick);
  }

  function endArrange(): Arrange | null {
    const a = arrange;
    arrange = null;
    window.removeEventListener('pointermove', onArrangeMove);
    window.removeEventListener('pointerup', onArrangeUp);
    window.removeEventListener('pointercancel', cancelArrange);
    window.removeEventListener('blur', cancelArrange);
    document.body.classList.remove('arranging');
    if (a?.raf) cancelAnimationFrame(a.raf);
    marker = null;
    lifted.clear();
    return a;
  }

  function onArrangeUp() {
    const a = endArrange();
    if (!a?.active) return;
    ranges.swallowNextClick();
    const g = a.ghost;
    if (a.before !== undefined) {
      // A drop just before one of the photos moved means "before the next one that stays".
      let before = a.before;
      const moving = new Set(a.ids);
      if (before != null && moving.has(before)) {
        let i = store.index.get(before) ?? 0;
        while (i < store.list.id.length && moving.has(store.list.id[i])) i++;
        before = i < store.list.id.length ? store.list.id[i] : null;
      }
      albums.move(a.ids, before);
    }
    if (g) {
      // The stack shrinks into place as the tiles glide.
      const anim = reduced() ? null : g.animate([{ opacity: 1 }, { opacity: 0, scale: '0.6' }], { duration: 180, easing: 'ease-in', fill: 'forwards' });
      if (anim) anim.finished.then(() => g.remove(), () => g.remove());
      else g.remove();
    }
  }

  function cancelArrange() {
    endArrange()?.ghost?.remove();
  }

  function onGridDown(e: PointerEvent) {
    ranges.viewDown(e);
    if (store.mobile || !ranges.mousePress(e)) return;
    // An album in its own order: a photo pressed (without Shift or Ctrl) can be dragged
    // into place; the gaps still start a selection band.
    const tileEl = (e.target as HTMLElement).closest<HTMLElement>('.tile');
    if (albums.arranging && tileEl && !e.shiftKey && !e.ctrlKey && !e.metaKey && !e.altKey) {
      startArrange(e, Number(tileEl.dataset.id));
      return;
    }
    ranges.startBand(e);
  }

  /** A click on the gaps between photos clears the selection. */
  function onGridClick(e: MouseEvent) {
    if (store.mobile || (e.target as HTMLElement).closest('.tile')) return;
    if (e.shiftKey || e.ctrlKey || e.metaKey) return;
    if (store.selected.size) store.clearSelection();
  }

  function stars(n: number) {
    return n > 0 ? '★'.repeat(n) : '';
  }

  /** What an empty grid says, and the one-click ways out of it. It used to say "try Sub
   * folders" for every empty view: a library with no photos yet, a search or filters
   * that matched nothing, a folder whose photos are all in its sub folders. */
  function emptyState(): { icon: string; text: string; hint?: string; actions: { label: string; run: () => void; primary?: boolean; icon?: string }[] } {
    const st = store.status;
    const err = store.listError;
    if (err) return { icon: 'image', text: `The photos could not be loaded: ${err}`, actions: [{ label: 'Try again', run: () => store.reload(true) }] };
    const libraryPhotos = store.roots.reduce((n, r) => n + r.total, 0);
    const indexing = ['walking', 'indexing'].includes(st?.progress?.phase ?? '');
    if (libraryPhotos === 0 && !store.collection && !store.query) {
      if (st?.progress?.message) return { icon: 'image', text: st.progress.message, actions: [{ label: 'Look again', run: () => api.rescan().catch(() => {}) }] };
      if (indexing || !st?.progress?.last_full_scan) return { icon: 'image', text: 'Looking for photos in your library…', actions: [] };
      return {
        icon: 'image',
        text: 'No photos in the library yet.',
        hint: 'Hyperfocal shows the RAW, JPEG, HEIC, TIFF and PNG files of the folder mounted as the photo library (/photos in the container). Add photos there, or check that it is mapped.',
        actions: [{ label: 'Look again', run: () => api.rescan().catch(() => {}) }],
      };
    }
    const filtered = activeFilterCount(store.filters) > 0;
    const clearFilters = { label: 'Clear filters', run: () => store.resetFilters() };
    if (store.query.trim()) {
      const q = store.query.trim();
      const scope = store.searchFolder();
      // Nothing in the folder: the whole library is one click away.
      if (scope && !store.searchWide) {
        return {
          icon: 'search',
          text: `No photos in ${scope.name} match “${q}”${filtered ? ' with these filters' : ''}.`,
          hint: hasSubfolders(scope) ? 'The search looked in this folder and its sub folders.' : undefined,
          actions: [
            { label: 'Search the whole library', run: store.searchWholeLibrary, primary: true, icon: 'search' },
            { label: 'Clear the search', run: () => store.search('') },
            ...(filtered ? [clearFilters] : []),
          ],
        };
      }
      return {
        icon: 'search',
        text: `No photos ${scope ? 'in the whole library ' : ''}match “${q}”${filtered ? ' with these filters' : ''}.`,
        actions: [{ label: 'Clear the search', run: () => store.search('') }, ...(filtered ? [clearFilters] : [])],
      };
    }
    if (filtered) return { icon: 'filter', text: 'No photos here match the filters.', actions: [clearFilters] };
    const here = store.folderId != null ? store.folders.get(store.folderId) : undefined;
    const below = here && !store.recursive && !store.collection && !store.dateRange ? here.total - here.count : 0;
    if (below > 0) {
      return {
        icon: 'folder',
        text: 'No photos in this folder itself.',
        actions: [{ label: `Show the ${below.toLocaleString()} in its sub folders`, run: () => ((store.recursive = true), store.reload()) }],
      };
    }
    if (albums.currentId != null) return { icon: 'album-plus', text: 'This album is empty.', hint: `Select photos anywhere and add them with Album${store.keyHint('albumPick')}.`, actions: [] };
    if (store.collection) return { icon: 'image', text: 'No photos in this collection yet.', actions: [] };
    return { icon: 'image', text: 'No photos here.', actions: [] };
  }

  /** The folder has sub folders a search goes into (reject folders aside). */
  const hasSubfolders = (f: Folder) => f.children.some((c) => !c.isReject);

  /** A search with results, in a folder (not the whole library): under the last photo it
   * says where it looked, with the way on to the whole library (or back). */
  const searchEnd = $derived(store.list.id.length > 0 && store.query.trim() && store.view === 'grid' ? store.searchFolder() : null);

  /** Is tile `i` the first of an unfolded stack (where its pill sits)? */
  function firstOfOpen(i: number, key: number): boolean {
    return (store.list.sk?.[i - 1] ?? 0) !== key;
  }

  function issueTitle(bits: number): string {
    return ISSUES.filter((x) => bits & x.bit).map((x) => x.label).join(' · ');
  }
</script>

<!-- svelte-ignore a11y_click_events_have_key_events -->
<div
  class="scroller"
  bind:this={scroller}
  onscroll={() => {
    scrollTop = scroller?.scrollTop ?? 0;
    noteAnchor();
    onScrollSpeed(scrollTop);
    ranges.refresh();
  }}
  onpointerdown={onGridDown}
  onclickcapture={ranges.clickCapture}
  onclick={onGridClick}
  use:contextMenu={{ build: tileMenu, hold: false }}
  tabindex="-1"
  role="grid"
>
  {#if store.list.id.length === 0 && !store.loading}
    {@const e = emptyState()}
    <div class="empty">
      <Icon name={e.icon} size={40} />
      <p>{e.text}</p>
      {#if e.hint}<p class="hint">{e.hint}</p>{/if}
      {#if e.actions.length}
        <div class="acts">
          {#each e.actions as a (a.label)}<button class="btn sm" class:primary={a.primary} onclick={a.run}>{#if a.icon}<Icon name={a.icon} size={14} />{/if}{a.label}</button>{/each}
        </div>
      {/if}
    </div>
  {/if}
  <div class="spacer" class:gliding style:height={`${layout.height + pad * 2}px`}>
    {#each tiles as t (store.list.id[t.i])}
      {@const i = t.i}
      {@const id = store.list.id[i]}
      {@const _r = store.rev}
      {@const cq = cull.on() ? (store.list.cq?.[i] ?? -1) : -1}
      {@const sk = store.list.sk?.[i] ?? 0}
      {@const sn = store.list.sn?.[i] ?? 0}
      {@const unfolded = sk !== 0 && cull.open.has(sk)}
      {@const pill = sk !== 0 && (!unfolded || firstOfOpen(i, sk))}
      {@const best = unfolded && store.list.sb?.[i] === 1}
      {@const narrow = t.w < 150}
      <!-- Keyboard culling is handled by the global key map (arrows, ratings, P/X…). -->
      <!-- svelte-ignore a11y_click_events_have_key_events -->
      <div
        class="tile"
        class:cursor={i === store.cursor}
        class:sel={store.selected.has(id)}
        class:rejected={store.folders.get(store.list.f[i])?.isReject}
        class:leaving={store.leaving.has(id)}
        class:lifted={lifted.has(id)}
        class:arrangeable={albums.arranging}
        class:stacked={sk !== 0 && !unfolded}
        class:unfolded
        class:best
        class:poor={cq > 0}
        class:narrow
        class:pilled={pill || best}
        style:transform={`translate3d(${t.x}px, ${t.y}px, 0)`}
        style:width={`${t.w}px`}
        style:height={`${t.h}px`}
        onclick={(e) => onClick(i, e)}
        ondblclick={() => !store.mobile && (sk !== 0 && !unfolded ? cull.review(i) : store.openLoupe(i))}
        onpointerdown={(e) => ranges.tileDown(i, e)}
        oncontextmenu={(e) => (store.mobile || ranges.lastWasTouch) && e.preventDefault()}
        role="gridcell"
        tabindex="-1"
        aria-selected={store.selected.has(id) || (store.selected.size === 0 && i === store.cursor)}
        title={store.list.n[i]}
        data-id={id}
        data-el="photo"
      >
        <img use:thumb={{ url: urls.thumb(id, store.list.v[i], store.thumbRev[id]), i }} alt="" decoding="async" draggable="false" onload={(e) => e.currentTarget.classList.add('ld')} />
        <span class="sk" aria-hidden="true"></span>
        {#if store.list.lc[i] && _r >= 0}<span class="lc label-{store.list.lc[i]}"></span>{/if}
        {#if sk !== 0 && !unfolded}<span class="sheets" aria-hidden="true"></span>{/if}
        {#if unfolded}<span class="rail" class:start={firstOfOpen(i, sk)} class:end={(store.list.sk?.[i + 1] ?? 0) !== sk}></span>{/if}
        <div class="corner">
          {#if cq > 0}
            <span class="issues" title={issueTitle(cq)}>
              {#each ISSUES as is (is.key)}
                {#if cq & is.bit}<span class="issue {is.key}"><Icon name={is.icon} size={12} stroke={2.2} /></span>{/if}
              {/each}
            </span>
          {/if}
          {#if store.list.p[i] === 1}<span class="flag"><Icon name="flag" size={14} fill /></span>{/if}
        </div>
        {#if store.selected.has(id)}<span class="check"><Icon name="check" size={13} stroke={3} /></span>{/if}
        {#if pill || best}
          <div class="pills" class:shifted={store.selected.has(id)}>
            {#if pill}
              <button
                class="stack-pill"
                class:open={unfolded}
                onclick={(e) => { e.stopPropagation(); if (unfolded) cull.toggleStack(sk); else cull.review(i); }}
                ondblclick={(e) => e.stopPropagation()}
                onpointerdown={(e) => e.stopPropagation()}
                title={unfolded ? `Fold the series back to its best frame${store.keyHint('stack')}` : `A series of ${sn}: this is its best frame. Review them side by side${store.keyHint('review')}`}
              >
                <Icon name="stack" size={12} stroke={2.2} /><span class="tnum">{sn}</span>{#if unfolded && !narrow}<Icon name="chevron-left" size={11} stroke={2.4} />{/if}
              </button>
            {/if}
            {#if best}<span class="best-pill" title="The best frame of the series">Best</span>{/if}
          </div>
        {/if}
        <div class="meta">
          {#if store.list.r[i] > 0}<span class="stars" use:bump={store.list.r[i]}>{stars(store.list.r[i])}</span>{:else if store.list.r[i] < 0}<span class="rej-r">✕</span>{/if}
          <span class="grow"></span>
          {#if store.settings.showNames}<span class="name ellipsis">{store.list.n[i]}</span>{/if}
          <span class="ext">{store.list.x[i].toUpperCase()}</span>
        </div>
      </div>
    {/each}
    {#if marker}
      <div class="drop-marker" style:transform={`translate(${pad + marker.x - 1.5}px, ${pad + marker.y}px)`} style:height={`${marker.h}px`}></div>
    {/if}
    {#if ranges.band}
      {@const band = ranges.band}
      <div class="band" style:left={`${pad + band.x}px`} style:top={`${pad + band.y}px`} style:width={`${band.w}px`} style:height={`${band.h}px`}></div>
    {/if}
  </div>
  {#if searchEnd}
    <!-- The end of a search's results: where it looked, and the way to look everywhere
         (or back in the folder). -->
    <div class="search-end" style:padding-inline={`${pad}px`}>
      {#if store.searchWide}
        <span class="where"><Icon name="library" size={14} />Searched the whole library</span>
        <button class="btn sm ghost" onclick={store.searchInFolder}><Icon name="folder" size={14} />Only in {searchEnd.name}</button>
      {:else}
        <span class="where"><Icon name="folder" size={14} />Searched {searchEnd.name}{hasSubfolders(searchEnd) ? ' and its sub folders' : ''}</span>
        <button class="btn sm" onclick={store.searchWholeLibrary}><Icon name="search" size={14} />Search the whole library</button>
      {/if}
    </div>
  {/if}
</div>

<style>
  .scroller {
    flex: 1;
    overflow-y: auto;
    overflow-x: hidden;
    position: relative;
    outline: none;
    contain: strict;
  }
  .spacer {
    position: relative;
    width: 100%;
  }
  .tile {
    position: absolute;
    left: 0;
    top: 0;
    overflow: hidden;
    border-radius: 0.375rem;
    background: var(--placeholder);
    cursor: pointer;
    user-select: none;
    -webkit-user-select: none;
    -webkit-touch-callout: none;
    contain: layout paint;
    transition:
      scale 0.22s var(--ease-out),
      opacity 0.22s var(--ease-out),
      filter 0.22s;
  }
  /* A reflow (a reject, a restore): tiles glide to their new places. */
  .gliding .tile {
    transition:
      transform 0.42s var(--ease-out),
      width 0.42s var(--ease-out),
      height 0.42s var(--ease-out),
      scale 0.22s var(--ease-out),
      opacity 0.22s var(--ease-out);
  }
  /* Being dragged into a new place in the album. */
  .tile.lifted {
    scale: 0.94;
    opacity: 0.32;
    filter: saturate(0.4);
  }
  .tile.arrangeable {
    cursor: grab;
  }
  /* Where the dragged photos will land: a bar between two tiles that slides from gap to
     gap. */
  .drop-marker {
    position: absolute;
    left: 0;
    top: 0;
    width: 3px;
    border-radius: 3px;
    background: var(--accent);
    box-shadow:
      0 0 0 3px var(--accent-bg-strong),
      0 0 18px 2px color-mix(in srgb, var(--accent) 60%, transparent);
    pointer-events: none;
    z-index: 5;
    transition:
      transform 0.16s var(--ease-out),
      height 0.16s var(--ease-out);
    animation: marker-in 0.22s var(--ease-spring);
  }
  @keyframes marker-in {
    from {
      opacity: 0;
      scale: 1 0.4;
    }
  }
  /* On its way to the reject folder (until the server confirms the move). */
  .tile.leaving {
    scale: 0.82;
    opacity: 0;
    filter: blur(3px) grayscale(1);
    pointer-events: none;
  }
  .tile img {
    width: 100%;
    height: 100%;
    object-fit: cover;
    opacity: 0;
    transform: scale(1.04);
    transition:
      opacity 0.32s var(--ease-out),
      transform 0.6s var(--ease-out);
  }
  .tile img:global(.ld) {
    opacity: 1;
    transform: scale(1);
  }
  @media (hover: hover) {
    .tile:hover img:global(.ld) {
      transform: scale(1.035);
    }
  }
  /* Loading: a soft sweep of light, until the thumbnail is in. */
  .sk {
    position: absolute;
    inset: 0;
    overflow: hidden;
    pointer-events: none;
    transition: opacity 0.3s;
  }
  .sk::before {
    content: '';
    position: absolute;
    inset: 0;
    width: 60%;
    background: linear-gradient(100deg, transparent, var(--sheen), transparent);
    animation: sk 1.6s var(--ease-in-out) infinite;
  }
  @keyframes sk {
    from {
      transform: translateX(-100%);
    }
    to {
      transform: translateX(260%);
    }
  }
  img:global(.ld) + .sk {
    opacity: 0;
  }
  img:global(.ld) + .sk::before {
    animation: none;
  }
  .tile::after {
    content: '';
    position: absolute;
    inset: 0;
    border-radius: inherit;
    pointer-events: none;
    box-shadow: inset 0 0 0 1px rgba(255, 255, 255, 0.04);
    transition:
      box-shadow var(--dur) var(--ease-out),
      background-color var(--dur);
  }
  .tile:hover::after {
    box-shadow: inset 0 0 0 1px rgba(255, 255, 255, 0.28);
  }
  .tile.cursor::after {
    box-shadow:
      inset 0 0 0 2px var(--accent),
      inset 0 0 0 3.5px rgba(0, 0, 0, 0.45);
  }
  .tile.sel::after {
    box-shadow:
      inset 0 0 0 3px var(--accent-strong),
      inset 0 0 0 4.5px rgba(0, 0, 0, 0.35);
    background: rgba(99, 114, 255, 0.16);
  }
  .tile.rejected img:global(.ld) {
    opacity: 0.45;
    filter: grayscale(0.6);
  }
  .lc {
    position: absolute;
    left: 0;
    right: 0;
    top: 0;
    height: 3px;
    /* Over the cursor and selection rings (::after), which had hidden the label of the
       photo just labelled. */
    z-index: 1;
  }
  /* Top right: what may be wrong (culling), then the pick flag. */
  .corner {
    position: absolute;
    top: 0.375rem;
    right: 0.375rem;
    display: flex;
    align-items: center;
    gap: 0.3125rem;
    pointer-events: none;
  }
  .issues {
    display: flex;
    gap: 0.1875rem;
    padding: 0.1875rem;
    border-radius: 99px;
    background: rgba(12, 13, 16, 0.62);
    backdrop-filter: blur(8px) saturate(1.4);
    -webkit-backdrop-filter: blur(8px) saturate(1.4);
    box-shadow: 0 1px 4px rgba(0, 0, 0, 0.35), inset 0 0 0 1px rgba(255, 255, 255, 0.08);
    pointer-events: auto;
    animation: issue-in 0.34s var(--ease-spring);
  }
  .issue {
    width: 1.125rem;
    height: 1.125rem;
    border-radius: 50%;
    display: grid;
    place-items: center;
    color: #fff;
  }
  .issue.blur {
    background: #d97706;
  }
  .issue.eyes {
    background: #e5484d;
  }
  .issue.over {
    background: #c2410c;
  }
  .issue.under {
    background: #3b5bdb;
  }
  @keyframes issue-in {
    from {
      opacity: 0;
      transform: translateY(-3px) scale(0.8);
    }
  }
  .tile.poor img:global(.ld) {
    filter: saturate(0.82);
  }
  /* A series folded to its best frame: a pill with how many it holds (a click unfolds
     it), and the edges of the frames behind peeking out above the photo. */
  .tile.stacked {
    background: transparent;
  }
  .tile.stacked img {
    margin-top: 7px;
    height: calc(100% - 7px);
    border-radius: 0.375rem;
  }
  .tile.stacked .sk {
    top: 7px;
    border-radius: 0.375rem;
  }
  .sheets {
    position: absolute;
    left: 0;
    right: 0;
    top: 0;
    height: 7px;
    pointer-events: none;
  }
  .sheets::before,
  .sheets::after {
    content: '';
    position: absolute;
    height: 5px;
    border-radius: 0.3125rem 0.3125rem 0 0;
    background: color-mix(in srgb, var(--text) 22%, var(--surface-2));
  }
  .sheets::before {
    left: 12%;
    right: 12%;
    top: 0;
    opacity: 0.55;
  }
  .sheets::after {
    left: 6%;
    right: 6%;
    top: 2.5px;
    opacity: 0.85;
  }
  .tile.stacked .pills,
  .tile.stacked .corner,
  .tile.stacked .check {
    margin-top: 7px;
  }
  .tile.stacked::after,
  .tile.stacked .lc {
    top: 7px;
  }
  /* Top left: the series (its size, or that this frame is its best). */
  .pills {
    position: absolute;
    top: 0.375rem;
    left: 0.375rem;
    display: flex;
    align-items: center;
    gap: 0.25rem;
    pointer-events: none;
    transition: left 0.2s var(--ease-out);
    z-index: 2;
  }
  .pills.shifted {
    left: 2.125rem;
  }
  .stack-pill {
    pointer-events: auto;
    display: inline-flex;
    align-items: center;
    gap: 0.25rem;
    height: 1.375rem;
    padding: 0 0.5rem 0 0.4375rem;
    border: 0;
    border-radius: 99px;
    background: rgba(12, 13, 16, 0.66);
    backdrop-filter: blur(8px) saturate(1.4);
    -webkit-backdrop-filter: blur(8px) saturate(1.4);
    color: #fff;
    font-size: 0.6875rem;
    font-weight: 700;
    letter-spacing: 0.01em;
    cursor: pointer;
    box-shadow: 0 1px 4px rgba(0, 0, 0, 0.35), inset 0 0 0 1px rgba(255, 255, 255, 0.1);
    transition:
      background 0.15s,
      transform 0.18s var(--ease-spring);
  }
  .stack-pill:hover {
    background: var(--accent-strong);
    transform: scale(1.06);
  }
  .stack-pill.open {
    background: var(--accent-strong);
  }
  .best-pill {
    height: 1.375rem;
    display: inline-flex;
    align-items: center;
    padding: 0 0.5rem;
    border-radius: 99px;
    background: linear-gradient(135deg, #f5b301, #f08c00);
    color: #1a1200;
    font-size: 0.6875rem;
    font-weight: 800;
    letter-spacing: 0.02em;
    box-shadow: 0 1px 4px rgba(0, 0, 0, 0.4);
    animation: issue-in 0.34s var(--ease-spring);
  }
  /* Narrow tiles (a phone, small thumbnails): the pills keep the top row to themselves,
     and what may be wrong goes under them on the right. */
  .tile.narrow .stack-pill {
    gap: 0.1875rem;
    padding: 0 0.375rem 0 0.3125rem;
  }
  .tile.narrow .best-pill {
    padding: 0 0.375rem;
  }
  .tile.narrow.pilled .corner {
    top: 2rem;
  }
  /* The frames of an unfolded series: a rail joins them along the bottom. */
  .rail {
    position: absolute;
    left: -3px;
    right: -3px;
    bottom: 0;
    height: 3px;
    background: var(--accent);
    opacity: 0.9;
    pointer-events: none;
    z-index: 1;
  }
  .rail.start {
    left: 0;
    border-bottom-left-radius: 3px;
  }
  .rail.end {
    right: 0;
    border-bottom-right-radius: 3px;
  }
  .tile.unfolded {
    background: color-mix(in srgb, var(--accent) 14%, var(--placeholder));
  }
  .flag {
    color: var(--pick);
    filter: drop-shadow(0 1px 2px rgba(0, 0, 0, 0.7));
    transform-origin: 20% 90%;
    animation: flag-in 0.5s var(--ease-spring);
  }
  @keyframes flag-in {
    0% {
      transform: scale(0.3) rotate(-25deg);
      opacity: 0;
    }
    60% {
      transform: scale(1.15) rotate(8deg);
      opacity: 1;
    }
  }
  .check {
    position: absolute;
    top: 0.375rem;
    left: 0.375rem;
    width: 1.3125rem;
    height: 1.3125rem;
    border-radius: 50%;
    background: var(--accent-strong);
    color: #fff;
    display: grid;
    place-items: center;
    box-shadow:
      0 0 0 2px rgba(255, 255, 255, 0.9),
      0 2px 6px rgba(0, 0, 0, 0.45);
    animation: check-in 0.32s var(--ease-spring);
  }
  @keyframes check-in {
    from {
      transform: scale(0.2);
    }
  }
  /* The bottom strip: a rating (or reject mark) always shows; the file name, type and
     the shade behind them only on hover and on the keyboard cursor. */
  .meta {
    position: absolute;
    left: 0;
    right: 0;
    bottom: 0;
    display: flex;
    align-items: flex-end;
    gap: 0.375rem;
    padding: 1.25rem 0.375rem 0.25rem;
    color: #fff;
    font-size: 0.6875rem;
    pointer-events: none;
    isolation: isolate;
  }
  .meta::before {
    content: '';
    position: absolute;
    inset: 0;
    z-index: -1;
    background: linear-gradient(transparent, rgba(0, 0, 0, 0.55));
    opacity: 0;
    transition: opacity 0.15s;
  }
  .meta .name,
  .meta .ext {
    opacity: 0;
    transition: opacity 0.15s;
    text-shadow: 0 1px 2px rgba(0, 0, 0, 0.6);
  }
  .tile:hover .meta::before,
  .tile.cursor .meta::before,
  .tile:hover .meta .name,
  .tile.cursor .meta .name {
    opacity: 1;
  }
  .tile:hover .meta .ext,
  .tile.cursor .meta .ext {
    opacity: 0.85;
  }
  .stars {
    color: var(--star);
    letter-spacing: 0.05em;
    font-size: 0.75rem;
    text-shadow: 0 1px 2px rgba(0, 0, 0, 0.8);
    transform-origin: left bottom;
  }
  .rej-r {
    color: var(--reject);
    font-weight: 700;
    text-shadow: 0 1px 2px rgba(0, 0, 0, 0.8);
  }
  .ext {
    font-weight: 700;
    letter-spacing: 0.02em;
  }
  .name {
    max-width: 60%;
  }
  .band {
    position: absolute;
    border: 1px solid var(--accent-strong);
    background: rgba(0, 112, 242, 0.15);
    border-radius: 2px;
    pointer-events: none;
    z-index: 2;
  }
  :global(body.no-select) {
    user-select: none;
    -webkit-user-select: none;
  }
  .empty {
    position: absolute;
    inset: 0;
    display: grid;
    place-content: center;
    justify-items: center;
    color: var(--text-3);
    text-align: center;
    gap: 0.5rem;
    padding: 1.5rem;
  }
  .empty p {
    margin: 0;
    max-width: 30rem;
  }
  .empty .hint {
    font-size: 0.8125rem;
  }
  .empty .acts {
    display: flex;
    flex-wrap: wrap;
    justify-content: center;
    gap: 0.5rem;
    margin-top: 0.25rem;
  }
  .search-end {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: center;
    gap: 0.5rem 0.875rem;
    padding-top: 0.75rem;
    padding-bottom: 2rem;
    color: var(--text-3);
    font-size: var(--fs-sm);
    text-align: center;
  }
  .search-end .where {
    display: inline-flex;
    align-items: center;
    gap: 0.375rem;
    min-width: 0;
  }
  .search-end .where :global(svg) {
    flex: none;
  }
</style>
