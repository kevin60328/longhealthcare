/* 業務狀態常數表（2026/12/05 程式碼審查 架構-4）。
 *
 * 用途：系統的狀態一律用中文字串（HANDOFF 3.4、第 9 節：沿用原型的狀態文字，不能改名），散在規則與畫面各處。
 *   這裡把所有合法的狀態文字集中成一份，畫面程式比對狀態時改用常數（例如 DOC.NEED_RESUBMIT），打錯字會在載入時就是 undefined，
 *   tests/unit/status.test.js 也會檢查：
 *     1. 這份清單和 rules/core.js（照原型移植，不修改）裡的狀態完全一致；
 *     2. 畫面程式裡用 === 比對的狀態文字，都在這份清單裡（避免打錯字或用了已經不存在的狀態）。
 * 不改資料庫、不改畫面顯示的文字；狀態要不要改成英文代碼，仍在 PROGRESS 待確認事項（資料庫分層原則衝突 3）。
 *
 * 用法：import { DOC, PHASE } from './rules/status.js';  if (R.status(i, c) === DOC.NEED_RESUBMIT) … */

/* 文件狀態（R.status 的回傳值；顏色在 core.js 的 TONE） */
export const DOC = Object.freeze({
  CONTRACT_PENDING_LOG: '待登錄簽約', CONTRACT_LOGGED: '已登錄簽約', CONTRACT_AT_SIGNING: '待簽約', INST_NOT_PROVIDED: '機構尚未提供',
  NOT_UPLOADED: '未上傳', PENDING_RECEIPT: '待收件', ID_PENDING: '身分待確認', PENDING_NURSE: '待護理核對',
  PRELIM_OK: '初步符合', MAYBE_EXPIRED: '疑似過期', EXPIRED: '確認過期', NEED_RESUBMIT: '需補件', CONFIRMED: '確認符合',
  EXPIRING: '即將到期', NOT_NEEDED: '不需要'
});

/* 案件階段（R.phase 的回傳值；顏色在 core.js 的 PHASE_TONE） */
export const PHASE = Object.freeze({
  PROXY_PENDING: '待代理權核實', CARD_DISABLED: '摘要卡已停用', CARD_REREVIEW: '摘要卡待重新審核', PENDING_CONFIRM: '待機構確認',
  PENDING_CONSENT: '待同意', NEED_DOCS: '待補件', ASSESS_NEED_DOCS: '評估待補件', DOC_REVIEW: '文件審查中', ASSESSING: '評估中',
  ADMITTED_TO_SIGN: '已收治待簽約', TO_SIGN: '待簽約', PRE_ADMIT_REVIEW: '入住前文件審查', PRE_ADMIT_CHECK: '入住前確認中',
  COORDINATING: '待協調', CARD_REVIEW: '摘要卡審核中', CARD_OPEN: '摘要卡已開放', CLOSED: '已結案'
});

/* 主責護理師分配狀態（R.assignState；顏色在 ASSIGN_TONE） */
export const ASSIGN = Object.freeze({ NOT_HANDED: '尚未轉交', ASSIGNED: '已分配', WAITING: '待分配', CLOSED_UNASSIGNED: '未分配（已結案）' });

/* 文件是否需要（顏色在 NEED_TONE） */
export const NEED = Object.freeze({ REQUIRED: '必備', CONDITIONAL: '條件式必備', OPTIONAL: '選填', NOT_APPLICABLE: '不適用' });

/* 全部合法的狀態文字（測試用） */
export const ALL_STATUS = Object.freeze([DOC, PHASE, ASSIGN, NEED].flatMap(o => Object.values(o)));
