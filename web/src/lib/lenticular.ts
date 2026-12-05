// Send to Lenticular: a burst opens in Lenticular (github.com/au12/lenticular), ready to be
// merged into one super-resolution image. Lenticular is a separate app, so this is a link:
// its "send" page lists the frames and their verdict, and you start the merge there.
//
//   http://tower:8090/#/send?from=Hyperfocal&f=2024/Trip/IMG_1.CR3&f=2024/Trip/IMG_2.CR3…
//
// Paths are the photos' paths in this library (with HYPERFOCAL_LENTICULAR_LIBRARY_PATH in
// front, when the library is a folder inside Lenticular's). Lenticular also matches paths
// whose leading folders differ from its own, so mapping the same share into both is enough.

import { store } from './store.svelte';
import { api } from './api';

/** Frames one merge takes at most (Lenticular's own limit). */
export const LENTICULAR_MAX = 200;

/** Lenticular is set up (HYPERFOCAL_LENTICULAR_URL). */
export const lenticularReady = () => !!store.status?.lenticular?.url;

/** What a send would merge: the photos acted on when there are two or more, otherwise the
 * series of the one photo (with culling on). Empty when there's nothing burst-like. */
export function lenticularTargets(ids: number[] = store.targets()): number[] {
  if (ids.length >= 2) return ids;
  if (ids.length !== 1) return [];
  const L = store.list;
  const i = store.index.get(ids[0]);
  const key = i != null ? L.sk?.[i] : undefined;
  if (i == null || !key || !L.sk) return [];
  let a = i, b = i;
  while (a > 0 && L.sk[a - 1] === key) a--;
  while (b + 1 < L.sk.length && L.sk[b + 1] === key) b++;
  return b > a ? L.id.slice(a, b + 1) : [];
}

/** The menu text for these photos. */
export function lenticularLabel(ids: number[] = store.targets()): string {
  return ids.length === 1 ? 'Send the series to Lenticular' : 'Send to Lenticular';
}

function relPath(id: number): string | null {
  const i = store.index.get(id);
  if (i == null) return null;
  const name = store.list.n[i];
  const folder = store.folders.get(store.list.f[i]);
  if (!name || !folder) return null;
  return folder.path ? `${folder.path}/${name}` : name;
}

/** Opens the frames in Lenticular, in a new tab. Called from a click, so the tab isn't
 * blocked: the paths of photos in the list are known without asking the server. */
export async function sendToLenticular(ids: number[]) {
  const cfg = store.status?.lenticular;
  if (!cfg?.url) return;
  const frames = lenticularTargets(ids);
  if (frames.length < 2) {
    store.toast('Select the frames of a burst (or a series) to merge them in Lenticular', 'info');
    return;
  }
  if (frames.length > LENTICULAR_MAX) {
    store.toast(`Lenticular merges up to ${LENTICULAR_MAX} frames at a time`, 'error');
    return;
  }
  const tab = window.open('about:blank', '_blank');
  let paths = frames.map(relPath);
  if (paths.some((p) => p == null)) {
    paths = await Promise.all(frames.map(async (id, k) => {
      if (paths[k] != null) return paths[k];
      try {
        const d = await api.photo(id);
        return d.folder ? `${d.folder}/${d.name}` : d.name;
      } catch {
        return null;
      }
    }));
  }
  const prefix = (cfg.prefix || '').replace(/^\/+|\/+$/g, '');
  const enc = encodeURIComponent;
  const q = ['from=Hyperfocal', ...paths.filter((p): p is string => p != null).map((p) => `f=${enc(prefix ? `${prefix}/${p}` : p)}`)];
  const url = `${cfg.url}/#/send?${q.join('&')}`;
  if (tab) {
    tab.opener = null;
    tab.location.href = url;
  } else {
    window.open(url, '_blank', 'noopener');
  }
}
