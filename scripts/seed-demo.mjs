/* 建立「多人展示用」的帳號與虛構住民案件（2026/12/23 使用者要求：交件展示時各角色多幾個帳號，不同住民的假資料要不一樣）。
 *
 * 用法：npm run db:seed-demo
 *   - 帳號：申請人 family5～10、行政 staff2～4、護理 nurse3～5、照服員 care3～5、系統管理員 admin2～4（@example.com，收不到信）。
 *   - 密碼：全部同一組（使用者決定），存在 .env.secrets 的 DEMO_PASSWORD；沒有的話自動產生一組寫進去。密碼不寫進程式、不印在畫面上。
 *   - 住民案件：每個新申請人一位虛構住民，進度各不同：
 *       family5  剛送出申請、待行政確認（用申請人身分呼叫 create_application，和網站上送出申請相同）
 *       family6  待護理核對（樣板 T-A）     family7  待收治評估（樣板 T-B）
 *       family8  摘要卡待審核（樣板 T-C）   family9、family10  摘要卡已開放給照服員（樣板 T-D）
 *     樣板是原型 v18 的 4 筆測試案件（tests/unit/fixtures/parity.json.gz），建立邏輯共用 scripts/test-cases-core.mjs；
 *     這裡只把姓名、身分證、病況、用藥、習慣等文字換成每位住民自己的內容，日期整體往後移，讓展示當天看起來是近期案件。
 * 可重複執行：帳號已存在會略過建立（仍會更新姓名與角色）；申請人已經有案件就不再建立。
 * 只限本機或標示為測試專案（SEED_ALLOW_REMOTE=1）的 Supabase。資料都是虛構的。 */
import { readFileSync, appendFileSync } from 'node:fs';
import { gunzipSync } from 'node:zlib';
import { randomInt } from 'node:crypto';
import { createClient } from '@supabase/supabase-js';
import { loadEnv, assertTestTarget } from './load-env.mjs';
import { seedTestCases } from './test-cases-core.mjs';

const env = loadEnv();
assertTestTarget(env);
const must = (res, what) => { if (res.error) throw new Error(`${what}：${res.error.message}`); return res.data; };
const opts = { auth: { persistSession: false, autoRefreshToken: false } };
const db = createClient(env.SUPABASE_URL, env.SUPABASE_SERVICE_ROLE_KEY, opts);

/* ---------- 密碼：同一組，存在 .env.secrets（不進 git） ---------- */
let password = env.DEMO_PASSWORD;
if (!password){
  const A = 'ABCDEFGHJKLMNPQRSTUVWXYZ', a = 'abcdefghijkmnpqrstuvwxyz';
  password = `Kh${A[randomInt(A.length)]}${a[randomInt(a.length)]}-${String(randomInt(1000, 9999))}-${A[randomInt(A.length)]}${a[randomInt(a.length)]}${randomInt(10)}`;
  appendFileSync('.env.secrets', `\n# 展示帳號共用密碼（npm run db:seed-demo 產生，2026/12/23）\nDEMO_PASSWORD=${password}\n`);
  console.log('已產生展示帳號密碼，存在 .env.secrets 的 DEMO_PASSWORD');
}

/* ---------- 帳號 ---------- */
const ACCOUNTS = [
  ['family5@example.com', 'family', '葉俊廷', '0911-205-318'], ['family6@example.com', 'family', '黃怡君', '0922-617-405'],
  ['family7@example.com', 'family', '蔡志明', '0933-728-156'], ['family8@example.com', 'family', '鄭雅文', '0955-381-627'],
  ['family9@example.com', 'family', '王俊傑', '0966-492-738'], ['family10@example.com', 'family', '周美華', '0977-503-849'],
  ['staff2@example.com', 'staff', '許社工', '0912-111-201'], ['staff3@example.com', 'staff', '江社工', '0912-111-202'], ['staff4@example.com', 'staff', '彭行政', '0912-111-203'],
  ['nurse3@example.com', 'nurse', '蘇護理師', '0912-222-301'], ['nurse4@example.com', 'nurse', '高護理師', '0912-222-302'], ['nurse5@example.com', 'nurse', '鍾護理師', '0912-222-303'],
  ['care3@example.com', 'care', '妮塔（Nita）', '0912-333-401'], ['care4@example.com', 'care', '阮氏梅（Mai）', '0912-333-402'], ['care5@example.com', 'care', '莉莎（Lisa）', '0912-333-403'],
  ['admin2@example.com', 'admin', '何主任', '0912-444-501'], ['admin3@example.com', 'admin', '溫組長', '0912-444-502'], ['admin4@example.com', 'admin', '曾資訊', '0912-444-503']
];
const CAN_ASSIGN = new Set(['nurse3@example.com']);   // 一位可分配承辦護理師（展示分配功能）
const users = []; for (let page = 1; ; page++){ const u = must(await db.auth.admin.listUsers({ page, perPage: 1000 }), '讀取帳號').users; users.push(...u); if (u.length < 1000) break; }
const ids = Object.fromEntries(users.map(u => [u.email, u.id]));
for (const [email, role, name, phone] of ACCOUNTS){
  if (!ids[email]) ids[email] = must(await db.auth.admin.createUser({ email, password, email_confirm: true, user_metadata: { name, phone, want: role } }), `建立 ${email}`).user.id;
  /* 角色直接寫 profiles（理由同 seed-test-data.mjs：Admin API 建帳號時 app_metadata 晚於觸發器） */
  must(await db.from('profiles').update({ role, want: role, status: '啟用', name, phone, can_assign_nurse: CAN_ASSIGN.has(email), must_change_password: false }).eq('id', ids[email]), `設定 ${email}`);
}
console.log(`帳號 ${ACCOUNTS.length} 個已就緒`);

/* ---------- 住民案件 ---------- */
const F = JSON.parse(gunzipSync(readFileSync('tests/unit/fixtures/parity.json.gz')));
const base = {}; for (const s of F.scenarios){ const c = s.input.c; if (c.id.startsWith('TEST-') && !base[c.no]) base[c.no] = s.input; }

/* 身分證字號（含正確檢查碼；首字母 F＝新北市，第 2 碼 1 男 2 女） */
const nidOf = (sex, body) => { const n = [1, 5]; const d = [sex, ...String(body).padStart(7, '0')].map(Number);
  const s = n[0] + n[1] * 9 + d.reduce((t, x, i) => t + x * (8 - i), 0); return `F${d.join('')}${(10 - s % 10) % 10}`; };

/* 樣板裡的日期（2026/11 中旬）整體往後 31 天，展示時是近期案件；出生日期等其他年份不動 */
const shift = json => json.replace(/\b2026([/-])(\d\d)\1(\d\d)\b/g, (m, sep, mo, d) => {
  const t = new Date(Date.UTC(2026, +mo - 1, +d + 31)); return [t.getUTCFullYear(), String(t.getUTCMonth() + 1).padStart(2, '0'), String(t.getUTCDate()).padStart(2, '0')].join(sep); });

/* 每位住民：樣板、案件編號、帳號對應、要替換的文字（長的寫前面，避免短字先被換掉）。
 * 只換「同一個值」的文字，所以摘要卡依據、初審快照裡的同一段文字會一起換，摘要卡不會被判定為資料已變更。
 * 用藥只換成同類藥（抗血小板／降血糖／降血壓），摘要卡的用藥提醒（rules/card.js HINT_RULES）才會一致。 */
const PEOPLE = [
  { tpl: 'T-A', no: 'C-0101', fam: 'family6@example.com', nurse: 'nurse3@example.com', staff: 'staff2@example.com', rel: '女兒',
    patient: { name: '黃清海', nid: nidOf(1, 3802651), birth: '1938-06-02' }, contact: ['黃怡君', '女兒', '0922-617-405'], label: '展示案件：待護理核對',
    rep: [['劉文雄', '黃清海'], ['文雄伯', '海伯'], ['劉建宏', '黃怡君'], ['中風、糖尿病', '巴金森氏症、攝護腺肥大'], ['聽收音機', '看布袋戲']] },
  { tpl: 'T-B', no: 'C-0102', fam: 'family7@example.com', nurse: 'nurse4@example.com', staff: 'staff2@example.com', rel: '兒子',
    patient: { name: '蔡秀琴', nid: nidOf(2, 4509183), birth: '1945-09-18' }, contact: ['蔡志明', '兒子', '0933-728-156'], label: '展示案件：待收治評估',
    rep: [['林玉蘭', '蔡秀琴'], ['玉蘭阿姨', '秀琴阿嬤'], ['劉建宏', '蔡志明'], ['中風後右側無力、高血壓、糖尿病', '失智症（中度）、骨質疏鬆、高血脂'],
      ['軟的稀飯', '魚湯麵線'], ['看連續劇', '摺紙、聽佛經'],
      ['腦中風後遺症（右側肢體無力）、高血壓、第二型糖尿病', '阿茲海默症（中度）、左髖骨折術後、骨質疏鬆症、高血脂症'], ['磺胺類藥物（蕁麻疹）', 'Penicillin（皮疹）'],
      ['Losartan 50 mg 每日一次 早餐後\nMetformin 500 mg 每日兩次 早晚餐後\nAspirin 100 mg 每日一次 早餐後', 'Donepezil 5 mg 每日一次 睡前\nAlendronate 70 mg 每週一次 早餐前\nAtorvastatin 10 mg 每日一次 睡前'],
      ['飯後服用', 'Alendronate 空腹服用，服藥後 30 分鐘內不可躺下']] },
  { tpl: 'T-C', no: 'C-0103', fam: 'family8@example.com', nurse: 'nurse5@example.com', staff: 'staff2@example.com', rel: '女兒',
    patient: { name: '鄭國雄', nid: nidOf(1, 3611274), birth: '1936-11-27' }, contact: ['鄭雅文', '女兒', '0955-381-627'], label: '展示案件：摘要卡待審核',
    rep: [['張榮發', '鄭國雄'], ['榮伯', '雄伯'], ['張家豪', '鄭雅文'], ['兒子', '女兒'], ['有點重聽，說話要大聲、放慢', '左耳重聽，說話要放慢'], ['請站在右邊說話', '請站在右邊、面對他說話'],
      ['高血壓、糖尿病、中風後左側無力', '慢性阻塞性肺病、心房顫動、高血壓'], ['阿斯匹靈、蝦子', '盤尼西林、花生'], ['9 月在浴室滑倒，沒有骨折', '10 月半夜下床時跌倒，右膝擦傷'],
      ['用助行器，要有人在旁邊', '使用四腳拐杖，要有人陪同'], ['飲料要加增稠劑', '喝水容易嗆，飲料要加增稠劑'], ['午飯後約 1 小時', '午餐後約 30 分鐘'], ['睡前要喝溫開水', '睡前要先上廁所'],
      ['半夜會起來上廁所', '夜間偶爾咳嗽醒來'], ['地瓜粥、蒸蛋', '虱目魚粥、豆花'], ['太硬的肉', '太油的食物'], ['聽台語老歌、下象棋', '看棒球轉播、泡茶聊天'], ['怕冷', '怕吵'],
      ['傍晚看不到家人時', '呼吸比較喘的時候'], ['握著手聊以前種田的事', '陪他聊以前跑船的事'], ['上班時間請先傳訊息', '白天請先傳訊息給女兒'],
      ['腦梗塞後遺症（左側肢體無力）、高血壓、第二型糖尿病', '慢性阻塞性肺病、心房顫動、高血壓'], ['Aspirin（氣喘）', 'Penicillin（呼吸困難）'],
      ['Clopidogrel 75 mg 每日一次 早餐後\nAmlodipine 5 mg 每日一次 早餐後\nMetformin 500 mg 每日兩次 早晚餐後\nAtorvastatin 20 mg 每日一次 睡前',
        'Apixaban 5 mg 每日兩次 早晚餐後\nBisoprolol 2.5 mg 每日一次 早餐後\nTiotropium 吸入劑 每日一次 早上\nAmlodipine 5 mg 每日一次 早餐後'],
      ['飯後服用；不可使用 Aspirin', '吸入劑用完要漱口；不可使用 Penicillin 類抗生素'], ['空腹血糖｜136｜mg/dL｜70–99｜H', '空腹血糖｜108｜mg/dL｜70–99｜H'],
      ['空腹血糖偏高，持續追蹤', '空腹血糖略高，持續追蹤'], ['心肺無明顯異常，未見活動性肺結核', '肺氣腫變化，未見活動性肺結核'], ['文字判讀：心電圖竇性心律', '文字判讀：心電圖心房顫動']] },
  { tpl: 'T-D', no: 'C-0104', fam: 'family9@example.com', nurse: 'nurse3@example.com', staff: 'staff3@example.com', rel: '兒子', care: ['care3@example.com', 'care5@example.com'],
    patient: { name: '王素珍', nid: nidOf(2, 4302147), birth: '1943-02-14' }, contact: ['王俊傑', '兒子', '0966-492-738'], label: '展示案件：摘要卡已開放',
    rep: [['吳月娥', '王素珍'], ['月娥阿姨', '素珍阿姨'], ['陳淑芬', '王俊傑'], ['女兒', '兒子'], ['客語', '台語'], ['高血壓、糖尿病、中風後右手無力', '高血壓、糖尿病、膝關節退化'],
      ['右手無力，需要協助切食物', '視力不好，需要協助擺放餐具'], ['走路要扶', '要使用助行器'], ['睡前聽廣播', '睡前要泡腳'], ['客家粄條（要切小段）', '菜頭粿（要切小塊）'],
      ['唱客家山歌、看電視劇', '唱卡拉OK、做手工藝'], ['放客家山歌', '陪她看以前的家庭相簿'], ['洗澡前要先告知', '換衣服前要先說明'],
      ['右側上肢無力，移位需一人協助；有跌倒風險', '雙膝退化、視力不佳，移位需一人協助；有跌倒風險'],
      ['腦中風後遺症（右側上肢無力）、高血壓、第二型糖尿病', '退化性膝關節炎、白內障（雙眼）、高血壓、第二型糖尿病'],
      ['Amlodipine 5 mg 每日一次 早餐後\nSitagliptin 100 mg 每日一次 早餐後\nClopidogrel 75 mg 每日一次 早餐後', 'Losartan 50 mg 每日一次 早餐後\nGlimepiride 2 mg 每日一次 早餐前\nAspirin 100 mg 每日一次 早餐後'],
      ['HbA1c｜7.1｜%｜4.0–5.6｜H', 'HbA1c｜7.6｜%｜4.0–5.6｜H']] },
  { tpl: 'T-D', no: 'C-0105', fam: 'family10@example.com', nurse: 'nurse4@example.com', staff: 'staff3@example.com', rel: '女兒', care: ['care4@example.com', 'care5@example.com'],
    patient: { name: '周金生', nid: nidOf(1, 3705309), birth: '1937-05-30' }, contact: ['周美華', '女兒', '0977-503-849'], label: '展示案件：摘要卡已開放',
    rep: [['吳月娥', '周金生'], ['月娥阿姨', '金生伯'], ['陳淑芬', '周美華'], ['高血壓、糖尿病、中風後右手無力', '高血壓、痛風、輕度失智'],
      ['右手無力，需要協助切食物', '吃飯速度慢，要提醒細嚼慢嚥'], ['走路要扶', '可扶牆慢走，遠距離坐輪椅'], ['睡前聽廣播', '睡前要喝熱牛奶'], ['客家粄條（要切小段）', '客家小炒（肉要切碎）'],
      ['唱客家山歌、看電視劇', '下象棋、聽客家廣播'], ['放客家山歌', '陪他聊以前開雜貨店的事'], ['洗澡前要先告知', '不喜歡別人突然碰他的頭'],
      ['右側上肢無力，移位需一人協助；有跌倒風險', '輕度失智、夜間會想下床，移位需一人協助；有跌倒風險'],
      ['腦中風後遺症（右側上肢無力）、高血壓、第二型糖尿病', '血管性失智症（輕度）、高血壓、痛風、第二型糖尿病'],
      ['Amlodipine 5 mg 每日一次 早餐後\nSitagliptin 100 mg 每日一次 早餐後\nClopidogrel 75 mg 每日一次 早餐後',
        'Valsartan 80 mg 每日一次 早餐後\nGliclazide 30 mg 每日一次 早餐前\nClopidogrel 75 mg 每日一次 早餐後\nAllopurinol 100 mg 每日一次 早餐後'],
      ['HbA1c｜7.1｜%｜4.0–5.6｜H', 'HbA1c｜6.8｜%｜4.0–5.6｜H']] }
];
/* 樣板裡的人員帳號 → 展示帳號 */
const ROLE_MAP = p => [['family3@example.com', p.fam], ['family2@example.com', p.fam], ['family@example.com', p.fam], ['nurse@example.com', p.nurse], ['staff@example.com', p.staff], ...(p.care ? [['care@example.com', p.care[0]]] : [])];

/* 樣板會先呼叫 reset_test_cases 刪除同編號的 T-A～T-D；展示案件不是種子案件、也不需要刪除，所以這裡略過那一步（其他呼叫照常） */
const noReset = new Proxy(db, { get: (t, k) => k === 'rpc' ? (fn, a) => fn === 'reset_test_cases' ? Promise.resolve({ data: [], error: null }) : t.rpc(fn, a)
  : typeof t[k] === 'function' ? t[k].bind(t) : t[k] });

const hasCase = async email => must(await db.from('cases').select('no').eq('family_id', ids[email]), '查詢案件').length > 0;
const nidUsed = async (nid, name) => { const r = must(await db.from('residents').select('name').eq('nid', nid).maybeSingle(), '查詢住民'); if (r && r.name !== name) throw new Error(`身分證 ${nid} 已被其他住民使用`); };

for (const p of PEOPLE){
  if (await hasCase(p.fam)){ console.log(`${p.fam} 已有案件，略過 ${p.patient.name}`); continue; }
  await nidUsed(p.patient.nid, p.patient.name);
  let json = JSON.stringify(base[p.tpl]);
  for (const [from, to] of [...ROLE_MAP(p), ...p.rep]) json = json.split(JSON.stringify(from).slice(1, -1)).join(JSON.stringify(to).slice(1, -1));
  const b = JSON.parse(shift(json));
  Object.assign(b.c, { no: p.no, relation: p.rel, patient: { ...b.c.patient, ...p.patient, chart: '' }, hospital: '仁愛示範醫院（虛構）',
    contacts: [{ name: p.contact[0], rel: p.contact[1], phone: p.contact[2] }], test: { label: p.label },
    docDue: '2027-01-06', ...(b.c.preDue ? { preDue: '2027-01-08' } : {}) });   // 期限放在展示日之後，畫面不會出現逾期
  if (p.care) b.c.card.caregivers = p.care;
  const left = JSON.stringify(b).match(/劉文雄|林玉蘭|張榮發|吳月娥|劉建宏|張家豪|陳淑芬|(?:family[23]?|nurse|staff|care)@example\.com/);
  if (left) throw new Error(`${p.patient.name}：樣板文字沒有換乾淨（${left[0]}）`);
  const { done } = await seedTestCases(noReset, [b]);
  console.log(`建立 ${done[0].no} ${done[0].name}（${p.label}）：${done[0].docs} 份文件、${done[0].versions} 個版本`);
}

/* family5：用申請人身分送出申請（和網站流程一樣，案件編號由資料庫產生），停在待行政確認 */
if (!(await hasCase('family5@example.com'))){
  const app = createClient(env.SUPABASE_URL, env.SUPABASE_ANON_KEY, opts);
  must(await app.auth.signInWithPassword({ email: 'family5@example.com', password }), 'family5 登入');
  const r = must(await app.rpc('create_application', { p_token: `demo-${Date.now()}`, p_name: '葉春桃', p_nid: nidOf(2, 4003127), p_birth: '1940-03-12',
    p_relation: '兒子', p_hospital: '仁愛示範醫院（虛構）', p_admit: '2027-01-20' }), '送出申請');
  console.log(`建立 ${r.no || ''} 葉春桃（剛送出申請、待行政確認）`);
  await app.auth.signOut();
} else console.log('family5 已有案件，略過 葉春桃');
console.log('完成');
