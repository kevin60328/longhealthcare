/* 入住申請的日期與年齡規則（js/modules/rules/apply-rules.js；2026/12/12 報告 3、4、11、20） */
import { describe, it, expect } from 'vitest';
import { addDays, addMonths, addYears, ageOn, ageMsg, admitRange, admitMsg, birthFromParts, partsFromIso } from '../../js/modules/rules/apply-rules.js';

describe('日期加減', () => {
  it('加天數跨月、跨年', () => {
    expect(addDays('2026-12-30', 7)).toBe('2027-01-06');
    expect(addDays('2028-02-28', 1)).toBe('2028-02-29');
  });
  it('加月份：月底對齊（和 PostgreSQL interval 相同）', () => {
    expect(addMonths('2026-08-31', 6)).toBe('2027-02-28');
    expect(addMonths('2026-12-12', 6)).toBe('2027-06-12');
    expect(addYears('2028-02-29', 10)).toBe('2038-02-28');
  });
});

describe('年齡（報告 3：18～120 歲）', () => {
  it('足歲：生日前一天還沒滿', () => {
    expect(ageOn('1940-12-13', '2026-12-12')).toBe(85);
    expect(ageOn('1940-12-12', '2026-12-12')).toBe(86);
  });
  it('未滿 18、超過 120、晚於今天都擋下；邊界可以', () => {
    const t = '2026-12-12';
    expect(ageMsg('2008-12-13', t)).toMatch(/未滿 18 歲/);
    expect(ageMsg('2008-12-12', t)).toBe('');
    expect(ageMsg('1906-12-12', t)).toBe('');        // 剛好 120 歲
    expect(ageMsg('1906-12-11', t)).toBe('');        // 120 歲又 1 天，仍是 120 足歲
    expect(ageMsg('1905-12-12', t)).toMatch(/超過 120 歲/);
    expect(ageMsg('2027-01-01', t)).toMatch(/不能晚於今天/);
  });
});

describe('預計入住日（報告 4：7 天後～6 個月內）', () => {
  it('範圍與訊息', () => {
    expect(admitRange('2026-12-12')).toEqual({ min: '2026-12-19', max: '2027-06-12' });
    expect(admitMsg('2026-12-18', '2026-12-12')).toMatch(/最早是 7 天後（2026\/12\/19）/);
    expect(admitMsg('2026-12-19', '2026-12-12')).toBe('');
    expect(admitMsg('2027-06-12', '2026-12-12')).toBe('');
    expect(admitMsg('2027-06-13', '2026-12-12')).toMatch(/最遠是 6 個月內（2027\/06\/12）/);
  });
});

describe('民國／西元出生日期（報告 11）', () => {
  it('民國年換算西元', () => {
    expect(birthFromParts('roc', '45', '3', '12')).toBe('1956-03-12');
    expect(birthFromParts('roc', ' 9 ', '01', '1')).toBe('1920-01-01');
    expect(birthFromParts('ad', '1956', '3', '12')).toBe('1956-03-12');
  });
  it('不存在的日期、空白、非數字回傳空字串', () => {
    expect(birthFromParts('roc', '45', '2', '30')).toBe('');
    expect(birthFromParts('roc', '', '2', '3')).toBe('');
    expect(birthFromParts('ad', '19a0', '2', '3')).toBe('');
    expect(birthFromParts('ad', '1956', '13', '1')).toBe('');
  });
  it('ISO 日期拆回年月日（重新開啟草稿時用）', () => {
    expect(partsFromIso('1956-03-12', 'roc')).toEqual({ y: '45', m: '3', d: '12' });
    expect(partsFromIso('1956-03-12', 'ad')).toEqual({ y: '1956', m: '3', d: '12' });
    expect(partsFromIso('', 'roc')).toEqual({ y: '', m: '', d: '' });
  });
});
