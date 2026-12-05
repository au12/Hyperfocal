// The context menu of photos (a right-click on a grid tile or on the photo in the single
// view): the same actions as the selection bar and the keys, for the photos acted on
// (`store.targets()`: the selection, else the photo under the cursor or on screen).

import { keysFor, prettyKey, type Action } from './keys';
import type { MenuEntry } from './menu.svelte';
import { LABELS, store } from './store.svelte';
import { albums } from './albums.svelte';
import { openIn } from './openin.svelte';
import { lenticularLabel, lenticularReady, lenticularTargets, sendToLenticular } from './lenticular';

function hint(a: Action): string | undefined {
  const k = keysFor(a, store.settings.keymap, store.keyOverrides())[0];
  return k ? prettyKey(k) : undefined;
}

const item = (text: string, icon: string, run: () => void, more: Partial<Extract<MenuEntry, { kind: 'item' }>> = {}): MenuEntry => ({ kind: 'item', text, icon, run, ...more });

/** `where`: the grid (offers opening and comparing) or the single view. */
export function photoMenu(where: 'grid' | 'loupe'): MenuEntry[] {
  const ids = store.targets();
  if (!ids.length) return [];
  const L = store.list;
  const n = ids.length;
  const first = store.index.get(ids[0]);
  const one = n === 1 ? ids[0] : null;
  const name = first != null ? L.n[first] : store.detail?.name;
  const rejected = ids.some((id) => store.folders.get(L.f[store.index.get(id) ?? -1])?.isReject);
  const picked = n === 1 && first != null && L.p[first] === 1;

  const out: MenuEntry[] = [{ kind: 'label', text: one != null ? (name ?? 'Photo') : `${n.toLocaleString()} photos` }];
  if (where === 'grid') {
    if (one != null && first != null) out.push(item('Open', 'image', () => store.openLoupe(first), { hint: hint('open') }));
    if (n >= 2) out.push(item(n > 4 ? 'Compare the first 4' : 'Compare side by side', n >= 4 ? 'compare-4' : 'compare', () => store.openCompare(), { hint: hint('compare') }));
  }
  out.push({ kind: 'stars', value: n === 1 && first != null ? Math.max(0, L.r[first]) : 0, run: (r) => store.rate(r) });
  out.push({ kind: 'labels', value: n === 1 && first != null ? L.lc[first] : null, colors: LABELS, run: (c) => store.label(c as (typeof LABELS)[number]['color']) });
  out.push(item(picked ? 'Unflag' : 'Pick', 'flag', () => store.togglePick(1), { hint: hint('pick') }));
  out.push({ kind: 'sep' });
  out.push(item('Add to an album…', 'album-plus', () => albums.pick(ids), { hint: hint('albumPick') }));
  if (albums.current) out.push(item('Take out of this album', 'album-minus', () => albums.remove(ids), { hint: hint('albumRemove') }));
  if (albums.currentId != null && one != null) out.push(item('Make it the album cover', 'image', () => albums.setCover(one)));
  if (one != null && store.visualReady()) out.push(item('Find similar photos', 'sparkles', () => store.findSimilar(one)));
  out.push(item('Set location…', 'pin', () => store.openLocation(ids), { hint: hint('location') }));
  if (store.status?.immich) out.push(item('Send to Immich…', 'send', () => store.openImmich(ids, albums.current?.name)));
  if (lenticularReady() && lenticularTargets(ids).length >= 2) out.push(item(lenticularLabel(ids), 'layers', () => sendToLenticular(ids)));
  if (openIn.canCopy()) {
    out.push({ kind: 'sep' });
    if (openIn.ready()) {
      openIn.editors().forEach((app, i) => out.push(item(`Open in ${app}`, 'external-link', () => openIn.open(app, ids), { hint: i === 0 ? hint('editIn') : undefined })));
      out.push(item('Show in Finder', 'folder-open', () => openIn.reveal(ids), { hint: hint('revealFile') }));
    }
    out.push(item(n > 1 ? 'Copy paths' : 'Copy path', 'copy', () => openIn.copy(ids)));
  }
  out.push({ kind: 'sep' });
  out.push(item(rejected ? 'Restore' : n > 1 ? `Reject ${n.toLocaleString()} photos` : 'Reject', rejected ? 'restore' : 'reject', () => (rejected ? store.restore(ids) : store.reject(ids)), { danger: !rejected, hint: hint('reject') }));
  return out;
}
