import { test } from "node:test";
import assert from "node:assert/strict";
import { Fmt, SEC } from "../src/core/time";
import { CME, DEFAULT_SESSIONS, FULL_DAY, stateAr, windowOf } from "../src/core/sessions";
import { golden } from "./golden";

const g = golden("time");
test(`exchange calendar, sessions and dates match the Mac app at ${g.rows.length} moments over two years`, () => {
  const w = (x?: { start: number; end: number }) => x ? [x.start / SEC, x.end / SEC] : null;
  for (const r of g.rows) { const t = r[0] * SEC; assert.deepEqual([r[0], stateAr(CME.state(t)), CME.tradeDate(t), CME.weekStart(t) / SEC, CME.nextOpen(t) / SEC, w(windowOf(FULL_DAY, t)), ...DEFAULT_SESSIONS.slice(0, 3).map(s => w(windowOf(s, t))), Fmt.dateTime(t), Fmt.arabicDay(t)], r); }
});
test("numbers are written as the Mac app writes them", () => { for (const [v, d, s] of g.fmt) assert.equal(Fmt.number(v, d).replace(/^-(0[.0]*)$/, "$1"), s, `${v} ${d}`); });
