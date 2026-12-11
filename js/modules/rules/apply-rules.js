/* 入住申請的日期與年齡規則（2026/12/12 角色情境測試報告「請客戶決定的規則」，使用者決定照建議做）。
 * 資料庫 migrations/…000046 有同樣的檢查（畫面先擋，資料庫兜底）。日期一律用 'YYYY-MM-DD' 字串（台灣日期，見 ui.js todayTW）。
 *
 * 用法：
 *   ageOn('1940-03-12', '2026-12-12')      → 86（足歲）
 *   ageMsg(birth, today)                    → '' 或錯誤訊息（報告 3：18～120 歲）
 *   admitRange(today)                       → { min, max }（報告 4：7 天後～6 個月內）
 *   birthFromParts('roc', '45', '3', '12')  → '1956-03-12'；格式不對回傳 ''（報告 11：民國／西元切換，預設民國）
 *   partsFromIso('1956-03-12', 'roc')       → { y: '45', m: '3', d: '12' } */

export const MIN_AGE = 18, MAX_AGE = 120, WARN_AGE = 50;   // 未滿 WARN_AGE 歲：行政確認頁提醒（不擋）
export const ADMIT_MIN_DAYS = 7, ADMIT_MAX_MONTHS = 6;
export const HOLD_MAX_YEARS = 10;                          // 報告 20：延長保存最長 10 年（暫定）

const pad = n => String(n).padStart(2, '0');
const iso = (y, m, d) => `${String(y).padStart(4, '0')}-${pad(m)}-${pad(d)}`;
const split = s => String(s).split('-').map(Number);

/* 日期加減（用 UTC 計算，避免時區造成差一天） */
export function addDays(s, n){ const [y, m, d] = split(s); const t = new Date(Date.UTC(y, m - 1, d + n)); return iso(t.getUTCFullYear(), t.getUTCMonth() + 1, t.getUTCDate()); }
/* 加月份／年份：月底對齊和 PostgreSQL 的 interval 相同（1/31 + 1 個月 = 2/28 或 2/29） */
export function addMonths(s, n){
  const [y, m, d] = split(s); const total = y * 12 + (m - 1) + n, ny = Math.floor(total / 12), nm = total % 12 + 1;
  const last = new Date(Date.UTC(ny, nm, 0)).getUTCDate();
  return iso(ny, nm, Math.min(d, last));
}
export const addYears = (s, n) => addMonths(s, n * 12);

/* 足歲 */
export function ageOn(birth, today){
  const [by, bm, bd] = split(birth), [ty, tm, td] = split(today);
  return ty - by - (tm * 100 + td < bm * 100 + bd ? 1 : 0);
}

export function ageMsg(birth, today){
  if (birth > today) return '出生日期不能晚於今天';
  const a = ageOn(birth, today);
  if (a < MIN_AGE) return `預計入住者未滿 ${MIN_AGE} 歲，請確認出生日期`;
  if (a > MAX_AGE) return `預計入住者超過 ${MAX_AGE} 歲，請確認出生日期`;
  return '';
}

export const admitRange = today => ({ min: addDays(today, ADMIT_MIN_DAYS), max: addMonths(today, ADMIT_MAX_MONTHS) });
const slashDate = s => s.replace(/-/g, '/');
export function admitMsg(admit, today){
  const { min, max } = admitRange(today);
  if (admit < min) return `預計入住日期最早是 ${ADMIT_MIN_DAYS} 天後（${slashDate(min)}）`;
  if (admit > max) return `預計入住日期最遠是 ${ADMIT_MAX_MONTHS} 個月內（${slashDate(max)}）`;
  return '';
}

/* 民國／西元年月日 → ISO 日期；不存在的日期（例如 2/30）回傳 '' */
export function birthFromParts(cal, y, m, d){
  const toNum = v => /^\d+$/.test(String(v ?? '').trim()) ? Number(String(v).trim()) : NaN;
  let yy = toNum(y); const mm = toNum(m), dd = toNum(d);
  if (!(yy > 0) || !(mm >= 1 && mm <= 12) || !(dd >= 1 && dd <= 31)) return '';
  if (cal === 'roc') yy += 1911;
  if (yy < 1800 || yy > 9999) return '';
  const t = new Date(Date.UTC(yy, mm - 1, dd));
  return t.getUTCMonth() === mm - 1 ? iso(yy, mm, dd) : '';
}

export function partsFromIso(s, cal){
  if (!/^\d{4}-\d{2}-\d{2}$/.test(String(s || ''))) return { y: '', m: '', d: '' };
  const [y, m, d] = split(s);
  return { y: String(cal === 'roc' ? y - 1911 : y), m: String(m), d: String(d) };
}
