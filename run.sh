#!/usr/bin/env bash
# 启动抖音下载助手（Mac / Linux）
set -e
cd "$(dirname "$0")"

# 可选配置（取消注释并填写以提高成功率）
# export DOUYIN_COOKIE="从浏览器复制的抖音 Cookie"
# export PORT=8000
# export HYBRID_API_BASE="http://127.0.0.1:8080"   # 兜底解析引擎地址
# export WHISPER_MODEL="small"                       # 语音识别模型大小

python3 backend/main.py
