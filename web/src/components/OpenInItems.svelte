<script lang="ts">
  // Menu entries for Open in (lib/openin): one per editor, Show in Finder, Copy path.
  // Put inside a Popover's menu; `ids` default to the photos acted on.
  import { store } from '../lib/store.svelte';
  import { openIn } from '../lib/openin.svelte';
  import { prettyKey, keysFor } from '../lib/keys';
  import Icon from './Icon.svelte';

  let { close, ids, sep = false }: { close: () => void; ids?: number[]; sep?: boolean } = $props();

  const many = $derived((ids ?? store.targets()).length > 1);
  const k = $derived(keysFor('editIn', store.settings.keymap, store.keyOverrides())[0]);
  const kr = $derived(keysFor('revealFile', store.settings.keymap, store.keyOverrides())[0]);
</script>

{#if openIn.canCopy()}
  {#if sep}<div class="menu-sep"></div>{/if}
  {#if openIn.ready()}
    {#each openIn.editors() as app, i (app)}
      <button class="menu-item" onclick={() => { close(); openIn.open(app, ids); }}><Icon name="external-link" /><span class="grow">Open in {app}</span>{#if i === 0 && k}<kbd>{prettyKey(k)}</kbd>{/if}</button>
    {/each}
    <button class="menu-item" onclick={() => { close(); openIn.reveal(ids); }}><Icon name="folder-open" /><span class="grow">Show in Finder</span>{#if kr}<kbd>{prettyKey(kr)}</kbd>{/if}</button>
  {/if}
  <button class="menu-item" onclick={() => { close(); openIn.copy(ids); }}><Icon name="copy" />{many ? 'Copy paths' : 'Copy path'}</button>
{/if}

<style>
  .grow {
    flex: 1;
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
</style>
