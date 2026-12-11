// Open in your editor: a photo's original, straight from the share as this computer
// mounts it, opened in a Mac app (DxO PhotoLab, Photoshop…) or shown in Finder.
//
// A web page can't start an app, so a Mac app does it: Hyperfocal Import (mac-import/ in
// the repo; until v0.6 a separate app, Hyperfocal Opener) handles hyperfocal:// links. A link carries this computer's library folder
// (settings.localRoot, kept per browser: each computer mounts the share somewhere else)
// and each photo's path inside the library. The app checks that every path stays in a
// folder you allowed, opens only image files, and only with apps you allowed.
//
//   hyperfocal://open?v=1&root=/Volumes/Photo/Library&app=DxO%20PhotoLab&p=2019/Trip/IMG_1.CR3&p=…
//   hyperfocal://reveal?v=1&root=/Volumes/Photo/Library&p=2019/Trip/IMG_1.CR3
//   hyperfocal://reveal?v=1&root=/Volumes/Photo/Library            (the folder itself)
//
// Query values are percent-encoded (%20, never '+': Foundation's URLComponents doesn't
// read '+' as a space).

import { store } from './store.svelte';
import { api } from './api';
// A cycle (the dialog's Open in section uses this module), safe: read only on a click.
import { settingsNav } from '../components/SettingsDialog.svelte';

/** Where to get the Mac app (its README has the one-line install). */
export const OPENER_URL = 'https://github.com/au12/Hyperfocal/tree/main/mac-import#open-in-your-editor';

/** Photos one link opens at most: an editor opening hundreds of files one by one is not
 * what anyone wants, and links stay well under what browsers pass on. */
export const OPEN_MAX = 200;

/** This browser runs on a Mac (not an iPad, which also says "Mac"). */
export const isMac = typeof navigator !== 'undefined' && /mac/i.test(navigator.platform) && (navigator.maxTouchPoints ?? 0) < 2;

const CONFIRMED_KEY = 'hf.opener';

/** The library folder as typed or pasted: trimmed, `file://` URLs read as paths, no
 * trailing separator (a bare `/` stays). */
export function normRoot(s: string): string {
  let r = s.trim();
  if (/^file:\/\//i.test(r)) {
    try {
      r = decodeURIComponent(new URL(r).pathname);
    } catch {
      /* keep it as typed */
    }
  }
  if (r.length > 1) r = r.replace(/[\\/]+$/, '');
  return r;
}

/** A Windows path (`D:\Photos`, `\\server\share`): joined with backslashes when copied. */
const windowsRoot = (r: string) => /^[A-Za-z]:[\\/]|^\\\\/.test(r);

/** A photo's path inside the library (`2019/Trip/IMG_1.CR3`), from the list and the
 * folder tree; null when the photo isn't in the list shown. */
function relFromList(id: number): string | null {
  const i = store.index.get(id);
  if (i == null) return null;
  const name = store.list.n[i];
  const folder = store.folders.get(store.list.f[i]);
  if (!name || !folder) return null;
  return folder.path ? `${folder.path}/${name}` : name;
}

/** The library paths of these photos, in order. Photos not in the list (rare: the list
 * changed under the selection) are looked up, which may lose the click's permission to
 * start an app in strict browsers; everything in the list stays synchronous. */
function relPaths(ids: number[]): string[] | Promise<string[]> {
  const out = ids.map(relFromList);
  if (out.every((p) => p != null)) return out as string[];
  return Promise.all(
    out.map(async (p, k) => {
      if (p != null) return p;
      try {
        const d = await api.photo(ids[k]);
        return d.folder ? `${d.folder}/${d.name}` : d.name;
      } catch {
        return null;
      }
    }),
  ).then((ps) => ps.filter((p): p is string => p != null));
}

const enc = encodeURIComponent;

function link(action: 'open' | 'reveal', root: string, rels: string[], app?: string): string {
  const q = [`v=1`, `root=${enc(root)}`];
  if (app) q.push(`app=${enc(app)}`);
  for (const r of rels) q.push(`p=${enc(r)}`);
  return `hyperfocal://${action}?${q.join('&')}`;
}

/** Hands a link to the system. An anchor click, not `location.href`: Firefox would
 * replace the page with an error for a scheme nobody handles. */
function fire(url: string) {
  const a = document.createElement('a');
  a.href = url;
  a.style.display = 'none';
  document.body.append(a);
  a.click();
  a.remove();
  watch();
}

let watching: (() => void) | null = null;
/** The hint is given once per page: it is a hint, not a nag. */
let hinted = false;

/** Browsers say nothing when no app handles a link. Until the Mac app has once taken the
 * focus on this browser, a link that leaves the page in focus for a few seconds gets a
 * hint about installing it. */
function watch() {
  if (hinted || localStorage.getItem(CONFIRMED_KEY)) return;
  watching?.();
  let left = false;
  const onLeave = () => {
    left = true;
    try {
      localStorage.setItem(CONFIRMED_KEY, '1');
    } catch {
      /* private mode */
    }
  };
  window.addEventListener('blur', onLeave);
  document.addEventListener('visibilitychange', onLeave);
  const t = setTimeout(() => {
    stop();
    if (!left && !hinted) {
      hinted = true;
      store.toast(
        'If nothing opened, Hyperfocal Import isn’t installed on this Mac yet (or the browser is waiting for you to allow it).',
        'info',
        { label: 'Get it', run: () => window.open(OPENER_URL, '_blank', 'noopener') },
        9000,
      );
    }
  }, 3000);
  const stop = () => {
    clearTimeout(t);
    window.removeEventListener('blur', onLeave);
    document.removeEventListener('visibilitychange', onLeave);
    watching = null;
  };
  watching = stop;
}

/** Copies text, also over plain HTTP (where the clipboard API is missing). */
export async function copyText(text: string): Promise<boolean> {
  if (window.isSecureContext && navigator.clipboard) {
    try {
      await navigator.clipboard.writeText(text);
      return true;
    } catch {
      /* fall through */
    }
  }
  const ta = document.createElement('textarea');
  ta.value = text;
  ta.setAttribute('readonly', '');
  ta.style.cssText = 'position:fixed;top:0;left:0;opacity:0;pointer-events:none';
  document.body.append(ta);
  ta.select();
  let ok = false;
  try {
    ok = document.execCommand('copy');
  } catch {
    ok = false;
  }
  ta.remove();
  return ok;
}

const plural = (n: number, w: string) => `${n.toLocaleString()} ${w}${n === 1 ? '' : 's'}`;

class OpenIn {
  /** This computer's library folder, or '' when not set. */
  root = () => normRoot(store.settings.localRoot ?? '');

  /** The editors, the default first. */
  editors = (): string[] => (store.settings.editors ?? []).map((e) => e.trim()).filter(Boolean);

  /** The editor ⌘E and the main buttons use. */
  editor = (): string | undefined => this.editors()[0];

  /** Opening and Show in Finder are offered: a Mac, not a phone layout, a folder set. */
  ready = (): boolean => isMac && !store.mobile && !!this.root();

  /** Copy path is offered: a folder set, on any computer. */
  canCopy = (): boolean => !store.mobile && !!this.root();

  /** The photos acted on, or a hint when there are none / no folder is set. */
  private targets(ids?: number[]): number[] | null {
    if (!this.root()) {
      store.toast('Set this computer’s library folder first (Settings → Open in)', 'info', { label: 'Settings', run: () => openSettings() });
      return null;
    }
    const t = ids ?? store.targets();
    if (!t.length) {
      store.toast('Select photos first', 'info');
      return null;
    }
    return t;
  }

  /** Opens the photos (default: the ones acted on) in an editor (default: the first). */
  open = (app = this.editor(), ids?: number[]) => {
    if (!isMac) {
      store.toast('Opening in an editor needs Hyperfocal Import on a Mac. Copy path works here.', 'info');
      return;
    }
    if (!app) {
      store.toast('Add an editor first (Settings → Open in)', 'info', { label: 'Settings', run: () => openSettings() });
      return;
    }
    const t = this.targets(ids);
    if (!t) return;
    const root = this.root();
    const go = (rels: string[]) => {
      if (!rels.length) return store.toast('Those photos are no longer in the library', 'error');
      const some = rels.slice(0, OPEN_MAX);
      fire(link('open', root, some, app));
      store.toast(
        rels.length > OPEN_MAX ? `Opening the first ${OPEN_MAX} of ${rels.length.toLocaleString()} photos in ${app}` : `Opening ${rels.length === 1 ? some[0].split('/').pop() : plural(rels.length, 'photo')} in ${app}`,
        'info',
        undefined,
        2500,
      );
    };
    const r = relPaths(t);
    if (r instanceof Promise) r.then(go);
    else go(r);
  };

  /** Shows the photos (default: the ones acted on) in Finder, selected. */
  reveal = (ids?: number[]) => {
    if (!isMac) return;
    const t = this.targets(ids);
    if (!t) return;
    const root = this.root();
    const go = (rels: string[]) => {
      if (!rels.length) return store.toast('Those photos are no longer in the library', 'error');
      fire(link('reveal', root, rels.slice(0, OPEN_MAX)));
    };
    const r = relPaths(t);
    if (r instanceof Promise) r.then(go);
    else go(r);
  };

  /** Shows the library folder itself in Finder: checks the folder and the Mac app. */
  test = () => {
    const root = this.root();
    if (!root) return;
    fire(link('reveal', root, []));
  };

  /** This computer's full paths of the photos, one per line. */
  localPaths = async (ids: number[]): Promise<string[]> => {
    const root = this.root();
    const win = windowsRoot(root);
    const rels = await relPaths(ids);
    return rels.map((r) => {
      if (win) return `${root}\\${r.replaceAll('/', '\\')}`;
      return root === '/' ? `/${r}` : `${root}/${r}`;
    });
  };

  /** Copies the photos' paths on this computer. */
  copy = async (ids?: number[]) => {
    const t = this.targets(ids);
    if (!t) return;
    const paths = await this.localPaths(t);
    if (!paths.length) return store.toast('Those photos are no longer in the library', 'error');
    const ok = await copyText(paths.join('\n'));
    if (ok) store.toast(paths.length === 1 ? 'Path copied' : `${plural(paths.length, 'path')} copied`, 'ok', undefined, 2000);
    else store.toast(`Couldn’t copy: ${paths[0]}${paths.length > 1 ? ` (+${paths.length - 1})` : ''}`, 'error', undefined, 9000);
  };
}

function openSettings() {
  settingsNav.section = 'openin';
  store.dialog = 'settings';
}

export const openIn = new OpenIn();
