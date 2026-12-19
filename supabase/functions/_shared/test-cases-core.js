/* 自動產生：由 npm run functions:sync 從原始檔複製，請勿直接修改（改原始檔後重新同步）。 */
/* 種子測試案件 T-A～T-D 的建立邏輯（原型 v18 seedTestCase 的資料）：瀏覽器以外的兩個地方共用——
 *   npm run db:seed-cases（scripts/seed-test-cases.mjs，Node）
 *   系統管理「測試資料」頁的「恢復起始狀態」（Edge Function admin-testdata，Deno；副本由 npm run functions:sync 複製到 supabase/functions/_shared/）
 * 用法：await seedTestCases(db, bases, ['T-A'])；db 是 service role 的 Supabase client，bases 是原型的 4 筆測試案件（{ c, items }）。
 * 只限測試環境：刪除舊案件用 reset_test_cases（資料庫會檢查 org_settings.is_test，正式環境會拒絕）。
 * 回傳 { done: [{ no, name, flow, docs, versions }], removed: [被刪除的舊案件 id] }（舊案件的上傳檔案由呼叫端用 Storage API 刪除）。 */
export async function seedTestCases(db, bases, only = null){
  const must = (res, what) => { if (res.error) throw new Error(`${what}：${res.error.message}`); return res.data; };
  const done = [], removed = [];
  /* 原型時間「YYYY/MM/DD HH:MM」（台灣時間）→ ISO */
  const iso = st => st && /^\d{4}\/\d{2}\/\d{2} \d{2}:\d{2}/.test(st) ? st.slice(0, 16).replace(/\//g, '-').replace(' ', 'T') + ':00+08:00' : null;
  /* 原型帳號 id 是 email；正式版是 uuid */
  const profiles = must(await db.from('profiles').select('id, email, name'), '讀取帳號');
  const uid = e => { if (!e) return null; const p = profiles.find(x => x.email === e); if (!p) throw new Error(`找不到帳號 ${e}（請先執行 npm run db:seed）`); return p.id; };
  const nameOf = e => (profiles.find(x => x.email === e) || {}).name || '';
  const mapBy = o => o && typeof o === 'object' ? { ...o, ...(o.by ? { by: uid(o.by) } : {}) } : o;
  const catalog = Object.fromEntries(must(await db.from('doc_catalog').select('*'), '讀取文件清單').map(r => [r.key, r]));
  
  /* 建立時間：原型的測試案件都是同一分鐘送出，排序靠建立順序的毫秒差（後建立的排前面）；這裡每筆多加 1 秒，排序與原型相同 */
  const createdIso = (c, n) => iso(c.createdAt).replace(':00+08:00', `:${String(n).padStart(2, '0')}+08:00`);

  for (const [n, { c, items }] of bases.entries()){
    if (only && !only.includes(c.no)) continue;
    /* 1. 刪除舊的同編號測試案件（相關資料會一起刪除；操作紀錄只在測試環境、只對 T-A～T-D 放行，見 migrations/…000033） */
    removed.push(...must(await db.rpc('reset_test_cases', { p_nos: [c.no] }), `刪除舊的 ${c.no}`));
  
    /* 2. 住民（以身分證字號區分同一個人；已存在就沿用）與案件主檔 */
    const resident = must(await db.from('residents').upsert({ nid: c.patient.nid, name: c.patient.name, birth: c.patient.birth || null, chart_no: c.patient.chart || '' },
      { onConflict: 'nid' }).select('id').single(), `住民 ${c.patient.name}`);
    const row = must(await db.from('cases').insert({
      no: c.no, family_id: uid(c.familyId), relation: c.relation, resident_id: resident.id,
      flow_mode: c.flowMode, hospital: c.hospital || '', planned_admit: c.plannedAdmit || null, link_status: c.linkStatus,
      confirmed_at: iso(c.confirmedAt), confirmed_by: uid(c.confirmedBy),
      doc_due: c.docDue || null, pre_due: c.preDue || null,
      signed_at: iso(c.signedAt), signed_by: c.signedAt ? uid(c.signedBy) : null,
      created_at: createdIso(c, n), updated_at: createdIso(c, n)
    }).select('id').single(), `建立 ${c.no}`);
    const cid = row.id;
  
    /* 承辦護理師：只能由分配紀錄設定（2026/12/18 起分配紀錄是 detail.type＝'分配' 的操作紀錄，觸發器同步 cases.nurse_id）。
     * 原型的測試案件只有 nurseId、沒有分配歷程（畫面顯示「原始分配時間未記錄」），所以寫一筆標示 legacy 的舊資料分配紀錄 */
    const assignLog = (nurse, from, by, at, reason, legacy) => ({ case_id: cid, actor: by, actor_name: by ? nameOf(profiles.find(x => x.id === by)?.email) : '',
      action: '主責護理師分配紀錄：' + nameOf(profiles.find(x => x.id === nurse)?.email) + (legacy ? '（舊資料轉入）' : ''), family_visible: false, ...(at ? { at } : {}),
      detail: { type: '分配', nurse_id: nurse, ...(from ? { from_nurse_id: from } : {}), ...(reason ? { reason } : {}), ...(legacy ? { legacy: true } : {}) } });
    for (const h of c.assignHist || []) must(await db.from('audit_logs').insert(assignLog(uid(h.to), uid(h.from), uid(h.by), iso(h.at), h.reason || null, false)), '分配歷程');
    if (c.nurseId && !(c.assignHist || []).length) must(await db.from('audit_logs').insert(assignLog(uid(c.nurseId), null, null, null, '舊資料：分配時間未記錄', true)), '承辦護理師');
  
    /* 緊急聯絡人（2026/12/18 起存在 cases.contacts）與建立紀錄（原型 seedTestCase 寫入聯絡人與一筆「建立測試資料」操作紀錄） */
    const cts = (c.contacts || []).map(x => ({ name: x.name, rel: x.rel || '', phone: x.phone, updated_by: uid(c.familyId), updated_at: new Date().toISOString() }));
    if (cts.length) must(await db.from('cases').update({ contacts: cts }).eq('id', cid), '緊急聯絡人');
    must(await db.from('audit_logs').insert({ case_id: cid, actor: uid('admin@example.com'), actor_name: nameOf('admin@example.com'), role: 'admin', action: `建立測試資料：${c.test ? c.test.label : c.no}（僅供測試）`, family_visible: false }), '操作紀錄');
  
    /* 3. 個資同意 */
    if (c.consent) must(await db.from('consents').insert({ case_id: cid, ver: c.consent.ver || 1, signer_type: c.consent.signer, signer_name: c.consent.signerName || nameOf(c.consent.by),
      signed_by: uid(c.consent.by), signed_at: iso(c.consent.at), state: '有效', emergency: !!c.consent.emergency, photo: !!c.consent.photo }), '個資同意');
  
    /* 4. 文件（建立當時的清單設定快照＋核對項目）、需求判斷歷程、版本、護理確認欄位 */
    const docRows = Object.values(items).map(i => { const k = catalog[i.key] || {};
      return { case_id: cid, key: i.key, catalog_key: catalog[i.key] ? i.key : null, cat: i.cat, name: i.name, fam_name: k.fam_name || i.name, stage: i.stage, need: i.need, cond: i.cond || '',
        valid_days: i.validDays || null, medical: !!i.medical, inst: !!k.inst, nurse_decides: !!k.nurse_decides, sort: i.order || 0, cond_met: i.condMet ?? null,
        parts: k.parts || [] }; });   // 核對項目：建立當時的清單設定快照（2026/12/18 起存在 documents.parts）
    const docs = must(await db.from('documents').insert(docRows).select('id, key'), '文件');
    const docId = Object.fromEntries(docs.map(d => [d.key, d.id]));
    /* 需求判斷歷程（2026/12/18 起是 document_events 的「需求判斷」） */
    const needRows = Object.values(items).flatMap(i => (i.needHist || []).map(h => ({ document_id: docId[i.key], kind: '需求判斷', by: uid(h.by), note: h.note || null, at: iso(h.at),
      detail: { from_text: h.from || '', to_text: h.to || '', role: h.role || null } })));
    if (needRows.length) must(await db.from('document_events').insert(needRows), '需求判斷歷程');
    const vers = Object.values(items).flatMap(i => (i.versions || []).map(v => ({
      document_id: docId[i.key], v: v.v, uploaded_by: uid(v.by), uploaded_at: iso(v.at), phase: v.phase || 'received', provider: v.provider || null, note: v.note || null,
      file_name: `${i.name}（模擬文件）.jpg`, mime: 'image/jpeg', storage_path: null,
      user_date: v.userDate || null, date_prelim: v.aiDate || null,
      id_checked_by: v.idCheck ? uid(v.idCheck.by) : null, id_checked_at: v.idCheck ? iso(v.idCheck.at) : null, id_check_how: v.idCheck ? v.idCheck.how || null : null,
      date_confirmed: v.dateConfirmed || null, date_by: uid(v.dateBy), date_at: iso(v.dateAt),
      admin_ok: v.adminOk ?? null, nurse_ok: v.nurseOk ?? null, nurse_by: uid(v.nurseBy), nurse_at: iso(v.nurseAt),
      supp_src: v.supp ? v.supp.src || '' : null, supp_note: v.supp ? v.supp.note || null : null,
      from_document_id: v.fromItem ? docId[v.fromItem.id.split('_').pop()] : null, from_version: v.fromItem ? v.fromItem.v : null
    })));
    /* 沿用其他文件檔案的版本要在被沿用的版本之後寫入（外鍵） */
    const plain = vers.filter(x => !x.from_document_id), linked = vers.filter(x => x.from_document_id);
    if (plain.length) must(await db.from('document_versions').insert(plain), '文件版本');
    if (linked.length) must(await db.from('document_versions').insert(linked), '文件版本（沿用檔案）');
    /* 護理逐欄確認的內容：每欄一列（medical_facts） */
    const facts = Object.values(items).flatMap(i => (i.versions || []).filter(v => v.fields).flatMap(v => Object.entries(v.fields).map(([field, value]) => ({
      document_id: docId[i.key], version_v: v.v, field, value: String(value ?? ''), confirmed_by: uid(v.nurseBy || v.by), confirmed_at: iso(v.nurseAt || v.at) }))));
    if (facts.length) must(await db.from('medical_facts').insert(facts), '護理確認欄位');
  
    /* 5. 習慣卡：正式提交＋家屬草稿；護理初審歷程（審核完成那一筆附上當時的內容快照） */
    if (c.habit){
      must(await db.from('cases').update({ habit_draft: c.habit.data || {}, habit_rev: c.habit.rev || 0, habit_updated_at: iso(c.habit.updatedAt), habit_updated_by: uid(c.habit.updatedBy) }).eq('id', cid), '習慣卡草稿');   // 2026/12/19 起草稿存在 cases.habit_*
      /* 各區最後修改時間（原型 habit.secAt） */
      const secs = Object.fromEntries(Object.entries(c.habit.secAt || {}).map(([sec, x]) => [sec, { updated_at: iso(x.at), updated_by: uid(x.by) }]));
      if (Object.keys(secs).length) must(await db.from('cases').update({ habit_sections: secs }).eq('id', cid), '習慣卡各區修改時間');   // 2026/12/19 起存在 cases.habit_sections
      if (c.habit.sub) must(await db.from('habit_submissions').insert({ case_id: cid, rev: c.habit.sub.rev, n: c.habit.sub.n, data: c.habit.sub.data, submitted_by: uid(c.habit.sub.by), submitted_at: iso(c.habit.sub.at) }), '習慣卡提交');
    }
    if (c.habitReview){
      const done = c.habitReview.done;
      /* 2026/12/18 起審核紀錄附在被審核的那一次提交（habit_submissions.reviews） */
      const rows = (c.habitReview.hist || [c.habitReview]).map((h, n) => {
        const isDone = done && h.state === '審核完成' && h.rev === done.rev && h.at === done.at;
        return Object.fromEntries(Object.entries({ seq: n + 1, rev: h.rev, state: h.state, note: h.note || null, reviewed_by: uid(h.by), reviewed_at: iso(h.at), diff_res: h.diffRes || null,
          snap: isDone ? done.snap : null, med_snapshot: isDone ? done.med : null }).filter(([, v]) => v !== null));
      });
      for (const rev of [...new Set(rows.map(r => r.rev))])
        must(await db.from('habit_submissions').update({ reviews: rows.filter(r => r.rev === rev).map(({ rev: _r, ...r }) => r) }).eq('case_id', cid).eq('rev', rev), '習慣卡初審');
    }
  
    /* 6. 收治評估 */
    if (c.assessment){ const a = c.assessment;
      must(await db.from('assessments').insert({ case_id: cid, mode: a.mode || c.flowMode, result: a.result, move: a.move || null, behav: a.behav || null, iso: a.iso || null, reason: a.reason || null, by: uid(a.by), at: iso(a.at) }), '收治評估'); }
  
    /* 7. 照顧摘要卡與開放對象 */
    if (c.card){ const k = c.card;
      const content = Object.fromEntries(Object.entries(k).filter(([key]) => !['status', 'v', 'ts', 'caregivers', 'by', 'at', 'review', 'basis'].includes(key)));
      must(await db.from('care_cards').insert({ case_id: cid, v: k.v || 1, status: k.status, content, basis: k.basis || {}, review: k.review ? mapBy(k.review) : null,
        opened_by: uid(k.by), opened_at: iso(k.at) }), '摘要卡');
      if ((k.caregivers || []).length) must(await db.from('care_card_caregivers').insert(k.caregivers.map(e => ({ case_id: cid, v: k.v || 1, caregiver_id: uid(e) }))   /* 2026/12/19 主鍵改為（案件, 版本） */), '摘要卡開放對象');
    }
    done.push({ no: c.no, name: c.patient.name, flow: c.flowMode, docs: docs.length, versions: vers.length });
  }
  return { done, removed };
}
