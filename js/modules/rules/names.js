/* 畫面共用的名稱轉換（2026/12/05 程式碼審查 審查-2：原本 application.js、documents.js、mail-ui.js 各寫一份，mail-ui 的寫法不同）。
 * 申請人看到的文件名稱：有家屬版名稱（famName）就用，再把舊用詞換成新用詞（uiT：長輩→住民、尿管→導尿管）。 */
import { uiT } from './core.js';
export const famName = it => uiT((it && (it.famName || it.name)) || '');
