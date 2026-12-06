<script lang="ts" generics="T">
  import { untrack } from 'svelte';

  let {
    label,
    value,
    placeholder = '',
    multiline = false,
    readonly = false,
    target,
    onsave,
    inputRef = $bindable(),
  }: {
    label: string;
    value: string | null;
    placeholder?: string;
    multiline?: boolean;
    readonly?: boolean;
    /** What the field edits (the photos). An edit is saved to what it was started on:
     * the view can move on to another photo while the field keeps the focus (a scroll
     * over the single view steps photos, so does a swipe on a touch screen). */
    target?: T;
    onsave: (v: string | null, target: T | undefined) => void;
    inputRef?: HTMLInputElement | HTMLTextAreaElement;
  } = $props();

  let draft = $state('');
  let focused = $state(false);
  // The text and the target when the editing began.
  let base = '';
  let editing: T | undefined;

  $effect(() => {
    const v = value ?? '';
    if (!focused) draft = v;
  });

  const same = (a: unknown, b: unknown) =>
    a === b || (Array.isArray(a) && Array.isArray(b) && a.length === b.length && a.every((x, i) => x === b[i]));

  $effect(() => {
    const t = target;
    const v = value ?? '';
    untrack(() => {
      if (!focused || same(t, editing)) return;
      // Another photo while the field has the focus: what was typed goes to the photo
      // it was typed for, and the field now edits the new one.
      commit();
      editing = t;
      base = draft = v;
    });
  });

  // Taken off the page while being edited (the panel waits for the next photo's details):
  // the text is saved as on leaving the field. Chrome sends a blur then, not every
  // browser does.
  $effect(() => () => {
    if (focused) {
      focused = false;
      commit();
    }
  });

  function start() {
    focused = true;
    base = draft;
    editing = target;
  }

  function commit() {
    const next = draft.trim();
    // Compared with the text the editing started from, not the current value: a change
    // made elsewhere meanwhile (a sync) is not undone by a field that wasn't typed in.
    if (next !== base.trim()) onsave(next === '' ? null : next, editing);
  }

  function onKey(e: KeyboardEvent) {
    if (e.key === 'Escape') {
      draft = base;
      (e.target as HTMLElement).blur();
      e.stopPropagation();
    } else if (e.key === 'Enter' && (!multiline || e.ctrlKey || e.metaKey)) {
      e.preventDefault();
      (e.target as HTMLElement).blur();
    }
  }
</script>

<label class="ef">
  <span class="lab">{label}</span>
  {#if multiline}
    <textarea
      class="field"
      bind:this={inputRef}
      bind:value={draft}
      {placeholder}
      {readonly}
      rows="2"
      onfocus={start}
      onblur={() => { focused = false; commit(); }}
      onkeydown={onKey}
    ></textarea>
  {:else}
    <input
      class="field"
      bind:this={inputRef}
      bind:value={draft}
      {placeholder}
      {readonly}
      onfocus={start}
      onblur={() => { focused = false; commit(); }}
      onkeydown={onKey}
    />
  {/if}
</label>

<style>
  .ef {
    display: flex;
    flex-direction: column;
    gap: 0.25rem;
  }
  .lab {
    font-size: var(--fs-sm);
    color: var(--text-3);
    font-weight: 600;
  }
  .field {
    width: 100%;
    height: 2rem;
    border-color: transparent;
    background: var(--surface-2);
    transition: border-color 0.12s, background 0.12s;
  }
  textarea.field {
    height: auto;
    min-height: 3.25rem;
  }
  .field:hover {
    border-color: var(--border-strong);
  }
  .field:focus {
    background: var(--field);
  }
</style>
