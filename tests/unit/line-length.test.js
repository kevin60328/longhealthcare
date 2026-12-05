/* 行長度（2026/12/05 程式碼審查 架構-2 步驟 2）：js/ 底下（rules/ 除外，core.js 照原型移植不修改）每行最多 160 字。
 * 例外只有「一整段固定文字（字串或 HTML 樣板文字）本身就超過 120 字」的行：
 *   這種行要拆只能把一句話切成幾段字串相加，之後在程式裡會搜尋不到畫面上的完整句子，所以保留。
 * 長行是用語法分析在程式碼 token 之間換行，換行前後語法樹相同（程式行為與畫面輸出不變）。 */
import { describe, it, expect } from 'vitest';
import { readFileSync, readdirSync } from 'node:fs';
import * as espree from 'espree';

const MAX = 160, LONG_TEXT = 120;
const files = ['js', 'js/modules', 'js/modules/services'].flatMap(d => readdirSync(d).filter(f => f.endsWith('.js')).map(f => `${d}/${f}`));

function badLines(f){
  const src = readFileSync(f, 'utf8');
  const { tokens } = espree.parse(src, { ecmaVersion: 'latest', sourceType: 'module', range: true, tokens: true });
  const out = []; let pos = 0;
  src.split('\n').forEach((raw, i) => {
    const l = raw.replace(/\r$/, ''), a = pos; pos += raw.length + 1;
    if (l.length <= MAX) return;
    const longest = tokens.filter(t => t.range[1] > a && t.range[0] < a + l.length)
      .reduce((m, t) => Math.max(m, Math.min(t.range[1], a + l.length) - Math.max(t.range[0], a)), 0);
    if (longest <= LONG_TEXT) out.push(`${f}:${i + 1}（${l.length} 字）`);
  });
  return out;
}

describe('每行不超過 160 字（長文字除外）', () => {
  it('掃描到的檔案數量合理', () => expect(files.length).toBeGreaterThanOrEqual(25));
  it.each(files)('%s', f => expect(badLines(f)).toEqual([]));
});
