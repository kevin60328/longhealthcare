/* 會自動跳脫的 HTML 樣板 html`…`／raw()（js/ui.js，2026/12/05 程式碼審查 架構-1） */
import { describe, it, expect } from 'vitest';
import { html, raw, esc } from '../../js/ui.js';

describe('html 樣板', () => {
  it('${…} 預設跳脫：注入的標籤、引號都變成文字', () => {
    const evil = 'x"><img src=x onerror="alert(1)">';
    expect(String(html`<a href="${evil}">${evil}</a>`)).toBe(`<a href="${esc(evil)}">${esc(evil)}</a>`);
    expect(String(html`${evil}`)).not.toContain('<img');
  });
  it('raw() 包起來的才原樣放進去', () => {
    expect(String(html`<p>${raw('<b>粗體</b>')}</p>`)).toBe('<p><b>粗體</b></p>');
  });
  it('巢狀：html 的結果放進另一個 html 不會被重複跳脫', () => {
    const li = html`<li>${'A&B'}</li>`;
    expect(String(html`<ul>${li}</ul>`)).toBe('<ul><li>A&amp;B</li></ul>');
  });
  it('陣列逐項處理：字串跳脫、html 結果保留', () => {
    expect(String(html`<ul>${['<x>', html`<li>${'y'}</li>`]}</ul>`)).toBe('<ul>&lt;x&gt;<li>y</li></ul>');
  });
  it('null、undefined、false 顯示空白；0 照常顯示', () => {
    expect(String(html`[${null}${undefined}${false}${0}]`)).toBe('[0]');
  });
  it('可以直接指定給 innerHTML（會轉成字串）', () => {
    expect(`${html`<i>${'1'}</i>`}`).toBe('<i>1</i>');
  });
  it('偽造的物件不能繞過跳脫（只有 html／raw 產生的才算安全）', () => {
    expect(String(html`${{ s: '<b>', toString: () => '<b>' }}`)).toBe('&lt;b&gt;');
  });
});
