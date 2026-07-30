# Research：多租戶 k3s 佈建鏈路盤點

> Ticket: [victorchutw/openab#3](https://github.com/victorchutw/openab/issues/3) ·
> 調查日期：2026-07-30 · 來源：本 repo（path:line 引用）＋ Telegram Bot API / k3s 官方文件

**問題一句話**：在一台 VPS + k3s 上「每租戶 `helm install` 一套 openab（unified + Telegram gateway + Codex）」，現有資產離這件事還差多遠？

**TL;DR**：**pod 以內的事 chart 已九成熟，缺口全在「入口」與「收線」。** 主 chart（OCI 可直拉、unified codex 映像、per-release resources/PVC/secretEnv/configToml passthrough）把單租戶 pod 的所有面都參數化了；缺的是四件事：charts 內**沒有任何 Ingress/exposure 資產**、unified 模式**缺 agent Service**、Telegram allowlist **無法純 values 表達**、setWebhook **在 k8s 路徑無自動化**（oabctl 有完整實作但綁死 ECS）。四個缺口都可由佈建器以 S 級工程自補 — 沒有硬 blocker，但「入口怎麼開」需要先過「webhook 接線與網域設計」的決策。

---

## 1. 「佈建一個租戶」完整資源清單

以主 chart（`charts/openab`）+ unified 模式（官方文件標 Recommended，`docs/telegram.md:12`）為主線。openab 二進位自帶 Telegram webhook server（`GATEWAY_LISTEN` 預設 `0.0.0.0:8080`，`docs/telegram.md:39`），`[telegram]` 有 config 就自動啟用、不需獨立 gateway 容器（`docs/telegram.md:81,121`）。

### 1.1 佈建器動作序（一個租戶）

```bash
# ① Secret（先建，不進 helm values/history）
kubectl -n t-alice create secret generic t-alice-telegram \
  --from-literal=bot-token='<BotFather token>' \
  --from-literal=secret-token="$(tr -dc 'A-Za-z0-9_-' </dev/urandom | head -c 64)"

# ② helm install（chart 從 OCI 直拉，docs/helm-publishing.md）
helm install t-alice oci://ghcr.io/openabdev/charts/openab \
  -n t-alice --create-namespace -f tenant-values.yaml

# ③ 入口（【缺】chart 無此資產：佈建器自建 Service + Ingress，或走 tunnel — 見 §3/§6）

# ④ setWebhook（【缺】k8s 路徑無自動化：佈建器自打一發）
curl "https://api.telegram.org/bot${BOT_TOKEN}/setWebhook?url=https://<tenant-host>/webhook/telegram&secret_token=${SECRET}"
```

### 1.2 tenant-values.yaml 樣例（現有真實鍵名；缺鍵標【缺】）

```yaml
image:
  tag: "stable"            # chart 自動補 -codex → ghcr.io/openabdev/openab:stable-codex
                           # （unified 格式，charts/openab/values.yaml:120 註解、docs/image-tags.md）
agents:
  codex:
    command: codex-acp     # = Dockerfile.unified codex target 的 OPENAB_AGENT_COMMAND（:161）
    workingDir: /home/node # auth.json 落 /home/node/.codex/（docs/codex.md §Persisted Paths）
    discord:
      enabled: false
    gateway:
      enabled: false       # unified 模式不需獨立 gateway
    secretEnv:             # 由 ① 的既有 Secret 注入，並自動加入 inherit_env（values.yaml:392）
      - { name: TELEGRAM_BOT_TOKEN,    secretName: t-alice-telegram, secretKey: bot-token }
      - { name: TELEGRAM_SECRET_TOKEN, secretName: t-alice-telegram, secretKey: secret-token }
    configToml: |          # 【主 chart 無 telegram 首class值】→ 用 raw passthrough（values.yaml:91-112）
      [telegram]
      bot_token    = "${TELEGRAM_BOT_TOKEN}"
      secret_token = "${TELEGRAM_SECRET_TOKEN}"
      allowed_users = ["<租戶本人的 Telegram user ID>"]   # 預設 deny-all（docs/telegram.md:148-153）

      [agent]
      command = "codex-acp"

      [pool]
      max_sessions = 3
      session_ttl_hours = 24
    persistence:           # workspace + Codex auth.json 同一顆 PVC
      enabled: true        # RWO、helm.sh/resource-policy: keep（charts/openab/templates/pvc.yaml）
      size: 2Gi
    resources:             # per-release 可設（charts/openab/values.yaml:536）
      requests: { cpu: 100m, memory: 256Mi }
      limits:   { memory: 1Gi }
```

【缺】`Service`（agent pod :8080）— 主 chart 唯一的 Service 在 gateway.yaml:264，agent Deployment 無 ports/Service；unified 模式收 webhook 需要它。
【缺】`Ingress`／tunnel — 整個 `charts/` 沒有任何 `kind: Ingress`（全域 grep 為空）。

### 1.3 替代形狀（已存在但各有殘缺）

- **gateway 模式（主 chart 值面完整度最高）**：`agents.<n>.gateway.enabled=true` 會佈 gateway Deployment + Service:8080 + Secret（`telegram-bot-token`/`telegram-secret-token`，gateway-secret.yaml:37-39 → 容器env，gateway.yaml:60-70）。但 gateway 值區塊**沒有 allowed_users 鍵**（values.yaml:416-449 僅 botToken/secretToken/webhookPath/botUsername）→ allowlist 仍得走 configToml；且多一個常駐容器/租戶。
- **`charts/openab-telegram` 專用 chart**：形狀正確（單 pod：agent+gateway+cloudflared sidecar；`platform.allowedUsers` 首class；`existingSecret` 支援；OCI 已發佈，values.yaml:4-8）**但已過時**：appVersion 0.8.3、agent 映像用舊 tag 格式（`openab:stable` 無 `-<agent>` 後綴，_helpers.tpl:18-24；可用 `--set image.tag=stable-codex` 硬繞）、**無 secret_token 支援**（全 chart grep 為空）、預設 agent 是 kiro、gateway 釘 v0.5.1。可當「單 pod + tunnel」的設計參考，直接用需翻新。

### 1.4 憑證面小結（哪些是 secret、怎麼進去）

| 憑證 | 進入方式 | 出處 |
|---|---|---|
| Telegram bot token | 佈建器預建 Secret + `secretEnv`（推薦；不進 helm history）；或 gateway 模式 `--set-literal` 由 chart 生 Secret | values.yaml:392；gateway-secret.yaml |
| Webhook secret_token | 佈建器自產（`A-Za-z0-9_-`、1–256 字，Telegram 規格）同上注入 | §6 |
| 租戶 Telegram user ID | 非 secret，進 configToml 的 `allowed_users` | docs/telegram.md:104 |
| Codex 憑證（auth.json） | **不經 values**：device-auth 精靈寫進 PVC（見 ticket #2 研究），重啟存活 | docs/codex.md §Persisted Paths |

## 2. chart／資產缺口清單

| # | 缺口 | 級別 | 最小補法 |
|---|---|---|---|
| 1 | charts 無 Ingress/exposure 資產（Ingress template 或 tunnel 首class） | **gap（可繞）**，但**前置決策未定**（#4：path-based vs 子網域、tunnel vs traefik） | 佈建器在 helm 之外 `kubectl apply` Service+Ingress；或上游給 chart 加 `service.enabled`/`ingress.enabled`（需上游變更） |
| 2 | unified 模式 agent 無 Service | gap | 同上，佈建器自建一個 8080 ClusterIP（S） |
| 3 | Telegram allowlist / `[telegram]` 區塊無法純 values 表達（主 chart 無 telegram 首class值；gateway 值面無 allowed_users） | gap | 走 `configToml` passthrough（已支援、有測試 configtoml-passthrough_test.yaml）；佈建器模板化產 TOML（S） |
| 4 | setWebhook 無 k8s 自動化 | gap | 佈建器打一發 Bot API（oabctl 的實作可照抄呼叫形狀，operator/src/ingress.rs:179-236）（S） |
| 5 | `openab-telegram` chart 過時（0.8.3、舊 tag、無 secret_token） | gap（若選單 pod+tunnel 形狀才相關） | 翻新或棄用，改主 chart 主線 |
| 6 | 每租戶資源上限之外的節點級防護（單 VPS 擠爆） | 事實：chart 有 per-release resources/nodeSelector/tolerations（values.yaml:536-539），**夠用**；namespace quota 屬 #10 | — |

**沒有 blocker 級缺口**：佈建器定位本來就是「薄層調 Helm」（定錨決策 6），缺的物件（Secret/Service/Ingress/setWebhook）都是佈建器單次 API call 能自建的 S 級工。唯一的排序約束：缺口 1 的形狀要等「多租戶 Telegram webhook 接線與網域設計」定案。

## 3. oabctl 現況與 MVP 佈建器的關係

- **k8s 支援 = 尚未存在**：「provisions and manages OpenAB agents on Amazon ECS Fargate (with Kubernetes support planned)」（operator/README.md:3、docs/oabctl.md:4）。src 全部是 ECS/AWS 綁定（apply.rs=ECS task def、bootstrap.rs=IAM/S3、ingress.rs=API Gateway+VPC Link，operator/README.md Source Layout）。
- **可借的三件事**：① Telegram setWebhook 完整實作（operator/src/ingress.rs:179-236：POST `api.telegram.org/bot{token}/setWebhook`，best-effort、失敗不炸 apply 的policy 也值得抄，docs/oabctl.md:308-317）；② 「library facade、不 shell-out」的先例（`apply_manifests()`，operator/README.md:78-99）— MVP 佈建器對 helm 也該同樣思路（或至少 subprocess 收斂單點）；③ create 精靈的 UX 概念（wizard → config.toml + manifest）。
- **結論：MVP 自寫薄層**（helm install + kubectl apply + setWebhook），不等 oabctl 的 k8s runtime；未來若 oabctl 長出 k8s，薄層可退役。

## 4. 映像與 chart 發佈面（佈建器從哪拉）

- **Agent 映像**：單一 repo `ghcr.io/openabdev/openab`，tag 格式 `<version>-<agent>`；**無 latest**；浮動 tag `stable-codex` / `beta-codex`，生產建議釘精確版（docs/image-tags.md）。chart 的 `image.tag` 填 `stable`/`beta`/版本號，per-agent 自動補 `-codex`（values.yaml:120 註解、agent-image_test.yaml）。codex target 在 Dockerfile.unified:148-162（= Dockerfile.codex 同款，含 `OPENAB_AGENT_AUTH_COMMAND="codex login --device-auth"`）。
- **Chart**：`Release Charts` workflow 自動發佈到 OCI `oci://ghcr.io/openabdev/charts/openab` ＋ GitHub Pages repo（docs/helm-publishing.md）；公開可匿名拉 → 佈建器 `helm install` 直接吃 OCI，無需本地 chart checkout。現版 0.10.0-beta.2（charts/openab/Chart.yaml）。beta 版需 `--devel`。
- 另註：`Dockerfile.unified` 的 `native` target 內建 `OPENAB_AGENT_AUTH_COMMAND="openab-agent auth codex-oauth --no-browser"`（:453）— openab-agent 自有一條 codex OAuth 無瀏覽器路徑，屬 ticket #2 已研究範疇的旁證，MVP 用 codex target 即可。

## 5. 給「webhook 接線與網域設計」ticket 的事實包

**Telegram `setWebhook`（core.telegram.org/bots/api#setwebhook）**：
- HTTPS 必須；**自簽憑證可用**（用 `certificate` 參數上傳公鑰）— 但走公 CA（Let's Encrypt）省掉上傳與續期搬運。
- Port 只能 **443/80/88/8443**。
- `secret_token`：1–256 字、`A-Z a-z 0-9 _ -`；Telegram 之後每發都帶 `X-Telegram-Bot-Api-Secret-Token` header；openab Telegram adapter 原生驗這個 header，另有選配來源 IP 檢查（`trusted_source_only`，docs/telegram.md:100；IP 段 149.154.160.0/20、91.108.4.0/22，docs/platforms/schema/telegram.toml:20）。
- **一 bot 一 webhook URL**，重設即覆蓋；設了 webhook 就不能 getUpdates（互斥）→ 每租戶自帶 bot，天然一租戶一 URL，無共享衝突。URL 可含 path → path-based（`/t/<tenant>/webhook/telegram`）與子網域兩案都合法。

**k3s 入口現況（docs.k3s.io/networking/networking-services）**：
- k3s 預設佈 **Traefik v3** ingress controller；ServiceLB 讓 80/443 直接落在節點上（單 VPS 剛好）。IngressClass 名稱 k3s 文件未明列（Traefik chart 預設為 `traefik`，實作時以 `kubectl get ingressclass` 為準）。
- **不含任何 ACME/憑證自動化** → TLS 需自加：cert-manager 或 Traefik ACME（客製走 `HelmChartConfig` 放 `/var/lib/rancher/k3s/server/manifests`）。
- repo 內已有的替代路：**Cloudflare Tunnel sidecar**（免 ingress、免公網 TLS 管理；refarch `docs/refarch/telegram-cloudflare-tunnel.md`＋`openab-telegram` chart 的 cloudflared 容器＋`cloudflareApiToken` 自動配 ingress 的 NOTES 樣板）— 代價是每租戶或平台要有 Cloudflare 帳戶/tunnel token 的供應鏈。兩案取捨屬 #4。

## 6. 來源清單

**本 repo**：charts/openab/values.yaml（值面全量：secretEnv:392、configToml:91-112、gateway 區塊:416-494、persistence:527-531、resources:536）、charts/openab/templates/{gateway.yaml,gateway-secret.yaml,deployment.yaml,pvc.yaml,_helpers.tpl:64-70}、charts/openab/Chart.yaml、charts/openab-telegram/{Chart,values}.yaml 與 templates/{deployment.yaml,_helpers.tpl:18-32,NOTES.txt:19-48}、docs/telegram.md（unified 模式:12-165、[telegram] 欄位表:110-119、deny-all:148-153）、docs/config-reference.md:114（[gateway] 段，allowed_users 樣式:124-126）、docs/oabctl.md:4,229,283-339、operator/README.md:3,78-136、operator/src/ingress.rs:179-236、Dockerfile.unified:2,148-162,453、docs/image-tags.md、docs/helm-publishing.md、docs/refarch/telegram-cloudflare-tunnel.md、docs/platforms/schema/telegram.toml:20、k8s/*（手寫單體 manifests，非多租戶資產）。

**外部（官方）**：<https://core.telegram.org/bots/api#setwebhook>（憑證/port/secret_token/一bot一URL）、<https://docs.k3s.io/networking/networking-services>（Traefik v3 預設、ServiceLB 80/443、HelmChartConfig 客製、無內建 ACME）。
