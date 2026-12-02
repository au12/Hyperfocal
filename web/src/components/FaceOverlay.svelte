<script lang="ts">
  import { onMount, untrack } from 'svelte';
  import type { DetKind, Detection, PhotoPeople } from '../lib/api';
  import { people, unknownLabel } from '../lib/people.svelte';
  import { store } from '../lib/store.svelte';
  import DetMenu from './DetMenu.svelte';
  import Icon from './Icon.svelte';
  import NameInput from './NameInput.svelte';

  /** The faces and pets of the photo in the single view, with their names, drawn over
   * the image. `rect`: where the image is on screen (CSS px, relative to the stage).
   *
   * Editing the boxes (`people.editing`): drag across the photo to draw a face or a pet
   * the detectors missed (the AI engine looks at that part again, closer up), tap a box
   * to pick it, then drag it or its corners, or delete it. */
  let { photo, rect }: { photo: number; rect: { x: number; y: number; w: number; h: number } | null } = $props();

  type Box = [number, number, number, number];

  let data = $state<PhotoPeople | null>(null);
  let naming = $state<number | null>(null);
  let menu = $state<{ det: Detection; at: { x: number; y: number; w: number; h: number }; anchor: HTMLElement | null } | null>(null);
  let shown = -1;
  let ov = $state<HTMLDivElement>();

  /** A box being drawn, moved or resized (id null: a new one), or saved (`busy`). */
  let draft = $state<{ id: number | null; box: Box; busy?: boolean } | null>(null);
  let gesture: {
    pointer: number;
    mode: 'draw' | 'move' | 'nw' | 'ne' | 'sw' | 'se';
    id: number | null;
    start: { x: number; y: number };
    from: Box;
    moved: boolean;
  } | null = null;

  const editing = $derived(people.editing?.photo === photo);
  const selected = $derived(editing ? (people.editing?.select ?? null) : null);

  $effect(() => {
    const id = photo;
    void people.rev;
    untrack(async () => {
      if (id !== shown) {
        shown = id;
        data = null;
        naming = null;
        menu = null;
        draft = null;
        gesture = null;
        // Editing is for one photo: moving on ends it.
        if (people.editing && people.editing.photo !== id) people.editing = null;
      } else if (!people.affects(id)) return;
      try {
        const d = await people.photo(id);
        if (id === photo) data = d;
      } catch {
        /* not analysed or gone */
      }
    });
  });

  // Leaving the single view (or turning the faces off) ends editing.
  onMount(() => () => {
    if (people.editing?.photo === shown) people.editing = null;
  });

  const dets = $derived((data?.detections ?? []).filter((d) => !d.who?.hidden));
  /** A detection marked "not a face", shown while its row in the info panel is pointed at. */
  const ghost = $derived((data?.ignored_list ?? []).find((d) => d.id === people.hover) ?? null);
  const sel = $derived(selected != null ? (dets.find((d) => d.id === selected) ?? null) : null);

  function name(d: Detection, p: { subject?: number; name: string }) {
    naming = null;
    people.assign([d.id], p.subject != null ? { subject: p.subject } : { name: p.name }, p.name);
  }

  function openMenu(d: Detection, e: MouseEvent) {
    e.preventDefault();
    e.stopPropagation();
    if (menu?.det.id === d.id) {
      menu = null;
      return;
    }
    const el = e.type === 'contextmenu' ? null : (e.currentTarget as HTMLElement);
    const r = el?.getBoundingClientRect();
    menu = { det: d, at: r ? { x: r.left, y: r.top, w: r.width, h: r.height } : { x: e.clientX, y: e.clientY, w: 0, h: 0 }, anchor: el };
  }

  const enter = (d: Detection) => (people.hover = d.id);
  const leave = (d: Detection) => {
    if (people.hover === d.id) people.hover = null;
  };

  // ------------------------------------------------------------------ editing

  function startEdit(select: number | null = null) {
    menu = null;
    naming = null;
    people.editing = { photo, select };
  }

  function stopEdit() {
    draft = null;
    gesture = null;
    people.editing = null;
  }

  function pick(id: number | null) {
    if (people.editing) people.editing = { photo, select: id };
  }

  /** A point of the image (0..1), from the pointer. */
  function at(e: PointerEvent): { x: number; y: number } {
    const r = ov!.getBoundingClientRect();
    return { x: Math.min(1, Math.max(0, (e.clientX - r.left) / r.width)), y: Math.min(1, Math.max(0, (e.clientY - r.top) / r.height)) };
  }

  const boxOf = (d: Detection): Box => (draft && draft.id === d.id ? draft.box : d.box);

  function down(e: PointerEvent, mode: NonNullable<typeof gesture>['mode'], d: Detection | null) {
    if (!editing || !ov || e.button > 0) return;
    e.preventDefault();
    e.stopPropagation();
    // A second finger (a pinch): no box from it.
    if (gesture) {
      gesture = null;
      draft = null;
      return;
    }
    if (draft?.busy) return;
    if (d && mode === 'move' && selected !== d.id) pick(d.id);
    (e.currentTarget as HTMLElement).setPointerCapture?.(e.pointerId);
    const p = at(e);
    gesture = { pointer: e.pointerId, mode, id: d?.id ?? null, start: p, from: d ? [...d.box] as Box : [p.x, p.y, 0, 0], moved: false };
  }

  function move(e: PointerEvent) {
    const g = gesture;
    if (!g || e.pointerId !== g.pointer || !rect) return;
    e.preventDefault();
    const p = at(e);
    const dx = p.x - g.start.x;
    const dy = p.y - g.start.y;
    // A tap is not a drag (a few pixels of a finger's wobble).
    if (!g.moved && Math.abs(dx * rect.w) < 5 && Math.abs(dy * rect.h) < 5) return;
    g.moved = true;
    const [x, y, w, h] = g.from;
    let b: Box;
    if (g.mode === 'draw') {
      b = [Math.min(g.start.x, p.x), Math.min(g.start.y, p.y), Math.abs(dx), Math.abs(dy)];
    } else if (g.mode === 'move') {
      b = [Math.min(1 - w, Math.max(0, x + dx)), Math.min(1 - h, Math.max(0, y + dy)), w, h];
    } else {
      // A corner: the opposite one stays.
      const left = g.mode === 'nw' || g.mode === 'sw';
      const top = g.mode === 'nw' || g.mode === 'ne';
      const ax = left ? x + w : x;
      const ay = top ? y + h : y;
      const bx = (left ? x : x + w) + dx;
      const by = (top ? y : y + h) + dy;
      b = [Math.min(ax, bx), Math.min(ay, by), Math.abs(bx - ax), Math.abs(by - ay)];
    }
    draft = { id: g.id, box: b };
  }

  async function up(e: PointerEvent) {
    const g = gesture;
    if (!g || e.pointerId !== g.pointer || !rect) return;
    gesture = null;
    const b = draft?.box;
    if (!g.moved || !b) {
      draft = null;
      // A tap on the photo puts the box down; on a box, picks it.
      if (g.mode === 'draw') pick(null);
      return;
    }
    // Too small to be anything (a slip of the finger).
    if (b[2] * rect.w < 12 || b[3] * rect.h < 12) {
      draft = null;
      return;
    }
    draft = { id: g.id, box: b, busy: true };
    if (g.id == null) {
      const id = await people.addBox(photo, b, people.drawKind);
      draft = null;
      if (id != null) pick(id);
    } else {
      const id = g.id;
      // Shown where you put it until the photo's people come back.
      if (data) data = { ...data, detections: data.detections.map((d) => (d.id === id ? { ...d, box: b } : d)) };
      await people.moveBox(id, b);
      draft = null;
    }
  }

  function cancel(e: PointerEvent) {
    if (gesture && e.pointerId === gesture.pointer) {
      gesture = null;
      if (!draft?.busy) draft = null;
    }
  }

  function remove(d: Detection) {
    pick(null);
    if (data) data = { ...data, detections: data.detections.filter((x) => x.id !== d.id) };
    people.deleteBox(d.id);
  }

  onMount(() => {
    const onKey = (e: KeyboardEvent) => {
      if (!editing) return;
      const t = e.target as HTMLElement | null;
      if (t instanceof HTMLInputElement || t instanceof HTMLTextAreaElement || t?.isContentEditable) return;
      const handled = () => {
        e.preventDefault();
        e.stopPropagation();
      };
      if (e.key === 'Escape') {
        if (draft && !draft.busy) {
          draft = null;
          gesture = null;
        } else if (selected != null) pick(null);
        else stopEdit();
        handled();
      } else if ((e.key === 'Delete' || e.key === 'Backspace') && sel) {
        remove(sel);
        handled();
      } else if (e.key === 'Enter') {
        stopEdit();
        handled();
      }
    };
    window.addEventListener('keydown', onKey, true);
    return () => window.removeEventListener('keydown', onKey, true);
  });

  const kinds: { k: DetKind; label: string; icon: string }[] = [
    { k: 'face', label: 'Person', icon: 'user' },
    { k: 'dog', label: 'Dog', icon: 'dog' },
    { k: 'cat', label: 'Cat', icon: 'cat' },
  ];
  /** A pill under a box near the photo's side is lined up with that side of the box, so
   * it is not cut off by the screen's edge. */
  function edgeOf(x: number, w: number, room = 90): string {
    if (!rect) return '';
    const cx = (x + w / 2) * rect.w + rect.x;
    if (cx < room) return 'l';
    const stage = ov?.parentElement?.clientWidth ?? rect.x + rect.w;
    if (stage - cx < room) return 'r';
    return '';
  }
  const label = (d: Detection) => (d.who?.name ? (d.state === 1 ? d.who.name : `${d.who.name}?`) : unknownLabel(d));
</script>

{#if rect && (dets.length || ghost || editing)}
  <div
    class="ov"
    class:edit={editing}
    bind:this={ov}
    style:left={`${rect.x}px`}
    style:top={`${rect.y}px`}
    style:width={`${rect.w}px`}
    style:height={`${rect.h}px`}
    onpointermove={move}
    onpointerup={up}
    onpointercancel={cancel}
    role="presentation"
  >
    {#if editing}
      <!-- Drag on the photo: a new box. -->
      <div class="catch" onpointerdown={(e) => down(e, 'draw', null)} role="presentation"></div>
    {/if}
    {#if ghost && !editing}
      {@const [x, y, w, h] = ghost.box}
      <div class="box ghost hl" class:pet={ghost.kind !== 'face'} style:left={`${x * 100}%`} style:top={`${y * 100}%`} style:width={`${w * 100}%`} style:height={`${h * 100}%`}>
        <div class="tag" class:above={y + h > 0.92}><span class="pill ghost-pill">{ghost.kind === 'face' ? 'Not a face' : 'Not a dog or cat'}</span></div>
      </div>
    {/if}
    {#each dets as d (d.id)}
      {@const [x, y, w, h] = boxOf(d)}
      {@const who = d.who}
      {@const named = d.state === 1 && !!who?.name}
      {@const sug = d.state === 0 && !!who?.name}
      {@const px = w * rect.w}
      {@const picked = editing && selected === d.id}
      {@const edge = edgeOf(x, w)}
      <div
        class="box"
        class:named
        class:sug
        class:pet={d.kind !== 'face'}
        class:ed={editing}
        class:picked
        class:busy={draft?.id === d.id && draft.busy}
        class:hl={!editing && (people.hover === d.id || menu?.det.id === d.id || naming === d.id)}
        class:open={naming === d.id}
        style:left={`${x * 100}%`}
        style:top={`${y * 100}%`}
        style:width={`${w * 100}%`}
        style:height={`${h * 100}%`}
        onpointerdown={editing ? (e) => down(e, 'move', d) : undefined}
        role="presentation"
      >
        {#if editing}
          {#if picked}
            {#each ['nw', 'ne', 'sw', 'se'] as const as c (c)}
              <span class="handle {c}" onpointerdown={(e) => down(e, c, d)} role="presentation"><i></i></span>
            {/each}
            <div class="tag edtag {edge}" class:above={y > 0.12} class:below={y <= 0.12}>
              <span class="pill lbl">{label(d)}</span>
              <button class="round del" onpointerdown={(e) => e.stopPropagation()} onclick={() => remove(d)} title="Delete this box (Delete)" aria-label="Delete this box"><Icon name="trash" size={15} stroke={2.2} /></button>
            </div>
          {/if}
        {:else if naming === d.id}
          <div class="namer {edgeOf(x, w, 120)}" class:above={y + h > 0.9}>
            <NameInput kind={d.kind} compact onpick={(p) => name(d, p)} oncancel={() => (naming = null)} />
          </div>
        {:else if px >= 14}
          <!-- One pill per face: the name (click: everything about it), a suggestion to answer,
               or a way to name it. Small faces in a crowd get a small pill. -->
          <div
            class="tag {edge}"
            class:above={y + h > 0.92}
            class:small={px < 40}
            role="group"
            onpointerenter={() => enter(d)}
            onpointerleave={() => leave(d)}
            oncontextmenu={(e) => openMenu(d, e)}
          >
            {#if named}
              <button class="pill name" onclick={(e) => openMenu(d, e)} title="Who it is, and corrections" aria-haspopup="menu">{who?.name}</button>
            {:else if sug}
              <button class="pill sug" onclick={(e) => openMenu(d, e)} title="More" aria-haspopup="menu">{who?.name}?</button>
              <button class="round ok" onclick={() => people.confirm({ ids: [d.id] })} title={`Yes, ${who?.name}`} aria-label="Yes"><Icon name="check" size={13} stroke={2.4} /></button>
              <button class="round no" onclick={() => people.reject([d.id], `Not ${who?.name}`)} title={`Not ${who?.name}`} aria-label="No"><Icon name="x" size={13} stroke={2.4} /></button>
            {:else}
              <button class="pill add" onclick={() => (naming = d.id)} title={d.kind === 'face' ? 'Who is this?' : 'Name this pet'}>
                <Icon name="plus" size={13} stroke={2.4} />{px < 40 ? '' : 'Name'}
              </button>
              <button class="round more" onclick={(e) => openMenu(d, e)} title="More (not a face, a dog or a cat…)" aria-label="More" aria-haspopup="menu"><Icon name="more" size={14} stroke={2.2} /></button>
            {/if}
          </div>
        {/if}
      </div>
    {/each}
    {#if draft && draft.id == null}
      {@const [x, y, w, h] = draft.box}
      <div class="box ed new" class:pet={people.drawKind !== 'face'} class:busy={draft.busy} style:left={`${x * 100}%`} style:top={`${y * 100}%`} style:width={`${w * 100}%`} style:height={`${h * 100}%`}>
        {#if draft.busy}<div class="tag edtag" class:above={y > 0.12} class:below={y <= 0.12}><span class="pill lbl"><span class="spin"></span>Looking…</span></div>{/if}
      </div>
    {/if}
  </div>
{/if}

{#if rect && editing}
  <div class="editbar glass" role="toolbar" aria-label="Edit the boxes">
    <span class="hint">{store.mobile ? 'Drag on the photo to add a' : 'Drag across the photo to add a'}</span>
    <div class="kinds" role="radiogroup" aria-label="What you draw">
      {#each kinds as k (k.k)}
        <button class="kind" class:on={people.drawKind === k.k} role="radio" aria-checked={people.drawKind === k.k} onclick={() => (people.drawKind = k.k)} title={`A box you draw is a ${k.label.toLowerCase()}`}>
          <Icon name={k.icon} size={16} />{k.label}
        </button>
      {/each}
    </div>
    <button class="btn primary done" onclick={stopEdit} title="Done (Enter)"><Icon name="check" />Done</button>
  </div>
{:else if rect && !store.scrubbing && data && (data.analyzed || dets.length)}
  <button class="editfab glass" onclick={() => startEdit()} title="Draw a face or pet the detectors missed, or adjust a box" aria-label="Edit the boxes">
    <Icon name="square-dashed" size={17} />{store.mobile ? '' : 'Edit boxes'}
  </button>
{/if}

{#if menu}
  {@const m = menu}
  <DetMenu
    det={m.det}
    who={m.det.who ? { id: m.det.who.id, name: m.det.who.name } : null}
    at={m.at}
    anchor={m.anchor}
    onname={() => (naming = m.det.id)}
    onedit={() => startEdit(m.det.id)}
    onclose={() => (menu = null)}
  />
{/if}

<style>
  .ov {
    position: absolute;
    pointer-events: none;
    z-index: 2;
  }
  .ov.edit {
    pointer-events: auto;
    touch-action: none;
    cursor: crosshair;
    user-select: none;
    -webkit-user-select: none;
    -webkit-touch-callout: none;
  }
  .catch {
    position: absolute;
    inset: 0;
    background: rgba(0, 0, 0, 0.18);
  }
  .box {
    --line: rgba(255, 255, 255, 0.82);
    position: absolute;
    border: 1.5px solid var(--line);
    border-radius: 0.5rem;
    box-shadow:
      0 0 0 1px rgba(0, 0, 0, 0.35),
      inset 0 0 0 1px rgba(0, 0, 0, 0.18);
    transition:
      border-color var(--dur-fast),
      box-shadow var(--dur),
      opacity var(--dur);
  }
  .box.pet {
    border-radius: 0.875rem;
  }
  .box.named {
    --line: #9aa6ff;
    border-width: 2px;
  }
  .box.sug {
    --line: rgba(154, 166, 255, 0.95);
    border-style: dashed;
  }
  .box.ghost {
    --line: rgba(255, 120, 120, 0.95);
    border-style: dashed;
  }
  .ghost-pill {
    cursor: default;
    color: #ffd0d0;
    box-shadow: inset 0 0 0 1px rgba(255, 120, 120, 0.5);
  }
  .box.hl {
    border-width: 2px;
    box-shadow:
      0 0 0 1px rgba(0, 0, 0, 0.4),
      0 0 0 5px color-mix(in srgb, var(--line) 22%, transparent),
      0 0 28px color-mix(in srgb, var(--line) 30%, transparent);
  }
  .box.hl,
  .box.open {
    z-index: 1;
  }
  /* One face in focus (its row in the info panel, its pill, its menu): the others step back. */
  .ov:has(.box.hl) .box:not(.hl) {
    opacity: 0.38;
  }
  /* Editing: every box can be picked; the picked one has corners to drag. */
  .box.ed {
    pointer-events: auto;
    cursor: move;
    border-style: solid;
    border-radius: 0.25rem;
    background: rgba(255, 255, 255, 0.04);
  }
  .box.ed.picked {
    --line: #fff;
    z-index: 2;
    border-width: 2px;
    background: rgba(255, 255, 255, 0.08);
    box-shadow:
      0 0 0 1px rgba(0, 0, 0, 0.5),
      0 0 0 9999px rgba(0, 0, 0, 0.28);
  }
  .box.ed.new {
    --line: #fff;
    border-style: dashed;
    border-width: 2px;
    pointer-events: none;
  }
  .box.busy {
    animation: breathe 1.1s ease-in-out infinite;
  }
  @keyframes breathe {
    50% {
      opacity: 0.55;
    }
  }
  .handle {
    position: absolute;
    width: 2rem;
    height: 2rem;
    display: grid;
    place-items: center;
    pointer-events: auto;
    z-index: 1;
    touch-action: none;
  }
  .handle i {
    width: 0.875rem;
    height: 0.875rem;
    border-radius: 50%;
    background: #fff;
    box-shadow:
      0 0 0 1.5px rgba(0, 0, 0, 0.55),
      0 2px 6px rgba(0, 0, 0, 0.45);
  }
  .handle.nw {
    left: -1rem;
    top: -1rem;
    cursor: nwse-resize;
  }
  .handle.ne {
    right: -1rem;
    top: -1rem;
    cursor: nesw-resize;
  }
  .handle.sw {
    left: -1rem;
    bottom: -1rem;
    cursor: nesw-resize;
  }
  .handle.se {
    right: -1rem;
    bottom: -1rem;
    cursor: nwse-resize;
  }
  .tag,
  .namer {
    position: absolute;
    top: calc(100% + 0.375rem);
    left: 50%;
    transform: translateX(-50%);
    pointer-events: auto;
    white-space: nowrap;
  }
  .tag.above,
  .namer.above {
    top: auto;
    bottom: calc(100% + 0.375rem);
  }
  .tag.l,
  .namer.l {
    left: 0;
    transform: none;
  }
  .tag.r,
  .namer.r {
    left: auto;
    right: 0;
    transform: none;
  }
  .edtag.above {
    bottom: calc(100% + 1.125rem);
  }
  .edtag.below {
    top: calc(100% + 1.125rem);
  }
  .namer {
    width: 15rem;
  }
  .tag {
    display: flex;
    gap: 0.25rem;
    align-items: center;
    filter: drop-shadow(0 4px 12px rgba(0, 0, 0, 0.35));
  }
  .pill,
  .round {
    height: 1.75rem;
    border: 0;
    border-radius: 999px;
    background: rgba(14, 15, 19, 0.8);
    box-shadow: inset 0 0 0 1px rgba(255, 255, 255, 0.12);
    backdrop-filter: blur(10px) saturate(1.4);
    -webkit-backdrop-filter: blur(10px) saturate(1.4);
    color: #fff;
    font: inherit;
    font-size: 0.8125rem;
    font-weight: 600;
    letter-spacing: 0.005em;
    cursor: pointer;
    transition:
      background-color var(--dur-fast),
      color var(--dur-fast),
      transform var(--dur-fast) var(--ease-out);
  }
  .pill {
    display: inline-flex;
    align-items: center;
    gap: 0.25rem;
    padding: 0 0.6875rem;
    max-width: 14rem;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .pill.name {
    background: color-mix(in srgb, #6372ff 88%, transparent);
    box-shadow: inset 0 0 0 1px rgba(255, 255, 255, 0.18);
  }
  .pill.name:hover {
    background: #6f7dff;
  }
  .pill.sug {
    color: #dfe3ff;
    box-shadow: inset 0 0 0 1px rgba(154, 166, 255, 0.55);
  }
  .pill.add {
    padding: 0 0.625rem 0 0.5rem;
    color: #eceef4;
  }
  .pill.lbl {
    cursor: default;
    gap: 0.4375rem;
  }
  .pill:hover,
  .round:hover {
    background: rgba(32, 34, 42, 0.92);
  }
  .round {
    width: 1.75rem;
    display: grid;
    place-items: center;
    padding: 0;
  }
  .round.ok:hover {
    background: #2a9d63;
  }
  .round.no:hover,
  .round.del:hover {
    background: #d64545;
  }
  .round.more {
    opacity: 0.85;
  }
  .pill:active,
  .round:active {
    transform: scale(0.94);
  }
  .tag.small .pill,
  .tag.small .round {
    height: 1.375rem;
    font-size: 0.6875rem;
  }
  .tag.small .round {
    width: 1.375rem;
  }
  .tag.small .pill.add {
    padding: 0 0.3125rem;
  }
  .spin {
    width: 0.75rem;
    height: 0.75rem;
    border-radius: 50%;
    border: 2px solid rgba(255, 255, 255, 0.3);
    border-top-color: #fff;
    animation: spin 0.8s linear infinite;
  }
  @keyframes spin {
    to {
      transform: rotate(360deg);
    }
  }

  .editfab,
  .editbar {
    position: absolute;
    z-index: 4;
    bottom: 0.875rem;
  }
  .editfab {
    right: 0.875rem;
    display: inline-flex;
    align-items: center;
    gap: 0.4375rem;
    height: 2.25rem;
    padding: 0 0.875rem 0 0.75rem;
    border: 0;
    border-radius: 999px;
    color: var(--text);
    font: inherit;
    font-size: var(--fs-sm);
    font-weight: 600;
    cursor: pointer;
    box-shadow: var(--shadow-2);
  }
  .editfab:hover {
    filter: brightness(1.15);
  }
  .editbar {
    left: 50%;
    translate: -50% 0;
    display: flex;
    align-items: center;
    gap: 0.5rem;
    padding: 0.375rem 0.375rem 0.375rem 0.875rem;
    border-radius: 999px;
    box-shadow: var(--shadow-2);
    white-space: nowrap;
    max-width: calc(100% - 1rem);
  }
  .hint {
    font-size: var(--fs-sm);
    color: var(--text-2);
  }
  .kinds {
    display: flex;
    gap: 2px;
    padding: 2px;
    border-radius: 999px;
    background: var(--surface-2);
    box-shadow: inset 0 0 0 1px var(--border);
  }
  .kind {
    display: inline-flex;
    align-items: center;
    gap: 0.3125rem;
    height: 2rem;
    padding: 0 0.75rem;
    border: 0;
    border-radius: 999px;
    background: none;
    color: var(--text-2);
    font: inherit;
    font-size: var(--fs-sm);
    font-weight: 600;
    cursor: pointer;
  }
  .kind.on {
    background: var(--accent-strong);
    color: #fff;
  }
  .done {
    border-radius: 999px;
  }

  /* Touch: bigger pills and handles, a thumb can hit them. */
  @media (pointer: coarse) {
    .pill,
    .round {
      height: 2.25rem;
      font-size: 0.875rem;
    }
    .round {
      width: 2.25rem;
    }
    .tag {
      gap: 0.375rem;
    }
    .tag.small .pill,
    .tag.small .round {
      height: 1.875rem;
    }
    .tag.small .round {
      width: 1.875rem;
    }
    .handle {
      width: 2.75rem;
      height: 2.75rem;
    }
    .handle i {
      width: 1.125rem;
      height: 1.125rem;
    }
    .handle.nw {
      left: -1.375rem;
      top: -1.375rem;
    }
    .handle.ne {
      right: -1.375rem;
      top: -1.375rem;
    }
    .handle.sw {
      left: -1.375rem;
      bottom: -1.375rem;
    }
    .handle.se {
      right: -1.375rem;
      bottom: -1.375rem;
    }
    .editfab {
      height: 2.75rem;
      min-width: 2.75rem;
      padding: 0 0.875rem;
      justify-content: center;
    }
    .kind {
      height: 2.5rem;
      padding: 0 0.75rem;
    }
    .done {
      height: 2.75rem;
    }
  }
  @media (max-width: 760px) {
    .editbar {
      left: 0.5rem;
      right: 0.5rem;
      translate: none;
      max-width: none;
      flex-wrap: wrap;
      justify-content: center;
      border-radius: 1.125rem;
      padding: 0.5rem;
      row-gap: 0.375rem;
    }
    .hint {
      width: 100%;
      text-align: center;
    }
  }
</style>
