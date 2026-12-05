/* 狀態常數表（js/modules/rules/status.js，2026/12/05 程式碼審查 架構-4）：
 *   1. 和 rules/core.js 的狀態清單完全一致（core.js 照原型移植、不修改，以它為準）；
 *   2. 畫面程式裡用 === / !== 比對、看起來像狀態的中文字串，都要在常數表裡（抓打錯字或已不存在的狀態）。 */
import { describe, it, expect } from 'vitest';
import { readFileSync, readdirSync } from 'node:fs';
import { TONE, PHASE_TONE, ASSIGN_TONE, NEED_TONE } from '../../js/modules/rules/core.js';
import { DOC, PHASE, ASSIGN, NEED, ALL_STATUS } from '../../js/modules/rules/status.js';

const same = (a, b) => expect([...new Set(a)].sort()).toEqual([...new Set(b)].sort());

describe('狀態常數表與 core.js 一致', () => {
  it('文件狀態', () => same(Object.values(DOC), Object.keys(TONE)));
  it('案件階段：core.js 的 phase() 會回傳的每一個值都在常數表', () => {
    const src = readFileSync('js/modules/rules/core.js', 'utf8');
    const body = src.slice(src.indexOf('function phase(c){'), src.indexOf('const famPhase'));
    const returned = [...body.matchAll(/return '([^']+)'/g)].map(m => m[1]);
    expect(returned.length).toBeGreaterThan(10);
    for (const p of returned) expect(Object.values(PHASE)).toContain(p);
    for (const p of Object.keys(PHASE_TONE)) expect(Object.values(PHASE)).toContain(p);
  });
  it('分配狀態', () => same(Object.values(ASSIGN), Object.keys(ASSIGN_TONE)));
  it('是否需要', () => same(Object.values(NEED), Object.keys(NEED_TONE)));
  it('常數表不能被修改', () => { expect(Object.isFrozen(DOC) && Object.isFrozen(PHASE)).toBe(true); });
});

/* 找出程式裡跟「文件狀態／案件階段／分配狀態」比對的文字：
 *   直接比對 R.status(…)、R.phase(…)、R.famPhase(…)、R.assignState(…) 的回傳值，
 *   或比對由它們指定的變數（例如 const st = R.status(i, c); … st === '需補件'、['待收件', '身分待確認'].includes(st)）。
 * 其他種類的文字（申請階段「評估前」、通知「已寄送」等）不在這份常數表的範圍。 */
const FN = 'status|phase|famPhase|assignState';
function comparedStatus(src){
  const vars = [...new Set([...src.matchAll(new RegExp(String.raw`\b(\w+)\s*=\s*R\.(?:${FN})\(`, 'g'))].map(m => m[1]))];
  const subj = String.raw`(?:R\.(?:${FN})\([^()]*(?:\([^()]*\))?[^()]*\)` + (vars.length ? String.raw`|\b(?:${vars.join('|')})\b` : '') + ')';
  const used = [...src.matchAll(new RegExp(subj + String.raw`\s*[!=]==\s*'([^']+)'`, 'g'))].map(m => m[1]);
  if (vars.length) for (const m of src.matchAll(new RegExp(String.raw`\[((?:\s*'[^']+'\s*,?)+)\]\.includes\((?:${vars.join('|')})\)`, 'g'))) used.push(...[...m[1].matchAll(/'([^']+)'/g)].map(x => x[1]));
  return [...new Set(used)];
}

describe('畫面程式比對的狀態文字都在常數表裡', () => {
  const files = readdirSync('js/modules').filter(f => f.endsWith('.js')).map(f => 'js/modules/' + f);
  it.each(files)('%s', f => {
    expect(comparedStatus(readFileSync(f, 'utf8')).filter(t => !ALL_STATUS.includes(t))).toEqual([]);
  });
  it('檢查本身有效：比對得到正確的狀態，故意打錯的狀態會被抓到', () => {
    const src = "const st = R.status(i, c); if (st === '需補件' || R.phase(c) === '待協調') a(); if (st === '需不件') b(); if (['待收件', '身分待確認'].includes(st)) c();";
    expect(comparedStatus(src).sort()).toEqual(['待協調', '待收件', '身分待確認', '需不件', '需補件'].sort());
    expect(comparedStatus(src).filter(t => !ALL_STATUS.includes(t))).toEqual(['需不件']);
  });
  it('整個 js/modules 至少找到 20 處比對（確認檢查真的有掃到東西）', () => {
    const n = files.reduce((s, f) => s + comparedStatus(readFileSync(f, 'utf8')).length, 0);
    expect(n).toBeGreaterThanOrEqual(20);
  });
});

