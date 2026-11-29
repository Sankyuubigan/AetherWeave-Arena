#!/usr/bin/env bash
# Открыть порт 7777/udp для HellArena dedicated server (ССОТ «24.11.26 Кооператив (сеть).md» §Фаза 5).
# ENet-транспорт Godot работает ТОЛЬКО по UDP — TCP не нужен.
# Запуск на сервере:  sudo bash ufw-allow-7777.sh
set -euo pipefail

PORT="${1:-7777}"

if ! command -v ufw >/dev/null 2>&1; then
    echo "ufw не найден — открой порт руками: sudo ufw allow ${PORT}/udp" >&2
    exit 1
fi

sudo ufw allow "${PORT}/udp" comment 'HellArena dedicated server (ENet)'
echo "--- Текущие правила (7777) ---"
sudo ufw status | grep "${PORT}" || echo "ПРАВИЛО НЕ ВИДНО — проверь: sudo ufw status verbose"
