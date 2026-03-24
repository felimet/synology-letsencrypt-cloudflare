#!/bin/bash

# ===== Cloudflare DDNS Update Script for Synology NAS =====
#
# 用途：自動更新 Cloudflare DNS A 記錄為目前外部 IP
# 部署：複製到 /usr/local/bin/，透過 DSM 工作排程每 5 分鐘執行
#
# DSM 工作排程設定：
#   控制台 → 工作排程 → 新增 → 排程的工作 → 使用者自訂的指令碼
#   排程：每 5 分鐘
#   指令碼：bash /usr/local/bin/cloudflare-ddns.sh

# ===== 設定區 =====
CF_API_TOKEN="your_cloudflare_api_token"
CF_ZONE_ID="your_zone_id"
CF_RECORD_NAME="nas.example.com"    # 要更新的 A 記錄

LOG_FILE="/var/log/cloudflare-ddns.log"

# ===== 主程式 =====

# 取得目前外部 IP
CURRENT_IP=$(curl -s https://api.ipify.org)

if [ -z "$CURRENT_IP" ]; then
    echo "$(date): [ERROR] 無法取得外部 IP" >> "$LOG_FILE"
    exit 1
fi

# 取得現有 DNS 記錄 ID 和 IP
RECORD_DATA=$(curl -s -X GET \
    "https://api.cloudflare.com/client/v4/zones/${CF_ZONE_ID}/dns_records?type=A&name=${CF_RECORD_NAME}" \
    -H "Authorization: Bearer ${CF_API_TOKEN}" \
    -H "Content-Type: application/json")

RECORD_ID=$(echo "$RECORD_DATA" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
OLD_IP=$(echo "$RECORD_DATA" | grep -o '"content":"[^"]*"' | head -1 | cut -d'"' -f4)

if [ -z "$RECORD_ID" ]; then
    echo "$(date): [ERROR] 找不到 ${CF_RECORD_NAME} 的 DNS 記錄" >> "$LOG_FILE"
    exit 1
fi

# IP 沒變就不動
if [ "$CURRENT_IP" = "$OLD_IP" ]; then
    exit 0
fi

# 更新 DNS 記錄
UPDATE_RESULT=$(curl -s -X PUT \
    "https://api.cloudflare.com/client/v4/zones/${CF_ZONE_ID}/dns_records/${RECORD_ID}" \
    -H "Authorization: Bearer ${CF_API_TOKEN}" \
    -H "Content-Type: application/json" \
    --data "{\"type\":\"A\",\"name\":\"${CF_RECORD_NAME}\",\"content\":\"${CURRENT_IP}\",\"ttl\":1,\"proxied\":true}")

if echo "$UPDATE_RESULT" | grep -q '"success":true'; then
    echo "$(date): [OK] ${CF_RECORD_NAME} 更新 ${OLD_IP} -> ${CURRENT_IP}" >> "$LOG_FILE"
else
    echo "$(date): [ERROR] 更新失敗: ${UPDATE_RESULT}" >> "$LOG_FILE"
    exit 1
fi
