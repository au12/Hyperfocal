// Moving an element to the end of <body>, out of an ancestor that would clip it or trap
// its `position: fixed` (a scrolling panel, a container-query toolbar on iPad Safari, a
// bar with backdrop-filter).
//
// Use it ONLY on an element that is the single root of its block (an {#if} branch or a
// component, nothing else beside it). Svelte removes a block by walking the siblings
// from its first node to its last one; when one of those two has been moved away, the
// walk never meets it and goes on removing everything after the block in the old parent.
// That once took out the People view's `{#if}` anchors when a face menu closed, so the
// next person tapped opened a sheet outside the page (nothing showed until a reload).
// To move several elements, wrap them in one `<div class="portal" use:portal>` (its
// `display: contents` keeps it out of the layout).

export function portal(node: HTMLElement) {
  document.body.appendChild(node);
  return { destroy: () => node.remove() };
}
