import type { BackendRecord } from "@/api/types";

// Mirrored by mobile/lib/label_list.dart.

export interface Label {
  code: string;
  text?: string;
}

/** One label a line: a code, then optionally a tab or "|" and what to print beside it. */
export function parseLabels(list: string): Label[] {
  return list.split("\n").flatMap((line) => {
    const at = line.search(/[\t|]/);
    const code = (at < 0 ? line : line.slice(0, at)).trim();
    const text = at < 0 ? "" : line.slice(at + 1).trim();
    return code ? [text ? { code, text } : { code }] : [];
  });
}

/** Appends labels, leaving out codes the list already has. */
export function addLabels(list: string, labels: Label[]): string {
  const have = new Set(parseLabels(list).map((l) => l.code));
  const lines = labels
    .filter((l) => !have.has(l.code))
    .map((l) => (l.text ? `${l.code} | ${l.text}` : l.code));
  return [list.trimEnd(), ...lines].filter((s) => s !== "").join("\n");
}

const numbered = /^(.*?)(\d{1,9})$/;

/** `count` codes counting up from `first`, keeping its leading zeros; none if it has no number. */
export function runOfCodes(first: string, count: number): string[] {
  const m = numbered.exec(first.trim());
  if (!m) return [];
  const [, prefix = "", digits = ""] = m;
  return Array.from(
    { length: count },
    (_, i) => prefix + String(Number(digits) + i).padStart(digits.length, "0"),
  );
}

/** The code after the highest in the largest series of reference numbers. */
export function nextInSeries(refs: string[]): string {
  const series = new Map<string, string[]>();
  for (const ref of refs) {
    const m = numbered.exec(ref.trim());
    if (!m) continue;
    const [, prefix = "", digits = ""] = m;
    series.set(prefix, [...(series.get(prefix) ?? []), digits]);
  }
  let best: [string, string[]] | undefined;
  for (const entry of series)
    if (!best || entry[1].length > best[1].length) best = entry;
  if (!best) return "";
  const highest = best[1].reduce((a, b) => (Number(b) > Number(a) ? b : a));
  return runOfCodes(best[0] + highest, 2)[1] ?? "";
}

/**
 * The code after the highest that is `prefix` and a number; undefined if there are none. Ignores
 * case, as links to records do.
 */
export function nextWithPrefix(
  prefix: string,
  refs: string[],
): string | undefined {
  const wanted = prefix.trim().toLowerCase();
  if (!wanted) return undefined;
  let highest: RegExpExecArray | undefined;
  for (const ref of refs) {
    const m = numbered.exec(ref.trim());
    if (m?.[1]?.trim().toLowerCase() !== wanted) continue;
    if (!highest || Number(m[2]) > Number(highest[2])) highest = m;
  }
  return highest && runOfCodes(highest[0], 2)[1];
}

/** Labels for the records that have a reference number, which the QR code leads to. */
export function labelsFor(records: BackendRecord[], names: boolean): Label[] {
  return records.flatMap((r) => {
    const code = r.ReferenceNumber?.trim();
    if (!code) return [];
    const text = names ? r.Title?.replace(/\s+/g, " ").trim() : "";
    return [text ? { code, text } : { code }];
  });
}
