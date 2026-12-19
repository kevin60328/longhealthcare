# 資料庫設計說明

> 給組員與接手的人看的：資料表之間的關聯、正規化做到哪裡、哪些地方是刻意保留的例外、資料庫本身會擋下哪些錯誤。
> 實際定義以 `supabase/migrations/` 為準（依檔名順序套用）。最後更新：2026/11/22（000019，階段 5）。

## 1. 正規化原則

- **至少第三正規化（3NF）**：每個欄位只描述所在那張表的主體；同一個事實只存一個地方。
- **資料之間一律用外鍵關聯**，包含「某文件第幾版」「第幾次提交」這類複合關聯；指向其他資料的 id 不放在 JSON 裡。
- **一個欄位只放一個值**：歷程、清單一律拆成獨立資料表，一筆一列。
- 2026/11/21 依使用者要求調整（`000007_normalize.sql`），既有資料已轉換。

## 2. 資料表與關聯

箭頭表示外鍵（子表 → 母表）。

### 人員與設定
| 資料表 | 內容 | 關聯 |
|---|---|---|
| `profiles` | 帳號、角色、狀態、手機 | → `auth.users`（Supabase 登入帳號） |
| `org_settings` | 機構設定（只有一列） | |
| `system_env` | 這個資料庫是不是測試環境（只有一列；migration 寫「否」，`npm run db:seed` 對測試專案改成「是」；測試資料功能只在「是」時可用，階段 9） | |
| `partner_hospitals` | 合作醫院，一院一列 | |
| `doc_catalog` | 內建文件清單（24 項）＋只在需要時加入的代理權證明（`on_demand`：監護／輔助宣告裁定書、代理權授權證明） | |
| `doc_catalog_parts` | 文件的核對項目（例如體檢的 CBC、肝功能） | → `doc_catalog` |

### 住民與案件
| 資料表 | 內容 | 關聯 |
|---|---|---|
| `residents` | 住民：身分證字號（唯一）、姓名、生日、病歷號 | |
| `resident_conflicts` | 送出申請時身分證字號已有不同的住民資料（申請未建立），待行政確認 | → `residents`、`profiles`（申請人、處理者） |
| `cases` | 入住申請案件 | → `residents`、`profiles`（家屬、確認者、承辦護理、簽約者、結案者） |
| `case_assignments` | 承辦護理分配歷程 | → `cases`、`profiles` |
| `contacts` | 緊急聯絡人 | → `cases` |
| `consents` | 個資同意（每次簽署一列） | → `cases`、`profiles`、`documents`（代理權證明） |
| `case_visits` | 參訪：每案一筆目前狀態（修改經過記在操作紀錄） | → `cases`、`profiles` |
| `case_deposits` | 保證金：每案一筆目前狀態（只記錄，不處理付款） | → `cases`、`profiles` |
| `retention_holds` | 延長保存 | → `cases`、`profiles` |

### 文件
| 資料表 | 內容 | 關聯 |
|---|---|---|
| `documents` | 案件的每一份文件 | → `cases`、`doc_catalog`（個案新增的 `custom_`／`extra_` 文件除外） |
| `document_parts` | 這份文件的核對項目 | → `documents` |
| `document_versions` | 每次上傳一個版本 | → `documents`、`profiles`（上傳、身分核對、日期確認、護理核對）、`document_versions`（沿用其他文件的檔案） |
| `document_need_changes` | 文件需求判斷歷程（需要／不需要） | → `documents`、`profiles` |
| `document_need_asks` | 行政請護理重新判斷 | → `documents`、`profiles` |
| `document_reminders` | 一般提醒（不是補件），一次一列 | → `documents`、`profiles` |
| `document_returns` | 退回 | → `document_versions`（文件＋版本）、`profiles` |
| `document_requests` | 正式補件，一次一列 | → `documents`、`profiles`（提出、關閉）、`document_requests`（被下一次補件取代：`superseded_by`） |
| `document_views` | 行政打開醫療類文件的紀錄（每人每版本一列；Storage 讀取權限也依此放行） | → `document_versions`、`profiles` |
| `review_drafts` | 護理核對草稿 | → `document_versions` |
| `ocr_runs` | AI 辨識結果 | → `document_versions` |
| `medical_facts` | 護理逐欄確認的醫療資料，一欄一列 | → `document_versions`、`profiles` |
| `assessment_items` | 收治評估「需補充」時指定的文件（階段 7） | → `assessments`、`documents` |

### 護理、習慣卡、摘要卡
| 資料表 | 內容 | 關聯 |
|---|---|---|
| `diagnoses` | 診斷清單（逐筆） | → `cases`、`document_versions`（來源） |
| `diagnosis_changes` | 診斷變更歷程 | → `diagnoses`、`profiles` |
| `habit_cards` | 習慣卡草稿（`draft_rev`＝第幾次修改） | → `cases` |
| `habit_card_sections` | 習慣卡各區最後修改 | → `habit_cards`、`profiles` |
| `habit_submissions` | 習慣卡正式提交（rev 遞增） | → `cases`、`profiles` |
| `habit_reviews` | 護理初審 | → `habit_submissions`（案件＋rev）、`profiles` |
| `assessments` | 收治評估（含協調紀錄） | → `cases`、`profiles` |
| `care_cards` | 照顧摘要卡（版本化） | → `cases`、`profiles` |
| `care_card_caregivers` | 摘要卡開放給哪些照服員 | → `care_cards`、`profiles` |

### 通知與紀錄
| 資料表 | 內容 | 關聯 |
|---|---|---|
| `notices` | 給家屬的通知 | → `cases`、`profiles` |
| `mail_jobs` | Email 通知工作 | → `cases`（申請確認）**或** `document_requests`（補件通知），兩者擇一 |
| `mail_attempts` | 每次寄送嘗試 | → `mail_jobs`、`profiles`（操作人） |
| `audit_logs` | 操作紀錄（只能新增） | → `cases` |

## 3. 刻意保留的例外（有理由，不是遺漏）

| 位置 | 為什麼保留 |
|---|---|
| `documents.custom_why`、`custom_where` | 只有個案新增的文件（不在文件清單）才有，清單內的文件從 `doc_catalog` 讀，約束保證兩者不並存（000023、000025）。 |
| `documents` 的名稱、類別、有效天數等 | **建立當時的快照**。管理員之後修改文件清單，只影響新的申請，進行中案件的規則不會被改掉（與原型、HANDOFF 9.2「改設定只影響之後新建的申請」一致）。另有外鍵 `catalog_key` 連回文件清單。 |
| `document_parts` | 同上，核對項目的快照。 |
| `cases.nurse_id` | 等於 `case_assignments` 最新一筆。保留是因為每次權限檢查都要用；**只能由新增分配紀錄改變**，觸發器保證永遠一致，直接修改會被擋下。 |
| `documents.cond_met` | 文件「目前」是否需要，是案件狀態本身；變更過程另記在 `document_need_changes`。 |
| `mail_jobs.status`、`claim_*` | Email 工作目前的狀態與認領資訊（狀態機），不是由寄送紀錄推得。 |
| `audit_logs.actor_name` | 操作當時的姓名快照，帳號改名或刪除後紀錄不變；因此 `actor` 不設外鍵。 |
| `document_versions.review`、`dx_rows`（階段 7；`labs` 已於 000055 刪除） | 護理核對完成**當時**的逐欄紀錄（原始值、AI 第幾次、修改歷程）、病摘逐筆診斷：核對完成後不再修改的快照。確認後的醫療資料本身仍一欄一列存在 `medical_facts`，診斷逐筆存在 `diagnoses`。 |
| jsonb 欄位：習慣卡內容、習慣卡審核快照、摘要卡內容與依據、身分核對明細、核對草稿、AI 原始結果 | 內容是「當時的整份表單或快照」，不含指向其他資料的 id，也不會被拆開查詢。 |

## 4. 資料庫本身會擋下的錯誤

畫面以外（直接呼叫 API、寫錯程式）也擋得住，`tests/rls/basic.test.js` 逐項測試：

- 指向不存在的資料（所有外鍵，包含「文件第幾版」「第幾次提交」）
- 同一身分證字號建立第二位住民；同一位住民同時有兩筆未結案的案件（`cases_one_open_per_resident`，000037）；同一案件同一種文件建立兩次；同一文件同時有兩筆開啟中的補件
- 直接修改 `cases.nurse_id`、新案件直接指定承辦護理師
- 分配給非護理人員、更換承辦人沒有填原因
- 摘要卡開放給照服員以外的人
- 不在文件清單的文件 key 不是 `custom_`／`extra_`；清單內的文件另存準備說明（000025 修正：空值比較原本會被當成通過）
- Email 工作同時指向案件與補件，或兩者都沒有
- 修改或刪除操作紀錄（連 service role 也不行；例外只有 `purge_test_data` 執行期間、只限自動測試帳號的紀錄，以及 `reset_test_cases` 執行期間、只限測試環境的 T-A～T-D）
- **跨案件的矛盾資料**（000010）：代理權證明、診斷來源文件、沿用的文件檔案，都必須屬於同一個案件（前兩者用「文件＋案件」複合外鍵，第三個用觸發器）
- **文字太長**（000043、000044，2026/12/07）：使用者可輸入的文字欄位都有長度上限（CHECK，名稱以 `_len` 結尾，畫面顯示「輸入的文字太長」）：姓名 100、電話 30、說明／原因 2000、習慣卡 3 萬、核對草稿 30 萬、照顧卡 10 萬字等；`tests/rls/input-guard.test.js`
- **預計入住日早於今天**（000043，只限家屬送出申請；行政修改不限制）
- **格式不正確**（000045，2026/12/12 角色情境測試報告）：CHECK 名稱以 `_fmt` 結尾，畫面顯示「輸入的格式不正確」。同意書簽署人姓名至少 2 字且含中英文字（`consents_signer_name_fmt`）；緊急聯絡人與機構電話須為手機 10 碼或市話含區碼、分機用 #（`public.phone_ok`，`contacts_phone_fmt`、`org_settings_phone_fmt`）；機構名稱不能空白（`org_settings_name_fmt`）；病歷號只能英數與減號（`residents_chart_no_fmt`）；不需要參訪時狀態不能是已預約／已完成（`case_visits_need_status_fmt`）。`save_visit` 另擋「新設定或改日期的已預約早於今天」
- **客戶規則**（000046、000047，2026/12/12）：姓名至少 2 字且含中英文字（`public.name_ok`，`profiles_name_fmt`、`residents_name_fmt`、`contacts_name_fmt`）；`create_application` 檢查年齡 18～120 歲、預計入住日 7 天後～6 個月內；觸發器 `cases_admit_guard` 讓登入使用者不能把預計入住日改成早於今天（日期沒變不檢查，service role 不受限）；`coordinate` 延後須晚於原日期；`reopen_declined` 讓申請人把「不同意」結案的案件重新開啟（操作紀錄保留）；`add_retention_hold` 期限明天起、最長 10 年，「其他」需填說明。
- **兩台裝置同時改同一份草稿**（000043）：`save_habit_section`、`save_review_draft` 帶 `p_expect`（畫面載入時的最後儲存時間），不符就擋下，不默默蓋掉
- **已作廢的登入**（000044，2026/12/07 第二輪程式碼審查）：改密碼登出其他裝置、管理員重設臨時密碼、按登出之後，那個登入的存取權杖不能再呼叫資料 API（PostgREST pre-request `check_session`，回 401／`PT401`）也不能讀寫檔案（Storage policy 加 `session_ok()`）。判斷方式：JWT 的 `session_id` 還在 `auth.sessions`。匿名與 service role 不檢查

## 5. 寫入方式（RPC，一個交易內完成）

| 階段 | RPC | 內容 |
|---|---|---|
| 2 | `record_login`、`update_my_phone`、`password_changed` | 帳號 |
| 3 | `mark_notices_read`、`set_notify_email` | 通知 |
| 4 | `create_application` | 住民（同身分證字號不同資料 → 不建立，寫 `resident_conflicts`；資料相同但這位住民已有未結案的案件 → 不建立，000037）＋案件＋文件＋核對項目＋申請確認通知＋操作紀錄；同一申請識別碼不重複建立 |
| 4 | `sign_consent`、`withdraw_consent`、`decline_consent` | 個資同意；非本人簽署時加入代理權證明文件 |
| 4 | `save_contacts`、`save_habit_section`、`submit_habit`、`resend_apply_mail` | 聯絡人、習慣卡、申請確認通知 |
| 4 | `resolve_resident_conflict` | 行政處理住民資料不一致 |
| 5 | `confirm_case`、`reject_application` | 確認並轉交護理（設定繳交期限、通知家屬）／不受理 |
| 5 | `assign_nurse` | 指定或更換承辦（帶畫面看到的舊承辦人，防止同時分配；更換要原因） |
| 5 | `verify_proxy`、`record_signing`、`close_case`、`coordinate`、`update_admit`、`save_visit` | 代理權核實、簽約、結案、協調、入住日、參訪與保證金 |
| 5 | `set_document_need`、`ask_nurse_need` | 行政判斷視情況繳交文件、請護理重新判斷 |
| 6 | `submit_version`、`reuse_file`、`submit_inst_version` | 家屬上傳新版本（檔案須已在 Storage、位置與版本相符）、沿用體檢報告或其他文件的檔案、行政上傳機構文件 |
| 6 | `staff_receipt`、`mark_id_pending`、`confirm_doc_date` | 收件核對、身分待確認、確認日期；狀態改變後自動處理補件（確認過期建立系統補件、確認符合關閉補件） |
| 6 | `request_documents`、`remind_document`、`add_case_document`、`close_request_fix` | 要求補件（全部檢查通過才寫入）、一般提醒、新增個案文件、補寫補件關閉紀錄 |
| 6 | `open_document_file` | 取得檔案位置；行政打開醫療類文件記錄一次 |
| 7 | `set_nurse_need` | 管路、傷口、吞嚥是否需要（只限承辦護理師）；判斷需要時自動建立補件，改判不需要時關閉未完成的補件，並回覆行政的重新判斷請求 |
| 7 | `save_review_draft`、`complete_review`、`return_document` | 逐欄核對草稿（文件＋版本）、完成核對（寫入醫療資料、核對紀錄，同一交易同步逐筆診斷）、退回補件 |
| 7 | `save_supp` | 護理補充評估（醫院沒有提供獨立紀錄時；記錄來源，不當成醫院文件） |
| 7 | `dx_import`、`dx_save`、`dx_resync` | 診斷清單（ICD-10-CM 只檢查格式；修改要帶畫面看到的原文，防止同時修改） |
| 7 | `review_habit` | 習慣卡初審（以資料庫的正式提交為快照；版本不符擋下） |
| 8 | `open_care_card`、`revise_care_card`、`discard_care_card`、`stop_care_card` | 照顧摘要卡：開放（第一次新增；修訂時草稿轉開放、舊版標示已取代，同一交易；檢查開放條件 `card_allowed` 與照服員身分）、修訂草稿、放棄、停用 |
| 8（後端） | `resume_care_card_as` | 重新開放：由 Edge Function care-card 先用規則 cardChanged 確認停用期間依據沒有改變，再以 service role 呼叫（000032；舊的 `resume_care_card` 已收回一般使用者權限） |
| 8 | `case_cards` | 承辦護理師讀取草稿與歷史版本內容 |
| 8（後端） | `my_care_card` | 照服員讀自己的卡（Edge Function care-card 以 service role 呼叫，另依規則算出依據變更的欄位） |
| 7 | `save_assessment` | 收治評估／入住前確認；每次送出前重新檢查承辦、利益衝突、文件齊全（`docs_ready`）、習慣卡初審（`habit_gate`）、簽約、目前沒有有效評估 |
| 6（後端） | `ensure_req_mail`、`claim_mail_job`、`release_mail_job`、`finish_mail_job`、`req_event`、`ocr_start`、`ocr_finish` | 只給 Edge Function（send-mail、ocr）以 service role 呼叫 |
| 9 | `approve_account`、`reject_account`、`set_account_status`、`set_account_role`、`set_assign_permission` | 帳號審核、停用／啟用、變更角色（回傳要改派的案件數；離開護理角色時取消案件分配權限）、案件分配權限（只限護理人員）；只限啟用中的管理員，不能修改自己 |
| 9 | `update_org_settings` | 機構設定與合作醫院清單（帶畫面看到的版本號，防止兩位管理員同時修改；天數範圍檢查） |
| 9 | `admin_archive_list`、`add_retention_hold`、`admin_mail_issues` | 結案清單（含延長保存）、延長保存、寄送異常（寄送失敗、寄送中逾時、待寄送超過 10 分鐘、補件沒有通知工作） |
| 9（後端） | `mark_password_reset` | Edge Function admin-users 用 Auth Admin API 設定臨時密碼後，標示「首次登入要改密碼」並記操作紀錄 |
| 9（後端） | `archive_targets`、`archive_case_as` | Edge Function admin-archive：先列出要刪的檔案（延長保存中、未結案、已封存都擋下）→ Storage 刪除 → 版本標示已刪除、刪除核對草稿與 AI 結果、案件標示封存；檔案刪除失敗時狀態記「處理未完成」 |
| 9（後端） | `reset_test_cases` | Edge Function admin-testdata 與 `npm run db:seed-cases`：只在測試環境（`is_test_env()`）、只限 T-A～T-D，刪除後由腳本重建 |
| 測試 | `purge_test_data` | 只有後端金鑰能執行；只刪自動測試帳號（e2e-／rls-…@example.com）的案件與紀錄（回傳案件 id，檔案由腳本刪除） |

每個 RPC 都會先檢查身分與案件狀態，失敗就整筆不寫入。

## 6. 實際檢查結果（2026/11/21，直接查詢雲端測試專案）

- 35 張資料表、81 個外鍵；陣列欄位 0 個。**2026/11/28 清理後：41 張資料表、96 個外鍵**（見第 10 節）。（階段 6 之後：多了 `document_views`；`mail_jobs.claim_by` 改成帳號外鍵；`document_requests` 加 `superseded_by`、`closed_by` 外鍵；`mail_attempts.by` 外鍵）
- 編號類欄位沒有外鍵的只有：`audit_logs.actor`（刻意，見第 3 節）、`care_cards.v`、`document_versions.v`（版本號本身）、`org_settings.rev`（設定修改次數）。
- jsonb 欄位 11 個，全部是第 3 節列出的快照或表單內容。

## 7. 與業務規則同一套判斷的資料庫函式（階段 6）

`doc_status()`（文件狀態）、`doc_done()`、`req_event()`（補件事件是否開啟）、`docs_ready()`（文件齊全，階段 7）是 `js/modules/rules/core.js` 的 `status`、`isDone`、`mailReqEvent`、`docsReady` 的資料庫版本，給 RPC 檢查狀態、給 send-mail 判斷要不要寄。
規則改了兩邊都要改；`tests/rls/documents.test.js`、`assessment.test.js` 會把所有進行中案件的每一份文件、每一筆補件、每一個案件拿兩邊逐筆比對，不一致就失敗。
`habit_gate()`（習慣卡初審通過）與 `confirmed_field()`（已確認醫療資料）對應 `habitGate`、`confirmedField`：最新一次正式提交已審核完成，而且審核當時的過敏、管路、吞嚥快照與現在相同（000030）。

## 8. 檔案（Storage）

私有 bucket `case-files`，路徑 `<案件 id>/<文件 key>/v<版本>-<隨機 id>.<副檔名>`。讀取與上傳的 policy 用 `can_read_file`、`can_upload_file`，判斷方式與資料表相同，另外要求登入沒有被作廢（`session_ok()`，000044）；不開放修改與刪除。
行政讀取醫療類（B、C、D 類）檔案前必須先經過 `open_document_file`（寫 `document_views` 與操作紀錄），否則 Storage 拒絕。
測試資料清除時由 `scripts/clean-test-data.mjs` 用 Storage API 刪除測試案件的檔案。
封存（階段 9）由 Edge Function `admin-archive` 以 Storage API 刪除案件的原始檔案（每批 100 個），資料庫只保留版本紀錄並標示 `file_removed`；恢復測試案件 T-A～T-D 時，`admin-testdata` 與 `seed-test-cases.mjs` 會刪除舊案件上傳過的檔案。

## 9. 讀取方式

前端只能讀，資料列由 RLS 依角色過濾（`000002_rls.sql`、`000007` 的新表）。案件與文件的完整判斷資料由 `get_case_models()` 一次回傳（`000008`），函式內檢查權限，並對沒有權限看內容的文件只回傳狀態欄位。寫入一律走各階段的 RPC（一個交易內檢查權限、狀態並記錄操作紀錄）。

## 10. 資料庫清理（2026/11/28，migration 000035）

使用者與同事提出：資料表裡每個欄位、每條關聯都要說得出用途。做法是逐欄比對網頁程式、Edge Functions、資料庫函式與權限規則（只讀檢查 403 個欄位、100 個外鍵），再依結果處理：

| 項目 | 處理 | 理由 |
|---|---|---|
| `assessments.notified_at` | 刪除 | 從未寫入。送出評估時在同一交易寫通知，通知時間就是通知的建立時間 |
| `audit_logs.detail` | 刪除 | 從未寫入，操作內容一律寫在 `action` |
| `documents.deleted_at` | 刪除 | 系統沒有刪除文件的功能（文件與歷程都要保留，不需要的文件用「本案不需要」處理）；16 個函式的「未刪除」條件一併移除 |
| `profiles.phone_updated_at`、`password_changed_at` | 刪除 | 只寫不讀；改電話、改密碼的時間已記在操作紀錄 |
| `cases.archived_by` | 刪除 | 只寫不讀；封存者已記在操作紀錄 |
| `diagnoses.synced_at` | 刪除 | 只寫不讀，沒有業務用途 |
| `ocr_runs`、`review_drafts` 單獨指向文件的外鍵 | 刪除 | 版本必填，「文件＋版本」外鍵已保證文件存在 |
| `document_returns` 單獨指向文件的外鍵 | 版本改為必填後刪除 | 退回一定針對某個版本 |
| `diagnoses` 單獨指向文件的外鍵 | 刪除（原本已有規定 `diagnoses_source`：來源文件與版本同時有或同時沒有；000035 誤加的重複規定由 000036 移除） | 人工新增的診斷兩者皆無；有來源時由「文件＋版本」「文件＋案件」外鍵保證 |
| `profiles.last_login_at` | 保留，**帳號管理顯示「最後登入」** | 管理員據此找出很久沒使用、應停用的帳號（存取控管） |
| `diagnoses.added_by`、`diagnosis_changes` | 保留，**診斷清單顯示「診斷修改歷程」** | 醫療資料的新增與修改要能追溯 |
| `resident_conflicts.resolved_by`、`resolution` | 保留，**行政「已完成」顯示已處理的住民資料不一致** | 處理結果的紀錄 |

看起來重複但保留的外鍵：`consents`、`diagnoses` 的「→ 案件」（另一條複合外鍵的欄位可能是空的）、`habit_reviews` 的「→ 案件」（刪除案件時靠它連帶刪除審核紀錄）。
沒有外鍵但不是遺漏：`audit_logs.actor`（第 3 節）、`mail_jobs.send_key`／`mail_attempts.send_key`（防重複寄送的識別碼，不是關聯）。


## 11. 畫面用詞統一（2026/12/01，migration 000038）

只改資料庫函式產生的訊息文字（錯誤訊息、新的操作紀錄與通知）：指系統申請人帳號的「家屬」改為「申請人」、護理分配的「承辦護理師」改為「主責護理師」、「照服員」改為「照顧服務員」。資料結構、判斷邏輯與內部值都不變（結案類型「家屬放棄或逾期未簽」、結案原因「家屬撤回同意」、資料來源「與家屬會談」保留）；已寫入的操作紀錄與通知維持原文。

## 12. 外鍵索引與「AI 寫資料庫常見問題」檢查（2026/12/02，migration 000039）

**檢查**：依網路上整理的 AI 產生資料庫常見問題，直接查詢雲端測試專案（只讀）逐項確認：

| 項目 | 結果 |
|---|---|
| 沒開 RLS 的資料表／開了 RLS 但沒有規則 | 0／0 |
| 規則用 `auth.role()`（應用 `auth.uid()`） | 0 |
| 規則寫成 `true` | 5，都是刻意公開的設定表：`org_settings`（登入頁要顯示機構名稱與電話，未登入可讀，沒有敏感欄位）、`doc_catalog`、`doc_catalog_parts`、`partner_hospitals`、`system_env`（已登入可讀） |
| SECURITY DEFINER 函式沒固定 `search_path` | 0 |
| 已登入可直接呼叫的 SECURITY DEFINER 函式沒有權限檢查 | 75 個中 1 個：`is_test_env()`（只回傳是否測試環境，沒有風險） |
| 未登入（anon）可執行的函式 | 13 個：RLS 用的判斷函式（未登入時一律回答否）、觸發器函式、固定文字、電話格式整理；不洩漏資料。正式上線前可收回 anon 的執行權限多一層保險 |
| 檢視表略過 RLS／動態組 SQL 字串（SQL 注入） | 0／0 |
| 檔案空間 | `case-files` 私有，20MB，限照片與 PDF |
| 沒有時區的時間、浮點數金額、沒有主鍵的表 | 0／0／0 |
| migration 檔與資料庫紀錄一致 | 一致（39／39） |
| **外鍵欄位沒有索引** | **補索引前 70 個**（單一欄位 63、多欄位 7） → 000039 補上，**補後 0 個** |

**000039 內容**：只新增 69 個索引（`habit_reviews.case_id` 由 `(case_id, rev)` 的多欄位索引涵蓋），不改資料、欄位、權限與函式。用途：依外鍵查詢、刪除或修改被參照的資料時不必整張表逐筆檢查；目前資料少感覺不出來，正式上線後案件多時有差。撤回方式：drop 這些索引。

## 13. 資料表設計原則（2026/12/04 使用者與同事討論後決定）

起因：同事指出 AI 會為了方便替每張表多加 id，即使本來就有唯一識別（例如 `document_versions` 的「文件＋第幾版」、`consents` 的「案件＋第幾版」，id 完全沒被其他表參照）。決定採「核心與稽核嚴格、靜態設定極簡」：

| 對象 | 原則 |
|---|---|
| 多對多中介表 | 不另加 id，用複合主鍵（目前 `care_card_caregivers`、`document_views`、`assessment_items` 已符合） |
| 本身就唯一、不會變、不是個資、不會出現在網址的欄位組合 | 直接當主鍵與外鍵，不另加 id |
| 歷程與稽核資料（分配歷程、修改歷程、退回、提醒、寄信嘗試、操作紀錄等） | **維持獨立資料表＋外鍵**，不改成 JSONB（稽核不可竄改、「誰做的」要有外鍵保證） |
| 帳號 `profiles` | UUID 主鍵（= Supabase Auth 的 id） |
| 住民身分證字號、案件編號 | 一般欄位＋UNIQUE；主鍵用 UUID（保護個資、網址不可猜、可更正） |
| 沒有稽核需求的靜態設定、下拉選單、固定狀態碼 | TEXT（加 CHECK）／ENUM 或前端常數，**不建代碼表與 id**（目前 32 個狀態欄位已是 TEXT＋CHECK，沒有代碼表） |
| 1 對 1、不會單獨查詢的從屬資料 | 可併入主表或用 JSONB（不可用於歷程與稽核資料） |

依此原則待整理的項目（分批進行，每批跑完整測試）：
1. ✅ **已完成（migration 000040，2026/12/04）**：`document_versions` 主鍵改為 (document_id, v)、`consents` 主鍵改為 (case_id, ver)，刪除未使用的 id（資料 40 筆版本、5 筆同意書都保留；指向文件版本的 7 個外鍵原樣加回）。**用到這兩個 id 的函式共 17 個**（最初只找到 4 個，逐行掃描「整列變數.id」後才找齊）：`complete_review`、`staff_receipt`、`mark_id_pending`、`confirm_doc_date`、`doc_status`、`dx_resync`、`dx_synced`、`request_documents`、`return_document`、`reuse_file`、`save_assessment`、`save_review_draft`、`set_nurse_need`、`staff_doc_case`、`consent_state`、`withdraw_consent`、`verify_proxy`；多數是用「v.id is null」判斷有沒有這份版本，改成「v.v is null」。tests/rls/admin.test.js 新增「自然鍵（000040）」檢查。
2. `partner_hospitals` 併入 `org_settings`（HANDOFF 8.1 原本就是機構設定的清單）。
3. 其他候選（待使用者決定）：`care_cards` 改 (case_id, v)（連帶 `care_card_caregivers`）、`resident_conflicts` 改 (family_id, apply_token)、`case_deposits`／`case_visits` 併入 `cases`、`contacts` 改 JSONB。

## 14. 分級設計原則（2026/12/04 使用者提出，取代第 13 節的寫法；實作項目待決定）

| 級別 | 對象 | 規則 |
|---|---|---|
| 第一級：嚴格合規與核心主體 | 人員身分、個案主檔、權限歸屬、不可竄改的稽核歷程（分配紀錄、異動紀錄） | 獨立建表、UUID 主鍵、完整外鍵（長照稽核與 Supabase RLS） |
| 第二級：業務快照與多題表單 | 單次事件內的大量明細、評估量表勾選題項、歷史當下的快照；不需要跨表獨立查詢 | 合併進主表的 JSONB 欄位，不拆子表、不加無意義的 id |
| 第三級：靜態選項與狀態碼 | 變動極低、無稽核追蹤需求的下拉選單（性別、案件狀態、教育程度、聯絡人關係） | 欄位直接用具語意的英文代碼或 ENUM，嚴禁代碼表與 id |

**目前 41 個資料表對照**（2026/12/04 檢查）：

| 級別 | 已符合 | 依原則可調整 | 與現況衝突、待決定 |
|---|---|---|---|
| 第一級 | `profiles`、`cases`、`residents`、`documents` 為 UUID＋外鍵；歷程表皆為獨立表＋外鍵 | — | 歷程表（`audit_logs`、`case_assignments` 等 11 個）主鍵是流水號 bigint，不是 UUID；`consents` 屬「權限歸屬」，但 000040 剛改為 (case_id, ver) |
| 第二級 | 摘要卡內容、習慣卡提交、核對草稿、OCR 結果、核對紀錄已是 JSONB | `habit_card_sections` → 併入 `habit_cards` 的 JSONB；`document_parts`／`doc_catalog_parts` → 併入 `documents`／`doc_catalog` 的 JSONB；`case_deposits`、`case_visits` → 併入 `cases` | `medical_facts`（已確認醫療資料）會被跨表查詢（摘要卡、照護需求判斷），依原則保留獨立表 |
| 第三級 | 沒有任何代碼表；32 個狀態欄位直接存值＋CHECK | `partner_hospitals` → 併入 `org_settings` 的清單 | 狀態值目前是**中文**（例如「待確認」「已開放」），不是英文代碼 |

## 15. 資料表合併、自然鍵與去重複（2026/12/18～19，migration 000048～000055）

客戶看過資料庫後認為資料表太多（41 張，一般系統不會一份清單、一種歷程就開一張表）。使用者選「方案 B」：**41 → 24 張**；2026/12/19 再檢查一次，`habit_cards` 也併入 `cases`（000053），**現在 23 張**。
功能、畫面、權限規則不變；資料庫函式的名稱、參數與 `get_case_models` 回傳格式都不變，前端只改了 4 個讀取呼叫。

### 15-1. 併到哪裡

| 原本的表 | 現在 |
|---|---|
| `system_env` | `org_settings.is_test` |
| `partner_hospitals` | `org_settings.partners`（JSONB 陣列：name、sort、active） |
| `doc_catalog_parts` | `doc_catalog.parts`（JSONB 陣列：k、name、need、sort） |
| `document_parts` | `documents.parts`（同上） |
| `contacts` | `cases.contacts`（JSONB 陣列，順序＝主要、第二聯絡人） |
| `case_visits`／`case_deposits` | `cases.visit`／`cases.deposit`（JSONB 物件） |
| `review_drafts` | `document_versions.draft`（{data, updated_by, updated_at}） |
| `assessment_items` | `assessments.items`（文件 id 陣列） |
| `habit_cards`（000053） | `cases.habit_draft`、`habit_rev`、`habit_updated_at`、`habit_updated_by`（外鍵）、`habit_sections` |
| `habit_card_sections` | 先併入 `habit_cards.sections`，000053 起在 `cases.habit_sections`（{A: {updated_at, updated_by}, …}） |
| `habit_reviews` | `habit_submissions.reviews`（附在被審核的那一次提交上；seq 排同時間先後） |
| `mail_attempts` | `mail_jobs.attempts` |
| `document_need_changes`、`document_need_asks`、`document_reminders`、`document_returns` | 新表 `document_events`（kind＝需求判斷／請護理重新判斷／提醒／退回） |
| `case_assignments` | `audit_logs`（detail.type＝'分配'）；觸發器 `audit_logs_assign` 檢查護理師並同步 `cases.nurse_id` |
| `diagnosis_changes` | `audit_logs`（detail.type＝'診斷'），只有承辦護理師讀得到 |

現在的 23 張表：assessments、audit_logs、care_card_caregivers、care_cards、cases、consents、diagnoses、doc_catalog、document_events、document_requests、document_versions、document_views、documents、habit_submissions、mail_jobs、medical_facts、notices、ocr_runs、org_settings、profiles、resident_conflicts、residents、retention_holds。

### 15-2. 規則怎麼保留

- **格式**：每個 JSONB 欄位都有 CHECK（`parts_ok`、`contacts_ok`、`visit_ok`、`deposit_ok`、`partners_ok`、`habit_reviews_ok`、`habit_sections_ok`），內容與原本各表的 CHECK 相同，錯誤碼一樣是 23514。
- **讀取權限**：原本只有特定角色讀得到的內容（`cases.contacts／visit／deposit／habit_*`、`document_versions.draft`、`mail_jobs.attempts`）用**欄位權限**擋住直接讀取，只能經由原本的 security definer 函式（`get_case_models` 等）或新函式 `get_review_draft`、`dx_history` 取得，規則與原表相同。
  **注意：之後 `cases`、`document_versions`、`mail_jobs` 新增欄位時，要另外 `grant select (新欄位) on … to authenticated`**，不然網站讀不到。
- **代價（使用者已知悉）**：JSONB 內的使用者 id 沒有外鍵保證，改由寫入函式檢查。
- **測試資料清除**：分配紀錄進了操作紀錄（不能刪），RLS 測試的暫時案件（TMP-）刪不掉，改由 `purge_test_data` 在測試結束時清掉（000050、000051）。
- 000049：000048 的 `save_contacts` 多加了預先檢查（錯誤碼 22023），改回由 CHECK 擋下（23514），與合併前相同。

- 000054（2026/12/19，使用者決定）：多餘的流水號 id 拿掉，改用原本就唯一的欄位當主鍵：
  `care_cards` →（case_id, v），`care_card_caregivers` →（case_id, v, caregiver_id），`resident_conflicts` →（family_id, apply_token）。
  第 13 節的這兩個候選已完成；`org_settings`（只有一筆，id=1）、`ocr_runs` 使用者同意不改。
  `resolve_resident_conflict` 參數改為 p_family、p_token；`is_caregiver_of` 參數改為（案件, 版本）。
  主鍵仍叫 id 的 14 張：帳號、住民、案件、文件（很多表參照，用 UUID）；操作紀錄、文件處理紀錄、通知、收治評估、延長保存、診斷、補件要求（沒有天然唯一欄位的紀錄）；Email 通知（id 有意義，例如 apply_<案件>）；機構設定、AI 辨識紀錄（影響小，維持）。
- 000055（2026/12/19，使用者決定；外部檢查指出「同一份資料存兩處」後逐條查證）：
  - 檢驗值原本存兩份（`medical_facts` 的 p_*_r 文字＋`document_versions.labs` JSON），刪除 `labs`；`complete_review` 拿掉 p_labs。需要逐項時用 rules/review.js parseLabRows 從文字拆。
  - 同意書撤回原本只寫 `withdrawn_at`、`state` 仍是「有效」。改成撤回時 `state`＝「已撤回」，限制 `consents_withdrawn_state` 保證兩者一致；從未寫入的「已取代」拿掉。
  - 查證後**不是重複、維持**：習慣卡草稿 vs 提交紀錄（內容本來就會不同）；`dx_rows` vs `diagnoses`（核對當時的快照 vs 目前清單，見第 3 節）；`doc_catalog` vs `documents`（建立當時的快照，見第 3 節）。
- 關聯圖：桌面「資料庫關聯圖.png／.pdf」（由實際資料庫結構產生，帳號外鍵不畫線、改在欄位上標示）。
- 000052：長度上限從 `*_fmt` 拿出來另設 `*_len` 限制（上限與合併前相同），畫面才會顯示「輸入的文字太長」（js/ui.js errText 依限制名稱判斷）。

### 15-3. 舊表與退回方式

- 2026/12/19 再檢查（只讀）：其餘 23 張都是有理由獨立的表。`document_views`（行政開啟醫療文件，也是檔案讀取權限的依據）、`care_card_caregivers`（摘要卡與照服員多對多）可以再併，但使用者同意照建議保留；`medical_facts` 依 12/04 分級原則保留。
- 舊的 18 張表（加上 000053 的 `habit_cards` 共 19 張）**沒有刪**，移到 `archive` schema（網站與 API 看不到，資料停在 2026/12/18 合併當下）。客戶驗收通過後再刪。
- 合併前完整備份：桌面 `longhealthcare-資料庫備份/20261218-合併前/`（41 張表的 JSON、函式定義、規則與限制）。
- **退回**：`supabase/rollback/20261218_undo_merge_tables.sql`（使用方式寫在檔案開頭）。會把舊表移回、用目前資料重建舊表內容（合併後新增的資料不會遺失）、還原外鍵、讀取規則、觸發器與 34＋4 個函式，再刪掉新欄位。前端與測試要同時 git revert 回合併前版本。
  這個檔案**還沒有在雲端實際執行過**。
