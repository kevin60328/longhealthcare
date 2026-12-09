/* 選擇要上傳的檔案（家屬上傳文件、行政上傳機構文件共用；2026/12/01 使用者決定：多頁照片自動合併成 PDF）。
 *
 * 用法：const pp = pagePicker(inputEl, listEl, onChange);
 *   pp.files()  目前選好的檔案（依頁序）
 *   送出時：一個檔案就照原樣上傳；多張照片由 services/files.js mergeImagesToPdf 合成一個 PDF
 *
 * 規則：
 *   - 照片可以一次選多張，也可以一張一張加入（手機拍照通常一次只拍一張，例如身分證先拍正面、再拍反面）
 *   - 可以調整頁序、移除某一頁；最多 MAX_PAGES 頁
 *   - PDF 本身就可以有多頁，只能單獨上傳：選了 PDF 會取代已選的照片；已選 PDF 時再加照片會取代 PDF
 *   - onChange 在清單改變時呼叫（上傳頁用來清掉已合併、已上傳的暫存，避免送出舊的內容）
 *   - 送出前預覽（2026/12/09 使用者決定，同事回饋「上傳沒有預覽」）：照片每頁顯示縮圖，點縮圖放大；PDF 用「開啟檢查」在新分頁打開。
 *     預覽只在這台裝置上（瀏覽器暫存網址 blob:），還沒送出、不會上傳；移除的頁面會釋放暫存 */
import { MAX_PAGES } from './services/files.js';
import { esc, modal } from '../ui.js';

export function pagePicker(input, list, onChange = () => {}){
  let files = [], note = '';
  input.multiple = true;
  const isPdf = f => f.type === 'application/pdf';
  const urls = new Map();                              // 檔案 → 預覽用的暫存網址
  const urlOf = f => { if (!urls.has(f)) urls.set(f, URL.createObjectURL(f)); return urls.get(f); };
  const prune = () => { for (const [f, u] of urls) if (!files.includes(f)){ URL.revokeObjectURL(u); urls.delete(f); } };
  const thumb = (f, n) => isPdf(f) ? `<button type="button" class="btn sm" data-pg-view="${n}">開啟檢查</button>`
    : `<button type="button" class="pg-thumb" data-pg-view="${n}" aria-label="放大查看${files.length > 1 ? `第 ${n + 1} 頁` : '照片'}"><img src="${
        esc(urlOf(f))}" alt=""></button>`;
  const tip = '<p class="small muted" style="margin:4px 0 0">送出前請點縮圖放大，確認拍清楚、文字看得到。</p>';
  const render = () => {
    prune();
    if (!files.length){ list.innerHTML = note ? `<p class="small muted">${esc(note)}</p>` : ''; return; }
    if (files.length === 1){ list.innerHTML = `<div class="pg-one">${thumb(files[0], 0)}<p class="small" style="margin:0">已選擇：${
        esc(files[0].name)}　<button type="button" class="btn sm" data-pg-del="0">移除</button></p></div>${
        isPdf(files[0]) ? '' : tip}${note ? `<p class="small muted">${
        esc(note)}</p>` : ''}${isPdf(files[0]) ? '' : '<p class="small muted" style="margin:4px 0 0">還有其他頁（例如反面、第 2 頁）？請再選擇或拍一張，會依序加入。</p>'}`; return; }
    list.innerHTML = `<p class="small" style="margin:0 0 4px"><strong>共 ${files.length} 頁</strong>，送出時會依下列順序合併成一份 PDF。還有其他頁可以再選擇或拍照加入。</p>${tip}
      <ol class="pages">${files.map((f, n) => `<li>${thumb(f, n)}<span>第 ${n + 1} 頁：${esc(f.name)}</span><span class="row">
        <button type="button" class="btn sm" data-pg-up="${n}" ${n ? '' : 'disabled'} aria-label="第 ${n + 1} 頁往前移">上移</button>
        <button type="button" class="btn sm" data-pg-down="${n}" ${n < files.length - 1 ? '' : 'disabled'} aria-label="第 ${n + 1} 頁往後移">下移</button>
        <button type="button" class="btn sm" data-pg-del="${n}" aria-label="移除第 ${n + 1} 頁">移除</button></span></li>`).join('')}</ol>${
            note ? `<p class="small muted">${esc(note)}</p>` : ''}`;
    /* 瀏覽器不能顯示的照片格式（例如部分電腦上的 HEIC）：改成文字說明，送出時合併照片仍會再檢查 */
    list.querySelectorAll('.pg-thumb img').forEach(img => img.addEventListener('error', () => {
      img.closest('.pg-thumb').outerHTML = '<span class="pg-thumb pg-noview small muted">無法預覽</span>'; }, { once: true }));
  };
  const changed = msg => { note = msg || ''; render(); onChange(); };
  input.addEventListener('change', () => {
    const add = [...input.files];
    input.value = '';                                  // 同一個檔案可以再選一次
    if (!add.length) return;
    const pdfs = add.filter(isPdf);
    if (pdfs.length){
      files = [pdfs[0]];
      return changed(add.length > 1 || pdfs.length > 1 ? 'PDF 請單獨上傳，已只保留第一個 PDF。' : '');
    }
    const had = files.length && isPdf(files[0]);
    files = (had ? [] : files).concat(add);
    let msg = had ? '已改用照片，原本選的 PDF 已移除。' : '';
    if (files.length > MAX_PAGES){ files = files.slice(0, MAX_PAGES); msg = `最多 ${MAX_PAGES} 頁，超過的部分沒有加入。頁數較多的文件請改用 PDF。`; }
    changed(msg);
  });
  list.addEventListener('click', e => {
    const b = e.target.closest('button'); if (!b) return;
    if (b.dataset.pgView != null){ const f = files[Number(b.dataset.pgView)]; if (f) preview(f, Number(b.dataset.pgView)); return; }
    const n = Number(b.dataset.pgUp ?? b.dataset.pgDown ?? b.dataset.pgDel);
    if (b.dataset.pgUp != null && n > 0) [files[n - 1], files[n]] = [files[n], files[n - 1]];
    else if (b.dataset.pgDown != null && n < files.length - 1) [files[n + 1], files[n]] = [files[n], files[n + 1]];
    else if (b.dataset.pgDel != null) files.splice(n, 1);
    else return;
    changed('');
  });
  /* 照片：對話框放大顯示；PDF：新分頁打開（瀏覽器內建的 PDF 檢視器，可以看每一頁） */
  const preview = (f, n) => {
    if (isPdf(f)){ window.open(urlOf(f), '_blank', 'noopener'); return; }
    modal({ title: files.length > 1 ? `第 ${n + 1} 頁：${f.name}` : f.name, ok: '關閉', noCancel: true, wide: true,
      body: `<div class="file-view"><img src="${esc(urlOf(f))}" alt="${esc(f.name)}"></div>` });
  };
  return { files: () => files.slice() };
}
