/* 畫面與資料存取分離（2026/12/05 程式碼審查 架構-2）：
 *   畫面模組（js/modules/*.js、js/page.js）不直接呼叫 supabase()，一律透過 js/modules/services/ 的函式；
 *   services/*-api.js 裡每個 RPC 名稱都要真的存在於資料庫 migration（抓打錯字）。 */
import { describe, it, expect } from 'vitest';
import { readFileSync, readdirSync } from 'node:fs';

const code = f => readFileSync(f, 'utf8').replace(/\/\*[\s\S]*?\*\//g, '').replace(/\/\/.*$/gm, '');   // 去掉註解再檢查

describe('畫面模組不直接碰資料庫', () => {
  const files = readdirSync('js/modules').filter(f => f.endsWith('.js')).map(f => 'js/modules/' + f).concat('js/page.js');
  it.each(files)('%s', f => {
    expect(code(f)).not.toMatch(/supabase\(\)/);
    expect(code(f)).not.toMatch(/from '\.\.?\/api\/supabase\.js'/);
  });
});

describe('services 呼叫的 RPC 都存在', () => {
  const sql = readdirSync('supabase/migrations').map(f => readFileSync('supabase/migrations/' + f, 'utf8')).join('\n');
  const defined = new Set([...sql.matchAll(/function\s+public\.(\w+)\s*\(/gi)].map(m => m[1].toLowerCase()));
  const apis = readdirSync('js/modules/services').filter(f => f.endsWith('.js')).map(f => 'js/modules/services/' + f);
  const used = apis.flatMap(f => [...code(f).matchAll(/\.rpc\('(\w+)'/g)].map(m => [f, m[1]]));
  it('至少找到 50 個 RPC 呼叫（確認檢查有掃到）', () => expect(used.length).toBeGreaterThanOrEqual(50));
  it('每個 RPC 名稱都有對應的資料庫函式', () => {
    expect(used.filter(([, n]) => !defined.has(n.toLowerCase())).map(([f, n]) => `${f}: ${n}`)).toEqual([]);
  });
});
