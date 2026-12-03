<script lang="ts">
  // Settings → Debug → Sidecar check: reads every photo's files the way the scanner does
  // and proves that what the app shows and what Hyperfocal saved is in the sidecars, and
  // that every folder and sidecar can be written. The server does the work
  // (server/src/sidecar_check.rs); this shows its progress and findings.
  import { onMount } from 'svelte';
  import { api, urls, type SidecarCheck } from '../lib/api';
  import { store } from '../lib/store.svelte';
  import Icon from './Icon.svelte';

  let st = $state<SidecarCheck | null>(null);
  let err = $state('');
  let busy = $state(false);
  let open = $state<Record<string, boolean>>({});
  let timer: ReturnType<typeof setTimeout> | undefined;

  async function poll() {
    clearTimeout(timer);
    try {
      st = await api.sidecarCheck();
      err = '';
    } catch (e) {
      err = (e as Error).message;
    }
    if (st?.running) timer = setTimeout(poll, document.hidden ? 5000 : 1000);
  }

  onMount(() => {
    poll();
    return () => clearTimeout(timer);
  });

  async function start() {
    busy = true;
    try {
      await api.sidecarCheckStart();
      open = {};
      await poll();
    } catch (e) {
      store.toast(`Not started: ${(e as Error).message}`, 'error');
    }
    busy = false;
  }

  async function stop() {
    try {
      await api.sidecarCheckStop();
    } catch (e) {
      store.toast((e as Error).message, 'error');
    }
  }

  const n = (x: number | undefined) => (x ?? 0).toLocaleString();
  const dur = (ms: number) => {
    const s = Math.max(0, Math.round(ms / 1000));
    return s < 90 ? `${s} s` : s < 5400 ? `${Math.round(s / 60)} min` : `${(s / 3600).toFixed(1)} h`;
  };

  const p = $derived(st?.progress);
  const pct = $derived(p && p.photos_total ? Math.min(100, (100 * p.photos_done) / p.photos_total) : 0);
  const eta = $derived.by(() => {
    if (!st?.running || !p || p.photos_done < 50) return '';
    const spent = Date.now() - st.started;
    return dur((spent / p.photos_done) * (p.photos_total - p.photos_done));
  });
  const r = $derived(st?.report);
  const found = $derived(r ? (st?.kinds ?? []).filter((k) => r.counts[k.kind]) : []);
  const warns = $derived(found.filter((k) => k.severity === 'warn').reduce((a, k) => a + (r?.counts[k.kind] ?? 0), 0));
  const verdict = $derived(!r ? '' : r.errors > 0 ? 'bad' : warns > 0 ? 'warn' : 'ok');
  const v = $derived(r?.verified);
  const facts = $derived(
    v
      ? ([
          ['Ratings', v.rated],
          ['Picks', v.picked],
          ['Reject flags', v.rejected_flag],
          ['Colour labels', v.labelled],
          ['With keywords', v.keywords],
          ['With a location', v.located],
          ['With place names', v.places],
          ['Titles or captions', v.texts],
          ['Photos with named faces or pets', v.people_photos],
          ['Values Hyperfocal saved', v.saved_values],
        ] as [string, number][])
      : [],
  );
</script>

<section>
  <h4>Sidecar check</h4>
  <p class="blurb dim">
    Reads every photo's files the way the scanner does and proves that what the app shows (ratings, picks, labels, keywords, locations, titles, rotation, named faces and
    pets) is in the sidecars, that every value Hyperfocal saved is still there, and that Hyperfocal can write every folder and sidecar. Reads only; nothing is changed. Best run
    while you are not editing.
  </p>

  {#if err}
    <p class="blurb neg">{err}</p>
  {/if}

  {#if st?.running}
    <div class="bar" role="progressbar" aria-valuenow={Math.round(pct)} aria-valuemin="0" aria-valuemax="100"><div style:width="{pct}%"></div></div>
    <div class="row wrap now">
      <span class="tnum grow"
        >{n(p?.photos_done)} of {n(p?.photos_total)} photos · {n(p?.folders_done)} of {n(p?.folders_total)} folders{#if st.phase === 'second look'}{' '}· taking a second look
          at what it found{/if}{#if eta}{' '}· about {eta} left{/if}</span
      >
      <button class="btn sm" onclick={stop}><Icon name="x" />Stop</button>
    </div>
  {:else}
    <div class="row wrap">
      <button class="btn primary" onclick={start} disabled={busy}><Icon name="shield-check" />{r ? 'Check again' : 'Check the whole library'}</button>
      {#if r}<a class="btn" href={urls.sidecarReport()} download><Icon name="download" />Download findings (CSV)</a>{/if}
    </div>
  {/if}

  {#if st?.error}
    <p class="blurb neg">The check failed: {st.error}</p>
  {/if}

  {#if r && v}
    <div class="verdict {verdict}">
      <Icon name={verdict === 'ok' ? 'shield-check' : 'shield-alert'} />
      <div>
        {#if verdict === 'ok'}
          <strong>Everything is saved.</strong> Every value checked is in the photos' files, and every folder and sidecar can be written.
        {:else if verdict === 'warn'}
          <strong>Nothing lost.</strong> {n(warns)} finding{warns === 1 ? '' : 's'} worth a look below.
        {:else}
          <strong>{n(r.errors)} problem{r.errors === 1 ? '' : 's'}</strong> with what is saved or can be saved. Details below.
        {/if}
        <div class="dim sub">
          {n(v.photos)} photos, {n(v.sidecars)} sidecars, {n(v.folders)} folders{#if st?.finished && st.started}{' '}in {dur(st.finished - st.started)}{/if}{#if r.cancelled}{' '}·
            <span class="neg">stopped early: not the whole library</span>{/if}
        </div>
      </div>
    </div>

    <dl class="facts">
      {#each facts as [label, x]}
        <dt>{label}</dt>
        <dd class="tnum">{n(x)}{#if label.startsWith('Photos with named') && v.people_names}{' '}<span class="dim">({n(v.people_names)} names)</span>{/if}</dd>
      {/each}
    </dl>

    {#if found.length}
      <ul class="kinds">
        {#each found as k}
          {@const ex = r.examples[k.kind] ?? []}
          <li>
            <button class="kind" onclick={() => (open[k.kind] = !open[k.kind])} aria-expanded={!!open[k.kind]}>
              <span class="dot {k.severity}"></span>
              <span class="grow">{k.label}</span>
              <span class="tnum cnt">{n(r.counts[k.kind])}</span>
              <Icon name={open[k.kind] ? 'chevron-up' : 'chevron-down'} />
            </button>
            {#if open[k.kind]}
              <ul class="ex">
                {#each ex as i}
                  <li><span class="path">{i.path}</span> <span class="dim">{i.detail}</span></li>
                {/each}
                {#if r.counts[k.kind] > ex.length}
                  <li class="dim">and {n(r.counts[k.kind] - ex.length)} more in the CSV</li>
                {/if}
              </ul>
            {/if}
          </li>
        {/each}
      </ul>
    {/if}

    {#if r.folders.length}
      <h5>Folders with the most problems</h5>
      <ul class="folders">
        {#each r.folders as f}
          <li><span class="path grow">{f.path || '(library root)'}</span><span class="tnum">{n(f.n)}</span></li>
        {/each}
      </ul>
    {/if}

    {#if r.notes.length || r.dropped}
      <ul class="notes dim">
        {#each r.notes as note}<li>{note}</li>{/each}
        {#if r.dropped}<li>{n(r.dropped)} more findings were counted but not kept.</li>{/if}
      </ul>
    {/if}
  {/if}
</section>

<style>
  h4 {
    margin: 0;
    font-size: var(--fs);
    font-weight: 650;
  }
  h5 {
    margin: 0.75rem 0 0.25rem;
    font-size: var(--fs-sm);
    font-weight: 600;
    color: var(--text-2);
  }
  .blurb {
    margin: 0.125rem 0 0.5rem;
    font-size: var(--fs-sm);
  }
  .neg {
    color: var(--negative);
  }
  .wrap {
    flex-wrap: wrap;
  }
  .grow {
    flex: 1;
    min-width: 0;
  }
  a.btn {
    text-decoration: none;
  }
  .bar {
    height: 0.3125rem;
    border-radius: 0.25rem;
    background: var(--surface-3);
    overflow: hidden;
    margin: 0.25rem 0 0.5rem;
  }
  .bar > div {
    height: 100%;
    background: var(--accent-strong);
    transition: width 0.4s;
  }
  .now {
    font-size: var(--fs-sm);
    color: var(--text-2);
    align-items: center;
  }
  .verdict {
    display: flex;
    gap: 0.625rem;
    align-items: flex-start;
    margin: 0.75rem 0;
    padding: 0.625rem 0.75rem;
    border-radius: 0.5rem;
    font-size: var(--fs-sm);
    border: 1px solid var(--border-strong);
  }
  .verdict :global(svg) {
    flex: none;
    width: 1.25rem;
    height: 1.25rem;
    margin-top: 0.0625rem;
  }
  .verdict.ok {
    border-color: color-mix(in srgb, var(--positive) 45%, transparent);
    background: color-mix(in srgb, var(--positive) 10%, transparent);
  }
  .verdict.ok :global(svg) {
    color: var(--positive);
  }
  .verdict.warn {
    border-color: color-mix(in srgb, var(--label-yellow) 45%, transparent);
    background: color-mix(in srgb, var(--label-yellow) 10%, transparent);
  }
  .verdict.warn :global(svg) {
    color: var(--label-yellow);
  }
  .verdict.bad {
    border-color: color-mix(in srgb, var(--negative) 45%, transparent);
    background: color-mix(in srgb, var(--negative) 10%, transparent);
  }
  .verdict.bad :global(svg) {
    color: var(--negative);
  }
  .sub {
    margin-top: 0.125rem;
  }
  .facts {
    display: grid;
    grid-template-columns: 1fr auto 1fr auto;
    gap: 0.25rem 1rem;
    margin: 0 0 0.75rem;
    font-size: var(--fs-sm);
  }
  .facts dt {
    color: var(--text-3);
  }
  .facts dd {
    margin: 0;
    text-align: right;
  }
  .kinds,
  .ex,
  .folders,
  .notes {
    list-style: none;
    margin: 0;
    padding: 0;
    font-size: var(--fs-sm);
  }
  .kinds > li + li {
    border-top: 1px solid var(--border);
  }
  .kind {
    all: unset;
    box-sizing: border-box;
    display: flex;
    align-items: center;
    gap: 0.5rem;
    width: 100%;
    padding: 0.4375rem 0.25rem;
    cursor: pointer;
    border-radius: 0.25rem;
  }
  .kind:hover {
    background: var(--surface-2);
  }
  .kind:focus-visible {
    outline: 2px solid var(--accent);
  }
  .kind :global(svg) {
    width: 0.875rem;
    height: 0.875rem;
    color: var(--text-3);
  }
  .cnt {
    font-weight: 600;
  }
  .dot {
    flex: none;
    width: 0.5rem;
    height: 0.5rem;
    border-radius: 50%;
    background: var(--text-3);
  }
  .dot.error {
    background: var(--negative);
  }
  .dot.warn {
    background: var(--label-yellow);
  }
  .ex {
    display: flex;
    flex-direction: column;
    gap: 0.375rem;
    padding: 0.25rem 0.25rem 0.625rem 1.25rem;
    max-height: 20rem;
    overflow: auto;
  }
  .ex li {
    overflow-wrap: anywhere;
  }
  .path {
    font-family: var(--mono);
    font-size: var(--fs-xs);
  }
  .folders li {
    display: flex;
    gap: 1rem;
    padding: 0.125rem 0;
  }
  .folders .path {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .notes {
    margin-top: 0.75rem;
    display: flex;
    flex-direction: column;
    gap: 0.25rem;
    font-size: var(--fs-xs);
  }
  @media (max-width: 760px) {
    .facts {
      grid-template-columns: 1fr auto;
    }
  }
</style>
