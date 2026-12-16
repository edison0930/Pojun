// 简体 → 繁体（台湾用语）运行期转换器。
//
// 数据 = table.json（scripts/gen-zh-tw.mjs 由 OpenCC 词典 + 领域校正生成，勿手改）。
// 算法与生成脚本一致：第一步「短语 + 单字」正向最大匹配，第二步台湾用语短语
// 正向最大匹配，最后单字字形变体。本模块只被 dom-converter 动态 import，
// 非 zh-TW 用户不会下载这份表。
import table from "./table.json";

// starts：所有多字短语的首字，用来跳过不可能命中的位置（长文本提速）。
type Dict = { m: Map<string, string>; max: number; starts: Set<string> };

function pairMap(s: string): Map<string, string> {
  const m = new Map<string, string>();
  const cps = Array.from(s);
  for (let i = 0; i + 1 < cps.length; i += 2) m.set(cps[i], cps[i + 1]);
  return m;
}

function lineMap(s: string): Dict {
  const m = new Map<string, string>();
  const starts = new Set<string>();
  let max = 1;
  for (const line of s ? s.split("\n") : []) {
    const i = line.indexOf("\t");
    if (i <= 0) continue;
    const k = line.slice(0, i);
    m.set(k, line.slice(i + 1));
    const cps = Array.from(k);
    max = Math.max(max, cps.length);
    if (cps.length > 1) starts.add(cps[0]);
  }
  return { m, max, starts };
}

const CHARS = pairMap(table.c);
const VARIANTS = pairMap(table.v);
const P1 = lineMap(table.p);
const P2 = lineMap(table.t);

const HAN = /[\u3400-\u9fff]/;

function pass(cps: string[], dict: Dict, charMap: Map<string, string> | null): string {
  let out = "";
  for (let i = 0; i < cps.length; ) {
    let hit = false;
    if (dict.starts.has(cps[i])) {
      for (let len = Math.min(dict.max, cps.length - i); len > 1; len--) {
        const v = dict.m.get(cps.slice(i, i + len).join(""));
        if (v !== undefined) {
          out += v;
          i += len;
          hit = true;
          break;
        }
      }
    }
    if (hit) continue;
    const c = cps[i];
    out += charMap?.get(c) ?? dict.m.get(c) ?? c;
    i++;
  }
  return out;
}

const cache = new Map<string, string>();

export function toTraditional(s: string): string {
  if (!s || !HAN.test(s)) return s;
  const hit = cache.get(s);
  if (hit !== undefined) return hit;
  const step1 = pass(Array.from(s), P1, CHARS);
  const step2 = pass(Array.from(step1), P2, null);
  let out = "";
  for (const c of step2) out += VARIANTS.get(c) ?? c;
  if (s.length < 512) {
    if (cache.size > 5000) cache.clear();
    cache.set(s, out);
  }
  return out;
}
