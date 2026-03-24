# synology-letsencrypt-cloudflare

Synology NAS 上透過 acme.sh + Cloudflare DNS-01 自動申請、部署、續期 Let's Encrypt wildcard 憑證的完整操作指南與腳本。免開 port 80/443。

## 目錄

- [背景](#背景)
- [憑證策略總覽](#憑證策略總覽)
- [前置作業](#前置作業)
- [步驟一：安裝 acme.sh](#步驟一安裝-acmesh)
- [步驟二：向 Let's Encrypt 註冊帳號](#步驟二向-lets-encrypt-註冊帳號)
- [步驟三：申請憑證](#步驟三申請憑證先測試再正式)
- [步驟四：部署到 DSM](#步驟四部署到-dsm)
- [步驟五：設定自動續期](#步驟五設定自動續期)
- [步驟六：指派憑證給服務](#步驟六指派憑證給服務)
- [附錄 A：Cloudflare DDNS 更新腳本](#附錄-acloudflare-ddns-更新腳本)
- [附錄 B：account.conf 踩坑紀錄](#附錄-baccount-conf-踩坑紀錄)
- [附錄 C：疑難排解速查](#附錄-c疑難排解速查)
- [License](#license)

---

## 背景

DSM 7 內建的 Let's Encrypt 只支援 HTTP-01 驗證，有兩個限制：

1. 必須對外開 port 80
2. 拿不到 wildcard 憑證

DNS-01 驗證透過 Cloudflare API 在 DNS 上寫入 TXT 記錄完成驗證，不需要開任何 port，也支援 wildcard。但 DSM 沒有內建 DNS-01 的 GUI 支援，所以用 [acme.sh](https://github.com/acmesh-official/acme.sh) 手動處理。

---

## 憑證策略總覽

```mermaid
flowchart LR
    Client["瀏覽器 / 用戶端"]

    subgraph Cloudflare["Cloudflare Edge"]
        UniversalSSL["Universal SSL<br/><i>自動，免設定</i>"]
    end

    subgraph NAS["Synology NAS"]
        OriginCert["Origin Certificate<br/><i>15 年效期</i>"]
        LECert["Let's Encrypt Wildcard<br/><i>acme.sh 自動續期</i>"]
    end

    Client -- "HTTPS" --> UniversalSSL
    UniversalSSL -- "橘雲 (proxy)" --> OriginCert
    Client -- "直連 (灰雲 / VPN / Mail)" --> LECert
```

| 流量路徑 | 建議憑證 | 原因 |
|----------|----------|------|
| 走 Cloudflare proxy（橘雲） | Cloudflare Origin Certificate | Full (Strict) 模式下 pin 得住，15 年效期免維護 |
| 直連（VPN、Mail、WebDAV 等） | Let's Encrypt Wildcard | 瀏覽器/用戶端認得的公開 CA |

---

## 前置作業

### 1. 建立 Cloudflare API Token

Cloudflare Dashboard → My Profile → API Tokens → Create Token → Custom Token：

| 項目 | 設定值 |
|------|--------|
| Token 名稱 | 自訂（例如 `acme-example-dns01`） |
| 權限 | 區域 (Zone) → DNS → **Edit** |
| 區域資源 | 包含 → 帳戶的所有區域 → 你的帳戶名稱 |

建完後抄下 Token（只顯示一次）。

> [!WARNING]
> **一定要用 API Token（`CF_Token`），不要用舊版 Global API Key。** Token 可以限縮權限範圍，Global Key 是帳號完整權限，外洩風險大很多。

### 2. 取得 Zone ID

Cloudflare Dashboard → 點進你的網域 → Overview 頁面右側欄 → API 區塊 → **Zone ID**。

### 3. 確認 DSM 連線埠

控制台 → 登入入口網站 → DSM，記下 HTTP 和 HTTPS 的 port。

> [!NOTE]
> **DSM 預設值**：HTTP `5000`、HTTPS `5001`。如果你改過，請替換為你自己的值。本文以預設值為範例。

> [!CAUTION]
> 如果有勾選「自動將 HTTP 連線重新導向至 HTTPS」，deploy 走 HTTP 會被 redirect 導致失敗。要先取消勾選，或改走 HTTPS + `HTTPS_INSECURE=1`。

---

## 步驟一：安裝 acme.sh

```bash
# SSH 進 NAS，切到 root
sudo -i

# 清除任何先前殘留的安裝
rm -rf /usr/local/share/acme.sh
rm -rf /root/.acme.sh

# 下載並解壓
cd /tmp
wget https://github.com/acmesh-official/acme.sh/archive/master.tar.gz
tar xvf master.tar.gz
cd acme.sh-master/

# 安裝到指定路徑（不裝 cron，DSM 升級會清掉 crontab）
./acme.sh --install --nocron \
    --home /usr/local/share/acme.sh \
    --accountemail "your-email@example.com"

# 設定擁有權（換成你自己的 DSM 帳號名稱）
chown -R your_username /usr/local/share/acme.sh/

# 清除安裝暫存
rm -rf /tmp/acme.sh-master /tmp/master.tar.gz
```

> [!IMPORTANT]
> 必須用 `--home /usr/local/share/acme.sh` 指定安裝路徑。不指定的話它會裝到 `/root/.acme.sh/`，Synology 的 `/root` 目錄結構不標準，會報錯：
> ```
> touch: cannot touch '/root/.acme.sh/http.header': No such file or directory
> ```

---

## 步驟二：向 Let's Encrypt 註冊帳號

```bash
cd /usr/local/share/acme.sh

./acme.sh --register-account \
    -m "your-email@example.com" \
    --home /usr/local/share/acme.sh \
    --server letsencrypt
```

成功時會看到：

```
Registering account: https://acme-v02.api.letsencrypt.org/...
Registered
```

> [!IMPORTANT]
> - **每一條 acme.sh 指令都必須帶 `--home /usr/local/share/acme.sh`**，否則它會去找 `/root/.acme.sh/`。
> - **必須帶 `--server letsencrypt`**，acme.sh 新版預設 CA 已改為 ZeroSSL。如果看到 `acme.zerossl.com` 就是漏了這個參數。

---

## 步驟三：申請憑證（先測試，再正式）

```bash
# 設定 Cloudflare 認證
export CF_Token="your_cloudflare_api_token"
export CF_Zone_ID="your_zone_id"

# ====== 先用 staging 環境測試 ======
./acme.sh --issue --dns dns_cf \
    -d "example.com" \
    -d "*.example.com" \
    --home /usr/local/share/acme.sh \
    --server letsencrypt \
    --test

# ====== 測試通過後，正式申請 ======
./acme.sh --issue --dns dns_cf \
    -d "example.com" \
    -d "*.example.com" \
    --home /usr/local/share/acme.sh \
    --server letsencrypt \
    --force
```

> [!WARNING]
> **一定要先跑 `--test`。** Let's Encrypt production 有嚴格的 rate limit（同一網域每週 5 張憑證）。設定有錯一直失敗會被暫時鎖住。`--test` 跑的是 staging 環境，不受此限制。`--force` 用來蓋掉 staging 測試產生的憑證。

憑證檔案會存在：`/usr/local/share/acme.sh/example.com_ecc/`

---

## 步驟四：部署到 DSM

### 4.1 設定 deploy 環境變數

```bash
export SYNO_Hostname="localhost"
export SYNO_Port="5000"                          # DSM HTTP port（預設 5000，改過就填你的）
export SYNO_Username="your_username"
export SYNO_Password='your_password'             # 單引號包，避免特殊字元被 shell 展開
export SYNO_Certificate="Let's Encrypt Wildcard"
export SYNO_Create=1
```

> [!TIP]
> **為什麼走 HTTP 而不是 HTTPS**：deploy 是 localhost 打自己，封包不會離開 loopback 介面。走 HTTPS 的話，DSM 上掛的憑證 CN 不是 `localhost`，curl 會報 error 60（SSL 憑證驗證失敗）。走 HTTP 直接繞過此問題，安全性沒有差別。

### 4.2 執行 deploy

```bash
./acme.sh --deploy \
    -d "example.com" \
    -d "*.example.com" \
    --deploy-hook synology_dsm \
    --home /usr/local/share/acme.sh
```

會問 device name，直接 Enter 用預設值或自訂名稱（例如 `acme-cert-deploy`）。

### 4.3 驗證

到 DSM 控制台 → 安全性 → 憑證，確認出現「Let's Encrypt Wildcard」。

```mermaid
sequenceDiagram
    participant A as acme.sh
    participant CF as Cloudflare DNS
    participant LE as Let's Encrypt
    participant DSM as Synology DSM

    A->>CF: 寫入 _acme-challenge TXT 記錄
    A->>LE: 請求驗證 example.com
    LE->>CF: 查詢 TXT 記錄
    CF-->>LE: 回傳 TXT 記錄
    LE-->>A: 驗證通過，核發憑證
    A->>CF: 刪除 TXT 記錄
    A->>DSM: 透過 Web API 部署憑證
    DSM-->>A: 部署成功
```

---

## 步驟五：設定自動續期

DSM 控制台 → 工作排程 → 新增 → 排程的工作 → 使用者自訂的指令碼：

| 項目 | 設定值 |
|------|--------|
| 工作名稱 | `Renew Let's Encrypt` |
| 使用者 | `your_username` |
| 排程 | 每天凌晨 3:00 |

指令碼：

```bash
/usr/local/share/acme.sh/acme.sh --renew \
    -d "example.com" \
    -d "*.example.com" \
    --deploy-hook synology_dsm \
    --home /usr/local/share/acme.sh
```

也可以直接使用本 repo 提供的 [`scripts/renew-cert.sh`](scripts/renew-cert.sh)。

> [!NOTE]
> acme.sh 內部會檢查憑證是否在到期前 60 天內，不到期就自動 skip，每天跑完全沒問題。
>
> **為什麼不用 acme.sh 自己的 cron**：DSM 系統更新會清掉非原生的 crontab 項目，用 DSM 工作排程比較穩。

```mermaid
flowchart TD
    A["DSM 工作排程<br/>每天 03:00 觸發"] --> B["acme.sh --renew"]
    B --> C{"憑證到期<br/>< 60 天？"}
    C -- "否" --> D["Skip，不做任何事"]
    C -- "是" --> E["向 Let's Encrypt 續期"]
    E --> F["透過 Cloudflare DNS-01 驗證"]
    F --> G["部署新憑證到 DSM"]
    G --> H["DSM 服務自動套用"]
```

---

## 步驟六：指派憑證給服務

控制台 → 安全性 → 憑證 → 設定，針對不同服務指派不同憑證：

| 服務類型 | 建議憑證 | 原因 |
|----------|----------|------|
| 走 Cloudflare proxy（橘雲）的服務 | Cloudflare Origin Certificate | Full (Strict) 模式下 pin 得住，更可靠 |
| 直連的服務（VPN、Mail、WebDAV 等） | Let's Encrypt Wildcard | 瀏覽器/用戶端認得的公開 CA |

---

## 附錄 A：Cloudflare DDNS 更新腳本

DSM 的自訂 DDNS 供應商只支援簡單 HTTP GET，塞不進 Cloudflare 的 RESTful API。用工作排程跑腳本比較乾淨。

腳本：[`scripts/cloudflare-ddns.sh`](scripts/cloudflare-ddns.sh)

部署方式：

```bash
# 複製到 NAS
scp scripts/cloudflare-ddns.sh your_username@your_nas_ip:/usr/local/bin/

# SSH 進去設定執行權限
chmod +x /usr/local/bin/cloudflare-ddns.sh
```

到 DSM 工作排程設定每 5 分鐘執行一次。

---

## 附錄 B：account.conf 踩坑紀錄

acme.sh 會把 deploy 設定存進 `/usr/local/share/acme.sh/account.conf`，後續 renew 從這裡讀。以下是實測遇到的坑：

| 問題 | 原因 | 解法 |
|------|------|------|
| 變數名稱大小寫 | deploy hook 認的是**全大寫**（`SYNO_SCHEME`），不是駝峰式（`SYNO_Scheme`） | 全部用大寫 |
| `Let's` 裡的撇號 | `SYNO_CERTIFICATE='Let's Encrypt Wildcard'` 的 `'` 打斷單引號配對 | 改用雙引號包：`SYNO_CERTIFICATE="Let's Encrypt Wildcard"` |
| 密碼含 `!` | bash 雙引號內 `!` 觸發 history expansion | 密碼一律用**單引號**：`SYNO_PASSWORD='!xxx'` |
| curl error 60 | `https://localhost` 憑證 CN 不是 localhost | 改走 HTTP：`SYNO_SCHEME='http'` |

**正確的 account.conf SYNO 區塊範例**：

```ini
SYNO_SCHEME='http'
SYNO_HOSTNAME='localhost'
SYNO_PORT='5000'
SYNO_USERNAME='your_username'
SYNO_PASSWORD='your_password'
SYNO_CERTIFICATE="Let's Encrypt Wildcard"
SYNO_CREATE=1
```

> [!TIP]
> 修改後用 `bash -n /usr/local/share/acme.sh/account.conf` 驗證語法。沒有任何輸出 = 語法正常。

---

## 附錄 C：疑難排解速查

| 錯誤訊息 | 原因 | 解法 |
|----------|------|------|
| `touch: cannot touch '/root/.acme.sh/http.header'` | 指令沒帶 `--home` | 所有指令加 `--home /usr/local/share/acme.sh` |
| 註冊到 `acme.zerossl.com` | 沒帶 `--server letsencrypt` | 重新 `--register-account` 加 `--server letsencrypt` |
| `Unable to authenticate to http://localhost:xxxx` | port 不對或帳密錯誤 | `curl -X POST "http://localhost:PORT/webapi/auth.cgi"` 手動測試 |
| `curl error 60` | HTTPS 憑證 CN ≠ localhost | 改走 HTTP（`SYNO_SCHEME='http'`） |
| `unexpected EOF while looking for matching` | account.conf 引號壞掉 | `bash -n account.conf` 驗證；常見：`Let's` 撇號、`!` history expansion |
| `!` 被展開成歷史指令 | 密碼含 `!` 在雙引號內 | 密碼一律用**單引號** |
| `-ash: nano: command not found` | Synology 用 BusyBox | 用 `vi` 或 `sed` 編輯 |

---

## 專案結構

```
synology-letsencrypt-cloudflare/
├── README.md                      # 本文件
├── LICENSE                        # MIT License
└── scripts/
    ├── cloudflare-ddns.sh         # Cloudflare DDNS 更新腳本
    └── renew-cert.sh              # 憑證自動續期腳本（DSM 工作排程用）
```

---

## License

[MIT](LICENSE)
