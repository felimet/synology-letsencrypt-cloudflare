#!/bin/bash

# ===== Let's Encrypt Certificate Auto-Renewal for Synology DSM =====
#
# 用途：自動續期 Let's Encrypt wildcard 憑證並部署到 DSM
# 部署：透過 DSM 工作排程每天凌晨執行
#
# DSM 工作排程設定：
#   控制台 → 工作排程 → 新增 → 排程的工作 → 使用者自訂的指令碼
#   使用者：your_username（與 acme.sh 安裝時 chown 的使用者一致）
#   排程：每天凌晨 3:00
#   指令碼：bash /usr/local/share/acme.sh/scripts/renew-cert.sh
#
# 注意：acme.sh 內部會檢查憑證到期時間，未到期（< 60 天）會自動 skip

ACME_HOME="/usr/local/share/acme.sh"
DOMAIN="example.com"

${ACME_HOME}/acme.sh --renew \
    -d "${DOMAIN}" \
    -d "*.${DOMAIN}" \
    --deploy-hook synology_dsm \
    --home "${ACME_HOME}"
