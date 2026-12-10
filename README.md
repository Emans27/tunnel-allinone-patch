# tunnel-allinone-patch

Installer VPN tunnel all-in-one **satu file** (single-file installer). Gabungan
instalasi Xray (Vmess/Vless/Trojan), Dropbear, SSH over WebSocket (HTTP Custom
PATCH/GET), Nginx multiplexer, TLS chain 443, SlowDNS, UDP-Custom, ZiVPN, OHP,
Squid, OpenVPN, dan panel menu CLI — semuanya ter-embed di dalam `install.sh`.

## Instalasi (satu file, tanpa git clone)

```bash
apt update && apt install -y wget curl && wget -O install.sh https://raw.githubusercontent.com/Emans27/tunnel-allinone-patch/main/install.sh && chmod +x install.sh && ./install.sh
```

Interaktif (tanya domain & brand sendiri):

```bash
wget -O install.sh https://raw.githubusercontent.com/Emans27/tunnel-allinone-patch/main/install.sh && chmod +x install.sh && ./install.sh
```

Non-interaktif (langsung):

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Emans27/tunnel-allinone-patch/main/install.sh)" --domain <domain> --brand "<Brand>" --yes
```

## Argumen & Environment

| Argumen | Env | Keterangan |
|---|---|---|
| `--domain` | `MYTUNNEL_DOMAIN` | domain VPS (wajib utk TLS/LE) |
| `--brand` | `MYTUNNEL_BRAND` | nama brand di menu/banner |
| `--yes` | `MYTUNNEL_YES=1` | lanjut tanpa konfirmasi |
| `--no-deps` | — | lewati instalasi paket |
| `--acme-mail` | `MYTUNNEL_ACME_EMAIL` | email Let's Encrypt |
| — | `MYTUNNEL_EXPIRY` | tanggal expiry akun trial |

## Port

Port dikonfigurasi di bagian atas `install.sh` (sebelumnya `ports.conf`, kini
di-embed). Semua port ditulis ke `/etc/mytunnel/config/ports.conf` saat install.

## Dukungan

- Ubuntu ≤ 24.04, Debian ≤ 13
- arsitektur x86_64 & arm64
- root required

## Setelah install

```bash
menu              # buka panel
mytunnel-doctor   # cek konsistensi db vs Xray vs system
bash /root/uninstall.sh   # hapus (ketik: hapus)
```

## Struktur repo

Repo ini sengaja hanya berisi 1 file installer + metadata GitHub:

```
install.sh     # SELURUH instalasi (self-contained)
README.md
LICENSE
VERSION
CHANGELOG.md
SHA256SUMS
```

Semua sub-skrip (setup, menu, fitur, cron, unit systemd, `configure-final-443`,
`ports.conf`, `verify`, `uninstall`, login-report) ter-embed di dalam
`install.sh` dan diekstrak saat runtime.

## Deteksi IP online per user

`Online` / kolom `N IP` dihitung dari **Xray Stats API**, bukan parsing
`access.log`:

```bash
xray api statsonlineiplist -s 127.0.0.1:10085 -email sunek-vless@tunnel
# {"ips":{"43.128.104.92":1796920769},"name":"user>>>sunek-vless@tunnel>>>online"}
```

Wajib ada di `/usr/local/etc/xray/config.json` (installer sudah menulis ini):

```json
"stats": {},
"api": { "tag": "api", "services": ["StatsService"] },
"policy": { "levels": { "0": { "statsUserOnline": true,
                               "statsUserUplink": true, "statsUserDownlink": true } } },
"outbounds": [ { "protocol": "freedom", "tag": "api" } ],
"routing": { "rules": [ { "inboundTag": ["api"], "outboundTag": "api" } ] }
```

plus inbound `dokodemo-door` tag `api` di `127.0.0.1:10085`.

Aturan hitung (lib/online_ips.py):

- IPv4-mapped IPv6 (`::ffff:a.b.c.d`) dihitung sebagai IPv4.
- IPv6 dikelompokkan per `/64` — satu perangkat tidak dobel.
- `127.0.0.0/8`, `::1`, unspecified, link-local, dan semua rentang Cloudflare dibuang.
- Hanya aktivitas dalam `ONLINE_WINDOW` detik terakhir (default 90, range 60-120):
  `ONLINE_WINDOW=120 lreport` atau `export ONLINE_WINDOW=120` sebelum menu.

Fallback: kalau API gagal/kosong, IP dibaca dari **ekor** `access.log`
(`ONLINE_LOG_TAIL_BYTES`, default 256 KiB) — tidak pernah memuat seluruh file.

### Kalau Xray di belakang nginx / Cloudflare

1. nginx harus meneruskan IP klien asli ke Xray. Installer menulis
   `/etc/nginx/conf.d/mytunnel-realip.conf`:

   ```nginx
   set_real_ip_from 173.245.48.0/20;   # ... seluruh rentang Cloudflare v4+v6
   real_ip_header CF-Connecting-IP;
   real_ip_recursive on;
   ```

   dan `mytunnel-locations.inc` mengirim `X-Real-IP` + `X-Forwarded-For: $cf_ip`
   ke inbound Xray; Xray sendiri punya `sockopt.trustedXForwardedFor:
   ["CF-Connecting-IP","X-Forwarded-For"]` sehingga IP asli masuk ke OnlineMap
   dan ke `access.log`.

2. Tanpa header itu (mis. mux lokal seperti httpmux yang meneruskan koneksi dari
   `127.0.0.1`), Xray melihat loopback. Xray **membuang loopback** dari OnlineMap
   (`app/stats/online_map.go`), jadi API kosong dan fallback log yang dipakai.
   Solusi permanen: PROXY protocol (`proxy_protocol on` di nginx stream +
   `"acceptProxyProtocol": true` di streamSettings inbound Xray).

## Rotasi log

`/etc/logrotate.d/mytunnel` mengatur `access.log`/`error.log` Xray
(`daily`, `maxsize 50M`, `rotate 7`, `compress`, restart xray di postrotate) dan
cron `/etc/cron.d/mytunnel-logrotate` menjalankannya tiap jam supaya file tidak
membengkak di antara rotasi harian.

## Limit IP / PID akun SSH

Menu SSH → buat akun menanyakan dua limit:

- `Limit (IP)` — jumlah **device** (IP unik) yang boleh online. 0 = tanpa batas.
- `Limit (PID)` — jumlah **sesi/PID** sekaligus. 0 = tanpa batas.

Penyimpanan: `Limit (IP)` = kolom 4 `db/ssh.txt`; `Limit (PID)` = sidecar
`db/ssh_pidlimit.txt` (`user|limit_pid`) supaya format DB 5 kolom tidak berubah.

Penegakan tiap menit (`/etc/cron.d/mytunnel` → `cron/limitip.sh`): device = IP unik
(IPv6 /64, v4-mapped, tanpa loopback) + sesi tanpa IP; lock bila
`device > limit_ip + LIMIT_GRACE` (default 1) atau `pid > limit_pid`. Aksi: sesi
dibunuh per PID hasil pemetaan auth.log, `usermod -L`, status DB `locked`, lalu
auto-unlock setelah `LOCK_MIN` menit.

Sesi dibaca dari `auth.log` (`lib/ssh_sessions.py`), bukan dari pemilik proses: child
dropbear-2019 berjalan sebagai root, jadi cara lama (`pgrep -u`) tidak pernah melihat
sesinya. Sesi lewat mux WS (loopback) dihitung 1 device karena IP-nya tak terlihat.

Setelan opsional `/etc/mytunnel/config/limit.conf`:

```bash
LIMIT_GRACE=1   # toleransi reconnect NAT sebelum lock
LOCK_MIN=15     # menit sampai unlock otomatis (juga bisa lewat lock_time.conf)
```

## Backup & restore akun (SSH + Xray)

`features/backup.sh` (`menu → 7/8`) membuat arsip **plus** JSON akun:

- arsip `mytunnel-<ts>.zip` memuat `etc/mytunnel/export/accounts.json`, jadi restore
  dari arsip saja sudah cukup untuk membangun ulang akun.
- `mytunnel-accounts-<ts>-WIB.json` untuk dipulihkan di VPS lain.

Restore akurat, bukan sekadar salin:

- `db/*.txt` → `REPLACE` per protokol (akun yang tak ada di backup dibuang dari config).
- user Linux: dibuat bila hilang, **password selalu disetel ulang**, expiry + status
  lock/unlock disamakan, home dipastikan ada.
- config Xray: client `<user>-<proto>@tunnel` disinkronkan ke 4 inbound (ws/grpc/hu/xh);
  akun non-active tidak dimasukkan; client asing (bukan pola panel) dipertahankan.
- setelah restore dijalankan **verifikasi**: jumlah akun, status sistem, expiry,
  kelengkapan client. Ada selisih → pesan `[!] ...` dan exit non-zero.

CLI non-interaktif:

```bash
bash /etc/mytunnel/features/backup.sh backup
bash /etc/mytunnel/features/backup.sh restore-file /root/backup/mytunnel-<ts>.zip
bash /etc/mytunnel/features/backup.sh restore-json-file /root/backup/mytunnel-accounts-<ts>-WIB.json
python3 /etc/mytunnel/lib/accounts.py verify --db-dir /etc/mytunnel/db
python3 /etc/mytunnel/lib/accounts.py export --out /root/backup/acc.json
```
