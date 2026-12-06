<script lang="ts">
  import { onMount } from 'svelte';
  import { store, LABELS, fmtSettings, fmtSize, fmtDate, cameraName } from '../lib/store.svelte';
  import type { Patch, PhotoDetail } from '../lib/api';
  import { uiCtl } from '../lib/ctl';
  import Icon from './Icon.svelte';
  import EditField from './EditField.svelte';
  import KeywordEditor from './KeywordEditor.svelte';
  import PhotoPeople from './PhotoPeople.svelte';
  import { people } from '../lib/people.svelte';
  import { bump, reduced } from '../lib/motion';
  import { flip } from 'svelte/animate';
  import { contextMenu, type MenuBuilder, type MenuEntry } from '../lib/menu.svelte';
  import * as arrange from '../lib/arrange.svelte';
  import { DEFAULT_ORDER, INFO_NAMES } from '../lib/arrange.svelte';
  import { albums } from '../lib/albums.svelte';
  import { copyText, openIn } from '../lib/openin.svelte';
  import CullInfo from './CullInfo.svelte';
  import { cull } from '../lib/cull.svelte';

  let { compact = false }: { compact?: boolean } = $props();

  let titleRef: HTMLInputElement | HTMLTextAreaElement | undefined = $state();
  let kwRef: HTMLInputElement | undefined = $state();

  onMount(() => {
    uiCtl.editTitle = () => requestAnimationFrame(() => titleRef?.focus());
    uiCtl.addKeyword = () => requestAnimationFrame(() => kwRef?.focus());
  });

  const multi = $derived(!store.loupe && store.selected.size > 1);
  const focusId = $derived(store.list.id[store.loupe ? store.current : store.cursor]);
  const d = $derived(store.detail && store.detail.id === focusId ? store.detail : null);
  const ro = $derived(!!store.status?.readonly);
  const ids = $derived(multi ? [...store.selected] : d ? [d.id] : []);

  function save(p: Patch, to: number[] = ids) {
    if (!to.length) return;
    store.patch(to, p, to.length > 1 ? `Updated ${to.length} photos` : undefined);
  }
  /** A text field's save, to the photos its editing started on (see EditField). */
  const field = (key: 'title' | 'description' | 'creator' | 'rights' | 'sublocation' | 'city' | 'state' | 'country') =>
    (v: string | null, to: number[] | undefined) => save({ [key]: v }, to);

  function filterKeyword(k: string) {
    store.filters.kw = k;
    store.persist();
    store.loupe = false;
    store.search('');
  }

  const labelFor = (c: string | null) => LABELS.find((l) => l.color === c)?.name ?? c;

  // ---- arrangement: the sections in the user's order, without the hidden ones
  // (lib/arrange). A right-click on a section, or a held touch on its title, opens a
  // menu to move or hide it, which also lists what is hidden.
  /** The sections a selection of several photos has. */
  const MULTI = new Set(['rating', 'keywords', 'location', 'text', 'credits']);
  const infoIds = $derived<string[]>(
    DEFAULT_ORDER.info.filter((id) => {
      if (multi) return MULTI.has(id);
      if (id === 'cull') return cull.on();
      if (id === 'people') return people.enabled;
      if (id === 'credits') return !compact || !!d?.creator || !!d?.rights;
      return true;
    }),
  );
  const infoShown = $derived(arrange.visible('info', infoIds));

  const item = (text: string, icon: string, run: () => void, more: Partial<Extract<MenuEntry, { kind: 'item' }>> = {}): MenuEntry => ({ kind: 'item', text, icon, run, ...more });

  function hiddenEntries(): MenuEntry[] {
    const hidden = arrange.hiddenOf('info', infoIds);
    const out: MenuEntry[] = hidden.map((id) => item(INFO_NAMES[id] ?? id, 'eye', () => arrange.show('info', id), { stay: true }));
    const tail: MenuEntry[] = [];
    if (hidden.length > 1) tail.push(item('Show all', 'eye', () => { for (const id of hidden) arrange.show('info', id); }));
    const a = store.settings.arrange?.info;
    if (a?.order?.length || a?.hidden?.length) tail.push(item('Reset the info panel', 'restore', () => arrange.reset('info'), { hint: 'Order and hidden' }));
    return [
      ...(out.length ? [{ kind: 'sep' } as MenuEntry, { kind: 'label', text: `Hidden (${out.length})` } as MenuEntry, ...out] : []),
      ...(tail.length ? [{ kind: 'sep' } as MenuEntry, ...tail] : []),
    ];
  }

  function sectionMenu(id: string): MenuEntry[] {
    return [
      { kind: 'label', text: INFO_NAMES[id] ?? id },
      item('Move up', 'arrow-up', () => arrange.move('info', infoIds, id, -1), { disabled: !arrange.canMove('info', infoIds, id, -1), stay: true }),
      item('Move down', 'arrow-down', () => arrange.move('info', infoIds, id, 1), { disabled: !arrange.canMove('info', infoIds, id, 1), stay: true }),
      item('Hide', 'eye-off', () => arrange.hide('info', id)),
      ...hiddenEntries(),
    ];
  }

  function panelMenu(): MenuEntry[] {
    const rest = hiddenEntries();
    return [
      { kind: 'label', text: 'Info panel' },
      ...(rest.length ? rest.slice(1) : [item('Nothing is hidden', 'eye', () => {}, { disabled: true }), { kind: 'label', text: 'Right-click a section to move or hide it' } as MenuEntry]),
    ];
  }

  function buildMenu(el: HTMLElement, target: HTMLElement): MenuBuilder | null {
    const key = el.dataset.el ?? '';
    if (key.startsWith('info:')) {
      const id = key.slice(5);
      return () => sectionMenu(id);
    }
    // The photo's name and folder: copy them.
    if (target.closest('.head')) {
      const det = d;
      if (!det) return null;
      return () => [
        { kind: 'label', text: det.name },
        item('Copy the file name', 'copy', () => copy(det.name, 'File name copied')),
        item('Copy the folder', 'copy', () => copy(det.folder || 'Library', 'Folder copied')),
        item('Open the folder', 'folder-open', () => store.openFolder(det.folder_id)),
      ];
    }
    return panelMenu;
  }
  async function copy(text: string, done: string) {
    if (await copyText(text)) store.toast(done, 'ok', undefined, 2000);
    else store.toast(`Couldn’t copy: ${text}`, 'error');
  }
  const coord = (v: number | null, pos: string, neg: string) => (v == null ? '' : `${Math.abs(v).toFixed(5)}° ${v >= 0 ? pos : neg}`);
</script>

<div class="panel" class:compact use:contextMenu={{ build: buildMenu, hold: '.lab, .rate-row, .row.labels' }}>
  {#if multi}
    <div class="head">
      <div class="big">{store.selected.size} photos selected</div>
      <div class="dim">Changes apply to all of them and are written to their XMP sidecars.</div>
    </div>
  {:else if !d}
    <div class="empty dim">{store.list.id.length ? 'Loading…' : 'No photo selected'}</div>
  {:else}
    <div class="head">
      <div class="big ellipsis" title={d.name}>{d.name}</div>
      <div class="row head-links">
        <button class="link ellipsis" onclick={() => store.openFolder(d.folder_id)} title="Open folder">{d.folder || 'Library'}</button>
        {#if store.visualReady()}
          <button class="link similar" onclick={() => store.findSimilar(d.id)} title="Photos that look like this one"><Icon name="sparkles" size={13} />Similar</button>
        {/if}
      </div>
    </div>
  {/if}
  {#if multi || d}
    {#each infoShown as id (id)}
      <div class="isec" data-el="info:{id}" animate:flip={{ duration: reduced() ? 0 : 260 }}>
        {#if multi}
          {@render multiSection(id)}
        {:else if d}
          {@render photoSection(id, d)}
        {/if}
      </div>
    {/each}
  {/if}
</div>

{#snippet multiSection(id: string)}
  {#if id === 'rating'}
    <section>
      <div class="lab">Rating</div>
      <div class="stars">
        {#each [1, 2, 3, 4, 5] as r}<button class="star" onclick={() => store.rate(r)}>★</button>{/each}
        <button class="btn sm ghost" onclick={() => store.rate(0)}>Clear</button>
      </div>
      <div class="lab">Label</div>
      <div class="row">
        {#each LABELS as l}<button class="lbl" onclick={() => store.label(l.color)} title={l.name}><span class="label-dot label-{l.color}"></span></button>{/each}
        <button class="btn sm ghost" onclick={() => save({ label: null })}>None</button>
      </div>
      <div class="row gap">
        <button class="btn sm" onclick={() => store.togglePick(1)}><Icon name="flag" /> Pick</button>
        <button class="btn sm" onclick={() => save({ pick: 0 })}>Unflag</button>
      </div>
    </section>
  {:else if id === 'keywords'}
    <section>
      <div class="lab">Add keywords</div>
      <KeywordEditor keywords={[]} onadd={(k) => save({ keywords_add: [k] })} onremove={() => {}} readonly={ro} bind:inputRef={kwRef} />
    </section>
  {:else if id === 'location'}
    <section>
      <button class="btn wide" onclick={() => store.openLocation()} disabled={ro}><Icon name="pin" /> Set location for {store.selected.size} photos…</button>
    </section>
  {:else if id === 'text'}
    <section class="fields">
      <EditField label="Title" value={null} placeholder="Set title for all" target={ids} onsave={field('title')} readonly={ro} />
      <EditField label="Caption" value={null} placeholder="Set caption for all" multiline target={ids} onsave={field('description')} readonly={ro} />
    </section>
  {:else if id === 'credits'}
    <section class="fields">
      <EditField label="Creator" value={null} placeholder="Set creator for all" target={ids} onsave={field('creator')} readonly={ro} />
      <EditField label="Copyright" value={null} placeholder="Set copyright for all" target={ids} onsave={field('rights')} readonly={ro} />
    </section>
  {/if}
{/snippet}

{#snippet photoSection(id: string, d: PhotoDetail)}
  {#if id === 'rating'}
    <section>
      {#key d.id}
        <div class="rate-row">
          <div class="stars">
            {#each [1, 2, 3, 4, 5] as r}
              <button class="star" class:on={d.rating >= r} style:--k={r} use:bump={d.rating >= r ? d.rating : null} onclick={() => store.rate(r)} title={`${r}`} disabled={ro}>★</button>
            {/each}
          </div>
          <button class="flagbtn" class:on={d.pick === 1} onclick={() => store.togglePick(1)} title="Pick" disabled={ro}>
            <span class="flagico" data-bump="wave-once" use:bump={d.pick === 1 || null}><Icon name="flag" fill={d.pick === 1} /></span>
          </button>
        </div>
      {/key}
      <div class="row labels">
        {#each LABELS as l}
          <button class="lbl" class:on={d.lcolor === l.color} onclick={() => store.label(l.color)} title={l.name} disabled={ro}><span class="label-dot label-{l.color}"></span></button>
        {/each}
        {#if d.label}<span class="dim small">{labelFor(d.lcolor) ?? d.label}{#if d.lcolor && d.label !== labelFor(d.lcolor)} ({d.label}){/if}</span>{/if}
      </div>
      {#if d.rating < 0}<div class="warn small">Rating: rejected (−1)</div>{/if}
    </section>
  {:else if id === 'cull'}
    <CullInfo photo={d.id} />
  {:else if id === 'text'}
    <section class="fields">
      <EditField label="Title" value={d.title} target={ids} onsave={field('title')} readonly={ro} bind:inputRef={titleRef} />
      <EditField label="Caption" value={d.description} multiline target={ids} onsave={field('description')} readonly={ro} />
    </section>
  {:else if id === 'people'}
    <section>
      <div class="lab row">
        <span class="grow">People & pets</span>
        {#if store.loupe}
          <button class="btn sm ghost" class:on={store.panels.faces} onclick={() => { store.panels.faces = !store.panels.faces; store.persist(); }} title={'Show the faces and pets on the photo' + store.keyHint('faces')}><Icon name="scan-face" /> Show</button>
        {/if}
      </div>
      <!-- d?: the snippet's props can update once more after the photo went, before the
           section unmounts. -->
      <PhotoPeople photo={d?.id ?? 0} />
    </section>
  {:else if id === 'albums'}
    <section>
      <div class="lab row">
        <span class="grow">Albums</span>
        <button class="btn sm ghost" onclick={() => albums.pick([d.id])} title={'Add to an album' + store.keyHint('albumPick')}><Icon name="album-plus" /> Add</button>
      </div>
      {#if d.albums?.length}
        <div class="row wrap gap-s">
          {#each d.albums as [aid, name] (aid)}
            <span class="chip album-chip">
              <button class="open" onclick={() => { const a = albums.byId(aid); if (a) albums.open(a); }} title="Open the album"><Icon name="album" size={12} />{name}</button>
              {#if albums.currentId === aid}
                <button onclick={() => albums.remove([d.id])} aria-label="Take out of this album" title="Take out of this album (the file stays)"><Icon name="x" size={12} /></button>
              {/if}
            </span>
          {/each}
        </div>
      {:else}
        <div class="dim small">In no album yet.</div>
      {/if}
    </section>
  {:else if id === 'keywords'}
    <section>
      <div class="lab row">
        <span class="grow">Keywords</span>
        <button class="btn sm ghost" onclick={() => (store.dialog = 'keywords')} title="Rename, merge or re-parent keywords across the library"><Icon name="tags" /> Manage</button>
      </div>
      <KeywordEditor
        keywords={d.keywords}
        hierarchical={d.hkeywords}
        onadd={(k) => save({ keywords_add: [k] })}
        onremove={(k) => save({ keywords_remove: [k] })}
        onpick={filterKeyword}
        readonly={ro}
        bind:inputRef={kwRef}
      />
    </section>
  {:else if id === 'location'}
    <section>
      <div class="lab row">
        <span class="grow">Location</span>
        {#if !ro}<button class="btn sm ghost" onclick={() => store.openLocation([d.id])}><Icon name="pin" /> {d.lat != null ? 'Change' : 'Set on map'}</button>{/if}
      </div>
      {#if d.lat != null && d.lon != null}
        <div class="kv tnum">
          <a href={`https://www.openstreetmap.org/?mlat=${d.lat}&mlon=${d.lon}#map=15/${d.lat}/${d.lon}`} target="_blank" rel="noreferrer noopener">
            {coord(d.lat, 'N', 'S')}, {coord(d.lon, 'E', 'W')}
          </a>
          {#if d.alt != null}<span class="dim"> · {Math.round(d.alt)} m</span>{/if}
        </div>
      {:else}
        <div class="dim small">No GPS position</div>
      {/if}
      <div class="grid2">
        <EditField label="Place" value={d.sublocation} target={ids} onsave={field('sublocation')} readonly={ro} />
        <EditField label="City" value={d.city} target={ids} onsave={field('city')} readonly={ro} />
        <EditField label="State / Province" value={d.state} target={ids} onsave={field('state')} readonly={ro} />
        <EditField label="Country" value={d.country} target={ids} onsave={field('country')} readonly={ro} />
      </div>
    </section>
  {:else if id === 'capture'}
    <section>
      <div class="lab">Capture</div>
      <dl>
        {#if d.taken_str}<dt>Date</dt><dd>{fmtDate(d.taken_str)}</dd>{/if}
        {#if d.model || d.make}<dt>Camera</dt><dd>{cameraName(d.make, d.model)}</dd>{/if}
        {#if d.lens}<dt>Lens</dt><dd>{d.lens}</dd>{/if}
        {#if d.exposure || d.fnum || d.iso}
          <dt>Exposure</dt>
          <dd class="tnum">{fmtSettings(d, false)}</dd>
        {/if}
        {#if d.focal}<dt>Focal length</dt><dd>{Math.round(d.focal)} mm</dd>{/if}
      </dl>
    </section>
  {:else if id === 'file'}
    <section>
      <div class="lab">File</div>
      <dl>
        <dt>Size</dt><dd class="tnum">{d.width && d.height ? `${d.width} × ${d.height} · ` : ''}{fmtSize(d.size)}</dd>
        <dt>Sidecar</dt>
        <dd>{#if d.sidecar}<span title="XMP sidecar next to the photo">{d.sidecar}</span>{:else}<span class="dim">none yet (created on first edit)</span>{/if}</dd>
        {#if d.files.length > 1}<dt>Files</dt><dd class="files">{d.files.join(', ')}</dd>{/if}
        {#if d.orientation !== 1}<dt>Orientation</dt><dd>EXIF {d.orientation}</dd>{/if}
      </dl>
      {#if d.error}<div class="warn small">Metadata: {d.error}</div>{/if}
      {#if openIn.canCopy()}
        <div class="open-row">
          {#if openIn.ready() && openIn.editor()}
            <button class="btn sm" onclick={() => openIn.open(undefined, [d.id])} title={`Open the original in ${openIn.editor()}` + store.keyHint('editIn')}><Icon name="external-link" /><span class="ellipsis">{openIn.editor()}</span></button>
            <button class="btn sm" onclick={() => openIn.reveal([d.id])} title={'Show in Finder' + store.keyHint('revealFile')}><Icon name="folder-open" />Finder</button>
          {/if}
          <button class="btn sm" onclick={() => openIn.copy([d.id])} title="Copy the path on this computer"><Icon name="copy" />Path</button>
        </div>
      {/if}
    </section>
  {:else if id === 'credits'}
    <section class="fields">
      <EditField label="Creator" value={d.creator} target={ids} onsave={field('creator')} readonly={ro} />
      <EditField label="Copyright" value={d.rights} target={ids} onsave={field('rights')} readonly={ro} />
    </section>
  {/if}
{/snippet}

<style>
  .open-row {
    display: flex;
    flex-wrap: wrap;
    gap: 0.375rem;
    margin-top: 0.625rem;
  }
  .open-row .btn {
    min-width: 0;
    max-width: 100%;
  }
  .panel {
    padding: 0.875rem 1rem 2rem;
    display: flex;
    flex-direction: column;
    gap: 1rem;
  }
  .head {
    display: flex;
    flex-direction: column;
    gap: 0.125rem;
    min-width: 0;
  }
  .big {
    font-weight: 700;
    font-size: 1rem;
  }
  .link {
    border: 0;
    background: none;
    padding: 0;
    color: var(--accent);
    cursor: pointer;
    text-align: left;
    font-size: var(--fs-sm);
  }
  section {
    display: flex;
    flex-direction: column;
    gap: 0.5rem;
  }
  /* The sections, in the user's order (an empty one, culling still loading, takes no room). */
  .isec + .isec {
    border-top: 1px solid var(--border);
    padding-top: 0.875rem;
  }
  .isec:empty {
    display: none;
  }
  /* A section a context menu is about: outlined just outside its content. */
  .isec:global(.menu-target) {
    outline-offset: 0.3125rem;
  }
  .lab {
    font-size: var(--fs-xs);
    color: var(--text-3);
    font-weight: 650;
    letter-spacing: 0.06em;
    text-transform: uppercase;
  }
  .lab.row {
    min-height: 1.75rem;
  }
  .rate-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
  }
  .stars {
    display: flex;
    align-items: center;
  }
  .star {
    border: 0;
    background: none;
    color: color-mix(in srgb, var(--text) 16%, transparent);
    font-size: 1.5rem;
    line-height: 1;
    cursor: pointer;
    padding: 0 0.125rem;
    transition:
      color var(--dur-fast),
      transform var(--dur-fast) var(--ease-out),
      text-shadow var(--dur);
  }
  .star:active:not(:disabled) {
    transform: scale(0.84);
  }
  .star.on {
    color: var(--star);
    text-shadow: 0 0 16px rgba(255, 201, 77, 0.3);
  }
  .star:global(.pop-once) {
    animation-delay: calc((var(--k, 1) - 1) * 38ms);
    animation-fill-mode: both;
  }
  /* Hover previews the rating: fill up to the hovered star, overriding the set rating. */
  @media (hover: hover) {
    .stars:has(.star:hover:not(:disabled)) .star {
      color: color-mix(in srgb, var(--text) 16%, transparent);
      text-shadow: none;
    }
    .stars:has(.star:hover:not(:disabled)) .star:hover,
    .stars:has(.star:hover:not(:disabled)) .star:has(~ .star:hover) {
      color: #ffd97a;
    }
  }
  .flagbtn {
    border: 1px solid var(--border-strong);
    background: none;
    color: var(--text-3);
    width: 2.25rem;
    height: 2.25rem;
    border-radius: var(--r);
    display: grid;
    place-items: center;
    cursor: pointer;
    transition:
      color var(--dur-fast),
      background-color var(--dur-fast),
      border-color var(--dur-fast),
      transform var(--dur-fast) var(--ease-out);
  }
  .flagbtn:hover:not(:disabled) {
    color: var(--text);
    background: var(--surface-2);
  }
  .flagbtn:active:not(:disabled) {
    transform: scale(0.92);
  }
  .flagbtn.on {
    color: var(--pick);
    border-color: color-mix(in srgb, var(--pick) 55%, transparent);
    background: color-mix(in srgb, var(--pick) 12%, transparent);
  }
  .flagico {
    display: inline-flex;
  }
  .labels {
    gap: 0.375rem;
  }
  .lbl {
    width: 1.75rem;
    height: 1.75rem;
    border-radius: 50%;
    border: 0;
    box-shadow: inset 0 0 0 1px var(--border-strong);
    background: none;
    display: grid;
    place-items: center;
    cursor: pointer;
    transition:
      box-shadow var(--dur),
      transform var(--dur-fast) var(--ease-out);
  }
  .lbl:hover:not(:disabled) {
    transform: scale(1.08);
  }
  .lbl.on {
    box-shadow:
      inset 0 0 0 1px var(--accent),
      0 0 0 2px var(--accent);
  }
  .wrap {
    flex-wrap: wrap;
  }
  .head-links {
    justify-content: space-between;
    gap: 0.75rem;
  }
  .link.similar {
    flex: none;
    display: inline-flex;
    align-items: center;
    gap: 0.25rem;
    color: #b07cff;
    font-weight: 600;
  }
  .link.similar:hover {
    color: #c99bff;
  }
  .gap-s {
    gap: 0.375rem;
  }
  .album-chip .open {
    display: inline-flex;
    align-items: center;
    gap: 0.3125rem;
    border: 0;
    background: none;
    color: inherit;
    font: inherit;
    padding: 0;
    cursor: pointer;
  }
  .album-chip .open :global(svg) {
    color: var(--accent);
  }
  .album-chip .open:hover {
    color: var(--accent);
  }
  .fields {
    gap: 0.625rem;
  }
  .grid2 {
    display: grid;
    grid-template-columns: 1fr 1fr;
    gap: 0.5rem;
  }
  dl {
    display: grid;
    grid-template-columns: 6.5rem 1fr;
    gap: 0.375rem 0.75rem;
    margin: 0;
  }
  dt {
    color: var(--text-3);
  }
  dd {
    margin: 0;
    min-width: 0;
    overflow-wrap: anywhere;
  }
  .files {
    font-size: var(--fs-sm);
  }
  .kv a {
    color: var(--accent);
    text-decoration: none;
  }
  .small {
    font-size: var(--fs-sm);
  }
  .warn {
    color: var(--critical);
  }
  .gap {
    gap: 0.5rem;
  }
  .wide {
    width: 100%;
  }
  .empty {
    padding: 2rem 0;
    text-align: center;
  }
</style>
