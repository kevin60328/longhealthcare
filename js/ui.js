/* 共用畫面工具：跳脫、toast、對話框、必填紅星、欄位錯誤、說明區塊。沿用原型第 (18) 版的做法與文字。
 * 之後的階段會再加上：儲存中／失敗重試、日期與民國年轉換。 */

export const esc = s => String(s == null ? '' : s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

/* 會自動跳脫的 HTML 樣板（2026/12/05 程式碼審查 架構-1）。
 * 原本畫面用一般樣板字串組 HTML，每個 ${…} 都要記得包 esc()，漏一個就可能被注入程式（12/04 找到的 from 參數就是這樣）。
 * 新寫或修改的畫面請改用 html`…`：${…} 預設一律跳脫；確定是本系統產生的 HTML（例如 pill()、另一個 html`…` 的結果）才用 raw() 包起來。
 * 陣列會逐項處理後接起來；null、undefined、false 顯示成空白。
 * 用法：main.innerHTML = html`<h1>${c.patient.name}</h1>${raw(pill(p))}${items.map(i => html`<li>${i.name}</li>`)}`; */
const SAFE = Symbol('safeHtml');
const safe = s => ({ [SAFE]: true, s: String(s), toString(){ return this.s; } });
export const raw = s => safe(s == null ? '' : s);
const part = v => v == null || v === false ? '' : Array.isArray(v) ? v.map(part).join('') : v && v[SAFE] ? v.s : esc(v);
export const html = (strs, ...vals) => safe(strs.reduce((out, s, i) => out + part(vals[i - 1]) + s));

export function toast(msg){
  const box = document.getElementById('toasts'); if (!box) return;
  const el = document.createElement('div'); el.className = 'toast'; el.textContent = msg;
  box.appendChild(el); setTimeout(() => el.remove(), 4500);
}

/* 換頁後才顯示的提示（例如「密碼已更新」後導回首頁）：先存在 sessionStorage，下一頁載入時顯示一次 */
export function setFlash(msg){ try { sessionStorage.setItem('flash', msg); } catch { /* 無法保存就不顯示 */ } }
export function showFlash(){
  try { const m = sessionStorage.getItem('flash'); if (m){ sessionStorage.removeItem('flash'); toast(m); } } catch { /* ignore */ }
}

/* 「這頁要做什麼」說明區塊 */
/* 分頁標籤（2026/12/04 客戶要求：頁面不要太長、少用捲軸）：長頁面分成幾個分頁，一次只顯示一個；內容不刪，只是收在其他分頁。
 * 用法：main.innerHTML = … + tabsHtml('case', [{ id: 'basic', label: '基本資料', html: '…' }, …]) + …；畫好後呼叫 bindTabs(main, 'case')。
 * 預設顯示哪個分頁：網址 #tab=<id>（例如從文件頁回來直接到「文件」分頁）→ 這個瀏覽器分頁上次選的（sessionStorage）→ 第一個。
 * 其他分頁的內容仍在頁面上（只是隱藏），所以原本綁定的按鈕事件照常運作。 */
export function tabsHtml(key, tabs){
  let want = (location.hash.match(/tab=([\w-]+)/) || [])[1];
  if (!want) try { want = sessionStorage.getItem('tab:' + key); } catch { /* 無法讀取就用第一個 */ }
  const cur = tabs.some(t => t.id === want) ? want : tabs[0].id;
  return `<div class="tabs" role="tablist" aria-label="頁面分頁" data-tabs="${esc(key)}">${tabs.map(t => `<button type="button" role="tab" id="tab-${
      t.id}" aria-controls="panel-${t.id}" aria-selected="${t.id === cur}" tabindex="${t.id === cur ? 0 : -1}" data-tab-btn="${t.id}">${
      esc(t.label)}${t.badge ? ` <span class="tab-badge">${esc(t.badge)}</span>` : ''}</button>`).join('')}</div>`
    + tabs.map(t => `<div class="tab-panel" role="tabpanel" id="panel-${t.id}" aria-labelledby="tab-${t.id}" data-tab-panel="${t.id}"${
        t.id === cur ? '' : ' hidden'}>${t.html}</div>`).join('');
}
export function bindTabs(root, key){
  const bar = root.querySelector(`[data-tabs="${key}"]`); if (!bar) return;
  const btns = () => [...bar.querySelectorAll('[data-tab-btn]')];
  const show = id => {
    btns().forEach(b => { const on = b.dataset.tabBtn === id; b.setAttribute('aria-selected', String(on)); b.tabIndex = on ? 0 : -1; });
    root.querySelectorAll('[data-tab-panel]').forEach(p => { p.hidden = p.dataset.tabPanel !== id; });
    try { sessionStorage.setItem('tab:' + key, id); } catch { /* 無法保存只是下次回到第一個分頁 */ }
  };
  /* 使用者切換分頁時，網址也記下 #tab=…（重新整理會停在同一個分頁；不新增瀏覽紀錄，上一頁仍回到前一個畫面） */
  const pick = id => { show(id); try { history.replaceState(null, '', location.pathname + location.search + '#tab=' + id); } catch { /* 不影響切換 */ } };
  bar.addEventListener('click', e => { const b = e.target.closest('[data-tab-btn]'); if (b) pick(b.dataset.tabBtn); });
  /* 鍵盤：左右鍵切換分頁（無障礙的分頁標籤慣例） */
  bar.addEventListener('keydown', e => {
    if (!['ArrowLeft', 'ArrowRight'].includes(e.key)) return;
    const list = btns(), i = list.findIndex(b => b.getAttribute('aria-selected') === 'true');
    const next = list[(i + (e.key === 'ArrowRight' ? 1 : list.length - 1)) % list.length];
    pick(next.dataset.tabBtn); next.focus(); e.preventDefault();
  });
  /* 網址指向分頁裡的某個區塊（例如摘要卡頁連到住民資料的 #sec-dx）：切到包含那個區塊的分頁並捲過去 */
  const h = decodeURIComponent(location.hash.slice(1));
  if (h && !h.startsWith('tab=')){
    let el = null; try { el = root.querySelector('#' + CSS.escape(h)); } catch { /* 不是合法的 id 就略過 */ }
    const panel = el && el.closest('[data-tab-panel]');
    if (panel){ show(panel.dataset.tabPanel); el.scrollIntoView(); }
  }
}

export const purpose = t =>`<p class="purpose"><strong>這頁要做什麼</strong><span>${t}</span></p>`;

/* 狀態標籤；tone：ok／warn／bad／info／mute */
/* 返回連結（原本 assessment、care-summary、documents 各寫一份；審查-2）：網址與文字都經過跳脫 */
export const backLink = (href, text) => String(html`<a class="back" href="${href}">← ${text}</a>`);

export const pill = (t, tone = 'mute') => `<span class="pill ${tone}">${esc(t)}</span>`;

/* 機構聯絡電話（機構設定有填才顯示） */
export const helpLine = org => org && org.phone ? `<p class="help">需要幫忙嗎？請撥 ${esc(org.phone)}${org.hours ? `（${esc(org.hours)}）` : ''}</p>` : '';

/* 對話框。onOk 回傳字串時當作錯誤訊息顯示在對話框內，不關閉。wide：較寬的對話框（查看檔案、放大照片） */
export function modal({ title, body, ok = '確定', cancel = '取消', danger = false, onOk, noCancel = false, wide = false }){
  const host = document.getElementById('modal');
  host.innerHTML = `<div class="overlay"><div class="dialog${wide ? ' wide' : ''}" role="dialog" aria-modal="true" aria-labelledby="mt"><h2 id="mt">${
      esc(title)}</h2><div>${body}</div><div class="err" id="merr" role="alert"></div><div class="row end">${
      noCancel ? '' : `<button type="button" class="btn" data-m="cancel">${esc(cancel)}</button>`}<button type="button" class="btn ${
      danger ? 'danger' : 'primary'}" data-m="ok">${esc(ok)}</button></div></div></div>`;
  decorateRequired(host);
  const close = () => { host.innerHTML = ''; document.removeEventListener('keydown', onKey); };
  const onKey = e => { if (e.key === 'Escape') close(); };
  document.addEventListener('keydown', onKey);
  host.querySelector('[data-m="cancel"]')?.addEventListener('click', close);
  const okBtn = host.querySelector('[data-m="ok"]');
  okBtn.addEventListener('click', async () => {
    if (okBtn.disabled) return; okBtn.disabled = true;
    try { const err = onOk ? await onOk(host) : ''; if (err) host.querySelector('#merr').textContent = err; else close(); }
    finally { if (document.body.contains(okBtn)) okBtn.disabled = false; }
  });
  /* 不捲動：內容很高（例如放大照片）時停在最上面，看得到標題（2026/12/09） */
  (host.querySelector('.dialog input, .dialog select, .dialog textarea') || okBtn).focus({ preventScroll: true });
  return close;
}

/* 必填欄位：標記 data-req 的 label／fieldset 自動加上紅色 *，控制項加 aria-required；表單上方顯示「* 為必填欄位」。
 * 星號只標在實際有驗證的欄位。 */
export function decorateRequired(root){
  if (!root) return;
  root.querySelectorAll('[data-req]').forEach(l => {
    const tgt = l.tagName === 'FIELDSET' ? l.querySelector('legend') : l; if (!tgt) return;
    if (!tgt.querySelector(':scope > .req.auto, :scope > .lbl > .req.auto')){
      const star = document.createElement('span'); star.className = 'req auto'; star.setAttribute('aria-hidden', 'true'); star.textContent = '*';
      /* 找欄位名稱（與原型 decorateRequired 相同）：文字節點 → 包成行內區塊，讓 * 緊接在名稱右側（label 是直式排列）；
       * STRONG／SPAN 元素（例如勾選框旁的說明文字）→ * 放在它後面；都沒有才放在最前面 */
      const t = [...tgt.childNodes].find(n => (n.nodeType === 3 && n.textContent.trim()) || (n.nodeType === 1 && ['STRONG',
          'SPAN'].includes(n.tagName) && !n.classList.contains('hint') && n.textContent.trim()));
      if (t && t.nodeType === 3){ const w = document.createElement('span'); w.className = 'lbl'; w.textContent = t.textContent.replace(/\s+$/, '');
          w.appendChild(star); t.replaceWith(w); }
      else if (t) t.after(star); else tgt.prepend(star);
    }
    (l.tagName === 'FIELDSET' ? [...l.querySelectorAll('input,select,textarea')] : [l.querySelector('input,select,textarea')])
      .filter(Boolean).forEach(x => x.setAttribute('aria-required', 'true'));
  });
  root.querySelectorAll('form, .dialog').forEach(f => {
    if (f.querySelector('[data-req]') && !f.querySelector(':scope > .req-note')){
      const p = document.createElement('p'); p.className = 'req-note small';
      p.innerHTML = '<span class="req" aria-hidden="true">*</span> 為必填欄位<span class="sr">（標示星號的欄位必須填寫）</span>';
      f.prepend(p);
    }
  });
}

/* 欄位旁的錯誤訊息（不清空其他已填欄位）；msg 為空字串時清除 */
export function fieldErr(form, name, msg){
  const el = form.querySelector(`[name="${name}"]`); if (!el) return;
  const id = `fe-${form.id}-${name}`; let box = document.getElementById(id);
  if (!msg){ el.removeAttribute('aria-invalid'); el.removeAttribute('aria-describedby'); box?.remove(); return; }
  if (!box){ box = document.createElement('div'); box.id = id; box.className = 'ferr'; box.setAttribute('role', 'alert');
      (el.closest('label, fieldset') || el).after(box); }
  box.textContent = msg; el.setAttribute('aria-invalid', 'true'); el.setAttribute('aria-describedby', id);
}

/* 表單送出：送出期間停用按鈕避免重複送出，結束後恢復 */
export function onSubmit(form, fn){
  if (!form) return;
  form.addEventListener('submit', async e => {
    e.preventDefault();
    const btn = form.querySelector('button[type=submit]');
    if (btn){ if (btn.disabled) return; btn.disabled = true; }
    try { await fn(new FormData(form)); }
    finally { if (btn && document.body.contains(btn)) btn.disabled = false; }
  });
}

/* 把網路或 Supabase 錯誤轉成給使用者看的說明 */
/* 全域錯誤提示（2026/12/05 程式碼審查 架構-3）：按鈕等事件裡的非同步錯誤如果沒有被各自接住，原本會靜默失敗、使用者看不到任何訊息。
 * 這裡統一顯示提示並記錄到主控台。各頁開頭呼叫一次（page.js 的 bootPage、login.js）。重複呼叫只會掛一次。 */
let errHandlerOn = false;
export function installErrorHandler(){
  if (errHandlerOn) return; errHandlerOn = true;
  window.addEventListener('unhandledrejection', e => { console.error('未處理的錯誤', e.reason); toast('操作沒有完成：' + errText(e.reason) + '。請重新整理後再試一次'); });
}

export function errText(e){
  const m = String((e && (e.message || e.error_description)) || e || '');
  if (/Failed to fetch|NetworkError|network/i.test(m)) return '無法連線到伺服器，請確認網路後再試一次';
  /* 資料庫的長度上限（migrations/…000043，限制名稱都以 _len 結尾）：不顯示英文的技術訊息 */
  if (e && e.code === '23514' && /_len"/.test(m)) return '輸入的文字太長，請縮短後再送出';
  /* 格式限制（migrations/…000045，名稱以 _fmt 結尾；2026/12/12）：畫面已先檢查，這裡只會在繞過畫面時出現 */
  if (e && e.code === '23514' && /_fmt"/.test(m)) return '輸入的格式不正確，請依欄位說明修改後再送出';
  return m || '發生未預期的錯誤';
}
