/* 畫面共用的名稱轉換（2026/12/05 程式碼審查 審查-2：原本 application.js、documents.js、mail-ui.js 各寫一份，mail-ui 的寫法不同）。
 * 申請人看到的文件名稱：有家屬版名稱（famName）就用，再把舊用詞換成新用詞（uiT：長輩→住民、尿管→導尿管）。 */
import { uiT } from './core.js';
export const famName = it => uiT((it && (it.famName || it.name)) || '');

/* 申請人與預計入住者的關係（2026/12/12 客戶回饋：只寫「兒子」看不出是誰的兒子；使用者決定選項不變，只把顯示改成有方向的說法）。
 * 資料庫存的值不變（兒子、女兒…、本人），畫面一律經過這裡：「入住者的兒子」；本人申請時顯示「本人申請」。 */
export const relText = r => !r ? '' : r === '本人' ? '本人申請' : '入住者的' + r;
