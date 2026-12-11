<script lang="ts">
  // Settings → Open in: where this computer mounts the library, the editors to open
  // photos in, and Hyperfocal Import, the Mac app that does the opening (lib/openin).
  // Everything here is kept per browser.
  import { store } from '../lib/store.svelte';
  import { openIn, isMac, normRoot, OPENER_URL } from '../lib/openin.svelte';
  import Icon from './Icon.svelte';

  const INSTALL = 'curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac-import/get.sh | bash';
  /** Common Mac photo editors, offered while typing (any app name works). */
  const SUGGEST = ['DxO PhotoLab', 'Adobe Photoshop', 'Adobe Lightroom Classic', 'Capture One', 'Affinity Photo 2', 'Pixelmator Pro', 'Photomator', 'Luminar Neo', 'ON1 Photo RAW', 'darktable', 'Preview'];

  let root = $state(store.settings.localRoot ?? '');
  let editors = $state<string[]>([...(store.settings.editors ?? [])]);

  function saveRoot() {
    root = normRoot(root);
    store.settings.localRoot = root;
    store.persist();
  }

  function saveEditors() {
    const clean = editors.map((e) => e.trim()).filter(Boolean);
    store.settings.editors = [...new Set(clean)];
    store.persist();
  }

  function makeDefault(i: number) {
    editors = [editors[i], ...editors.filter((_, k) => k !== i)];
    saveEditors();
  }

  function remove(i: number) {
    editors = editors.filter((_, k) => k !== i);
    saveEditors();
  }

  const inputs: HTMLInputElement[] = [];
  function add() {
    editors = [...editors, ''];
    queueMicrotask(() => inputs[editors.length - 1]?.focus());
  }

  const key = $derived(store.keyHint('editIn').trim().replace(/^\(|\)$/g, ''));

  /** An example from the photo in front of the user, else a made-up one. */
  const example = $derived.by(() => {
    const id = store.targets()[0];
    const i = id != null ? store.index.get(id) : undefined;
    const f = i != null ? store.folders.get(store.list.f[i]) : undefined;
    const rel = i != null && f ? (f.path ? `${f.path}/${store.list.n[i]}` : store.list.n[i]) : '2019/Trip/IMG_1234.CR3';
    const r = normRoot(root);
    return { rel, local: r ? (r === '/' ? `/${rel}` : `${r}/${rel}`) : '' };
  });

  let copied = $state(false);
  async function copyInstall() {
    try {
      if (window.isSecureContext && navigator.clipboard) await navigator.clipboard.writeText(INSTALL);
      else throw new Error('insecure');
      copied = true;
      setTimeout(() => (copied = false), 1500);
    } catch {
      (document.getElementById('openin-install') as HTMLInputElement | null)?.select();
    }
  }
</script>

<h3>This computer</h3>
<p class="note dim">Opens a photo’s original straight from the share, the way this computer mounts it, in your editor. Kept in this browser only: each computer can mount the library somewhere else.</p>
<div class="opt stack">
  <label for="openin-root">Library folder on this computer</label>
  <div class="row">
    <input
      id="openin-root"
      class="field grow mono"
      placeholder="/Volumes/Photo/Library"
      spellcheck="false"
      autocapitalize="off"
      autocomplete="off"
      bind:value={root}
      onchange={saveRoot}
      onkeydown={(e) => e.key === 'Enter' && (e.currentTarget as HTMLInputElement).blur()}
    />
    {#if isMac}
      <button class="btn sm" onclick={() => { saveRoot(); openIn.test(); }} disabled={!normRoot(root)} title="Show this folder in Finder, through Hyperfocal Import"><Icon name="folder-open" />Test</button>
    {/if}
  </div>
  {#if example.local}
    <p class="note dim ex"><span class="mono">{example.rel}</span> opens as <span class="mono">{example.local}</span></p>
  {:else}
    <p class="note dim ex">The folder that holds the library’s top folders, as this computer sees it: on a Mac, usually under <span class="mono">/Volumes</span>.</p>
  {/if}
</div>

<h3>Editors</h3>
<p class="note dim">App names as Finder shows them (spaces and capitals don’t matter), a bundle identifier, or the path to the app. A name without a version opens the newest version installed (<i>DxO PhotoLab</i> opens <i>DxO PhotoLab 10</i>). The first is the default{key ? ` (${key})` : ''}.</p>
<datalist id="openin-apps">{#each SUGGEST as a}<option value={a}></option>{/each}</datalist>
<ul class="eds">
  {#each editors as _, i (i)}
    <li>
      <span class="lead">
        {#if i === 0}<span class="tag">Default</span>{:else}<button class="btn sm ghost" onclick={() => makeDefault(i)} title="Make it the default"><Icon name="arrow-up" />Default</button>{/if}
      </span>
      <input class="field grow" list="openin-apps" placeholder="App name" spellcheck="false" autocapitalize="off" bind:value={editors[i]} bind:this={inputs[i]} onchange={saveEditors} />
      <button class="btn sm ghost icon" onclick={() => remove(i)} title="Remove" aria-label="Remove"><Icon name="x" /></button>
    </li>
  {/each}
</ul>
<div class="row">
  <button class="btn sm" onclick={add}><Icon name="plus" />Add an editor</button>
</div>

<h3>Hyperfocal Import</h3>
{#if isMac}
  <p class="note dim">A web page can’t start an app, so a Mac app does it: Hyperfocal Import, which also files a card’s photos in the library. Install it once on each Mac, in Terminal:</p>
  <div class="row">
    <input id="openin-install" class="field grow mono small" readonly value={INSTALL} onfocus={(e) => (e.currentTarget as HTMLInputElement).select()} />
    <button class="btn sm" onclick={copyInstall}><Icon name={copied ? 'check' : 'copy'} />{copied ? 'Copied' : 'Copy'}</button>
  </div>
  <p class="note dim">The first time, the browser asks to open Hyperfocal Import (in Chrome, tick <i>Always allow</i>), and the app asks you to allow this folder and each editor. It only opens image files, only inside folders you allowed, and works without opening a window. It takes over from Hyperfocal Opener, which the same line replaces. <a href={OPENER_URL} target="_blank" rel="noopener">More about Open in</a></p>
{:else}
  <p class="note dim">Opening in an editor needs Hyperfocal Import, a Mac app. On other computers, <i>Copy path</i> (in the selection’s menu and the info panel) gives the photo’s path for this folder. <a href={OPENER_URL} target="_blank" rel="noopener">More about Open in</a></p>
{/if}

<style>
  h3 {
    margin: 1.25rem 0 0.5rem;
    font-size: var(--fs);
    color: var(--text-3);
  }
  h3:first-child {
    margin-top: 0;
  }
  .note {
    font-size: var(--fs-sm);
    margin: 0 0 0.625rem;
  }
  .opt.stack {
    display: flex;
    flex-direction: column;
    gap: 0.375rem;
    padding: 0.25rem 0 0.75rem;
    border-bottom: 1px solid var(--border);
  }
  .opt.stack > label {
    font-weight: 550;
  }
  .row {
    display: flex;
    align-items: center;
    gap: 0.5rem;
  }
  .grow {
    flex: 1;
    min-width: 0;
  }
  .field {
    height: 2rem;
  }
  .mono {
    font-family: var(--mono, ui-monospace, SFMono-Regular, Menlo, monospace);
    font-size: var(--fs-sm);
  }
  .small {
    font-size: var(--fs-xs, 0.75rem);
  }
  .ex {
    margin: 0;
    overflow-wrap: anywhere;
  }
  .eds {
    list-style: none;
    margin: 0 0 0.5rem;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 0.375rem;
  }
  .eds li {
    display: flex;
    align-items: center;
    gap: 0.5rem;
  }
  .lead {
    flex: none;
    width: 5.5rem;
    display: flex;
    justify-content: center;
  }
  .tag {
    font-size: var(--fs-xs, 0.75rem);
    font-weight: 600;
    text-align: center;
    color: var(--accent);
  }
  a {
    color: var(--accent);
  }
</style>
