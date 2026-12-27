/** Markup that is already safe. Everything else put into a template is escaped. */
export class Safe { constructor(readonly s: string) {} }
export type Piece = Safe | string | number | false | undefined | null | Piece[];
const ESC: Record<string, string> = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };
const str = (p: Piece): string => p instanceof Safe ? p.s : Array.isArray(p) ? p.map(str).join("") : p === false || p === undefined || p === null ? "" : String(p).replace(/[&<>"']/g, c => ESC[c]);
export const h = (t: TemplateStringsArray, ...v: Piece[]) => new Safe(t.reduce((a, x, i) => a + str(v[i - 1]) + x));

/** Changes only what differs, so focus, selection, scrolling and transitions survive a redraw. `data-key` marks an element that must be replaced when the key changes. */
function morph(old: Element, next: Element) {
  for (const a of [...old.attributes]) if (!next.hasAttribute(a.name)) old.removeAttribute(a.name);
  for (const a of next.attributes) if (old.getAttribute(a.name) !== a.value) old.setAttribute(a.name, a.value);
  if (old instanceof HTMLInputElement && next instanceof HTMLInputElement) {
    if (old.type === "checkbox" || old.type === "radio") old.checked = next.checked; else if (next.hasAttribute("value") && document.activeElement !== old) old.value = next.value;
  }
  if (old instanceof HTMLSelectElement) { children(old, next); old.value = (next as HTMLSelectElement).value; return; }
  children(old, next);
}
function children(old: Element, next: Element) {
  const a = [...old.childNodes], b = [...next.childNodes];
  b.forEach((n, i) => {
    const o = a[i]; if (!o) { old.append(n); return; }
    if (o instanceof Element && n instanceof Element && o.tagName === n.tagName && o.getAttribute("data-key") === n.getAttribute("data-key")) morph(o, n);
    else if (o.nodeType === Node.TEXT_NODE && n.nodeType === Node.TEXT_NODE) { if (o.nodeValue !== n.nodeValue) o.nodeValue = n.nodeValue; } else o.replaceWith(n);
  });
  for (const o of a.slice(b.length)) o.remove();
}
export function draw(root: Element, s: Safe) { const t = document.createElement("template"); t.innerHTML = `<div>${s.s}</div>`; const n = document.importNode(t.content.firstElementChild!, true); children(root, n); }
