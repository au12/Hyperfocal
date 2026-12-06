<script lang="ts">
  // What can be said about one face or animal (or several selected ones): who it is (or
  // is not), corrections of the detectors (not a face; a dog or a cat taken for a face),
  // its box, and its subject’s profile photo. Opens from a right-click, a held touch or a
  // ⋯ button, over everything (it lives in <body>, so a scrolling panel or a tile's
  // rounded corners never clip it). On a phone it opens as a sheet from the bottom, with big rows.
  import { onMount } from 'svelte';
  import type { Detection } from '../lib/api';
  import { kindWord, people } from '../lib/people.svelte';
  import { store } from '../lib/store.svelte';
  import { portal } from '../lib/portal';
  import Icon from './Icon.svelte';

  let {
    det,
    dets = [],
    who,
    at,
    anchor = null,
    showAll = true,
    onname,
    onopen,
    onedit,
    onleave,
    onclose,
  }: {
    det: Detection;
    /** The selected ones, when the menu was opened on one of several selected: the
     * actions are for all of them. */
    dets?: Detection[];
    /** Who it is said (or suggested) to be: its person, pet or unnamed group. */
    who: { id: number; name: string | null; cover?: number | null } | null;
    /** Where to open (viewport px): under this rectangle, or at a point (w = h = 0). */
    at: { x: number; y: number; w: number; h: number };
    /** The button that opened it (a click on it closes the menu, not reopens it). */
    anchor?: HTMLElement | null;
    /** Offer "All photos of …" (not in the person's own sheet). */
    showAll?: boolean;
    /** Name it (or name someone else): the host shows its name field. */
    onname?: () => void;
    /** Open the photo it is in. */
    onopen?: () => void;
    /** Adjust or delete its box (on the photo). */
    onedit?: () => void;
    /** An action is about to take them out of `who` (`confirm`: they become confirmed),
     * so a host listing who's faces can drop them at once instead of waiting for the
     * reload. */
    onleave?: (how: 'gone' | 'confirm', ids: number[]) => void;
    onclose: () => void;
  } = $props();

  let el: HTMLDivElement | undefined = $state();
  let pos = $state<{ left: number; top: number; up: boolean } | null>(null);

  /** What the actions are for: the selection, or this one. */
  const all = $derived(dets.length > 1 ? dets : [det]);
  const ids = $derived(all.map((d) => d.id));
  const n = $derived(all.length);
  const many = $derived(n > 1);
  const face = $derived(all.every((d) => d.kind === 'face'));
  const name = $derived(who?.name ?? null);
  const sugg = $derived(name ? all.filter((d) => d.state === 0) : []);
  const what = $derived(kindWord(det.kind));
  /** Animals you made out of faces (only those can change species or be faces again). */
  const fixed = $derived(all.filter((d) => d.kind !== 'face' && d.fixed));
  const isCover = $derived(!!who && who.cover === det.id);
  /** A phone: a sheet from the bottom rather than a popover. */
  const sheet = $derived(store.mobile);

  onMount(() => {
    if (el && !sheet) {
      const r = el.getBoundingClientRect();
      const vw = window.innerWidth;
      const vh = window.innerHeight;
      // Under the anchor, its right edges lined up (a ⋯ button sits at the right).
      let left = at.w ? at.x + at.w - r.width : at.x;
      left = Math.max(8, Math.min(left, vw - r.width - 8));
      let top = at.y + at.h + 6;
      let up = false;
      if (top + r.height > vh - 8 && at.y - r.height - 6 >= 8) {
        top = at.y - r.height - 6;
        up = true;
      }
      top = Math.max(8, Math.min(top, vh - r.height - 8));
      pos = { left, top, up };
    }
    const outside = (e: Event) => {
      const t = e.target as Node;
      if (el?.contains(t) || anchor?.contains(t)) return;
      // The sheet's backdrop closes it (on its click, so the press does not reach what
      // is under it).
      if (sheet) return;
      onclose();
    };
    const key = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        e.stopPropagation();
        onclose();
      }
    };
    const away = () => {
      if (!sheet) onclose();
    };
    window.addEventListener('pointerdown', outside, true);
    window.addEventListener('keydown', key, true);
    window.addEventListener('resize', away);
    window.addEventListener('wheel', away, { passive: true });
    return () => {
      window.removeEventListener('pointerdown', outside, true);
      window.removeEventListener('keydown', key, true);
      window.removeEventListener('resize', away);
      window.removeEventListener('wheel', away);
    };
  });

  /** Do it, then close (closing lets go of the detection these props come from). */
  function run(f: () => unknown) {
    f();
    onclose();
  }

  function leave(how: 'gone' | 'confirm', which = ids) {
    onleave?.(how, which);
  }
</script>

<div class="portal" use:portal>
<!-- One root, moved to <body> as a whole: lib/portal.ts says why it must be one. -->
{#if sheet}
  <div class="backdrop" role="presentation" onclick={onclose} oncontextmenu={(e) => e.preventDefault()}></div>
{/if}
<div
  bind:this={el}
  class="pop detmenu"
  class:sheet
  class:up={pos?.up}
  role="menu"
  tabindex="-1"
  style:left={sheet ? null : `${pos?.left ?? 0}px`}
  style:top={sheet ? null : `${pos?.top ?? 0}px`}
  style:visibility={pos || sheet ? 'visible' : 'hidden'}
  oncontextmenu={(e) => e.preventDefault()}
>
  {#if sheet}
    <div class="grip" aria-hidden="true"></div>
    {#if many}<div class="head">{n.toLocaleString()} selected</div>{/if}
  {:else if many}
    <div class="menu-label">{n.toLocaleString()} selected</div>
  {/if}
  {#if sugg.length}
    <button class="menu-item yes" role="menuitem" onclick={() => run(() => { const s = sugg.map((d) => d.id); leave('confirm', s); people.confirm({ ids: s }); })}>
      <Icon name="check" />{many ? `Yes, ${sugg.length === n ? 'all' : sugg.length.toLocaleString()} ${sugg.length === 1 ? 'is' : 'are'} ${name}` : `Yes, it’s ${name}`}
    </button>
  {/if}
  {#if name}
    <button class="menu-item" role="menuitem" onclick={() => run(() => { leave('gone'); people.reject(ids, `Not ${name}`); })}><Icon name="user-x" />Not {name}</button>
  {:else if who}
    <button class="menu-item" role="menuitem" onclick={() => run(() => { leave('gone'); people.reject(ids, 'Out of the group'); })}><Icon name="user-x" />Not in this group</button>
  {/if}
  {#if onname}
    <button class="menu-item" role="menuitem" onclick={() => run(onname)}>
      <Icon name={name ? 'users' : 'edit'} />{name ? (face ? 'Someone else…' : 'Another pet…') : face ? (many ? 'Name these people…' : 'Name this person…') : many ? 'Name this pet…' : `Name this ${what}…`}
    </button>
  {/if}
  {#if name && who && showAll}
    <button class="menu-item" role="menuitem" onclick={() => run(() => { store.loupe = false; people.open = null; store.showSubject(who.id, name, det.kind === 'face' ? 'person' : det.kind); })}><Icon name="grid" />All photos of {name}</button>
  {/if}
  {#if !many && who && det.state !== 3}
    {#if isCover}
      <button class="menu-item" role="menuitem" onclick={() => run(() => people.setCover(who, null))}><Icon name="circle-user" />Back to the automatic photo</button>
    {:else}
      <button class="menu-item" role="menuitem" onclick={() => run(() => people.setCover(who, det.id))}><Icon name="circle-user" />Use as {name ? `${name}’s` : 'the group’s'} profile photo</button>
    {/if}
  {/if}
  {#if onopen && !many}
    <button class="menu-item" role="menuitem" onclick={() => run(onopen)}><Icon name="image" />Open the photo</button>
  {/if}
  {#if onedit && !many}
    <button class="menu-item" role="menuitem" onclick={() => run(onedit)}><Icon name="square-dashed" />Adjust or delete the box…</button>
  {/if}
  <div class="menu-sep"></div>
  <div class="menu-label">{many ? 'Wrong detections?' : 'Wrong detection?'}</div>
  {#if face}
    <button class="menu-item" role="menuitem" onclick={() => run(() => { leave('gone'); people.setKind(ids, 'dog'); })}><Icon name="dog" />{many ? 'They’re dogs' : 'It’s a dog'}</button>
    <button class="menu-item" role="menuitem" onclick={() => run(() => { leave('gone'); people.setKind(ids, 'cat'); })}><Icon name="cat" />{many ? 'They’re cats' : 'It’s a cat'}</button>
    <button class="menu-item warn" role="menuitem" onclick={() => run(() => { leave('gone'); people.notDetected(ids, 'face'); })}><Icon name="face-off" />{many ? 'Not faces' : 'Not a face'}</button>
  {:else}
    {#if fixed.length && fixed.length === n}
      {@const other = det.kind === 'dog' ? 'cat' : 'dog'}
      <button class="menu-item" role="menuitem" onclick={() => run(() => people.setKind(ids, other))}>
        <Icon name={other} />{many ? `They’re ${other}s` : `It’s a ${other}`}
      </button>
      <button class="menu-item" role="menuitem" onclick={() => run(() => { leave('gone'); people.setKind(ids, 'face'); })}><Icon name="scan-face" />{many ? 'Faces after all' : 'It’s a face after all'}</button>
    {/if}
    <button class="menu-item warn" role="menuitem" onclick={() => run(() => { leave('gone'); people.notDetected(ids, det.kind); })}><Icon name="ban" />{many ? 'Not dogs or cats' : 'Not a dog or cat'}</button>
  {/if}
  {#if sheet}
    <button class="menu-item cancel" onclick={onclose}>Cancel</button>
  {/if}
</div>
</div>

<style>
  .detmenu {
    position: fixed;
    z-index: 120;
    width: max-content;
    min-width: 13.5rem;
    max-width: min(19rem, calc(100vw - 1rem));
    transform-origin: top right;
  }
  .detmenu.up {
    transform-origin: bottom right;
  }
  .menu-item {
    white-space: nowrap;
  }
  .yes :global(svg) {
    color: var(--positive);
  }
  .warn,
  .warn :global(svg) {
    color: var(--negative);
  }
  .warn:hover {
    background: color-mix(in srgb, var(--negative) 12%, transparent);
  }
  .menu-label {
    padding-top: 0.25rem;
  }
  .backdrop {
    position: fixed;
    inset: 0;
    z-index: 119;
    background: rgba(0, 0, 0, 0.45);
    animation: fade-in var(--dur) var(--ease-out);
  }
  @keyframes fade-in {
    from {
      opacity: 0;
    }
  }
  /* A phone: a sheet from the bottom, rows a thumb can hit. */
  .detmenu.sheet {
    left: 0;
    right: 0;
    bottom: 0;
    top: auto;
    width: auto;
    max-width: none;
    max-height: 85vh;
    overflow: auto;
    border-radius: 1.125rem 1.125rem 0 0;
    padding: 0.375rem 0.5rem calc(0.5rem + env(safe-area-inset-bottom));
    transform-origin: bottom center;
    animation: sheet-in 0.24s var(--ease-out);
  }
  @keyframes sheet-in {
    from {
      transform: translateY(40%);
      opacity: 0;
    }
  }
  .grip {
    width: 2.25rem;
    height: 0.3125rem;
    border-radius: 999px;
    background: var(--border-strong);
    margin: 0.25rem auto 0.5rem;
  }
  .head {
    padding: 0.25rem 0.75rem 0.5rem;
    font-weight: 650;
    color: var(--text-2);
  }
  .sheet .menu-item {
    min-height: 3rem;
    padding: 0 0.875rem;
    gap: 0.875rem;
    font-size: var(--fs-lg, 1rem);
    border-radius: var(--r);
    white-space: normal;
  }
  .sheet .menu-item :global(svg) {
    width: 1.25rem;
    height: 1.25rem;
  }
  .sheet .menu-label {
    padding: 0.625rem 0.875rem 0.375rem;
  }
  .sheet .cancel {
    justify-content: center;
    margin-top: 0.375rem;
    background: var(--surface-2);
    font-weight: 600;
  }
</style>
