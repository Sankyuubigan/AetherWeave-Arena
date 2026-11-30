# Деплой HellArena dedicated server (Linux)

ССОТ: `tasks/261124_1921-6f29811e/24.11.26 Кооператив (сеть).md` §Фаза 5.
Билд: экспорт-пресет **«Linux Dedicated Server»** (`export_presets.cfg`, preset.1,
`dedicated_server=true`) → `build/server/ArenaServer.x86_64` (embed_pck=true —
один файл без .pck рядом).

## 1. Сборка (на Windows-машине разработчика)

```powershell
& "D:\Programs\Godot\Godot_v4.8-beta3\Godot_v4.8-beta3_win64_console.exe" --headless --export "Linux Dedicated Server"
```

Проверка веса: цель гейта — **< 150 МБ** (в exclude_filter уже выкинуты
raw/, tasks/, docs/, admin/, Audio-исходники; включены Data/*.json).

## 2. Перенос на сервер

```bash
scp build/server/ArenaServer.x86_64 user@server:/tmp/
```

## 3. Установка на сервере (Ubuntu/Debian)

```bash
sudo useradd -r -s /usr/sbin/nologin -d /opt/hellarena hellarena
sudo mkdir -p /opt/hellarena
sudo mv /tmp/ArenaServer.x86_64 /opt/hellarena/
sudo chown -R hellarena:hellarena /opt/hellarena
sudo chmod +x /opt/hellarena/ArenaServer.x86_64
```

## 4. Порт (ENet = UDP)

```bash
sudo bash deploy/ufw-allow-7777.sh   # ufw allow 7777/udp
```

## 5. systemd

```bash
sudo cp deploy/systemd/hellarena-server.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now hellarena-server
```

Аргументы запуска читает `NetworkManager._apply_cli_args` (всё после `--`):
`--server --port=7777`. Один общий сервер: режимов нет, PvP включается
пространством — зоной на арене (север карты). `--mode=` игнорируется с логом.

## 6. Проверка

```bash
systemctl status hellarena-server
journalctl -u hellarena-server -f        # ждём «[Net] сервер поднят (enet), порт 7777»
sudo ss -ulpn | grep 7777                # слушает ли UDP-порт
```

Клиент: меню F3 → IP сервера → 7777.

## Гейт Фазы 5 (2 города)

IP-коннект между городами (проброс 7777/udp или VPN) + Steam P2P (AppID 480)
— живой прогон за юзером, пункт в чек-листе админки.
