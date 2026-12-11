/* 畫面共用名稱轉換（js/modules/rules/names.js）的單元測試。
 * relText：申請人與預計入住者的關係，畫面要有方向（2026/12/12 客戶回饋：只寫「兒子」看不出是誰的兒子）。 */
import { describe, it, expect } from 'vitest';
import { relText } from '../../js/modules/rules/names.js';

describe('relText 申請人身分', () => {
  it('一般關係顯示成「入住者的＿」', () => {
    expect(relText('兒子')).toBe('入住者的兒子');
    expect(relText('女兒')).toBe('入住者的女兒');
    expect(relText('監護人或法定代理人')).toBe('入住者的監護人或法定代理人');
  });
  it('本人申請', () => expect(relText('本人')).toBe('本人申請'));
  it('沒有資料時空白', () => { expect(relText('')).toBe(''); expect(relText(null)).toBe(''); });
});
