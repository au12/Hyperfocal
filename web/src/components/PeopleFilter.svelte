<script lang="ts" module>
  import type { Detection, SubjectKind } from '../lib/api';

  /** The face (or animal) and the kind of each person or pet seen here, kept while the
   * page is open: the chips show them without asking again. */
  const known = new Map<number, { cover: Detection | null; kind: SubjectKind }>();
</script>

<script lang="ts">
  // The people and pets the photos are filtered by: photos with all of them in. The list to
  // add someone from shows who is in the photos on screen (the folder, the search, the
  // other filters), most photos first, with how many; once someone is picked it shows who
  // else is in photos with them, so a pick never empties the grid.
  import { untrack } from 'svelte';
  import { store, SUBJ_MAX } from '../lib/store.svelte';
  import { api, urls, type PersonName } from '../lib/api';
  import { people } from '../lib/people.svelte';
  import Icon from './Icon.svelte';

  let { close }: { close: () => void } = $props();

  const picked = $derived(store.filters.subj ?? []);
  const full = $derived(picked.length >= SUBJ_MAX);

  let open = $state(false);
  let text = $state('');
  let list = $state.raw<PersonName[] | null>(null);
  let loading = $state(false);
  let failed = $state<string | null>(null);
  let active = $state(0);
  let input: HTMLInputElement | undefined = $state();
  /** The field has the focus: the row Enter adds is marked (not on a phone, where nothing
   * is typed until the field is tapped). */
  let typing = $state(false);
  /** Bumped when `known` changes (it is a plain map). */
  let knownRev = $state(0);

  /** What a list for these photos is asked with: the grid's query, less what only orders
   * or shapes it. */
  function listParams(): Record<string, unknown> {
    const { sort: _s, desc: _d, cull: _c, stack: _k, open: _o, ...p } = store.params();
    return p;
  }

  // Who is in the photos: asked for when the list opens, and again when the photos change
  // (a pick, another filter, the search).
  let lastKey = '';
  let ctl: AbortController | null = null;
  $effect(() => {
    if (!open) return;
    const p = listParams();
    void people.allRev;
    const key = JSON.stringify(p) + ':' + people.allRev;
    untrack(() => {
      if (key === lastKey && list) return;
      lastKey = key;
      load(p);
    });
  });

  // A list still on its way when the panel closes is not waited for.
  $effect(() => () => ctl?.abort());

  async function load(p: Record<string, unknown>) {
    ctl?.abort();
    const c = new AbortController();
    ctl = c;
    loading = true;
    failed = null;
    try {
      const r = await api.peopleIn(p, c.signal);
      if (c.signal.aborted) return;
      for (const s of r.subjects) known.set(s.id, { cover: s.cover ?? null, kind: s.kind });
      knownRev++;
      list = r.subjects;
      active = 0;
    } catch (e) {
      if ((e as Error).name !== 'AbortError') failed = (e as Error).message;
    } finally {
      if (ctl === c) loading = false;
    }
  }

  // The chips' faces: asked for once per person or pet not seen in a list yet (one picked
  // in People & pets, or before this page was opened).
  $effect(() => {
    for (const id of picked) {
      if (known.has(id)) continue;
      known.set(id, { cover: null, kind: store.subjKinds[id] ?? 'person' });
      api
        .subject(id)
        .then((s) => {
          known.set(id, { cover: s.cover, kind: s.kind });
          knownRev++;
          if (s.name) store.noteSubject(id, s.name, s.kind);
        })
        .catch(() => {});
    }
  });

  function info(id: number) {
    void knownRev;
    return known.get(id);
  }

  /** Accents and case aside: "zoe" finds Zoë. */
  const fold = (s: string) => s.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();

  /** The list as filtered by the text: names starting with it, or with a word starting
   * with it; those already picked left out. */
  const shown = $derived.by(() => {
    const all = (list ?? []).filter((s) => !picked.includes(s.id));
    const t = fold(text.trim());
    if (!t) return all;
    return all.filter((s) => {
      const n = fold(s.name);
      return n.startsWith(t) || n.includes(' ' + t);
    });
  });
  /** Rows drawn at once: a long list of names narrows as you type. */
  const ROWS = 80;

  function toggle() {
    open = !open;
    text = '';
    if (open && matchMedia('(pointer: fine)').matches) requestAnimationFrame(() => input?.focus());
  }

  function add(s: PersonName) {
    if (full) return;
    store.addSubject(s.id, s.name, s.kind);
    text = '';
    active = 0;
    if ((store.filters.subj?.length ?? 0) >= SUBJ_MAX) open = false;
  }

  function onKey(e: KeyboardEvent) {
    const n = Math.min(shown.length, ROWS);
    if (e.key === 'ArrowDown') {
      active = Math.min(n - 1, active + 1);
      e.preventDefault();
    } else if (e.key === 'ArrowUp') {
      active = Math.max(0, active - 1);
      e.preventDefault();
    } else if (e.key === 'Enter') {
      e.preventDefault();
      const s = shown[active];
      if (s) add(s);
    }
  }

  function openPeople() {
    close();
    store.openPeople();
  }

  const nobodyNamed = $derived(!!people.status && people.status.people + people.status.pets === 0);
</script>

<div class="r with">
  <span class="lab">With</span>
  <div class="ctl">
    {#each picked as id (id)}
      {@const k = info(id)}
      {@const pet = (k?.kind ?? store.subjKinds[id] ?? 'person') !== 'person'}
      {@const name = store.subjLabels[id] ?? (pet ? 'Pet' : 'Person')}
      <span class="who">
        <span class="av" class:pet>
          {#if k?.cover}<img src={urls.crop(k.cover)} alt="" draggable="false" />{:else}<Icon name={pet ? 'paw' : 'user'} size={11} />{/if}
        </span>
        <span class="ellipsis">{name}</span>
        <button onclick={() => store.removeSubject(id)} aria-label={`Remove ${name}`} title="Remove"><Icon name="x" size={11} stroke={2.4} /></button>
      </span>
    {/each}
    {#if !full}
      <button class="add" class:on={open} onclick={toggle} aria-expanded={open} title="Photos with this person or pet in them{picked.length ? ', and the ones picked' : ''}">
        <Icon name="plus" size={13} stroke={2.2} />{picked.length ? 'Add' : 'Person or pet'}
      </button>
    {/if}
  </div>
</div>
{#if picked.length > 1}
  <p class="note">{picked.length === 2 ? 'Photos with both of them' : `Photos with all ${picked.length} of them`}{full ? ` (${SUBJ_MAX} at most)` : ''}</p>
{/if}

{#if open}
  <div class="picker">
    <div class="find">
      <Icon name="search" size={14} />
      <input
        bind:this={input}
        class="field"
        bind:value={text}
        oninput={() => (active = 0)}
        onkeydown={onKey}
        onfocus={() => (typing = true)}
        onblur={() => (typing = false)}
        placeholder={picked.length ? 'Who else?' : 'Find a person or pet'}
        aria-label="Find a person or pet"
        autocomplete="off"
        spellcheck="false"
        enterkeyhint="done"
      />
      {#if loading && list}<span class="spinner"></span>{/if}
    </div>
    <div class="opts" role="listbox" aria-label="People and pets in these photos">
      {#if !list && loading}
        {#each [0, 1, 2] as i (i)}<div class="opt ghost" aria-hidden="true"><span class="av"></span><span class="bar"></span></div>{/each}
      {:else if failed}
        <p class="msg">Could not list them: {failed}</p>
      {:else if shown.length}
        {#each shown.slice(0, ROWS) as s, i (s.id)}
          <button class="opt" class:active={typing && i === active} role="option" aria-selected={typing && i === active} onmousedown={(e) => e.preventDefault()} onclick={() => add(s)} onpointerenter={(e) => e.pointerType === 'mouse' && (active = i)}>
            <span class="av" class:pet={s.kind !== 'person'}>
              {#if s.cover}<img src={urls.crop(s.cover)} alt="" loading="lazy" draggable="false" />{:else}<Icon name={s.kind === 'person' ? 'user' : 'paw'} size={13} />{/if}
            </span>
            <span class="grow ellipsis">{s.name}</span>
            <span class="n tnum" title={`In ${s.photos.toLocaleString()} of these photos`}>{s.photos.toLocaleString()}</span>
          </button>
        {/each}
        {#if shown.length > ROWS}<p class="msg">{(shown.length - ROWS).toLocaleString()} more: type a name</p>{/if}
      {:else if list}
        {#if text.trim()}
          <p class="msg">Nobody called “{text.trim()}” {picked.length ? 'in photos with them' : 'in these photos'}.</p>
        {:else if nobodyNamed}
          <p class="msg">Name people and pets in People &amp; pets, then find their photos here.</p>
          <button class="btn sm" onclick={openPeople}><Icon name="users" />People &amp; pets</button>
        {:else}
          <p class="msg">{picked.length ? 'Nobody else named in photos with them.' : 'Nobody named in these photos.'}</p>
        {/if}
      {/if}
    </div>
  </div>
{/if}

<style>
  /* A row of the filter panel: the label, then the control (as FilterPanel's). */
  .r {
    display: grid;
    grid-template-columns: 4.75rem minmax(0, 1fr);
    align-items: center;
    gap: 0.5rem;
    min-height: 2.125rem;
  }
  .lab {
    color: var(--text-2);
    font-size: var(--fs-sm);
    font-weight: 550;
  }
  .ctl {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 0.3125rem;
    min-width: 0;
    padding: 0.1875rem 0;
  }
  .who {
    display: inline-flex;
    align-items: center;
    gap: 0.3125rem;
    max-width: 100%;
    height: 1.75rem;
    padding: 0 0.1875rem 0 0.1875rem;
    border-radius: 99px;
    background: var(--accent-bg);
    box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--accent) 35%, transparent);
    color: var(--text);
    font-size: var(--fs-sm);
    font-weight: 580;
    animation: who-in var(--dur) var(--ease-spring);
  }
  @keyframes who-in {
    from {
      opacity: 0;
      transform: scale(0.85);
    }
  }
  .who > button {
    flex: none;
    display: grid;
    place-items: center;
    width: 1.25rem;
    height: 1.25rem;
    border: 0;
    border-radius: 50%;
    background: none;
    color: var(--text-3);
    cursor: pointer;
    padding: 0;
  }
  .who > button:hover {
    background: var(--surface-3);
    color: var(--text);
  }
  .av {
    flex: none;
    width: 1.375rem;
    height: 1.375rem;
    border-radius: 50%;
    overflow: hidden;
    display: grid;
    place-items: center;
    background: var(--surface-3);
    color: var(--text-3);
  }
  .av.pet {
    border-radius: 0.375rem;
  }
  .av img {
    width: 100%;
    height: 100%;
    object-fit: cover;
  }
  .add {
    display: inline-flex;
    align-items: center;
    gap: 0.3125rem;
    height: 1.75rem;
    padding: 0 0.625rem 0 0.5rem;
    border: 1px dashed var(--border-strong);
    border-radius: 99px;
    background: none;
    color: var(--text-2);
    font: inherit;
    font-size: var(--fs-sm);
    font-weight: 560;
    cursor: pointer;
    white-space: nowrap;
    transition:
      background var(--dur-fast),
      color var(--dur-fast),
      border-color var(--dur-fast);
  }
  .add:hover,
  .add.on {
    color: var(--text);
    border-style: solid;
    border-color: color-mix(in srgb, var(--accent) 60%, transparent);
    background: color-mix(in srgb, var(--accent) 12%, transparent);
  }
  .add :global(svg) {
    color: var(--accent);
  }
  .note {
    margin: -0.125rem 0 0.25rem 5.25rem;
    font-size: var(--fs-xs);
    color: var(--text-3);
  }
  .picker {
    margin: 0.25rem 0 0.375rem 5.25rem;
    border-radius: var(--r-lg);
    background: var(--surface);
    box-shadow: inset 0 0 0 1px var(--border);
    overflow: hidden;
    animation: who-in var(--dur) var(--ease-out);
  }
  .find {
    display: flex;
    align-items: center;
    gap: 0.375rem;
    padding: 0.3125rem 0.5rem 0.3125rem 0.625rem;
    border-bottom: 1px solid var(--border);
    color: var(--text-3);
  }
  .find .field {
    flex: 1;
    min-width: 0;
    height: 1.75rem;
    border: 0;
    background: none;
    padding: 0;
    font-size: var(--fs-sm);
    box-shadow: none;
  }
  .find .field:focus-visible {
    outline: none;
  }
  .find .spinner {
    width: 0.75rem;
    height: 0.75rem;
  }
  .opts {
    max-height: 13.5rem;
    overflow-y: auto;
    padding: 0.1875rem;
    overscroll-behavior: contain;
  }
  .opt {
    display: flex;
    align-items: center;
    gap: 0.5rem;
    width: 100%;
    min-height: 2.125rem;
    padding: 0.1875rem 0.5rem 0.1875rem 0.3125rem;
    border: 0;
    border-radius: var(--r);
    background: none;
    text-align: left;
    cursor: pointer;
    color: var(--text);
    font: inherit;
    font-size: var(--fs-sm);
  }
  .opt.active {
    background: var(--surface-3);
  }
  @media (hover: hover) {
    .opt:hover {
      background: var(--surface-3);
    }
  }
  .opt .av {
    width: 1.625rem;
    height: 1.625rem;
    box-shadow: 0 0 0 1px var(--border);
  }
  .opt .n {
    color: var(--text-3);
    font-size: var(--fs-xs);
  }
  .opt.ghost {
    cursor: default;
  }
  .opt.ghost .bar {
    height: 0.625rem;
    width: 45%;
    border-radius: 99px;
    background: var(--surface-3);
    animation: pulse 1.2s ease-in-out infinite alternate;
  }
  .opt.ghost .av {
    box-shadow: none;
    animation: pulse 1.2s ease-in-out infinite alternate;
  }
  @keyframes pulse {
    to {
      opacity: 0.45;
    }
  }
  .msg {
    margin: 0.375rem 0.5rem;
    font-size: var(--fs-sm);
    color: var(--text-3);
  }
  .opts .btn {
    margin: 0 0.5rem 0.5rem;
  }
  /* A phone: rows and chips a thumb can hit, and the list under the label column. */
  :global(.sheet) .r {
    min-height: 2.5rem;
  }
  :global(.sheet) .who,
  :global(.sheet) .add {
    height: 2rem;
  }
  :global(.sheet) .opt {
    min-height: 2.75rem;
    font-size: var(--fs);
  }
  :global(.sheet) .opt .av {
    width: 2rem;
    height: 2rem;
  }
  :global(.sheet) .find .field {
    height: 2.25rem;
    font-size: 1rem;
  }
  :global(.sheet) .picker,
  :global(.sheet) .note {
    margin-left: 0;
  }
  @media (prefers-reduced-motion: reduce) {
    .who,
    .picker {
      animation: none;
    }
  }
</style>
