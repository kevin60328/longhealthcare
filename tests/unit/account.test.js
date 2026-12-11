/* 單元測試：帳號格式檢查（js/modules/rules/account.js），預期值與原型第 (18) 版相同 */
import { describe, it, expect } from 'vitest';
import { pwOk, emailOk, phoneValid, phoneNorm, phoneMsg, portalMismatch, phoneAnyOk, phoneAnyNorm, personNameOk, chartOk } from '../../js/modules/rules/account.js';

describe('密碼', () => {
  it.each([['abc12345', true], ['abcdefgh', false], ['12345678', false], ['ab1', false], ['Kh-miRyUVp1', true], [null, false]])('%s → %s', (p, ok) => expect(pwOk(p)).toBe(ok));
});

describe('電子郵件', () => {
  it.each([['a.b+c@example.com', true], ['bad@', false], ['中文@example.com', false], ['x@y.z', false], ['', false]])('%s → %s', (e, ok) => expect(emailOk(e)).toBe(ok));
});

describe('手機號碼', () => {
  it('接受空白、連字號、括號', () => { expect(phoneValid('0912 345 678')).toBe(true); expect(phoneValid('(0912)-345-678')).toBe(true); });
  it('必須 09 開頭 10 碼', () => { expect(phoneValid('0812345678')).toBe(false); expect(phoneValid('091234567')).toBe(false); });
  it('儲存格式 0912-345-678', () => expect(phoneNorm('0912345678')).toBe('0912-345-678'));
  it('錯誤訊息', () => {
    expect(phoneMsg('')).toBe('請輸入手機號碼');
    expect(phoneMsg('123')).toBe('請輸入正確的手機號碼，例如 0912-345-678');
    expect(phoneMsg('0912345678')).toBe('');
  });
});

describe('入口與帳號類型', () => {
  it('家屬從一般申請人入口：可以', () => expect(portalMismatch('applicant', { role: 'family' })).toBe(''));
  it('員工從一般申請人入口：擋下', () => expect(portalMismatch('applicant', { role: 'staff' })).toMatch('機構工作人員帳號'));
  it('待審核員工（role 為空）看申請的角色', () => {
    expect(portalMismatch('staff', { role: null, want: 'nurse' })).toBe('');
    expect(portalMismatch('applicant', { role: null, want: 'nurse' })).toMatch('機構工作人員帳號');
  });
  it('家屬從機構工作人員入口：擋下', () => expect(portalMismatch('staff', { role: 'family' })).toMatch('一般申請人帳號'));
});

/* 2026/12/12 角色情境測試報告的格式修正（報告 2、7、8、12、15） */
describe('手機號碼：全形與點號（報告 2）', () => {
  it('全形數字、點號也接受，存成 0912-345-678', () => {
    expect(phoneValid('０９１２３４５６７８')).toBe(true);
    expect(phoneNorm('０９１２３４５６７８')).toBe('0912-345-678');
    expect(phoneValid('0912.345.678')).toBe(true);
  });
  it('國際格式待客戶決定，暫不接受', () => expect(phoneValid('+886912345678')).toBe(false));
});
describe('一般電話（報告 8、12）', () => {
  it.each([['0912345678', true], ['02-2345-6789', true], ['(07) 123-4567', true], ['02-2345-6789#123', true], ['０２－２３４５－６７８９', true],
    ['--------', false], ['12345678', false], ['0912', false], ['abc12345678', false], ['+886912345678', false], ['', false]])('%s → %s', (x, ok) => expect(phoneAnyOk(x)).toBe(ok));
  it('手機整理成標準格式，市話保留寫法', () => { expect(phoneAnyNorm('0912345678')).toBe('0912-345-678'); expect(phoneAnyNorm(' (07)  123-4567 ')).toBe('(07) 123-4567'); });
});
describe('簽署人姓名（報告 7）', () => {
  it.each([['王小明', true], ['Ann', true], ['陳', false], ['12', false], ['!!', false], ['  ', false]])('%s → %s', (x, ok) => expect(personNameOk(x)).toBe(ok));
});
describe('病歷號（報告 15）', () => {
  it.each([['', true], ['A-12345', true], ['MR001', true], ['!!!', false], ['12 34', false], ['病歷1', false]])('%s → %s', (x, ok) => expect(chartOk(x)).toBe(ok));
});
