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
 *   - onChange 在清單改變時呼叫（上傳頁用來清掉已合併、已上傳的暫存，避免送出舊的內容） */
import { MAX_PAGES } from './services/files.js';
import { esc } from '../ui.js';

export function pagePicker(input, list, onChange = () => {}){
  let files = [], note = '';
  input.multiple = true;
  const isPdf = f => f.type === 'application/pdf';
  const render = () => {
    if (!files.length){ list.innerHTML = note ? `<p class="small muted">${esc(note)}</p>` : ''; return; }
    if (files.length === 1){ list.innerHTML = `<p class="small" style="margin:0">已選擇：${
        esc(files[0].name)}　<button type="button" class="btn sm" data-pg-del="0">移除</button></p>${note ? `<p class="small muted">${
        esc(note)}</p>` : ''}${isPdf(files[0]) ? '' : '<p class="small muted" style="margin:4px 0 0">還有其他頁（例如反面、第 2 頁）？請再選擇或拍一張，會依序加入。</p>'}`; return; }
    list.innerHTML = `<p class="small" style="margin:0 0 4px"><strong>共 ${files.length} 頁</strong>，送出時會依下列順序合併成一份 PDF。還有其他頁可以再選擇或拍照加入。</p>
      <ol class="pages">${files.map((f, n) => `<li><span>第 ${n + 1} 頁：${esc(f.name)}</span><span class="row">
        <button type="button" class="btn sm" data-pg-up="${n}" ${n ? '' : 'disabled'} aria-label="第 ${n + 1} 頁往前移">上移</button>
        <button type="button" class="btn sm" data-pg-down="${n}" ${n < files.length - 1 ? '' : 'disabled'} aria-label="第 ${n + 1} 頁往後移">下移</button>
        <button type="button" class="btn sm" data-pg-del="${n}" aria-label="移除第 ${n + 1} 頁">移除</button></span></li>`).join('')}</ol>${
            note ? `<p class="small muted">${esc(note)}</p>` : ''}`;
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
    const n = Number(b.dataset.pgUp ?? b.dataset.pgDown ?? b.dataset.pgDel);
    if (b.dataset.pgUp != null && n > 0) [files[n - 1], files[n]] = [files[n], files[n - 1]];
    else if (b.dataset.pgDown != null && n < files.length - 1) [files[n + 1], files[n]] = [files[n], files[n + 1]];
    else if (b.dataset.pgDel != null) files.splice(n, 1);
    else return;
    changed('');
  });
  return { files: () => files.slice() };
}
