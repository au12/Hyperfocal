<script lang="ts">
  import { onMount, tick, untrack } from 'svelte';
  import { SvelteSet } from 'svelte/reactivity';
  import { api, urls, type Detection, type Subject } from '../lib/api';
  import { notWord, people, subjectLabel } from '../lib/people.svelte';
  import { store } from '../lib/store.svelte';
  import { nav } from '../lib/nav.svelte';
  import { actionFor } from '../lib/keys';
  import { rise, segmented } from '../lib/motion';
  import { hitTest, indexAt, rowsOfChildren, type LRow } from '../lib/layout';
  import { RangeSelect, type MarqueeMode } from '../lib/rangeSelect.svelte';
  import DetMenu from './DetMenu.svelte';
  import Icon from './Icon.svelte';
  import NameInput from './NameInput.svelte';
  import Popover from './Popover.svelte';

  let { id }: { id: number } = $props();

  const PAGE = 240;
  let subject = $state<Subject | null>(null);
  let tab = $state<'auto' | 'confirmed' | 'all'>('all');
  let dets = $state.raw<Detection[]>([]);
  let more = $state(false);
  let loading = $state(true);
  let renaming = $state(false);
  let moving = $state(false);
  /** The face menu: for one face, or for all the selected ones when it was opened on one
   * of several selected (`dets`). */
  let menu = $state<{ det: Detection; dets: Detection[]; at: { x: number; y: number; w: number; h: number }; anchor: HTMLElement | null } | null>(null);
  const sel = new SvelteSet<number>();
  let anchor = -1;
  let ctl: AbortController | null = null;
  let body = $state<HTMLElement>();
  let faces = $state<HTMLElement>();

  const named = $derived(!!subject?.name);
  const kind = $derived(subject?.kind ?? 'person');
  const isPet = $derived(kind !== 'person');
  const label = $derived(subject ? subjectLabel(subject) : '');
  const detKind = $derived(kind === 'person' ? 'face' : kind);
  const kindName = $derived(kind === 'person' ? 'Person' : kind === 'cat' ? 'Cat' : 'Dog');
  /** Where this group is among the unnamed ones (to go through them one after another). */
  const pos = $derived(named ? -1 : people.groups.findIndex((x) => x.id === id));
  const selFaces = $derived(dets.filter((d) => sel.has(d.id)).every((d) => d.kind === 'face'));
  /** Someone else with suggestions waiting, once this one has none left. */
  const nextReview = $derived(named && subject?.review === 0 ? (people.named.find((x) => x.review > 0 && x.id !== id) ?? null) : null);

  /** The next unnamed group, remembered while this one exists: when its last faces are
   * taken out (the group goes away), the sheet goes on to that one instead of closing. */
  let after: number | null = null;

  /** Loads the subject. Answers whether the tab had to change (its list then starts over). */
  async function loadSubject(): Promise<boolean> {
    try {
      const s = await api.subject(id);
      const first = subject?.id !== s.id;
      subject = s;
      if (first) tab = s.name ? (s.review > 0 ? 'auto' : 'confirmed') : 'all';
      else if (tab === 'auto' && s.review === 0) {
        tab = 'confirmed';
        return true;
      }
      if (!s.name) after = sibling(1);
      return first;
    } catch {
      // Merged into another or removed: on to the next group, if there was one.
      const n = after;
      after = null;
      people.open = n != null && n !== id && people.groups.some((g) => g.id === n) ? n : null;
      return false;
    }
  }

  /** How many faces the list should hold: a page, one more per "more", fewer as faces
   * leave. A reload after a change fetches this many again, so the pages you went
   * through stay. */
  let want = PAGE;
  let reloading = false;
  // Where the open sheet's list was (its tab, how far down, how many faces were loaded),
  // for this browser tab's session: a reload comes back to it.
  const SHEET_KEY = 'hf.sheetScroll';
  type SheetSaved = { id: number; tab: typeof tab; top: number; count: number };
  function readSheet(): SheetSaved | null {
    try {
      return JSON.parse(sessionStorage.getItem(SHEET_KEY) ?? 'null') as SheetSaved | null;
    } catch {
      return null;
    }
  }
  let lastPlace: SheetSaved | null = null;
  let placeTimer: ReturnType<typeof setTimeout> | undefined;
  function savePlace() {
    clearTimeout(placeTimer);
    if (!lastPlace) return;
    try {
      sessionStorage.setItem(SHEET_KEY, JSON.stringify(lastPlace));
    } catch {
      /* private mode */
    }
    lastPlace = null;
  }
  /** Read while the list is on screen (a removed one says 0). */
  function notePlace() {
    if (!body || resumeTop != null) return;
    lastPlace = { id, tab, top: Math.round(body.scrollTop), count: dets.length };
    clearTimeout(placeTimer);
    placeTimer = setTimeout(savePlace, 150);
  }
  /** Coming back after a reload: how many faces to load at first, and where to scroll. */
  let resumeWant = 0;
  let resumeTop: number | null = null;

  /** The last load failed (the server out of reach, the page unloading). */
  let failed = false;
  let failedAt = 0;

  /**
   * - `reset`: the first page (another subject or tab), from the top.
   * - `reload`: the faces you have loaded, again, after a change; the list stays where
   *   it was scrolled to (by the first face in view).
   * - `more`: the next page, at the end.
   */
  async function loadDets(mode: 'reset' | 'reload' | 'more' = 'reset') {
    if (mode === 'more') {
      if (!more) return;
      want = dets.length + PAGE;
      // A reload on its way has the old count: start it again with the new one.
      if (reloading) mode = 'reload';
    }
    if (mode === 'reset') {
      want = Math.max(PAGE, resumeWant);
      resumeWant = 0;
    }
    ctl?.abort();
    const c = new AbortController();
    ctl = c;
    loading = true;
    reloading = mode === 'reload';
    try {
      const from = mode === 'more' ? dets.length : 0;
      const page: Detection[] = [];
      // The server answers at most 2,000 at a time.
      while (from + page.length < want) {
        const n = Math.min(2000, want - from - page.length);
        const got = await api.subjectDetections(id, { state: tab, limit: n, offset: from + page.length }, c.signal);
        page.push(...got);
        if (got.length < n) break;
      }
      if (c.signal.aborted) return;
      more = from + page.length >= want;
      if (mode === 'more') {
        const have = new Set(dets.map((d) => d.id));
        dets = [...dets, ...page.filter((d) => !have.has(d.id))];
      } else if (mode === 'reload') {
        const a = anchorOf();
        dets = page;
        await tick();
        if (a) restoreAnchor(a);
      } else {
        dets = page;
        const top = resumeTop;
        resumeTop = null;
        if (top != null) {
          await tick();
          if (body) body.scrollTop = top;
        } else if (body) body.scrollTop = 0;
      }
      for (const s of [...sel]) if (!dets.some((d) => d.id === s)) sel.delete(s);
      failed = false;
    } catch {
      // Aborted (a newer load took over), or the request failed. A failure stops the
      // next page from coming by itself: "Show more" (or scrolling again) tries again.
      // Without this, a failing request was retried as fast as it failed: 23,736 times
      // in seconds on an iPad while the page was going away.
      if (!c.signal.aborted) {
        failed = true;
        failedAt = Date.now();
      }
    } finally {
      if (ctl === c) {
        loading = false;
        reloading = false;
        await tick();
        if (!failed) nearEnd();
      }
    }
  }

  /** The first face in view and how far it is from the top, with the faces after it (in
   * case it is gone after the reload). */
  function anchorOf(): { ids: number[]; top: number } | null {
    if (!body || !faces || body.scrollTop <= 0) return null;
    const top = body.getBoundingClientRect().top;
    const tiles = faces.children;
    for (let i = 0; i < tiles.length && i < dets.length; i++) {
      const r = tiles[i].getBoundingClientRect();
      if (r.bottom > top) return { ids: dets.slice(i, i + 400).map((d) => d.id), top: r.top - top };
    }
    return null;
  }

  function restoreAnchor(a: { ids: number[]; top: number }) {
    if (!body || !faces) return;
    const at = new Map(dets.map((d, i) => [d.id, i]));
    const i = a.ids.map((x) => at.get(x)).find((x) => x != null);
    const tile = i != null ? faces.children[i] : null;
    if (!tile) return;
    body.scrollTop += tile.getBoundingClientRect().top - body.getBoundingClientRect().top - a.top;
  }

  /** Close to the end of the list: the next page comes by itself. */
  function nearEnd() {
    if (!body || !more || loading) return;
    // After a failure, scrolling tries again at most every few seconds.
    if (failed && Date.now() - failedAt < 3000) return;
    if (body.scrollTop + body.clientHeight > body.scrollHeight - Math.max(600, body.clientHeight)) loadDets('more');
  }

  /** Faces that leave this list (taken out, confirmed from To review, not faces): gone
   * at once, without waiting for the reload that follows the change. */
  function drop(ids: number[]) {
    const out = new Set(ids);
    const before = dets.length;
    dets = dets.filter((d) => !out.has(d.id));
    want = Math.max(PAGE, want - (before - dets.length));
    for (const x of ids) sel.delete(x);
  }

  // A new subject (the next group), or a change to who is who.
  let shown: number | null = null;
  $effect(() => {
    void id;
    void people.allRev;
    untrack(async () => {
      menu = null;
      const other = shown !== id;
      let back: SheetSaved | null = null;
      if (other) {
        savePlace();
        shown = id;
        sel.clear();
        moving = false;
        after = null;
        const saved = nav.takeResumedSheet(id) ? readSheet() : null;
        back = saved?.id === id ? saved : null;
      }
      const restart = await loadSubject();
      if (people.open !== id) return;
      // The tab the reload left, if this subject still has it.
      if (back && subject && (back.tab === 'all') === !subject.name && (back.tab !== 'auto' || subject.review > 0)) {
        tab = back.tab;
        resumeWant = back.count;
        resumeTop = back.top > 0 ? back.top : null;
      }
      loadDets(other || restart || back ? 'reset' : 'reload');
    });
  });

  onMount(() => {
    const onKey = (e: KeyboardEvent) => {
      const t = e.target as HTMLElement | null;
      const handled = () => {
        e.preventDefault();
        e.stopPropagation();
      };
      // Select all / none (Ctrl/Cmd+A, Ctrl/Cmd+D unless rebound): the faces here. In a
      // name field with text, select all is the text's; select none always works (the
      // browser would bookmark the page).
      const act = actionFor(e, store.settings.keymap, store.keyOverrides());
      const field = t instanceof HTMLInputElement || t instanceof HTMLTextAreaElement ? t : null;
      // In a field only with Ctrl/Cmd (a key rebound to a plain letter types it there).
      const fieldOk = !field || e.ctrlKey || e.metaKey;
      if (act === 'selectNone' && !menu && fieldOk) {
        sel.clear();
        handled();
        return;
      }
      if (act === 'selectAll' && !menu && fieldOk && !(field && field.value)) {
        if (field) field.blur();
        selectAll();
        handled();
        return;
      }
      if (field || t?.isContentEditable) return;
      if (e.key === 'Escape') {
        if (menu) menu = null;
        else if (moving) moving = false;
        else if (sel.size) sel.clear();
        else close();
        handled();
        return;
      }
      // A menu of its own (a popover) has the keys.
      if (menu || moving || e.altKey) return;
      const mod = e.ctrlKey || e.metaKey;
      if (mod || !sel.size) {
        return;
      } else if (e.key === 'Delete' || e.key === 'Backspace' || e.key.toLowerCase() === 'x') {
        // Not this person: the key the ✕ on a face stands for.
        rejectIds(selIds());
        handled();
      } else if ((e.key === 'Enter' || e.key.toLowerCase() === 'y') && tab === 'auto' && named) {
        confirmIds(selIds());
        handled();
      }
    };
    window.addEventListener('keydown', onKey, true);
    window.addEventListener('pagehide', savePlace);
    return () => {
      window.removeEventListener('keydown', onKey, true);
      window.removeEventListener('pagehide', savePlace);
      savePlace();
    };
  });

  function close() {
    people.open = null;
  }

  function setTab(t: typeof tab) {
    if (tab === t) return;
    tab = t;
    sel.clear();
    moving = false;
    loadDets();
  }

  /** The unnamed group after this one (or before it), to go on with. */
  function sibling(step: 1 | -1): number | null {
    const g = people.groups;
    if (!g.length) return null;
    const i = g.findIndex((x) => x.id === id);
    if (i < 0) return g[0].id !== id ? g[0].id : null;
    const n = g[(i + step + g.length) % g.length];
    return n && n.id !== id ? n.id : null;
  }

  function go(step: 1 | -1) {
    const n = sibling(step);
    if (n != null) people.open = n;
    else close();
  }

  async function onName(p: { subject?: number; name: string }) {
    if (!subject) return;
    renaming = false;
    const wasNamed = !!subject.name;
    const next = wasNamed ? null : sibling(1);
    if (p.subject != null && p.subject !== subject.id) {
      // An existing person or pet: this is them.
      if (wasNamed && !confirm(`Merge ${subject.name} into ${p.name}? All of ${subject.name}'s photos become ${p.name}'s.`)) return;
      const r = await people.merge([subject.id], p.subject, p.name);
      if (r && !wasNamed && next != null) people.open = next;
      return;
    }
    const ok = await people.rename(subject, p.name);
    if (ok && !wasNamed && next != null) people.open = next;
  }

  // ------------------------------------------------------------ selecting ranges
  // The same gestures as the photo grid (rangeSelect.svelte.ts): hold a face and slide to
  // select a run of them, hold a second face to fill the gap from the first, drag a
  // rectangle with the mouse (Shift adds, Ctrl/Cmd toggles).

  /** Where the tiles are (relative to the tile grid), measured once per layout. */
  let rows: LRow[] | null = null;
  const tileRows = () => (rows ??= faces ? rowsOfChildren(faces) : []);
  $effect(() => {
    void dets;
    rows = null;
  });

  /** Makes the selection exactly `next`. */
  function setSel(next: Set<number>) {
    for (const k of [...sel]) if (!next.has(k)) sel.delete(k);
    for (const k of next) sel.add(k);
  }

  const BAND_PAD = 12; // how far past the tiles the band may reach (about the padding)
  const ranges = new RangeSelect<number>({
    scroller: () => body,
    toContent: (cx, cy) => {
      const r = faces?.getBoundingClientRect();
      return r ? { x: cx - r.left, y: cy - r.top } : { x: cx, y: cy };
    },
    clamp: (x, y) => {
      const w = faces?.offsetWidth ?? 0;
      const h = faces?.offsetHeight ?? 0;
      return [Math.max(-BAND_PAD, Math.min(w + BAND_PAD, x)), Math.max(-BAND_PAD, Math.min(h + BAND_PAD, y))];
    },
    indexAt: (x, y) => indexAt(tileRows(), x, y),
    hitTest: (x0, y0, x1, y1) => hitTest(tileRows(), x0, y0, x1, y1),
    selected: () => sel,
    keyAt: (i) => dets[i]?.id,
    indexOf: (key) => {
      const i = dets.findIndex((d) => d.id === key);
      return i < 0 ? undefined : i;
    },
    pressRange: (a, to, base, remove) => {
      if (!dets[a] || !dets[to]) return;
      const [lo, hi] = a < to ? [a, to] : [to, a];
      const next = new Set(base);
      for (let k = lo; k <= hi; k++) {
        if (remove) next.delete(dets[k].id);
        else next.add(dets[k].id);
      }
      setSel(next);
      anchor = to;
    },
    held: (i) => (anchor = i),
    marqueeBase: () => new Set(sel),
    marquee: (hits: number[], mode: MarqueeMode, base: Set<number>) => {
      const next = mode === 'replace' ? new Set<number>() : new Set(base);
      for (const i of hits) {
        const key = dets[i]?.id;
        if (key == null) continue;
        if (mode === 'toggle' && base.has(key)) next.delete(key);
        else next.add(key);
      }
      setSel(next);
    },
    marqueeEnd: (i) => {
      if (i != null) anchor = i;
    },
  });

  $effect(() => {
    const b = body;
    const f = faces;
    if (!b || !f) return;
    const detach = ranges.attach(b);
    // New columns (a resize) or more tiles: measure again.
    const ro = new ResizeObserver(() => (rows = null));
    ro.observe(f);
    return () => {
      ro.disconnect();
      detach();
    };
  });

  function onBodyDown(e: PointerEvent) {
    ranges.viewDown(e);
    // The tiles' own buttons (✓, ✕, ⋯, Show more) are just buttons.
    const btn = (e.target as HTMLElement).closest('button');
    if (btn && !btn.classList.contains('pick')) return;
    if (!ranges.mousePress(e)) return;
    ranges.startBand(e);
  }

  /** A long press on a touch screen selects (the ⋯ button has the menu there). */
  function onContext(d: Detection, e: MouseEvent) {
    if (ranges.lastWasTouch) e.preventDefault();
    else openMenu(d, e);
  }

  function click(d: Detection, i: number, e: MouseEvent) {
    if (ranges.consumeLongPress()) return;
    if (e.shiftKey && anchor >= 0) {
      const [a, b] = anchor < i ? [anchor, i] : [i, anchor];
      for (let k = a; k <= b; k++) sel.add(dets[k].id);
    } else if (sel.has(d.id)) sel.delete(d.id);
    else sel.add(d.id);
    anchor = i;
  }

  function openMenu(d: Detection, e: MouseEvent) {
    e.preventDefault();
    e.stopPropagation();
    if (menu?.det.id === d.id) {
      menu = null;
      return;
    }
    const btn = e.type === 'contextmenu' ? null : (e.currentTarget as HTMLElement);
    const r = btn?.getBoundingClientRect();
    // On one of several selected faces: the menu is for all of them.
    const group = sel.has(d.id) && sel.size > 1 ? dets.filter((x) => sel.has(x.id)) : [];
    menu = { det: d, dets: group, at: r ? { x: r.left, y: r.top, w: r.width, h: r.height } : { x: e.clientX, y: e.clientY, w: 0, h: 0 }, anchor: btn };
  }

  const selIds = () => [...sel];

  async function confirmIds(ids: number[]) {
    sel.clear();
    if (tab === 'auto') drop(ids);
    await people.confirm({ ids });
  }

  async function rejectIds(ids: number[]) {
    if (!ids.length) return;
    sel.clear();
    drop(ids);
    await people.reject(ids, named ? `Not ${subject?.name}` : 'Out of the group');
  }

  async function notIds(ids: number[]) {
    if (!ids.length) return;
    sel.clear();
    drop(ids);
    await people.notDetected(ids, detKind);
  }

  async function kindIds(ids: number[], k: 'dog' | 'cat') {
    sel.clear();
    drop(ids);
    await people.setKind(ids, k);
  }

  async function moveTo(p: { subject?: number; name: string }) {
    moving = false;
    const ids = selIds();
    sel.clear();
    drop(ids);
    await people.assign(ids, p.subject != null ? { subject: p.subject } : { name: p.name }, p.name);
  }

  function selectAll() {
    setSel(new Set(dets.map((d) => d.id)));
  }

  function remove() {
    if (!subject) return;
    const what = subject.name ? `${subject.name}` : 'this group';
    if (confirm(`Remove ${what}? Its ${subject.photos} photo${subject.photos === 1 ? '' : 's'} stay; the faces become unknown again${subject.name ? ` and the name ${subject.name} is taken off the sidecars` : ''}.`)) {
      people.remove(subject);
    }
  }

  const fmt = (n: number) => n.toLocaleString();
  /** How many faces the tab has in all. */
  const total = $derived(!subject ? 0 : tab === 'auto' ? subject.review : tab === 'confirmed' ? subject.confirmed : subject.review + subject.confirmed);
  const when = (t: number | null | undefined) =>
    t ? new Date(t * 1000).toLocaleDateString(undefined, { year: 'numeric', month: 'short', day: 'numeric', timeZone: 'UTC' }) : '';
</script>

<div class="scrim" role="presentation" onclick={(e) => e.target === e.currentTarget && close()}>
  <div class="dialog sheet" role="dialog" aria-modal="true" aria-label={label}>
    <header class="head">
      <span class="avatar" class:pet={isPet}>
        {#if subject?.cover}<img src={urls.crop(subject.cover)} alt="" />{:else}<Icon name={isPet ? 'paw' : 'user'} size={26} />{/if}
      </span>
      <div class="who">
        {#if subject && (!named || renaming)}
          <div class="namefield">
            <NameInput kind={detKind} value={subject.name ?? ''} exclude={subject.id} listOnFocus={false} onpick={onName} oncancel={() => (named ? (renaming = false) : close())} placeholder={named ? 'New name' : isPet ? 'Name this pet' : 'Who is this?'} />
          </div>
        {:else}
          <h2>
            <span class="ellipsis">{label}</span>
            {#if named}<button class="btn sm ghost icon rename" onclick={() => (renaming = true)} title="Rename (or merge with someone of the same name)" aria-label="Rename"><Icon name="edit" /></button>{/if}
          </h2>
        {/if}
        {#if subject}
          <div class="sub tnum">
            {#if isPet}<span class="kchip"><Icon name={kind === 'cat' ? 'cat' : 'dog'} size={12} />{kindName}</span>{/if}
            <span>{fmt(subject.photos)} {subject.photos === 1 ? 'photo' : 'photos'}</span>
            {#if named && subject.review}<span class="dot">·</span><span class="rv">{fmt(subject.review)} to review</span>{/if}
            {#if !named}<span class="dot">·</span><span>not named yet</span>{/if}
            {#if subject.hidden}<span class="dot">·</span><span>hidden</span>{/if}
          </div>
        {/if}
      </div>
      <button class="btn ghost icon close" onclick={close} aria-label="Close" title="Close (Esc)"><Icon name="x" /></button>
      <div class="acts">
        {#if subject && !named && people.groups.length > 1}
          <div class="nav">
            <button class="btn sm ghost icon" onclick={() => go(-1)} title="The group before" aria-label="Previous group"><Icon name="chevron-left" /></button>
            <span class="tnum">{pos >= 0 ? `${pos + 1} of ${people.groups.length}` : `${people.groups.length} groups`}</span>
            <button class="btn sm ghost icon" onclick={() => go(1)} title="Skip: the next group" aria-label="Next group"><Icon name="chevron" /></button>
          </div>
        {/if}
        {#if subject}
          <button class="btn sm showall" onclick={() => people.showPhotos(subject!)} title="Show these photos in the grid"><Icon name="grid" />{store.mobile ? 'Photos' : 'Show photos'}</button>
          <Popover align="right" width="16.5rem">
            {#snippet trigger(toggle, open)}
              <button class="btn sm icon" class:on={open} onclick={toggle} aria-label="More" title="More"><Icon name="more" /></button>
            {/snippet}
            {#snippet children(closeMenu)}
              {#if named}
                <button class="menu-item" onclick={() => { closeMenu(); renaming = true; }}><Icon name="edit" />Rename or merge…</button>
              {/if}
              {#if subject?.cover?.chosen}
                <button class="menu-item" onclick={() => { closeMenu(); people.setCover(subject!, null); }}><Icon name="circle-user" />Back to the automatic photo</button>
              {/if}
              <button class="menu-item" onclick={() => { closeMenu(); people.setHidden(subject!, !subject!.hidden); }}>
                <Icon name={subject!.hidden ? 'eye' : 'eye-off'} />{subject!.hidden ? 'Show again' : named ? 'Hide' : 'Hide (not of interest)'}
              </button>
              {#if named}
                <button class="menu-item" onclick={() => { closeMenu(); people.removeName(subject!); }}><Icon name="tag" />Take the name off</button>
              {/if}
              {#if !named}
                <div class="menu-sep"></div>
                <div class="menu-label">Wrong detections?</div>
                {#if !isPet}
                  <button class="menu-item" onclick={() => { closeMenu(); people.setGroupKind(subject!, 'dog'); }}><Icon name="dog" />It’s a dog, not a person</button>
                  <button class="menu-item" onclick={() => { closeMenu(); people.setGroupKind(subject!, 'cat'); }}><Icon name="cat" />It’s a cat, not a person</button>
                {/if}
                <button class="menu-item warn" onclick={() => { closeMenu(); people.notGroup(subject!); }}>
                  <Icon name={isPet ? 'ban' : 'face-off'} />None of them {isPet ? 'are dogs or cats' : 'are faces'}
                </button>
              {/if}
              <div class="menu-sep"></div>
              <button class="menu-item danger" onclick={() => { closeMenu(); remove(); }}><Icon name="x" />{named ? `Remove ${subject!.name}` : 'Remove this group'}</button>
            {/snippet}
          </Popover>
        {/if}
      </div>
    </header>

    {#if named}
      <div class="subbar">
        <div class="seg" use:segmented>
          <button class:on={tab === 'auto'} onclick={() => setTab('auto')} disabled={!subject?.review}>To review{#if subject?.review}<span class="n tnum">{fmt(subject.review)}</span>{/if}</button>
          <button class:on={tab === 'confirmed'} onclick={() => setTab('confirmed')}>Confirmed<span class="n tnum">{fmt(subject?.confirmed ?? 0)}</span></button>
        </div>
        <div class="grow"></div>
        {#if tab === 'auto' && subject?.review}
          <span class="q">Are these all {subject.name}?</span>
          <button class="btn sm primary" onclick={() => people.confirm({ subject: id })}><Icon name="check" />Yes, all {fmt(subject.review)}</button>
        {:else if nextReview}
          <button class="btn sm ghost next" onclick={() => (people.open = nextReview.id)} title="Suggestions to review for someone else">
            Next to review: <b>{nextReview.name}</b><span class="n tnum">{fmt(nextReview.review)}</span><Icon name="chevron" />
          </button>
        {/if}
      </div>
    {:else if subject}
      <div class="subbar hint">
        <Icon name="info" size={15} />
        <span>{isPet ? 'All the same pet?' : 'All the same person?'} Take out any that are not{isPet ? '' : ' (or are not faces at all)'}, then name the group.</span>
      </div>
    {/if}

    <div class="body" class:selecting={sel.size > 0} bind:this={body} onpointerdown={onBodyDown} onclickcapture={ranges.clickCapture} onscroll={() => {
      ranges.refresh();
      nearEnd();
      notePlace();
    }} role="presentation">
      <div class="facewrap">
      <div class="faces" bind:this={faces}>
        {#each dets as d, i (d.id)}
          {@const s = sel.has(d.id)}
          <div class="tile" class:sel={s} class:pet={isPet} class:menu={menu?.det.id === d.id}>
            <button
              class="pick"
              onclick={(e) => click(d, i, e)}
              onpointerdown={(e) => ranges.tileDown(i, e)}
              ondblclick={() => subject && people.openPhoto(subject, d)}
              oncontextmenu={(e) => onContext(d, e)}
              aria-pressed={s}
              title={`${d.file ?? ''}${d.taken ? ' · ' + when(d.taken) : ''}${d.sim != null ? ` · ${Math.round(d.sim * 100)}% alike` : ''}\n${store.mobile ? 'Tap to select · hold and slide to select several' : 'Click to select · drag across faces or Shift-click to select several · double-click to open the photo'}`}
            >
              <img src={urls.crop(d)} alt="" loading="lazy" draggable="false" />
            </button>
            <span class="check" aria-hidden="true"><Icon name="check" size={13} stroke={2.6} /></span>
            {#if tab === 'auto' && d.sim != null}<span class="sim tnum" title="How alike">{Math.round(d.sim * 100)}%</span>{/if}
            {#if d.q < 0.35 && d.kind === 'face'}<span class="poor" title="A poor view (small, blurred, turned away or masked): matched with more care"></span>{/if}
            <button class="tb more" onclick={(e) => openMenu(d, e)} title="More" aria-label="More" aria-haspopup="menu"><Icon name="more" size={15} stroke={2.2} /></button>
            {#if d.state === 0 && named}
              <div class="yn">
                <button class="tb ok" onclick={() => confirmIds([d.id])} title={`Yes, ${subject?.name}`} aria-label="Yes"><Icon name="check" size={15} stroke={2.4} /></button>
                <button class="tb no" onclick={() => rejectIds([d.id])} title={`Not ${subject?.name}`} aria-label="No"><Icon name="x" size={15} stroke={2.4} /></button>
              </div>
            {/if}
          </div>
        {/each}
      </div>
      {#if ranges.band}
        {@const band = ranges.band}
        <div class="band" style:left={`${band.x}px`} style:top={`${band.y}px`} style:width={`${band.w}px`} style:height={`${band.h}px`}></div>
      {/if}
      </div>
      {#if loading && !dets.length}<div class="spinner center"></div>{/if}
      {#if !loading && !dets.length}
        <div class="none">
          <Icon name={tab === 'auto' ? 'check' : isPet ? 'paw' : 'users'} size={22} />
          <span>{tab === 'auto' ? 'Nothing left to review.' : 'Nothing here.'}</span>
        </div>
      {/if}
      {#if dets.length && (more || total > PAGE)}
        <div class="foot tnum">
          <span>{fmt(Math.min(dets.length, total || dets.length))}{total ? ` of ${fmt(total)}` : ''}</span>
          {#if more}
            {#if loading}<span class="spinner"></span>{:else}<button class="btn sm ghost" onclick={() => loadDets('more')}>Show more</button>{/if}
          {/if}
        </div>
      {/if}
    </div>

    {#if sel.size > 0}
      <div class="selbar glass" role="toolbar" aria-label="Selected faces" transition:rise={{ y: 18, scale: 0.96, duration: 280 }}>
        <span class="cnt tnum"><b>{sel.size}</b>{store.mobile ? '' : ' selected'}</span>
        {#if !moving}
          {#if tab === 'auto' && named}
            <button class="btn sm primary" onclick={() => confirmIds(selIds())} title={`Yes, ${subject?.name} (Y or Enter)`}><Icon name="check" />{store.mobile ? '' : 'Confirm'}</button>
          {/if}
          <button class="btn sm" onclick={() => rejectIds(selIds())} title={`${named ? `Not ${subject?.name}` : 'Not in this group'} (X or Delete)`}><Icon name="user-x" />{store.mobile ? '' : named ? `Not ${subject?.name}` : 'Not in this group'}</button>
          <button class="btn sm" onclick={() => (moving = true)} title={isPet ? 'Another pet' : 'Someone else'}><Icon name="users" />{store.mobile ? '' : isPet ? 'Another pet…' : 'Someone else…'}</button>
          <button class="btn sm wrong" onclick={() => notIds(selIds())} title={`The detector got ${sel.size === 1 ? 'it' : 'them'} wrong: ${notWord(selFaces ? 'face' : 'dog', sel.size)}`}>
            <Icon name={selFaces ? 'face-off' : 'ban'} />{store.mobile ? '' : notWord(selFaces ? 'face' : 'dog', sel.size).replace(/^n/, 'N')}
          </button>
          {#if selFaces || sel.size === 1}
            <Popover align="right" width="15.5rem" up>
              {#snippet trigger(toggle, open)}
                <button class="btn sm icon" class:on={open} onclick={toggle} title="More" aria-label="More"><Icon name="more" /></button>
              {/snippet}
              {#snippet children(closeMenu)}
                {#if selFaces}
                  <div class="menu-label">{sel.size === 1 ? 'Not a person?' : 'Not people?'}</div>
                  <button class="menu-item" onclick={() => { closeMenu(); kindIds(selIds(), 'dog'); }}><Icon name="dog" />{sel.size === 1 ? 'It’s a dog' : 'They’re dogs'}</button>
                  <button class="menu-item" onclick={() => { closeMenu(); kindIds(selIds(), 'cat'); }}><Icon name="cat" />{sel.size === 1 ? 'It’s a cat' : 'They’re cats'}</button>
                {/if}
                {#if sel.size === 1}
                  {@const one = dets.find((x) => sel.has(x.id))}
                  {#if selFaces}<div class="menu-sep"></div>{/if}
                  {#if one && subject && subject.cover?.id !== one.id}
                    <button class="menu-item" onclick={() => { closeMenu(); people.setCover(subject!, one.id); sel.clear(); }}><Icon name="circle-user" />Use as profile photo</button>
                  {/if}
                  <button class="menu-item" onclick={() => { closeMenu(); if (one && subject) people.openPhoto(subject, one); }}><Icon name="image" />Open the photo</button>
                  <button class="menu-item" onclick={() => { closeMenu(); if (one && subject) people.editBox(subject, one); }}><Icon name="square-dashed" />Adjust the box…</button>
                {/if}
              {/snippet}
            </Popover>
          {/if}
          <button class="btn sm ghost icon" onclick={() => sel.clear()} title={'Clear the selection' + store.keyHint('selectNone')} aria-label="Clear the selection"><Icon name="x" /></button>
        {/if}
      </div>
    {/if}

    {#if moving && sel.size > 0}
      <!-- Who the selected faces are: a panel of its own near the top, so the names
           (and a phone's keyboard) have the room under it. -->
      <div class="mover-scrim" role="presentation" onclick={(e) => e.target === e.currentTarget && (moving = false)}>
        <div class="mover" role="dialog" aria-label={isPet ? 'Which pet is it?' : 'Who is it?'}>
          <div class="mv-head">
            <div class="mv-faces" class:pet={isPet}>
              {#each dets.filter((d) => sel.has(d.id)).slice(0, 5) as d (d.id)}<img src={urls.crop(d)} alt="" />{/each}
              {#if sel.size > 5}<span class="more-n tnum">+{(sel.size - 5).toLocaleString()}</span>{/if}
            </div>
            <div class="mv-title">
              <b>{isPet ? (sel.size === 1 ? 'Which pet is it?' : 'Which pet are they?') : sel.size === 1 ? 'Who is it?' : 'Who are they?'}</b>
              <span>{sel.size.toLocaleString()} {sel.size === 1 ? (isPet ? 'photo' : 'face') : isPet ? 'photos' : 'faces'}{named ? ` · not ${subject?.name}` : ''}</span>
            </div>
            <button class="btn ghost icon" onclick={() => (moving = false)} aria-label="Cancel" title="Cancel (Esc)"><Icon name="x" /></button>
          </div>
          <NameInput kind={detKind} inline exclude={id} onpick={moveTo} oncancel={() => (moving = false)} placeholder={isPet ? 'Type the pet’s name' : 'Type a name'} />
        </div>
      </div>
    {/if}
  </div>
</div>

{#if menu && subject}
  {@const m = menu}
  <DetMenu
    det={m.det}
    dets={m.dets}
    who={{ id: subject.id, name: subject.name, cover: subject.cover?.chosen ? subject.cover.id : null }}
    at={m.at}
    anchor={m.anchor}
    showAll={false}
    onname={() => {
      if (m.dets.length < 2) {
        sel.clear();
        sel.add(m.det.id);
      }
      moving = true;
    }}
    onopen={() => subject && people.openPhoto(subject, m.det)}
    onedit={() => subject && people.editBox(subject, m.det)}
    onleave={(how, ids) => {
      if (how === 'gone' || tab === 'auto') drop(ids);
      if (m.dets.length > 1) sel.clear();
    }}
    onclose={() => (menu = null)}
  />
{/if}

<style>
  .sheet {
    position: relative;
    width: min(64rem, 100%);
    height: min(88vh, 56rem);
    max-height: none;
  }
  .head {
    display: grid;
    grid-template-columns: auto minmax(0, 1fr) auto auto;
    grid-template-areas: 'av who acts close';
    align-items: center;
    gap: 0.875rem;
    padding: 1rem 1rem 1rem 1.25rem;
  }
  .head > .avatar {
    grid-area: av;
  }
  .head > .who {
    grid-area: who;
  }
  .head > .acts {
    grid-area: acts;
  }
  .head > .close {
    grid-area: close;
  }
  .avatar {
    width: 3.75rem;
    height: 3.75rem;
    border-radius: 50%;
    background: var(--surface-2);
    overflow: hidden;
    display: grid;
    place-items: center;
    flex: none;
    color: var(--text-3);
    box-shadow:
      0 0 0 1px var(--border),
      0 8px 18px -10px rgba(0, 0, 0, 0.7);
  }
  .avatar.pet {
    border-radius: 1rem;
  }
  .avatar img {
    width: 100%;
    height: 100%;
    object-fit: cover;
  }
  .who {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 0.3125rem;
  }
  .who h2 {
    display: flex;
    align-items: center;
    gap: 0.25rem;
    margin: 0;
    font-size: var(--fs-xl);
    font-weight: 650;
    min-width: 0;
  }
  .rename {
    opacity: 0.6;
  }
  .who h2:hover .rename {
    opacity: 1;
  }
  .namefield {
    width: min(22rem, 100%);
  }
  .sub {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 0.375rem;
    font-size: var(--fs-sm);
    color: var(--text-3);
  }
  .sub .rv {
    color: var(--accent);
    font-weight: 600;
  }
  .dot {
    opacity: 0.7;
  }
  .kchip {
    display: inline-flex;
    align-items: center;
    gap: 0.25rem;
    height: 1.25rem;
    padding: 0 0.4375rem;
    border-radius: 999px;
    background: var(--surface-2);
    box-shadow: inset 0 0 0 1px var(--border);
    color: var(--text-2);
    font-weight: 600;
  }
  .acts {
    display: flex;
    gap: 0.375rem;
    align-items: center;
    flex: none;
  }
  .nav {
    display: flex;
    align-items: center;
    gap: 0.125rem;
    margin-right: 0.375rem;
    padding: 0.125rem;
    border-radius: var(--r);
    background: var(--surface-2);
    box-shadow: inset 0 0 0 1px var(--border);
    font-size: var(--fs-sm);
    color: var(--text-2);
  }
  .nav span {
    padding: 0 0.25rem;
    min-width: 4rem;
    text-align: center;
  }
  .subbar {
    display: flex;
    align-items: center;
    gap: 0.75rem;
    padding: 0.625rem 1.25rem;
    border-bottom: 1px solid var(--border);
    min-height: 3rem;
  }
  .subbar .seg > button {
    font-size: var(--fs-sm);
  }
  .subbar .n {
    color: var(--text-3);
    margin-left: 0.125rem;
  }
  .subbar .seg > button.on .n {
    color: var(--text-2);
  }
  .subbar.hint {
    font-size: var(--fs-sm);
    color: var(--text-2);
    background: var(--surface-2);
  }
  .subbar.hint :global(svg) {
    flex: none;
    color: var(--accent);
  }
  .q {
    font-size: var(--fs-sm);
    color: var(--text-2);
  }
  .next {
    gap: 0.3125rem;
  }
  .next b {
    color: var(--text);
    font-weight: 600;
  }
  .body {
    flex: 1;
    min-height: 0;
    padding: 1rem 1.25rem 5.5rem;
  }
  .facewrap {
    position: relative;
  }
  .faces {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(7.25rem, 1fr));
    gap: 0.625rem;
  }
  .band {
    position: absolute;
    border: 1px solid var(--accent-strong);
    background: rgba(0, 112, 242, 0.15);
    border-radius: 2px;
    pointer-events: none;
    z-index: 2;
  }
  .tile {
    position: relative;
    user-select: none;
    -webkit-user-select: none;
    -webkit-touch-callout: none;
    aspect-ratio: 1;
    border-radius: var(--r-lg);
    overflow: hidden;
    background: var(--surface-2);
    box-shadow: inset 0 0 0 1px var(--border);
    transition: box-shadow var(--dur-fast);
  }
  .pick {
    display: block;
    width: 100%;
    height: 100%;
    padding: 0;
    border: 0;
    background: none;
    cursor: pointer;
  }
  .pick img {
    width: 100%;
    height: 100%;
    object-fit: cover;
    transition:
      transform var(--dur-slow) var(--ease-out),
      opacity var(--dur);
  }
  .tile:hover .pick img {
    transform: scale(1.04);
  }
  .tile::after {
    content: '';
    position: absolute;
    inset: 0;
    border-radius: inherit;
    pointer-events: none;
    background: linear-gradient(180deg, rgba(0, 0, 0, 0.38), transparent 34%, transparent 60%, rgba(0, 0, 0, 0.5));
    opacity: 0;
    transition: opacity var(--dur);
  }
  .tile:hover::after,
  .tile.menu::after {
    opacity: 1;
  }
  .tile.sel {
    box-shadow:
      0 0 0 2.5px var(--accent-strong),
      0 0 0 5px color-mix(in srgb, var(--accent-strong) 25%, transparent);
  }
  .tile.sel .pick img {
    opacity: 0.82;
    transform: scale(0.94);
  }
  .tile.sel {
    background: color-mix(in srgb, var(--accent-strong) 30%, var(--surface-2));
  }
  .check {
    position: absolute;
    z-index: 1;
    left: 0.4375rem;
    top: 0.4375rem;
    width: 1.375rem;
    height: 1.375rem;
    border-radius: 50%;
    border: 1.5px solid rgba(255, 255, 255, 0.92);
    background: rgba(0, 0, 0, 0.22);
    color: transparent;
    display: grid;
    place-items: center;
    pointer-events: none;
    opacity: 0;
    transform: scale(0.85);
    transition:
      opacity var(--dur-fast),
      transform var(--dur) var(--ease-spring),
      background-color var(--dur-fast);
  }
  .tile:hover .check,
  .selecting .check {
    opacity: 1;
    transform: none;
  }
  .tile.sel .check {
    background: var(--accent-strong);
    border-color: var(--accent-strong);
    color: #fff;
  }
  .tb {
    width: 1.75rem;
    height: 1.75rem;
    border: 0;
    border-radius: 50%;
    display: grid;
    place-items: center;
    cursor: pointer;
    background: rgba(255, 255, 255, 0.92);
    color: #15171c;
    box-shadow: 0 2px 8px rgba(0, 0, 0, 0.35);
    transition:
      background-color var(--dur-fast),
      color var(--dur-fast),
      transform var(--dur-fast) var(--ease-out),
      opacity var(--dur-fast);
  }
  .tb:active {
    transform: scale(0.9);
  }
  .tb.more {
    position: absolute;
    z-index: 1;
    right: 0.375rem;
    top: 0.375rem;
    width: 1.625rem;
    height: 1.625rem;
    background: rgba(14, 15, 19, 0.62);
    color: #fff;
    backdrop-filter: blur(6px);
    -webkit-backdrop-filter: blur(6px);
    opacity: 0;
  }
  .tb.more:hover {
    background: rgba(14, 15, 19, 0.85);
  }
  .tile:hover .tb.more,
  .tile.menu .tb.more {
    opacity: 1;
  }
  .yn {
    position: absolute;
    z-index: 1;
    left: 0;
    right: 0;
    bottom: 0.4375rem;
    display: flex;
    justify-content: center;
    gap: 0.375rem;
    opacity: 0;
    transform: translateY(4px);
    transition:
      opacity var(--dur-fast),
      transform var(--dur) var(--ease-out);
  }
  .tile:hover .yn {
    opacity: 1;
    transform: none;
  }
  .tb.ok:hover {
    background: #2fb874;
    color: #fff;
  }
  .tb.no:hover {
    background: #e0524f;
    color: #fff;
  }
  .sim {
    position: absolute;
    z-index: 1;
    left: 0.4375rem;
    bottom: 0.4375rem;
    padding: 0.0625rem 0.375rem;
    border-radius: 999px;
    background: rgba(14, 15, 19, 0.66);
    color: #e9ebf2;
    font-size: 0.65625rem;
    font-weight: 650;
    pointer-events: none;
    transition: opacity var(--dur-fast);
  }
  .tile:hover .sim {
    opacity: 0;
  }
  .poor {
    position: absolute;
    z-index: 1;
    right: 0.5rem;
    bottom: 0.5rem;
    width: 0.5rem;
    height: 0.5rem;
    border-radius: 50%;
    background: var(--critical);
    box-shadow: 0 0 0 2px rgba(0, 0, 0, 0.4);
  }
  .tile:hover .poor {
    opacity: 0;
  }
  .selbar {
    position: absolute;
    z-index: 5;
    left: 50%;
    bottom: 1rem;
    translate: -50% 0;
    display: flex;
    align-items: center;
    gap: 0.375rem;
    padding: 0.3125rem 0.375rem 0.3125rem 0.9375rem;
    border-radius: 999px;
    box-shadow: var(--shadow-2);
    max-width: calc(100% - 1.5rem);
    white-space: nowrap;
  }
  .selbar .cnt {
    margin-right: 0.375rem;
    color: var(--text-2);
  }
  .selbar .cnt b {
    color: var(--text);
  }
  .mover-scrim {
    position: absolute;
    inset: 0;
    z-index: 8;
    background: rgba(0, 0, 0, 0.5);
    display: flex;
    justify-content: center;
    align-items: flex-start;
    padding: max(8vh, 1rem) 1rem 1rem;
    border-radius: inherit;
    animation: mv-fade var(--dur) var(--ease-out);
  }
  @keyframes mv-fade {
    from {
      opacity: 0;
    }
  }
  .mover {
    width: min(26rem, 100%);
    max-height: 100%;
    display: flex;
    flex-direction: column;
    gap: 0.75rem;
    padding: 0.875rem;
    border-radius: var(--r-lg);
    background: var(--raised);
    box-shadow: var(--shadow-2);
    overflow: auto;
    animation: pop-in 0.2s var(--ease-out);
  }
  .mv-head {
    display: flex;
    align-items: center;
    gap: 0.75rem;
  }
  .mv-faces {
    display: flex;
    flex: none;
  }
  .mv-faces img,
  .mv-faces .more-n {
    width: 2.25rem;
    height: 2.25rem;
    border-radius: 50%;
    object-fit: cover;
    box-shadow: 0 0 0 2px var(--raised);
    background: var(--surface-3);
  }
  .mv-faces.pet img {
    border-radius: 0.625rem;
  }
  .mv-faces > * + * {
    margin-left: -0.625rem;
  }
  .mv-faces .more-n {
    display: grid;
    place-items: center;
    font-size: var(--fs-xs);
    font-weight: 650;
    color: var(--text-2);
  }
  .mv-title {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 0.0625rem;
  }
  .mv-title b {
    font-weight: 650;
  }
  .mv-title span {
    font-size: var(--fs-sm);
    color: var(--text-3);
  }
  .selbar .wrong:hover {
    color: var(--negative);
    border-color: color-mix(in srgb, var(--negative) 40%, transparent);
    background: color-mix(in srgb, var(--negative) 10%, transparent);
  }
  .center {
    margin: 3rem auto;
  }
  .none {
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 0.5rem;
    margin: 3.5rem 0;
    color: var(--text-3);
  }
  .foot {
    display: flex;
    align-items: center;
    justify-content: center;
    gap: 0.75rem;
    min-height: 2.25rem;
    margin: 1rem auto 0;
    color: var(--text-3);
    font-size: var(--fs-sm);
  }
  .danger,
  .danger :global(svg),
  .warn,
  .warn :global(svg) {
    color: var(--negative);
  }
  /* Touch: everything a thumb has to hit at least 44 px. */
  @media (pointer: coarse) {
    .head .btn {
      height: 2.75rem;
      min-width: 2.75rem;
    }
    .head .btn.icon {
      width: 2.75rem;
    }
    .nav .btn.icon {
      width: 2.75rem;
      height: 2.5rem;
    }
    .subbar .seg > button {
      min-height: 2.5rem;
      padding-inline: 0.875rem;
    }
    .subbar .btn {
      height: 2.5rem;
      padding: 0 0.875rem;
    }
    .check {
      width: 1.75rem;
      height: 1.75rem;
      left: 0.375rem;
      top: 0.375rem;
    }
    .tb {
      width: 2.375rem;
      height: 2.375rem;
    }
    .tb.more {
      width: 2.25rem;
      height: 2.25rem;
      right: 0.3125rem;
      top: 0.3125rem;
    }
    .yn {
      gap: 0.625rem;
      bottom: 0.5rem;
    }
    .selbar {
      gap: 0.5rem;
      padding: 0.375rem 0.375rem 0.375rem 1rem;
    }
    .selbar .btn {
      height: 2.75rem;
      min-width: 2.75rem;
      border-radius: 999px;
    }
    .selbar .btn.icon {
      width: 2.75rem;
    }
    .mover .btn.icon {
      width: 2.75rem;
      height: 2.75rem;
    }
  }
  @media (hover: none) {
    .check {
      opacity: 0.85;
      transform: none;
    }
    .tb.more {
      opacity: 1;
    }
    .yn {
      opacity: 1;
      transform: none;
    }
    .tile::after {
      opacity: 0.7;
    }
    .sim {
      bottom: auto;
      top: 0.4375rem;
      left: auto;
      right: 2.375rem;
    }
  }
  @media (max-width: 760px) {
    :global(.scrim):has(.sheet) {
      padding: 0;
    }
    .sheet {
      width: 100%;
      height: 100%;
      border-radius: 0;
      padding-top: env(safe-area-inset-top);
    }
    /* Phone: who it is on the first row (with the close button), the tools on a row
       of their own under it, lined up. */
    .head {
      grid-template-columns: auto minmax(0, 1fr) auto;
      grid-template-areas:
        'av who close'
        'acts acts acts';
      column-gap: 0.75rem;
      row-gap: 0.625rem;
      padding: 0.75rem 0.5rem 0.625rem 0.875rem;
    }
    .head > .close {
      align-self: start;
    }
    .avatar {
      width: 3.25rem;
      height: 3.25rem;
    }
    .who h2 {
      font-size: var(--fs-lg);
    }
    .namefield {
      width: 100%;
    }
    .acts {
      justify-content: flex-end;
      gap: 0.5rem;
      padding-right: 0.375rem;
    }
    .nav {
      margin-right: auto;
    }
    .nav span {
      min-width: 4.5rem;
      font-weight: 600;
    }
    .mover-scrim {
      padding-top: calc(env(safe-area-inset-top) + 0.75rem);
      padding-inline: 0.5rem;
    }
    .subbar {
      padding: 0.5rem 0.75rem;
      gap: 0.5rem;
    }
    .q {
      display: none;
    }
    .body {
      padding: 0.75rem 0.75rem calc(5rem + env(safe-area-inset-bottom));
    }
    .faces {
      grid-template-columns: repeat(auto-fill, minmax(6.25rem, 1fr));
      gap: 0.375rem;
    }
    .selbar {
      bottom: calc(0.75rem + env(safe-area-inset-bottom));
      padding-left: 0.75rem;
    }
  }
</style>
