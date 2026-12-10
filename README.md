# tunnel-allinone-patch

Versi **v2026.12.11a** — 11 Desember 2026

Installer VPN tunnel all-in-one **satu file**. Xray (Vmess/Vless/Trojan), Dropbear,
SSH over WebSocket (HTTP Custom), Nginx multiplexer, TLS 443, SlowDNS, UDP-Custom,
ZiVPN, OHP, Squid, OpenVPN, panel menu CLI — semua ter-embed di `install.sh`.

## Instalasi

```bash
apt update && apt install -y wget curl && wget -O install.sh https://raw.githubusercontent.com/Emans27/tunnel-allinone-patch/main/install.sh && chmod +x install.sh && ./install.sh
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

Port dikonfigurasi di bagian atas `install.sh` dan ditulis ke
`/etc/mytunnel/config/ports.conf` saat install.

## Dukungan

- Ubuntu ≤ 24.04, Debian ≤ 13
- arsitektur x86_64 & arm64
- root required

## Setelah install

```bash
menu                     # buka panel
mytunnel-doctor          # cek konsistensi db vs Xray vs system
bash /root/uninstall.sh  # hapus (ketik: hapus)
```
