// Justified ("rows of equal height") layout, Augenblick/Flickr style.

export interface LRow {
  top: number;
  height: number;
  start: number;
  end: number; // exclusive
  x: Float32Array; // left of each item
  w: Float32Array; // width of each item
}

export interface Layout {
  rows: LRow[];
  height: number;
  rowOf: Int32Array; // item index -> row index
}

export function aspectOf(w: number, h: number, o: number): number {
  let a = w > 0 && h > 0 ? w / h : 1.5;
  if (o >= 5 && o <= 8) a = 1 / a;
  return Math.min(5, Math.max(0.25, a));
}

export function justify(aspects: ArrayLike<number>, width: number, target: number, gap: number): Layout {
  const n = aspects.length;
  const rows: LRow[] = [];
  const rowOf = new Int32Array(n);
  if (width <= 0 || n === 0) return { rows, height: 0, rowOf };
  let top = 0;
  let start = 0;
  while (start < n) {
    let sum = 0;
    let end = start;
    while (end < n) {
      sum += aspects[end];
      end++;
      if (sum * target + (end - start - 1) * gap >= width) break;
    }
    const count = end - start;
    const avail = width - (count - 1) * gap;
    const full = sum * target + (count - 1) * gap >= width;
    let h = full ? avail / sum : target;
    h = Math.min(h, target * 1.8);
    const x = new Float32Array(count);
    const w = new Float32Array(count);
    let cx = 0;
    for (let k = 0; k < count; k++) {
      const iw = full && k === count - 1 ? width - cx : aspects[start + k] * h;
      x[k] = cx;
      w[k] = Math.max(1, iw);
      cx += iw + gap;
      rowOf[start + k] = rows.length;
    }
    rows.push({ top, height: h, start, end, x, w });
    top += h + gap;
    start = end;
  }
  return { rows, height: Math.max(0, top - gap), rowOf };
}

/** First row whose bottom is below `y`. */
export function rowAt(rows: LRow[], y: number): number {
  let lo = 0;
  let hi = rows.length - 1;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (rows[mid].top + rows[mid].height < y) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

/** The item under (or nearest to) a point in layout coordinates: between items in a row
 * the one before, between rows the row below, above the layout the first item, below it
 * the last. */
export function indexAt(rows: LRow[], x: number, y: number): number | null {
  if (!rows.length) return null;
  if (y < 0) return 0;
  const row = rows[rowAt(rows, y)];
  if (y > row.top + row.height && row === rows[rows.length - 1]) return row.end - 1;
  let k = 0;
  while (k + 1 < row.end - row.start && row.x[k + 1] <= x) k++;
  return row.start + k;
}

/** The items a rectangle (layout coordinates, corners in any order) touches, in order. */
export function hitTest(rows: LRow[], x0: number, y0: number, x1: number, y1: number): number[] {
  const out: number[] = [];
  if (!rows.length) return out;
  const [xa, xb] = x0 < x1 ? [x0, x1] : [x1, x0];
  const [ya, yb] = y0 < y1 ? [y0, y1] : [y1, y0];
  for (let r = rowAt(rows, ya); r < rows.length && rows[r].top <= yb; r++) {
    const row = rows[r];
    if (row.top + row.height < ya) continue;
    for (let k = 0; k < row.end - row.start; k++) {
      if (row.x[k] <= xb && row.x[k] + row.w[k] >= xa) out.push(row.start + k);
    }
  }
  return out;
}

/** Rows of a laid-out container's children (a CSS grid or flex wrap), in the same shape
 * as `justify`'s, measured relative to the container's top left. Children in DOM order
 * are items 0, 1, 2… */
export function rowsOfChildren(el: HTMLElement): LRow[] {
  const box = el.getBoundingClientRect();
  const kids = el.children;
  const rows: LRow[] = [];
  let start = 0;
  let xs: number[] = [];
  let ws: number[] = [];
  let top = 0;
  let bottom = 0;
  const flush = (end: number) => {
    if (end > start) rows.push({ top, height: bottom - top, start, end, x: Float32Array.from(xs), w: Float32Array.from(ws) });
  };
  for (let i = 0; i < kids.length; i++) {
    const r = kids[i].getBoundingClientRect();
    const t = r.top - box.top;
    // A new row: this child starts below the middle of the current row.
    if (i === start || t >= (top + bottom) / 2) {
      if (i !== start) {
        flush(i);
        start = i;
      }
      xs = [];
      ws = [];
      top = t;
      bottom = t + r.height;
    }
    xs.push(r.left - box.left);
    ws.push(r.width);
    bottom = Math.max(bottom, t + r.height);
  }
  flush(kids.length);
  return rows;
}
