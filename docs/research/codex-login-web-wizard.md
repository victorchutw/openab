# Research：Codex/ChatGPT 登入能否被網頁精靈驅動

> Ticket: [victorchutw/openab#2](https://github.com/victorchutw/openab/issues/2) ·
> 調查日期：2026-07-30 · 來源以官方 OpenAI 文件與 `openai/codex` 原始碼為準

**問題一句話**：租戶的 Codex CLI 跑在我們 k3s 的 pod 裡，網頁精靈能否讓不懂技術的使用者「只在瀏覽器點幾下」就完成自己 ChatGPT 訂閱的登入？

**TL;DR verdict：能（有條件）。** Codex CLI 原生支援 device code flow（`codex login --device-auth`，官方標為 Beta），CLI 在 pod 內印出「固定網址 + 一次性代碼」並自行輪詢完成，正是可被網頁精靈轉發的形狀 — 使用者全程只需瀏覽器：開連結、登入 ChatGPT、輸入代碼。條件有二：(1) device-auth 是 Beta 且**伺服器端可關閉**（404 時 CLI 明講「device code login is not enabled」），需保留備援；(2) 憑證會落在我們的 PVC 上，營運方技術上可取用租戶的 Codex 身分，需在信任模型與條款上明示。API key（`codex login --with-api-key`，stdin 餵入）是 100% 網頁可驅動的備援。

---

## 1. Codex CLI 認證方式全貌

官方文件（[developers.openai.com/codex/auth](https://developers.openai.com/codex/auth)，現重導向至 learn.chatgpt.com/docs/auth）列出的方式：

| 方式 | 指令 | 適用 | 網頁精靈可驅動？ |
|---|---|---|---|
| ChatGPT 瀏覽器 OAuth（預設） | `codex login` | 本機有瀏覽器 | ❌ callback 綁 `http://localhost:1455/auth/callback`（PKCE，port 1455 寫死為預設；`server.rs` `DEFAULT_PORT: u16 = 1455`） |
| **Device code flow（Beta）** | `codex login --device-auth` | **headless / 遠端** | ✅ 印出固定網址 + 一次性代碼，CLI 自行輪詢 |
| API key | `printenv OPENAI_API_KEY \| codex login --with-api-key` | 計量付費 | ✅ stdin 餵入即可，但走 API 計價、非訂閱額度 |
| Access token（企業自動化） | `codex login --with-access-token`（stdin；`cli/src/login.rs` `run_login_with_access_token`） | Business/Enterprise 自動化 | ✅ 但非個人訂閱情境 |

值得記錄的原始碼事實：

- `codex login` 的提示文字**官方明示** headless 用 device-auth：「On a remote or headless machine? Use `codex login --device-auth` instead.」（`codex-rs/cli/src/login.rs`）
- CLI 另有 `run_login_with_device_code_fallback_to_browser`：偵測到 headless 環境會**自動優先 device-code**，device-code 被伺服器關閉（HTTP 404）才退回瀏覽器流程 — 證明 OpenAI 把 device-auth 當 headless 的正路，也證明它是**伺服器端 feature-gate**。
- Anthropic 沒有 device flow（見 `docs/adr/openab-agent-oauth.md` §7/§8）；**Codex 有** — 這是本圖選 Codex 當預設 agent 的額外運氣。

## 2. Device flow 實際長相（`codex-rs/login/src/device_code_auth.rs`）

1. CLI POST `https://auth.openai.com/api/accounts/deviceauth/usercode`（issuer 常數 `DEFAULT_ISSUER = "https://auth.openai.com"`，`server.rs`）→ 取得 `user_code` + `device_auth_id` + 輪詢間隔。
2. CLI 印出提示：開 **`https://auth.openai.com/codex/device`**（固定網址）、輸入一次性代碼、**代碼 15 分鐘過期**。
3. CLI 輪詢 `…/deviceauth/token` 至多 15 分鐘；使用者在瀏覽器完成後，CLI 拿到 authorization_code + PKCE verifier，自行換 token 並落地 — **callback 不需要任何入站連線**，全程 CLI 對外輪詢。這正是 pod-in-k3s 的理想形狀。
4. 官方提示內建反釣魚警語：「Continue only if you started this login in Codex. If a website or another person gave you this code, cancel.」— 精靈頁面轉發代碼時要用文案化解（例如「這組代碼來自你剛才按下的『連接 ChatGPT』按鈕」），否則使用者照字面會取消。

## 3. 遠端/容器登入的官方與社群作法

- 官方 headless 三招（auth 文件「Login on headless devices」）：
  1. `ssh -L 1455:localhost:1455 user@remote` 後在該 session 跑 `codex login` — 需要終端機，不合本圖客群；
  2. **直接複製 auth.json**：`scp ~/.codex/auth.json user@remote:~/.codex/auth.json`、`docker cp ~/.codex/auth.json MY_CONTAINER:$CONTAINER_HOME/.codex/auth.json` — **官方文件白紙黑字的建議作法（CI/CD 情境）**，等於官方背書「憑證檔搬進容器」的合法性；
  3. device-auth（上節）。
- `codex login` 印出的 auth URL 拿到別台機器開**不可行**：授權完成後瀏覽器 redirect 到 `localhost:1455` 會打到使用者自己的電腦，token 回不到 pod。redirect_uri 是向 OpenAI 註冊的固定值，無法改成我們的網域。
- 本 repo 已在生產走 device 路線：`Dockerfile.codex` 內建 `ENV OPENAB_AGENT_AUTH_COMMAND="codex login --device-auth"`（第 47 行），`docs/codex.md` §Authentication 的流程就是 `kubectl exec` 跑該指令 + 瀏覽器完成 device flow + `kubectl rollout restart`。**MVP 精靈要做的只是把「kubectl exec + 讀 stdout」自動化成網頁。**

## 4. 憑證檔案、持久化與續期

- 位置：`$CODEX_HOME/auth.json`，`CODEX_HOME` 預設 `~/.codex`、**可用環境變數改** — PVC 掛載彈性沒問題（官方 auth 文件「Credential storage」）。桌面另有 OS keyring 模式；容器裡是純檔案（`storage.rs` 有 File/Keyring/Auto 多後端）。
- 格式（`codex-rs/login/src/auth/storage.rs` `AuthDotJson`）：`{ "OPENAI_API_KEY": …可選, "tokens": { id_token, access_token, refresh_token, account_id }, "last_refresh": … }`。檔案權限 0600。
- 續期：CLI 在使用中**自動 refresh**（官方文件「Login caching」：active sessions persist without repeated browser logins）。refresh 失敗碼有三種（`manager.rs`）：`refresh_token_expired` / `refresh_token_reused` / `refresh_token_invalidated`，屆時錯誤訊息要求重新登入。**refresh token 壽命是伺服器端政策、無公開數字** — 規格書應直接假設「會發生過期/撤銷」，把「重新連接 ChatGPT」做成精靈裡隨時可重跑的一步（重跑 device-auth 即可，pod 不用重建）。
- `refresh_token_reused` 的存在證明 OpenAI 啟用 rotation-reuse 偵測：**不要**把同一份 auth.json 複製到多個並行寫入者（單租戶單 pod 沒問題；`docs/adr/openab-agent-oauth.md` §5.4 就是在防這類 fleet-wide logout）。
- openab chart 已把 workingDir（codex 為 `/home/node`）整個掛 PVC（`charts/openab/templates/deployment.yaml:121`、`pvc.yaml`，RWO、預設 1Gi、`helm.sh/resource-policy: keep`），`docs/codex.md` §Persisted Paths 明列 `/home/node/.codex/auth.json` — **持久化零新工程**。

## 5. Repo 既有基礎盤點

| 資產 | 可借用度 |
|---|---|
| `Dockerfile.codex:47` `OPENAB_AGENT_AUTH_COMMAND="codex login --device-auth"` | 直接用 — 精靈後端 exec 這個環境變數即可，與 agent 無關的抽象已存在 |
| `docs/codex.md` §Authentication + §Persisted Paths | 手動版 SOP 已寫好，精靈是它的自動化 |
| `docs/gh-auth-device-flow.md` | 同構模板：nohup 背景跑 + 讀 log 取 URL/code + 轉發給使用者 + 背景程序自收 token；gh 的教訓（同步 shell 會卡死）直接適用 |
| `docs/adr/openab-agent-oauth.md` | PR #1185 `/auth` poll-and-exit 轉發模型 = 精靈的先例；§5.4 鎖定不變式提醒單寫入者原則；§6 列 codex client_id `app_EMoamEEZ73f0CkXaXp7hrann`（device flow ✅ done） |
| `charts/openab` PVC 慣例 | auth.json 落地與重啟存活已解決 |

## 6. 可行方案排序

**方案 1（推薦）：Device-auth 網頁轉發** — 佈建器在租戶 pod 內跑 `$OPENAB_AGENT_AUTH_COMMAND`（= `codex login --device-auth`），解析 stdout 的網址+代碼即時顯示在精靈頁，輪詢 `codex login status` 確認完成後進下一步。
- 使用者步驟（從精靈頁算起）：**3 步** — ① 點「連接 ChatGPT」（精靈顯示代碼並開新分頁到 `auth.openai.com/codex/device`）② 登入自己的 ChatGPT（若瀏覽器已登入則只是確認）③ 輸入/貼上代碼並核准。全程零終端機。
- 工程量：**S–M** — exec + stdout 解析 + 狀態輪詢 + 15 分鐘逾時重試；三份既有文件（gh-auth-device-flow、codex.md、#1185 模型）已把形狀定好。
- 風險：device-auth 為 **Beta 且伺服器端可下架**（404 → 需自動降級到方案 2/3 的 UI 路徑）；反釣魚警語文案要處理（§2.4）；15 分鐘代碼過期要有「重新產生代碼」按鈕；營運方可讀 PVC 上的 auth.json（信任模型須向租戶揭露；條款面：文件僅警告勿外洩，未禁止本人憑證在自有容器使用，且官方自己建議 docker cp — 但「代管第三方基礎設施」情境無明文，殘餘風險註記）。

**方案 2（備援，永遠保留）：API key** — 精靈欄位收 `OPENAI_API_KEY`，佈建器 stdin 餵給 `codex login --with-api-key`。
- 使用者步驟：**4 步**（去 platform.openai.com 建 key、複製、貼回精靈、確認）— 但「建 key」對不懂技術者是本流程最難的一步，且改走 API 計價、失去訂閱額度優勢。
- 工程量：**S**。風險：低技術風險；高 UX/成本風險（充值、budget 觀念）。

**方案 3（技術型租戶的旁路）：auth.json 上傳** — 使用者在自己電腦 `codex login` 後把 `~/.codex/auth.json` 上傳精靈（或營運方 `kubectl cp`）。官方 CI/CD 建議作法，但需要本機終端機 + 已裝 Codex，違反「不碰終端機」底線 — 只作為 break-glass 與內測用，不進主線。工程量 S；風險：檔案經手面擴大。

**方案 4（不可行，記錄原因）：瀏覽器 OAuth 回呼代理** — redirect_uri 固定 `localhost:1455`，回呼永遠打在使用者機器；無 SSH 就無法轉回 pod。**方案 0（拒絕）：精靈代收 ChatGPT 帳密去自動化登入頁** — 釣魚形狀、MFA 必炸、明確違反帳號安全條款。

**結論**：純網頁驅動**可行**（方案 1），API key 為指定備援（方案 2），兩者都應在精靈裡實作，1 失敗自動露出 2。

## 7. 來源清單

- 官方 auth 文件：<https://developers.openai.com/codex/auth>（308 → learn.chatgpt.com/docs/auth；章節含 Sign in with ChatGPT / Login on headless devices / Credential storage）
- `openai/codex`（main，2026-07-30 抓取）：`codex-rs/login/src/device_code_auth.rs`（device flow 全流程、15 分鐘、反釣魚警語）、`codex-rs/login/src/server.rs`（`DEFAULT_PORT=1455`、`DEFAULT_ISSUER=auth.openai.com`、redirect_uri）、`codex-rs/login/src/auth/storage.rs`（`AuthDotJson` 結構）、`codex-rs/login/src/auth/manager.rs`（refresh 失敗三態）、`codex-rs/cli/src/login.rs`（旗標面、headless 提示、device-code 自動偵測與降級）、`docs/authentication.md`（指向官方站）
- 本 repo：`docs/codex.md`、`docs/gh-auth-device-flow.md`、`docs/adr/openab-agent-oauth.md`、`Dockerfile.codex`、`charts/openab/templates/{deployment,pvc}.yaml`
