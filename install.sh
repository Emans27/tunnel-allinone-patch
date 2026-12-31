#!/bin/bash
# mytunnel install.sh - SUNEK VPN v1.10.5 (TAHAP 1+2+3+4+5+6+8)
# Debian 11/12, Ubuntu 18/20/22/24 - disarankan Debian 12 / Ubuntu 22.04
# Idempotent, testable via MYTUNNEL_PREFIX=... MYTUNNEL_DOMAIN=example.com bash install.sh --no-deps
# Aman: wget -qO install.sh https://raw.githubusercontent.com/USER/REPO/main/install.sh && less install.sh && bash install.sh
# Non-interaktif: MYTUNNEL_DOMAIN=example.com MYTUNNEL_BRAND="My Brand" MYTUNNEL_YES=1 bash install.sh
#                 bash install.sh --domain example.com --brand "My Brand" --yes
set -e
# Palet installer (sama dengan lib/colors.sh): truecolor, satu sumber.
BORDER=$'\033[38;2;64;196;255m'; BRAND=$'\033[38;2;255;128;171m'
LABEL=$'\033[38;2;0;229;255m'; VALUE=$'\033[38;2;178;255;89m'
RED=$'\033[38;2;255;82;82m'; RESET=$'\033[0m'; BOLD=$'\033[1m'; DIM=$'\033[2m'
BLUE="$BORDER"; CYAN="$LABEL"; GREEN="$VALUE"; YELLOW="$RED"; WHITE="$VALUE"; GREY="$LABEL"; MAGENTA="$BRAND"
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
BIN="${BASE}/usr/local/bin"
# BAGIAN D-3: variabel non-interaktif
MYTUNNEL_DOMAIN="${MYTUNNEL_DOMAIN:-}"
MYTUNNEL_BRAND="${MYTUNNEL_BRAND:-}"
MYTUNNEL_YES="${MYTUNNEL_YES:-0}"
AUTO_YES=0
NO_DEPS=0
# $1 bisa memuat output perintah; buang NUL agar log tidak pernah jadi "binary"
# (grep pada log biner hanya mencetak "binary file matches", bukan data).
_log() { printf '%s\n' "[$(date '+%Y-%m-%d %H:%M:%S')] ${1//$'\000'/}" >> "$LOG" 2>/dev/null || true; }
# Jalankan skrip setup sambil streaming ke log, tapi kembalikan exit code SKRIP.
# `bash x.sh | tee` selalu 0 (kode tee), jadi kegagalan tidak pernah terdeteksi.
# Output detail tiap setup script -> LOG saja (terminal tak banjir).
# Terminal hanya tampil 1 baris ringkasan ("[nama] Selesai") bila ada.
# STDERR tetap lewat ke terminal supaya error tak pernah tersembunyi.
# Tampilkan proses instalasi yang PENTING saja (contoh: apt unpacking dropbear,
# generate host key, "Selesai"). Semua dicatat ke LOG. Noise (banner Xray, dump
# ss/sysctl, allow per-port, [TEST MODE] saat prefix, baris skip/sudah) tidak
# memenuhi terminal.
_mt_show() {
  # -a (--text): output setup kadang memuat byte non-UTF8 (banner/binary log,
  # pesan locale). Tanpa -a, grep menulis "binary file matches" ke terminal
  # alih-alih baris yang mau ditampilkan.
  grep -aE '\] Selesai$|\] Setup|Selecting previously|Preparing to unpack|Unpacking |Setting up |Processing triggers|Generating private|Generating .* host|SHA256:|update-initramfs|Configuration OK|syntax is ok|test is successful|Active: active|OK \(rc=' 2>/dev/null
}
_mt_step() {
  local _tmp
  _tmp=$(mktemp 2>/dev/null || echo "/tmp/_mt_step.$$")
  # stdout+stderr -> file (agar bisa difilter + dicatat), streaming tak diblokir
  "$@" >"$_tmp" 2>&1 &
  local _pid=$!
  local _rc=0
  wait "$_pid" || _rc=$?
  # catat penuh ke LOG. Byte NUL/8-bit dibuang: satu byte biner di log membuat
  # grep berikutnya (cron limitip/quota, _mt_show) menganggap file "binary" dan
  # hanya mencetak "binary file matches" alih-alih isi baris.
  tr -d '\000' < "$_tmp" >> "$LOG" 2>/dev/null || true
  # tampilkan hanya baris penting ke terminal; --verbose = tampilkan semua
  if [ "${MYTUNNEL_VERBOSE:-0}" = "1" ]; then cat "$_tmp"; else _mt_show < "$_tmp"; fi
  # bila gagal: tampilkan ekor output agar penyebab tak tersembunyi
  if [ "$_rc" != "0" ]; then
    echo -e "  ${YELLOW}— output terakhir —${RESET}" >&2
    tail -n 15 "$_tmp" >&2
  fi
  rm -f "$_tmp" 2>/dev/null || true
  return "$_rc"
}
_fail() {
  echo -e "${RED}✗ $1${RESET}" | tee -a "$LOG" 2>/dev/null || true
  [ -n "$2" ] && echo -e "${YELLOW}Penyebab: $2${RESET}" >&2
  exit 1
}
# ------------------------------------------------------------------ preflight
# Dijalankan paling awal. Berhenti dengan pesan jelas bila syarat wajib gagal.
# Peringatan (bukan fatal): OS versi tak umum, RAM/disk di bawah saran, domain
# Cloudflare, internet tak terdeteksi (diperiksa saat butuh acme/xray).
_preflight_fail() { echo -e "${RED}✗ PREFLIGHT GAGAL: $1${RESET}" | tee -a "$LOG" 2>/dev/null || true; [ -n "$2" ] && echo -e "  ${YELLOW}Perbaikan: $2${RESET}"; exit 1; }
_preflight_warn() { echo -e "${YELLOW}! $1${RESET}"; }
# Lolos cek = tidak dicetak. Detail hanya dengan --verbose / MYTUNNEL_VERBOSE=1,
# supaya instalasi normal tidak menampilkan blok 8 baris yang selalu sama.
PF_VERBOSE="${MYTUNNEL_VERBOSE:-0}"
_pf_ok() { [ "$PF_VERBOSE" = "1" ] && echo -e "$1"; return 0; }

# Port yang harus bebas sebelum install/reinstall. Jika reinstall milik script
# ini (nginx/xray/stunnel/dropbear sudah dari mytunnel) → tidak dianggap bentrok.
_preflight_port_owner_ok() {
  local p="$1" owner="$2"
  case "$owner" in
    *nginx*|*xray*|*stunnel*|*dropbear*|*mytunnel*|*python3*) return 0 ;;
  esac
  # reinstall: unit mytunnel sudah ada dan port ini milik proses kita
  if [ -f "${ETC}/VERSION" ] || [ -d "${ETC}/setup" ]; then
    case "$owner" in *nginx*|*xray*|*stunnel*|*dropbear*) return 0 ;; esac
  fi
  return 1
}

preflight() {
  _pf_ok "${CYAN}=== Preflight check ===${RESET}"

  # Mode test (MYTUNNEL_PREFIX): lewati cek yang bergantung sistem live.
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    _pf_ok "  mode test (MYTUNNEL_PREFIX=$MYTUNNEL_PREFIX): cek sistem dilompati ✓"
    return 0
  fi

  # 1. OS didukung
  if [ ! -f /etc/os-release ]; then _preflight_fail "OS tidak dikenali (/etc/os-release tidak ada)"; fi
  # shellcheck disable=SC1091
  . /etc/os-release
  OS="${ID:-}"; VER="${VERSION_ID:-}"
  case "$OS" in
    ubuntu|debian) _pf_ok "  OS: ${GREEN}${OS} ${VER}${RESET}" ;;
    *) _preflight_fail "OS '${OS:-?}' tidak didukung" "pakai Ubuntu 18/20/22/24 atau Debian 11/12" ;;
  esac
  case "${OS}-${VER}" in
    ubuntu-22.04|ubuntu-24.04|ubuntu-26.04|debian-12|debian-13)
      _pf_ok "  Versi: ${GREEN}${OS} ${VER} didukung ✓${RESET}" ;;
    *) _preflight_warn "Versi ${OS} ${VER} di luar matrix dukungan (Debian 12/13, Ubuntu 22.04/24.04/26.04)" ;;
  esac

  # 2. root (kecuali test mode MYTUNNEL_PREFIX)
  if [ -z "$MYTUNNEL_PREFIX" ] && [ "$(id -u)" -ne 0 ]; then
    _preflight_fail "bukan root" "jalankan: sudo -i lalu ulangi, atau bash install.sh sebagai root"
  fi

  # 3. nginx + modul stream (static ATAU modules-enabled)
  # Catatan: installer memasang nginx sendiri (lihat install_nginx), jadi belum
  # terpasang BUKAN fatal di VPS baru — hanya peringatan. Fatal hanya bila apt
  # tidak tersedia sehingga tak mungkin dipasang otomatis.
  if ! command -v nginx >/dev/null 2>&1; then
    if ! command -v apt-get >/dev/null 2>&1; then
      _preflight_fail "nginx belum terpasang & apt-get tidak ada" "pasang nginx + libnginx-mod-stream secara manual lalu jalankan ulang"
    fi
    # INFO (bukan peringatan): di VPS baru nginx memang belum ada, dan installer
    # akan memasangnya di tahap [8/13]. Sengaja tanpa prefix "!" agar tidak
    # terbaca seperti error.
    _pf_ok "  nginx: belum terpasang — akan dipasang otomatis (nginx + libnginx-mod-stream) ${GREEN}✓${RESET}"
  elif nginx -V 2>&1 | grep -q -- '--with-stream[^=]'; then
    _pf_ok "  nginx stream: ${GREEN}static ✓${RESET}"
  elif nginx -V 2>&1 | grep -q -- '--with-stream=dynamic' || [ -f /usr/lib/nginx/modules/ngx_stream_module.so ]; then
    local modloaded=0
    if grep -qs 'ngx_stream_module\.so' /etc/nginx/nginx.conf 2>/dev/null || { grep -rqs 'ngx_stream_module\.so' /etc/nginx/modules-enabled/ 2>/dev/null && grep -qsE 'include[[:space:]][^;]*modules-enabled' /etc/nginx/nginx.conf 2>/dev/null; }; then modloaded=1; fi
    if [ "$modloaded" = "1" ]; then
      _pf_ok "  nginx stream: ${GREEN}dynamic + load_module ✓${RESET}"
    else
      _preflight_warn "modul stream dinamis ada tapi belum di-load_module; installer akan menambahkannya"
    fi
  else
    if command -v apt-get >/dev/null 2>&1; then
      _preflight_warn "nginx terpasang tanpa modul stream — installer akan memasang libnginx-mod-stream"
    else
      _preflight_fail "nginx tanpa modul stream & apt-get tidak ada" "apt-get install -y libnginx-mod-stream"
    fi
  fi

  # 4. port tidak dipakai proses lain (selain milik script ini saat reinstall)
  local REQ_PORTS="80 443 8443 8444 9443" busy="" p owner
  for p in $REQ_PORTS; do
    # ambil owner proses yang listen di port ini (jika ada)
    owner=$(ss -tlnp 2>/dev/null | awk -v P=":$p" '$4 ~ P"$" {print $6; exit}')
    if [ -n "$owner" ]; then
      if _preflight_port_owner_ok "$p" "$owner"; then
        _pf_ok "  port $p: ${GREEN}dipakai mytunnel/nginx (reinstall) ✓${RESET}"
      else
        busy="$busy $p"
      fi
    else
      # tidak ada listener tapi port direservasi proses lain? cek bind test
      if ss -tln 2>/dev/null | awk -v P=":$p" '$4 ~ P"$"' | grep -q .; then busy="$busy $p"; fi
    fi
  done
  if [ -n "$busy" ]; then
    _preflight_fail "port terpakai proses lain:${busy}" "hentikan layanan yang memakai port itu (ss -tlnp | grep -E ':(80|443|8443|8444|9443)')"
  fi
  _pf_ok "  port 80/443/8443/8444/9443: ${GREEN}bebas ✓${RESET}"

  # 5. domain resolve ke IP publik VPS (peringatan, bukan fatal)
  local dom="${MYTUNNEL_DOMAIN:-}"
  [ -z "$dom" ] && dom=$(cat "${ETC}/config/domain.txt" 2>/dev/null || true)
  [ -z "$dom" ] && dom=$(cat /etc/mytunnel/domain.txt 2>/dev/null || true)
  if [ -n "$dom" ] && [ "$dom" != "-" ]; then
    local pub_ip vps_ip
    vps_ip=$(curl -fsS --max-time 6 https://api.ipify.org 2>/dev/null || curl -fsS --max-time 6 https://ifconfig.me 2>/dev/null || true)
    pub_ip=$(getent hosts "$dom" 2>/dev/null | awk '{print $1; exit}')
    if command -v dig >/dev/null 2>&1; then
      pub_ip=$(dig +short A "$dom" 2>/dev/null | grep -E '^[0-9.]+$' | head -1)
      # Cloudflare? (proxy orange) - range 172.64-71.x / 104.16-31.x / 162.158.x
      if dig +short A "$dom" 2>/dev/null | grep -qE '^(172\.(6[4-9]|7[01])\.|104\.(1[6-9]|2[0-9]|3[01])\.|162\.158\.|188\.114\.|190\.93\.|197\.234\.|198\.41\.)'; then
        _preflight_warn "domain ${dom} tampak via Cloudflare (proxy) — gRPC/WS harus 'DNS only' atau pakai IP langsung"
      fi
    fi
    if [ -n "$vps_ip" ] && [ -n "$pub_ip" ]; then
      if [ "$pub_ip" = "$vps_ip" ]; then
        _pf_ok "  domain ${dom}: ${GREEN}resolve ke ${pub_ip} ✓${RESET}"
      else
        _preflight_warn "domain ${dom} -> ${pub_ip}, IP publik VPS ${vps_ip} (cek DNS / matikan proxy Cloudflare bila gRPC gagal)"
      fi
    else
      _preflight_warn "domain ${dom}: resolusi/IP publik tak terbaca (lanjut; pastikan A record benar)"
    fi
  else
    # Domain ditanya tepat setelah preflight (blok PROFIL INSTALASI), jadi
    # tidak perlu peringatan di sini.
    _pf_ok "  domain: belum diisi (ditanya setelah ini)"
  fi

  # 6. internet + disk
  if ping -c1 -W3 1.1.1.1 >/dev/null 2>&1 || curl -fsI --max-time 5 https://github.com >/dev/null 2>&1; then
    _pf_ok "  internet: ${GREEN}OK ✓${RESET}"
  else
    _preflight_warn "internet tak terdeteksi (wajib untuk acme/Xray)"
  fi
  local disk_mb ram_mb
  disk_mb=$(df -m / 2>/dev/null | awk 'NR==2{print $4}' || echo 0)
  ram_mb=$(free -m 2>/dev/null | awk '/Mem:/{print $2}' || echo 0)
  if [ "${disk_mb:-0}" -lt 2048 ] 2>/dev/null; then
    _preflight_fail "disk / hanya ${disk_mb} MB (butuh ≥ 2 GB)"
  fi
  _pf_ok "  disk /: ${GREEN}${disk_mb} MB ✓${RESET}"
  if [ "${ram_mb:-0}" -lt 512 ] 2>/dev/null; then _preflight_warn "RAM ${ram_mb} MB (< 512 MB disarankan)"; else _pf_ok "  RAM: ${GREEN}${ram_mb} MB ✓${RESET}"; fi

  _pf_ok "${GREEN}Preflight: LULUS${RESET}"
}

# BAGIAN D-3: arg parsing
while [[ $# -gt 0 ]]; do
  case "$1" in
    --domain) MYTUNNEL_DOMAIN="$2"; shift 2;;
    --domain=*) MYTUNNEL_DOMAIN="${1#*=}"; shift;;
    --brand) MYTUNNEL_BRAND="$2"; shift 2;;
    --brand=*) MYTUNNEL_BRAND="${1#*=}"; shift;;
    --yes|-y) AUTO_YES=1; MYTUNNEL_YES=1; shift;;
    --no-deps) NO_DEPS=1; shift;;
    --verbose|-v) MYTUNNEL_VERBOSE=1; PF_VERBOSE=1; MYTUNNEL_QUIET=0; export MYTUNNEL_QUIET; shift;;
    --help|-h) echo "Usage: bash install.sh [--domain example.com] [--brand \"My Brand\"] [--yes] [--no-deps] [--verbose]"; echo " Env: MYTUNNEL_DOMAIN, MYTUNNEL_BRAND, MYTUNNEL_EXPIRY=2099-12-31, MYTUNNEL_YES=1, MYTUNNEL_VERBOSE=1, MYTUNNEL_PREFIX=/tmp/test (test mode)"; echo " Copy-paste (non-interaktif): bash -c \"\$(curl -fsSL https://raw.githubusercontent.com/Emans27/tunnel-allinone-patch/main/install.sh)\" --domain example.com --brand \"My Brand\" --yes"; echo " Interaktif: curl -fsSL -o install.sh https://raw.githubusercontent.com/Emans27/tunnel-allinone-patch/main/install.sh && chmod +x install.sh && bash install.sh"; exit 0;;
    *) echo -e "${YELLOW}Arg tidak dikenal: $1${RESET}" >&2; shift;;
  esac
done
[ "$MYTUNNEL_YES" = "1" ] && AUTO_YES=1
# Kompatibilitas auto-update lama: `install.sh --no-deps | tail` memanggil tanpa
# --yes; stdout bukan tty sehingga installer tidak boleh menunggu prompt profil.
if [ "$NO_DEPS" = "1" ] && [ "$AUTO_YES" != "1" ] && [ ! -t 1 ] && [ -z "${MYTUNNEL_PREFIX:-}" ]; then
  AUTO_YES=1; MYTUNNEL_YES=1
fi
# Mode senyap untuk seluruh skrip setup yang dipanggil installer: baris edukasi
# (sumber/checksum/peringatan) tidak dicetak. --verbose membatalkannya.
MYTUNNEL_QUIET="${MYTUNNEL_QUIET:-1}"
[ "${MYTUNNEL_VERBOSE:-0}" = "1" ] && MYTUNNEL_QUIET=0
export MYTUNNEL_QUIET
export MYTUNNEL_DOMAIN MYTUNNEL_BRAND MYTUNNEL_YES
# BAGIAN D-4: hanya HTTPS (sudah enforced di setup/*.sh; http:// hanya 127.0.0.1 internal)
# Preflight menyeluruh — OS, root, nginx+stream, port, domain, internet, disk.
preflight
# Virtualisasi & arsitektur (peringatan saja)
if [ -z "$MYTUNNEL_PREFIX" ]; then
  VIRT=$(systemd-detect-virt 2>/dev/null || echo unknown); [ "$VIRT" = "openvz" ] && { echo -e "${RED}OpenVZ tidak didukung${RESET}"; exit 1; }; _pf_ok "  Virtualisasi: $VIRT"
  ARCH=$(uname -m 2>/dev/null || echo unknown)
  case "$ARCH" in x86_64|amd64) _pf_ok "  Arch: ${GREEN}$ARCH ✓${RESET}";; aarch64|arm64) _pf_ok "  Arch: ${YELLOW}$ARCH (terbatas, build badvpn mungkin perlu adaptasi)${RESET}";; *) _pf_ok "  Arch: ${YELLOW}$ARCH (belum diuji)${RESET}";; esac
fi
# ── Profil instalasi (domain & brand ditanya SEKARANG) ─────────────────────
# Tujuan: cert, nginx, Xray, dan link akun memakai domain yang sama sejak awal,
# jadi tidak perlu "Change Domain" setelah install selesai.
MYTUNNEL_DOMAIN="${MYTUNNEL_DOMAIN:-$(cat "${ETC}/config/domain.txt" 2>/dev/null || true)}"
MYTUNNEL_BRAND="${MYTUNNEL_BRAND:-$(cat "${ETC}/config/brand.txt" 2>/dev/null || true)}"
[ -n "$MYTUNNEL_BRAND" ] || MYTUNNEL_BRAND="SUNEK VPN"
[ "$MYTUNNEL_DOMAIN" = "-" ] && MYTUNNEL_DOMAIN=""

_valid_fqdn() { [[ "$1" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] && [ ${#1} -le 253 ]; }

_dns_hint() { # $1=domain -> cek A record vs IP publik VPS (peringatan saja)
  local pub vps
  vps=$(curl -4 -fsS --max-time 6 https://api.ipify.org 2>/dev/null || true)
  if command -v dig >/dev/null 2>&1; then
    pub=$(dig +short A "$1" 2>/dev/null | grep -E '^[0-9.]+$' | head -1)
  else
    pub=$(getent hosts "$1" 2>/dev/null | awk '{print $1; exit}')
  fi
  [ -n "$vps" ] && [ -n "$pub" ] || return 0
  if [ "$pub" = "$vps" ]; then
    echo -e "  DNS: $1 -> $pub ${GREEN}✓${RESET}"
  else
    echo -e "  ${YELLOW}DNS: $1 -> ${pub:-belum ada}, VPS $vps.${RESET}"
    echo -e "  ${YELLOW}A record HARUS ke $vps sebelum Let's Encrypt menerbitkan cert.${RESET}"
  fi
}

if [ "$AUTO_YES" = "1" ]; then
  if [ -n "$MYTUNNEL_DOMAIN" ] && ! _valid_fqdn "$MYTUNNEL_DOMAIN"; then
    echo -e "${RED}--domain/MYTUNNEL_DOMAIN bukan FQDN valid: $MYTUNNEL_DOMAIN${RESET}" >&2
    exit 2
  fi
  echo -e "  Profil (non-interaktif): domain=${MYTUNNEL_DOMAIN:-(-)} | brand=$MYTUNNEL_BRAND"
else
  echo ""
  echo -e "${BOLD}┌─ PROFIL INSTALASI ───────────────────────────────────────┐${RESET}"
  echo -e "  OS   : $OS $VER   Arch: ${ARCH:-?}"
  echo -e "  Domain dipakai untuk sertifikat TLS, nginx, Xray, dan link akun."
  echo -e "  ${DIM}Kosongkan domain = TLS self-signed; bisa diisi belakangan lewat menu.${RESET}"
  _d=""; _b=""; _ans=""
  while true; do
    printf "  Domain (contoh: vpn.domain.com): "; read -r _d || _d=""
    _d=$(printf '%s' "$_d" | tr -d ' \r\n' | tr '[:upper:]' '[:lower:]')
    if [ -z "$_d" ]; then
      if [ -n "$MYTUNNEL_DOMAIN" ]; then
        echo -e "  Pakai domain tersimpan: ${GREEN}$MYTUNNEL_DOMAIN${RESET}"
        _dns_hint "$MYTUNNEL_DOMAIN"
      else
        echo -e "  ${YELLOW}Tanpa domain -> cert self-signed (klien harus allowInsecure).${RESET}"
      fi
      break
    fi
    if _valid_fqdn "$_d"; then MYTUNNEL_DOMAIN="$_d"; _dns_hint "$_d"; break; fi
    echo -e "  ${RED}Bukan FQDN yang valid (tanpa http://, tanpa path).${RESET}"
  done
  # Brand TIDAK ditanya: otomatis SUNEK VPN (atau nilai tersimpan). Ganti hanya
  # lewat --brand / MYTUNNEL_BRAND bila memang perlu.
  echo -e "${BOLD}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e "  Ringkasan: OS $OS $VER | Domain ${MYTUNNEL_DOMAIN:-(-)} | Brand $MYTUNNEL_BRAND (otomatis)"
  echo -e "  ${YELLOW}Yang diubah: paket, UFW, BBR, nginx, Xray, Dropbear, cert, cron, user sistem.${RESET}"
  printf "  Lanjut install? [Y/n]: "; read -r _ans || _ans=""
  case "$_ans" in n|N|no|NO) echo "  Dibatalkan."; exit 0;; esac
fi
export MYTUNNEL_DOMAIN MYTUNNEL_BRAND


# Reinstall/upgrade menimpa config, cert, dan daftar akun. Tanpa salinan, akun
# lama hilang permanen (menu Restore hanya bisa memulihkan dari arsip). Salinan
# dibuat otomatis di /root sebelum tahap [1/13]; dilewati bila belum ada akun.
_snapshot_before_install() {
  [ -n "$BASE" ] && return 0
  local src="/etc/mytunnel" n=0 f dst
  [ -d "$src/db" ] || return 0
  for f in "$src"/db/*.txt; do [ -s "$f" ] && n=$((n + 1)); done
  [ "$n" -gt 0 ] || return 0
  dst="/root/mytunnel-backup-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$dst" 2>/dev/null || return 0
  tar -czf "$dst/accounts.tar.gz" -C "$(dirname "$src")" mytunnel/db mytunnel/config 2>/dev/null || true
  [ -s "$dst/accounts.tar.gz" ] || { rm -rf "$dst"; return 0; }
  echo -e "  ${GREEN}Akun lama disalin:${RESET} $dst/accounts.tar.gz"
  echo -e "  ${DIM}Pulihkan: menu -> Restore, atau: tar -xzf $dst/accounts.tar.gz -C /${RESET}"
}
_snapshot_before_install
# apt di VPS baru bisa menggantung BERJAM-JAM: unattended-upgrades boot-time
# memegang /var/lib/dpkg/lock-frontend (ratusan paket) dan apt menunggu tanpa batas.
# Tanpa ini, installer diam di "Installing Xray..." / "install unzip" seolah hang.
_apt_quiesce() {
  [ -n "$MYTUNNEL_PREFIX" ] && return 0
  mkdir -p /etc/apt/apt.conf.d 2>/dev/null || true
  # ForceIPv4: VPS tanpa route IPv6 menggantung saat apt mencoba AAAA mirror.
  # Lock::Timeout: tunggu sopan, bukan gagal "Could not get lock".
  cat > /etc/apt/apt.conf.d/99mytunnel-install <<'APTEOF' 2>/dev/null || true
DPkg::Lock::Timeout "600";
Acquire::ForceIPv4 "true";
Acquire::http::Timeout "30";
Acquire::https::Timeout "30";
Acquire::Retries "2";
APTEOF
  systemctl stop apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true
  systemctl stop apt-daily.service apt-daily-upgrade.service 2>/dev/null || true
  systemctl stop unattended-upgrades 2>/dev/null || true
  export DEBIAN_FRONTEND=noninteractive
}
_apt_quiesce

# Mirror apt provider kadang mati (mis. mirror.biznetgio.com timeout) sehingga
# apt update menggantung dan paket wajib (stunnel4/build-essential/unzip) gagal.
# Cek cepat; bila mati, fallback ke archive.ubuntu.com dengan backup sumber lama.
_apt_fix_mirror() {
  command -v curl >/dev/null 2>&1 || return 0
  [ -f /etc/apt/sources.list ] || return 0
  local codename url base
  codename=$(. /etc/os-release 2>/dev/null; echo "${VERSION_CODENAME:-${VERSION_ID:-}}")
  url=$(awk '/^[[:space:]]*deb[[:space:]]+https?:\/\//{print $2; exit}' /etc/apt/sources.list 2>/dev/null)
  [ -n "$url" ] && [ -n "$codename" ] || return 0
  base=${url%%/dists/*}; base=${base%/}
  if ! curl -fsSI --max-time 6 "$base/dists/$codename/InRelease" >/dev/null 2>&1; then
    cp -a /etc/apt/sources.list "/etc/apt/sources.list.bak-mytunnel-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
    sed -i -E 's#https?://[^[:space:]]+/ubuntu#http://archive.ubuntu.com/ubuntu#g' /etc/apt/sources.list 2>/dev/null || true
    echo -e "  ${YELLOW}[apt] mirror $base mati -> fallback archive.ubuntu.com${RESET}"
  fi
}

if [[ "$NO_DEPS" = "0" && -z "$MYTUNNEL_PREFIX" ]]; then
  echo -e "${CYAN}[1/13] Install dependensi...${RESET}"
  _log "[1/13] apt deps"
  _apt_fix_mirror
  apt-get update -y >/dev/null 2>&1 || true
  # bzip2 WAJIB: tar -xjf dipakai extract Dropbear 2019.78. Tanpa bzip2,
  # extract gagal dan pesannya menyesatkan ("Extract Dropbear gagal").
  apt-get install -y curl wget jq openssl vnstat bc cron socat dnsutils at python3 bzip2 unzip fail2ban >/dev/null 2>&1 || \
  apt-get install -y curl wget jq openssl bc cron socat at python3 bzip2 unzip fail2ban >/dev/null 2>&1 || \
  apt-get install -y curl wget jq openssl bc at python3 bzip2 unzip fail2ban >/dev/null 2>&1 || true
fi
echo -e "${CYAN}[2/13] Zona waktu (WIB) + buat folder struktur...${RESET}"
# Sinkronkan jam server ke WIB agar cron autoexpire & expiry akun/trial
# memakai jam Jakarta, bukan TZ bawaan provider (biasanya UTC/CST).
# PENTING: `timedatectl set-timezone` SUKSES (exit 0) tapi HANYA menulis
# /etc/localtime — TIDAK menyentuh /etc/timezone. Program yang membaca file itu
# (banyak util, termasuk beberapa pemeriksa TZ) tetap memakai TZ provider.
# Karena itu tulis KEDUANYA secara eksplisit, jangan andalkan fallback `||`.
timedatectl set-timezone Asia/Jakarta 2>/dev/null || true
ln -sf /usr/share/zoneinfo/Asia/Jakarta /etc/localtime 2>/dev/null || true
echo "Asia/Jakarta" > /etc/timezone 2>/dev/null || true
mkdir -p "$ETC/config" "$ETC/db" "$ETC/lib" "$ETC/menu" "$ETC/setup" "$ETC/cron" "$ETC/cert" "$ETC/features" "$ETC/bot" "$ETC/advanced" "$ETC/slowdns" "$ETC/logrotate.d" "$(dirname "$LOG")" "$BIN" "${BASE}/usr/local/etc/xray" "${BASE}/var/log/xray" "${BASE}/var/log/nginx" "${BASE}/etc/nginx/conf.d" "${BASE}/etc/sysctl.d" "${BASE}/var/lib/mytunnel/limit" "${BASE}/var/lib/mytunnel/state" "${BASE}/run" "${BASE}/etc/default" "${BASE}/etc/dropbear" "${BASE}/etc/logrotate.d" 2>/dev/null || true
touch "$LOG" 2>/dev/null || true; chmod 644 "$LOG" 2>/dev/null || true
mkdir -p "${BASE}/var/log/xray" 2>/dev/null || true
touch "${BASE}/var/log/xray/access.log" "${BASE}/var/log/xray/error.log" 2>/dev/null || true
chmod 644 "${BASE}/var/log/xray/"*.log 2>/dev/null || true
echo -e "${CYAN}[3/13] Tulis config, lib, menu, setup, cron...${RESET}"
rm -f "$ETC/.cache_sysinfo" 2>/dev/null || true
[ -f "$ETC/config/brand.txt" ] || echo "SUNEK VPN" > "$ETC/config/brand.txt"
# BAGIAN D-3: brand dari env/arg (non-interaktif) timpa jika ada
# brand.txt yang sudah immutable (chattr +i) = permanen; --brand diabaikan.
_bg_locked=0; lsattr "$ETC/config/brand.txt" 2>/dev/null | grep -q "i" && _bg_locked=1
if [ -n "$MYTUNNEL_BRAND" ]; then
  if [ "$_bg_locked" = "1" ]; then
    : # brand.txt immutable (chattr +i): nilai tersimpan dipakai, tanpa pesan
  else
    echo "$MYTUNNEL_BRAND" > "$ETC/config/brand.txt" 2>/dev/null || true
    chmod 644 "$ETC/config/brand.txt" 2>/dev/null || true
  fi
fi
if [ -n "$MYTUNNEL_DOMAIN" ] && [ "$MYTUNNEL_DOMAIN" != "-" ]; then
  printf '%s\n' "$MYTUNNEL_DOMAIN" > "$ETC/config/domain.txt"
else
  [ -f "$ETC/config/domain.txt" ] || echo "-" > "$ETC/config/domain.txt"
fi
[ -f "$ETC/config/expiry.txt" ] || echo "-" > "$ETC/config/expiry.txt"
[ -f "$ETC/config/banner.txt" ] || echo " | SUNEK VPN - No hacking, use legally |" > "$ETC/config/banner.txt"
if [ ! -f "$ETC/config/ports.conf" ]; then
  cat > "$ETC/config/ports.conf" << 'PC_EOF'
#!/bin/bash
# mytunnel config/ports.conf - editable port map (no hardcode in script)
# Ubah angka port di sini tanpa edit script; kosongkan untuk nonaktifkan baris optional
# shellcheck disable=SC2034
# Satu sumber kebenaran - TLS 443 via stunnel, nginx hanya 8443
OPENSSH_PORT=444
DROPBEAR_PORT=90
TLS_PORT=443
NONTLS_PORT=80,8080
ANY_PORT=2082,2083,8880
SSHWS_PORT=10004
# optional - tampil hanya jika service aktif (systemctl/ss)
SLOWDNS_PORT=53,5300
UDP_CUSTOM_PORT=1-65535
OHP_SSH_PORT=9080
SQUID_PORT=3128
UDPGW_PORT=7100-7600
OPENVPN_TCP_PORT=1194
OPENVPN_SSL_PORT=442
OPENVPN_UDP_PORT=25000
OPENVPN_DNS_PORT=53
OHP_OVPN_PORT=9088
CONFIG_PORT=81
ZIVPN_PORT=5667
ZIVPN_REDIRECT=6000-19999
PC_EOF
  chmod 644 "$ETC/config/ports.conf" 2>/dev/null || true
fi
chmod 644 "$ETC/config/"*.txt 2>/dev/null || true
for f in ssh vmess vless trojan; do [ -f "$ETC/db/${f}.txt" ] || touch "$ETC/db/${f}.txt"; chmod 600 "$ETC/db/${f}.txt" 2>/dev/null || true; done
for f in ssh vmess vless trojan; do [ -f "$ETC/db/.${f}.lock" ] || touch "$ETC/db/.${f}.lock" 2>/dev/null || true; chmod 600 "$ETC/db/.${f}.lock" 2>/dev/null || true; done
cat > "$ETC/lib/colors.sh" << '__EMBED_EOF__'
#!/bin/bash
# shellcheck disable=SC2034
# mytunnel lib/colors.sh - SATU sumber palet warna (ANSI truecolor 24-bit).
# WAJIB pakai $'...' (bash ANSI-C quoting). Dengan '\033' biasa, isinya backslash
# LITERAL sehingga warna tidak pernah aktif DAN teks "\033[...m" ikut tercetak,
# merusak lebar kotak menu (60 char jadi 70-105).
#
# Palet (hex -> R;G;B):
#   BORDER #40C4FF  64;196;255  garis kotak
#   BRAND  #FF80AB 255;128;171  judul brand SUNEK VPN
#   LABEL  #00E5FF   0;229;255  label field & nama menu
#   VALUE  #B2FF59 178;255;89   nilai/data, status ON, prompt
#   RED    #FF5252 255;82;82    nomor menu, status OFF, error, EXIT
#
# Nama lama (BLUE/CYAN/GREEN/YELLOW/...) hanya ALIAS supaya skrip yang sudah ada
# tidak perlu diubah logikanya; makna warnanya mengikuti palet di atas.
BORDER=$'\033[38;2;64;196;255m'
BRAND=$'\033[38;2;255;128;171m'
LABEL=$'\033[38;2;0;229;255m'
VALUE=$'\033[38;2;178;255;89m'
RED=$'\033[38;2;255;82;82m'
# alias lama
BLUE="$BORDER"
CYAN="$LABEL"
GREEN="$VALUE"
WHITE="$VALUE"
GREY="$LABEL"
MAGENTA="$BRAND"
YELLOW="$RED"
RESET=$'\033[0m'
BOLD=$'\033[1m'
DIM=$'\033[2m'

__EMBED_EOF__
chmod 644 "$ETC/lib/colors.sh"
cat > "$ETC/lib/helpers.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel lib/helpers.sh
# Fallback palet: dipakai HANYA bila lib/colors.sh tidak ada/ gagal di-source.
# Semua skrip memuat colors.sh lebih dulu, jadi ini jaring pengaman terakhir -
# satu tempat, bukan salinan di tiap skrip.
BORDER="${BORDER:-$'\033[38;2;64;196;255m'}"; BRAND="${BRAND:-$'\033[38;2;255;128;171m'}"
LABEL="${LABEL:-$'\033[38;2;0;229;255m'}";  VALUE="${VALUE:-$'\033[38;2;178;255;89m'}"
RED="${RED:-$'\033[38;2;255;82;82m'}";      RESET="${RESET:-$'\033[0m'}"
BOLD="${BOLD:-$'\033[1m'}";                 DIM="${DIM:-$'\033[2m'}"
BLUE="${BLUE:-$BORDER}"; CYAN="${CYAN:-$LABEL}"; GREEN="${GREEN:-$VALUE}"
WHITE="${WHITE:-$VALUE}"; GREY="${GREY:-$LABEL}"; MAGENTA="${MAGENTA:-$BRAND}"; YELLOW="${YELLOW:-$RED}"
MT_LOG="/var/log/mytunnel.log"
[ -n "$MYTUNNEL_PREFIX" ] && MT_LOG="$MYTUNNEL_PREFIX/var/log/mytunnel.log"

log() {
  local msg="$1"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $msg" >> "$MT_LOG" 2>/dev/null || true
}
pause() {
  echo -ne "${GREY}Tekan Enter untuk kembali...${RESET}"
  read -r _
}
confirm() {
  local prompt="${1:-Lanjut? [y/N]: }"
  local ans
  echo -ne "$prompt"
  read -r ans
  case "$ans" in y|Y|yes|YES) return 0;; *) return 1;; esac
}
# ponytail: generic validate - kept for custom scripts; proto uses validate_proto_user
validate_username() {
  [[ "$1" =~ ^[a-zA-Z0-9_.-]{3,32}$ ]]
}
validate_number() {
  [[ "$1" =~ ^[0-9]+$ ]]
}
draw_line() {
  local char="${1:--}"
  local width="${2:-60}"
  printf '%*s\n' "$width" '' | tr ' ' "$char"
}
# lebar isi kotak (di antara dua batang │) - SATU sumber kebenaran
BOX_W=58

# baris dalam kotak, teks di-TENGAH. $1=teks  $2=warna opsional
_box_center() {
  local txt="${1:-}" col="${2:-${LABEL}}" len pad_l pad_r
  len=${#txt}
  [ "$len" -gt "$BOX_W" ] && { txt="${txt:0:$BOX_W}"; len=$BOX_W; }
  pad_l=$(( (BOX_W - len) / 2 ))
  pad_r=$(( BOX_W - len - pad_l ))
  printf "%s│${RESET}%*s${col}%s${RESET}%*s%s│${RESET}\n" \
    "$BLUE" "$pad_l" "" "$txt" "$pad_r" "" "$BLUE"
}

# Nilai berwarna + padding MANUAL. %-42s menghitung byte kode warna, jadi nilai
# berwarna tidak boleh dipadatkan oleh printf (kotak jadi miring). Di sini padding
# dihitung dari panjang teks polos, warna ditambahkan setelahnya.
_box_val() {
  local v="${1:-}" w="${2:-42}" p vl
  vl=$(_vis_len "$v")
  [ "$vl" -gt "$w" ] && { v="${v:0:$w}"; vl="$w"; }
  p=$(( w - vl )); [ "$p" -lt 0 ] && p=0
  printf '%s%s%s%*s' "$VALUE" "$v" "$RESET" "$p" ""
}

# baris dalam kotak, "label : nilai" rata kiri (label lebar tetap -> titik dua sejajar)
_box_row() {
  # label 11, value 42 -> total isi = 1+11+3+42+1 = 58
  local label="${1:-}" value="${2:-}"
  printf "%s│${RESET} ${CYAN}%-11s${RESET} : %s %s│${RESET}\n" \
    "$BLUE" "$label" "$(_box_val "$value")" "$BLUE"
}

# panjang teks yang TERLIHAT (kode warna ANSI dibuang). Dipakai semua padding
# kotak supaya isi berwarna tidak menggeser garis │.
_vis_len() {
  local t="${1:-}"
  t=$(printf '%s' "$t" | sed 's/\x1b\[[0-9;]*m//g')
  printf '%s' "${#t}"
}

# Baris menu di dalam kotak: nomor opsi merah, nama opsi label(cyan).
# Padding dihitung dari teks polos -> garis kotak tetap rata walau ada warna.
_menu_row() {
  local t="${1:-}" num="" rest="" p pad tlen
  tlen=$(_vis_len "$t")
  # TIDAK dipotong: teks kepanjangan dibiarkan seperti `printf %-56s` dulu
  # (memotong = data akun hilang, mis. status "active" jadi "activ").
  if [[ "$t" =~ ^([0-9]+\.\)|x\.\))[[:space:]]*(.*)$ ]]; then
    num="${BASH_REMATCH[1]}"; rest="${BASH_REMATCH[2]}"
  fi
  p=$(( 56 - tlen )); [ "$p" -lt 0 ] && p=0
  pad=$(printf '%*s' "$p" "")
  if [ -n "$num" ]; then
    case "$num" in
      x.*|X.*) printf "%s│${RESET} ${RED}%s %s${RESET}%s %s│${RESET}\n" "$BLUE" "$num" "$rest" "$pad" "$BLUE" ;;
      *)       printf "%s│${RESET} ${RED}%s${RESET} ${LABEL}%s${RESET}%s %s│${RESET}\n" "$BLUE" "$num" "$rest" "$pad" "$BLUE" ;;
    esac
  else
    printf "%s│${RESET} ${LABEL}%s${RESET}%s %s│${RESET}\n" "$BLUE" "$t" "$pad" "$BLUE"
  fi
}

_box_top()    { printf "%s┌──────────────────────────────────────────────────────────┐${RESET}\n" "$BLUE"; }
_box_mid()    { printf "%s├──────────────────────────────────────────────────────────┤${RESET}\n" "$BLUE"; }
_box_bottom() { printf "%s└──────────────────────────────────────────────────────────┘${RESET}\n" "$BLUE"; }

# cetak teks di TENGAH kotak 60 kolom (di antara dua │). $1=teks $2=warna
center_in_box() {
  local txt="${1:-}" col="${2:-${LABEL}}" inner=58 len pad_l pad_r
  len=${#txt}
  [ "$len" -gt "$inner" ] && { txt="${txt:0:$inner}"; len=$inner; }
  pad_l=$(( (inner - len) / 2 )); pad_r=$(( inner - len - pad_l ))
  printf "${BLUE}│${RESET}%*s${col}%s${RESET}%*s${BLUE}│${RESET}\n" "$pad_l" "" "$txt" "$pad_r" ""
}

draw_box() {
  local title="$1"
  local width="${2:-60}"
  local inner=$((width - 2))
  printf "${BLUE}┌"
  printf '─%.0s' $(seq 1 $inner)
  printf "┐${RESET}\n"
  if [ -n "$title" ]; then
    local len=${#title}
    [ "$len" -gt "$inner" ] && title="${title:0:$inner}" && len=$inner
    local left=$(( (inner - len) / 2 ))
    local right=$(( inner - len - left ))
    printf "${BLUE}│${RESET}%*s${BRAND}%s${RESET}%*s${BLUE}│${RESET}\n" "$left" "" "$title" "$right" ""
  fi
  printf "${BLUE}└"
  printf '─%.0s' $(seq 1 $inner)
  printf "┘${RESET}\n"
}
banner() {
  local brand="SUNEK VPN"
  local c1="${MYTUNNEL_PREFIX:-}/etc/mytunnel/config/brand.txt"
  local c2="/etc/mytunnel/config/brand.txt"
  [ -f "$c1" ] && brand=$(head -1 "$c1" 2>/dev/null)
  if [ "$brand" = "SUNEK VPN" ] && [ -f "$c2" ]; then brand=$(head -1 "$c2" 2>/dev/null); fi
  draw_box "$brand" 60
}
backup_file() {
  [ -f "$1" ] || return 0
  # File di bawah /etc/nginx TIDAK boleh di-backup di tempatnya: nginx meng-include
  # conf.d/*.conf, dan backup bersuffix .conf bikin listener/location dobel.
  case "$1" in
    /etc/nginx/*)
      mkdir -p /root/nginx-backup 2>/dev/null || true
      local off="/root/nginx-backup/$(echo "$1" | tr '/' '_').$(date +%s).off"
      cp -a "$1" "$off" 2>/dev/null && { echo "$off"; return 0; }
      return 0
      ;;
  esac
  local bak
  bak="$1.bak-$(date +%Y%m%d-%H%M%S)"
  cp -a "$1" "$bak" 2>/dev/null && echo "$bak"
}

__EMBED_EOF__
chmod 644 "$ETC/lib/helpers.sh"
cat > "$ETC/lib/sysinfo.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel lib/sysinfo.sh
MYTUNNEL_BASE="${MYTUNNEL_PREFIX:-}"
ETC_BASE="/etc/mytunnel"
[ -n "$MYTUNNEL_BASE" ] && ETC_BASE="${MYTUNNEL_BASE}/etc/mytunnel"
CACHE_FILE="${ETC_BASE}/.cache_sysinfo"
CACHE_TTL=3600

_cache_valid() {
  [ -f "$CACHE_FILE" ] || return 1
  local age
  age=$(($(date +%s) - $(stat -c %Y "$CACHE_FILE" 2>/dev/null || echo 0)))
  [ "$age" -lt "$CACHE_TTL" ]
}
_cache_get() { grep -E "^$1=" "$CACHE_FILE" 2>/dev/null | cut -d= -f2-; }
_cache_set() {
  local k="$1" v="$2"
  mkdir -p "$(dirname "$CACHE_FILE")"
  if grep -q "^$k=" "$CACHE_FILE" 2>/dev/null; then sed -i "s|^$k=.*|$k=$v|" "$CACHE_FILE" 2>/dev/null
  else echo "$k=$v" >> "$CACHE_FILE" 2>/dev/null; fi
}
get_os() { . /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-$ID $VERSION_ID}"; }
get_ram() { free -m 2>/dev/null | awk '/^Mem:/ {print $2"M"}'; }
get_swap() { free -m 2>/dev/null | awk '/^Swap:/ {print $2"M"}'; }
get_uptime() { uptime -p 2>/dev/null | sed 's/up //' || awk '{printf "%d hours, %d minutes", $1/3600, ($1%3600)/60}' /proc/uptime 2>/dev/null; }
get_domain() { [ -f "${ETC_BASE}/config/domain.txt" ] && head -1 "${ETC_BASE}/config/domain.txt" 2>/dev/null | tr -d '\n' || echo "-"; }
get_ip_cached() {
  if _cache_valid; then local c; c=$(_cache_get IP); [ -n "$c" ] && [ "$c" != "-" ] && echo "$c" && return 0; fi
  # prefer IPv4: -4 paksa curl A record; fallback lokal difilter IPv6
  local ip; ip=$(curl -s4 --max-time 4 ifconfig.me 2>/dev/null || curl -s4 --max-time 4 ipinfo.io/ip 2>/dev/null || hostname -I 2>/dev/null | awk '{print $1}')
  ip=$(echo "$ip" | tr -d ' \n' | grep -Eo '[0-9]+(\.[0-9]+){3}' | head -1); [ -z "$ip" ] && ip="-"
  [ "$ip" != "-" ] && _cache_set IP "$ip"
  echo "$ip"
}
get_city_cached() {
  if _cache_valid; then local c; c=$(_cache_get CITY); [ -n "$c" ] && [ "$c" != "-" ] && echo "$c" && return 0; fi
  local city=""
  city=$(curl -4 -sS --max-time 5 ipinfo.io/city 2>/dev/null | tr -d '\r\n' | head -c 32)
  if [ -z "$city" ]; then
    city=$(curl -4 -sS --max-time 5 "http://ip-api.com/json/?fields=city" 2>/dev/null | sed -n 's/.*"city":"\([^"]*\)".*/\1/p' | tr -d '\r\n' | head -c 32)
  fi
  [ -z "$city" ] && city="-"
  [ "$city" != "-" ] && _cache_set CITY "$city"
  echo "$city"
}
# "AS133800 PT Biznet ..." -> "PT Biznet ..." (buang prefix nomor AS)
_isp_clean() {
  local s="${1:-}"
  s="${s#"${s%%[![:space:]]*}"}"
  if [[ "$s" =~ ^AS[0-9]+[[:space:]]+ ]]; then s="${s#${BASH_REMATCH[0]}}"; fi
  printf '%s' "$s"
}
get_isp_cached() {
  if _cache_valid; then
    local c; c=$(_cache_get ISP); c=$(_isp_clean "$c")
    [ -n "$c" ] && [ "$c" != "-" ] && echo "$c" && return 0
  fi
  local isp=""
  isp=$(curl -4 -sS --max-time 5 ipinfo.io/org 2>/dev/null | head -c 80 | tr -d '\r\n')
  if [ -z "$isp" ]; then
    isp=$(curl -4 -sS --max-time 5 "http://ip-api.com/json/?fields=isp" 2>/dev/null | sed -n 's/.*"isp":"\([^"]*\)".*/\1/p' | head -c 80 | tr -d '\r\n')
  fi
  isp=$(_isp_clean "$isp"); [ -z "$isp" ] && isp="-"
  [ "$isp" != "-" ] && _cache_set ISP "$isp"
  echo "$isp"
}
_traffic_iface() { local i; i=$(ip -o -4 route show default 2>/dev/null | awk '{print $5; exit}'); [ -z "$i" ] && i=$(ip route get 8.8.8.8 2>/dev/null | awk '{print $5; exit}'); [ -z "$i" ] && i=eth0; echo "$i"; }
# ponytail: WIB day bucket; upgrade to TZ-aware (date +%Z) if vnstat gets --timezone
_traffic_day_idx() {
  local h; h=$(TZ=Asia/Jakarta date +%H 2>/dev/null || date +%H)
  # vnstat day[] is UTC-bucketed; WIB midnight = 17:00 UTC prev day
  if [ "$(date -u +%H)" -lt 17 ]; then echo -2; else echo -1; fi
}
get_traffic_month() { command -v vnstat >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || { echo "-"; return; }
  local iface; iface=$(_traffic_iface)
  local json
  json=$(vnstat -i "$iface" --json 2>/dev/null | sed 's/^.*<p style=//; s/<\/p>//' | sed -n '/^{/,$p')
  [ -z "$json" ] && { echo "-"; return; }
  local total_bytes
  total_bytes=$(echo "$json" | jq -r '.interfaces[0].traffic.total.rx + .interfaces[0].traffic.total.tx // 0' 2>/dev/null || echo 0)
  awk -v v="$total_bytes" 'BEGIN {printf "%.2f GiB", v/1024/1024/1024}'
}
get_traffic_day() { command -v vnstat >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || { echo "-"; return; }
  local iface; iface=$(_traffic_iface)
  local json
  json=$(vnstat -i "$iface" --json 2>/dev/null | sed 's/^.*<p style=//; s/<\/p>//' | sed -n '/^{/,$p')
  [ -z "$json" ] && { echo "-"; return; }
  local day_idx
  day_idx=$(_traffic_day_idx)
  local total_bytes
  total_bytes=$(echo "$json" | jq -r ".interfaces[0].traffic.day[$day_idx].rx + .interfaces[0].traffic.day[$day_idx].tx // 0" 2>/dev/null || echo 0)
  awk -v v="$total_bytes" 'BEGIN {printf "%.2f GiB", v/1024/1024/1024}'
}
get_traffic_rx_tx() {
  if command -v vnstat >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    local iface; iface=$(_traffic_iface)
    # Use JSON output, strip HTML prefix if any
    local json
    json=$(vnstat -i "$iface" --json 2>/dev/null | sed 's/^.*<p style=//; s/<\/p>//')
    [ -z "$json" ] && { echo "MRX:[] MTX:[] DRX:[] DTX:[]"; return; }
    # Ensure it starts with {
    json=$(echo "$json" | sed -n '/^{/,$p')
    [ -z "$json" ] && { echo "MRX:[] MTX:[] DRX:[] DTX:[]"; return; }
    local m_rx m_tx d_rx d_tx
    # total month rx/tx in bytes
    m_rx=$(echo "$json" | jq -r '.interfaces[0].traffic.total.rx // 0' 2>/dev/null || echo 0)
    m_tx=$(echo "$json" | jq -r '.interfaces[0].traffic.total.tx // 0' 2>/dev/null || echo 0)
    # today rx/tx (same WIB day bucket as get_traffic_day)
    local today_rx today_tx day_idx
    day_idx=$(_traffic_day_idx)
    today_rx=$(echo "$json" | jq -r ".interfaces[0].traffic.day[$day_idx].rx // 0" 2>/dev/null || echo 0)
    today_tx=$(echo "$json" | jq -r ".interfaces[0].traffic.day[$day_idx].tx // 0" 2>/dev/null || echo 0)
    # Convert to GiB with 2 decimals
    m_rx=$(awk -v v="$m_rx" 'BEGIN {printf "%.2f GiB", v/1024/1024/1024}')
    m_tx=$(awk -v v="$m_tx" 'BEGIN {printf "%.2f GiB", v/1024/1024/1024}')
    d_rx=$(awk -v v="$today_rx" 'BEGIN {printf "%.2f GiB", v/1024/1024/1024}')
    d_tx=$(awk -v v="$today_tx" 'BEGIN {printf "%.2f GiB", v/1024/1024/1024}')
    echo "MRX:[$m_rx] MTX:[$m_tx] DRX:[$d_rx] DTX:[$d_tx]"
  else echo "MRX:[] MTX:[] DRX:[] DTX:[]"; fi
}
get_live_speed() {
  [ -n "$MYTUNNEL_BASE" ] && { echo "-"; return; }
  command -v vnstat >/dev/null 2>&1 || { echo "-"; return; }
  local v; v=$(timeout 3 vnstat -tr 2 2>/dev/null | awk '/rx|tx/ {print $2" "$3}' | head -1)
  [ -n "$v" ] && { echo "$v"; return; }
  # fallback: /proc/net/dev 0.3s
  local iface rx1 tx1 rx2 tx2
  iface=$(ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -1)
  [ -z "$iface" ] && iface=$(ls /sys/class/net 2>/dev/null | grep -v '^lo$' | head -1)
  [ -n "$iface" ] && [ -f "/sys/class/net/$iface/statistics/rx_bytes" ] || { echo "-"; return; }
  rx1=$(cat "/sys/class/net/$iface/statistics/rx_bytes" 2>/dev/null); tx1=$(cat "/sys/class/net/$iface/statistics/tx_bytes" 2>/dev/null)
  sleep 0.3 2>/dev/null
  rx2=$(cat "/sys/class/net/$iface/statistics/rx_bytes" 2>/dev/null); tx2=$(cat "/sys/class/net/$iface/statistics/tx_bytes" 2>/dev/null)
  [ -n "$rx1" ] && [ -n "$rx2" ] || { echo "-"; return; }
  awk -v d="$(( (rx2 - rx1 + tx2 - tx1) * 8 ))" 'BEGIN{printf "%.2f Mbit/s", d/0.3/1000000}'
}
svc_status() { systemctl is-active --quiet "$1" 2>/dev/null && echo "ON" || echo "OFF"; }
get_account_count() { local f="${ETC_BASE}/db/$1.txt" n=0; if [ -f "$f" ]; then n=$(grep -cve '^\s*$' "$f" 2>/dev/null || true); fi; [[ "$n" =~ ^[0-9]+$ ]] || n=0; echo "$n"; }
get_brand() { [ -f "${ETC_BASE}/config/brand.txt" ] && head -1 "${ETC_BASE}/config/brand.txt" 2>/dev/null || echo "SUNEK VPN"; }
get_expiry() { [ -f "${ETC_BASE}/config/expiry.txt" ] && head -1 "${ETC_BASE}/config/expiry.txt" 2>/dev/null || echo "-"; }

__EMBED_EOF__
chmod 644 "$ETC/lib/sysinfo.sh"
cat > "$ETC/lib/xray_helpers.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel lib/xray_helpers.sh - helpers untuk 9 inbounds (ws/grpc/hu)
# shellcheck disable=SC1091,SC1090
# Preserve BASE if caller already set full /etc/mytunnel path (menu)
if [[ "${BASE:-}" == *"/etc/mytunnel"* ]]; then
  ETC="$BASE"
else
  BASE="${MYTUNNEL_PREFIX:-}"
  ETC="${BASE}/etc/mytunnel"
fi
if [ -n "${MYTUNNEL_PREFIX:-}" ]; then XRAY_ETC="$MYTUNNEL_PREFIX/usr/local/etc/xray"; else XRAY_ETC="/usr/local/etc/xray"; fi
XRAY_CFG="$XRAY_ETC/config.json"
LOG="${MYTUNNEL_PREFIX:-}/var/log/mytunnel.log"
[ -z "${MYTUNNEL_PREFIX:-}" ] && LOG="/var/log/mytunnel.log"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

_xray_cfg() { echo "$XRAY_CFG"; }
_xray_bin() {
  if [ -x "${BASE}/usr/local/bin/xray" ]; then echo "${BASE}/usr/local/bin/xray"
  elif command -v xray >/dev/null 2>&1; then command -v xray
  else echo "xray"
  fi
}
_xray_need_jq() {
  command -v jq >/dev/null 2>&1 || { echo -e "${RED}jq tidak ditemukan${RESET}" >&2; return 1; }
}
_backup_cfg() {
  local cfg="$XRAY_CFG"
  [ -f "$cfg" ] || return 0
  local bak
  bak="$cfg.bak-$(date +%Y%m%d-%H%M%S)"
  cp -a "$cfg" "$bak" 2>/dev/null && echo "$bak" || true
}
_validate_cfg() {
  local cfg="$XRAY_CFG" bin
  bin=$(_xray_bin)
  if command -v "$bin" >/dev/null 2>&1 || [ -x "$bin" ]; then
    "$bin" run -test -config "$cfg" >/dev/null 2>&1 && return 0
    "$bin" run -test -config "$cfg" 2>&1 | head -n 30 >&2
    return 1
  fi
  if command -v jq >/dev/null 2>&1; then jq . "$cfg" >/dev/null 2>&1 && return 0; return 1
  else python3 -m json.tool "$cfg" >/dev/null 2>&1 && return 0; return 1
  fi
}
# ponytail: rollback keeps last .bak only; upgrade to keep N backups + rotation when disk pressure arises

_proto_tags() {
  case "$1" in
    vmess) echo "vmess-ws vmess-grpc vmess-hu" ;;
    vless) echo "vless-ws vless-grpc vless-hu" ;;
    trojan) echo "trojan-ws trojan-grpc trojan-hu" ;;
    *) echo "" ;;
  esac
}

# --- live apply via Xray API (HandlerService): tambah/hapus user TANPA restart ---
_LIVE_FLAG="${MYTUNNEL_PREFIX:-}/run/mytunnel-live-apply"
_xray_api_port() {
  local p=""
  if [ -f "$XRAY_CFG" ] && command -v jq >/dev/null 2>&1; then
    p=$(jq -r '.inbounds[] | select(.tag=="api") | .port // empty' "$XRAY_CFG" 2>/dev/null | head -1)
  fi
  [ -z "$p" ] && p=10085
  echo "$p" | tr -d ' \n'
}
# _xray_live_apply <add|del> <proto> <secret> <email>
# sukses -> tulis flag; xray_reload membaca flag dan skip restart.
_xray_live_apply() {
  local op="$1" proto="$2" secret="$3" email="$4"
  [ -n "${MYTUNNEL_PREFIX:-}" ] && return 1   # test mode: biarkan fallback restart
  command -v jq >/dev/null 2>&1 || return 1
  local bin port t tmp rc=0
  bin=$(_xray_bin); port=$(_xray_api_port)
  for t in $(_proto_tags "$proto"); do
    if [ "$op" = "add" ]; then
      # payload: struktur inbound dari config aktif, hanya user ini di clients
      tmp=$(mktemp)
      jq --arg tag "$t" --arg email "$email" --arg id "$secret" --arg proto "$proto" '
        [.inbounds[] | select(.tag==$tag)] |
        {inbounds: map(.settings.clients =
          [(if $proto=="trojan" then {password:$id,level:0,email:$email}
            else {id:$id,level:0,email:$email} end)])}
      ' "$XRAY_CFG" > "$tmp" 2>/dev/null
      if [ ! -s "$tmp" ]; then rm -f "$tmp"; return 1; fi
      "$bin" api adu --server=127.0.0.1:"$port" "$tmp" >/dev/null 2>&1 || rc=1
      rm -f "$tmp"
    else
      "$bin" api rmu --server=127.0.0.1:"$port" -tag="$t" "$email" >/dev/null 2>&1 || rc=1
    fi
  done
  [ "$rc" -eq 0 ] || return 1
  mkdir -p "$(dirname "$_LIVE_FLAG")" 2>/dev/null || true
  date +%s > "$_LIVE_FLAG" 2>/dev/null || true
  return 0
}
# ponytail: flag sekali-pakai + TTL 30s; kalau perlu sinkron config non-client
# (routing/warp) dalam jendela 30s setelah add/del, restart bisa terlewat —
# upgrade path: ganti flag jadi diff-test config vs running instance.

xray_add_client() {
  local proto="$1" secret="$2" email="$3"
  # email identitas: <user>-<proto>@tunnel (samakan dengan xray_del_client)
  case "$email" in *@*) ;; *) email="$(_xray_email "$email" "$proto")" ;; esac
  local cfg
  cfg=$(_xray_cfg)
  [ -z "$proto" ] || [ -z "$secret" ] || [ -z "$email" ] && { echo -e "${RED}Usage: xray_add_client <vmess|vless|trojan> <uuid/pass> <email>${RESET}" >&2; return 2; }
  case "$proto" in vmess|vless|trojan) ;; *) echo -e "${RED}proto harus vmess/vless/trojan${RESET}" >&2; return 2;; esac
  _xray_need_jq || return 1
  [ -f "$cfg" ] || { echo -e "${RED}Xray config tidak ada: $cfg${RESET}" >&2; return 1; }
  local tags t all_exist=1
  tags=$(_proto_tags "$proto")
  for t in $tags; do
    if ! jq -e --arg email "$email" --arg tag "$t" '.inbounds[] | select(.tag==$tag) | .settings.clients[]? | select(.email==$email)' "$cfg" >/dev/null 2>&1; then
      all_exist=0
      break
    fi
  done
  if [ "$all_exist" -eq 1 ]; then
    echo -e "${YELLOW}Client $email sudah ada di $proto (3 transports)${RESET}" >&2; return 0
  fi
  # jika parsial (ada di 1-2 tag), bersihkan dulu agar tidak duplikat
  local need_clean=0
  for t in $tags; do
    if jq -e --arg email "$email" --arg tag "$t" '.inbounds[] | select(.tag==$tag) | .settings.clients[]? | select(.email==$email)' "$cfg" >/dev/null 2>&1; then
      need_clean=1; break
    fi
  done
  local bak tmp
  bak=$(_backup_cfg)
  tmp=$(mktemp)
  # hapus parsial jika ada (idempotent)
  if [ "$need_clean" -eq 1 ]; then
    local clean_tmp
    clean_tmp=$(mktemp)
    case "$proto" in
      vmess) jq --arg email "$email" '(.inbounds[] | select(.tag=="vmess-ws" or .tag=="vmess-grpc" or .tag=="vmess-hu" or .tag=="vmess-xh") | .settings.clients) |= map(select(.email != $email))' "$cfg" > "$clean_tmp" 2>&1 || true ;;
      vless) jq --arg email "$email" '(.inbounds[] | select(.tag=="vless-ws" or .tag=="vless-grpc" or .tag=="vless-hu" or .tag=="vless-xh") | .settings.clients) |= map(select(.email != $email))' "$cfg" > "$clean_tmp" 2>&1 || true ;;
      trojan) jq --arg email "$email" '(.inbounds[] | select(.tag=="trojan-ws" or .tag=="trojan-grpc" or .tag=="trojan-hu" or .tag=="trojan-xh") | .settings.clients) |= map(select(.email != $email))' "$cfg" > "$clean_tmp" 2>&1 || true ;;
    esac
    if [ -s "$clean_tmp" ]; then cp -a "$clean_tmp" "$cfg" 2>/dev/null || true; chmod 644 "$cfg" 2>/dev/null || true; fi
    rm -f "$clean_tmp" 2>/dev/null || true
  fi
  local add_ok=1
  case "$proto" in
    vmess)
      jq --arg id "$secret" --arg email "$email" '
        (.inbounds[] | select(.tag=="vmess-ws")  | .settings.clients) += [{"id": $id, "level": 0, "email": $email}] |
        (.inbounds[] | select(.tag=="vmess-grpc")| .settings.clients) += [{"id": $id, "level": 0, "email": $email}] |
        (.inbounds[] | select(.tag=="vmess-hu")  | .settings.clients) += [{"id": $id, "level": 0, "email": $email}] |
        (.inbounds[] | select(.tag=="vmess-xh")  | .settings.clients) += [{"id": $id, "level": 0, "email": $email}]
      ' "$cfg" > "$tmp" 2>&1 || add_ok=0
      ;;
    vless)
      jq --arg id "$secret" --arg email "$email" '
        (.inbounds[] | select(.tag=="vless-ws")  | .settings.clients) += [{"id": $id, "level": 0, "email": $email}] |
        (.inbounds[] | select(.tag=="vless-grpc")| .settings.clients) += [{"id": $id, "level": 0, "email": $email}] |
        (.inbounds[] | select(.tag=="vless-hu")  | .settings.clients) += [{"id": $id, "level": 0, "email": $email}] |
        (.inbounds[] | select(.tag=="vless-xh")  | .settings.clients) += [{"id": $id, "level": 0, "email": $email}]
      ' "$cfg" > "$tmp" 2>&1 || add_ok=0
      ;;
    trojan)
      jq --arg pw "$secret" --arg email "$email" '
        (.inbounds[] | select(.tag=="trojan-ws")  | .settings.clients) += [{"password": $pw, "level": 0, "email": $email}] |
        (.inbounds[] | select(.tag=="trojan-grpc")| .settings.clients) += [{"password": $pw, "level": 0, "email": $email}] |
        (.inbounds[] | select(.tag=="trojan-hu")  | .settings.clients) += [{"password": $pw, "level": 0, "email": $email}] |
        (.inbounds[] | select(.tag=="trojan-xh")  | .settings.clients) += [{"password": $pw, "level": 0, "email": $email}]
      ' "$cfg" > "$tmp" 2>&1 || add_ok=0
      ;;
  esac
  if [ "$add_ok" -ne 1 ] || [ ! -s "$tmp" ]; then
    echo -e "${RED}Gagal edit config (jq)${RESET}" >&2; cat "$tmp" 2>/dev/null | head -n 20 >&2; rm -f "$tmp"; return 1
  fi
  cp -a "$tmp" "$cfg" 2>/dev/null || { echo -e "${RED}Gagal tulis $cfg${RESET}" >&2; rm -f "$tmp"; return 1; }
  chmod 644 "$cfg" 2>/dev/null || true
  rm -f "$tmp"
  if ! _validate_cfg; then
    echo -e "${RED}Validasi gagal, rollback ke $bak${RESET}" >&2
    [ -n "$bak" ] && [ -f "$bak" ] && cp -a "$bak" "$cfg" 2>/dev/null || true
    chmod 644 "$cfg" 2>/dev/null || true
    return 1
  fi
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] xray add $proto $email (3 inbounds ws/grpc/hu)" >> "$LOG" 2>/dev/null || true
  # apply ke instance berjalan via API: sukses -> flag skip restart
  _xray_live_apply add "$proto" "$secret" "$email" 2>/dev/null || true
  echo -e "${GREEN}Client $email ditambahkan ke $proto (3 transports ws/grpc/hu)${RESET}"
}

xray_del_client() {
  local proto="$1" arg="$2" email
  # terima nama polos (trial0633) maupun email lengkap (trial0633-trojan@tunnel)
  email="$arg"
  case "$email" in *@*) ;; *) email="$(_xray_email "$email" "$proto")" ;; esac
  # $arg disimpan apa adanya: akun warisan tersimpan tanpa suffix -<proto>@tunnel
  local cfg
  cfg=$(_xray_cfg)
  [ -z "$proto" ] || [ -z "$email" ] && { echo -e "${RED}Usage: xray_del_client <vmess|vless|trojan> <email>${RESET}" >&2; return 2; }
  case "$proto" in vmess|vless|trojan) ;; *) echo -e "${RED}proto harus vmess/vless/trojan${RESET}" >&2; return 2;; esac
  _xray_need_jq || return 1
  [ -f "$cfg" ] || { echo -e "${RED}Config tidak ada: $cfg${RESET}" >&2; return 1; }
  local bak tmp
  bak=$(_backup_cfg)
  tmp=$(mktemp)
  case "$proto" in
    vmess) jq --arg email "$email" --arg bare "$arg" '(.inbounds[] | select(.tag=="vmess-ws" or .tag=="vmess-grpc" or .tag=="vmess-hu" or .tag=="vmess-xh") | .settings.clients) |= map(select(.email != $email and .email != $bare))' "$cfg" > "$tmp" 2>&1 || { echo -e "${RED}Gagal edit jq${RESET}" >&2; cat "$tmp" | head -n 20 >&2; rm -f "$tmp"; return 1; } ;;
    vless) jq --arg email "$email" --arg bare "$arg" '(.inbounds[] | select(.tag=="vless-ws" or .tag=="vless-grpc" or .tag=="vless-hu" or .tag=="vless-xh") | .settings.clients) |= map(select(.email != $email and .email != $bare))' "$cfg" > "$tmp" 2>&1 || { echo -e "${RED}Gagal edit jq${RESET}" >&2; cat "$tmp" | head -n 20 >&2; rm -f "$tmp"; return 1; } ;;
    trojan) jq --arg email "$email" --arg bare "$arg" '(.inbounds[] | select(.tag=="trojan-ws" or .tag=="trojan-grpc" or .tag=="trojan-hu" or .tag=="trojan-xh") | .settings.clients) |= map(select(.email != $email and .email != $bare))' "$cfg" > "$tmp" 2>&1 || { echo -e "${RED}Gagal edit jq${RESET}" >&2; cat "$tmp" | head -n 20 >&2; rm -f "$tmp"; return 1; } ;;
  esac
  cp -a "$tmp" "$cfg" 2>/dev/null || { echo -e "${RED}Gagal tulis $cfg${RESET}" >&2; rm -f "$tmp"; return 1; }
  chmod 644 "$cfg" 2>/dev/null || true
  rm -f "$tmp"
  if ! _validate_cfg; then
    echo -e "${RED}Validasi gagal, rollback${RESET}" >&2
    [ -n "$bak" ] && [ -f "$bak" ] && cp -a "$bak" "$cfg" 2>/dev/null || true
    chmod 644 "$cfg" 2>/dev/null || true
    return 1
  fi
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] xray del $proto $email" >> "$LOG" 2>/dev/null || true
  # hapus dari instance berjalan via API: hapus kedua bentuk (suffix + warisan bare)
  _xray_live_apply del "$proto" "" "$email" 2>/dev/null || true
  [ "$arg" != "$email" ] && _xray_live_apply del "$proto" "" "$arg" 2>/dev/null || true
  echo -e "${GREEN}Client $email dihapus dari $proto${RESET}"
}

xray_reload() {
  local cfg="$XRAY_CFG"
  if ! _validate_cfg; then echo -e "${RED}Config tidak valid, tidak reload${RESET}" >&2; return 1; fi
  # FIX: BASE selalu terisi di production; TEST MODE hanya MYTUNNEL_PREFIX.
  if [ -n "${MYTUNNEL_PREFIX:-}" ]; then
    echo -e "${YELLOW}[TEST MODE] xray reload simulasi (skip systemctl)${RESET}"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] xray reload (simulated)" >> "$LOG" 2>/dev/null || true
    return 0
  fi
  # Flag live-apply TIDAK lagi menjadi syarat skip restart. Versi sebelumnya
  # mengembalikan 0 tanpa restart bila flag <= 30 detik, padahal config hanya
  # berubah di disk: akun baru tertinggal di file dan Xray tetap/USD menolak
  # "user do not exist" sampai restart manual. Sekarang selalu restart.
  rm -f "$_LIVE_FLAG" 2>/dev/null || true
  systemctl restart xray 2>/dev/null || systemctl reload xray 2>/dev/null || service xray restart 2>/dev/null || {
    pkill -HUP xray 2>/dev/null || true
    echo -e "${YELLOW}Reload via pkill HUP${RESET}"
  }
  sleep 1
  systemctl is-active xray >/dev/null 2>&1 || { echo -e "${RED}xray gagal aktif setelah reload${RESET}" >&2; return 1; }
  echo -e "${GREEN}xray reloaded${RESET}"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] xray reload" >> "$LOG" 2>/dev/null || true
}



# ── IP online per user: Stats API dulu, fallback ekor access.log ────────────
# Config Xray wajib punya: "stats":{}, "api" (StatsService), inbound dokodemo-door
# tag "api", outbound freedom tag "api", dan policy.levels."0".statsUserOnline=true.
#
# Topologi: bila semua inbound listen di 127.0.0.1 (di belakang nginx), Xray
# MEMBUANG loopback dari OnlineMap -> statsonline(iplist) selalu kosong.
# Di topologi itu access.log tetap memuat IP asli klien (dari XFF nginx), jadi
# fallback di bawah yang dipakai. Kalau Xray melihat IP klien langsung (listen
# publik / PROXY protocol), API yang dipakai.
ONLINE_WINDOW="${ONLINE_WINDOW:-90}"                      # detik; spec 60-120
ONLINE_LOG_TAIL_BYTES="${ONLINE_LOG_TAIL_BYTES:-262144}"   # baca ekor log saja
ONLINE_PY="${ONLINE_PY:-$ETC/lib/online_ips.py}"
# ponytail: normalisasi IP (v6 /64, v4-mapped, buang loopback+Cloudflare) pakai
# modul stdlib `ipaddress`; tanpa python3 hitungan IP dikosongkan, bukan ditebak
# dengan regex (installer sendiri sudah wajib python3 untuk mux).
_online_py_ok() { [ -r "$ONLINE_PY" ] && command -v python3 >/dev/null 2>&1; }

# "sunek" -> email Xray sebenarnya (sunek-vless@tunnel, ...) dari config.json
_xray_emails_for_user() {
  local u="${1:-}" cfg out
  [ -z "$u" ] && return 0
  u="${u%%@*}"
  u="$(printf '%s' "$u" | sed -E 's/-?(vmess|vless|trojan)$//')"
  for cfg in "${XRAY_CFG:-}" /usr/local/etc/xray/config.json /etc/xray/config.json; do
    [ -r "$cfg" ] || continue
    out=$(jq -r --arg u "$u" '
      .inbounds[]? | .settings.clients[]? | .email // empty
      | select((. | sub("@.*$";"") | sub("-?(vmess|vless|trojan)$";"")) == $u)
    ' "$cfg" 2>/dev/null | awk 'NF' | sort -u | head -20)
    [ -n "$out" ] && { printf '%s\n' "$out"; return 0; }
  done
  printf '%s\n' "${u}-vmess@tunnel" "${u}-vless@tunnel" "${u}-trojan@tunnel" "${u}@tunnel"
}

_xray_online_ips_api() {          # stdin: email per baris -> IP online (API)
  local em port
  port=$(_xray_api_port_safe)
  _online_py_ok || return 0
  while IFS= read -r em; do
    [ -n "$em" ] || continue
    timeout 6 "$(_xray_bin)" api statsonlineiplist -s "$port" -email "$em" 2>/dev/null \
      | python3 "$ONLINE_PY" api --window "${ONLINE_WINDOW:-90}" 2>/dev/null
  done
}

_xray_online_ips_log() {          # stdin: email per baris -> IP dari ekor log
  local log em args=()
  if [ -n "${MYTUNNEL_PREFIX:-}" ]; then log="$MYTUNNEL_PREFIX/var/log/xray/access.log"
  else log="/var/log/xray/access.log"; fi
  [ -r "$log" ] || return 0
  _online_py_ok || return 0
  while IFS= read -r em; do [ -n "$em" ] && args+=(--email "$em"); done
  [ "${#args[@]}" -gt 0 ] || return 0
  python3 "$ONLINE_PY" log --log "$log" --window "$ONLINE_WINDOW" \
    --tail-bytes "$ONLINE_LOG_TAIL_BYTES" "${args[@]}" 2>/dev/null
}

# IP online satu user, dipisah spasi; unik dan sudah dinormalisasi.
_xray_online_ips() {
  local u="${1:-}" emails ips
  [ -n "$u" ] || return 0
  emails=$(_xray_emails_for_user "$u")
  [ -n "$emails" ] || return 0
  ips=$(printf '%s\n' "$emails" | _xray_online_ips_api | awk 'NF' | sort -u)
  [ -n "$ips" ] || ips=$(printf '%s\n' "$emails" | _xray_online_ips_log | awk 'NF' | sort -u)
  printf '%s' "$ips" | paste -sd' ' -
}

_xray_online_cnt() {
  local n
  n=$(_xray_online_ips "${1:-}" | wc -w)
  echo "${n:-0}"
}

# Email konvensi: <user>-<protokol>@tunnel  (harus sama dengan migrasi config xray)
_xray_email() { echo "${1}-${2}@tunnel"; }


# Kuota terpakai real-time (GB) dari Xray Stats API: uplink + downlink.
# Output: "137GB" / "9.9GB" / "1024MB" (pilihannya mengikuti gaya script lama).


# Jumlah baris koneksi user di access.log (bukan status online, hanya hitungan riwayat).
# Hanya N baris terakhir yang dibaca (log besar tidak membuat menu lambat).

# Port API Xray (config bisa tidak ter-load; deteksi langsung dari file config).
_xray_api_port_safe() {
  local cfg p
  for cfg in "${XRAY_CFG:-}" "/usr/local/etc/xray/config.json" "/etc/xray/config.json" "${MYTUNNEL_PREFIX:-}/usr/local/etc/xray/config.json"; do
    [ -f "$cfg" ] || continue
    p=$(jq -r '.inbounds[]? | select(.tag=="api") | .port // empty' "$cfg" 2>/dev/null | head -1 | tr -d ' \n')
    # kembalikan host:port lengkap (config hanya menyimpan port)
    if [ -n "$p" ]; then case "$p" in *:*) echo "$p" ;; *) echo "127.0.0.1:$p" ;; esac; return 0; fi
  done
  echo "127.0.0.1:10085"
}

# Kuota terpakai real-time (GB) dari Xray Stats API: uplink + downlink.
_xray_quota_used() {
  local email="$1" up dn tot port out
  [ -z "$email" ] && { echo "0"; return; }
  port=$(_xray_api_port_safe)
  out=$(xray api statsquery -s "$port" -pattern "user>>>${email}>>>traffic" 2>/dev/null)
  if command -v jq >/dev/null 2>&1; then
    up=$(printf '%s' "$out" | jq -r '[.stat[]? | select(.name | endswith("uplink")) | .value] | add // 0' 2>/dev/null)
    dn=$(printf '%s' "$out" | jq -r '[.stat[]? | select(.name | endswith("downlink")) | .value] | add // 0' 2>/dev/null)
  else
    up=$(printf '%s' "$out" | grep uplink | sed -n 's/.*"value"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -1)
    dn=$(printf '%s' "$out" | grep downlink | sed -n 's/.*"value"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -1)
  fi
  [[ "$up" =~ ^[0-9]+$ ]] || up=0
  [[ "$dn" =~ ^[0-9]+$ ]] || dn=0
  tot=$((up + dn))
  awk -v b="$tot" 'BEGIN{gb=b/1073741824; mb=b/1048576;
    if (gb>=100) printf "%.0fGB",gb;
    else if (gb>=1) printf "%.1fGB",gb;
    else if (mb>=1) printf "%.1fMB",mb;
    else printf "%.0fKB",b/1024}'
}

# Jumlah baris koneksi user di access.log (riwayat, bukan status online).
_xray_log_count() {
  local email="$1" log n
  log="/var/log/xray/access.log"
  [ -n "${MYTUNNEL_PREFIX:-}" ] && [ -f "$MYTUNNEL_PREFIX/var/log/xray/access.log" ] && log="$MYTUNNEL_PREFIX/var/log/xray/access.log"
  [ -f "$log" ] || { echo 0; return; }
  n=$(tail -n 20000 "$log" 2>/dev/null | grep -aFc "email: $email" 2>/dev/null)
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  echo "$n"
}
__EMBED_EOF__
chmod 644 "$ETC/lib/xray_helpers.sh"
cat > "$ETC/lib/online_ips.py" << '__EMBED_EOF__'
#!/usr/bin/env python3
"""online_ips.py - hitung IP online per user Xray.

Sumber utama : `xray api statsonlineiplist` (Stats API, butuh statsUserOnline).
Fallback     : ekor access.log (hanya N byte terakhir, bukan seluruh file).

Aturan:
  * IPv4-mapped IPv6 (::ffff:a.b.c.d) disamakan dengan IPv4
  * IPv6 dikelompokkan per /64 -> satu perangkat dihitung sekali
  * loopback / unspecified / link-local dan rentang Cloudflare dibuang
  * hanya IP dengan aktivitas dalam --window detik terakhir

Pemakaian:
  xray api statsonlineiplist -s 127.0.0.1:10085 -email u@tunnel | online_ips.py api --window 90
  online_ips.py log --log /var/log/xray/access.log --window 90 --email u@tunnel

Keluaran: satu IP (atau prefix /64) per baris, unik dan terurut.
"""
import argparse
import ipaddress
import json
import re
import sys
import time

CF_V4 = """173.245.48.0/20 103.21.244.0/22 103.22.200.0/22 103.31.4.0/22
141.101.64.0/18 108.162.192.0/18 190.93.240.0/20 188.114.96.0/20
197.234.240.0/22 198.41.128.0/17 162.158.0.0/15 104.16.0.0/13
104.24.0.0/14 172.64.0.0/13 131.0.72.0/22""".split()
CF_V6 = """2400:cb00::/32 2606:4700::/32 2803:f800::/32 2405:b500::/32
2405:8100::/32 2a06:98c0::/29 2c0f:f248::/32""".split()
CF_NETS = [ipaddress.ip_network(n) for n in CF_V4 + CF_V6]

# 2026/12/10 23:27:48.714073 from 43.128.104.92:0 accepted tcp:... email: u@tunnel
LOG_RE = re.compile(
    r"^(?P<ts>\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2})(?:\.\d+)? "
    r"from (?P<src>\S+) accepted .*? email: (?P<email>\S+)\s*$"
)


def norm(ip):
    """Kembalikan key IP: IPv4 apa adanya, IPv6 sebagai prefix /64. None = dibuang."""
    try:
        addr = ipaddress.ip_address(ip.strip("[]"))
    except ValueError:
        return None
    if addr.version == 4:
        if addr.is_loopback or addr.is_unspecified or addr.is_link_local:
            return None
        return ipaddress.ip_network(addr)
    if addr.ipv4_mapped:                      # ::ffff:a.b.c.d -> IPv4
        return norm(str(addr.ipv4_mapped))
    if addr.is_loopback or addr.is_unspecified or addr.is_link_local:
        return None
    return ipaddress.ip_network((addr, 64), strict=False)


def keep(net):
    if net is None:
        return False
    for cf in CF_NETS:
        if cf.version == net.version and net.subnet_of(cf):
            return False
    return True


def uniq(ips):
    out = []
    seen = set()
    for ip in ips:
        n = norm(ip)
        if n is None or not keep(n) or n in seen:
            continue
        seen.add(n)
        out.append(str(n).replace("/32", ""))
    return sorted(out)


def key(ip):
    n = norm(ip)
    if n is None or not keep(n):
        return None
    return str(n).replace("/32", "")


def split_src(token):
    """`[v6]:port`, `v6:port`, `v4:0` -> alamat saja."""
    token = token.strip()
    if token.startswith("[") and "]" in token:
        return token[1:token.index("]")]
    if token.count(":") >= 2:                 # IPv6 tanpa bracket, port = segmen terakhir
        head, _, tail = token.rpartition(":")
        if tail.isdigit():
            return head
        return token
    return token.split(":", 1)[0]


def cmd_api(args):
    try:
        data = json.load(sys.stdin)
    except ValueError:
        return 1
    now = args.now or int(time.time())
    pairs = []
    raw = data.get("ips")
    if isinstance(raw, dict):                 # statsonlineiplist -email
        for ip, seen in raw.items():
            if args.window <= 0 or seen is None or int(seen) >= now - args.window:
                pairs.append((data.get("name", "").split(">>>")[1]
                              if ">>>" in data.get("name", "") else "", ip))
    elif isinstance(data.get("users"), list):  # statsonlineiplist -all
        for u in data["users"]:
            for e in u.get("ips") or []:
                if args.window <= 0 or int(e.get("lastSeen") or 0) >= now - args.window:
                    pairs.append((u.get("email", ""), e.get("ip", "")))
    if args.with_email:
        seen = set()
        for email, ip in sorted(pairs):
            k = key(ip)
            if k is None or (email, k) in seen:
                continue
            seen.add((email, k))
            print(f"{email}\t{k}")
        return 0
    for ip in uniq(ip for _, ip in pairs):
        print(ip)
    return 0


def cmd_log(args):
    now = args.now or int(time.time())
    cutoff = now - args.window
    emails = set(args.email or [])
    if not emails:
        return 1
    try:
        with open(args.log, "rb") as fh:
            fh.seek(0, 2)
            size = fh.tell()
            fh.seek(max(0, size - args.tail_bytes))
            chunk = fh.read().decode("utf-8", "replace")
    except OSError:
        return 1
    # baris pertama bisa terpotong di tengah -> buang
    lines = chunk.splitlines()[1:] if size > args.tail_bytes else chunk.splitlines()
    ips = []
    for line in lines:
        m = LOG_RE.match(line)
        if not m or m.group("email") not in emails:
            continue
        try:
            ts = time.mktime(time.strptime(m.group("ts"), "%Y/%m/%d %H:%M:%S"))
        except ValueError:
            continue
        if ts < cutoff:
            continue
        ips.append(split_src(m.group("src")))
    for ip in uniq(ips):
        print(ip)
    return 0


def cmd_norm(args):
    for line in sys.stdin:
        k = key(line.strip())
        if k:
            print(k)
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("api")
    a.add_argument("--window", type=int, default=90)
    a.add_argument("--now", type=int, default=0)
    a.add_argument("--with-email", action="store_true")
    sub.add_parser("norm")
    l = sub.add_parser("log")
    l.add_argument("--log", required=True)
    l.add_argument("--window", type=int, default=90)
    l.add_argument("--tail-bytes", type=int, default=262144)
    l.add_argument("--email", action="append")
    l.add_argument("--now", type=int, default=0)
    args = ap.parse_args()
    return {"api": cmd_api, "log": cmd_log, "norm": cmd_norm}[args.cmd](args)


if __name__ == "__main__":
    sys.exit(main())
__EMBED_EOF__
chmod 755 "$ETC/lib/online_ips.py"
cat > "$ETC/lib/ssh_sessions.py" << '__EMBED_EOF__'
#!/usr/bin/env python3
"""ssh_sessions.py - daftar sesi SSH/Dropbear: PID, user, IP asli.

Dropbear-2019 di image ini TIDAK menurunkan hak ke user (semua child root),
jadi `pgrep -u <user>` selalu kosong. User & IP diambil dari auth.log:

  sshd[PID]: Accepted password for USER from IP port N
  dropbear[PID]: Child connection from IP:PORT
  dropbear[PID]: Password auth succeeded for 'USER'

Hanya PID yang masih hidup yang dilaporkan (PID reuse dicek via /proc/PID/comm).
Sesi lama yang auth-nya sudah keluar dari ekor log dicari lewat cmdline /proc.

Keluaran: `PID<TAB>user<TAB>IP`, IP "-" bila loopback/unknown (mis. lewat mux
WS). IPv6 dinormalkan ke prefix /64.

Pemakaian: ssh_sessions.py [--user U] [--all] [--authlog PATH] [--tail-bytes N]
"""
import argparse
import glob
import ipaddress
import os
import re
import sys

AUTH = "/var/log/auth.log"

RE_SSHD_AUTH = re.compile(
    r"sshd\[(?P<pid>\d+)\]: Accepted \S+ for (?P<user>\S+) from (?P<ip>\S+) port \d+")
RE_DROP_CHILD = re.compile(r"dropbear\[(?P<pid>\d+)\]: Child connection from (?P<ip>\S+)")
RE_DROP_OK = re.compile(
    r"dropbear\[(?P<pid>\d+)\]: (?:Password|Pubkey) auth succeeded for '(?P<user>[^']+)'")
RE_SSHD_CMD = re.compile(r"^sshd: (?P<user>[A-Za-z0-9_.-]+)(?:@|$)")


def norm_ip(src):
    """IP -> string (IPv6 /64), atau None kalau loopback/unknown."""
    src = src.strip()
    if not src or src == "-":
        return None
    if src.startswith("[") and "]" in src:
        src = src[1:src.index("]")]
    elif src.count(":") == 1:                 # 1.2.3.4:5678
        src = src.split(":", 1)[0]
    elif src.count(":") >= 2:                 # 2001:db8::1:5678 / 2001:db8::1
        head, _, tail = src.rpartition(":")
        if tail.isdigit():
            src = head
    try:
        a = ipaddress.ip_address(src)
    except ValueError:
        return None
    if a.version == 4:
        if a.is_loopback or a.is_unspecified or a.is_link_local:
            return None
        return str(a)
    if a.ipv4_mapped:
        return norm_ip(str(a.ipv4_mapped))
    if a.is_loopback or a.is_unspecified or a.is_link_local:
        return None
    return str(ipaddress.ip_network((a, 64), strict=False))


def alive(pid, names=("dropbear", "sshd")):
    try:
        base = f"/proc/{pid}"
        with open(base + "/comm") as fh:
            comm = fh.read().strip()
        return comm in names or comm.startswith("dropbear") or comm.startswith("sshd")
    except OSError:
        return False


def read_authlog(path, tail_bytes):
    data = b""
    try:
        with open(path, "rb") as fh:
            fh.seek(0, 2)
            size = fh.tell()
            fh.seek(max(0, size - tail_bytes))
            data = fh.read()
    except OSError:
        return ""
    return data.decode("utf-8", "replace")


def pid_to_user_from_proc():
    """Fallback: sesi sshd lama yang auth-nya sudah di luar ekor log."""
    out = {}
    for d in glob.glob("/proc/[0-9]*"):
        try:
            with open(os.path.join(d, "cmdline"), "rb") as fh:
                cmd = fh.read().replace(b"\x00", b" ").decode("utf-8", "replace")
        except OSError:
            continue
        m = RE_SSHD_CMD.match(cmd.strip())
        if not m:
            continue
        pid = os.path.basename(d)
        if alive(pid):
            out[pid] = m.group("user")
    return out


def sessions(user=None, authlog=AUTH, tail_bytes=2 << 20):
    text = read_authlog(authlog, tail_bytes)
    ip_of, user_of = {}, {}
    for line in text.splitlines():
        m = RE_SSHD_AUTH.search(line)
        if m:
            ip_of[m.group("pid")] = norm_ip(m.group("ip"))
            user_of[m.group("pid")] = m.group("user")
            continue
        m = RE_DROP_CHILD.search(line)
        if m:
            ip_of[m.group("pid")] = norm_ip(m.group("ip"))
            continue
        m = RE_DROP_OK.search(line)
        if m:
            user_of[m.group("pid")] = m.group("user")
    for pid, u in pid_to_user_from_proc().items():
        user_of.setdefault(pid, u)
        ip_of.setdefault(pid, None)
    rows = []
    for pid, u in user_of.items():
        if user and u != user:
            continue
        if not alive(pid):
            continue
        rows.append((int(pid), u, ip_of.get(pid) or "-"))
    return sorted(rows)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--user")
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--authlog", default=AUTH)
    ap.add_argument("--tail-bytes", type=int, default=2 << 20)
    a = ap.parse_args()
    rows = sessions(None if a.all or not a.user else a.user, a.authlog, a.tail_bytes)
    for pid, user, ip in rows:
        print(f"{pid}\t{user}\t{ip}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
__EMBED_EOF__
chmod 755 "$ETC/lib/ssh_sessions.py"
cat > "$ETC/lib/accounts.py" << '__EMBED_EOF__'
#!/usr/bin/env python3
"""accounts.py - backup/restore akun SSH + Xray secara akurat (SSOT: db + sistem).

Pemakaian:
  accounts.py export  [--out FILE]            # JSON semua akun + verifikasi
  accounts.py restore --db-dir DIR [--json F] [--restart]
  accounts.py restore --json F [--restart]
  accounts.py verify  [--db-dir DIR | --json F]

Prinsip:
  * db/*.txt = sumber kebenaran akun panel; sistem (Linux user, config Xray) dicek
    dan diselaraskan, bukan sekadar disalin.
  * restore bersifat REPLACE untuk protokol yang ada di sumber: akun yang tidak
    ada di backup dibuang dari config Xray (orphan panel), akun non-active tidak
    dimasukkan ke config.
  * password SSH selalu di-set ulang dari backup (bukan "skip kalau user ada"),
    expiry disamakan dengan shadow, status lock/unlock ikut backup.
  * hasil restore diverifikasi dan diverifikasi ulang oleh `verify` (exit 1 bila
    ada selisih) — bukan sekadar "selesai".
"""
import argparse
import json
import os
import re
import subprocess
import sys

DB_DIR = "/etc/mytunnel/db"
XRAY_CFG = "/usr/local/etc/xray/config.json"
PID_SIDECAR = "ssh_pidlimit.txt"
PROTOS = ("vmess", "vless", "trojan")
TAGS = {p: (f"{p}-ws", f"{p}-grpc", f"{p}-hu", f"{p}-xh") for p in PROTOS}
SYS_SKIP = {"root", "debian", "ubuntu", "admin", "lighthouse", "nobody", "sshd", "dropbear"}


def sh(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


# ── db ──────────────────────────────────────────────────────────────────────
def read_db(directory=DB_DIR):
    out = {"ssh": [], "vmess": [], "vless": [], "trojan": [], "pid": {}}
    ssh_path = os.path.join(directory, "ssh.txt")
    if os.path.exists(ssh_path):
        for line in open(ssh_path, encoding="utf-8", errors="replace"):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            f = line.split("|")
            f += [""] * (5 - len(f))
            out["ssh"].append({"user": f[0], "password": f[1], "expiry": f[2] or "2099-01-01",
                               "limit_ip": f[3] or "0", "status": f[4] or "active"})
    for p in PROTOS:
        path = os.path.join(directory, f"{p}.txt")
        if not os.path.exists(path):
            continue
        for line in open(path, encoding="utf-8", errors="replace"):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            f = line.split("|")
            f += [""] * (7 - len(f))
            out[p].append({"user": f[0], "secret": f[1], "expiry": f[2] or "2099-01-01",
                           "limit_ip": f[3] or "0", "quota": f[4] or "0",
                           "used": f[5] or "0", "status": f[6] or "active"})
    sside = os.path.join(directory, PID_SIDECAR)
    if os.path.exists(sside):
        for line in open(sside, encoding="utf-8", errors="replace"):
            f = line.strip().split("|")
            if len(f) >= 2 and f[1].isdigit():
                out["pid"][f[0]] = int(f[1])
    return out


def read_json(path):
    d = json.load(open(path, encoding="utf-8"))
    out = {"ssh": [], "vmess": [], "vless": [], "trojan": [], "pid": {}}
    for a in d.get("ssh") or []:
        out["ssh"].append({"user": a.get("user", ""), "password": a.get("password", ""),
                           "expiry": a.get("expiry") or "2099-01-01",
                           "limit_ip": str(a.get("limit") or a.get("limit_ip") or 0),
                           "status": a.get("status") or "active"})
        if int(a.get("limit_pid") or 0) > 0:
            out["pid"][a["user"]] = int(a["limit_pid"])
    for p in PROTOS:
        for a in d.get(p) or []:
            out[p].append({"user": a.get("user", ""),
                           "secret": a.get("secret") or a.get("uuid") or a.get("password") or "",
                           "expiry": a.get("expiry") or "2099-01-01",
                           "limit_ip": str(a.get("limit_ip") or 0), "quota": str(a.get("quota") or 0),
                           "used": str(a.get("used") or 0), "status": a.get("status") or "active"})
    return out


# ── sistem ──────────────────────────────────────────────────────────────────
def shadow_info(user):
    """(status, expiry_iso) dari /etc/shadow + passwd -S."""
    status, expiry = "NP", None
    r = sh(["passwd", "-S", user])
    if r.returncode == 0 and r.stdout.split():
        flag = r.stdout.split()[1]
        status = {"P": "active", "L": "locked", "NP": "nopass"}.get(flag, flag)
    try:
        for line in open("/etc/shadow", encoding="utf-8", errors="replace"):
            f = line.rstrip("\n").split(":")
            if f[0] == user and len(f) >= 8:
                days = f[7].strip()
                if days and days.isdigit():
                    import datetime
                    expiry = (datetime.date(1970, 1, 1) + datetime.timedelta(days=int(days))).isoformat()
                break
    except OSError:
        pass
    return status, expiry


def sys_user_exists(user):
    r = sh(["id", user])
    return r.returncode == 0


# ── xray ────────────────────────────────────────────────────────────────────
def load_cfg(path=XRAY_CFG):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def cfg_clients(cfg, proto):
    found = {}
    for ib in cfg.get("inbounds") or []:
        if ib.get("tag") not in TAGS[proto]:
            continue
        for c in ((ib.get("settings") or {}).get("clients") or []):
            em = c.get("email") or ""
            if em:
                found.setdefault(em, 0)
                found[em] += 1
    return found


def apply_clients(cfg, proto, rows):
    """Set clients semua inbound proto = akun active di rows (replace + prune)."""
    secret_key = "password" if proto == "trojan" else "id"
    allowed = {}
    for r in rows:
        if r["status"] != "active" or not r["user"] or not r["secret"]:
            continue
        allowed[f"{r['user']}-{proto}@tunnel"] = r["secret"]
    pattern = re.compile(rf"^(.+)-{proto}@tunnel$")
    changed = 0
    for ib in cfg.get("inbounds") or []:
        if ib.get("tag") not in TAGS[proto]:
            continue
        cur = (ib.get("settings") or {}).get("clients") or []
        keep = []
        seen = set()
        for c in cur:
            em = c.get("email") or ""
            if em in allowed:
                nc = {secret_key: allowed[em], "level": 0, "email": em}
                keep.append(nc)
                seen.add(em)
            elif pattern.match(em):
                pass          # orphan panel account -> dibuang
            else:
                keep.append(c)  # client asing (bukan pola panel) dipertahankan
        for em, sec in allowed.items():
            if em not in seen:
                keep.append({secret_key: sec, "level": 0, "email": em})
        ib.setdefault("settings", {})["clients"] = keep
        changed += 1
    return changed


def write_cfg(cfg, path=XRAY_CFG):
    tmp = path + ".tmp-accounts"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(cfg, fh, indent=2)
        fh.write("\n")
    shutil_mode = os.stat(path).st_mode & 0o777 if os.path.exists(path) else 0o644
    os.chmod(tmp, shutil_mode)
    os.replace(tmp, path)


def xray_test(path=XRAY_CFG):
    r = sh(["xray", "run", "-test", "-c", path])
    return r.returncode == 0, (r.stdout + r.stderr).strip()


# ── verify ──────────────────────────────────────────────────────────────────
def verify(data, cfg=None, verbose=True):
    problems = []
    if cfg is None:
        try:
            cfg = load_cfg()
        except (OSError, ValueError) as e:
            return ["config Xray tak terbaca: %s" % e]

    ssh_db = {r["user"]: r for r in data["ssh"] if r["user"]}
    sys_rows = 0
    for u, r in ssh_db.items():
        if u in SYS_SKIP:
            continue
        if not sys_user_exists(u):
            problems.append(f"SSH {u}: user Linux tidak ada")
            continue
        st, exp = shadow_info(u)
        want = "locked" if r["status"] != "active" else "active"
        if st != want:
            problems.append(f"SSH {u}: status sistem={st} db={want}")
        if exp and r["expiry"] and exp[:10] != r["expiry"][:10]:
            # shadow menyimpan expiry+1 hari (berakhir 00:00), toleransi 1 hari
            import datetime
            try:
                ok_exp = (datetime.date.fromisoformat(exp[:10])
                          - datetime.timedelta(days=1)).isoformat() == r["expiry"][:10]
            except ValueError:
                ok_exp = False
            if not ok_exp:
                problems.append(f"SSH {u}: expiry sistem={exp} db={r['expiry']}")
        sys_rows += 1

    for p in PROTOS:
        rows = [r for r in data[p] if r["user"]]
        active = {f"{r['user']}-{p}@tunnel" for r in rows if r["status"] == "active"}
        got = cfg_clients(cfg, p)
        for em in sorted(active):
            n = got.get(em, 0)
            if n != 4:
                problems.append(f"{p.upper()} {em}: client di {n}/4 inbound")
        pattern = re.compile(rf"^(.+)-{p}@tunnel$")
        db_users = {r["user"] for r in rows}
        for em in got:
            m = pattern.match(em)
            if m and m.group(1) not in db_users:
                problems.append(f"{p.upper()} {em}: client yatim di config (tak ada di db)")
            if m and m.group(1) in db_users:
                r = next(x for x in rows if x["user"] == m.group(1))
                if r["status"] != "active":
                    problems.append(f"{p.upper()} {em}: akun {r['status']} tapi masih di config")

    if verbose:
        print(f"ssh={len(ssh_db)} (sistem ok {sys_rows}) "
              + " ".join(f"{p}={len([r for r in data[p] if r['user']])}" for p in PROTOS))
        for p in problems[:20]:
            print("  ! " + p)
        print("RESULT:", "OK" if not problems else f"{len(problems)} masalah")
    return problems


def write_db(data, directory=DB_DIR):
    os.makedirs(directory, exist_ok=True)
    with open(os.path.join(directory, "ssh.txt"), "w", encoding="utf-8") as fh:
        for r in data["ssh"]:
            if not r["user"]:
                continue
            fh.write("|".join([r["user"], r["password"] or "", r["expiry"] or "2099-01-01",
                               str(r["limit_ip"] or 0), r["status"] or "active"]) + "\n")
    for p in PROTOS:
        with open(os.path.join(directory, f"{p}.txt"), "w", encoding="utf-8") as fh:
            for r in data[p]:
                if not r["user"]:
                    continue
                fh.write("|".join([r["user"], r["secret"] or "", r["expiry"] or "2099-01-01",
                                   str(r["limit_ip"] or 0), str(r["quota"] or 0),
                                   str(r["used"] or 0), r["status"] or "active"]) + "\n")
    for f in ("ssh.txt", "vmess.txt", "vless.txt", "trojan.txt"):
        try:
            os.chmod(os.path.join(directory, f), 0o600)
        except OSError:
            pass


# ── restore ─────────────────────────────────────────────────────────────────
def restore_ssh(data):
    ok = fail = 0
    shell_ok = False
    try:
        shells = open("/etc/shells").read()
        if "/bin/false" not in shells:
            with open("/etc/shells", "a") as fh:
                fh.write("/bin/false\n")
    except OSError:
        pass
    shell_ok = True
    for r in data["ssh"]:
        u = r["user"]
        if not u or u in SYS_SKIP:
            continue
        exp = r["expiry"] or "2099-01-01"
        try:
            import datetime
            base = datetime.date.fromisoformat(exp[:10])
            sys_exp = (base + datetime.timedelta(days=1)).isoformat()
        except ValueError:
            sys_exp = exp
        if not sys_user_exists(u):
            res = sh(["useradd", "-m", "-s", "/bin/false", "-e", sys_exp, u])
            if res.returncode != 0:
                print(f"  ! useradd gagal {u}: {res.stderr.strip()}")
                fail += 1
                continue
        # password SELALU dikembalikan dari backup (jangan bergantung user lama)
        if r["password"]:
            res = sh(["chpasswd"], input=f"{u}:{r['password']}\n")
            if res.returncode != 0:
                print(f"  ! chpasswd gagal {u}: {res.stderr.strip()}")
                fail += 1
                continue
        sh(["chage", "-E", sys_exp, u])
        if r["status"] != "active":
            sh(["usermod", "-L", u])
        else:
            sh(["usermod", "-U", u])
        home = f"/home/{u}"
        if not os.path.isdir(home):
            sh(["mkdir", "-p", home])
            sh(["chown", f"{u}:{u}", home])
            sh(["chmod", "700", home])
        ok += 1
    return ok, fail


def restore_xray(data):
    cfg = load_cfg()
    counts = {}
    for p in PROTOS:
        counts[p] = apply_clients(cfg, p, data[p])
    write_cfg(cfg)
    good, out = xray_test()
    if not good:
        return False, out
    return True, " ".join(f"{p}:{counts[p]}" for p in PROTOS)


def cmd_restore(args):
    if args.json:
        data = read_json(args.json)
        src = args.json
    else:
        data = read_db(args.db_dir or DB_DIR)
        src = args.db_dir or DB_DIR
    print(f"[restore] sumber: {src}")
    if args.json:                    # db/*.txt WAJIB ikut dipulihkan (SSOT panel)
        write_db(data, args.db_dir or DB_DIR)
        print(f"[db] ditulis ulang ke {args.db_dir or DB_DIR}")
    ok, fail = restore_ssh(data)
    print(f"[ssh] {ok} akun diselaraskan, {fail} gagal")
    if args.no_xray:
        xr_ok, info = True, "dilewati"
    else:
        xr_ok, info = restore_xray(data)
    print(f"[xray] {'ok' if xr_ok else 'GAGAL'} {info}")
    # sidecar limit PID
    side = os.path.join(args.db_dir or DB_DIR, PID_SIDECAR)
    if data["pid"]:
        os.makedirs(os.path.dirname(side), exist_ok=True)
        with open(side, "w", encoding="utf-8") as fh:
            for u, v in sorted(data["pid"].items()):
                if int(v) > 0:
                    fh.write(f"{u}|{int(v)}\n")
        os.chmod(side, 0o600)
    problems = verify(data)
    if args.restart and xr_ok:
        sh(["systemctl", "restart", "xray"])
    return 0 if (xr_ok and not problems and fail == 0) else 1


def cmd_export(args):
    data = read_db(args.db_dir or DB_DIR)
    try:
        cfg = load_cfg()
    except (OSError, ValueError):
        cfg = {}
    problems = verify(data, cfg if cfg else None, verbose=False)
    # gabungkan kebenaran sistem ke JSON supaya restore bisa diverifikasi
    for r in data["ssh"]:
        u = r["user"]
        st, exp = shadow_info(u) if u and u not in SYS_SKIP else ("-", None)
        r["sys_exists"] = sys_user_exists(u) if u else False
        r["sys_status"] = st
        r["sys_expiry"] = exp
        r["limit_pid"] = int(data["pid"].get(u, 0))
    doc = {
        "meta": {
            "script": "MyTunnel",
            "created": __import__("datetime").datetime.now().isoformat(timespec="seconds"),
            "count": {"ssh": len(data["ssh"])} | {p: len(data[p]) for p in PROTOS},
            "verified": not problems,
            "problems": problems[:50],
        },
        "ssh": data["ssh"],
        "vmess": [dict(r, uuid=r["secret"]) for r in data["vmess"]],
        "vless": [dict(r, uuid=r["secret"]) for r in data["vless"]],
        "trojan": data["trojan"],
        "xray_clients": {p: cfg_clients(cfg, p) for p in PROTOS} if cfg else {},
    }
    out = args.out
    if out:
        os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
        with open(out, "w", encoding="utf-8") as fh:
            json.dump(doc, fh, indent=2)
            fh.write("\n")
        os.chmod(out, 0o600)
        print(out)
    else:
        print(json.dumps(doc, indent=2))
    return 0 if not problems else 0  # export tetap sukses; status ada di meta


def cmd_verify(args):
    data = read_json(args.json) if args.json else read_db(args.db_dir or DB_DIR)
    problems = verify(data)
    return 0 if not problems else 1


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    e = sub.add_parser("export")
    e.add_argument("--out")
    e.add_argument("--db-dir")
    r = sub.add_parser("restore")
    r.add_argument("--db-dir")
    r.add_argument("--json")
    r.add_argument("--restart", action="store_true")
    r.add_argument("--no-xray", action="store_true")
    v = sub.add_parser("verify")
    v.add_argument("--db-dir")
    v.add_argument("--json")
    a = ap.parse_args()
    if a.cmd == "export":
        return cmd_export(a)
    if a.cmd == "restore":
        return cmd_restore(a)
    return cmd_verify(a)


if __name__ == "__main__":
    sys.exit(main())
__EMBED_EOF__
chmod 755 "$ETC/lib/accounts.py"
cat > "$ETC/lib/notify.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel lib/notify.sh - notifikasi HTML ke admin via bot.conf
# Format:
#   <pre>DOMAIN : ..  ISP : ..</pre> <blockquote>JUDUL</blockquote> isi <b>Total : N</b>
# Dipakai cron: autoexpire.sh, autoexpire_xray.sh, limitip.sh, limitip_xray.sh
# Toggle: /etc/mytunnel/config/notify.conf  (NOTIFY_EXPIRED / NOTIFY_MULTILOGIN = on|off)
# shellcheck disable=SC1091,SC1090
NTF_BASE="${MYTUNNEL_PREFIX:-}"
NTF_ETC="$NTF_BASE/etc/mytunnel"; [ -d "$NTF_ETC" ] || NTF_ETC="/etc/mytunnel"
NTF_STATE="$NTF_BASE/var/lib/mytunnel/state"; [ -d "$(dirname "$NTF_STATE")" ] || NTF_STATE="/var/lib/mytunnel/state"
NTF_LOG="$NTF_BASE/var/log/mytunnel.log"; [ -f "$NTF_LOG" ] || NTF_LOG="/var/log/mytunnel.log"

ntf_conf() {  # load bot + toggle config
  NTF_TOKEN=""; NTF_ADMIN=""
  [ -f "$NTF_ETC/config/bot.conf" ] && . "$NTF_ETC/config/bot.conf" 2>/dev/null || true
  NTF_TOKEN="${BOT_TOKEN:-}"; NTF_ADMIN="${ADMIN_ID:-}"
  NOTIFY_EXPIRED=on; NOTIFY_MULTILOGIN=on
  [ -f "$NTF_ETC/config/notify.conf" ] && . "$NTF_ETC/config/notify.conf" 2>/dev/null || true
  return 0
}
ntf_enabled() { # $1=expired|multilogin
  ntf_conf
  case "$1" in
    expired)     [ "${NOTIFY_EXPIRED:-on}" = on ] ;;
    multilogin)  [ "${NOTIFY_MULTILOGIN:-on}" = on ] ;;
    *) return 1 ;;
  esac
}
ntf_domain() {
  local d
  d=$(cat "$NTF_ETC/config/domain.txt" 2>/dev/null | head -1 | tr -d ' \r\n')
  [ -n "$d" ] || d="unknown"
  printf '%s' "$d"
}
ntf_isp() {  # cache 6 jam, fallback "-"
  local c="$NTF_STATE/ntf_isp.cache" v age
  mkdir -p "$NTF_STATE" 2>/dev/null || true
  if [ -s "$c" ]; then
    age=$(( $(date +%s) - $(stat -c %Y "$c" 2>/dev/null || echo 0) ))
    if [ "$age" -lt 21600 ]; then
      v=$(cat "$c" 2>/dev/null)
      if [[ "$v" =~ ^AS[0-9]+[[:space:]]+ ]]; then v="${v#${BASH_REMATCH[0]}}"; fi
      if [ -n "$v" ] && [ "$v" != "-" ]; then printf '%s' "$v"; return 0; fi
    fi
  fi
  v=$(curl -4 -fsS --max-time 6 "http://ip-api.com/json/?fields=isp" 2>/dev/null \
      | sed -n 's/.*"isp":"\([^"]*\)".*/\1/p' | head -1)
  if [ -z "$v" ]; then
    v=$(curl -4 -fsS --max-time 6 "https://ipinfo.io/org" 2>/dev/null | head -1)
  fi
  if [[ "$v" =~ ^AS[0-9]+[[:space:]]+ ]]; then v="${v#${BASH_REMATCH[0]}}"; fi
  [ -z "$v" ] && v="-"
  [ "$v" != "-" ] && printf '%s' "$v" > "$c" 2>/dev/null || rm -f "$c" 2>/dev/null || true
  printf '%s' "$v"
}
ntf_head() { printf '<pre>DOMAIN : %s\nISP    : %s</pre>' "$(ntf_domain)" "$(ntf_isp)"; }
ntf_send() {  # $1 = html
  local token admin i
  ntf_conf
  token="$NTF_TOKEN"; admin="$NTF_ADMIN"
  { [ -z "$token" ] || [ -z "$admin" ]; } && return 0
  for i in 1 2 3; do
    curl -s -m 15 -o /dev/null \
      --data-urlencode "chat_id=$admin" --data-urlencode "text=$1" \
      --data-urlencode "parse_mode=HTML" --data-urlencode "disable_web_page_preview=true" \
      "https://api.telegram.org/bot${token}/sendMessage" 2>/dev/null && return 0
    sleep 2
  done
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] notify: gagal kirim ke Telegram" >> "$NTF_LOG" 2>/dev/null || true
}

# ── expired ────────────────────────────────────────────────────────────────
# $1 = judul blok (mis. "SSH/Dropbear Account Expired")
# stdin = baris "user|expiry" (satu per akun). Dedup: hanya akun yang belum
# pernah dinotifkan untuk expiry yang sama (state notify_exp_<label>_<user>).
ntf_expired() {
  local title="$1" user exp key st_file body="" n=0 seen="|"
  { [ "${NTF_FORCE:-0}" = 1 ] || ntf_enabled expired; } || { cat >/dev/null; return 0; }
  while IFS='|' read -r user exp; do
    user=${user%%$'\r'}; exp=${exp%%$'\r'}
    [ -n "$user" ] || continue
    # Hanya baris user|YYYY-MM-DD yang valid; entri rusak seperti "| 0" diabaikan.
    case "$exp" in
      [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
      *) continue ;;
    esac
    case "$seen" in *"|$user|"*) continue ;; esac
    seen+="$user|"
    key=$(printf '%s' "$title" | tr -c 'A-Za-z0-9' '_')
    st_file="$NTF_STATE/notify_exp_${key}_${user}"
    [ -f "$st_file" ] && [ "$(cat "$st_file" 2>/dev/null)" = "$exp" ] && continue
    body+="$user | $exp"$'\n'
    n=$((n + 1))
    printf '%s' "$exp" > "$st_file" 2>/dev/null || true
  done
  [ "$n" -eq 0 ] && return 0
  ntf_send "$(ntf_head)
<blockquote>${title}</blockquote>
<pre>${body%$'\n'}</pre>

<b>Total : $n</b>"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] notify expired $title ($n)" >> "$NTF_LOG" 2>/dev/null || true
}

# ── multi login ────────────────────────────────────────────────────────────
# $1 = judul ("Multi Login SSH"), $2 = user, stdin = baris "HH:MM:SS IP"
ntf_multilogin() {
  local title="$1" user="$2" lines=""
  { [ "${NTF_FORCE:-0}" = 1 ] || ntf_enabled multilogin; } || { cat >/dev/null; return 0; }
  lines=$(awk 'NF {last[$2]=$0} END {for (i in last) print last[i]}' | sort | head -8)
  [ -n "$lines" ] || return 0
  ntf_send "$(ntf_head)
<blockquote>${title}</blockquote>
✓ ${user}
${lines}"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] notify multilogin $title $user" >> "$NTF_LOG" 2>/dev/null || true
}

# Sesi SSH user -> "HH:MM:SS IP" dari auth.log (dropbear/sshd), terbaru per IP
ntf_ssh_details() {
  local user="$1" al="${SSH_AUTHLOG:-/var/log/auth.log}" py="$NTF_ETC/lib/ssh_sessions.py"
  [ -r "$al" ] || al="/var/log/auth.log"
  [ -r "$al" ] || return 0
  # Jalur utama: ssh_sessions.py memberi PID+IP yang benar (dropbear child = root),
  # waktu diambil dari baris auth.log PID tersebut.
  if command -v python3 >/dev/null 2>&1 && [ -r "$py" ]; then
    python3 "$py" --user "$user" --authlog "$al" 2>/dev/null | while IFS=$'\t' read -r pid _u ip; do
      [ -z "$pid" ] || [ -z "$ip" ] || [ "$ip" = "-" ] && continue
      t=$(tail -c 262144 "$al" 2>/dev/null | grep -aF "[$pid]:" | tail -1 | awk '{print $3}')
      printf '%s %s\n' "${t:--}" "$ip"
    done | awk 'NF {last[$2]=$0} END {for (i in last) print last[i]}' | sort | head -8
    return 0
  fi
  # Fallback tanpa python: baris "Accepted ... for <user> from IP"
  tail -c 524288 "$al" 2>/dev/null | awk -v u="$user" '
    /Accepted / && $0 ~ ("for " u " ") {
      ip=""
      if (match($0, /from [0-9a-fA-F.:]+/)) { ip=substr($0, RSTART+5, RLENGTH-5) }
      sub(/:[0-9]+$/, "", ip); gsub(/[\[\]]/,"",ip)
      if (ip=="" || ip=="127.0.0.1" || ip=="::1") next
      last[ip]=$3
    }
    END { for (i in last) print last[i], i }' | sort | head -8
}

# ── toggle & test (dipakai menu 5 & login-report) ──────────────────────────
ntf_toggle() { # $1=expired|multilogin
  local key conf="$NTF_ETC/config/notify.conf" cur new
  case "$1" in
    expired) key=NOTIFY_EXPIRED ;;
    multilogin) key=NOTIFY_MULTILOGIN ;;
    *) echo "usage: ntf_toggle expired|multilogin" >&2; return 2 ;;
  esac
  mkdir -p "$(dirname "$conf")" 2>/dev/null || true
  [ -f "$conf" ] || printf 'NOTIFY_EXPIRED=on\nNOTIFY_MULTILOGIN=on\n' > "$conf"
  cur=$(sed -n "s/^${key}=//p" "$conf" | head -1); [ -n "$cur" ] || cur=on
  [ "$cur" = on ] && new=off || new=on
  grep -v "^${key}=" "$conf" > "$conf.tmp" 2>/dev/null || true
  printf '%s=%s\n' "$key" "$new" >> "$conf.tmp"
  mv -f "$conf.tmp" "$conf" 2>/dev/null || true
  chmod 600 "$conf" 2>/dev/null || true
  printf '%s -> %s\n' "$key" "$new"
}
ntf_test() { # kirim contoh dua notifikasi (abaikan toggle)
  NTF_FORCE=1
  ntf_conf
  printf 'contoh_ssh|%s\n' "$(date -d '+1 day' +%F 2>/dev/null || echo 2026-12-31)" \
    | ntf_expired "SSH/Dropbear Account Expired"
  printf '11:23:09 140.213.179.178\n11:24:52 140.213.20.79\n' \
    | ntf_multilogin "Multi Login SSH" "contoh_ssh"
  NTF_FORCE=0
}
__EMBED_EOF__
chmod 644 "$ETC/lib/notify.sh"
cat > "$ETC/lib/ssh_helpers.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel lib/ssh_helpers.sh - DB & user helpers (60 col, flock, no eval)
# shellcheck disable=SC1091,SC1090
# Preserve BASE if caller already set full /etc/mytunnel path (menu)
if [[ "${BASE:-}" == *"/etc/mytunnel"* ]]; then
  ETC="$BASE"
else
  BASE="${MYTUNNEL_PREFIX:-}"
  ETC="${BASE}/etc/mytunnel"
fi
DB="$ETC/db/ssh.txt"
DB_LOCK="$ETC/db/.ssh.lock"
LOG="${MYTUNNEL_PREFIX:-}/var/log/mytunnel.log"
[ -z "${MYTUNNEL_PREFIX:-}" ] && LOG="/var/log/mytunnel.log"
# DOMAIN_FILE="$ETC/config/domain.txt"  # unused - _get_domain() uses cat directly
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

# System users that must never be created/overwritten
_SYS_DENY="root daemon bin sys sync games man lp mail news uucp proxy www-data backup list irc gnats nobody systemd-network systemd-resolve systemd-timesync messagebus syslog apt tss uuidd tcpdump avahi-autoipd usbmux dnsmasq rtkit cups-pkgslp saned sshd pollinate hermes"

_ensure_db() {
  mkdir -p "$(dirname "$DB")" 2>/dev/null || true
  [ -f "$DB" ] || touch "$DB" 2>/dev/null || true
  chmod 600 "$DB" 2>/dev/null || true
  [ -f "$DB_LOCK" ] || touch "$DB_LOCK" 2>/dev/null || true
  chmod 600 "$DB_LOCK" 2>/dev/null || true
}

_is_system_user() {
  local u="$1"
  local w
  for w in $_SYS_DENY; do [ "$u" = "$w" ] && return 0; done
  # also deny if uid < 1000 exists
  if id "$u" >/dev/null 2>&1; then
    local uid
    uid=$(id -u "$u" 2>/dev/null || echo 1000)
    [ "$uid" -lt 1000 ] 2>/dev/null && return 0
  fi
  return 1
}

validate_ssh_username() {
  local u="$1"
  [[ "$u" =~ ^[a-z0-9_]{3,16}$ ]] || return 1
  _is_system_user "$u" && return 1
  return 0
}

ssh_user_exists() {
  local u="$1"
  _ensure_db
  grep -q "^${u}|" "$DB" 2>/dev/null
}

ssh_get_field() {
  local u="$1" idx="$2"
  _ensure_db
  awk -F'|' -v u="$u" -v c="$idx" '$1==u{print $c}' "$DB" 2>/dev/null | head -1
}

ssh_set_field() {
  local u="$1" idx="$2" val="$3"
  _ensure_db
  local tmp
  tmp=$(mktemp)
  # flock write
  (
    flock -x 200
    awk -F'|' -v OFS='|' -v u="$u" -v c="$idx" -v v="$val" '
      $1==u { $c=v } 1
    ' "$DB" > "$tmp" 2>/dev/null && cat "$tmp" > "$DB" 2>/dev/null
    chmod 600 "$DB" 2>/dev/null || true
  ) 200>"$DB_LOCK" 2>/dev/null || {
    awk -F'|' -v OFS='|' -v u="$u" -v c="$idx" -v v="$val" '$1==u{$c=v}1' "$DB" > "$tmp" 2>/dev/null && cat "$tmp" > "$DB" 2>/dev/null
    chmod 600 "$DB" 2>/dev/null || true
  }
  rm -f "$tmp" 2>/dev/null || true
}

_random_pass() {
  local p=""
  if command -v openssl >/dev/null 2>&1; then
    p=$(openssl rand -base64 12 2>/dev/null | tr -dc 'a-zA-Z0-9' | head -c 8)
  fi
  [ -z "$p" ] && p=$(head -c 32 /dev/urandom 2>/dev/null | tr -dc 'a-zA-Z0-9' | head -c 8)
  [ -z "$p" ] && p=$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | head -c 8)
  echo "$p"
}

_expiry_date() {
  local days="$1"
  date -d "+${days} days" +%Y-%m-%d 2>/dev/null || date -v+"${days}d" +%Y-%m-%d 2>/dev/null || echo "2099-01-01"
}

_days_left() {
  local exp="$1"
  local sec_exp sec_now
  # ceil: expiry is end of day 23:59:59, so today still 1d not 0d
  sec_exp=$(date -d "$exp 23:59:59" +%s 2>/dev/null || date -d "$exp" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$exp" +%s 2>/dev/null || echo 0)
  sec_now=$(date +%s 2>/dev/null)
  local diff=$((sec_exp - sec_now))
  [ "$diff" -lt 0 ] && echo 0 && return
  echo $(( (diff + 86399) / 86400 ))
}

ssh_create() {
  local user="$1" pass="$2" days="$3" limit_ip="$4" limit_pid="${5:-0}"
  _ensure_db
  [ -z "$user" ] && { echo -e "${RED}Username kosong${RESET}" >&2; return 2; }
  if ! validate_ssh_username "$user"; then
    echo -e "${RED}Username tidak valid: $user (a-z0-9_ 3-16, bukan system user)${RESET}" >&2
    return 2
  fi
  if ssh_user_exists "$user"; then
    echo -e "${RED}User sudah ada di DB: $user${RESET}" >&2; return 2
  fi
  if id "$user" >/dev/null 2>&1; then
    echo -e "${RED}User sistem sudah ada: $user${RESET}" >&2; return 2
  fi
  [ -z "$pass" ] && pass=$(_random_pass)
  [[ "$days" =~ ^[0-9]+$ ]] || days=30
  [ "$days" -lt 1 ] && days=1
  [ "$days" -gt 3650 ] && days=3650
  [[ "$limit_ip" =~ ^[0-9]+$ ]] || limit_ip=0
  [[ "$limit_pid" =~ ^[0-9]+$ ]] || limit_pid=0
  local expiry
  expiry=$(_expiry_date "$days")
  # system user create (or simulate in test mode)
  if [ -n "${MYTUNNEL_PREFIX:-}" ]; then
    # TEST MODE: simulasi
    :
  else
    # ensure /bin/false in shells
    grep -qx "/bin/false" /etc/shells 2>/dev/null || echo "/bin/false" >> /etc/shells 2>/dev/null || true
    # useradd: -M no home, -s /bin/false, -e expiry+1 (system expiry tomorrow 00:00 = valid till 23:59:59 of expiry day)
    local _sys_exp
    _sys_exp=$(date -d "$expiry +1 day" +%Y-%m-%d 2>/dev/null || date -d "$expiry" +%Y-%m-%d 2>/dev/null || echo "$expiry")
    # useradd -m (bukan -M): dropbear 2019 chdir ke home user setelah auth,
    # home yang tidak ada -> "Error changing directory" -> koneksi langsung putus
    # walau password benar (gejala: RC=1, log menunjukkan auth SUCCEEDED). 
    # -m membuat home tersedia dan akun tetap -s /bin/false (tak bisa shell login).
    if ! useradd -m -s /bin/false -e "$_sys_exp" "$user" 2>&1; then
      echo -e "${RED}Gagal useradd $user${RESET}" >&2; return 1
    fi
    if ! echo "$user:$pass" | chpasswd 2>&1; then
      userdel -r "$user" 2>/dev/null || userdel "$user" 2>/dev/null || true
      echo -e "${RED}Gagal chpasswd $user${RESET}" >&2; return 1
    fi
  fi
  # write DB with flock
  local line="${user}|${pass}|${expiry}|${limit_ip}|active"
  (
    flock -x 200
    echo "$line" >> "$DB" 2>/dev/null
    chmod 600 "$DB" 2>/dev/null || true
  ) 200>"$DB_LOCK" 2>/dev/null || {
    echo "$line" >> "$DB" 2>/dev/null
    chmod 600 "$DB" 2>/dev/null || true
  }
  # limit PID: sidecar, bukan kolom DB (pembaca DB lama tetap 5 kolom)
  _ssh_pidlimit_set "$user" "$limit_pid" 2>/dev/null || true
  # jangan log password
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ssh create $user exp=$expiry limit_ip=$limit_ip limit_pid=$limit_pid" >> "$LOG" 2>/dev/null || true
  # ZiVPN UDP: username SSH = password ZiVPN (diam bila zivpn tak terpasang)
  _zivpn_add "$user"
  return 0
}

ssh_delete() {
  local user="$1"
  _ensure_db
  [ -z "$user" ] && { echo -e "${RED}Username kosong${RESET}" >&2; return 2; }
  if ! ssh_user_exists "$user"; then
    echo -e "${YELLOW}User tidak ada di DB: $user${RESET}" >&2
    # still try system delete if exists
  fi
  if [ -n "${MYTUNNEL_PREFIX:-}" ]; then
    # TEST MODE: no system delete
    :
  else
    # kill sesi aktif
    pkill -u "$user" 2>/dev/null || true
    # also kill by pts
    who 2>/dev/null | awk -v u="$user" '$1==u{print $2}' | while read -r tty; do pkill -t "$tty" 2>/dev/null || true; done
    userdel -r "$user" 2>/dev/null || userdel "$user" 2>/dev/null || true
  fi
  # remove from DB
  local tmp
  tmp=$(mktemp)
  (
    flock -x 200
    grep -v "^${user}|" "$DB" > "$tmp" 2>/dev/null || true
    cat "$tmp" > "$DB" 2>/dev/null
    chmod 600 "$DB" 2>/dev/null || true
  ) 200>"$DB_LOCK" 2>/dev/null || {
    grep -v "^${user}|" "$DB" > "$tmp" 2>/dev/null || true
    cat "$tmp" > "$DB" 2>/dev/null
    chmod 600 "$DB" 2>/dev/null || true
  }
  rm -f "$tmp" 2>/dev/null || true
  _ssh_pidlimit_del "$user" 2>/dev/null || true
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ssh delete $user" >> "$LOG" 2>/dev/null || true
  # ZiVPN UDP: cabut username dari password list (jaga minimal "zivpn")
  _zivpn_del "$user"
  echo -e "${GREEN}User $user dihapus${RESET}"
}

# helper cek service/port aktif (dipakai print_account_info) - tidak hardcode port
_mt_port_active() {
  local svc="$1" csv="$2"
  [ -z "$csv" ] && return 1
  # TEST MODE: cek sim files instead of always ON
  if [ -n "${MYTUNNEL_PREFIX:-}" ]; then
    # if service name given, check sim file/service exists; else check csv sim
    if [ -n "$svc" ]; then
      case "$svc" in
        nginx|sshd|dropbear) return 0 ;;
        squid) [ -f "${MYTUNNEL_PREFIX}/etc/systemd/system/mytunnel-squid.service" ] && return 0 || { [ -f "${MYTUNNEL_PREFIX}/var/log/squid-sim.log" ] && return 0; return 1; } ;;
        mytunnel-udpgw|badvpn-udpgw|badproxy) [ -f "${MYTUNNEL_PREFIX}/var/log/udpgw-sim.log" ] && return 0 || return 1 ;;
        mytunnel-ohp-ssh|ohp) [ -f "${MYTUNNEL_PREFIX}/etc/systemd/system/mytunnel-ohp-ssh.service" ] && return 0 || { [ -f "${MYTUNNEL_PREFIX}/var/log/ohp-sim.log" ] && return 0; return 1; } ;;
        mytunnel-ohp-ovpn) [ -f "${MYTUNNEL_PREFIX}/etc/systemd/system/mytunnel-ohp-ovpn.service" ] && return 0 || { [ -f "${MYTUNNEL_PREFIX}/var/log/ohp-sim.log" ] && return 0; return 1; } ;;
        mytunnel-slowdns) [ -f "${MYTUNNEL_PREFIX}/etc/mytunnel/config/slowdns.conf" ] && return 0 || [ -f "${MYTUNNEL_PREFIX}/etc/mytunnel/slowdns/server.key" ] && return 0 || [ -f "${MYTUNNEL_PREFIX}/var/log/slowdns-sim.log" ] && return 0 || return 1 ;;
        openvpn|mytunnel-openvpn-tcp|mytunnel-openvpn-udp|mytunnel-openvpn-ssl|mytunnel-openvpn-dns) [ -d "${MYTUNNEL_PREFIX}/etc/openvpn" ] && return 0 || [ -f "${MYTUNNEL_PREFIX}/var/log/openvpn-sim.log" ] && return 0 || ls "${MYTUNNEL_PREFIX}/etc/systemd/system/mytunnel-openvpn-"*.service >/dev/null 2>&1 && return 0 || return 1 ;;
        mytunnel-udp-custom|udp-custom) [ -f "${MYTUNNEL_PREFIX}/etc/mytunnel/config/udp-custom.conf" ] && return 0 || [ -f "${MYTUNNEL_PREFIX}/etc/udp/config.json" ] && return 0 || [ -f "${MYTUNNEL_PREFIX}/var/log/udp-custom-sim.log" ] && return 0 || [ -f "${MYTUNNEL_PREFIX}/etc/systemd/system/mytunnel-udp-custom.service" ] && return 0 || [ -f "${MYTUNNEL_PREFIX}/etc/systemd/system/udp-custom.service" ] && return 0 || return 1 ;;
        *) return 1 ;;
      esac
    else
      # no svc, range check - if udpgw range sample file exists, return 0
      if echo "$csv" | grep -q "-"; then
        [ -f "${MYTUNNEL_PREFIX}/var/log/udpgw-sim.log" ] && return 0 || return 1
      fi
      return 0
    fi
  fi
  if [ -n "$svc" ] && command -v systemctl >/dev/null 2>&1; then
    if systemctl is-active --quiet "$svc" 2>/dev/null; then return 0; fi
    # legacy alias: ohp -> mytunnel-ohp-ssh
    if [ "$svc" = "ohp" ] && systemctl is-active --quiet "mytunnel-ohp-ssh" 2>/dev/null; then return 0; fi
    if [ "$svc" = "badproxy" ] && systemctl is-active --quiet "mytunnel-udpgw" 2>/dev/null; then return 0; fi
    if [ "$svc" = "badvpn-udpgw" ] && systemctl is-active --quiet "mytunnel-udpgw" 2>/dev/null; then return 0; fi
  fi
  if command -v ss >/dev/null 2>&1; then
    local p
    # shellcheck disable=SC2162
    IFS=',' read -ra _mt_ports <<< "$csv"
    for p in "${_mt_ports[@]}"; do
      p=$(echo "$p" | tr -d ' ' | tr -d '\n')
      [ -z "$p" ] && continue
      # handle dash range like 7100-7600 -> check both ends + ss for any in range sample
      if echo "$p" | grep -q "-"; then
        local _s _e
        _s=$(echo "$p" | cut -d'-' -f1 | tr -d ' ')
        _e=$(echo "$p" | cut -d'-' -f2 | tr -d ' ')
        for pp in "$_s" "$_e" "7100" "7200" "7300" "7400" "7500"; do
          [ -z "$pp" ] && continue
          if ss -tlnp 2>/dev/null | grep -q ":${pp} " 2>/dev/null; then return 0; fi
          if ss -ulnp 2>/dev/null | grep -q ":${pp} " 2>/dev/null; then return 0; fi
          if ss -tulpn 2>/dev/null | grep -q ":${pp} " 2>/dev/null; then return 0; fi
        done
        continue
      fi
      if ss -tlnp 2>/dev/null | grep -q ":${p} " 2>/dev/null; then return 0; fi
      if ss -ulnp 2>/dev/null | grep -q ":${p} " 2>/dev/null; then return 0; fi
      if ss -tulpn 2>/dev/null | grep -q ":${p} " 2>/dev/null; then return 0; fi
    done
    return 1
  fi
  # fallback: jika ss tidak ada, anggap aktif jika csv terisi
  return 0
}

# blok akun SSH (persis; dipakai terminal + Telegram)
ssh_account_block() {
  local user="$1" pass="$2" expiry="$3"
  local domain
  domain=$(cat "$ETC/config/domain.txt" 2>/dev/null | head -1 | tr -d '\n' | tr -d '\r' | tr -d ' ')
  case "$domain" in ""|"-") domain="-";; esac
  local pf="$ETC/config/ports.conf"
  local OPENSSH_PORT="444" DROPBEAR_PORT="90" TLS_PORT="8443" NONTLS_PORT="80,8080" ANY_PORT="2082,2083,8880" CONFIG_PORT="81"
  local SLOWDNS_PORT="53,5300" UDP_CUSTOM_PORT="1-65535" OHP_SSH_PORT="9080" SQUID_PORT="3128" UDPGW_PORT="7100-7600"
  local OPENVPN_TCP_PORT="1194" OPENVPN_SSL_PORT="442" OPENVPN_UDP_PORT="25000" OPENVPN_DNS_PORT="53" OHP_OVPN_PORT="9088"
  # shellcheck disable=SC1090
  if [ -f "$pf" ]; then . "$pf" 2>/dev/null || true; fi
  # Tampilkan NS + public key SlowDNS untuk setiap akun create/trial.
  # Baca field NS_DOMAIN tanpa source config; jangan pernah tampilkan private key.
  # Ponytail: hanya parser NS_DOMAIN/RTYPE sederhana; perluas jika format config berubah.
  local sd_base="${MYTUNNEL_PREFIX:-}" sd_conf sd_ns="belum dikonfigurasi" sd_type="-"
  local sd_pubfile sd_pubkey="belum tersedia"
  sd_conf="${sd_base}/etc/mytunnel/config/slowdns.conf"
  sd_pubfile="${sd_base}/etc/mytunnel/slowdns/server.pub"
  [ -n "$sd_base" ] || { sd_conf="/etc/mytunnel/config/slowdns.conf"; sd_pubfile="/etc/mytunnel/slowdns/server.pub"; }
  if [ -f "$sd_conf" ]; then
    sd_ns=$(sed -n 's/^NS_DOMAIN="\([A-Za-z0-9.-]*\)"$/\1/p' "$sd_conf" 2>/dev/null | head -n1)
    sd_type=$(sed -n 's/^RTYPE="\([A-Za-z]*\)"$/\1/p' "$sd_conf" 2>/dev/null | head -n1)
    [ -n "$sd_ns" ] || sd_ns="belum dikonfigurasi"
    [ -n "$sd_type" ] || sd_type="TXT"
  fi
  if [ -s "$sd_pubfile" ]; then
    local _sd_candidate
    _sd_candidate=$(head -n1 "$sd_pubfile" 2>/dev/null | tr -d '\r\n')
    if [[ "$_sd_candidate" =~ ^[[:xdigit:]]{64}$ ]]; then sd_pubkey="$_sd_candidate"; fi
  fi
  local DASH="————————————————————————————————"
  local t n
  t=$(printf '%s' "${TLS_PORT:-}" | tr -d ' ' | cut -d',' -f1)
  n=$(printf '%s' "${NONTLS_PORT:-}" | tr -d ' ' | cut -d',' -f1)
  [ -n "$t" ] || t=443
  [ -n "$n" ] || n=80
  # blok atas: login langsung per kanal (format host:port@user:pass)
  printf '%s\n' "$DASH"
  printf '%*s%s\n' "$(( (32 - 12) / 2 ))" "" "SSH/Dropbear"
  printf '%s\n' "$DASH"
  printf '%-14s : %s:%s@%s:%s\n' "SSH WS" "$domain" "$n" "$user" "$pass"
  printf '%-14s : %s:%s@%s:%s\n' "SSH SSL" "$domain" "$t" "$user" "$pass"
  printf '%-14s : %s:%s@%s:%s\n' "SSH UDP" "$domain" "${UDP_CUSTOM_PORT:-1-65535}" "$user" "$pass"
  printf '%-14s : %s:%s@%s:%s\n' "SSH SLOWDNS" "${sd_ns%%:*}" "${SLOWDNS_PORT:-53,5300}" "$user" "$pass"
  printf '%s\n' "$DASH"
  printf '%-18s : %s\n' "HOST" "$domain"
  printf '%-18s : %s\n' "NameServer" "$sd_ns"
  printf '%-18s : %s\n' "Username" "$user"
  printf '%-18s : %s\n' "Password" "$pass"
  printf '%-18s : %s\n' "PUB Key" "$sd_pubkey"
  printf '%s\n' "$DASH"
  printf '%-18s : %s\n' "TLS" "${TLS_PORT:-}"
  printf '%-18s : %s\n' "None TLS" "${NONTLS_PORT:-}"
  printf '%-18s : %s\n' "Any" "${ANY_PORT:-}"
  printf '%-18s : %s\n' "OpenSSH" "${OPENSSH_PORT:-}"
  printf '%-18s : %s\n' "Dropbear" "${DROPBEAR_PORT:-}"
  printf '%-18s : %s\n' "SlowDNS" "${SLOWDNS_PORT:-}"
  printf '%-18s : %s\n' "UDP-Custom" "${UDP_CUSTOM_PORT:-}"
  printf '%-18s : %s\n' "OHP + SSH" "${OHP_SSH_PORT:-}"
  printf '%-18s : %s\n' "Squid Proxy" "${SQUID_PORT:-}"
  printf '%-18s : %s\n' "BadVPN UDPGW" "${UDPGW_PORT:-7100-7600}"
  printf '%-18s : %s\n' "OpenVPN TCP" "${OPENVPN_TCP_PORT:-}"
  printf '%-18s : %s\n' "OpenVPN SSL" "${OPENVPN_SSL_PORT:-}"
  printf '%-18s : %s\n' "OpenVPN UDP" "${OPENVPN_UDP_PORT:-}"
  printf '%-18s : %s\n' "OpenVPN DNS" "${OPENVPN_DNS_PORT:-}"
  printf '%-18s : %s\n' "OHP + OVPN" "${OHP_OVPN_PORT:-}"
  printf '%s\n' "$DASH"
  printf '%-18s : %s\n' "Payload WS" "GET / HTTP/1.1[crlf]Host: [host][crlf]Connection: Upgrade[crlf]User-Agent: [ua][crlf]Upgrade: websocket[crlf][crlf]"
  printf '%s\n' "$DASH"
  printf '%-18s : %s\n' "Payload ENHANCED" "PACTH / HTTP/1.1[crlf]Host: [host][crlf]Host: bug.com[crlf]Connection: Upgrade[crlf]User-Agent: [ua][crlf]Upgrade: websocket[crlf][crlf]"
  printf '%s\n' "$DASH"
  printf '%*s%s\n' "$(( (32 - 8) / 2 ))" "" "OpenVPN"
  printf '%s\n' "$DASH"
  printf 'http://%s:%s/myvpn-config.zip\n' "$domain" "${CONFIG_PORT:-81}"
  printf '%s\n' "$DASH"
  printf '%*s :  %s\n' "$(( (32 - 9) / 2 ))" "Expired" "$expiry"
  printf '%s\n' "$DASH"
}

# terminal: jarak + blok + jarak
print_ssh_account_info() {
  echo ""
  ssh_account_block "$1" "$2" "$3"
  echo ""
}



# wrapper kompatibilitas: jika proto belum load, SSH tetap jalan (satu fungsi reuse)
print_account_info() {
  print_ssh_account_info "$@" 2>/dev/null || return $?
}

# ── sesi SSH/Dropbear: PID + IP asli ────────────────────────────────────────
# dropbear-2019 di image ini menjalankan child sebagai root, jadi `pgrep -u user`
# selalu kosong dan ss tak bisa dipetakan ke user. Sumber kebenaran: auth.log
# (lib/ssh_sessions.py). IP ternormalisasi: v6 -> /64, v4-mapped -> v4,
# loopback/link-local dibuang. Sesi tanpa IP (lewat mux WS) = 1 device.
SSH_SESS_PY="${SSH_SESS_PY:-$ETC/lib/ssh_sessions.py}"
SSH_PID_DB="$ETC/db/ssh_pidlimit.txt"
_ssh_sessions() {  # $1=user -> "pid<TAB>user<TAB>ip"
  [ -n "${1:-}" ] || return 0
  if command -v python3 >/dev/null 2>&1 && [ -r "$SSH_SESS_PY" ]; then
    python3 "$SSH_SESS_PY" --user "$1" --authlog "${SSH_AUTHLOG:-/var/log/auth.log}" 2>/dev/null
  fi
}
_ssh_session_cnt() {
  local n; n=$(_ssh_sessions "${1:-}" | awk 'NF' | wc -l)
  [ "${n:-0}" -gt 0 ] && { echo "$n"; return; }
  # fallback tanpa python3: hitung proses "sshd: user" (dropbear tak terhitung)
  local m; m=$(ps -eo args --no-headers 2>/dev/null | grep -c "^sshd: ${1:-}@" 2>/dev/null)
  echo "${m:-0}"
}
_ssh_unknown_cnt() {
  local n; n=$(_ssh_sessions "${1:-}" | awk -F'\t' '$3=="-"' | wc -l); echo "${n:-0}"
}
_ssh_online_ips() {   # IP unik (tanpa loopback), dipisah spasi
  local ips
  ips=$(_ssh_sessions "${1:-}" | awk -F'\t' '$3!="-"{print $3}' | sort -u | paste -sd' ' -)
  if [ -z "$ips" ]; then
    ips=$(who 2>/dev/null | awk -v u="${1:-}" '$1==u{print $5}' | tr -d '()' | sort -u | paste -sd' ' -)
  fi
  printf '%s' "$ips"
}
_ssh_device_cnt() {   # device = IP unik + sesi tanpa IP (1 sesi = 1 device)
  local uniq lo
  uniq=$(_ssh_sessions "${1:-}" | awk -F'\t' '$3!="-"{print $3}' | awk 'NF' | sort -u | wc -l)
  lo=$(_ssh_unknown_cnt "${1:-}")
  echo $(( ${uniq:-0} + ${lo:-0} ))
}
_ssh_online_cnt() {   # tampilan: jumlah device (fallback jumlah sesi)
  local n; n=$(_ssh_device_cnt "${1:-}")
  [ "${n:-0}" -gt 0 ] || n=$(_ssh_session_cnt "${1:-}")
  echo "${n:-0}"
}
# limit PID per user disimpan sidecar supaya db/ssh.txt tetap 5 kolom
_ssh_pidlimit() { awk -F'|' -v u="${1:-}" '$1==u{print $2}' "$SSH_PID_DB" 2>/dev/null | head -1; }
_ssh_pidlimit_set() {
  local u="${1:-}" v="${2:-0}" tmp
  [[ "$v" =~ ^[0-9]+$ ]] || v=0
  [ -n "$u" ] || return 1
  mkdir -p "$(dirname "$SSH_PID_DB")" 2>/dev/null || true
  [ -f "$SSH_PID_DB" ] || : > "$SSH_PID_DB"
  tmp=$(mktemp) || return 1
  awk -F'|' -v u="$u" '$1!=u{print}' "$SSH_PID_DB" > "$tmp" 2>/dev/null || true
  [ "$v" -gt 0 ] && printf '%s|%s\n' "$u" "$v" >> "$tmp"
  ( flock -x 9; cat "$tmp" > "$SSH_PID_DB" ) 9>"$SSH_PID_DB.lock" 2>/dev/null || cat "$tmp" > "$SSH_PID_DB" 2>/dev/null || true
  chmod 600 "$SSH_PID_DB" 2>/dev/null || true
  rm -f "$tmp" 2>/dev/null || true
}
_ssh_pidlimit_del() {
  local u="${1:-}" tmp
  [ -n "$u" ] && [ -f "$SSH_PID_DB" ] || return 0
  tmp=$(mktemp) || return 1
  awk -F'|' -v u="$u" '$1!=u{print}' "$SSH_PID_DB" > "$tmp" 2>/dev/null || true
  cat "$tmp" > "$SSH_PID_DB" 2>/dev/null || true
  rm -f "$tmp" 2>/dev/null || true
}

# ==== ZiVPN UDP integration (password = username SSH) ====
# File config: /etc/zivpn/config.json (JSON, butuh jq). Tidak ada -> skip diam.
# password "zivpn" selalu dipertahankan agar array tidak pernah kosong.
ZIVPN_CFG="/etc/zivpn/config.json"

# tambah username sebagai password ZiVPN
_zivpn_add() {
  local user="${1:-}"
  [ -z "$user" ] && return 0
  [[ "$user" =~ ^[a-zA-Z0-9_.-]+$ ]] || return 0   # jangan injeksi JSON
  [ -f "$ZIVPN_CFG" ] && command -v jq >/dev/null 2>&1 || return 0
  local tmp
  tmp=$(mktemp) || return 0
  if jq --arg pass "$user" '.auth.config += [$pass] | .auth.config |= unique' \
       "$ZIVPN_CFG" > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
    mv "$tmp" "$ZIVPN_CFG" 2>/dev/null || { rm -f "$tmp"; return 0; }
    systemctl restart zivpn >/dev/null 2>&1 || true
  else
    rm -f "$tmp" 2>/dev/null || true
  fi
  return 0
}

# hapus username dari password ZiVPN (jaga minimal "zivpn")
_zivpn_del() {
  local user="${1:-}"
  [ -z "$user" ] && return 0
  [[ "$user" =~ ^[a-zA-Z0-9_.-]+$ ]] || return 0
  [ -f "$ZIVPN_CFG" ] && command -v jq >/dev/null 2>&1 || return 0
  local tmp
  tmp=$(mktemp) || return 0
  if jq --arg pass "$user" \
       '.auth.config -= [$pass] | if (.auth.config | length) == 0 then .auth.config = ["zivpn"] else . end' \
       "$ZIVPN_CFG" > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
    mv "$tmp" "$ZIVPN_CFG" 2>/dev/null || { rm -f "$tmp"; return 0; }
    systemctl restart zivpn >/dev/null 2>&1 || true
  else
    rm -f "$tmp" 2>/dev/null || true
  fi
  return 0
}
__EMBED_EOF__
chmod 644 "$ETC/lib/ssh_helpers.sh"
cat > "$ETC/lib/proto_helpers.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel lib/proto_helpers.sh - generic helpers vmess|vless|trojan (60 col, flock, jq --arg)
# shellcheck disable=SC1091,SC2129,SC2162,SC1090,SC2034
# Preserve BASE if caller already set full /etc/mytunnel path (menu)
if [[ "${BASE:-}" == *"/etc/mytunnel"* ]]; then
  ETC="$BASE"
else
  BASE="${MYTUNNEL_PREFIX:-}"
  ETC="${BASE}/etc/mytunnel"
fi
if [ -n "${MYTUNNEL_PREFIX:-}" ]; then XRAY_ETC="$MYTUNNEL_PREFIX/usr/local/etc/xray"; else XRAY_ETC="/usr/local/etc/xray"; fi
XRAY_CFG="$XRAY_ETC/config.json"
LOG="${MYTUNNEL_PREFIX:-}/var/log/mytunnel.log"
[ -z "${MYTUNNEL_PREFIX:-}" ] && LOG="/var/log/mytunnel.log"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/xray_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

_SYS_DENY="root daemon bin sys sync games man lp mail news uucp proxy www-data backup list irc gnats nobody systemd-network systemd-resolve systemd-timesync messagebus syslog apt tss uuidd tcpdump avahi-autoipd usbmux dnsmasq rtkit cups-pkgslp saned sshd pollinate hermes"

_proto_tag() { case "$1" in vmess) echo "vmess-ws";; vless) echo "vless-ws";; trojan) echo "trojan-ws";; *) echo "";; esac; }
# ponytail: _proto_tags_all reserved for future bulk ops (list all inbound tags per proto)
# shellcheck disable=SC2317
_proto_tags_all() {
  case "$1" in
    vmess) echo "vmess-ws vmess-grpc vmess-hu";;
    vless) echo "vless-ws vless-grpc vless-hu";;
    trojan) echo "trojan-ws trojan-grpc trojan-hu";;
    *) echo "";;
  esac
}
_proto_ws_path() { case "$1" in vmess) echo "/vmess";; vless) echo "/vless";; trojan) echo "/trojan";; *) echo "";; esac; }
_proto_hu_path() { case "$1" in vmess) echo "/upvmess";; vless) echo "/upvless";; trojan) echo "/uptrojan";; *) echo "";; esac; }
_proto_xh_path() { case "$1" in vmess) echo "/xvmess/";; vless) echo "/xvless/";; trojan) echo "/xtrojan/";; *) echo "";; esac; }
_proto_grpc_service() { case "$1" in vmess) echo "vmess";; vless) echo "vless";; trojan) echo "trojan";; *) echo "";; esac; }
_proto_db() { echo "$ETC/db/$1.txt"; }
_proto_lockfile() { echo "$ETC/db/.$1.lock"; }

_is_system_user() {
  local u="$1" w
  for w in $_SYS_DENY; do [ "$u" = "$w" ] && return 0; done
  if id "$u" >/dev/null 2>&1; then
    local uid; uid=$(id -u "$u" 2>/dev/null || echo 1000)
    [ "$uid" -lt 1000 ] 2>/dev/null && return 0
  fi
  return 1
}

validate_proto_user() {
  local u="$1"
  [[ "$u" =~ ^[a-z0-9_]{3,16}$ ]] || return 1
  _is_system_user "$u" && return 1
  return 0
}

validate_uuid() {
  # Custom ID bebas (tidak wajib format UUID): cukup non-kosong, <=128,
  # tanpa spasi/pipe/kutip/backslash agar aman di DB & link.
  local u="$1"
  [ -n "$u" ] || return 1
  [ "${#u}" -le 128 ] || return 1
  [[ "$u" != *"|"* ]] || return 1
  [[ "$u" != *[[:space:]]* ]] || return 1
  [[ "$u" != *'"'* && "$u" != *'\\'* ]] || return 1
  return 0
}

gen_uuid() {
  if command -v uuidgen >/dev/null 2>&1; then uuidgen 2>/dev/null | tr '[:upper:]' '[:lower:]'
  elif [ -f /proc/sys/kernel/random/uuid ]; then cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '\n'
  else
    python3 -c 'import uuid; print(uuid.uuid4())' 2>/dev/null || echo "11111111-1111-1111-1111-111111111111"
  fi | tr -d ' \n'
}

gen_password() {
  gen_uuid
}

_ensure_proto_db() {
  local proto="$1" db lock
  db=$(_proto_db "$proto"); lock=$(_proto_lockfile "$proto")
  mkdir -p "$(dirname "$db")" 2>/dev/null || true
  [ -f "$db" ] || touch "$db" 2>/dev/null || true
  chmod 600 "$db" 2>/dev/null || true
  [ -f "$lock" ] || touch "$lock" 2>/dev/null || true
  chmod 600 "$lock" 2>/dev/null || true
}

proto_exists() {
  local proto="$1" user="$2"
  local db; db=$(_proto_db "$proto")
  [ -f "$db" ] || return 1
  grep -q "^${user}|" "$db" 2>/dev/null
}

proto_exists_any() {
  local user="$1" p
  for p in vmess vless trojan; do
    if proto_exists "$p" "$user" 2>/dev/null; then echo "$p"; return 0; fi
  done
  return 1
}

proto_get_field() {
  local proto="$1" user="$2" idx="$3"
  local db; db=$(_proto_db "$proto")
  awk -F'|' -v u="$user" -v c="$idx" '$1==u{print $c}' "$db" 2>/dev/null | head -1
}

proto_set_field() {
  local proto="$1" user="$2" idx="$3" val="$4"
  local db lock tmp
  db=$(_proto_db "$proto"); lock=$(_proto_lockfile "$proto")
  _ensure_proto_db "$proto"
  tmp=$(mktemp)
  (
    flock -x 200
    awk -F'|' -v OFS='|' -v u="$user" -v c="$idx" -v v="$val" '$1==u{$c=v}1' "$db" > "$tmp" 2>/dev/null && cat "$tmp" > "$db" 2>/dev/null
    chmod 600 "$db" 2>/dev/null || true
  ) 200>"$lock" 2>/dev/null || {
    awk -F'|' -v OFS='|' -v u="$user" -v c="$idx" -v v="$val" '$1==u{$c=v}1' "$db" > "$tmp" 2>/dev/null && cat "$tmp" > "$db" 2>/dev/null
    chmod 600 "$db" 2>/dev/null || true
  }
  rm -f "$tmp" 2>/dev/null || true
}

_expiry_date() {
  local days="$1"
  date -d "+${days} days" +%Y-%m-%d 2>/dev/null || date -v+"${days}d" +%Y-%m-%d 2>/dev/null || echo "2099-01-01"
}

_days_left() {
  local exp="$1"; local sec_exp sec_now
  sec_exp=$(date -d "$exp 23:59:59" +%s 2>/dev/null || date -d "$exp" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$exp" +%s 2>/dev/null || echo 0)
  sec_now=$(date +%s 2>/dev/null)
  local diff=$((sec_exp - sec_now))
  [ "$diff" -lt 0 ] && echo 0 && return
  echo $(( (diff + 86399) / 86400 ))
}

# internal: append to DB with flock
_db_append() {
  local proto="$1" line="$2"
  local db lock
  db=$(_proto_db "$proto"); lock=$(_proto_lockfile "$proto")
  _ensure_proto_db "$proto"
  (
    flock -x 200
    echo "$line" >> "$db" 2>/dev/null
    chmod 600 "$db" 2>/dev/null || true
  ) 200>"$lock" 2>/dev/null || {
    echo "$line" >> "$db" 2>/dev/null
    chmod 600 "$db" 2>/dev/null || true
  }
}

_db_delete_user() {
  local proto="$1" user="$2"
  local db lock tmp
  db=$(_proto_db "$proto"); lock=$(_proto_lockfile "$proto")
  tmp=$(mktemp)
  (
    flock -x 200
    grep -v "^${user}|" "$db" > "$tmp" 2>/dev/null || true
    cat "$tmp" > "$db" 2>/dev/null
    chmod 600 "$db" 2>/dev/null || true
  ) 200>"$lock" 2>/dev/null || {
    grep -v "^${user}|" "$db" > "$tmp" 2>/dev/null || true
    cat "$tmp" > "$db" 2>/dev/null
    chmod 600 "$db" 2>/dev/null || true
  }
  rm -f "$tmp" 2>/dev/null || true
}

proto_create() {
  local proto="$1" user="$2" id="$3" days="$4" limit_ip="$5" quota_gb="$6"
  [ -z "$proto" ] || [ -z "$user" ] || [ -z "$id" ] && { echo -e "${RED}Usage: proto_create proto user id days limit_ip quota_gb${RESET}" >&2; return 2; }
  case "$proto" in vmess|vless|trojan) ;; *) echo -e "${RED}proto invalid${RESET}" >&2; return 2;; esac
  if ! validate_proto_user "$user"; then echo -e "${RED}Username tidak valid (a-z0-9_ 3-16)${RESET}" >&2; return 2; fi
  if proto_exists "$proto" "$user" >/dev/null 2>&1; then echo -e "${RED}User sudah ada di $proto${RESET}" >&2; return 2; fi
  case "$proto" in vmess|vless) if ! validate_uuid "$id"; then echo -e "${RED}ID tidak valid${RESET}" >&2; return 2; fi;; esac
  [[ "$days" =~ ^[0-9]+$ ]] || days=30; [ "$days" -lt 1 ] && days=1; [ "$days" -gt 3650 ] && days=3650
  [[ "$limit_ip" =~ ^[0-9]+$ ]] || limit_ip=0
  [[ "$quota_gb" =~ ^[0-9]+$ ]] || quota_gb=0
  local expiry; expiry=$(_expiry_date "$days")
  local line="${user}|${id}|${expiry}|${limit_ip}|${quota_gb}|0|active"
  # xray add (use --arg to avoid injection) - tambah ke semua inbound protokol itu
  if ! xray_add_client "$proto" "$id" "$user" 2>&1; then
    echo -e "${RED}Gagal tambah ke Xray${RESET}" >&2; return 1
  fi
  _db_append "$proto" "$line"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] proto create $proto $user exp=$expiry quota=$quota_gb" >> "$LOG" 2>/dev/null || true
  if ! xray_reload 2>&1; then
    echo -e "${RED}Reload gagal, rollback DB${RESET}" >&2
    _db_delete_user "$proto" "$user"
    xray_del_client "$proto" "$user" 2>/dev/null || true
    return 1
  fi
  return 0
}

proto_delete() {
  local proto="$1" user="$2"
  [ -z "$proto" ] || [ -z "$user" ] && { echo -e "${RED}Usage: proto_delete proto user${RESET}" >&2; return 2; }
  if ! proto_exists "$proto" "$user"; then echo -e "${YELLOW}User tidak ada di $proto DB: $user${RESET}" >&2; return 0; fi
  # remove from xray (idempotent) - semua inbound proto
  xray_del_client "$proto" "$user" 2>/dev/null || true
  _db_delete_user "$proto" "$user"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] proto delete $proto $user" >> "$LOG" 2>/dev/null || true
  xray_reload 2>/dev/null || true
  echo -e "${GREEN}User $user dihapus ($proto)${RESET}"
}
proto_lock() {
  local proto="$1" user="$2"
  if ! proto_exists "$proto" "$user"; then echo -e "${RED}User tidak ada${RESET}" >&2; return 1; fi
  local cur_status; cur_status=$(proto_get_field "$proto" "$user" 7)
  [ "$cur_status" = "locked" ] && { echo -e "${YELLOW}$user sudah locked${RESET}"; return 0; }
  xray_del_client "$proto" "$user" 2>/dev/null || true
  proto_set_field "$proto" "$user" 7 "locked"
  # WAJIB: mulai timer auto-unlock. Tanpa file state, limitip_xray.sh tidak punya
  # acuan waktu -> akun terkunci selamanya (dulu hanya lock otomatis yang bikin).
  local _sd="${MYTUNNEL_PREFIX:-}/var/lib/mytunnel/state"
  [ -d "$(dirname "$_sd")" ] || _sd="/var/lib/mytunnel/state"
  mkdir -p "$_sd" 2>/dev/null || true
  touch "$_sd/limitip_${proto}_${user}.lock" 2>/dev/null || true
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] proto lock $proto $user" >> "$LOG" 2>/dev/null || true
  xray_reload 2>/dev/null || true
  echo -e "${GREEN}$user locked${RESET}"
}

proto_unlock() {
  local proto="$1" user="$2"
  if ! proto_exists "$proto" "$user"; then echo -e "${RED}User tidak ada${RESET}" >&2; return 1; fi
  local id; id=$(proto_get_field "$proto" "$user" 2)
  [ -z "$id" ] && { echo -e "${RED}ID kosong${RESET}" >&2; return 1; }
  # re-add to xray if not exists - semua inbound
  if ! xray_add_client "$proto" "$id" "$user" 2>/dev/null; then
    # if already exists, ignore
    true
  fi
  proto_set_field "$proto" "$user" 7 "active"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] proto unlock $proto $user" >> "$LOG" 2>/dev/null || true
  xray_reload 2>/dev/null || true
  echo -e "${GREEN}$user unlocked${RESET}"
}

proto_renew() {
  local proto="$1" user="$2" add="$3"
  [[ "$add" =~ ^[0-9]+$ ]] || { echo -e "${RED}Hari harus angka${RESET}" >&2; return 2; }
  if ! proto_exists "$proto" "$user"; then echo -e "${RED}User tidak ada${RESET}" >&2; return 1; fi
  local cur_exp today base new_exp
  cur_exp=$(proto_get_field "$proto" "$user" 3)
  today=$(date +%Y-%m-%d 2>/dev/null)
  if [ "$(date -d "$cur_exp" +%s 2>/dev/null || echo 0)" -gt "$(date -d "$today" +%s 2>/dev/null || echo 0)" ]; then base="$cur_exp"; else base="$today"; fi
  new_exp=$(_expiry_date_from_base "$base" "$add")
  proto_set_field "$proto" "$user" 3 "$new_exp"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] proto renew $proto $user $cur_exp -> $new_exp" >> "$LOG" 2>/dev/null || true
  echo "$new_exp"
}

_expiry_date_from_base() {
  local base="$1" add="$2"
  local base_s new_s
  base_s=$(date -d "$base" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$base" +%s 2>/dev/null || date +%s)
  new_s=$((base_s + add*86400))
  date -d "@$new_s" +%Y-%m-%d 2>/dev/null || date -r "$new_s" +%Y-%m-%d 2>/dev/null || echo "$base"
}

proto_set_id() {
  local proto="$1" user="$2" new_id="$3"
  case "$proto" in vmess|vless) if ! validate_uuid "$new_id"; then echo -e "${RED}ID tidak valid${RESET}" >&2; return 2; fi;; trojan) [ -z "$new_id" ] && { echo -e "${RED}Password kosong${RESET}" >&2; return 2; };; esac
  if ! proto_exists "$proto" "$user"; then echo -e "${RED}User tidak ada${RESET}" >&2; return 1; fi
  local old_status; old_status=$(proto_get_field "$proto" "$user" 7)
  # remove old from xray
  xray_del_client "$proto" "$user" 2>/dev/null || true
  proto_set_field "$proto" "$user" 2 "$new_id"
  # re-add if was active
  if [ "$old_status" = "active" ]; then
    if ! xray_add_client "$proto" "$new_id" "$user" 2>&1; then
      echo -e "${RED}Gagal set ID baru ke Xray${RESET}" >&2; return 1
    fi
    xray_reload 2>/dev/null || true
  fi
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] proto set_id $proto $user" >> "$LOG" 2>/dev/null || true
  echo -e "${GREEN}ID $user diganti${RESET}"
}

_urlencode() {
  local s="$1" out="" c hex
  local i
  for ((i=0;i<${#s};i++)); do
    c="${s:i:1}"
    case "$c" in [a-zA-Z0-9.~_-]) out+="$c";; *) printf -v hex '%%%02X' "'$c"; out+="$hex";; esac
  done
  echo "$out"
}

_get_domain() {
  local d=""
  if [ -f "$ETC/config/domain.txt" ]; then d=$(head -1 "$ETC/config/domain.txt" 2>/dev/null | tr -d ' \n'); fi
  [ -z "$d" ] || [ "$d" = "-" ] && d=$(hostname -I 2>/dev/null | awk '{print $1}'); [ -z "$d" ] && d="example.com"
  echo "$d" | tr -d ' \n'
}

_get_ports() {
  local pf="$ETC/config/ports.conf"
  local TLS_PORT="443" NONTLS_PORT="80" ANY_PORT="80,443"
  # shellcheck disable=SC1090
  [ -f "$pf" ] && . "$pf" 2>/dev/null || true
  echo "$TLS_PORT|$NONTLS_PORT|$ANY_PORT"
}

_mt_port_active() {
  local svc="$1" csv="$2"
  [ -z "$csv" ] && return 1
  if [ -n "${MYTUNNEL_PREFIX:-}" ]; then return 0; fi
  if [ -n "$svc" ] && command -v systemctl >/dev/null 2>&1; then
    if systemctl is-active --quiet "$svc" 2>/dev/null; then return 0; fi
  fi
  if command -v ss >/dev/null 2>&1; then
    local p
    IFS=',' read -ra _mt_ports <<< "$csv"
    for p in "${_mt_ports[@]}"; do
      p=$(echo "$p" | tr -d ' ' | tr -d '\n')
      [ -z "$p" ] && continue
      if ss -tlnp 2>/dev/null | grep -q ":${p} " 2>/dev/null; then return 0; fi
      if ss -ulnp 2>/dev/null | grep -q ":${p} " 2>/dev/null; then return 0; fi
      if ss -tulpn 2>/dev/null | grep -q ":${p} " 2>/dev/null; then return 0; fi
    done
    return 1
  fi
  return 0
}

# ── Edit Limit IP / Bandwidth (dipakai menu VMess/VLESS/Trojan) ─────────────
_proto_set_field_all() { # $1=idx $2=val ; semua akun di DB protokol aktif
  local idx="$1" val="$2" db lock tmp
  db=$(_proto_db "$PROTO"); lock=$(_proto_lockfile "$PROTO")
  _ensure_proto_db "$PROTO"
  tmp=$(mktemp)
  (
    flock -x 200
    awk -F'|' -v OFS='|' -v c="$idx" -v v="$val" '$1!="" && $1!~/^#/{$c=v}1' "$db" > "$tmp" 2>/dev/null && cat "$tmp" > "$db" 2>/dev/null
    chmod 600 "$db" 2>/dev/null || true
  ) 200>"$lock" 2>/dev/null || {
    awk -F'|' -v OFS='|' -v c="$idx" -v v="$val" '$1!="" && $1!~/^#/{$c=v}1' "$db" > "$tmp" 2>/dev/null && cat "$tmp" > "$db" 2>/dev/null
    chmod 600 "$db" 2>/dev/null || true
  }
  rm -f "$tmp" 2>/dev/null || true
}

proto_edit_limit_ip() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local num user cur new
  echo -ne "${CYAN}Pilih nomor edit Limit IP: ${RESET}"; read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  cur=$(proto_get_field "$PROTO" "$user" 4 2>/dev/null); [ -z "$cur" ] && cur=0
  echo -e "${DIM}Limit IP ${user} sekarang: ${cur} (0 = tanpa batas)${RESET}"
  echo -ne "${CYAN}Limit IP baru [0-100]: ${RESET}"; read -r new
  [ -z "$new" ] && new=0
  [[ "$new" =~ ^[0-9]+$ ]] && [ "$new" -ge 0 ] && [ "$new" -le 100 ] || { echo -e "${RED}Harus angka 0-100${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  proto_set_field "$PROTO" "$user" 4 "$new"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $PROTO limit_ip $user $cur -> $new" >> "$LOG" 2>/dev/null || true
  echo -e "${GREEN}Limit IP $user: $cur -> $new${RESET}"
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

proto_edit_limit_ip_all() {
  local new
  echo -ne "${CYAN}Set Limit IP semua user $PROTO [0-100, 0=tak terbatas]: ${RESET}"; read -r new
  [ -z "$new" ] && new=0
  [[ "$new" =~ ^[0-9]+$ ]] && [ "$new" -ge 0 ] && [ "$new" -le 100 ] || { echo -e "${RED}Harus angka 0-100${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${YELLOW}Yakin ubah Limit IP semua user $PROTO ke ${new}? [y/N]: ${RESET}"; read -r yn
  case "$yn" in y|Y|yes|YES) ;; *) echo "Batal"; return 0;; esac
  _proto_set_field_all 4 "$new"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $PROTO limit_ip all -> $new" >> "$LOG" 2>/dev/null || true
  echo -e "${GREEN}Semua Limit IP $PROTO di-set ${new}${RESET}"
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

proto_edit_limit_bw() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local num user cur new used usedgb
  echo -ne "${CYAN}Pilih nomor edit Limit Bandwidth: ${RESET}"; read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  cur=$(proto_get_field "$PROTO" "$user" 5 2>/dev/null); [ -z "$cur" ] && cur=0
  used=$(proto_get_field "$PROTO" "$user" 6 2>/dev/null); [ -z "$used" ] && used=0
  usedgb=$(awk -v u="$used" 'BEGIN{printf "%.2f", (u+0)/1073741824}')
  echo -e "${DIM}Limit Bandwidth ${user} sekarang: ${cur} GB (terpakai: ${usedgb} GB, 0 = tanpa batas)${RESET}"
  echo -ne "${CYAN}Limit Bandwidth baru (GB) [0-9999]: ${RESET}"; read -r new
  [ -z "$new" ] && new=0
  [[ "$new" =~ ^[0-9]+$ ]] && [ "$new" -ge 0 ] && [ "$new" -le 9999 ] || { echo -e "${RED}Harus angka 0-9999${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  proto_set_field "$PROTO" "$user" 5 "$new"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $PROTO limit_bw $user $cur -> $new GB" >> "$LOG" 2>/dev/null || true
  echo -e "${GREEN}Limit Bandwidth $user: $cur GB -> $new GB (dicek cron quota tiap 1 menit)${RESET}"
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

proto_edit_limit_bw_all() {
  local new
  echo -ne "${CYAN}Set Limit Bandwidth semua user $PROTO (GB) [0-9999, 0=tak terbatas]: ${RESET}"; read -r new
  [ -z "$new" ] && new=0
  [[ "$new" =~ ^[0-9]+$ ]] && [ "$new" -ge 0 ] && [ "$new" -le 9999 ] || { echo -e "${RED}Harus angka 0-9999${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${YELLOW}Yakin ubah Limit Bandwidth semua user $PROTO ke ${new} GB? [y/N]: ${RESET}"; read -r yn
  case "$yn" in y|Y|yes|YES) ;; *) echo "Batal"; return 0;; esac
  _proto_set_field_all 5 "$new"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $PROTO limit_bw all -> $new GB" >> "$LOG" 2>/dev/null || true
  echo -e "${GREEN}Semua Limit Bandwidth $PROTO di-set ${new} GB${RESET}"
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

gen_links() {
  local proto="$1" user="$2"
  local id expiry domain
  id=$(proto_get_field "$proto" "$user" 2)
  local id_enc; id_enc=$(_urlencode "$id")
  expiry=$(proto_get_field "$proto" "$user" 3)
  domain=$(_get_domain)
  [ -z "$id" ] && { echo -e "${RED}User tidak ada${RESET}" >&2; return 1; }
  local ports; ports=$(_get_ports)
  local tls_port nontls_port
  tls_port=$(echo "$ports" | cut -d'|' -f1 | tr -d ' ' | cut -d',' -f1)
  nontls_port=$(echo "$ports" | cut -d'|' -f2 | tr -d ' ' | cut -d',' -f1)
  [ -z "$tls_port" ] && tls_port=443
  [ -z "$nontls_port" ] && nontls_port=80
  local ws_path hu_path grpc_svc xh_path
  ws_path=$(_proto_ws_path "$proto")
  hu_path=$(_proto_hu_path "$proto")
  xh_path=$(_proto_xh_path "$proto")
  grpc_svc=$(_proto_grpc_service "$proto")
  case "$proto" in
    vmess)
      local b64
      local json
      json=$(printf '{"v":"2","ps":"%s","add":"%s","port":"%s","id":"%s","aid":"0","net":"ws","path":"%s","type":"none","host":"%s","tls":"tls","sni":"%s"}' "$user" "$domain" "$tls_port" "$id" "$ws_path" "$domain" "$domain")
      b64=$(echo -n "$json" | base64 -w 0 2>/dev/null || echo -n "$json" | base64 2>/dev/null | tr -d '\n')
      echo "vmess://$b64"
      json=$(printf '{"v":"2","ps":"%s","add":"%s","port":"%s","id":"%s","aid":"0","net":"ws","path":"%s","type":"none","host":"%s","tls":"none"}' "$user" "$domain" "$nontls_port" "$id" "$ws_path" "$domain")
      b64=$(echo -n "$json" | base64 -w 0 2>/dev/null || echo -n "$json" | base64 2>/dev/null | tr -d '\n')
      echo "vmess://$b64"
      json=$(printf '{"v":"2","ps":"%s","add":"%s","port":"%s","id":"%s","aid":"0","net":"grpc","path":"","serviceName":"%s","type":"none","host":"%s","tls":"tls","sni":"%s"}' "$user" "$domain" "$tls_port" "$id" "$grpc_svc" "$domain" "$domain")
      b64=$(echo -n "$json" | base64 -w 0 2>/dev/null || echo -n "$json" | base64 2>/dev/null | tr -d '\n')
      echo "vmess://$b64"
      json=$(printf '{"v":"2","ps":"%s","add":"%s","port":"%s","id":"%s","aid":"0","net":"httpupgrade","path":"%s","type":"none","host":"%s","tls":"tls","sni":"%s"}' "$user" "$domain" "$tls_port" "$id" "$hu_path" "$domain" "$domain")
      b64=$(echo -n "$json" | base64 -w 0 2>/dev/null || echo -n "$json" | base64 2>/dev/null | tr -d '\n')
      echo "vmess://$b64"
      json=$(printf '{"v":"2","ps":"%s","add":"%s","port":"%s","id":"%s","aid":"0","net":"httpupgrade","path":"%s","type":"none","host":"%s","tls":"none"}' "$user" "$domain" "$nontls_port" "$id" "$hu_path" "$domain")
      b64=$(echo -n "$json" | base64 -w 0 2>/dev/null || echo -n "$json" | base64 2>/dev/null | tr -d '\n')
      echo "vmess://$b64"
      json=$(printf '{"v":"2","ps":"%s","add":"%s","port":"%s","id":"%s","aid":"0","net":"xhttp","path":"%s","type":"none","host":"%s","tls":"tls","sni":"%s"}' "$user" "$domain" "$tls_port" "$id" "$xh_path" "$domain" "$domain")
      b64=$(echo -n "$json" | base64 -w 0 2>/dev/null || echo -n "$json" | base64 2>/dev/null | tr -d '\n')
      echo "vmess://$b64"
      ;;
    vless)
      echo "vless://${id_enc}@${domain}:${tls_port}?path=/vless&security=tls&encryption=none&host=${domain}&type=ws&sni=${domain}#${user}"
      echo "vless://${id_enc}@${domain}:${nontls_port}?path=/vless&security=none&encryption=none&host=${domain}&type=ws#${user}"
      echo "vless://${id_enc}@${domain}:${tls_port}?mode=gun&security=tls&encryption=none&type=grpc&serviceName=vless&sni=${domain}#${user}"
      echo "vless://${id_enc}@${domain}:${tls_port}?path=/upvless&security=tls&encryption=none&host=${domain}&type=httpupgrade&sni=${domain}#${user}"
      echo "vless://${id_enc}@${domain}:${nontls_port}?path=/upvless&security=none&encryption=none&host=${domain}&type=httpupgrade#${user}"
      echo "vless://${id_enc}@${domain}:${tls_port}?path=${xh_path}&security=tls&encryption=none&host=${domain}&type=xhttp&sni=${domain}#${user}"
      ;;
    trojan)
      echo "trojan://${id_enc}@${domain}:${tls_port}?path=/trojan&security=tls&host=${domain}&type=ws&sni=${domain}#${user}"
      echo "trojan://${id_enc}@${domain}:${tls_port}?mode=gun&security=tls&type=grpc&serviceName=trojan&sni=${domain}#${user}"
      echo "trojan://${id_enc}@${domain}:${tls_port}?path=/uptrojan&security=tls&host=${domain}&type=httpupgrade&sni=${domain}#${user}"
      echo "trojan://${id_enc}@${domain}:${tls_port}?path=${xh_path}&security=tls&host=${domain}&type=xhttp&sni=${domain}#${user}"
      ;;
  esac
}


print_proto_account_info() {
  local proto="$1" user="$2"
  local id expiry limit_ip quota used status domain
  : "${used:-}" "${status:-}"  # displayed via DB but kept for future
  id=$(proto_get_field "$proto" "$user" 2); [ -z "$id" ] && { echo -e "${RED}User tidak ada${RESET}" >&2; return 1; }
  expiry=$(proto_get_field "$proto" "$user" 3)
  limit_ip=$(proto_get_field "$proto" "$user" 4)
  quota=$(proto_get_field "$proto" "$user" 5)
  used=$(proto_get_field "$proto" "$user" 6)
  status=$(proto_get_field "$proto" "$user" 7)
  domain=$(_get_domain)
  local ws_path hu_path grpc_svc xh_path
  ws_path=$(_proto_ws_path "$proto")
  hu_path=$(_proto_hu_path "$proto")
  xh_path=$(_proto_xh_path "$proto")
  grpc_svc=$(_proto_grpc_service "$proto")
  local pf="$ETC/config/ports.conf"
  local TLS_PORT="443" NONTLS_PORT="80" ANY_PORT="80,443"
  # shellcheck disable=SC1090
  [ -f "$pf" ] && . "$pf" 2>/dev/null || true
  local city isp
  # CITY ISP dari cache sysinfo.sh
  if [ -f "$ETC/.cache_sysinfo" ]; then
    city=$(grep "^CITY=" "$ETC/.cache_sysinfo" 2>/dev/null | cut -d= -f2 | head -1 | tr -d '\r\n'); [ -z "$city" ] && city="-"
    isp=$(grep "^ISP=" "$ETC/.cache_sysinfo" 2>/dev/null | cut -d= -f2 | head -1 | tr -d '\r\n')
    if command -v _isp_clean >/dev/null 2>&1; then isp=$(_isp_clean "$isp"); fi
    [ -z "$isp" ] && isp="-"
  else
    city=$(get_city_cached 2>/dev/null || echo "-"); [ -z "$city" ] && city="-"
    isp=$(get_isp_cached 2>/dev/null || echo "-"); [ -z "$isp" ] && isp="-"
  fi
  [ -z "$city" ] && city="-"
  [ -z "$isp" ] && isp="-"
  local quota_h
  if [ "$quota" = "0" ] || [ -z "$quota" ]; then quota_h="Unlimited"; else quota_h="${quota} GB"; fi
  local DASH="————————————————————————————————"
  local proto_upper
  proto_upper=$(echo "$proto" | tr '[:lower:]' '[:upper:]')
  echo -e "${GREY}${DASH}${RESET}"
  # judul protokol tengah dalam 36 kolom
  local pad=$(( (36 - ${#proto_upper}) / 2 ))
  printf "%*s%s\n" "$pad" "" "$proto_upper" | cut -c1-36
  echo -e "${GREY}${DASH}${RESET}"
  if [ "$proto" = "trojan" ]; then
    local _w=12
    printf "${CYAN}%-${_w}s${RESET} : %s\n" "Remarks" "$user"
    printf "${CYAN}%-${_w}s${RESET} : %s\n" "CITY" "$city"
    printf "${CYAN}%-${_w}s${RESET} : %s\n" "ISP" "$isp"
    printf "${CYAN}%-${_w}s${RESET} : %s\n" "Domain" "$domain"
  else
    printf "${CYAN}%-15s${RESET} : %s\n" "Remarks" "$user"
    printf "${CYAN}%-15s${RESET} : %s\n" "CITY" "$city"
    printf "${CYAN}%-15s${RESET} : %s\n" "ISP" "$isp"
    printf "${CYAN}%-15s${RESET} : %s\n" "Domain" "$domain"
  fi
  if [ "$proto" != "trojan" ]; then
    if [ -n "${TLS_PORT:-}" ] && _mt_port_active "nginx" "$TLS_PORT"; then printf "${CYAN}%-15s${RESET} : %s\n" "Port TLS" "$TLS_PORT"; fi
    if [ -n "${NONTLS_PORT:-}" ] && _mt_port_active "nginx" "$NONTLS_PORT"; then printf "${CYAN}%-15s${RESET} : %s\n" "Port none TLS" "$NONTLS_PORT"; fi
    if [ -n "${ANY_PORT:-}" ] && _mt_port_active "nginx" "$ANY_PORT"; then printf "${CYAN}%-15s${RESET} : %s\n" "Port any" "$ANY_PORT"; fi
  fi
  # Port lines: trojan only TLS + any, others TLS + none TLS + any
  if [ "$proto" = "trojan" ]; then
    # Tight columns (already _w=12 from above)
    _w=12
    # Port single TLS -> label "Port"
    if [ -n "${TLS_PORT:-}" ] && _mt_port_active "nginx" "$TLS_PORT"; then printf "${CYAN}%-${_w}s${RESET} : %s\n" "Port" "$TLS_PORT"; fi
    if [ -n "${ANY_PORT:-}" ] && _mt_port_active "nginx" "$ANY_PORT"; then printf "${CYAN}%-${_w}s${RESET} : %s\n" "Port any" "$ANY_PORT"; fi
    printf "${CYAN}%-${_w}s${RESET} : %s\n" "Key" "$id"
    printf "${CYAN}%-${_w}s${RESET} : %s\n" "Network" "ws,grpc,upgrade"
    printf "${CYAN}%-${_w}s${RESET} : %s\n" "Path ws" "/trojan"
    printf "${CYAN}%-${_w}s${RESET} : %s\n" "serviceName" "trojan"
    printf "${CYAN}%-${_w}s${RESET} : %s\n" "Path upgrade" "/uptrojan"
  elif [ "$proto" = "vless" ]; then
    printf "${CYAN}%-15s${RESET} : %s\n" "id" "$id"
    printf "${CYAN}%-15s${RESET} : %s\n" "Encryption" "none"
    printf "${CYAN}%-15s${RESET} : %s\n" "Network" "ws,grpc,upgrade"
    if [ "$proto" = "vmess" ]; then
      printf "${CYAN}%-15s${RESET} : %s\n" "path ws" "/vmess - /whatever"
    else
      printf "${CYAN}%-15s${RESET} : %s\n" "path ws" "$ws_path"
    fi
    printf "${CYAN}%-15s${RESET} : %s\n" "serviceName" "$grpc_svc"
    printf "${CYAN}%-15s${RESET} : %s\n" "path upgrade" "$hu_path"
    printf "${CYAN}%-15s${RESET} : %s\n" "Expired On" "$expiry"
    printf "${CYAN}%-15s${RESET} : %s\n" "Quota" "$quota_h"
    printf "${CYAN}%-15s${RESET} : %s\n" "Limit IP" "${limit_ip:-0} (0=No Limit)"
  else
    printf "${CYAN}%-15s${RESET} : %s\n" "id" "$id"
    printf "${CYAN}%-15s${RESET} : %s\n" "alterId" "0"
    printf "${CYAN}%-15s${RESET} : %s\n" "Security" "auto"
    printf "${CYAN}%-15s${RESET} : %s\n" "network" "ws,grpc,upgrade"
    if [ "$proto" = "vmess" ]; then
      printf "${CYAN}%-15s${RESET} : %s\n" "path ws" "/vmess - /whatever"
    else
      printf "${CYAN}%-15s${RESET} : %s\n" "path ws" "$ws_path"
    fi
    printf "${CYAN}%-15s${RESET} : %s\n" "serviceName" "$grpc_svc"
    printf "${CYAN}%-15s${RESET} : %s\n" "path upgrade" "$hu_path"
    printf "${CYAN}%-15s${RESET} : %s\n" "Expired On" "$expiry"
    printf "${CYAN}%-15s${RESET} : %s\n" "Quota" "$quota_h"
    printf "${CYAN}%-15s${RESET} : %s\n" "Limit IP" "${limit_ip:-0} (0=No Limit)"
  fi
  # Generate titles matching gen_links dual-TLS (443,8443)
  local links
  links=$(gen_links "$proto" "$user" 2>/dev/null || true)
  local _titles=()
  case "$proto" in
    vmess)
      _titles+=("${proto_upper} WS TLS")
      _titles+=("${proto_upper} WS NO TLS")
      _titles+=("${proto_upper} GRPC")
      _titles+=("${proto_upper} UPGRADE TLS")
      _titles+=("${proto_upper} UPGRADE NO TLS")
      _titles+=("${proto_upper} XHTTP")
      ;;
    vless)
      _titles+=("${proto_upper} WS TLS")
      _titles+=("${proto_upper} WS NO TLS")
      _titles+=("${proto_upper} GRPC")
      _titles+=("${proto_upper} Upgrade TLS")
      _titles+=("${proto_upper} Upgrade NO TLS")
      _titles+=("${proto_upper} XHTTP")
      ;;
    trojan)
      _titles+=("TROJAN WS TLS")
      _titles+=("TROJAN GRPC")
      _titles+=("TROJAN UPGRADE TLS")
      _titles+=("TROJAN XHTTP")
      ;;
  esac
  local idx=1
  local link
  while IFS= read -r link; do
    [ -z "$link" ] && continue
    local ttitle=""
    if [ "$idx" -le "${#_titles[@]}" ]; then ttitle="${_titles[$((idx-1))]}"; else ttitle="${proto_upper} LINK $idx"; fi
    echo -e "${GREY}${DASH}${RESET}"
    local pad2=$(( (36 - ${#ttitle}) / 2 ))
    printf "%*s%s\n" "$pad2" "" "$ttitle" | cut -c1-60
    echo -e "${GREY}${DASH}${RESET}"
    echo "$link"
    idx=$((idx+1))
  done <<< "$links"
  if [ "$proto" = "trojan" ]; then
    echo -e "${GREY}${DASH}${RESET}"
    local _w2=12
    printf "${CYAN}%-${_w2}s${RESET} : %s\n" "Expired On" "$expiry"
    printf "${CYAN}%-${_w2}s${RESET} : %s\n" "Quota" "$quota_h"
    printf "${CYAN}%-${_w2}s${RESET} : %s\n" "Limit IP" "${limit_ip:-0} (0=No Limit)"
  fi
  echo -e "${GREY}${DASH}${RESET}"
}

# dispatch tunggal (dipakai menu/bot): vmess/vless/trojan -> proto, else SSH jika 4 arg date
print_account_info() {
  case "${1:-}" in
    vmess|vless|trojan) print_proto_account_info "$@" ;;
    *)
      if declare -f print_ssh_account_info >/dev/null 2>&1 && [ "$#" -ge 3 ]; then
        if [[ "${3:-}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then print_ssh_account_info "$@"; return $?; fi
        if [ "$#" -eq 4 ]; then print_ssh_account_info "$@"; return $?; fi
      fi
      print_proto_account_info "$@"
      ;;
  esac
}
__EMBED_EOF__
chmod 644 "$ETC/lib/proto_helpers.sh"
cat > "$ETC/lib/features_helpers.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel lib/features_helpers.sh - helpers untuk FEATURES (reboot, backup, services, etc)
# shellcheck disable=SC1091,SC1090,SC2154
# Preserve BASE if caller already set full path
if [[ "${BASE:-}" == *"/etc/mytunnel"* ]]; then
  ETC="$BASE"
else
  BASE="${MYTUNNEL_PREFIX:-}"
  ETC="${BASE}/etc/mytunnel"
fi
if [ -n "${MYTUNNEL_PREFIX:-}" ]; then LOG="$MYTUNNEL_PREFIX/var/log/mytunnel.log"; else LOG="/var/log/mytunnel.log"; fi
# REAL_CRON_DIR removed (was unused) - cron dir is /etc/cron.d fixed
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/sysinfo.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

fh_log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$LOG" 2>/dev/null || true; }

# Validate brand: 1-32 printable, no control chars, trim
fh_validate_brand() {
  local s="$1"
  [ -z "$s" ] && return 1
  [ "${#s}" -gt 32 ] && return 1
  # no control chars (0x00-0x1F, 0x7F)
  if printf "%s" "$s" | grep -q $'[\x00-\x1F\x7F]' 2>/dev/null; then return 1; fi
  # no newline; printable only
  [[ "$s" =~ ^[[:print:]]+$ ]] || return 1
  return 0
}

# Validate expiry YYYY-MM-DD and not too far past/future
fh_validate_expiry() {
  local d="$1"
  [[ "$d" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 1
  date -d "$d" +%s >/dev/null 2>&1 || date -j -f "%Y-%m-%d" "$d" +%s >/dev/null 2>&1 || return 1
  return 0
}

fh_days_left() {
  local exp="$1"
  local now exp_s
  now=$(date +%s 2>/dev/null)
  # 23:59:59: expiry = akhir hari (sama dgn _days_left ssh_helpers) supaya
  # sisa hari tampil 3 bukan 2 saat exp = 3 hari lagi.
  exp_s=$(date -d "$exp 23:59:59" +%s 2>/dev/null || date -d "$exp" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$exp" +%s 2>/dev/null || echo 0)
  echo $(( (exp_s - now) / 86400 ))
}

fh_svc_status() {
  local s="$1"
  if [ -n "$BASE" ]; then
    # TEST MODE: check sim files
    if [ -f "$BASE/var/log/${s}-sim.log" ] || [ -f "$BASE/var/log/${s}.sim" ]; then echo "ON"; return; fi
    if [ -f "$BASE/etc/systemd/system/${s}.service.sim" ]; then echo "ON"; return; fi
    # fallback: check if binary would be active
    echo "OFF"
    return
  fi
  # ufw.service bersifat oneshot (exit setelah menerapkan rules), jadi
  # `is-active` = inactive walau firewall benar-benar aktif. Cek dari rules.
  if [ "$s" = "ufw" ]; then
    if ufw status 2>/dev/null | grep -qi "^Status: active"; then echo "ON"; else echo "OFF"; fi
    return
  fi
  if systemctl is-active --quiet "$s" 2>/dev/null; then echo "ON"
  elif pgrep -x "$s" >/dev/null 2>&1; then echo "ON"
  elif service "$s" status >/dev/null 2>&1; then echo "ON"
  else echo "OFF"
  fi
}

fh_need_confirm() {
  local prompt="$1"
  echo -ne "${YELLOW}${prompt} [y/N]: ${RESET}"
  local a; read -r a 2>/dev/null || return 1
  [[ "$a" =~ ^[Yy]$ ]]
}

fh_backup_file() {
  local f="$1"
  [ -f "$f" ] || return 0
  local bak
  bak="${f}.bak-$(date +%Y%m%d-%H%M%S)"
  cp -a "$f" "$bak" 2>/dev/null && echo "$bak"
}

# ponytail: single backup per op; upgrade to rotation when disk pressure arises

__EMBED_EOF__
cat > "$ETC/lib/brand_guard.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel lib/brand_guard.sh - brand PERMANEN total (immutable + restore dari canon)
# shellcheck disable=SC1091,SC1090,SC2154
# Banner SSH tetap BEBAS diubah. BRAND NAME dikunci 3 lapis:
#   1) chattr +i  -> tak bisa diubah/dihapus/rename walau oleh root
#   2) canon file 600 root-only -> sumber kebenaran, tidak bisa ditulis user lain
#   3) cron tiap menit -> brand.txt selalu dipaksa kembali ke canon
# Menu SET BRAND NAME (8) hanya menampilkan status, tidak bisa mengubah.
if [[ "${BASE:-}" == *"/etc/mytunnel"* ]]; then
  ETC="$BASE"
else
  BASE="${MYTUNNEL_PREFIX:-}"
  ETC="${BASE}/etc/mytunnel"
fi
BG_BRAND="$ETC/config/brand.txt"
BG_CANON="$ETC/config/.brand.canon"
BG_LOCK="$ETC/config/.brand.lock"
BG_LOG="${BASE}/var/log/mytunnel.log"
BG_DEFAULT="SUNEK VPN"

bg_is_immutable() {
  local f="$1" a
  command -v lsattr >/dev/null 2>&1 || return 1
  [ -e "$f" ] || return 1
  a=$(lsattr -d "$f" 2>/dev/null | awk '{print $1}')
  [ -n "$a" ] || return 1
  case "$a" in *i*) return 0 ;; *) return 1 ;; esac
}

bg_lock_file() {
  local f="$1"
  [ -e "$f" ] || return 0
  bg_is_immutable "$f" && return 0
  chattr +i "$f" 2>/dev/null
}

bg_unlock_file() {
  local f="$1"
  [ -e "$f" ] || return 0
  bg_is_immutable "$f" || return 0
  chattr -i "$f" 2>/dev/null
}

# baca brand aktif (read tidak terpengaruh +i)
bg_read() {
  local v
  if [ -f "$BG_BRAND" ]; then
    v=$(head -1 "$BG_BRAND" 2>/dev/null | tr -d '\r\n')
    [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  fi
  printf '%s' "$BG_DEFAULT"
}

bg_canon_read() {
  local v
  if [ -f "$BG_CANON" ]; then
    v=$(head -1 "$BG_CANON" 2>/dev/null | tr -d '\r\n')
    [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  fi
  printf ''
}

# dipakai installer: tulis brand + canon lalu kunci.
# $2 = "force" untuk melepas kunci (dipakai installer & menu dengan konfirmasi).
bg_set() {
  local v="$1"
  [ -z "$v" ] && v="$BG_DEFAULT"
  # brand permanen: sekali dikunci, tidak bisa diubah lewat jalur mana pun
  # (menu, --brand, env, atau pemanggilan fungsi langsung). return 2 = ditolak.
  if bg_is_immutable "$BG_CANON"; then
    return 2
  fi
  bg_unlock_file "$BG_BRAND"
  bg_unlock_file "$BG_CANON"
  mkdir -p "$ETC/config" 2>/dev/null || true
  printf '%s\n' "$v" > "$BG_BRAND" 2>/dev/null || return 1
  printf '%s\n' "$v" > "$BG_CANON" 2>/dev/null || true
  chmod 644 "$BG_BRAND" 2>/dev/null || true
  chmod 600 "$BG_CANON" 2>/dev/null || true
  bg_lock_file "$BG_CANON"
  bg_lock_file "$BG_BRAND"
  return 0
}

# paksa: brand == canon, lalu kunci; dipanggil installer + cron
bg_enforce() {
  local canon cur rc=0 changed=0
  canon=$(bg_canon_read)
  [ -z "$canon" ] && canon="$BG_DEFAULT"
  cur=$(bg_read)
  if [ ! -f "$BG_CANON" ] || [ "$canon" != "$cur" ]; then
    bg_unlock_file "$BG_CANON"
    printf '%s\n' "$canon" > "$BG_CANON" 2>/dev/null || rc=1
  fi
  # canon = sumber kebenaran, root-only supaya tak bisa ditulis user non-root
  chmod 600 "$BG_CANON" 2>/dev/null || true
  if [ "$cur" != "$canon" ]; then
    bg_unlock_file "$BG_BRAND"
    printf '%s\n' "$canon" > "$BG_BRAND" 2>/dev/null || rc=1
    changed=1
  fi
  chmod 644 "$BG_BRAND" 2>/dev/null || true
  bg_lock_file "$BG_CANON" || rc=1
  bg_lock_file "$BG_BRAND" || rc=1
  if [ "$changed" = "1" ]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] brand_guard: brand dikembalikan ke '$canon'" >> "$BG_LOG" 2>/dev/null || true
  fi
  return $rc
}

bg_status() {
  local b s
  b=$(bg_read)
  if bg_is_immutable "$BG_BRAND"; then s="PERMANEN (terkunci)"; else s="TERBUKA (bisa diubah)"; fi
  printf 'brand=%s | %s' "$b" "$s"
}
__EMBED_EOF__
chmod 644 "$ETC/lib/brand_guard.sh" 2>/dev/null || true
# banner_guard.sh: dulu hanya di-chmod tanpa pernah ditulis, sehingga menu
# "banner permanen" & "cron banner_guard" selalu gagal ("banner_guard tidak tersedia").
cat > "$ETC/lib/banner_guard.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel lib/banner_guard.sh - kunci banner SSH (chattr +i) + paksa kembali
# shellcheck disable=SC1091,SC1090,SC2154
if [[ "${BASE:-}" == *"/etc/mytunnel"* ]]; then
  ETC="$BASE"
else
  BASE="${MYTUNNEL_PREFIX:-}"
  ETC="${BASE}/etc/mytunnel"
fi
BG_SRC="$ETC/config/banner.txt"
BG_DST="/etc/dropbear/banner"
BG_SSHD="/etc/ssh/sshd_config"
BG_LOG="${BASE}/var/log/mytunnel.log"


# Cegah reload sshd yang mengubah login root password menjadi terkunci.
# Mengembalikan 1 (jangan reload) bila config efektif di disk mematikan
# PasswordAuthentication atau bukan PermitRootLogin yes.
bg_sshd_lockout_guard() {
  [ -n "${BASE:-}" ] && return 0
  command -v sshd >/dev/null 2>&1 || return 0
  local pw pr
  pw=$(sshd -T 2>/dev/null | awk '$1=="passwordauthentication"{print $2; exit}')
  pr=$(sshd -T 2>/dev/null | awk '$1=="permitrootlogin"{print $2; exit}')
  if { [ -n "$pw" ] && [ "$pw" != "yes" ]; } || { [ -n "$pr" ] && [ "$pr" != "yes" ]; }; then
    echo "PERINGATAN: reload sshd dilewati - config di disk mematikan login root password (PasswordAuthentication=${pw:-?}, PermitRootLogin=${pr:-?})."
    echo "Penyebab umum: /etc/ssh/sshd_config.d/99-mytunnel-harden.conf atau sshd_config hasil restore. Hapus/normalisasi dulu agar tidak terkunci."
    return 1
  fi
  return 0
}

_bg_immutable() {
  local f="$1" a
  command -v lsattr >/dev/null 2>&1 || return 1
  [ -e "$f" ] || return 1
  a=$(lsattr -d "$f" 2>/dev/null | awk '{print $1}')
  case "$a" in *i*) return 0 ;; *) return 1 ;; esac
}

bg_status() {
  if _bg_immutable "$BG_DST"; then
    echo "PERMANEN (terkunci)"
  elif _bg_immutable "$BG_SRC"; then
    echo "PERMANEN (sumber terkunci)"
  else
    echo "TERBUKA (bisa diubah)"
  fi
}

# paksa banner di disk kembali sesuai config/banner.txt lalu kunci
bg_enforce() {
  if [ ! -f "$BG_SRC" ]; then
    echo "banner.txt tidak ada: $BG_SRC"
    return 1
  fi
  mkdir -p "$(dirname "$BG_DST")" 2>/dev/null || true
  _bg_immutable "$BG_DST" && chattr -i "$BG_DST" 2>/dev/null
  _bg_immutable "$BG_SRC" && chattr -i "$BG_SRC" 2>/dev/null
  cp -a "$BG_SRC" "$BG_DST" 2>/dev/null || { echo "gagal menyalin banner"; return 1; }
  chmod 644 "$BG_DST" 2>/dev/null || true
  chattr +i "$BG_DST" 2>/dev/null || { echo "chattr +i gagal (filesystem tidak mendukung?)"; return 1; }
  # OpenSSH: tambahkan Banner bila belum ada
  if [ -f "$BG_SSHD" ] && ! grep -qiE "^\s*Banner" "$BG_SSHD" 2>/dev/null; then
    echo "Banner $BG_DST" >> "$BG_SSHD" 2>/dev/null || true
    if sshd -t >/dev/null 2>&1 && bg_sshd_lockout_guard; then
      systemctl reload ssh >/dev/null 2>&1 || true
    fi
  fi
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] banner_guard: dikunci" >> "$BG_LOG" 2>/dev/null || true
  echo "Banner dikunci permanen: $BG_DST"
}

bg_unlock() {
  _bg_immutable "$BG_DST" && chattr -i "$BG_DST" 2>/dev/null
  _bg_immutable "$BG_SRC" && chattr -i "$BG_SRC" 2>/dev/null
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] banner_guard: dibuka" >> "$BG_LOG" 2>/dev/null || true
  echo "Banner dibuka (bisa diubah lagi)"
}
__EMBED_EOF__
chmod 644 "$ETC/lib/banner_guard.sh" 2>/dev/null || true
chmod 644 "$ETC/lib/features_helpers.sh"
cat > "$ETC/lib/advanced_helpers.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel lib/advanced_helpers.sh - helpers TAHAP 6 (bot/warp/routing/slowdns)
# shellcheck disable=SC1091,SC1090,SC2154
# Preserve BASE if caller already set full /etc/mytunnel path (menu)
if [[ "${BASE:-}" == *"/etc/mytunnel"* ]]; then
  ETC="$BASE"
else
  BASE="${MYTUNNEL_PREFIX:-}"
  ETC="${BASE}/etc/mytunnel"
fi
if [ -n "${MYTUNNEL_PREFIX:-}" ]; then LOG="$MYTUNNEL_PREFIX/var/log/mytunnel.log"; XRAY_ETC="$MYTUNNEL_PREFIX/usr/local/etc/xray"; else LOG="/var/log/mytunnel.log"; XRAY_ETC="/usr/local/etc/xray"; fi
XRAY_CFG="$XRAY_ETC/config.json"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/sysinfo.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

ah_log(){ echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$LOG" 2>/dev/null || true; }
ah_mask_token(){
  local t="$1"
  [ -z "$t" ] && { echo "-"; return; }
  if [ "${#t}" -le 6 ]; then echo "${t:0:2}***"; else echo "${t:0:6}***"; fi
}
ah_validate_bot_token(){
  local t="$1"
  [[ "$t" =~ ^[0-9]+\:[A-Za-z0-9_\-]+$ ]] || return 1
  [ "${#t}" -ge 20 ] || return 1
  return 0
}
ah_validate_chat_id(){
  [[ "$1" =~ ^-?[0-9]+$ ]] || return 1
  return 0
}
ah_validate_ns_domain(){
  [[ "$1" =~ ^[a-z0-9]([a-z0-9\-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9\-]{0,61}[a-z0-9])?)+$ ]] || return 1
  return 0
}
ah_xray_bin(){
  if [ -x "${BASE}/usr/local/bin/xray" ]; then echo "${BASE}/usr/local/bin/xray"
  elif command -v xray >/dev/null 2>&1; then command -v xray
  else echo "xray"; fi
}
ah_xray_validate(){
  local cfg="$XRAY_CFG" bin
  bin=$(ah_xray_bin)
  if command -v "$bin" >/dev/null 2>&1 || [ -x "$bin" ]; then
    "$bin" run -test -config "$cfg" >/dev/null 2>&1 && return 0
    "$bin" run -test -config "$cfg" 2>&1 | head -n 30 >&2
    return 1
  fi
  if command -v jq >/dev/null 2>&1; then jq . "$cfg" >/dev/null 2>&1 && return 0; return 1
  else python3 -m json.tool "$cfg" >/dev/null 2>&1 && return 0; return 1; fi
}
ah_backup_cfg(){
  local cfg="$1"
  [ -f "$cfg" ] || return 0
  local bak
  bak="${cfg}.bak-$(date +%Y%m%d-%H%M%S)"
  cp -a "$cfg" "$bak" 2>/dev/null && echo "$bak" || true
}
# download HTTPS only, optional sha256 verify
ah_download_https(){
  local url="$1" dst="$2" expect_sha="$3"
  case "$url" in https://*) ;; *) echo -e "${RED}URL harus https: $url${RESET}" >&2; return 1;; esac
  echo -e "${CYAN}Download: $url${RESET}"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --proto '=https' --tlsv1.2 "$url" -o "$dst" 2>&1 || { echo -e "${RED}curl gagal${RESET}" >&2; return 1; }
  elif command -v wget >/dev/null 2>&1; then
    wget -q --https-only "$url" -O "$dst" 2>&1 || return 1
  else echo -e "${RED}curl/wget tidak ada${RESET}" >&2; return 1; fi
  if [ -n "$expect_sha" ]; then
    local got
    if command -v sha256sum >/dev/null 2>&1; then got=$(sha256sum "$dst" 2>/dev/null | awk '{print $1}'); else got=$(shasum -a 256 "$dst" 2>/dev/null | awk '{print $1}'); fi
    if [ "$got" != "$expect_sha" ]; then echo -e "${RED}checksum mismatch${RESET} exp $expect_sha got $got" >&2; rm -f "$dst" 2>/dev/null; return 1; fi
    echo -e "${GREEN}checksum OK${RESET}"
  fi
  chmod 755 "$dst" 2>/dev/null || true
  return 0
}
ah_get_ip(){
  # IPv4-only: hindari IPv6 dari curl default / hostname -I
  local ip
  ip=$(curl -fsS4 --max-time 5 https://ifconfig.me 2>/dev/null || curl -fsS4 --max-time 5 https://api.ipify.org 2>/dev/null || hostname -I 2>/dev/null)
  ip=$(printf '%s' "$ip" | tr -d ' \n' | grep -Eo '[0-9]+(\.[0-9]+){3}' | head -1)
  [ -z "$ip" ] && ip="-"
  printf '%s' "$ip"
}
ah_notify_admin(){
  local msg="$1"
  local conf="${ETC}/config/bot.conf"
  [ -f "$conf" ] || return 0
  # shellcheck disable=SC1090
  . "$conf" 2>/dev/null || return 0
  [ -z "${BOT_TOKEN:-}" ] || [ -z "${ADMIN_ID:-}" ] && return 0
  local clean send_text
  clean=$(printf "%s" "$msg" | sed 's/\x1b\[[0-9;]*m//g' 2>/dev/null | sed -E 's/\x1B\[[0-9;]*[mK]//g' 2>/dev/null || printf "%s" "$msg")
  clean=$(printf "%s" "$clean" | tr -d '\r' 2>/dev/null || printf "%s" "$clean")
  # per-link mono: tiap vless:// vmess:// trojan:// jadi `link` agar 1-ketuk copy
  send_text=$(printf "%s" "$clean" | while IFS= read -r _line || [ -n "$_line" ]; do
    if printf "%s" "$_line" | grep -qE '^(vless|vmess|trojan)://'; then
      _line=$(printf "%s" "$_line" | sed 's/`/\\`/g')
      printf '`%s`\n' "$_line"
    else
      printf '%s\n' "$_line"
    fi
  done)
  curl -4 -fsS --max-time 10 "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d "chat_id=${ADMIN_ID}" -d "parse_mode=Markdown" --data-urlencode "text=${send_text}" >/dev/null 2>&1 || {
    curl -4 -fsS --max-time 10 "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d "chat_id=${ADMIN_ID}" --data-urlencode "text=${clean}" >/dev/null 2>&1 || true
  }
  ah_log "notify admin: ${clean:0:80}"
}
# kirim teks apa adanya sebagai MONO (HTML <pre>) -> kolom blok tetap sejajar di Telegram
ah_notify_admin_mono(){
  local msg="$1"
  local conf="${ETC}/config/bot.conf"
  [ -f "$conf" ] || return 0
  # shellcheck disable=SC1090
  . "$conf" 2>/dev/null || return 0
  [ -n "${BOT_TOKEN:-}" ] && [ -n "${ADMIN_ID:-}" ] || return 0
  local clean esc
  clean=$(printf "%s" "$msg" | sed 's/\x1b\[[0-9;]*m//g' 2>/dev/null | sed -E 's/\x1B\[[0-9;]*[mK]//g' 2>/dev/null || printf "%s" "$msg")
  clean=$(printf "%s" "$clean" | tr -d '\r' 2>/dev/null || printf "%s" "$clean")
  # tiap baris dibungkus <code> -> tetap mono per baris, kolom sejajar;
  # TIDAK digabung jadi satu <pre> (biar tidak jadi satu kotak copy raksasa).
  # kelompokkan PER BAGIAN (blok antar garis pemisah / kosong) -> tiap bagian
  # SATU blok <code> (mono sekaligus copy 1-ketuk per bagian). Grouping via python3
  # agar aman UTF-8 (awk + LC_ALL=C merusak em-dash).
  esc=$(printf "%s" "$clean" | python3 -c '
import sys, html
out = []
for line in sys.stdin.read().split("\n"):
    s = line.rstrip("\r")
    if s.strip() == "":
        out.append("")
    else:
        out.append("<code>" + html.escape(s) + "</code>")
sys.stdout.write("\n".join(out))
  ')
  curl -4 -fsS --max-time 10 "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d "chat_id=${ADMIN_ID}" -d "parse_mode=HTML" --data-urlencode "text=${esc}" >/dev/null 2>&1 || {
    curl -4 -fsS --max-time 10 "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d "chat_id=${ADMIN_ID}" --data-urlencode "text=${clean}" >/dev/null 2>&1 || true
  }
  ah_log "notify mono: ${clean:0:80}"
}
# ponytail: checksum DB optional; upgrade to sig verify when upstream publishes

__EMBED_EOF__
chmod 644 "$ETC/lib/advanced_helpers.sh"
cat > "$ETC/menu/main.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel menu/main.sh - SUNEK VPN TAHAP 1
# shellcheck disable=SC1091,SC1090
MYTUNNEL_PREFIX="${MYTUNNEL_PREFIX:-}"
if [ -n "$MYTUNNEL_PREFIX" ]; then
  BASE="$MYTUNNEL_PREFIX/etc/mytunnel"
  . "$BASE/lib/colors.sh" 2>/dev/null || true
  . "$BASE/lib/helpers.sh" 2>/dev/null || true
  . "$BASE/lib/sysinfo.sh" 2>/dev/null || true
else
  BASE="/etc/mytunnel"
  . /etc/mytunnel/lib/colors.sh 2>/dev/null || true
  . /etc/mytunnel/lib/helpers.sh 2>/dev/null || true
  . /etc/mytunnel/lib/sysinfo.sh 2>/dev/null || true
  # brand permanen: brand_guard tidak di-load by default -> load + alias bg_set_brand (nama asli: bg_set)
  [ -f /etc/mytunnel/lib/brand_guard.sh ] && . /etc/mytunnel/lib/brand_guard.sh 2>/dev/null || true
  command -v bg_set_brand >/dev/null 2>&1 || bg_set_brand() { bg_set "$@"; }
fi

# ── live CPU + RAM bar (SWAP tetap statis seperti semula) ───────────────────
# Bar 20 karakter, gradasi hijau -> kuning -> merah (ANSI truecolor).
_live_color() { # $1=pct
  local p="${1:-0}" r g
  case "$p" in ''|*[!0-9]*) p=0;; esac
  [ "$p" -lt 0 ] && p=0; [ "$p" -gt 100 ] && p=100
  if [ "$p" -le 50 ]; then
    r=$(( p * 255 / 50 )); g=229
  else
    r=255; g=$(( 229 - (p - 50) * 229 / 50 ))
  fi
  printf '\033[38;2;%d;%d;0m' "$r" "$g"
}

_live_bar() { # $1=pct $2=width(default 20) -> sel isi █ berwarna + sisa ░
  local p="${1:-0}" w="${2:-20}" n i fill="" rest=""
  case "$p" in ''|*[!0-9]*) p=0;; esac
  [ "$p" -lt 0 ] && p=0; [ "$p" -gt 100 ] && p=100
  [ "$w" -lt 1 ] && w=20
  n=$(( (p * w + 50) / 100 ))        # 0..w, dibulatkan ke sel terdekat
  for ((i=0; i<n; i++));     do fill+="█"; done
  for ((i=n; i<w; i++));     do rest+="░"; done
  printf '%s%s\033[0m%s' "$(_live_color "$p")" "$fill" "$rest"
}

# satu baris kotak (60 kolom): │ label(11) : bar(20) pct(4) + 17 pad │
_live_cpu_row() { # $1=pct
  local pct="${1:-0}" p3 body
  case "$pct" in ''|*[!0-9]*) pct=0;; esac
  printf -v p3 '%3d%%' "$pct"
  body=$(_live_bar "$pct")
  printf '%s│%s %s%-11s%s : %s %s%17s %s│%s\n' \
    "$BLUE" "$RESET" "$CYAN" "CPU" "$RESET" "$body" "$p3" "" "$BLUE" "$RESET"
}

_live_cpu_snap() { awk '/^cpu /{t=0; for(i=2;i<=NF;i++) t+=$i; print t, $5+$6}' /proc/stat 2>/dev/null; }

# satu baris RAM live (bar 10 sel) di bawah CPU; baca /proc/meminfo langsung
# tanpa proses eksternal. MemTotal - MemAvailable; warna sama dengan CPU.
_live_ram_row() {
  local key val unit total_kb=0 avail_kb=0 used_kb pct used_mb total_mb
  local bar pstr mstr pad
  while read -r key val unit; do
    case "$key" in
      MemTotal:)     total_kb=${val:-0} ;;
      MemAvailable:) avail_kb=${val:-0} ;;
    esac
    [ "$total_kb" -gt 0 ] && [ "$avail_kb" -gt 0 ] && break
  done 2>/dev/null < /proc/meminfo
  [ "$total_kb" -gt 0 ] || total_kb=1
  [ "$avail_kb" -gt 0 ] || avail_kb=0
  used_kb=$(( total_kb - avail_kb )); [ "$used_kb" -lt 0 ] && used_kb=0
  pct=$(( used_kb * 100 / total_kb ))
  used_mb=$(( used_kb / 1024 ))
  total_mb=$(( total_kb / 1024 ))
  bar=$(_live_bar "$pct" 10)
  printf -v pstr '%d%%' "$pct"
  printf -v mstr '%dM/%dM' "$used_mb" "$total_mb"
  pad=$(( 30 - ${#pstr} - ${#mstr} )); [ "$pad" -lt 0 ] && pad=0
  printf '%s│%s %s%-11s%s : %s %s  %s%*s%s│%s\n' \
    "$BLUE" "$RESET" "$CYAN" "RAM" "$RESET" "$bar" "$pstr" "$mstr" "$pad" "" "$BLUE" "$RESET"
}

# $1=total_prev $2=idle_prev -> pct dari delta /proc/stat
_live_cpu_pct() {
  local cur ct ci dt di
  cur=$(_live_cpu_snap); [ -n "$cur" ] || { echo 0; return; }
  ct=${cur%% *}; ci=${cur##* }
  dt=$(( ct - ${1:-0} )); di=$(( ci - ${2:-0} ))
  [ "$dt" -le 0 ] && { echo 0; return; }
  echo $(( 100 * (dt - di) / dt ))
}

# Refresh 1 detik: simpan posisi kursor, naik ke baris CPU, gambar ulang,
# kembalikan kursor ke prompt. Tanpa clear layar. Kill = stop.
# $1 = offset baris CPU dihitung dari baris prompt.
_live_loop() {
  local off="$1" snap ct ci pct cpurow ramrow
  snap=$(_live_cpu_snap); ct=${snap%% *}; ci=${snap##* }
  while :; do
    sleep 1
    pct=$(_live_cpu_pct "$ct" "$ci"); snap=$(_live_cpu_snap); ci=${snap##* }; ct=${snap%% *}
    cpurow=$(_live_cpu_row "$pct"); ramrow=$(_live_ram_row)
    printf '\0337\033[%dA\r%s\n%s\0338' "$off" "$cpurow" "$ramrow"
  done
}

# Hentikan live bar (dipakai saat Ctrl+C / keluar) supaya tidak ada proses yatim.
_menu_live_stop() {
  if [ -n "${_live_pid:-}" ]; then
    kill "$_live_pid" 2>/dev/null
    wait "$_live_pid" 2>/dev/null
    _live_pid=""
  fi
}

show_header() {
  local brand
  # get_brand butuh ETC_BASE; tanpa ini judul kotak kosong
  ETC_BASE="${ETC_BASE:-$BASE}"
  brand=$(get_brand 2>/dev/null || echo "SUNEK VPN")
  [ -z "$brand" ] && brand="SUNEK VPN"
  clear 2>/dev/null || true
  _box_top
  _box_center "$brand" "$BRAND"
  _box_bottom
}

show_sysinfo() {
  local os swap city isp ip domain uptime vn m_rx m_tx d_rx d_tx month_val day_val
  os=$(get_os 2>/dev/null || echo "-")
  swap=$(get_swap 2>/dev/null || echo "-")
  city=$(get_city_cached 2>/dev/null || echo "-")
  isp=$(get_isp_cached 2>/dev/null || echo "-")
  ip=$(get_ip_cached 2>/dev/null || echo "-")
  domain=$(get_domain 2>/dev/null || echo "-")
  uptime=$(get_uptime 2>/dev/null || echo "-")
  vn=$(get_traffic_rx_tx 2>/dev/null || echo "MRX:[] MTX:[] DRX:[] DTX:[]")
  _v=${vn#*MRX:[}; m_rx=${_v%%]*}; _v=${vn#*MTX:[}; m_tx=${_v%%]*}
  _v=${vn#*DRX:[}; d_rx=${_v%%]*}; _v=${vn#*DTX:[}; d_tx=${_v%%]*}
  [ -z "$m_rx" ] && m_rx="-"; [ -z "$m_tx" ] && m_tx="-"
  [ -z "$d_rx" ] && d_rx="-"; [ -z "$d_tx" ] && d_tx="-"
  month_val=$(get_traffic_month 2>/dev/null || echo "-")
  day_val=$(get_traffic_day 2>/dev/null || echo "-")
  _box_top
  _box_row "OS"      "$os"
  # CPU live (bar). RAM live (bar lebih kecil) di bawah CPU. SWAP tetap statis.
  local _snap _p
  _snap=$(_live_cpu_snap); sleep 0.2 2>/dev/null || true
  _p=$(_live_cpu_pct "${_snap%% *}" "${_snap##* }")
  _live_cpu_row "${_p:-0}"
  _live_ram_row
  _box_row "SWAP"    "$swap"
  _box_row "CITY"    "$city"
  _box_row "ISP"     "$isp"
  _box_row "IP"      "$ip"
  _box_row "DOMAIN"  "$domain"
  _box_row "UPTIME"  "$uptime"
  _box_mid
  # traffic: tag bulan/hari di kanan, semua tetap DI DALAM kotak
  local _mtag _dtag
  _mtag=$(date +%B 2>/dev/null || echo ""); [ -n "$_mtag" ] && _mtag="[${_mtag}]"
  _dtag=$(date +%A 2>/dev/null || echo ""); [ -n "$_dtag" ] && _dtag="[${_dtag}]"
  _box_row "MONTH"   "$(printf '%s  %s' "$month_val" "$_mtag")"
  _box_row "RX"      "$m_rx"
  _box_row "TX"      "$m_tx"
  _box_row "DAY"     "$(printf '%s  %s' "$day_val" "$_dtag")"
  _box_row "RX"      "$d_rx"
  _box_row "TX"      "$d_tx"
  _box_row "TRAFFIC" "$(get_live_speed 2>/dev/null || echo '-')"
  _box_bottom
}

show_status() {
  local xray sshws nginx xcol scol ncol version c_ssh c_vmess c_vless c_trojan
  xray=$(svc_status xray 2>/dev/null || echo "OFF")
  sshws=$(svc_status ssh 2>/dev/null || echo "OFF")
  if [ "$sshws" = "OFF" ]; then sshws=$(svc_status dropbear 2>/dev/null || echo "OFF"); fi
  nginx=$(svc_status nginx 2>/dev/null || echo "OFF")
  if [ "$nginx" = "OFF" ]; then nginx=$(svc_status haproxy 2>/dev/null || echo "OFF"); fi
  [ "$xray" = "ON" ] && xcol="$GREEN" || xcol="$RED"
  [ "$sshws" = "ON" ] && scol="$GREEN" || scol="$RED"
  [ "$nginx" = "ON" ] && ncol="$GREEN" || ncol="$RED"
  # status dulu dicetak liar di luar kotak; sekarang jadi baris kotak tersendiri
  # tiga status dalam satu baris kotak. Hitung padding supaya isi TEPAT 58 char,
  # supaya tidak bergantung pada dugaan jumlah spasi manual.
  _box_top
  local _s _pad
  # label ketiga = NGINX (bukan "WEB"); format "NGINX : ON"
  _s=$(printf "XRAY %-3s  SSH %-3s  NGINX : %-3s" "$xray" "$sshws" "$nginx")
  # center blok status di dalam kotak
  _pad=$(( (BOX_W - ${#_s}) / 2 )); [ "$_pad" -lt 0 ] && _pad=0
  local _rpad=$(( BOX_W - ${#_s} - _pad )); [ "$_rpad" -lt 0 ] && _rpad=0
  printf "%s│${RESET}%*s%sXRAY${RESET} %-3s  %sSSH${RESET} %-3s  %sNGINX${RESET} : %-3s%*s%s│${RESET}\n" \
    "$BLUE" "$_pad" "" "$xcol" "$xray" "$scol" "$sshws" "$ncol" "$nginx" "$_rpad" "" "$BLUE"
  version=$(cat "$BASE/config/version.txt" 2>/dev/null || cat /etc/mytunnel/config/version.txt 2>/dev/null || echo "v1.8.0")
  case "$version" in SUNEK-VPN*) ;; *) version="SUNEK-VPN $version" ;; esac
  c_ssh=$(get_account_count ssh 2>/dev/null || echo 0)
  c_vmess=$(get_account_count vmess 2>/dev/null || echo 0)
  c_vless=$(get_account_count vless 2>/dev/null || echo 0)
  c_trojan=$(get_account_count trojan 2>/dev/null || echo 0)
  center_in_box "" "$VALUE"
  center_in_box "AKUN  SSH/OVPN $c_ssh   VMESS $c_vmess   VLESS $c_vless   TROJAN $c_trojan" "$DIM"
  center_in_box "" "$VALUE"
  center_in_box "$version" "$VALUE"
  _box_bottom
}

# Baris menu dua kolom: nomor opsi merah, nama opsi cyan. Padding dihitung dari
# teks polos (bukan %-58s) supaya garis kotak tetap rata walau ada kode warna.
_menu_cell() { # $1=teks sel  $2=lebar -> "NUM(merah) rest(cyan)" + padding
  local t="${1:-}" w="${2:-25}" num="" rest="" p
  if [[ "$t" =~ ^([0-9]+\.\)|x\.\))[[:space:]]*(.*)$ ]]; then
    num="${BASH_REMATCH[1]}"; rest="${BASH_REMATCH[2]}"
  fi
  p=$(( w - $(_vis_len "$t") )); [ "$p" -lt 0 ] && p=0
  if [ -n "$num" ]; then
    case "$num" in
      x.*|X.*) printf '%s%s %s%s' "$RED" "$num" "$rest" "$RESET" ;;
      *)       printf '%s%s%s %s%s%s' "$RED" "$num" "$RESET" "$LABEL" "$rest" "$RESET" ;;
    esac
  else
    printf '%s%s%s' "$LABEL" "$t" "$RESET"
  fi
  printf '%*s' "$p" ""
}
# isi baris = 58 = 1 spasi + 24 (kiri) + 2 + 31 (kanan)
_box_menu2() {
  local l="${1:-}" r="${2:-}"
  printf "%s│${RESET} %s  %s%s│${RESET}\n" "$BLUE" "$(_menu_cell "$l" 24)" "$(_menu_cell "$r" 31)" "$BLUE"
}

show_menu() {
  _box_top
  _box_menu2 "1.) SSH"            "6.) FEATURES"
  _box_menu2 "2.) VMESS"          "7.) SET REDUCE/TIME"
  _box_menu2 "3.) VLESS"          "8.) LOGIN REPORT"
  _box_menu2 "4.) TROJAN"         "x.) EXIT"
  _box_menu2 "5.) SETUP BOT"      ""
  _box_bottom
}

set_brand_name() {
  echo -e "${CYAN}=== SET BRAND NAME (PERMANEN) ===${RESET}"
  local cur nb canon
  cur=$(get_brand 2>/dev/null || echo "SUNEK VPN")
  echo -e "Brand aktif : ${BOLD}$cur${RESET}"
  if command -v bg_status >/dev/null 2>&1; then
    echo -e "Status     : ${GREEN}$(bg_status)${RESET}"
  fi
  echo -e "${DIM}Brand dikunci permanen (immutable + canon + cron).${RESET}"
  echo -e "${DIM}Tidak bisa diubah dari menu ini.${RESET}"
  echo -e "${DIM}Ganti brand: uninstall total lalu install ulang.${RESET}"
  echo -e ""
  pause
  return
}

check_services() {
  echo -e "${CYAN}=== CHECK SERVICES ===${RESET}"
  # haproxy TIDAK dipakai stack ini (nginx yang jadi TLS/WS front). Dulu baris
  # "haproxy : OFF" selalu muncul dan terbaca seperti kerusakan. Sekarang:
  # service inti selalu tampil, service opsional hanya bila unitnya terpasang.
  local s2
  for s2 in xray nginx dropbear; do
    printf "%-15s : %s\n" "$s2" "$(svc_status "$s2" 2>/dev/null)"
  done
  local st
  for s2 in mytunnel-sshws mytunnel-tlsmux mytunnel-httpmux mytunnel-stunnel \
            mytunnel-udpgw mytunnel-ohp-ssh mytunnel-ohp-ovpn \
            mytunnel-openvpn-tcp mytunnel-openvpn-udp mytunnel-openvpn-ssl \
            mytunnel-openvpn-dns udp-custom squid; do
    [ -e "${MYTUNNEL_PREFIX:-}/etc/systemd/system/${s2}.service" ] || continue
    # is-active mencetak "inactive"/"failed" DAN exit non-zero -> jangan pakai
    # `|| echo OFF` (hasilnya "inactive\nOFF"). Ambil satu kata saja.
    st=$(systemctl is-active "$s2" 2>/dev/null | head -1)
    [ -n "$st" ] || st="OFF"
    printf "%-15s : %s\n" "${s2#mytunnel-}" "$st"
  done
  printf "%-15s : %s\n" "vnstat" "$(command -v vnstat >/dev/null 2>&1 && echo "installed" || echo "not installed")"
  echo -e "\n${DIM}Akun per protokol:${RESET}"
  for p in ssh vmess vless trojan; do printf "  %-10s : %s\n" "$p" "$(get_account_count "$p" 2>/dev/null || echo 0)"; done
  pause
}

setup_bot_stub() {
  # TAHAP 6: delegasi ke menu/bot.sh jika ada, fallback stub
  if [ -x "$BASE/menu/bot.sh" ]; then
    bash "$BASE/menu/bot.sh" 2>&1 || echo -e "${YELLOW}menu bot error${RESET}"
  else
    echo -e "${YELLOW}Fitur ini dibuat di tahap berikutnya${RESET} (SETUP BOT)"
    pause
  fi
}

dispatch() {
  case "$1" in
    1) bash "$BASE/menu/ssh.sh" 2>/dev/null || { echo -e "${RED}menu ssh belum ada${RESET}"; pause; };;
    2) bash "$BASE/menu/vmess.sh" 2>/dev/null || { echo -e "${RED}menu vmess belum ada${RESET}"; pause; };;
    3) bash "$BASE/menu/vless.sh" 2>/dev/null || { echo -e "${RED}menu vless belum ada${RESET}"; pause; };;
    4) bash "$BASE/menu/trojan.sh" 2>/dev/null || { echo -e "${RED}menu trojan belum ada${RESET}"; pause; };;
    5) setup_bot_stub;;
    6) bash "$BASE/menu/features.sh" 2>/dev/null || { echo -e "${RED}menu features belum ada${RESET}"; pause; };;
    7) bash "$BASE/features/lock_time.sh" 2>/dev/null || { echo -e "${YELLOW}lock_time belum ada${RESET}"; pause; };;
    8) if [ -x /opt/login-report/menu.sh ]; then
          bash /opt/login-report/menu.sh || { echo -e "${RED}menu login-report error (rc=$?)${RESET}"; pause; }
        elif [ -x /etc/mytunnel/login-report/menu.sh ]; then
          # test mode: pakai path ber-prefix
          bash /etc/mytunnel/login-report/menu.sh || { echo -e "${RED}menu login-report error (rc=$?)${RESET}"; pause; }
        else
          echo -e "${YELLOW}login-report belum terpasang${RESET}"; pause
        fi;;
    x|X) echo -e "${GREEN}Keluar...${RESET}"; exit 0;;
    *) echo -e "${RED}Pilihan tidak valid: $1${RESET}"; sleep 1;;
  esac
}

# Supervisor: Ctrl+C di submenu/feature menghentikan proses anak lalu
# menjalankan ulang menu ini (bukan keluar ke shell root).
if [ "${MYTUNNEL_MENU_WRAPPED:-0}" != "1" ]; then
  trap ':' INT
  while :; do
    MYTUNNEL_MENU_WRAPPED=1 bash "${BASH_SOURCE[0]}" "$@"
    _menu_rc=$?
    [ "$_menu_rc" -eq 0 ] && break
    [ "$_menu_rc" -eq 130 ] || break
  done
  exit 0
fi
trap '_menu_live_stop' EXIT
trap '_menu_live_stop; exit 130' INT

while true; do
  # Render ke buffer dulu: isi & warna sama, tapi posisi baris CPU/RAM bisa
  # dihitung tepat untuk kursor-up ANSI (layar pendek/tergulung tetap aman).
  _frame=$(
    show_header
    show_sysinfo
    show_status
    show_menu
    printf '%s' "${VALUE}Select From Options [1-8 or x] : ${RESET}"
  )
  printf '%s' "$_frame"
  _plain=$(printf '%s\n' "$_frame" | sed 's/\x1b\[[0-9;]*m//g')
  _ln_cpu=$(printf '%s\n' "$_plain" | grep -a -n '^│ CPU ' | head -1 | cut -d: -f1)
  _ln_tot=$(printf '%s\n' "$_frame" | wc -l)
  _off_cpu=$(( _ln_tot - ${_ln_cpu:-1} )); [ "$_off_cpu" -lt 0 ] && _off_cpu=0
  _live_pid=""
  # layar terlalu pendek -> baris CPU/RAM di scrollback, jangan digambar (rusak)
  _rows=$(tput lines 2>/dev/null || echo 24)
  if [ "$_off_cpu" -le $(( _rows - 1 )) ]; then
    _live_loop "$_off_cpu" &
    _live_pid=$!
  fi
  read -r choice || { _menu_live_stop; break; }
  # stop bar sebelum submenu (dan sebelum pesan menu berikutnya)
  _menu_live_stop
  dispatch "$choice"
done

__EMBED_EOF__
chmod 755 "$ETC/menu/main.sh"
cat > "$ETC/menu/ssh.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel menu/ssh.sh - SSH management 14 opsi (60 kolom)
# shellcheck disable=SC1090,SC1091,SC2155
MYTUNNEL_PREFIX="${MYTUNNEL_PREFIX:-}"
if [ -n "$MYTUNNEL_PREFIX" ]; then BASE="$MYTUNNEL_PREFIX/etc/mytunnel"; else BASE="/etc/mytunnel"; fi
for f in "$BASE/lib/colors.sh" "$BASE/lib/helpers.sh" "$BASE/lib/sysinfo.sh" "$BASE/lib/ssh_helpers.sh" "$BASE/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done
DB="$BASE/db/ssh.txt"
LOG="${MYTUNNEL_PREFIX:-}/var/log/mytunnel.log"
[ -n "$MYTUNNEL_PREFIX" ] && LOG="$MYTUNNEL_PREFIX/var/log/mytunnel.log"
# DOMAIN_FILE removed (unused)

_ensure_db() { mkdir -p "$(dirname "$DB")" 2>/dev/null || true; [ -f "$DB" ] || touch "$DB" 2>/dev/null || true; chmod 600 "$DB" 2>/dev/null || true; }

_expiry_add_days() {
  local base_date="$1" add="$2"
  local base_s new_s
  base_s=$(date -d "$base_date" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$base_date" +%s 2>/dev/null || date +%s)
  new_s=$((base_s + add*86400))
  date -d "@$new_s" +%Y-%m-%d 2>/dev/null || date -r "$new_s" +%Y-%m-%d 2>/dev/null || echo "$base_date"
}
_today_str() { date +%Y-%m-%d 2>/dev/null; }
_days_left_calc() {
  local exp="$1"; local sec_exp sec_now
  sec_exp=$(date -d "$exp 23:59:59" +%s 2>/dev/null || date -d "$exp" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$exp" +%s 2>/dev/null || echo 0)
  sec_now=$(date +%s 2>/dev/null)
  local diff=$((sec_exp - sec_now))
  [ "$diff" -lt 0 ] && echo 0 && return
  echo $(( (diff + 86399) / 86400 ))
}

_list_users_raw() { _ensure_db; grep -v '^\s*$' "$DB" 2>/dev/null | grep -v '^#' || true; }

_show_user_list_numbered() {
  local i=1
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Daftar User SSH"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  if [ ! -s "$DB" ]; then
    _menu_row "(belum ada user)"
  else
    local user exp limit status days pidl
    while IFS='|' read -r user _pass exp limit status; do
      [ -z "$user" ] && continue
      days=$(_days_left_calc "$exp")
      pidl=$(_ssh_pidlimit "$user" 2>/dev/null); [ -z "$pidl" ] && pidl=0
      printf -v _inner "%2d) %-12s exp:%-10s %3sd ip:%-2s pid:%-2s %-6s" "$i" "$user" "$exp" "$days" "${limit:-0}" "$pidl" "$status"
      _menu_row "$_inner"
      i=$((i+1))
    done < <(_list_users_raw)
  fi
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
}

_pick_user_by_number() {
  local num="$1"
  _list_users_raw | sed -n "${num}p" | cut -d'|' -f1
}

do_create() {
  clear 2>/dev/null || true
  local brand
  brand=$(cat "$BASE/config/brand.txt" 2>/dev/null | head -1 | tr -d '\n')
  [ -z "$brand" ] && brand="SUNEK VPN"
  if declare -f draw_box >/dev/null 2>&1; then
    draw_box "$brand" 60
  else
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    center_in_box "$brand"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  fi
  echo -e "${GREY}Limit: 2 = 2 IP, 2/3 = 2 IP + 3 PID, 0/kosong = tanpa batas${RESET}"
  echo -e "${GREY}Press CTRL+C for CANCEL${RESET}"
  echo ""
  local user pass limit_ip limit_pid days
  while true; do
    printf "${CYAN}%-14s: ${RESET}" "Username"
    # guard EOF: stdin habis saat validasi username -> jangan `continue` (loop tak
    # berujung menghabiskan CPU & output). Batalkan pembuatan akun.
    read -r user || { echo -e "${RED}Dibatalkan${RESET}"; return 2; }
    user=$(echo "$user" | tr -d ' \n' | tr '[:upper:]' '[:lower:]')
    if [ -z "$user" ]; then echo -e "${RED}Username tidak boleh kosong${RESET}"; continue; fi
    if ! grep -qE '^[a-z0-9_]{3,16}$' <<< "$user" 2>/dev/null; then
      echo -e "${RED}Username tidak valid (a-z0-9_ 3-16)${RESET}"; continue
    fi
    if command -v validate_ssh_username >/dev/null 2>&1; then
      if ! validate_ssh_username "$user"; then echo -e "${RED}Username tidak valid / system user${RESET}"; continue; fi
    fi
    if ssh_user_exists "$user" 2>/dev/null; then echo -e "${RED}User sudah ada di DB${RESET}"; continue; fi
    if id "$user" >/dev/null 2>&1; then echo -e "${RED}User sistem sudah ada${RESET}"; continue; fi
    break
  done
  printf "${CYAN}%-14s: ${RESET}" "Password"
  read -r pass
  if [ -z "$pass" ]; then
    if command -v openssl >/dev/null 2>&1; then pass=$(openssl rand -base64 12 2>/dev/null | tr -dc 'a-zA-Z0-9' | head -c 8); else pass=$(head -c 32 /dev/urandom 2>/dev/null | tr -dc 'a-zA-Z0-9' | head -c 8); fi
    [ -z "$pass" ] && pass="Pass$(date +%s | tail -c 5)"
  fi
  # satu pertanyaan: "N" = limit IP saja, "N/M" = limit IP + limit PID
  local lim_in
  while true; do
    printf "${CYAN}%-14s: ${RESET}" "Limit (IP/PID)"
    read -r lim_in || { lim_in=0; break; }
    lim_in=${lim_in// /}
    case "$lim_in" in
      ""|0) limit_ip=0; limit_pid=0; break ;;
      */*)  limit_ip=${lim_in%%/*}; limit_pid=${lim_in##*/} ;;
      *)    limit_ip=$lim_in;        limit_pid=0 ;;
    esac
    if [[ "$limit_ip" =~ ^[0-9]+$ ]] && [[ "$limit_pid" =~ ^[0-9]+$ ]]; then break; fi
    echo -e "${RED}Format: angka (limit IP) atau IP/PID, 0 = tanpa batas${RESET}"
  done
  while true; do
    printf "${CYAN}%-14s: ${RESET}" "Expired (day)"
    read -r days || { days=30; break; }
    [ -z "$days" ] && days=30
    if [[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -ge 1 ] && [ "$days" -le 3650 ]; then break; fi
    echo -e "${RED}Hari harus angka 1-3650${RESET}"
  done
  if ssh_create "$user" "$pass" "$days" "$limit_ip" "$limit_pid" 2>&1; then
    local exp
    exp=$(ssh_get_field "$user" 3 2>/dev/null || echo "-")
    print_ssh_account_info "$user" "$pass" "$exp" "$limit_ip" 2>/dev/null || true
    # notify Telegram admin: blok akun SSH sebagai mono (kolom sejajar)
    if declare -f ah_notify_admin_mono >/dev/null 2>&1; then
      ah_notify_admin_mono "$(ssh_account_block "$user" "$pass" "$exp" 2>/dev/null)" 2>/dev/null || true
    fi
  else
    echo -e "${RED}Gagal buat $user${RESET}"
  fi
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

_parse_duration_to_min() {
  local inp="$1" def="$2" v num suffix
  v=$(echo "$inp" | tr -d ' ' | tr '[:upper:]' '[:lower:]')
  [ -z "$v" ] && v="$def"
  suffix="${v: -1}"
  if [[ "$suffix" == "h" ]]; then num="${v%?}"; [[ "$num" =~ ^[0-9]+$ ]] || num="$def"; echo $((num*60))
  elif [[ "$suffix" == "m" ]]; then num="${v%?}"; [[ "$num" =~ ^[0-9]+$ ]] || num="$def"; echo "$num"
  else [[ "$v" =~ ^[0-9]+$ ]] || v="$def"; echo "$v"; fi
}
do_trial() {
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Trial SSH"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  local inp_dur trial_min trial_limit=0 days
  echo -ne "${CYAN}Durasi trial [60m, contoh 30m/2h, default 60m]: ${RESET}"; read -r inp_dur
  trial_min=$(_parse_duration_to_min "$inp_dur" 60)
  [[ "$trial_min" =~ ^[0-9]+$ ]] || trial_min=60
  [ "$trial_min" -lt 1 ] && trial_min=1
  [ "$trial_min" -gt 10080 ] && trial_min=10080
  # days = ceil(min/1440)
  days=$(( (trial_min + 1439) / 1440 ))
  [ "$days" -lt 1 ] && days=1
  local rnd user pass exp
  rnd=$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | head -c 4)
  [ -z "$rnd" ] && rnd=$(date +%s | tail -c 5)
  user="trial${rnd}"
  while ssh_user_exists "$user" 2>/dev/null || id "$user" >/dev/null 2>&1; do
    rnd=$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | head -c 4); user="trial${rnd}"
  done
  if command -v openssl >/dev/null 2>&1; then pass=$(openssl rand -base64 9 2>/dev/null | tr -dc 'a-zA-Z0-9' | head -c 8); else pass="Trial$(date +%s | tail -c 5)"; fi
  if ! ssh_create "$user" "$pass" "$days" "$trial_limit" 2>&1; then echo -e "${RED}Gagal buat trial${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 1; fi
  exp=$(ssh_get_field "$user" 3 2>/dev/null || _today_str)
  local _human; if [ "$trial_min" -ge 60 ] && [ $((trial_min % 60)) -eq 0 ]; then _human="$((trial_min/60)) jam"; else _human="${trial_min} menit"; fi
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] trial $user scheduled delete in ${trial_min}m (TEST simulasi)" >> "$LOG" 2>/dev/null || true
    echo "$(date -d "+${trial_min} minutes" +%s 2>/dev/null || echo 0) $user" >> "$BASE/db/.trial_schedule" 2>/dev/null || true
  else
    if command -v at >/dev/null 2>&1; then
      echo "bash $BASE/cron/autoexpire.sh; userdel -r $user 2>/dev/null; sed -i '/^$user|/d' $DB 2>/dev/null" | at now + "${trial_min}" minutes 2>/dev/null || true
    else
      echo "$(date -d "+${trial_min} minutes" +%s 2>/dev/null || echo 0) $user $pass" >> "$BASE/db/.trial_schedule" 2>/dev/null || true
      if [ ! -f /etc/cron.d/mytunnel-trial ]; then
        echo "* * * * * root $BASE/cron/autoexpire.sh 2>/dev/null; awk -v now=\$(date +\%s) '\$1<=now{print \$2}' $BASE/db/.trial_schedule 2>/dev/null | while read u; do pkill -u \"\$u\" 2>/dev/null; userdel -r \"\$u\" 2>/dev/null; sed -i \"/^\$u|/d\" $DB 2>/dev/null; done; awk -v now=\$(date +\%s) '\$1>now' $BASE/db/.trial_schedule > $BASE/db/.trial_schedule.tmp 2>/dev/null && mv $BASE/db/.trial_schedule.tmp $BASE/db/.trial_schedule 2>/dev/null" > /etc/cron.d/mytunnel-trial 2>/dev/null || true
        chmod 644 /etc/cron.d/mytunnel-trial 2>/dev/null || true
      fi
    fi
  fi
  echo -e "${GREEN}Trial dibuat ${_human} (exp $exp, limit IP unlimited)${RESET}"
  print_ssh_account_info "$user" "$pass" "$exp" "$trial_limit" 2>/dev/null || true
  if declare -f ah_notify_admin_mono >/dev/null 2>&1; then
    ah_notify_admin_mono "$(ssh_account_block "$user" "$pass" "$exp" 2>/dev/null)" 2>/dev/null || true
  fi
  echo -e "${YELLOW}Akan dihapus otomatis ${_human}${RESET}"
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_delete() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor hapus (0 batal): ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Input angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${YELLOW}Hapus $user ? [y/N]: ${RESET}"
  read -r yn; case "$yn" in y|Y|yes|YES) ;; *) return 0;; esac
  ssh_delete "$user" 2>&1
  if declare -f ah_notify_admin >/dev/null 2>&1; then
    _ntf="🗑 SSH deleted: $user"
    ah_notify_admin "$_ntf" 2>/dev/null || true
  fi
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_renew() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor renew: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Tambah hari: ${RESET}"
  read -r add
  [[ "$add" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local cur_exp today base new_exp
  cur_exp=$(ssh_get_field "$user" 3 2>/dev/null)
  today=$(_today_str)
  # base = max(cur_exp, today)
  if [ "$(date -d "$cur_exp" +%s 2>/dev/null || echo 0)" -gt "$(date -d "$today" +%s 2>/dev/null || echo 0)" ]; then base="$cur_exp"; else base="$today"; fi
  new_exp=$(_expiry_add_days "$base" "$add")
  # update system
  if [ -z "$MYTUNNEL_PREFIX" ]; then
    if id "$user" >/dev/null 2>&1; then
      chage -E "$(date -d "$new_exp +1 day" +%Y-%m-%d 2>/dev/null || date -d "$new_exp" +%Y-%m-%d 2>/dev/null)" "$user" 2>/dev/null || usermod -e "$new_exp" "$user" 2>/dev/null || true
    fi
  fi
  ssh_set_field "$user" 3 "$new_exp" 2>/dev/null || true
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ssh renew $user $cur_exp -> $new_exp" >> "$LOG" 2>/dev/null || true
  echo -e "${GREEN}Renew $user: $cur_exp -> $new_exp (+$add hari)${RESET}"
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_chpass() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor ganti password: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Password baru: ${RESET}"
  read -r npass
  [ -z "$npass" ] && { echo -e "${RED}Password kosong${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  if [ -z "$MYTUNNEL_PREFIX" ]; then
    if ! echo "$user:$npass" | chpasswd 2>&1; then echo -e "${RED}Gagal chpasswd${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; fi
  fi
  ssh_set_field "$user" 2 "$npass" 2>/dev/null || true
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ssh chpass $user" >> "$LOG" 2>/dev/null || true
  echo -e "${GREEN}Password $user diganti${RESET}"
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_lock() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor lock: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  if [ -z "$MYTUNNEL_PREFIX" ]; then usermod -L "$user" 2>/dev/null || true; pkill -u "$user" 2>/dev/null || true; fi
  ssh_set_field "$user" 5 "locked" 2>/dev/null || true
  # state file WAJIB: cron limitip.sh butuh patokan waktu unlock
  mkdir -p "${BASE:-}/var/lib/mytunnel/limit" 2>/dev/null || true
  touch "${BASE:-}/var/lib/mytunnel/limit/$user.lock" 2>/dev/null || true
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ssh lock $user" >> "$LOG" 2>/dev/null || true
  echo -e "${GREEN}$user di-lock + sesi di-kill${RESET}"
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_unlock() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor unlock: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  if [ -z "$MYTUNNEL_PREFIX" ]; then usermod -U "$user" 2>/dev/null || true; fi
  ssh_set_field "$user" 5 "active" 2>/dev/null || true
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ssh unlock $user" >> "$LOG" 2>/dev/null || true
  echo -e "${GREEN}$user di-unlock${RESET}"
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_check_config() {
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Check Config SSH"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor cek config (0 batal): ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Input angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local user; user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local _pass _exp _lim
  _pass=$(ssh_get_field "$user" 2 2>/dev/null || echo "-")
  _exp=$(ssh_get_field "$user" 3 2>/dev/null || echo "-")
  _lim=$(ssh_get_field "$user" 4 2>/dev/null || echo "0")
  clear 2>/dev/null || true
  local _out
  _out=$(print_ssh_account_info "$user" "$_pass" "$_exp" "$_lim" 2>&1) || _out="Gagal tampil $user"
  echo "$_out"
  echo ""
  if declare -f ah_notify_admin >/dev/null 2>&1; then
    ah_notify_admin "$_out" 2>/dev/null || true
    echo -e "${GREEN}Detail terkirim ke bot ✓${RESET}"
  fi
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_recovery() {
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Recovery SSH (Expired)"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  local exp_db="$BASE/db/ssh_expired.txt"
  if [ ! -f "$exp_db" ] || [ ! -s "$exp_db" ]; then
    echo -e "${DIM}(tidak ada akun expired — akun expired otomatis pindah kesini jam 00:00)${RESET}"
    echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _; return 0
  fi
  echo -e "${CYAN}Akun expired:${RESET}"
  local i=1
  while IFS='|' read -r user pass exp limit status; do
    [ -z "$user" ] && continue
    printf " %2d) %-12s exp:%-10s lim:%-3s [%s]\n" "$i" "$user" "$exp" "${limit:-0}" "${status:-active}"
    i=$((i+1))
  done < "$exp_db"
  echo ""
  echo -ne "${CYAN}Pilih nomor recovery (0 batal): ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Input angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local line; line=$(sed -n "${num}p" "$exp_db" 2>/dev/null)
  [ -z "$line" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user pass exp limit status
  IFS='|' read -r user pass exp limit status <<< "$line"
  [ -z "$user" ] && { echo -e "${RED}Data rusak${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  if grep -q "^${user}|" "$DB" 2>/dev/null; then
    echo -e "${YELLOW}$user sudah ada di DB aktif — hapus dari expired saja${RESET}"
    local _tmp; _tmp=$(mktemp); grep -v "^${user}|" "$exp_db" > "$_tmp" 2>/dev/null || true; cat "$_tmp" > "$exp_db" 2>/dev/null; chmod 600 "$exp_db" 2>/dev/null || true; rm -f "$_tmp" 2>/dev/null || true
    echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0
  fi
  echo -ne "${CYAN}Hari aktif baru [30]: ${RESET}"
  read -r add; [ -z "$add" ] && add=30
  [[ "$add" =~ ^[0-9]+$ ]] || { echo -e "${RED}Harus angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$add" -lt 1 ] && add=1; [ "$add" -gt 3650 ] && add=3650
  local today new_exp
  today=$(date +%Y-%m-%d 2>/dev/null)
  if declare -f _expiry_add_days >/dev/null 2>&1; then new_exp=$(_expiry_add_days "$today" "$add"); else new_exp=$(date -d "+${add} days" +%Y-%m-%d 2>/dev/null || date -v+${add}d +%Y-%m-%d 2>/dev/null || echo "2099-01-01"); fi
  echo -e "${DIM}Aktifkan $user -> $new_exp (+$add hari) ...${RESET}"
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    :
  else
    grep -qx "/bin/false" /etc/shells 2>/dev/null || echo "/bin/false" >> /etc/shells 2>/dev/null || true
    if ! id "$user" >/dev/null 2>&1; then
      if ! useradd -M -s /bin/false -e "$new_exp" "$user" 2>&1; then echo -e "${RED}Gagal useradd $user${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; fi
      echo "$user:$pass" | chpasswd 2>&1 || { echo -e "${RED}Gagal chpasswd${RESET}"; userdel "$user" 2>/dev/null || true; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
    else
      chage -E "$new_exp" "$user" 2>/dev/null || usermod -e "$new_exp" "$user" 2>/dev/null || true
      echo "$user:$pass" | chpasswd 2>&1 || true
    fi
    if [ "$status" = "locked" ]; then usermod -U "$user" 2>/dev/null || true; status="active"; fi
  fi
  local nline="${user}|${pass}|${new_exp}|${limit:-0}|active"
  local db_lock="$BASE/db/.ssh.lock"; [ -f "$db_lock" ] || touch "$db_lock" 2>/dev/null || true
  local _tmp2; _tmp2=$(mktemp)
  (
    flock -x 200
    echo "$nline" >> "$DB" 2>/dev/null
    chmod 600 "$DB" 2>/dev/null || true
  ) 200>"$db_lock" 2>/dev/null || { echo "$nline" >> "$DB" 2>/dev/null; chmod 600 "$DB" 2>/dev/null || true; }
  rm -f "$_tmp2" 2>/dev/null || true
  local _tmp3; _tmp3=$(mktemp); grep -v "^${user}|" "$exp_db" > "$_tmp3" 2>/dev/null || true; cat "$_tmp3" > "$exp_db" 2>/dev/null; chmod 600 "$exp_db" 2>/dev/null || true; rm -f "$_tmp3" 2>/dev/null || true
  echo -e "${GREEN}Recovery OK: $user -> $new_exp${RESET}"
  local _out; _out=$(print_ssh_account_info "$user" "$pass" "$new_exp" "${limit:-0}" 2>&1) || _out="Akun $user dipulihkan exp $new_exp"
  echo "$_out"
  if declare -f ah_notify_admin_mono >/dev/null 2>&1; then
    ah_notify_admin_mono "$(ssh_account_block "$user" "$pass" "$new_exp" 2>/dev/null)" 2>/dev/null || true
    echo -e "${GREEN}Terkirim ke bot ✓${RESET}"
  fi
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ssh recovery $user $exp -> $new_exp" >> "$LOG" 2>/dev/null || true
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_edit_limit() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor edit limit: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local cur curpid nlim nip npid
  cur=$(ssh_get_field "$user" 4 2>/dev/null || echo 0)
  curpid=$(_ssh_pidlimit "$user" 2>/dev/null); [ -z "$curpid" ] && curpid=0
  echo -e "${DIM}Limit sekarang: ${cur} IP / ${curpid} PID${RESET}"
  echo -ne "${CYAN}Limit baru (N atau N/M, 0=tak terbatas): ${RESET}"
  read -r nlim
  nlim=${nlim// /}
  case "$nlim" in
    ""|0) nip=0; npid=0 ;;
    */*)  nip=${nlim%%/*}; npid=${nlim##*/} ;;
    *)    nip=$nlim;        npid=$curpid ;;
  esac
  { [[ "$nip" =~ ^[0-9]+$ ]] && [[ "$npid" =~ ^[0-9]+$ ]]; } || { echo -e "${RED}Harus angka atau N/M${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  ssh_set_field "$user" 4 "$nip" 2>/dev/null || true
  _ssh_pidlimit_set "$user" "$npid" 2>/dev/null || true
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ssh limit $user ${cur}/${curpid} -> ${nip}/${npid}" >> "$LOG" 2>/dev/null || true
  echo -e "${GREEN}Limit $user: ${cur}/${curpid} -> ${nip}/${npid} (IP/PID)${RESET}"
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_edit_limit_all() {
  local nlim nip npid
  echo -ne "${CYAN}Set limit semua user (N atau N/M, 0=tak terbatas): ${RESET}"
  read -r nlim
  nlim=${nlim// /}
  case "$nlim" in
    ""|0) nip=0; npid=0 ;;
    */*)  nip=${nlim%%/*}; npid=${nlim##*/} ;;
    *)    nip=$nlim;        npid=0 ;;
  esac
  { [[ "$nip" =~ ^[0-9]+$ ]] && [[ "$npid" =~ ^[0-9]+$ ]]; } || { echo -e "${RED}Harus angka atau N/M${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${YELLOW}Yakin ubah semua ke ${nip} IP / ${npid} PID ? [y/N]: ${RESET}"
  read -r yn; case "$yn" in y|Y|yes|YES) ;; *) return 0;; esac
  local tmp
  tmp=$(mktemp)
  local db_lock="$BASE/db/.ssh.lock"
  [ -f "$db_lock" ] || touch "$db_lock" 2>/dev/null || true
  (
    flock -x 200
    awk -F'|' -v OFS='|' -v v="$nip" '$1!="" && $1!~/^#/{$4=v}1' "$DB" > "$tmp" 2>/dev/null && cat "$tmp" > "$DB" 2>/dev/null
    chmod 600 "$DB" 2>/dev/null || true
  ) 200>"$db_lock" 2>/dev/null || {
    awk -F'|' -v OFS='|' -v v="$nip" '$1!="" && $1!~/^#/{$4=v}1' "$DB" > "$tmp" 2>/dev/null && cat "$tmp" > "$DB" 2>/dev/null
    chmod 600 "$DB" 2>/dev/null || true
  }
  rm -f "$tmp" 2>/dev/null || true
  while IFS='|' read -r _u _rest; do
    [ -n "$_u" ] && case "$_u" in \#*) ;; *) _ssh_pidlimit_set "$_u" "$npid" 2>/dev/null || true ;; esac
  done < "$DB"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ssh limit all -> $nip/$npid" >> "$LOG" 2>/dev/null || true
  echo -e "${GREEN}Semua limit di-set ${nip} IP / ${npid} PID${RESET}"
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

_ssh_session_count() {
  local target="$1" authlog="/var/log/auth.log"
  ps -eo pid,ppid,user,comm,args --no-headers 2>/dev/null | awk -v target="$target" -v authlog="$authlog" '
    BEGIN{ n=0 }
    $4=="sshd" && $3==target && $3!="root" { n++; next }
    ($4=="dropbear" || $5 ~ /dropbear/) && $2!=1 { dpids[$1]=1 }
    END{
      if(authlog != ""){
        q=sprintf("%c",39)
        rx="Password auth succeeded for " q target q " from"
        while((getline line < authlog)>0){
          if(line !~ /dropbear\[/) continue
          if(index(line, "Password auth succeeded for")==0) continue
          p=""; s=""
          if(match(line, /dropbear\[[0-9]+\]/)) p=substr(line, RSTART+9, RLENGTH-10)
          if(match(line, rx)) s=target
          if(p!="" && s!="") owner[p]=s
        }
        close(authlog)
      }
      for(p in dpids) if(owner[p]==target) n++
      print n
    }'
}

do_check_login() {
  clear 2>/dev/null || true
  local brand
  brand=$(cat "$BASE/config/brand.txt" 2>/dev/null | head -1 | tr -d '\n')
  [ -z "$brand" ] && brand="SUNEK VPN"
  if declare -f draw_box >/dev/null 2>&1; then draw_box "$brand" 60; else echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"; center_in_box "$brand"; echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"; fi
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "SSH/DropBear User Login"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  printf "${BLUE}│${RESET} ${BOLD}%-22s %-16s %-16s${RESET} ${BLUE}│${RESET}\n" "Username" "Usage" "Total"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _ensure_db
  local total_online=0
  if [ ! -s "$DB" ]; then
    _menu_row "(no account)"
  else
    local user _pass _exp _limit _status
    while IFS='|' read -r user _pass _exp _limit _status; do
      [ -z "$user" ] && continue
      user=$(echo "$user" | tr -d '\r')
      local cnt usage_str total_str
      # Dropbear 2019 di build ini tidak turun hak (anak tetap root), jadi
      # ps -u <user> selalu kosong. Hitung sesi via PID anak dropbear yang
      # dipetakan ke username dari log auth (Password auth succeeded).
      cnt=$(_ssh_session_count "$user")
      [[ "$cnt" =~ ^[0-9]+$ ]] || cnt=0
      if [ "$cnt" -gt 0 ]; then
        usage_str="Online"
        total_str="${cnt} PID"
        total_online=$((total_online + 1))
      else
        usage_str="No Usage"
        total_str="0 PID"
      fi
      printf "${BLUE}│${RESET} %-22s %-16s %-16s ${BLUE}│${RESET}\n" "$user" "$usage_str" "$total_str"
    done < <(_list_users_raw)
  fi
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _menu_row "Total Account: $total_online user login"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo ""
  echo -ne "${GREY}Press Enter for Back to Manage${RESET}"; read -r _
}

# Hitung sesi SSH aktif milik <user>:
#  - Dropbear: PID anak dropbear (PPID != 1) yang di auth.log tercatat
#    "Password auth succeeded for '<user>'" (entri terbaru menang).
#  - OpenSSH: proses sshd milik user (jalur admin).
_ssh_session_count() {
  local target="$1" authlog="/var/log/auth.log"
  ps -eo pid,ppid,user,comm,args --no-headers 2>/dev/null | awk -v target="$target" -v authlog="$authlog" '
    BEGIN{ n=0 }
    $4=="sshd" && $3==target && $3!="root" { n++; next }
    ($4=="dropbear" || $5 ~ /dropbear/) && $2!=1 { dpids[$1]=1 }
    END{
      if(authlog != ""){
        q=sprintf("%c",39)
        rx="Password auth succeeded for " q target q " from"
        while((getline line < authlog)>0){
          if(line !~ /dropbear\[/) continue
          if(index(line, "Password auth succeeded for")==0) continue
          p=""; s=""
          if(match(line, /dropbear\[[0-9]+\]/)) p=substr(line, RSTART+9, RLENGTH-10)
          if(match(line, rx)) s=target
          if(p!="" && s!="") owner[p]=s
        }
        close(authlog)
      }
      for(p in dpids) if(owner[p]==target) n++
      print n
    }'
}

do_list() {
  clear 2>/dev/null || true
  _show_user_list_numbered
  echo ""
  echo -ne "${GREY}Press Enter for Back to Manage${RESET}"; read -r _
}


while true; do
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "SSH-Dropbear-OpenVPN"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  _menu_row "1.) Create"
  _menu_row "2.) Trial"
  _menu_row "3.) Delete"
  _menu_row "4.) Renew/Extend"
  _menu_row "5.) Modify Password"
  _menu_row "6.) Check Users Login"
  _menu_row "7.) List Users"
  _menu_row ""
  center_in_box "LOCK & UNLOCK"
  _menu_row "8.) Lock"
  _menu_row "9.) Unlock"
  _menu_row ""
  center_in_box "UTILITIES"
  _menu_row "10.) Check Config"
  _menu_row "11.) Recovery"
  _menu_row "12.) Edit Limit (IP/PID)"
  _menu_row "13.) Edit Limit (IP/PID) All"
  _menu_row "14.) Back to Menu"
  _menu_row "x.) Exit"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -ne "${VALUE}Select From Options [1-14 or x] : ${RESET}"
  read -r c || break
  case "$c" in
    1) do_create ;;
    2) do_trial ;;
    3) do_delete ;;
    4) do_renew ;;
    5) do_chpass ;;
    6) do_check_login ;;
    7) do_list ;;
    8) do_lock ;;
    9) do_unlock ;;
    10) do_check_config ;;
    11) do_recovery ;;
    12) do_edit_limit ;;
    13) do_edit_limit_all ;;
    14|b|B) break ;;
    x|X) exit 0 ;;
    *) echo -e "${YELLOW}Pilihan tidak valid${RESET}"; sleep 1 ;;
  esac
done
__EMBED_EOF__
chmod 755 "$ETC/menu/ssh.sh"
cat > "$ETC/menu/vmess.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel menu/vmess.sh - VMESS management (WS+gRPC+HTTPUpgrade, 60 kolom)
# shellcheck disable=SC1091,SC1090,SC2155,SC2034
MYTUNNEL_PREFIX="${MYTUNNEL_PREFIX:-}"
if [ -n "$MYTUNNEL_PREFIX" ]; then BASE="$MYTUNNEL_PREFIX/etc/mytunnel"; else BASE="/etc/mytunnel"; fi
for f in "$BASE/lib/colors.sh" "$BASE/lib/helpers.sh" "$BASE/lib/sysinfo.sh" "$BASE/lib/xray_helpers.sh" "$BASE/lib/proto_helpers.sh" "$BASE/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done
PROTO="vmess"
DB="$BASE/db/vmess.txt"
LOG="${MYTUNNEL_PREFIX:-}/var/log/mytunnel.log"
[ -n "$MYTUNNEL_PREFIX" ] && LOG="$MYTUNNEL_PREFIX/var/log/mytunnel.log"
XRAY_CFG="${MYTUNNEL_PREFIX:-}/usr/local/etc/xray/config.json"
[ -n "$MYTUNNEL_PREFIX" ] && XRAY_CFG="$MYTUNNEL_PREFIX/usr/local/etc/xray/config.json"
[ -z "$MYTUNNEL_PREFIX" ] && XRAY_CFG="/usr/local/etc/xray/config.json"

_ensure_db() { mkdir -p "$(dirname "$DB")" 2>/dev/null || true; [ -f "$DB" ] || touch "$DB" 2>/dev/null || true; chmod 600 "$DB" 2>/dev/null || true; }
_expiry_add_days() {
  local base_date="$1" add="$2"
  local base_s new_s
  base_s=$(date -d "$base_date" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$base_date" +%s 2>/dev/null || date +%s)
  new_s=$((base_s + add*86400))
  date -d "@$new_s" +%Y-%m-%d 2>/dev/null || date -r "$new_s" +%Y-%m-%d 2>/dev/null || echo "$base_date"
}
_today_str() { date +%Y-%m-%d 2>/dev/null; }
_days_left_calc() {
  local exp="$1"; local sec_exp sec_now
  sec_exp=$(date -d "$exp 23:59:59" +%s 2>/dev/null || date -d "$exp" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$exp" +%s 2>/dev/null || echo 0)
  sec_now=$(date +%s 2>/dev/null)
  local diff=$((sec_exp - sec_now))
  [ "$diff" -lt 0 ] && echo 0 && return
  echo $(( (diff + 86399) / 86400 ))
}
_list_users_raw() { _ensure_db; grep -v '^\s*$' "$DB" 2>/dev/null | grep -v '^#' || true; }
_show_user_list_numbered() {
  local i=1
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Daftar User VMESS"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  if [ ! -s "$DB" ]; then
    _menu_row "(belum ada user)"
  else
    local user exp limit quota status days
    while IFS='|' read -r user _id exp limit quota _used status; do
      [ -z "$user" ] && continue
      days=$(_days_left_calc "$exp")
      [ "$days" -lt 0 ] && days=0
      printf -v _inner "%2d) %-12s exp:%-10s %3sd q:%-3s lim:%-2s %-6s" "$i" "$user" "$exp" "$days" "${quota:-0}" "${limit:-0}" "$status"
      _menu_row "$_inner"
      i=$((i+1))
    done < <(_list_users_raw)
  fi
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
}
_pick_user_by_number() {
  local num="$1"
  _list_users_raw | sed -n "${num}p" | cut -d'|' -f1
}

do_create() {
  clear 2>/dev/null || true
  local brand
  brand=$(cat "$BASE/config/brand.txt" 2>/dev/null | head -1 | tr -d '\n')
  [ -z "$brand" ] && brand="SUNEK VPN"
  if declare -f draw_box >/dev/null 2>&1; then
    draw_box "$brand" 60
    draw_box "VMESS" 60
  else
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    center_in_box "$brand"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    center_in_box "VMESS"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  fi
  echo -e "${GREY}Don't use special characters and uppercase!${RESET}"
  echo -e "${GREY}Just input a number for- Quota Limit, Limit IP, Format GB${RESET}"
  echo -e "${GREY}0 for Unlimited${RESET}"
  echo -e "${GREY}0 for No Limit${RESET}"
  echo -e "${GREY}Press CTRL+C for CANCEL${RESET}"
  echo ""
  local user quota limit_ip days id
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Username"
    # guard EOF: stdin habis saat validasi username -> jangan `continue` (loop tak
    # berujung menghabiskan CPU & output). Batalkan pembuatan akun.
    read -r user || { echo -e "${RED}Dibatalkan${RESET}"; return 2; }
    user=$(echo "$user" | tr -d ' \n' | tr '[:upper:]' '[:lower:]')
    if [ -z "$user" ]; then echo -e "${RED}Username tidak boleh kosong${RESET}"; continue; fi
    if ! grep -qE '^[a-z0-9_]{3,16}$' <<< "$user" 2>/dev/null; then
      echo -e "${RED}Username hanya a-z0-9 3-16, tanpa spasi/simbol/huruf besar${RESET}"; continue
    fi
    if proto_exists "$PROTO" "$user" >/dev/null 2>&1; then echo -e "${RED}User sudah ada di $PROTO${RESET}"; continue; fi
    if ! validate_proto_user "$user" 2>/dev/null; then echo -e "${RED}Username tidak valid / system user${RESET}"; continue; fi
    break
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Quota Limit (GB)"
    read -r quota || { echo "0"; quota=0; break; }
    [ -z "$quota" ] && quota=0
    if [[ "$quota" =~ ^[0-9]+$ ]] && [ "$quota" -ge 0 ] && [ "$quota" -le 9999 ]; then break; fi
    echo -e "${RED}Quota harus angka 0-9999 (0=Unlimited)${RESET}"
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Limit (IP)"
    read -r limit_ip || { limit_ip=0; break; }
    [ -z "$limit_ip" ] && limit_ip=0
    if [[ "$limit_ip" =~ ^[0-9]+$ ]] && [ "$limit_ip" -ge 0 ] && [ "$limit_ip" -le 100 ]; then break; fi
    echo -e "${RED}Limit harus angka 0-100 (0=No Limit)${RESET}"
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Expired (days)"
    read -r days || { days=30; break; }
    [ -z "$days" ] && days=30
    if [[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -ge 1 ] && [ "$days" -le 3650 ]; then break; fi
    echo -e "${RED}Hari harus angka 1-3650${RESET}"
  done
  if [ "$PROTO" = "trojan" ]; then id=$(gen_password); else id=$(gen_uuid); fi
  if [ -z "$id" ]; then echo -e "${RED}Gagal generate ID${RESET}"; echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _; return 1; fi
  if proto_create "$PROTO" "$user" "$id" "$days" "$limit_ip" "$quota" 2>&1; then
    echo ""
    print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || true
    # notify Telegram admin
    if declare -f ah_notify_admin >/dev/null 2>&1; then
      _ntf=$(print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || echo "$PROTO $user dibuat")
      ah_notify_admin_mono "$_ntf" 2>/dev/null || true
    fi
  else
    echo -e "${RED}Gagal buat $user${RESET}"
  fi
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_create_custom() {
  clear 2>/dev/null || true
  local brand
  brand=$(cat "$BASE/config/brand.txt" 2>/dev/null | head -1 | tr -d '\n')
  [ -z "$brand" ] && brand="SUNEK VPN"
  if declare -f draw_box >/dev/null 2>&1; then draw_box "$brand" 60; draw_box "VMESS CUSTOM" 60; fi
  echo -e "${GREY}Don't use special characters and uppercase!${RESET}"
  echo -e "${GREY}Just input a number for- Quota Limit, Limit IP, Format GB${RESET}"
  echo -e "${GREY}0 for Unlimited / 0 for No Limit${RESET}"
  echo -e "${GREY}Press CTRL+C for CANCEL${RESET}"
  echo ""
  local user quota limit_ip days id
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Username"
    # guard EOF: stdin habis saat validasi username -> jangan `continue` (loop tak
    # berujung menghabiskan CPU & output). Batalkan pembuatan akun.
    read -r user || { echo -e "${RED}Dibatalkan${RESET}"; return 2; }
    user=$(echo "$user" | tr -d ' \n' | tr '[:upper:]' '[:lower:]')
    if [ -z "$user" ]; then echo -e "${RED}Username kosong${RESET}"; continue; fi
    if ! grep -qE '^[a-z0-9_]{3,16}$' <<< "$user" 2>/dev/null; then echo -e "${RED}Username a-z0-9 3-16${RESET}"; continue; fi
    if proto_exists "$PROTO" "$user" >/dev/null 2>&1; then echo -e "${RED}User sudah ada di $PROTO${RESET}"; continue; fi
    if ! validate_proto_user "$user" 2>/dev/null; then echo -e "${RED}Username tidak valid${RESET}"; continue; fi
    break
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "UUID"
    read -r id || { echo -e "${RED}Dibatalkan${RESET}"; return 2; }
    if [ -z "$id" ]; then echo -e "${RED}UUID tidak boleh kosong${RESET}"; continue; fi
    if ! validate_uuid "$id" 2>/dev/null; then echo -e "${RED}ID tidak valid (bebas diisi, tanpa spasi / | / kutip)${RESET}"; continue; fi
    break
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Quota Limit (GB)"
    read -r quota || { echo "0"; quota=0; break; }
    [ -z "$quota" ] && quota=0
    if [[ "$quota" =~ ^[0-9]+$ ]] && [ "$quota" -ge 0 ] && [ "$quota" -le 9999 ]; then break; fi
    echo -e "${RED}Quota harus angka 0-9999${RESET}"
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Limit (IP)"
    read -r limit_ip || { limit_ip=0; break; }
    [ -z "$limit_ip" ] && limit_ip=0
    if [[ "$limit_ip" =~ ^[0-9]+$ ]] && [ "$limit_ip" -ge 0 ] && [ "$limit_ip" -le 100 ]; then break; fi
    echo -e "${RED}Limit harus angka 0-100${RESET}"
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Expired (days)"
    read -r days || { days=30; break; }
    [ -z "$days" ] && days=30
    if [[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -ge 1 ] && [ "$days" -le 3650 ]; then break; fi
    echo -e "${RED}Hari harus angka 1-3650${RESET}"
  done
  if proto_create "$PROTO" "$user" "$id" "$days" "$limit_ip" "$quota" 2>&1; then
    echo ""
    print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || true
    # notify Telegram admin (custom create sebelumnya tidak mengirim notifikasi)
    if declare -f ah_notify_admin >/dev/null 2>&1; then
      _ntf=$(print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || echo "$PROTO $user dibuat")
      ah_notify_admin_mono "$_ntf" 2>/dev/null || true
    fi
  else
    echo -e "${RED}Gagal buat $user${RESET}"
  fi
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

_parse_duration_to_min() {
  local inp="$1" def="$2" v num suffix
  v=$(echo "$inp" | tr -d ' ' | tr '[:upper:]' '[:lower:]')
  [ -z "$v" ] && v="$def"
  suffix="${v: -1}"
  if [[ "$suffix" == "h" ]]; then num="${v%?}"; [[ "$num" =~ ^[0-9]+$ ]] || num="$def"; echo $((num*60))
  elif [[ "$suffix" == "m" ]]; then num="${v%?}"; [[ "$num" =~ ^[0-9]+$ ]] || num="$def"; echo "$num"
  else [[ "$v" =~ ^[0-9]+$ ]] || v="$def"; echo "$v"; fi
}
do_trial() {
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Trial VMESS"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  local inp_dur trial_min trial_limit=0 trial_quota=0 days
  echo -ne "${CYAN}Durasi trial [60m, contoh 30m/2h, default 60m]: ${RESET}"; read -r inp_dur
  trial_min=$(_parse_duration_to_min "$inp_dur" 60)
  [[ "$trial_min" =~ ^[0-9]+$ ]] || trial_min=60
  [ "$trial_min" -lt 1 ] && trial_min=1
  [ "$trial_min" -gt 10080 ] && trial_min=10080
  days=$(( (trial_min + 1439) / 1440 ))
  [ "$days" -lt 1 ] && days=1
  local rnd user id
  rnd=$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | head -c 4)
  [ -z "$rnd" ] && rnd=$(date +%s | tail -c 5)
  user="trial${rnd}"
  user=$(echo "$user" | tr -dc 'a-z0-9' | head -c 10)
  [ -z "$user" ] && user="trial123"
  while proto_exists "$PROTO" "$user" >/dev/null 2>&1 || grep -q "^$user|" "$BASE/db/ssh.txt" 2>/dev/null; do
    rnd=$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | head -c 4); user="trial${rnd}"; user=$(echo "$user" | tr -dc 'a-z0-9' | head -c 10)
  done
  if [ "$PROTO" = "trojan" ]; then id=$(gen_password); else id=$(gen_uuid); fi
  if ! proto_create "$PROTO" "$user" "$id" "$days" "$trial_limit" "$trial_quota" 2>&1; then echo -e "${RED}Gagal buat trial${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 1; fi
  local _human; if [ "$trial_min" -ge 60 ] && [ $((trial_min % 60)) -eq 0 ]; then _human="$((trial_min/60)) jam"; else _human="${trial_min} menit"; fi
  echo -e "${GREEN}Trial dibuat $_human (exp ${days} hari, limit IP unlimited, bandwidth unlimited)${RESET}"
  print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || true
  if declare -f ah_notify_admin >/dev/null 2>&1; then
    _ntf=$(print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || echo "$PROTO trial $user")
    ah_notify_admin_mono "$_ntf" 2>/dev/null || true
  fi
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] trial $PROTO $user scheduled delete in ${trial_min}m (TEST simulasi)" >> "$LOG" 2>/dev/null || true
    echo "$(date -d "+${trial_min} minutes" +%s 2>/dev/null || echo 0) $user $PROTO" >> "$BASE/db/.trial_schedule" 2>/dev/null || true
  else
    if command -v at >/dev/null 2>&1; then
      echo "bash $BASE/cron/autoexpire_xray.sh; xray_del_client $PROTO $user 2>/dev/null; sed -i '/^$user|/d' $DB 2>/dev/null" | at now + "${trial_min}" minutes 2>/dev/null || true
    else
      echo "$(date -d "+${trial_min} minutes" +%s 2>/dev/null || echo 0) $user $PROTO" >> "$BASE/db/.trial_schedule" 2>/dev/null || true
    fi
  fi
  echo -e "${YELLOW}Akan dihapus otomatis $_human${RESET}"
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_delete() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor hapus (0 batal): ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Input angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${YELLOW}Hapus $user ? [y/N]: ${RESET}"
  read -r yn; case "$yn" in y|Y|yes|YES) ;; *) return 0;; esac
  proto_delete "$PROTO" "$user" 2>&1
  if declare -f ah_notify_admin >/dev/null 2>&1; then
    _ntf="🗑 $PROTO deleted: $user"
    ah_notify_admin "$_ntf" 2>/dev/null || true
  fi
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_renew() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor renew: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Tambah hari: ${RESET}"
  read -r add
  [[ "$add" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local new_exp
  new_exp=$(proto_renew "$PROTO" "$user" "$add" 2>&1 | tail -1)
  if [ -n "$new_exp" ]; then echo -e "${GREEN}Renew $user -> $new_exp (+$add hari)${RESET}"; else echo -e "${RED}Gagal renew${RESET}"; fi
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_modify() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor ganti UUID: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}UUID baru: ${RESET}"
  read -r nid
  [ -z "$nid" ] && { echo -e "${RED}UUID kosong${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  if ! validate_uuid "$nid" 2>/dev/null; then echo -e "${RED}ID tidak valid${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; fi
  proto_set_id "$PROTO" "$user" "$nid" 2>&1
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

# _xray_online_cnt/_xray_online_ips TIDAK didefinisikan di sini: versi tunggal ada
# di lib/xray_helpers.sh (Stats API + fallback ekor access.log). Duplikat lokal
# dulu menimpa versi lib dan menghitung IP dari 5000 baris log tanpa filter window.
do_list() {
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "List Users VMESS"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  printf -v _inner "%2s %-10s %-10s %3s %3s %3s %3s %-6s" "No" "User" "Expiry" "Sisa" "Lim" "Q" "On" "Status"
  center_in_box "$_inner"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  if [ ! -s "$DB" ]; then
    _menu_row "(kosong)"
  else
    local user exp limit quota status days cnt i=1
    while IFS='|' read -r user _id exp limit quota _used status; do
      [ -z "$user" ] && continue
      days=$(_days_left_calc "$exp")
      [ "$days" -lt 0 ] && days=0
      cnt=$(_xray_online_cnt "$user" 2>/dev/null); [[ "$cnt" =~ ^[0-9]+$ ]] || cnt=0
      printf -v _inner "%2d %-10s %-10s %3sd %3s %3s %3s %-6s" "$i" "$user" "$exp" "$days" "${limit:-0}" "${quota:-0}" "$cnt" "$status"
      _menu_row "$_inner"
      i=$((i+1))
    done < <(_list_users_raw)
  fi
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e "${GREY}Lim=Limit IP, Q=Quota GB, On=IP online (Stats API/access.log, ${ONLINE_WINDOW}s)${RESET}"
  echo -e "${GREY}Pilih nomor untuk detail (0 kembali):${RESET}"
  echo -ne "${CYAN}Nomor: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local _u
  _u=$(_pick_user_by_number "$num")
  [ -z "$_u" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  clear 2>/dev/null || true
  local _ips; _ips=$(_xray_online_ips "$_u" 2>/dev/null)
  [ -n "$_ips" ] && echo -e "${CYAN}IP login: ${RESET}$_ips"
  print_proto_account_info "$PROTO" "$_u" 2>/dev/null || gen_links "$PROTO" "$_u" 2>/dev/null || echo "User tidak ada"
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_lock() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor lock: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  proto_lock "$PROTO" "$user" 2>&1
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_unlock() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor unlock: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  proto_unlock "$PROTO" "$user" 2>&1
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_check_config() {
  clear 2>/dev/null || true
  printf "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}\n"
  center_in_box "Check Config VMESS (pilih akun)"
  printf "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}\n"
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor cek (0 batal): ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Input angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local user; user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  clear 2>/dev/null || true
  local _out
  _out=$(print_proto_account_info "$PROTO" "$user" 2>&1) || _out=$(gen_links "$PROTO" "$user" 2>&1) || _out="Gagal tampil $user"
  echo "$_out"
  echo ""
  if declare -f ah_notify_admin >/dev/null 2>&1; then
    ah_notify_admin_mono "$_out" 2>/dev/null || true
    echo -e "${GREEN}Detail terkirim ke bot ✓${RESET}"
  fi
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_recovery() {
  clear 2>/dev/null || true
  printf "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}\n"
  center_in_box "Recovery VMESS (Expired)"
  printf "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}\n"
  local exp_db="$BASE/db/${PROTO}_expired.txt"
  if [ ! -f "$exp_db" ] || [ ! -s "$exp_db" ]; then
    echo -e "${DIM}(tidak ada akun expired — akun expired otomatis pindah kesini jam 00:00)${RESET}"
    echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _; return 0
  fi
  echo -e "${CYAN}Akun expired:${RESET}"
  local i=1
  while IFS='|' read -r user id exp limit quota used status; do
    [ -z "$user" ] && continue
    printf " %2d) %-12s exp:%-10s lim:%-3s q:%-4s [%s]\n" "$i" "$user" "$exp" "${limit:-0}" "${quota:-0}" "${status:-active}"
    i=$((i+1))
  done < "$exp_db"
  echo ""
  echo -ne "${CYAN}Pilih nomor recovery (0 batal): ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Input angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local line; line=$(sed -n "${num}p" "$exp_db" 2>/dev/null)
  [ -z "$line" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user id exp limit quota used status
  IFS='|' read -r user id exp limit quota used status <<< "$line"
  [ -z "$user" ] && { echo -e "${RED}Data rusak${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  if grep -q "^${user}|" "$DB" 2>/dev/null; then
    echo -e "${YELLOW}$user sudah ada di DB aktif — hapus dari expired saja${RESET}"
    local _tmp; _tmp=$(mktemp); grep -v "^${user}|" "$exp_db" > "$_tmp" 2>/dev/null || true; cat "$_tmp" > "$exp_db" 2>/dev/null; chmod 600 "$exp_db" 2>/dev/null || true; rm -f "$_tmp" 2>/dev/null || true
    echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0
  fi
  echo -ne "${CYAN}Hari aktif baru [30]: ${RESET}"
  read -r add; [ -z "$add" ] && add=30
  [[ "$add" =~ ^[0-9]+$ ]] || { echo -e "${RED}Harus angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$add" -lt 1 ] && add=1; [ "$add" -gt 3650 ] && add=3650
  local today new_exp
  today=$(date +%Y-%m-%d 2>/dev/null)
  if declare -f _expiry_add_days >/dev/null 2>&1; then new_exp=$(_expiry_add_days "$today" "$add"); else new_exp=$(date -d "+${add} days" +%Y-%m-%d 2>/dev/null || date -v+${add}d +%Y-%m-%d 2>/dev/null || echo "2099-01-01"); fi
  if [ "$PROTO" = "trojan" ]; then
    [ -z "$id" ] && id=$(gen_password 2>/dev/null || openssl rand -base64 12 | tr -dc 'a-zA-Z0-9' | head -c 12)
  else
    if ! validate_uuid "$id" 2>/dev/null; then echo -e "${RED}UUID rusak, generate baru${RESET}"; id=$(gen_uuid 2>/dev/null || cat /proc/sys/kernel/random/uuid 2>/dev/null); fi
  fi
  echo -e "${DIM}Aktifkan $user -> $new_exp (+$add hari) ...${RESET}"
  used=0
  if ! xray_add_client "$PROTO" "$id" "$user" 2>&1 | head -n 3; then
    echo -e "${RED}Gagal xray_add_client${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0
  fi
  xray_reload 2>/dev/null || true
  local nline="${user}|${id}|${new_exp}|${limit:-0}|${quota:-0}|0|active"
  local db_lock; db_lock=$(_proto_lockfile "$PROTO" 2>/dev/null || echo "$BASE/db/.${PROTO}.lock")
  local _tmp2; _tmp2=$(mktemp)
  (
    flock -x 200
    echo "$nline" >> "$DB" 2>/dev/null
    chmod 600 "$DB" 2>/dev/null || true
  ) 200>"$db_lock" 2>/dev/null || { echo "$nline" >> "$DB" 2>/dev/null; chmod 600 "$DB" 2>/dev/null || true; }
  rm -f "$_tmp2" 2>/dev/null || true
  local _tmp3; _tmp3=$(mktemp); grep -v "^${user}|" "$exp_db" > "$_tmp3" 2>/dev/null || true; cat "$_tmp3" > "$exp_db" 2>/dev/null; chmod 600 "$exp_db" 2>/dev/null || true; rm -f "$_tmp3" 2>/dev/null || true
  echo -e "${GREEN}Recovery OK: $user -> $new_exp${RESET}"
  local _out; _out=$(print_proto_account_info "$PROTO" "$user" 2>&1) || _out=$(gen_links "$PROTO" "$user" 2>&1) || _out="Akun $user dipulihkan exp $new_exp"
  echo "$_out"
  if declare -f ah_notify_admin >/dev/null 2>&1; then ah_notify_admin "$_out" 2>/dev/null || true; echo -e "${GREEN}Terkirim ke bot ✓${RESET}"; fi
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $PROTO recovery $user $exp -> $new_exp" >> "$LOG" 2>/dev/null || true
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_check_login() {
  clear 2>/dev/null || true
  local brand
  brand=$(cat "$BASE/config/brand.txt" 2>/dev/null | head -1 | tr -d '\n')
  [ -z "$brand" ] && brand="SUNEK VPN"
  if declare -f draw_box >/dev/null 2>&1; then draw_box "$brand" 60; else echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"; center_in_box "$brand"; echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"; fi
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "VMESS User Login"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  printf "${BLUE}│${RESET} ${BOLD}%-18s %-12s %-7s %-7s %-8s${RESET} ${BLUE}│${RESET}\n" "Username" "Usage" "Total" "Online" "Log"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _ensure_db
  local total
  total=$(grep -v '^\s*$' "$DB" 2>/dev/null | grep -v '^#' | wc -l | tr -d ' ')
  [ -z "$total" ] && total=0
  if [ "$total" -eq 0 ] 2>/dev/null; then
    _menu_row "(no account)"
  else
    local user _id _exp _limit _quota _used _status
    while IFS='|' read -r user _id _exp _limit _quota _used _status; do
      [ -z "$user" ] && continue
      user=$(echo "$user" | tr -d '\r')
      local email usage_h total_h online_h log_c
      email=$(_xray_email "$user" "vmess")
      usage_h=$(_xray_quota_used "$email" 2>/dev/null)
      if [ -n "$_limit" ] && [ "$_limit" -gt 0 ] 2>/dev/null; then total_h="${_limit} IP"; else total_h="0 IP"; fi
      online_h=$(_xray_online_cnt "$email" 2>/dev/null)
      [[ "$online_h" =~ ^[0-9]+$ ]] || online_h=0
      log_c=$(_xray_log_count "$email" 2>/dev/null)
      [[ "$log_c" =~ ^[0-9]+$ ]] || log_c=0
      printf "${BLUE}│${RESET} %-18s %-12s %-7s %-7s %-8s ${BLUE}│${RESET}\n" "$user" "$usage_h" "$total_h" "$online_h" "$log_c"
    done < <(_list_users_raw)
  fi
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _menu_row "Total Account: $total users login"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e "${GREY}Usage=quota · Total=limit IP · Online=sesi aktif sekarang · Log=baris access.log${RESET}"
  echo ""
  echo -ne "${GREY}Press Enter for Back to Manage${RESET}"; read -r _
}


while true; do
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "VMESS"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  _menu_row "1.) Create"
  _menu_row "2.) Create [Custom UUID]"
  _menu_row "3.) Trial"
  _menu_row "4.) Delete"
  _menu_row "5.) Renew/Extend"
  _menu_row "6.) Modify UUID"
  _menu_row "7.) Check Users Login"
  _menu_row "8.) List Users"
  _menu_row ""
  center_in_box "LOCK & UNLOCK"
  _menu_row "9.) Lock"
  _menu_row "10.) Unlock"
  _menu_row ""
  center_in_box "UTILITIES"
  _menu_row "11.) Check Config"
  _menu_row "12.) Recovery"
  _menu_row "13.) Edit Limit IP"
  _menu_row "14.) Edit Limit IP All"
  _menu_row "15.) Edit Limit Bandwidth"
  _menu_row "16.) Edit Limit All Bandwidth"
  _menu_row "17.) Back to Menu"
  _menu_row "x.) Exit"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -ne "${VALUE}Select From Options : ${RESET}"
  read -r c || break
  case "$c" in
    1) do_create ;;
    2) do_create_custom ;;
    3) do_trial ;;
    4) do_delete ;;
    5) do_renew ;;
    6) do_modify ;;
    7) do_check_login ;;
    8) do_list ;;
    9) do_lock ;;
    10) do_unlock ;;
    11) do_check_config ;;
    12) do_recovery ;;
    13) proto_edit_limit_ip ;;
    14) proto_edit_limit_ip_all ;;
    15) proto_edit_limit_bw ;;
    16) proto_edit_limit_bw_all ;;
    17|b|B) break ;;
    x|X) exit 0 ;;
    *) echo -e "${YELLOW}Pilihan tidak valid${RESET}"; sleep 1 ;;
  esac
done
__EMBED_EOF__
chmod 755 "$ETC/menu/vmess.sh"
cat > "$ETC/menu/vless.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel menu/vless.sh - VLESS management (WS+gRPC+HTTPUpgrade, 60 kolom)
# shellcheck disable=SC1091,SC1090,SC2155,SC2034
MYTUNNEL_PREFIX="${MYTUNNEL_PREFIX:-}"
if [ -n "$MYTUNNEL_PREFIX" ]; then BASE="$MYTUNNEL_PREFIX/etc/mytunnel"; else BASE="/etc/mytunnel"; fi
for f in "$BASE/lib/colors.sh" "$BASE/lib/helpers.sh" "$BASE/lib/sysinfo.sh" "$BASE/lib/xray_helpers.sh" "$BASE/lib/proto_helpers.sh" "$BASE/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done
PROTO="vless"
DB="$BASE/db/vless.txt"
LOG="${MYTUNNEL_PREFIX:-}/var/log/mytunnel.log"
[ -n "$MYTUNNEL_PREFIX" ] && LOG="$MYTUNNEL_PREFIX/var/log/mytunnel.log"
XRAY_CFG="${MYTUNNEL_PREFIX:-}/usr/local/etc/xray/config.json"
[ -n "$MYTUNNEL_PREFIX" ] && XRAY_CFG="$MYTUNNEL_PREFIX/usr/local/etc/xray/config.json"
[ -z "$MYTUNNEL_PREFIX" ] && XRAY_CFG="/usr/local/etc/xray/config.json"

_ensure_db() { mkdir -p "$(dirname "$DB")" 2>/dev/null || true; [ -f "$DB" ] || touch "$DB" 2>/dev/null || true; chmod 600 "$DB" 2>/dev/null || true; }
_expiry_add_days() {
  local base_date="$1" add="$2"
  local base_s new_s
  base_s=$(date -d "$base_date" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$base_date" +%s 2>/dev/null || date +%s)
  new_s=$((base_s + add*86400))
  date -d "@$new_s" +%Y-%m-%d 2>/dev/null || date -r "$new_s" +%Y-%m-%d 2>/dev/null || echo "$base_date"
}
_today_str() { date +%Y-%m-%d 2>/dev/null; }
_days_left_calc() {
  local exp="$1"; local sec_exp sec_now
  sec_exp=$(date -d "$exp 23:59:59" +%s 2>/dev/null || date -d "$exp" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$exp" +%s 2>/dev/null || echo 0)
  sec_now=$(date +%s 2>/dev/null)
  local diff=$((sec_exp - sec_now))
  [ "$diff" -lt 0 ] && echo 0 && return
  echo $(( (diff + 86399) / 86400 ))
}
_list_users_raw() { _ensure_db; grep -v '^\s*$' "$DB" 2>/dev/null | grep -v '^#' || true; }
_show_user_list_numbered() {
  local i=1
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Daftar User VLESS"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  if [ ! -s "$DB" ]; then
    _menu_row "(belum ada user)"
  else
    local user exp limit quota status days
    while IFS='|' read -r user _id exp limit quota _used status; do
      [ -z "$user" ] && continue
      days=$(_days_left_calc "$exp")
      [ "$days" -lt 0 ] && days=0
      printf -v _inner "%2d) %-12s exp:%-10s %3sd q:%-3s lim:%-2s %-6s" "$i" "$user" "$exp" "$days" "${quota:-0}" "${limit:-0}" "$status"
      _menu_row "$_inner"
      i=$((i+1))
    done < <(_list_users_raw)
  fi
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
}
_pick_user_by_number() {
  local num="$1"
  _list_users_raw | sed -n "${num}p" | cut -d'|' -f1
}

do_create() {
  clear 2>/dev/null || true
  local brand
  brand=$(cat "$BASE/config/brand.txt" 2>/dev/null | head -1 | tr -d '\n')
  [ -z "$brand" ] && brand="SUNEK VPN"
  if declare -f draw_box >/dev/null 2>&1; then
    draw_box "$brand" 60
    draw_box "VLESS" 60
  else
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    center_in_box "$brand"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    center_in_box "VLESS"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  fi
  echo -e "${GREY}Don't use special characters and uppercase!${RESET}"
  echo -e "${GREY}Just input a number for- Quota Limit, Limit IP, Format GB${RESET}"
  echo -e "${GREY}0 for Unlimited${RESET}"
  echo -e "${GREY}0 for No Limit${RESET}"
  echo -e "${GREY}Press CTRL+C for CANCEL${RESET}"
  echo ""
  local user quota limit_ip days id
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Username"
    # guard EOF: stdin habis saat validasi username -> jangan `continue` (loop tak
    # berujung menghabiskan CPU & output). Batalkan pembuatan akun.
    read -r user || { echo -e "${RED}Dibatalkan${RESET}"; return 2; }
    user=$(echo "$user" | tr -d ' \n' | tr '[:upper:]' '[:lower:]')
    if [ -z "$user" ]; then echo -e "${RED}Username tidak boleh kosong${RESET}"; continue; fi
    if ! grep -qE '^[a-z0-9_]{3,16}$' <<< "$user" 2>/dev/null; then
      echo -e "${RED}Username hanya a-z0-9 3-16, tanpa spasi/simbol/huruf besar${RESET}"; continue
    fi
    if proto_exists "$PROTO" "$user" >/dev/null 2>&1; then echo -e "${RED}User sudah ada di $PROTO${RESET}"; continue; fi
    if ! validate_proto_user "$user" 2>/dev/null; then echo -e "${RED}Username tidak valid / system user${RESET}"; continue; fi
    break
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Quota Limit (GB)"
    read -r quota || { echo "0"; quota=0; break; }
    [ -z "$quota" ] && quota=0
    if [[ "$quota" =~ ^[0-9]+$ ]] && [ "$quota" -ge 0 ] && [ "$quota" -le 9999 ]; then break; fi
    echo -e "${RED}Quota harus angka 0-9999 (0=Unlimited)${RESET}"
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Limit (IP)"
    read -r limit_ip || { limit_ip=0; break; }
    [ -z "$limit_ip" ] && limit_ip=0
    if [[ "$limit_ip" =~ ^[0-9]+$ ]] && [ "$limit_ip" -ge 0 ] && [ "$limit_ip" -le 100 ]; then break; fi
    echo -e "${RED}Limit harus angka 0-100 (0=No Limit)${RESET}"
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Expired (days)"
    read -r days || { days=30; break; }
    [ -z "$days" ] && days=30
    if [[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -ge 1 ] && [ "$days" -le 3650 ]; then break; fi
    echo -e "${RED}Hari harus angka 1-3650${RESET}"
  done
  if [ "$PROTO" = "trojan" ]; then id=$(gen_password); else id=$(gen_uuid); fi
  if [ -z "$id" ]; then echo -e "${RED}Gagal generate ID${RESET}"; echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _; return 1; fi
  if proto_create "$PROTO" "$user" "$id" "$days" "$limit_ip" "$quota" 2>&1; then
    echo ""
    print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || true
    # notify Telegram admin
    if declare -f ah_notify_admin >/dev/null 2>&1; then
      _ntf=$(print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || echo "$PROTO $user dibuat")
      ah_notify_admin_mono "$_ntf" 2>/dev/null || true
    fi
  else
    echo -e "${RED}Gagal buat $user${RESET}"
  fi
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_create_custom() {
  clear 2>/dev/null || true
  local brand
  brand=$(cat "$BASE/config/brand.txt" 2>/dev/null | head -1 | tr -d '\n')
  [ -z "$brand" ] && brand="SUNEK VPN"
  if declare -f draw_box >/dev/null 2>&1; then draw_box "$brand" 60; draw_box "VLESS CUSTOM" 60; fi
  echo -e "${GREY}Don't use special characters and uppercase!${RESET}"
  echo -e "${GREY}Just input a number for- Quota Limit, Limit IP, Format GB${RESET}"
  echo -e "${GREY}0 for Unlimited / 0 for No Limit${RESET}"
  echo -e "${GREY}Press CTRL+C for CANCEL${RESET}"
  echo ""
  local user quota limit_ip days id
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Username"
    # guard EOF: stdin habis saat validasi username -> jangan `continue` (loop tak
    # berujung menghabiskan CPU & output). Batalkan pembuatan akun.
    read -r user || { echo -e "${RED}Dibatalkan${RESET}"; return 2; }
    user=$(echo "$user" | tr -d ' \n' | tr '[:upper:]' '[:lower:]')
    if [ -z "$user" ]; then echo -e "${RED}Username kosong${RESET}"; continue; fi
    if ! grep -qE '^[a-z0-9_]{3,16}$' <<< "$user" 2>/dev/null; then echo -e "${RED}Username a-z0-9 3-16${RESET}"; continue; fi
    if proto_exists "$PROTO" "$user" >/dev/null 2>&1; then echo -e "${RED}User sudah ada di $PROTO${RESET}"; continue; fi
    if ! validate_proto_user "$user" 2>/dev/null; then echo -e "${RED}Username tidak valid${RESET}"; continue; fi
    break
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "UUID"
    read -r id || { echo -e "${RED}Dibatalkan${RESET}"; return 2; }
    if [ -z "$id" ]; then echo -e "${RED}UUID tidak boleh kosong${RESET}"; continue; fi
    if ! validate_uuid "$id" 2>/dev/null; then echo -e "${RED}ID tidak valid (bebas diisi, tanpa spasi / | / kutip)${RESET}"; continue; fi
    break
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Quota Limit (GB)"
    read -r quota || { echo "0"; quota=0; break; }
    [ -z "$quota" ] && quota=0
    if [[ "$quota" =~ ^[0-9]+$ ]] && [ "$quota" -ge 0 ] && [ "$quota" -le 9999 ]; then break; fi
    echo -e "${RED}Quota harus angka 0-9999${RESET}"
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Limit (IP)"
    read -r limit_ip || { limit_ip=0; break; }
    [ -z "$limit_ip" ] && limit_ip=0
    if [[ "$limit_ip" =~ ^[0-9]+$ ]] && [ "$limit_ip" -ge 0 ] && [ "$limit_ip" -le 100 ]; then break; fi
    echo -e "${RED}Limit harus angka 0-100${RESET}"
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Expired (days)"
    read -r days || { days=30; break; }
    [ -z "$days" ] && days=30
    if [[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -ge 1 ] && [ "$days" -le 3650 ]; then break; fi
    echo -e "${RED}Hari harus angka 1-3650${RESET}"
  done
  if proto_create "$PROTO" "$user" "$id" "$days" "$limit_ip" "$quota" 2>&1; then
    echo ""
    print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || true
    # notify Telegram admin (custom create sebelumnya tidak mengirim notifikasi)
    if declare -f ah_notify_admin >/dev/null 2>&1; then
      _ntf=$(print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || echo "$PROTO $user dibuat")
      ah_notify_admin_mono "$_ntf" 2>/dev/null || true
    fi
  else
    echo -e "${RED}Gagal buat $user${RESET}"
  fi
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

_parse_duration_to_min() {
  local inp="$1" def="$2" v num suffix
  v=$(echo "$inp" | tr -d ' ' | tr '[:upper:]' '[:lower:]')
  [ -z "$v" ] && v="$def"
  suffix="${v: -1}"
  if [[ "$suffix" == "h" ]]; then num="${v%?}"; [[ "$num" =~ ^[0-9]+$ ]] || num="$def"; echo $((num*60))
  elif [[ "$suffix" == "m" ]]; then num="${v%?}"; [[ "$num" =~ ^[0-9]+$ ]] || num="$def"; echo "$num"
  else [[ "$v" =~ ^[0-9]+$ ]] || v="$def"; echo "$v"; fi
}
do_trial() {
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Trial VLESS"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  local inp_dur trial_min trial_limit=0 trial_quota=0 days
  echo -ne "${CYAN}Durasi trial [60m, contoh 30m/2h, default 60m]: ${RESET}"; read -r inp_dur
  trial_min=$(_parse_duration_to_min "$inp_dur" 60)
  [[ "$trial_min" =~ ^[0-9]+$ ]] || trial_min=60
  [ "$trial_min" -lt 1 ] && trial_min=1
  [ "$trial_min" -gt 10080 ] && trial_min=10080
  days=$(( (trial_min + 1439) / 1440 ))
  [ "$days" -lt 1 ] && days=1
  local rnd user id
  rnd=$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | head -c 4)
  [ -z "$rnd" ] && rnd=$(date +%s | tail -c 5)
  user="trial${rnd}"
  user=$(echo "$user" | tr -dc 'a-z0-9' | head -c 10)
  [ -z "$user" ] && user="trial123"
  while proto_exists "$PROTO" "$user" >/dev/null 2>&1 || grep -q "^$user|" "$BASE/db/ssh.txt" 2>/dev/null; do
    rnd=$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | head -c 4); user="trial${rnd}"; user=$(echo "$user" | tr -dc 'a-z0-9' | head -c 10)
  done
  if [ "$PROTO" = "trojan" ]; then id=$(gen_password); else id=$(gen_uuid); fi
  if ! proto_create "$PROTO" "$user" "$id" "$days" "$trial_limit" "$trial_quota" 2>&1; then echo -e "${RED}Gagal buat trial${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 1; fi
  local _human; if [ "$trial_min" -ge 60 ] && [ $((trial_min % 60)) -eq 0 ]; then _human="$((trial_min/60)) jam"; else _human="${trial_min} menit"; fi
  echo -e "${GREEN}Trial dibuat $_human (exp ${days} hari, limit IP unlimited, bandwidth unlimited)${RESET}"
  print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || true
  if declare -f ah_notify_admin >/dev/null 2>&1; then
    _ntf=$(print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || echo "$PROTO trial $user")
    ah_notify_admin_mono "$_ntf" 2>/dev/null || true
  fi
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] trial $PROTO $user scheduled delete in ${trial_min}m (TEST simulasi)" >> "$LOG" 2>/dev/null || true
    echo "$(date -d "+${trial_min} minutes" +%s 2>/dev/null || echo 0) $user $PROTO" >> "$BASE/db/.trial_schedule" 2>/dev/null || true
  else
    if command -v at >/dev/null 2>&1; then
      echo "bash $BASE/cron/autoexpire_xray.sh; xray_del_client $PROTO $user 2>/dev/null; sed -i '/^$user|/d' $DB 2>/dev/null" | at now + "${trial_min}" minutes 2>/dev/null || true
    else
      echo "$(date -d "+${trial_min} minutes" +%s 2>/dev/null || echo 0) $user $PROTO" >> "$BASE/db/.trial_schedule" 2>/dev/null || true
    fi
  fi
  echo -e "${YELLOW}Akan dihapus otomatis $_human${RESET}"
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_delete() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor hapus (0 batal): ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Input angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${YELLOW}Hapus $user ? [y/N]: ${RESET}"
  read -r yn; case "$yn" in y|Y|yes|YES) ;; *) return 0;; esac
  proto_delete "$PROTO" "$user" 2>&1
  if declare -f ah_notify_admin >/dev/null 2>&1; then
    _ntf="🗑 $PROTO deleted: $user"
    ah_notify_admin "$_ntf" 2>/dev/null || true
  fi
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_renew() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor renew: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Tambah hari: ${RESET}"
  read -r add
  [[ "$add" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local new_exp
  new_exp=$(proto_renew "$PROTO" "$user" "$add" 2>&1 | tail -1)
  if [ -n "$new_exp" ]; then echo -e "${GREEN}Renew $user -> $new_exp (+$add hari)${RESET}"; else echo -e "${RED}Gagal renew${RESET}"; fi
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_modify() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor ganti UUID: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}UUID baru: ${RESET}"
  read -r nid
  [ -z "$nid" ] && { echo -e "${RED}UUID kosong${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  if ! validate_uuid "$nid" 2>/dev/null; then echo -e "${RED}ID tidak valid${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; fi
  proto_set_id "$PROTO" "$user" "$nid" 2>&1
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

# _xray_online_cnt/_xray_online_ips TIDAK didefinisikan di sini: versi tunggal ada
# di lib/xray_helpers.sh (Stats API + fallback ekor access.log). Duplikat lokal
# dulu menimpa versi lib dan menghitung IP dari 5000 baris log tanpa filter window.
do_list() {
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "List Users VLESS"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  printf -v _inner "%2s %-10s %-10s %3s %3s %3s %3s %-6s" "No" "User" "Expiry" "Sisa" "Lim" "Q" "On" "Status"
  center_in_box "$_inner"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  if [ ! -s "$DB" ]; then
    _menu_row "(kosong)"
  else
    local user exp limit quota status days cnt i=1
    while IFS='|' read -r user _id exp limit quota _used status; do
      [ -z "$user" ] && continue
      days=$(_days_left_calc "$exp")
      [ "$days" -lt 0 ] && days=0
      cnt=$(_xray_online_cnt "$user" 2>/dev/null); [[ "$cnt" =~ ^[0-9]+$ ]] || cnt=0
      printf -v _inner "%2d %-10s %-10s %3sd %3s %3s %3s %-6s" "$i" "$user" "$exp" "$days" "${limit:-0}" "${quota:-0}" "$cnt" "$status"
      _menu_row "$_inner"
      i=$((i+1))
    done < <(_list_users_raw)
  fi
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e "${GREY}Lim=Limit IP, Q=Quota GB, On=IP online (Stats API/access.log, ${ONLINE_WINDOW}s)${RESET}"
  echo -e "${GREY}Pilih nomor untuk detail (0 kembali):${RESET}"
  echo -ne "${CYAN}Nomor: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local _u
  _u=$(_pick_user_by_number "$num")
  [ -z "$_u" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  clear 2>/dev/null || true
  local _ips; _ips=$(_xray_online_ips "$_u" 2>/dev/null)
  [ -n "$_ips" ] && echo -e "${CYAN}IP login: ${RESET}$_ips"
  print_proto_account_info "$PROTO" "$_u" 2>/dev/null || gen_links "$PROTO" "$_u" 2>/dev/null || echo "User tidak ada"
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_lock() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor lock: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  proto_lock "$PROTO" "$user" 2>&1
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_unlock() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor unlock: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  proto_unlock "$PROTO" "$user" 2>&1
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_check_config() {
  clear 2>/dev/null || true
  printf "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}\n"
  center_in_box "Check Config VLESS (pilih akun)"
  printf "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}\n"
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor cek (0 batal): ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Input angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local user; user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  clear 2>/dev/null || true
  local _out
  _out=$(print_proto_account_info "$PROTO" "$user" 2>&1) || _out=$(gen_links "$PROTO" "$user" 2>&1) || _out="Gagal tampil $user"
  echo "$_out"
  echo ""
  if declare -f ah_notify_admin >/dev/null 2>&1; then
    ah_notify_admin_mono "$_out" 2>/dev/null || true
    echo -e "${GREEN}Detail terkirim ke bot ✓${RESET}"
  fi
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_recovery() {
  clear 2>/dev/null || true
  printf "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}\n"
  center_in_box "Recovery VLESS (Expired)"
  printf "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}\n"
  local exp_db="$BASE/db/${PROTO}_expired.txt"
  if [ ! -f "$exp_db" ] || [ ! -s "$exp_db" ]; then
    echo -e "${DIM}(tidak ada akun expired — akun expired otomatis pindah kesini jam 00:00)${RESET}"
    echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _; return 0
  fi
  echo -e "${CYAN}Akun expired:${RESET}"
  local i=1
  while IFS='|' read -r user id exp limit quota used status; do
    [ -z "$user" ] && continue
    printf " %2d) %-12s exp:%-10s lim:%-3s q:%-4s [%s]\n" "$i" "$user" "$exp" "${limit:-0}" "${quota:-0}" "${status:-active}"
    i=$((i+1))
  done < "$exp_db"
  echo ""
  echo -ne "${CYAN}Pilih nomor recovery (0 batal): ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Input angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local line; line=$(sed -n "${num}p" "$exp_db" 2>/dev/null)
  [ -z "$line" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user id exp limit quota used status
  IFS='|' read -r user id exp limit quota used status <<< "$line"
  [ -z "$user" ] && { echo -e "${RED}Data rusak${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  if grep -q "^${user}|" "$DB" 2>/dev/null; then
    echo -e "${YELLOW}$user sudah ada di DB aktif — hapus dari expired saja${RESET}"
    local _tmp; _tmp=$(mktemp); grep -v "^${user}|" "$exp_db" > "$_tmp" 2>/dev/null || true; cat "$_tmp" > "$exp_db" 2>/dev/null; chmod 600 "$exp_db" 2>/dev/null || true; rm -f "$_tmp" 2>/dev/null || true
    echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0
  fi
  echo -ne "${CYAN}Hari aktif baru [30]: ${RESET}"
  read -r add; [ -z "$add" ] && add=30
  [[ "$add" =~ ^[0-9]+$ ]] || { echo -e "${RED}Harus angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$add" -lt 1 ] && add=1; [ "$add" -gt 3650 ] && add=3650
  local today new_exp
  today=$(date +%Y-%m-%d 2>/dev/null)
  if declare -f _expiry_add_days >/dev/null 2>&1; then new_exp=$(_expiry_add_days "$today" "$add"); else new_exp=$(date -d "+${add} days" +%Y-%m-%d 2>/dev/null || date -v+${add}d +%Y-%m-%d 2>/dev/null || echo "2099-01-01"); fi
  if [ "$PROTO" = "trojan" ]; then
    [ -z "$id" ] && id=$(gen_password 2>/dev/null || openssl rand -base64 12 | tr -dc 'a-zA-Z0-9' | head -c 12)
  else
    if ! validate_uuid "$id" 2>/dev/null; then echo -e "${RED}UUID rusak, generate baru${RESET}"; id=$(gen_uuid 2>/dev/null || cat /proc/sys/kernel/random/uuid 2>/dev/null); fi
  fi
  echo -e "${DIM}Aktifkan $user -> $new_exp (+$add hari) ...${RESET}"
  used=0
  if ! xray_add_client "$PROTO" "$id" "$user" 2>&1 | head -n 3; then
    echo -e "${RED}Gagal xray_add_client${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0
  fi
  xray_reload 2>/dev/null || true
  local nline="${user}|${id}|${new_exp}|${limit:-0}|${quota:-0}|0|active"
  local db_lock; db_lock=$(_proto_lockfile "$PROTO" 2>/dev/null || echo "$BASE/db/.${PROTO}.lock")
  local _tmp2; _tmp2=$(mktemp)
  (
    flock -x 200
    echo "$nline" >> "$DB" 2>/dev/null
    chmod 600 "$DB" 2>/dev/null || true
  ) 200>"$db_lock" 2>/dev/null || { echo "$nline" >> "$DB" 2>/dev/null; chmod 600 "$DB" 2>/dev/null || true; }
  rm -f "$_tmp2" 2>/dev/null || true
  local _tmp3; _tmp3=$(mktemp); grep -v "^${user}|" "$exp_db" > "$_tmp3" 2>/dev/null || true; cat "$_tmp3" > "$exp_db" 2>/dev/null; chmod 600 "$exp_db" 2>/dev/null || true; rm -f "$_tmp3" 2>/dev/null || true
  echo -e "${GREEN}Recovery OK: $user -> $new_exp${RESET}"
  local _out; _out=$(print_proto_account_info "$PROTO" "$user" 2>&1) || _out=$(gen_links "$PROTO" "$user" 2>&1) || _out="Akun $user dipulihkan exp $new_exp"
  echo "$_out"
  if declare -f ah_notify_admin_mono >/dev/null 2>&1; then ah_notify_admin_mono "$_out" 2>/dev/null || true; echo -e "${GREEN}Terkirim ke bot ✓${RESET}"; fi
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $PROTO recovery $user $exp -> $new_exp" >> "$LOG" 2>/dev/null || true
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_check_login() {
  clear 2>/dev/null || true
  local brand
  brand=$(cat "$BASE/config/brand.txt" 2>/dev/null | head -1 | tr -d '\n')
  [ -z "$brand" ] && brand="SUNEK VPN"
  if declare -f draw_box >/dev/null 2>&1; then draw_box "$brand" 60; else echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"; center_in_box "$brand"; echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"; fi
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "VLESS User Login"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  printf "${BLUE}│${RESET} ${BOLD}%-18s %-12s %-7s %-7s %-8s${RESET} ${BLUE}│${RESET}\n" "Username" "Usage" "Total" "Online" "Log"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _ensure_db
  local total
  total=$(grep -v '^\s*$' "$DB" 2>/dev/null | grep -v '^#' | wc -l | tr -d ' ')
  [ -z "$total" ] && total=0
  if [ "$total" -eq 0 ] 2>/dev/null; then
    _menu_row "(no account)"
  else
    local user _id _exp _limit _quota _used _status
    while IFS='|' read -r user _id _exp _limit _quota _used _status; do
      [ -z "$user" ] && continue
      user=$(echo "$user" | tr -d '\r')
      local email usage_h total_h online_h log_c
      email=$(_xray_email "$user" "vless")
      usage_h=$(_xray_quota_used "$email" 2>/dev/null)
      if [ -n "$_limit" ] && [ "$_limit" -gt 0 ] 2>/dev/null; then total_h="${_limit} IP"; else total_h="0 IP"; fi
      online_h=$(_xray_online_cnt "$email" 2>/dev/null)
      [[ "$online_h" =~ ^[0-9]+$ ]] || online_h=0
      log_c=$(_xray_log_count "$email" 2>/dev/null)
      [[ "$log_c" =~ ^[0-9]+$ ]] || log_c=0
      printf "${BLUE}│${RESET} %-18s %-12s %-7s %-7s %-8s ${BLUE}│${RESET}\n" "$user" "$usage_h" "$total_h" "$online_h" "$log_c"
    done < <(_list_users_raw)
  fi
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _menu_row "Total Account: $total users login"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e "${GREY}Usage=quota · Total=limit IP · Online=sesi aktif sekarang · Log=baris access.log${RESET}"
  echo ""
  echo -ne "${GREY}Press Enter for Back to Manage${RESET}"; read -r _
}


while true; do
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "VLESS"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  _menu_row "1.) Create"
  _menu_row "2.) Create [Custom UUID]"
  _menu_row "3.) Trial"
  _menu_row "4.) Delete"
  _menu_row "5.) Renew/Extend"
  _menu_row "6.) Modify UUID"
  _menu_row "7.) Check Users Login"
  _menu_row "8.) List Users"
  _menu_row ""
  center_in_box "LOCK & UNLOCK"
  _menu_row "9.) Lock"
  _menu_row "10.) Unlock"
  _menu_row ""
  center_in_box "UTILITIES"
  _menu_row "11.) Check Config"
  _menu_row "12.) Recovery"
  _menu_row "13.) Edit Limit IP"
  _menu_row "14.) Edit Limit IP All"
  _menu_row "15.) Edit Limit Bandwidth"
  _menu_row "16.) Edit Limit All Bandwidth"
  _menu_row "17.) Back to Menu"
  _menu_row "x.) Exit"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -ne "${VALUE}Select From Options : ${RESET}"
  read -r c || break
  case "$c" in
    1) do_create ;;
    2) do_create_custom ;;
    3) do_trial ;;
    4) do_delete ;;
    5) do_renew ;;
    6) do_modify ;;
    7) do_check_login ;;
    8) do_list ;;
    9) do_lock ;;
    10) do_unlock ;;
    11) do_check_config ;;
    12) do_recovery ;;
    13) proto_edit_limit_ip ;;
    14) proto_edit_limit_ip_all ;;
    15) proto_edit_limit_bw ;;
    16) proto_edit_limit_bw_all ;;
    17|b|B) break ;;
    x|X) exit 0 ;;
    *) echo -e "${YELLOW}Pilihan tidak valid${RESET}"; sleep 1 ;;
  esac
done
__EMBED_EOF__
chmod 755 "$ETC/menu/vless.sh"
cat > "$ETC/menu/trojan.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel menu/trojan.sh - TROJAN management (WS+gRPC+HTTPUpgrade, 60 kolom)
# shellcheck disable=SC1091,SC1090,SC2155,SC2034
MYTUNNEL_PREFIX="${MYTUNNEL_PREFIX:-}"
if [ -n "$MYTUNNEL_PREFIX" ]; then BASE="$MYTUNNEL_PREFIX/etc/mytunnel"; else BASE="/etc/mytunnel"; fi
for f in "$BASE/lib/colors.sh" "$BASE/lib/helpers.sh" "$BASE/lib/sysinfo.sh" "$BASE/lib/xray_helpers.sh" "$BASE/lib/proto_helpers.sh" "$BASE/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done
PROTO="trojan"
DB="$BASE/db/trojan.txt"
LOG="${MYTUNNEL_PREFIX:-}/var/log/mytunnel.log"
[ -n "$MYTUNNEL_PREFIX" ] && LOG="$MYTUNNEL_PREFIX/var/log/mytunnel.log"
XRAY_CFG="${MYTUNNEL_PREFIX:-}/usr/local/etc/xray/config.json"
[ -n "$MYTUNNEL_PREFIX" ] && XRAY_CFG="$MYTUNNEL_PREFIX/usr/local/etc/xray/config.json"
[ -z "$MYTUNNEL_PREFIX" ] && XRAY_CFG="/usr/local/etc/xray/config.json"

_ensure_db() { mkdir -p "$(dirname "$DB")" 2>/dev/null || true; [ -f "$DB" ] || touch "$DB" 2>/dev/null || true; chmod 600 "$DB" 2>/dev/null || true; }
_expiry_add_days() {
  local base_date="$1" add="$2"
  local base_s new_s
  base_s=$(date -d "$base_date" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$base_date" +%s 2>/dev/null || date +%s)
  new_s=$((base_s + add*86400))
  date -d "@$new_s" +%Y-%m-%d 2>/dev/null || date -r "$new_s" +%Y-%m-%d 2>/dev/null || echo "$base_date"
}
_today_str() { date +%Y-%m-%d 2>/dev/null; }
_days_left_calc() {
  local exp="$1"; local sec_exp sec_now
  sec_exp=$(date -d "$exp 23:59:59" +%s 2>/dev/null || date -d "$exp" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$exp" +%s 2>/dev/null || echo 0)
  sec_now=$(date +%s 2>/dev/null)
  local diff=$((sec_exp - sec_now))
  [ "$diff" -lt 0 ] && echo 0 && return
  echo $(( (diff + 86399) / 86400 ))
}
_list_users_raw() { _ensure_db; grep -v '^\s*$' "$DB" 2>/dev/null | grep -v '^#' || true; }
_show_user_list_numbered() {
  local i=1
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Daftar User TROJAN"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  if [ ! -s "$DB" ]; then
    _menu_row "(belum ada user)"
  else
    local user exp limit quota status days
    while IFS='|' read -r user _id exp limit quota _used status; do
      [ -z "$user" ] && continue
      days=$(_days_left_calc "$exp")
      [ "$days" -lt 0 ] && days=0
      printf -v _inner "%2d) %-12s exp:%-10s %3sd q:%-3s lim:%-2s %-6s" "$i" "$user" "$exp" "$days" "${quota:-0}" "${limit:-0}" "$status"
      _menu_row "$_inner"
      i=$((i+1))
    done < <(_list_users_raw)
  fi
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
}
_pick_user_by_number() {
  local num="$1"
  _list_users_raw | sed -n "${num}p" | cut -d'|' -f1
}

do_create() {
  clear 2>/dev/null || true
  local brand
  brand=$(cat "$BASE/config/brand.txt" 2>/dev/null | head -1 | tr -d '\n')
  [ -z "$brand" ] && brand="SUNEK VPN"
  if declare -f draw_box >/dev/null 2>&1; then
    draw_box "$brand" 60
    draw_box "TROJAN" 60
  else
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    center_in_box "$brand"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    center_in_box "TROJAN"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  fi
  echo -e "${GREY}Don't use special characters and uppercase!${RESET}"
  echo -e "${GREY}Just input a number for- Quota Limit, Limit IP, Format GB${RESET}"
  echo -e "${GREY}0 for Unlimited${RESET}"
  echo -e "${GREY}0 for No Limit${RESET}"
  echo -e "${GREY}Press CTRL+C for CANCEL${RESET}"
  echo ""
  local user quota limit_ip days id
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Username"
    # guard EOF: stdin habis saat validasi username -> jangan `continue` (loop tak
    # berujung menghabiskan CPU & output). Batalkan pembuatan akun.
    read -r user || { echo -e "${RED}Dibatalkan${RESET}"; return 2; }
    user=$(echo "$user" | tr -d ' \n' | tr '[:upper:]' '[:lower:]')
    if [ -z "$user" ]; then echo -e "${RED}Username tidak boleh kosong${RESET}"; continue; fi
    if ! grep -qE '^[a-z0-9_]{3,16}$' <<< "$user" 2>/dev/null; then
      echo -e "${RED}Username hanya a-z0-9 3-16, tanpa spasi/simbol/huruf besar${RESET}"; continue
    fi
    if proto_exists "$PROTO" "$user" >/dev/null 2>&1; then echo -e "${RED}User sudah ada di $PROTO${RESET}"; continue; fi
    if ! validate_proto_user "$user" 2>/dev/null; then echo -e "${RED}Username tidak valid / system user${RESET}"; continue; fi
    break
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Quota Limit (GB)"
    read -r quota || { echo "0"; quota=0; break; }
    [ -z "$quota" ] && quota=0
    if [[ "$quota" =~ ^[0-9]+$ ]] && [ "$quota" -ge 0 ] && [ "$quota" -le 9999 ]; then break; fi
    echo -e "${RED}Quota harus angka 0-9999 (0=Unlimited)${RESET}"
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Limit (IP)"
    read -r limit_ip || { limit_ip=0; break; }
    [ -z "$limit_ip" ] && limit_ip=0
    if [[ "$limit_ip" =~ ^[0-9]+$ ]] && [ "$limit_ip" -ge 0 ] && [ "$limit_ip" -le 100 ]; then break; fi
    echo -e "${RED}Limit harus angka 0-100 (0=No Limit)${RESET}"
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Expired (days)"
    read -r days || { days=30; break; }
    [ -z "$days" ] && days=30
    if [[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -ge 1 ] && [ "$days" -le 3650 ]; then break; fi
    echo -e "${RED}Hari harus angka 1-3650${RESET}"
  done
  if [ "$PROTO" = "trojan" ]; then id=$(gen_password); else id=$(gen_uuid); fi
  if [ -z "$id" ]; then echo -e "${RED}Gagal generate ID${RESET}"; echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _; return 1; fi
  if proto_create "$PROTO" "$user" "$id" "$days" "$limit_ip" "$quota" 2>&1; then
    echo ""
    print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || true
    # notify Telegram admin
    if declare -f ah_notify_admin >/dev/null 2>&1; then
      _ntf=$(print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || echo "$PROTO $user dibuat")
      ah_notify_admin_mono "$_ntf" 2>/dev/null || true
    fi
  else
    echo -e "${RED}Gagal buat $user${RESET}"
  fi
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_create_custom() {
  clear 2>/dev/null || true
  local brand
  brand=$(cat "$BASE/config/brand.txt" 2>/dev/null | head -1 | tr -d '\n')
  [ -z "$brand" ] && brand="SUNEK VPN"
  if declare -f draw_box >/dev/null 2>&1; then draw_box "$brand" 60; draw_box "TROJAN CUSTOM" 60; fi
  echo -e "${GREY}Don't use special characters and uppercase!${RESET}"
  echo -e "${GREY}Just input a number for- Quota Limit, Limit IP, Format GB${RESET}"
  echo -e "${GREY}0 for Unlimited / 0 for No Limit${RESET}"
  echo -e "${GREY}Press CTRL+C for CANCEL${RESET}"
  echo ""
  local user quota limit_ip days id
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Username"
    # guard EOF: stdin habis saat validasi username -> jangan `continue` (loop tak
    # berujung menghabiskan CPU & output). Batalkan pembuatan akun.
    read -r user || { echo -e "${RED}Dibatalkan${RESET}"; return 2; }
    user=$(echo "$user" | tr -d ' \n' | tr '[:upper:]' '[:lower:]')
    if [ -z "$user" ]; then echo -e "${RED}Username kosong${RESET}"; continue; fi
    if ! grep -qE '^[a-z0-9_]{3,16}$' <<< "$user" 2>/dev/null; then echo -e "${RED}Username a-z0-9 3-16${RESET}"; continue; fi
    if proto_exists "$PROTO" "$user" >/dev/null 2>&1; then echo -e "${RED}User sudah ada di $PROTO${RESET}"; continue; fi
    if ! validate_proto_user "$user" 2>/dev/null; then echo -e "${RED}Username tidak valid${RESET}"; continue; fi
    break
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Password"
    read -r id || { echo -e "${RED}Dibatalkan${RESET}"; return 2; }
    if [ -z "$id" ]; then echo -e "${RED}Password tidak boleh kosong${RESET}"; continue; fi
    if [ "${#id}" -lt 4 ]; then echo -e "${RED}Password minimal 4 karakter${RESET}"; continue; fi
    break
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Quota Limit (GB)"
    read -r quota || { echo "0"; quota=0; break; }
    [ -z "$quota" ] && quota=0
    if [[ "$quota" =~ ^[0-9]+$ ]] && [ "$quota" -ge 0 ] && [ "$quota" -le 9999 ]; then break; fi
    echo -e "${RED}Quota harus angka 0-9999${RESET}"
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Limit (IP)"
    read -r limit_ip || { limit_ip=0; break; }
    [ -z "$limit_ip" ] && limit_ip=0
    if [[ "$limit_ip" =~ ^[0-9]+$ ]] && [ "$limit_ip" -ge 0 ] && [ "$limit_ip" -le 100 ]; then break; fi
    echo -e "${RED}Limit harus angka 0-100${RESET}"
  done
  while true; do
    printf "${CYAN}%-18s: ${RESET}" "Expired (days)"
    read -r days || { days=30; break; }
    [ -z "$days" ] && days=30
    if [[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -ge 1 ] && [ "$days" -le 3650 ]; then break; fi
    echo -e "${RED}Hari harus angka 1-3650${RESET}"
  done
  if proto_create "$PROTO" "$user" "$id" "$days" "$limit_ip" "$quota" 2>&1; then
    echo ""
    print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || true
    # notify Telegram admin (custom create sebelumnya tidak mengirim notifikasi)
    if declare -f ah_notify_admin >/dev/null 2>&1; then
      _ntf=$(print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || echo "$PROTO $user dibuat")
      ah_notify_admin_mono "$_ntf" 2>/dev/null || true
    fi
  else
    echo -e "${RED}Gagal buat $user${RESET}"
  fi
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

_parse_duration_to_min() {
  local inp="$1" def="$2" v num suffix
  v=$(echo "$inp" | tr -d ' ' | tr '[:upper:]' '[:lower:]')
  [ -z "$v" ] && v="$def"
  suffix="${v: -1}"
  if [[ "$suffix" == "h" ]]; then num="${v%?}"; [[ "$num" =~ ^[0-9]+$ ]] || num="$def"; echo $((num*60))
  elif [[ "$suffix" == "m" ]]; then num="${v%?}"; [[ "$num" =~ ^[0-9]+$ ]] || num="$def"; echo "$num"
  else [[ "$v" =~ ^[0-9]+$ ]] || v="$def"; echo "$v"; fi
}
do_trial() {
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Trial TROJAN"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  local inp_dur trial_min trial_limit=0 trial_quota=0 days
  echo -ne "${CYAN}Durasi trial [60m, contoh 30m/2h, default 60m]: ${RESET}"; read -r inp_dur
  trial_min=$(_parse_duration_to_min "$inp_dur" 60)
  [[ "$trial_min" =~ ^[0-9]+$ ]] || trial_min=60
  [ "$trial_min" -lt 1 ] && trial_min=1
  [ "$trial_min" -gt 10080 ] && trial_min=10080
  days=$(( (trial_min + 1439) / 1440 ))
  [ "$days" -lt 1 ] && days=1
  local rnd user id
  rnd=$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | head -c 4)
  [ -z "$rnd" ] && rnd=$(date +%s | tail -c 5)
  user="trial${rnd}"
  user=$(echo "$user" | tr -dc 'a-z0-9' | head -c 10)
  [ -z "$user" ] && user="trial123"
  while proto_exists "$PROTO" "$user" >/dev/null 2>&1 || grep -q "^$user|" "$BASE/db/ssh.txt" 2>/dev/null; do
    rnd=$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | head -c 4); user="trial${rnd}"; user=$(echo "$user" | tr -dc 'a-z0-9' | head -c 10)
  done
  if [ "$PROTO" = "trojan" ]; then id=$(gen_password); else id=$(gen_uuid); fi
  if ! proto_create "$PROTO" "$user" "$id" "$days" "$trial_limit" "$trial_quota" 2>&1; then echo -e "${RED}Gagal buat trial${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 1; fi
  local _human; if [ "$trial_min" -ge 60 ] && [ $((trial_min % 60)) -eq 0 ]; then _human="$((trial_min/60)) jam"; else _human="${trial_min} menit"; fi
  echo -e "${GREEN}Trial dibuat $_human (exp ${days} hari, limit IP unlimited, bandwidth unlimited)${RESET}"
  print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || true
  if declare -f ah_notify_admin >/dev/null 2>&1; then
    _ntf=$(print_proto_account_info "$PROTO" "$user" 2>/dev/null || gen_links "$PROTO" "$user" 2>/dev/null || echo "$PROTO trial $user")
    ah_notify_admin_mono "$_ntf" 2>/dev/null || true
  fi
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] trial $PROTO $user scheduled delete in ${trial_min}m (TEST simulasi)" >> "$LOG" 2>/dev/null || true
    echo "$(date -d "+${trial_min} minutes" +%s 2>/dev/null || echo 0) $user $PROTO" >> "$BASE/db/.trial_schedule" 2>/dev/null || true
  else
    if command -v at >/dev/null 2>&1; then
      echo "bash $BASE/cron/autoexpire_xray.sh; xray_del_client $PROTO $user 2>/dev/null; sed -i '/^$user|/d' $DB 2>/dev/null" | at now + "${trial_min}" minutes 2>/dev/null || true
    else
      echo "$(date -d "+${trial_min} minutes" +%s 2>/dev/null || echo 0) $user $PROTO" >> "$BASE/db/.trial_schedule" 2>/dev/null || true
    fi
  fi
  echo -e "${YELLOW}Akan dihapus otomatis $_human${RESET}"
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_delete() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor hapus (0 batal): ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Input angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${YELLOW}Hapus $user ? [y/N]: ${RESET}"
  read -r yn; case "$yn" in y|Y|yes|YES) ;; *) return 0;; esac
  proto_delete "$PROTO" "$user" 2>&1
  if declare -f ah_notify_admin >/dev/null 2>&1; then
    _ntf="🗑 $PROTO deleted: $user"
    ah_notify_admin "$_ntf" 2>/dev/null || true
  fi
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_renew() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor renew: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Tambah hari: ${RESET}"
  read -r add
  [[ "$add" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local new_exp
  new_exp=$(proto_renew "$PROTO" "$user" "$add" 2>&1 | tail -1)
  if [ -n "$new_exp" ]; then echo -e "${GREEN}Renew $user -> $new_exp (+$add hari)${RESET}"; else echo -e "${RED}Gagal renew${RESET}"; fi
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_modify() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor ganti password: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Password baru: ${RESET}"
  read -r npw
  [ -z "$npw" ] && { echo -e "${RED}Password kosong${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  proto_set_id "$PROTO" "$user" "$npw" 2>&1
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

# _xray_online_cnt/_xray_online_ips TIDAK didefinisikan di sini: versi tunggal ada
# di lib/xray_helpers.sh (Stats API + fallback ekor access.log). Duplikat lokal
# dulu menimpa versi lib dan menghitung IP dari 5000 baris log tanpa filter window.
do_list() {
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "List Users TROJAN"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  printf -v _inner "%2s %-10s %-10s %3s %3s %3s %3s %-6s" "No" "User" "Expiry" "Sisa" "Lim" "Q" "On" "Status"
  center_in_box "$_inner"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  if [ ! -s "$DB" ]; then
    _menu_row "(kosong)"
  else
    local user exp limit quota status days cnt i=1
    while IFS='|' read -r user _id exp limit quota _used status; do
      [ -z "$user" ] && continue
      days=$(_days_left_calc "$exp")
      [ "$days" -lt 0 ] && days=0
      cnt=$(_xray_online_cnt "$user" 2>/dev/null); [[ "$cnt" =~ ^[0-9]+$ ]] || cnt=0
      printf -v _inner "%2d %-10s %-10s %3sd %3s %3s %3s %-6s" "$i" "$user" "$exp" "$days" "${limit:-0}" "${quota:-0}" "$cnt" "$status"
      _menu_row "$_inner"
      i=$((i+1))
    done < <(_list_users_raw)
  fi
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e "${GREY}Lim=Limit IP, Q=Quota GB, On=IP online (Stats API/access.log, ${ONLINE_WINDOW}s)${RESET}"
  echo -e "${GREY}Pilih nomor untuk detail (0 kembali):${RESET}"
  echo -ne "${CYAN}Nomor: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local _u
  _u=$(_pick_user_by_number "$num")
  [ -z "$_u" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  clear 2>/dev/null || true
  local _ips; _ips=$(_xray_online_ips "$_u" 2>/dev/null)
  [ -n "$_ips" ] && echo -e "${CYAN}IP login: ${RESET}$_ips"
  print_proto_account_info "$PROTO" "$_u" 2>/dev/null || gen_links "$PROTO" "$_u" 2>/dev/null || echo "User tidak ada"
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_lock() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor lock: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  proto_lock "$PROTO" "$user" 2>&1
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_unlock() {
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor unlock: ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user
  user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  proto_unlock "$PROTO" "$user" 2>&1
  echo -ne "${GREY}Enter...${RESET}"; read -r _
}

do_check_config() {
  clear 2>/dev/null || true
  printf "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}\n"
  center_in_box "Check Config TROJAN (pilih akun)"
  printf "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}\n"
  _show_user_list_numbered
  [ ! -s "$DB" ] && { echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  echo -ne "${CYAN}Pilih nomor cek (0 batal): ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Input angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local user; user=$(_pick_user_by_number "$num")
  [ -z "$user" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  clear 2>/dev/null || true
  local _out
  _out=$(print_proto_account_info "$PROTO" "$user" 2>&1) || _out=$(gen_links "$PROTO" "$user" 2>&1) || _out="Gagal tampil $user"
  echo "$_out"
  echo ""
  if declare -f ah_notify_admin >/dev/null 2>&1; then
    ah_notify_admin_mono "$_out" 2>/dev/null || true
    echo -e "${GREEN}Detail terkirim ke bot ✓${RESET}"
  fi
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_recovery() {
  clear 2>/dev/null || true
  printf "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}\n"
  center_in_box "Recovery TROJAN (Expired)"
  printf "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}\n"
  local exp_db="$BASE/db/${PROTO}_expired.txt"
  if [ ! -f "$exp_db" ] || [ ! -s "$exp_db" ]; then
    echo -e "${DIM}(tidak ada akun expired — akun expired otomatis pindah kesini jam 00:00)${RESET}"
    echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _; return 0
  fi
  echo -e "${CYAN}Akun expired:${RESET}"
  local i=1
  while IFS='|' read -r user id exp limit quota used status; do
    [ -z "$user" ] && continue
    printf " %2d) %-12s exp:%-10s lim:%-3s q:%-4s [%s]\n" "$i" "$user" "$exp" "${limit:-0}" "${quota:-0}" "${status:-active}"
    i=$((i+1))
  done < "$exp_db"
  echo ""
  echo -ne "${CYAN}Pilih nomor recovery (0 batal): ${RESET}"
  read -r num
  [[ "$num" =~ ^[0-9]+$ ]] || { echo -e "${RED}Input angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$num" -eq 0 ] && return 0
  local line; line=$(sed -n "${num}p" "$exp_db" 2>/dev/null)
  [ -z "$line" ] && { echo -e "${RED}Nomor tidak ada${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  local user id exp limit quota used status
  IFS='|' read -r user id exp limit quota used status <<< "$line"
  [ -z "$user" ] && { echo -e "${RED}Data rusak${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  if grep -q "^${user}|" "$DB" 2>/dev/null; then
    echo -e "${YELLOW}$user sudah ada di DB aktif — hapus dari expired saja${RESET}"
    local _tmp; _tmp=$(mktemp); grep -v "^${user}|" "$exp_db" > "$_tmp" 2>/dev/null || true; cat "$_tmp" > "$exp_db" 2>/dev/null; chmod 600 "$exp_db" 2>/dev/null || true; rm -f "$_tmp" 2>/dev/null || true
    echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0
  fi
  echo -ne "${CYAN}Hari aktif baru [30]: ${RESET}"
  read -r add; [ -z "$add" ] && add=30
  [[ "$add" =~ ^[0-9]+$ ]] || { echo -e "${RED}Harus angka${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0; }
  [ "$add" -lt 1 ] && add=1; [ "$add" -gt 3650 ] && add=3650
  local today new_exp
  today=$(date +%Y-%m-%d 2>/dev/null)
  if declare -f _expiry_add_days >/dev/null 2>&1; then new_exp=$(_expiry_add_days "$today" "$add"); else new_exp=$(date -d "+${add} days" +%Y-%m-%d 2>/dev/null || date -v+${add}d +%Y-%m-%d 2>/dev/null || echo "2099-01-01"); fi
  if [ "$PROTO" = "trojan" ]; then
    [ -z "$id" ] && id=$(gen_password 2>/dev/null || openssl rand -base64 12 | tr -dc 'a-zA-Z0-9' | head -c 12)
  else
    if ! validate_uuid "$id" 2>/dev/null; then echo -e "${RED}UUID rusak, generate baru${RESET}"; id=$(gen_uuid 2>/dev/null || cat /proc/sys/kernel/random/uuid 2>/dev/null); fi
  fi
  echo -e "${DIM}Aktifkan $user -> $new_exp (+$add hari) ...${RESET}"
  used=0
  if ! xray_add_client "$PROTO" "$id" "$user" 2>&1 | head -n 3; then
    echo -e "${RED}Gagal xray_add_client${RESET}"; echo -ne "${GREY}Enter...${RESET}"; read -r _; return 0
  fi
  xray_reload 2>/dev/null || true
  local nline="${user}|${id}|${new_exp}|${limit:-0}|${quota:-0}|0|active"
  local db_lock; db_lock=$(_proto_lockfile "$PROTO" 2>/dev/null || echo "$BASE/db/.${PROTO}.lock")
  local _tmp2; _tmp2=$(mktemp)
  (
    flock -x 200
    echo "$nline" >> "$DB" 2>/dev/null
    chmod 600 "$DB" 2>/dev/null || true
  ) 200>"$db_lock" 2>/dev/null || { echo "$nline" >> "$DB" 2>/dev/null; chmod 600 "$DB" 2>/dev/null || true; }
  rm -f "$_tmp2" 2>/dev/null || true
  local _tmp3; _tmp3=$(mktemp); grep -v "^${user}|" "$exp_db" > "$_tmp3" 2>/dev/null || true; cat "$_tmp3" > "$exp_db" 2>/dev/null; chmod 600 "$exp_db" 2>/dev/null || true; rm -f "$_tmp3" 2>/dev/null || true
  echo -e "${GREEN}Recovery OK: $user -> $new_exp${RESET}"
  local _out; _out=$(print_proto_account_info "$PROTO" "$user" 2>&1) || _out=$(gen_links "$PROTO" "$user" 2>&1) || _out="Akun $user dipulihkan exp $new_exp"
  echo "$_out"
  if declare -f ah_notify_admin_mono >/dev/null 2>&1; then ah_notify_admin_mono "$_out" 2>/dev/null || true; echo -e "${GREEN}Terkirim ke bot ✓${RESET}"; fi
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $PROTO recovery $user $exp -> $new_exp" >> "$LOG" 2>/dev/null || true
  echo -ne "${GREY}Tekan Enter...${RESET}"; read -r _
}

do_check_login() {
  clear 2>/dev/null || true
  local brand
  brand=$(cat "$BASE/config/brand.txt" 2>/dev/null | head -1 | tr -d '\n')
  [ -z "$brand" ] && brand="SUNEK VPN"
  if declare -f draw_box >/dev/null 2>&1; then draw_box "$brand" 60; else echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"; center_in_box "$brand"; echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"; fi
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "TROJAN User Login"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  printf "${BLUE}│${RESET} ${BOLD}%-18s %-12s %-7s %-7s %-8s${RESET} ${BLUE}│${RESET}\n" "Username" "Usage" "Total" "Online" "Log"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _ensure_db
  local total
  total=$(grep -v '^\s*$' "$DB" 2>/dev/null | grep -v '^#' | wc -l | tr -d ' ')
  [ -z "$total" ] && total=0
  if [ "$total" -eq 0 ] 2>/dev/null; then
    _menu_row "(no account)"
  else
    local user _id _exp _limit _quota _used _status
    while IFS='|' read -r user _id _exp _limit _quota _used _status; do
      [ -z "$user" ] && continue
      user=$(echo "$user" | tr -d '\r')
      local email usage_h total_h online_h log_c
      email=$(_xray_email "$user" "trojan")
      usage_h=$(_xray_quota_used "$email" 2>/dev/null)
      if [ -n "$_limit" ] && [ "$_limit" -gt 0 ] 2>/dev/null; then total_h="${_limit} IP"; else total_h="0 IP"; fi
      online_h=$(_xray_online_cnt "$email" 2>/dev/null)
      [[ "$online_h" =~ ^[0-9]+$ ]] || online_h=0
      log_c=$(_xray_log_count "$email" 2>/dev/null)
      [[ "$log_c" =~ ^[0-9]+$ ]] || log_c=0
      printf "${BLUE}│${RESET} %-18s %-12s %-7s %-7s %-8s ${BLUE}│${RESET}\n" "$user" "$usage_h" "$total_h" "$online_h" "$log_c"
    done < <(_list_users_raw)
  fi
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _menu_row "Total Account: $total users login"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e "${GREY}Usage=quota · Total=limit IP · Online=sesi aktif sekarang · Log=baris access.log${RESET}"
  echo ""
  echo -ne "${GREY}Press Enter for Back to Manage${RESET}"; read -r _
}


while true; do
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "TROJAN"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  _menu_row "1.) Create"
  _menu_row "2.) Create [Custom Password]"
  _menu_row "3.) Trial"
  _menu_row "4.) Delete"
  _menu_row "5.) Renew/Extend"
  _menu_row "6.) Modify Password"
  _menu_row "7.) Check Users Login"
  _menu_row "8.) List Users"
  _menu_row ""
  center_in_box "LOCK & UNLOCK"
  _menu_row "9.) Lock"
  _menu_row "10.) Unlock"
  _menu_row ""
  center_in_box "UTILITIES"
  _menu_row "11.) Check Config"
  _menu_row "12.) Recovery"
  _menu_row "13.) Edit Limit IP"
  _menu_row "14.) Edit Limit IP All"
  _menu_row "15.) Edit Limit Bandwidth"
  _menu_row "16.) Edit Limit All Bandwidth"
  _menu_row "17.) Back to Menu"
  _menu_row "x.) Exit"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -ne "${VALUE}Select From Options : ${RESET}"
  read -r c || break
  case "$c" in
    1) do_create ;;
    2) do_create_custom ;;
    3) do_trial ;;
    4) do_delete ;;
    5) do_renew ;;
    6) do_modify ;;
    7) do_check_login ;;
    8) do_list ;;
    9) do_lock ;;
    10) do_unlock ;;
    11) do_check_config ;;
    12) do_recovery ;;
    13) proto_edit_limit_ip ;;
    14) proto_edit_limit_ip_all ;;
    15) proto_edit_limit_bw ;;
    16) proto_edit_limit_bw_all ;;
    17|b|B) break ;;
    x|X) exit 0 ;;
    *) echo -e "${YELLOW}Pilihan tidak valid${RESET}"; sleep 1 ;;
  esac
done
__EMBED_EOF__
chmod 755 "$ETC/menu/trojan.sh"
cat > "$ETC/menu/features.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel menu/features.sh - FEATURES (TAHAP 5+6, 60 kolom)
# shellcheck disable=SC1091,SC1090,SC2154
MYTUNNEL_PREFIX="${MYTUNNEL_PREFIX:-}"
if [ -n "$MYTUNNEL_PREFIX" ]; then BASE="$MYTUNNEL_PREFIX/etc/mytunnel"; else BASE="/etc/mytunnel"; fi
for f in "$BASE/lib/colors.sh" "$BASE/lib/helpers.sh" "$BASE/lib/features_helpers.sh" "$BASE/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

while true; do
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "FEATURES"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _menu_row " 1.) Check Bandwidth"
  _menu_row " 2.) Set Date Auto Reboot"
  _menu_row " 3.) Lock Time (Ban 1 Akun)"
  _menu_row " 4.) Speed VPS"
  _menu_row " 5.) Change Dropbear Version"
  _menu_row " 6.) Check All Service"
  _menu_row " 7.) Backup Configuration VPS"
  _menu_row " 8.) Restore Configuration VPS"
  _menu_row " 9.) Change Domain VPS"
  _menu_row "10.) Change Banner & Response"
  _menu_row "11.) Start/Stop Service"
  _menu_row "12.) Security SYN ETC"
  _menu_row "13.) Set Auto Update"
  _menu_row "14.) Information System"
  _menu_row "15.) Dropbear Version (legacy)"
  _menu_row "16.) Advanced (WARP, Routing, SlowDNS)"
  _menu_row "17.) Back to Menu"
  _menu_row " x.) Exit"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -ne "${BOLD}Select [1-17 or x]: ${RESET}"
  read -r c || break
  case "$c" in
    1) bash "$BASE/features/bandwidth.sh" 2>&1 || { echo -e "${YELLOW}Fitur bandwidth belum tersedia${RESET}"; pause; };;
    2) bash "$BASE/features/reboot.sh" 2>&1 || { echo -e "${YELLOW}Fitur reboot belum tersedia${RESET}"; pause; };;
    3) bash "$BASE/features/lock_time.sh" 2>&1 || { echo -e "${YELLOW}Fitur lock_time belum tersedia${RESET}"; pause; };;
    4) bash "$BASE/features/speedtest.sh" 2>&1 || { echo -e "${YELLOW}Fitur speedtest belum tersedia${RESET}"; pause; };;
    5) bash "$BASE/features/dropbear_version.sh" 2>&1 || { echo -e "${YELLOW}Fitur dropbear_version belum tersedia${RESET}"; pause; };;
    6) bash "$BASE/features/services.sh" 2>&1 || { echo -e "${YELLOW}Fitur services belum tersedia${RESET}"; pause; };;
    7) bash "$BASE/features/backup.sh" backup 2>&1 || { echo -e "${YELLOW}Fitur backup belum tersedia${RESET}"; pause; };;
    8) bash "$BASE/features/backup.sh" restore 2>&1 || { echo -e "${YELLOW}Fitur backup belum tersedia${RESET}"; pause; };;
    9) bash "$BASE/features/domain.sh" 2>&1 || { echo -e "${YELLOW}Fitur domain belum tersedia${RESET}"; pause; };;
    10) bash "$BASE/features/banner.sh" 2>&1 || { echo -e "${YELLOW}Fitur banner belum tersedia${RESET}"; pause; };;
    11) bash "$BASE/features/services.sh" menu 2>&1 || { echo -e "${YELLOW}Fitur services belum tersedia${RESET}"; pause; };;
    12) bash "$BASE/features/security.sh" 2>&1 || { echo -e "${YELLOW}Fitur security belum tersedia${RESET}"; pause; };;
    13) bash "$BASE/features/autoupdate.sh" 2>&1 || { echo -e "${YELLOW}Fitur autoupdate belum tersedia${RESET}"; pause; };;
    14) bash "$BASE/features/sysinfo_page.sh" 2>&1 || { echo -e "${YELLOW}Fitur sysinfo_page belum tersedia${RESET}"; pause; };;
    15) bash "$BASE/features/dropbear_version.sh" list 2>&1 || { echo -e "${YELLOW}Fitur dropbear_version belum tersedia${RESET}"; pause; };;
    16) bash "$BASE/menu/advanced.sh" 2>&1 || { echo -e "${YELLOW}Fitur advanced belum tersedia${RESET}"; pause; };;
    17|b|B) break;;
    x|X) exit 0;;
    *) echo -e "${RED}Pilihan tidak valid${RESET}"; sleep 1;;
  esac
done

__EMBED_EOF__
chmod 755 "$ETC/menu/features.sh"
cat > "$ETC/menu/bot.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel menu/bot.sh - SETUP BOT (no eval, quoted)
# shellcheck disable=SC1091,SC1090,SC2154
MYTUNNEL_PREFIX="${MYTUNNEL_PREFIX:-}"
if [ -n "$MYTUNNEL_PREFIX" ]; then BASE="$MYTUNNEL_PREFIX/etc/mytunnel"; else BASE="/etc/mytunnel"; fi
for f in "$BASE/lib/colors.sh" "$BASE/lib/helpers.sh" "$BASE/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done
CONF="$BASE/config/bot.conf"
SERVICE="mytunnel-bot"

bot_status(){
  if [ -f "$CONF" ]; then
    # shellcheck disable=SC1090
    . "$CONF" 2>/dev/null || true
    local tok="${BOT_TOKEN:-}"; local adm="${ADMIN_ID:-}"
    echo -e "Token : $(ah_mask_token "$tok")"
    echo -e "Admin : ${adm:-(-)}"
  else
    echo -e "Bot   : ${YELLOW}belum dikonfigurasi${RESET}"
  fi
  local st
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    if [ -f "$BASE/var/log/${SERVICE}.sim" ] || [ -f "$BASE/etc/systemd/system/${SERVICE}.service" ]; then st="ON (sim)"; else st="OFF"; fi
  else
    if systemctl is-active --quiet "$SERVICE" 2>/dev/null; then st="ON"; else st="OFF"; fi
  fi
  echo -e "Service $SERVICE : $st"
}

bot_test_send(){
  [ -f "$CONF" ] || { echo -e "${RED}Belum ada config bot${RESET}"; return 1; }
  # shellcheck disable=SC1090
  . "$CONF" 2>/dev/null || true
  [ -z "${BOT_TOKEN:-}" ] || [ -z "${ADMIN_ID:-}" ] && { echo -e "${RED}Token/Admin kosong${RESET}"; return 1; }
  echo -e "${CYAN}Kirim tes ke $ADMIN_ID ...${RESET}"
  local resp
  resp=$(curl -4 -fsS --max-time 15 "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d "chat_id=${ADMIN_ID}" --data-urlencode "text=✅ mytunnel bot aktif — $(date '+%Y-%m-%d %H:%M') " 2>&1 || true)
  if echo "$resp" | grep -q '"ok":true'; then echo -e "${GREEN}Terkirim ✓${RESET}"; ah_log "bot test ok to $ADMIN_ID"; else echo -e "${RED}Gagal:${RESET} $resp" | head -c 200; echo; fi
}

bot_set(){
  echo -e "${CYAN}=== SETUP BOT TELEGRAM ===${RESET}"
  echo -e "${DIM}Buat bot di @BotFather -> /newbot -> copy token${RESET}"
  echo -e "${DIM}Admin Chat ID: chat @userinfobot atau @getidsbot${RESET}"
  local tok adm
  echo -ne "Token bot: "
  read -r tok
  tok=$(echo "$tok" | tr -d ' \n')
  [ -z "$tok" ] && { echo -e "${YELLOW}Batal${RESET}"; return; }
  if ! ah_validate_bot_token "$tok"; then echo -e "${RED}Format token invalid (harus 123456:ABC...)${RESET}"; return 1; fi
  echo -ne "Admin Chat ID: "
  read -r adm
  adm=$(echo "$adm" | tr -d ' \n')
  [ -z "$adm" ] && { echo -e "${YELLOW}Batal${RESET}"; return; }
  if ! ah_validate_chat_id "$adm"; then echo -e "${RED}Chat ID harus angka (boleh -)${RESET}"; return 1; fi
  mkdir -p "$(dirname "$CONF")" 2>/dev/null || true
  # backup
  [ -f "$CONF" ] && cp -a "$CONF" "${CONF}.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
  cat > "$CONF" <<CFEOF
BOT_TOKEN="$tok"
ADMIN_ID="$adm"
CFEOF
  chmod 600 "$CONF" 2>/dev/null || true
  echo -e "${GREEN}Disimpan: $CONF (600) token $(ah_mask_token "$tok") admin $adm${RESET}"
  ah_log "bot config set admin $adm token $(ah_mask_token "$tok")"
  # config tersimpan = bot harus langsung hidup (penting setelah rebuild/restore)
  bot_enable >/dev/null 2>&1 || true
  echo -ne "Tes kirim sekarang? [y/N]: "
  local a; read -r a
  if [[ "$a" =~ ^[Yy]$ ]]; then bot_test_send; fi
}

bot_enable(){
  [ -f "$CONF" ] || { echo -e "${RED}Config belum ada, set dulu${RESET}"; return 1; }
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    mkdir -p "$BASE/etc/systemd/system" "$BASE/var/log" 2>/dev/null || true
    cat > "$BASE/etc/systemd/system/${SERVICE}.service" <<SVCEOF
[Unit]
Description=mytunnel Telegram Bot
After=network.target

[Service]
Type=simple
ExecStart=/bin/bash $BASE/bot/bot.sh
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
SVCEOF
    touch "$BASE/var/log/${SERVICE}.sim" 2>/dev/null || true
    echo -e "${GREEN}[TEST MODE] Service $SERVICE dibuat (sim)${RESET}"
    ah_log "bot enable (sim)"
    return 0
  fi
  cat > "/etc/systemd/system/${SERVICE}.service" <<SVCEOF2
[Unit]
Description=mytunnel Telegram Bot
After=network.target

[Service]
Type=simple
ExecStart=/bin/bash $BASE/bot/bot.sh
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
SVCEOF2
  chmod 644 "/etc/systemd/system/${SERVICE}.service" 2>/dev/null || true
  systemctl daemon-reload 2>/dev/null || true
  systemctl enable --now "$SERVICE" 2>/dev/null || systemctl restart "$SERVICE" 2>/dev/null || true
  echo -e "${GREEN}Service $SERVICE diaktifkan${RESET}"
  ah_log "bot enable"
}

bot_disable(){
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    rm -f "$BASE/var/log/${SERVICE}.sim" 2>/dev/null || true
    echo -e "${YELLOW}[TEST MODE] Service $SERVICE dimatikan (sim)${RESET}"
    ah_log "bot disable (sim)"
    return 0
  fi
  systemctl disable --now "$SERVICE" 2>/dev/null || systemctl stop "$SERVICE" 2>/dev/null || true
  echo -e "${YELLOW}Service $SERVICE dimatikan${RESET}"
  ah_log "bot disable"
}

bot_remove(){
  echo -ne "${YELLOW}Hapus config bot $CONF ? [y/N]: ${RESET}"
  local a; read -r a
  [[ "$a" =~ ^[Yy]$ ]] || { echo "Batal"; return; }
  bot_disable 2>/dev/null || true
  rm -f "$CONF" 2>/dev/null || true
  echo -e "${GREEN}Config dihapus${RESET}"
  ah_log "bot config removed"
}

while true; do
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "SETUP BOT TELEGRAM"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  bot_status | while IFS= read -r line; do _menu_row "$line"; done
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _menu_row "1.) Set Token & Admin ID"
  _menu_row "2.) Test Kirim Pesan"
  _menu_row "3.) Aktifkan / Start Bot"
  _menu_row "4.) Nonaktifkan / Stop Bot"
  _menu_row "5.) Hapus Config"
  _menu_row "6.) Lihat Log"
  _ne=$([ "$(sed -n 's/^NOTIFY_EXPIRED=//p' "$BASE/config/notify.conf" 2>/dev/null | head -1)" = off ] && echo OFF || echo ON)
  _nm=$([ "$(sed -n 's/^NOTIFY_MULTILOGIN=//p' "$BASE/config/notify.conf" 2>/dev/null | head -1)" = off ] && echo OFF || echo ON)
  _menu_row "7.) Notifikasi Expired      [$_ne]"
  _menu_row "8.) Notifikasi Multi Login  [$_nm]"
  _menu_row "9.) Test Notifikasi (expired + multi login)"
  _menu_row "0.) Back to Menu   x.) Exit"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -ne "${BOLD}Select [1-9, 0 or x]: ${RESET}"
  read -r c
  case "$c" in
    1) bot_set; pause;;
    2) bot_test_send; pause;;
    3) bot_enable; pause;;
    4) bot_disable; pause;;
    5) bot_remove; pause;;
    6) tail -n 30 "${MYTUNNEL_PREFIX:-}/var/log/mytunnel.log" 2>/dev/null | sed 's/^/  /'; echo ""; pause;;
    7) . "$BASE/lib/notify.sh" 2>/dev/null || true
       if declare -f ntf_toggle >/dev/null 2>&1; then ntf_toggle expired; else echo -e "${RED}lib/notify.sh tidak ada${RESET}"; fi
       pause;;
    8) . "$BASE/lib/notify.sh" 2>/dev/null || true
       if declare -f ntf_toggle >/dev/null 2>&1; then ntf_toggle multilogin; else echo -e "${RED}lib/notify.sh tidak ada${RESET}"; fi
       pause;;
    9) . "$BASE/lib/notify.sh" 2>/dev/null || true
       if declare -f ntf_test >/dev/null 2>&1; then ntf_test; echo -e "${GREEN}Contoh notifikasi dikirim ke bot (cek Telegram)${RESET}"; else echo -e "${RED}lib/notify.sh tidak ada${RESET}"; fi
       pause;;
    0|b|B|x|X) break;;
    *) echo -e "${RED}Pilihan tidak valid${RESET}"; sleep 1;;
  esac
done

__EMBED_EOF__
chmod 755 "$ETC/menu/bot.sh"
cat > "$ETC/menu/advanced.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel menu/advanced.sh - submenu WARP, Routing, SlowDNS
# shellcheck disable=SC1091,SC1090,SC2154
MYTUNNEL_PREFIX="${MYTUNNEL_PREFIX:-}"
if [ -n "$MYTUNNEL_PREFIX" ]; then BASE="$MYTUNNEL_PREFIX/etc/mytunnel"; else BASE="/etc/mytunnel"; fi
for f in "$BASE/lib/colors.sh" "$BASE/lib/helpers.sh" "$BASE/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

while true; do
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "ADVANCED (WARP, Routing, SlowDNS)"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  # status ringkas 60 kolom
  _warp="OFF"; _routing="0 rules"; _slowdns="OFF"
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    [ -x "$MYTUNNEL_PREFIX/usr/local/bin/wgcf" ] && _warp="ON(sim)" || _warp="OFF"
    [ -f "$MYTUNNEL_PREFIX/etc/mytunnel/config/slowdns.conf" ] && _slowdns="ON(sim)" || _slowdns="OFF"
  else
    [ -x "/usr/local/bin/wgcf" ] && _warp="ON" || _warp="OFF"
    [ -f "/etc/mytunnel/config/slowdns.conf" ] && _slowdns="ON" || _slowdns="OFF"
  fi
  if command -v jq >/dev/null 2>&1; then
    _cfg="${MYTUNNEL_PREFIX:-}/usr/local/etc/xray/config.json"
    [ -z "$MYTUNNEL_PREFIX" ] && _cfg="/usr/local/etc/xray/config.json"
    [ -f "$_cfg" ] && _routing="$(jq '.routing.rules | length' "$_cfg" 2>/dev/null) rules" || _routing="-"
  fi
  printf "${BLUE}│${RESET} WARP: %-10s Routing: %-12s SlowDNS: %-9s${BLUE}│${RESET}\n" "$_warp" "$_routing" "$_slowdns"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _menu_row "1.) WARP Cloudflare"
  _menu_row "2.) Routing Xray"
  _menu_row "3.) SlowDNS"
  _menu_row "4.) Layanan SSH Tambahan (Squid/UDPGW/OHP)"
  _menu_row "5.) Back to Features"
  _menu_row "x.) Exit"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -ne "${BOLD}Select [1-5 or x]: ${RESET}"
  read -r c || break
  case "$c" in
    1) bash "$BASE/advanced/warp.sh" 2>&1 || echo -e "${YELLOW}warp belum tersedia${RESET}"; pause;;
    2) bash "$BASE/advanced/routing.sh" 2>&1 || echo -e "${YELLOW}routing belum tersedia${RESET}"; pause;;
    3) bash "$BASE/advanced/slowdns.sh" 2>&1 || echo -e "${YELLOW}slowdns belum tersedia${RESET}"; pause;;
    4) bash "$BASE/advanced/ssh_extra.sh" 2>&1 || echo -e "${YELLOW}ssh_extra belum tersedia${RESET}"; pause;;
    5|b|B) break;;
    x|X) exit 0;;
    *) echo -e "${RED}Pilihan tidak valid${RESET}"; sleep 1;;
  esac
done
# sub-menu advanced (warp/routing/slowdns/ssh_extra) pause sendiri, jadi di sini
# tidak perlu pause lagi setelah tiap opsi. Saat keluar (5/x) langsung kembali.

__EMBED_EOF__
chmod 755 "$ETC/menu/advanced.sh"
cat > "$ETC/setup/domain.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/domain.sh - input & validasi domain + cek DNS A
# shellcheck disable=SC1091,SC1090
set -e
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
DOMAIN_FILE="$ETC/config/domain.txt"

# allow non-interactive via env: MYTUNNEL_DOMAIN
# source colors/helpers if present
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done
# fallback colors

get_public_ip() {
  local ip=""
  ip=$(curl -sk4 --max-time 5 https://ifconfig.me 2>/dev/null | tr -d ' \n') || true
  [ -z "$ip" ] && ip=$(curl -sk4 --max-time 5 https://ipinfo.io/ip 2>/dev/null | tr -d ' \n') || true
  [ -z "$ip" ] && ip=$(curl -sk4 --max-time 5 https://api.ipify.org 2>/dev/null | tr -d ' \n') || true
  [ -z "$ip" ] && ip=$(hostname -I 2>/dev/null | awk '{print $1}') || true
  echo "$ip" | tr -d ' \n'
}

validate_domain() {
  local d="$1"
  # RFC-ish: 1-253 chars, labels 1-63, TLD >=2, no leading/trailing hyphen/dot
  [[ "$d" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)+$ ]] || return 1
  [[ ${#d} -le 253 ]] || return 1
  # TLD at least 2 chars
  local tld="${d##*.}"
  [[ ${#tld} -ge 2 ]] || return 1
  return 0
}

resolve_a() {
  local d="$1" ans=""
  if command -v dig >/dev/null 2>&1; then
    ans=$(dig +short A "$d" 2>/dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -1 | tr -d ' \n') || true
    [ -n "$ans" ] && { echo "$ans"; return 0; }
  fi
  if command -v getent >/dev/null 2>&1; then
    ans=$(getent ahosts "$d" 2>/dev/null | awk '{print $1}' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -1 | tr -d ' \n') || true
    [ -n "$ans" ] && { echo "$ans"; return 0; }
  fi
  if command -v host >/dev/null 2>&1; then
    ans=$(host -t A "$d" 2>/dev/null | awk '/has address/ {print $4}' | head -1 | tr -d ' \n') || true
    [ -n "$ans" ] && { echo "$ans"; return 0; }
  fi
  # fallback: cloudflare DoH
  ans=$(curl -sk --max-time 5 -H 'accept: application/dns-json' "https://cloudflare-dns.com/dns-query?name=$d&type=A" 2>/dev/null | grep -oE '"data":"[0-9.]+' | head -1 | cut -d'"' -f4 | tr -d ' \n') || true
  echo "$ans" | tr -d ' \n'
}

# ponytail: DNS check is best-effort; upgrade to strict DNSSEC or multiple resolver quorum when abuse arises
main() {
  local myip domain ans existing
  myip=$(get_public_ip)
  existing=$(head -1 "$DOMAIN_FILE" 2>/dev/null | tr -d ' \n' | tr '[:upper:]' '[:lower:]')
  if [ -z "${MYTUNNEL_DOMAIN:-}" ] && [ -n "$existing" ] && [ "$existing" != "-" ]; then echo -e "${GREEN}Domain sudah ada: $existing${RESET}"; return 0; fi
  echo -e "${CYAN}IP VPS terdeteksi: ${GREEN}$myip${RESET}" | tee -a "$LOG" 2>/dev/null || true

  # non-interactive via MYTUNNEL_DOMAIN
  if [ -n "${MYTUNNEL_DOMAIN:-}" ]; then
    domain=$(echo "$MYTUNNEL_DOMAIN" | tr -d ' \n' | tr '[:upper:]' '[:lower:]')
    echo -e "${CYAN}Domain dari env: $domain${RESET}"
    if ! validate_domain "$domain"; then
      echo -e "${RED}Format domain tidak valid: $domain${RESET}" >&2
      return 1
    fi
    ans=$(resolve_a "$domain")
    if [ -n "$ans" ] && [ -n "$myip" ] && [ "$ans" != "$myip" ]; then
      # Non-interaktif: DNS mismatch = PERINGATAN, tetap simpan & lanjut agar
      # nginx/8444/9443 tetap terpasang; cert mungkin gagal (verify akan melapor).
      echo -e "${YELLOW}PERINGATAN: DNS A $domain -> $ans != IP VPS $myip${RESET}" >&2
      echo -e "${YELLOW}  Domain tetap disimpan; perbaiki A record ke $myip lalu jalankan: bash $ETC/setup/cert.sh${RESET}" >&2
    elif [ -z "$ans" ]; then
      echo -e "${YELLOW}PERINGATAN: A record $domain tidak dapat di-resolve (belum propagasi?)${RESET}" >&2
      echo -e "${YELLOW}  Domain tetap disimpan; pastikan A record -> $myip sebelum pasang cert.${RESET}" >&2
    else
      echo -e "${GREEN}DNS OK: $domain -> $ans${RESET}"
    fi
    mkdir -p "$(dirname "$DOMAIN_FILE")"
    echo "$domain" > "$DOMAIN_FILE"
    chmod 644 "$DOMAIN_FILE" 2>/dev/null || true
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] domain set: $domain (A=$ans, VPS=$myip)" >> "$LOG" 2>/dev/null || true
    return 0
  fi

  # non-interaktif tanpa domain: MYTUNNEL_YES=1 atau MYTUNNEL_SKIP_DOMAIN=1
  # -> lewati prompt, install lanjut dengan self-signed + nginx pakai IP.
  if [ -n "${MYTUNNEL_YES:-}" ] || [ -n "${MYTUNNEL_SKIP_DOMAIN:-}" ]; then
    mkdir -p "$(dirname "$DOMAIN_FILE")"
    echo "-" > "$DOMAIN_FILE"
    chmod 644 "$DOMAIN_FILE" 2>/dev/null || true
    echo -e "${YELLOW}Domain dilewati (non-interaktif). Pasang domain nanti: menu -> 6 FEATURES -> 9 Change Domain VPS${RESET}"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] domain dilewati (non-interaktif, MYTUNNEL_YES/SKIP_DOMAIN)" >> "$LOG" 2>/dev/null || true
    return 0
  fi

  # interactive
  while true; do
    echo -ne "${CYAN}Masukkan domain (contoh: sg1.example.com) [Enter = lewati]: ${RESET}"
    read -r domain || { echo -e "${RED}Batal${RESET}"; return 1; }
    domain=$(echo "$domain" | tr -d ' \n' | tr '[:upper:]' '[:lower:]')
    if [ -z "$domain" ]; then
      # SKIP: domain boleh dilewati. Install lanjut dengan self-signed + nginx
      # pakai IP; domain asli di-set belakangan lewat menu 6 -> 9 Change Domain.
      mkdir -p "$(dirname "$DOMAIN_FILE")"
      echo "-" > "$DOMAIN_FILE"
      chmod 644 "$DOMAIN_FILE" 2>/dev/null || true
      echo -e "${YELLOW}Domain dilewati. Pasang domain nanti: menu -> 6 FEATURES -> 9 Change Domain VPS${RESET}"
      echo "[$(date '+%Y-%m-%d %H:%M:%S')] domain dilewati (skip, set nanti via menu 6)" >> "$LOG" 2>/dev/null || true
      return 0
    fi
    if ! validate_domain "$domain"; then
      echo -e "${RED}Format domain tidak valid: $domain${RESET}"
      continue
    fi
    ans=$(resolve_a "$domain")
    if [ -z "$ans" ]; then
      echo -e "${YELLOW}Tidak bisa resolve A record $domain (mungkin belum propagasi)${RESET}"
      echo -ne "${YELLOW}Lanjut tanpa DNS OK? [y/N]: ${RESET}"
      read -r yn; case "$yn" in y|Y|yes|YES) ;; *) echo -e "${RED}Batal, ulangi input${RESET}"; continue;; esac
    elif [ -n "$myip" ] && [ "$ans" != "$myip" ]; then
      echo -e "${YELLOW}Peringatan: $domain -> $ans, VPS IP $myip (tidak cocok)${RESET}"
      echo -e "${YELLOW}Pastikan A record sudah di-point ke IP VPS${RESET}"
      echo -ne "${YELLOW}Tetap lanjut? [y/N]: ${RESET}"
      read -r yn; case "$yn" in y|Y|yes|YES) ;; *) echo -e "${RED}Batal, ulangi input${RESET}"; continue;; esac
    else
      echo -e "${GREEN}DNS OK: $domain -> $ans${RESET}"
    fi
    mkdir -p "$(dirname "$DOMAIN_FILE")"
    echo "$domain" > "$DOMAIN_FILE"
    chmod 644 "$DOMAIN_FILE" 2>/dev/null || true
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] domain set: $domain (A=$ans, VPS=$myip)" >> "$LOG" 2>/dev/null || true
    echo -e "${GREEN}Domain disimpan: $domain${RESET}"
    break
  done
}
main "$@"

__EMBED_EOF__
chmod 755 "$ETC/setup/domain.sh"
cat > "$ETC/setup/firewall.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/firewall.sh - UFW + BBR + swap
# shellcheck disable=SC1091,SC1090
set -e
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
SYSCTL_DIR="${BASE}/etc/sysctl.d"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

ensure_swap() {
  local mem swap_kb need
  mem=$(free -m 2>/dev/null | awk '/Mem:/{print $2}') || mem=0
  swap_kb=$(free -m 2>/dev/null | awk '/Swap:/{print $2}') || swap_kb=0
  if [ "$swap_kb" -gt 200 ] 2>/dev/null; then
    echo -e "${GREEN}Swap sudah ada: ${swap_kb}M${RESET}"
    return 0
  fi
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Skip pembuatan swap (MYTUNNEL_PREFIX set)${RESET}"
    mkdir -p "$BASE/swap" 2>/dev/null || true
    echo "# swap skipped in test" > "$BASE/swap/.skip" 2>/dev/null || true
    return 0
  fi
  # real: buat 1G (atau 2G kalau RAM kecil)
  if [ "$mem" -lt 1024 ]; then need=2048; else need=1024; fi
  echo -e "${CYAN}Membuat swap ${need}M...${RESET}"
  if [ -f /swapfile ] || [ -f /swap.img ]; then
    echo -e "${YELLOW}Swap file sudah ada, skip${RESET}"
    return 0
  fi
  # BUGFIX: fallocate may not be supported on some FS, fallback to dd
  if fallocate -l "${need}M" /swapfile 2>/dev/null; then
    chmod 600 /swapfile; mkswap /swapfile >/dev/null 2>&1 || true; swapon /swapfile 2>/dev/null || true
  elif dd if=/dev/zero of=/swapfile bs=1M count="$need" status=none 2>/dev/null; then
    chmod 600 /swapfile; mkswap /swapfile >/dev/null 2>&1 || true; swapon /swapfile 2>/dev/null || true
  else
    echo -e "${YELLOW}Gagal buat swap, lanjut tanpa swap${RESET}"
    return 0
  fi
  grep -q "/swapfile" /etc/fstab 2>/dev/null || echo "/swapfile none swap sw 0 0" >> /etc/fstab 2>/dev/null || true
  echo -e "${GREEN}Swap ${need}M aktif${RESET}"
}

enable_bbr() {
  mkdir -p "$SYSCTL_DIR" 2>/dev/null || true
  local conf="$SYSCTL_DIR/99-mytunnel-bbr.conf"
  local gconf="$SYSCTL_DIR/99-game-video.conf"
  cat > "$conf" << 'BBR_EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_notsent_lowat = 16384
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.core.rmem_default = 262144
net.core.wmem_default = 262144
net.ipv4.tcp_rmem = 4096 87380 16777216
net.ipv4.tcp_wmem = 4096 65536 16777216
net.core.netdev_max_backlog = 5000
net.ipv4.tcp_keepalive_time = 120
net.ipv4.tcp_keepalive_intvl = 30
net.ipv4.tcp_keepalive_probes = 8
BBR_EOF
  cat > "$gconf" << 'GV_EOF'
net.ipv4.tcp_ecn = 1
net.core.optmem_max = 81920
net.ipv4.udp_mem = 65536 131072 262144
net.ipv4.ip_local_port_range = 1024 65535
# conntrack: tabel penuh (7679/7680) membuat kernel drop packet
net.netfilter.nf_conntrack_max = 65536
net.netfilter.nf_conntrack_tcp_timeout_established = 7200
GV_EOF
  chmod 644 "$conf" "$gconf" 2>/dev/null || true
  if [ -z "$BASE" ]; then
    # ip_forward persistent
    if ! grep -q "^net.ipv4.ip_forward" /etc/sysctl.conf 2>/dev/null; then echo "net.ipv4.ip_forward = 1" >> /etc/sysctl.conf 2>/dev/null || true; else sed -i 's/.*net.ipv4.ip_forward.*/net.ipv4.ip_forward = 1/' /etc/sysctl.conf 2>/dev/null || true; fi
    sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
    sysctl -w net.ipv4.tcp_keepalive_time=120 >/dev/null 2>&1 || true
    sysctl -w net.ipv4.tcp_keepalive_intvl=30 >/dev/null 2>&1 || true
    sysctl -w net.ipv4.tcp_keepalive_probes=8 >/dev/null 2>&1 || true
    sysctl --system >/dev/null 2>&1 || true
    sysctl -p "$conf" >/dev/null 2>&1 || sysctl -w net.core.default_qdisc=fq >/dev/null 2>&1 || true
    sysctl -w net.ipv4.tcp_congestion_control=bbr >/dev/null 2>&1 || true
    # fq_codel for game/video low latency
    modprobe sch_fq_codel 2>/dev/null || true
    local _iface; _iface=$(ip route 2>/dev/null | grep default | awk '{print $5}' | head -1); [ -z "$_iface" ] && _iface=$(ip route get 8.8.8.8 2>/dev/null | awk '{print $5; exit}'); [ -z "$_iface" ] && _iface=eth0
    tc qdisc replace dev "$_iface" root fq_codel target 5ms interval 100ms quantum 300 limit 1000 flows 1024 2>/dev/null || tc qdisc replace dev "$_iface" root fq 2>/dev/null || true
    mkdir -p /etc/systemd/system 2>/dev/null || true
    cat > /etc/systemd/system/tc-fqcodel.service << TC_EOF
[Unit]
Description=fq_codel for game/video
After=network.target
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IF=\$(ip route | grep default | awk "{print \\$5}" | head -1); [ -z "\$IF" ] && IF=\$(ip route get 8.8.8.8 2>/dev/null | awk "{print \\$5; exit}"); [ -z "\$IF" ] && IF=eth0; tc qdisc replace dev \$IF root fq_codel target 5ms interval 100ms quantum 300 limit 1000 flows 1024 2>/dev/null || tc qdisc replace dev \$IF root fq'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
TC_EOF
    systemctl daemon-reload 2>/dev/null || true
    systemctl enable --now tc-fqcodel.service 2>/dev/null || true
    # forward + NAT for UDPGW/OpenVPN
    iptables -C FORWARD -j ACCEPT 2>/dev/null || iptables -I FORWARD -j ACCEPT 2>/dev/null || true
    iptables -t nat -C POSTROUTING -o "$_iface" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -o "$_iface" -j MASQUERADE 2>/dev/null || true
    echo -e "${GREEN}BBR+fq_codel+forward aktif${RESET}"
  else
    echo -e "${YELLOW}[TEST MODE] BBR/game tuning ditulis ke $conf,$gconf (tidak sysctl)${RESET}"
  fi
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] BBR enabled: $conf,$gconf" >> "$LOG" 2>/dev/null || true
}

setup_ufw() {
  if ! command -v ufw >/dev/null 2>&1; then
    if [ -n "$BASE" ]; then
      echo -e "${YELLOW}[TEST MODE] ufw tidak ada, simulasi allow (no ufw binary)${RESET}"
      local pf2="$ETC/config/ports.conf"
      # shellcheck disable=SC1090
      [ -f "$pf2" ] && . "$pf2" 2>/dev/null || true
      local _ports2="22,80,443"
      for var2 in OPENSSH_PORT DROPBEAR_PORT TLS_PORT NONTLS_PORT ANY_PORT CONFIG_PORT SQUID_PORT UDPGW_PORT OHP_SSH_PORT OHP_OVPN_PORT OPENVPN_TCP_PORT OPENVPN_UDP_PORT SLOWDNS_PORT; do
        val2="${!var2}" 2>/dev/null || true; [ -z "${val2+x}" ] && continue
        [ -z "$val2" ] && continue
        val2=$(echo "$val2" | tr ',' ' ')
        for p2 in $val2; do p2=$(echo "$p2" | tr -d ' ' | cut -d'-' -f1); case "$p2" in ''|*[!0-9]*) continue;; *) _ports2="$_ports2,$p2";; esac; done
      done
      mkdir -p "$BASE/var/log" 2>/dev/null || true
      printf "%s\n" "$_ports2" | tr ',' '\n' | sort -u | while read -r pr; do [ -n "$pr" ] && echo "allow $pr"; done > "$BASE/var/log/ufw-sim.log" 2>/dev/null || true
    chmod 644 "$BASE/var/log"/*.sim.log 2>/dev/null || true
    chmod 644 "$BASE/var/log/ufw-sim.log" 2>/dev/null || true
      echo "allow 7300/udp" >> "$BASE/var/log/ufw-sim.log" 2>/dev/null || true
      sort -u "$BASE/var/log/ufw-sim.log" -o "$BASE/var/log/ufw-sim.log" 2>/dev/null || true
      cat "$BASE/var/log/ufw-sim.log" 2>&1 | head -n 30 || true
      return 0
    fi
    echo -e "${CYAN}Install ufw...${RESET}"
    apt-get update -y >/dev/null 2>&1 || true
    apt-get install -y ufw >/dev/null 2>&1 || { echo -e "${YELLOW}Gagal install ufw, lanjut tanpa firewall${RESET}"; return 0; }
  fi
  # baca ports.conf sebagai sumber kebenaran
  local pf="$ETC/config/ports.conf"
  # shellcheck disable=SC1090
  [ -f "$pf" ] && . "$pf" 2>/dev/null || true
  local _ports="22,80,443"
  # tambah dari ports.conf (CSV -> space)
  for var in OPENSSH_PORT DROPBEAR_PORT TLS_PORT NONTLS_PORT ANY_PORT CONFIG_PORT SQUID_PORT UDPGW_PORT OHP_SSH_PORT OHP_OVPN_PORT OPENVPN_TCP_PORT OPENVPN_UDP_PORT SLOWDNS_PORT; do
    val="${!var}" 2>/dev/null || true; [ -z "${val+x}" ] && continue
    [ -z "$val" ] && continue
    # ubah koma jadi koma tunggal untuk loop
    val=$(echo "$val" | tr ',' ' ')
    for p in $val; do
      # hanya angka dan range sederhana
      p=$(echo "$p" | tr -d ' ' | cut -d'-' -f1)
      case "$p" in ''|*[!0-9]*) continue;; *) _ports="$_ports,$p";; esac
    done
  done
  # deduplicate 22 tetap pertama (anti-lockout)
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi ufw allow $_ports${RESET}"
    mkdir -p "$BASE/var/log" 2>/dev/null || true
    printf "%s\n" "$_ports" | tr ',' '\n' | sort -u | while read -r pr; do [ -n "$pr" ] && echo "allow $pr"; done > "$BASE/var/log/ufw-sim.log" 2>/dev/null || true
    chmod 644 "$BASE/var/log"/*.sim.log 2>/dev/null || true
    chmod 644 "$BASE/var/log/ufw-sim.log" 2>/dev/null || true
    cat "$BASE/var/log/ufw-sim.log" 2>/dev/null | head -n 20 || true
    return 0
  fi
  # real: always allow SSH first to avoid lockout
  echo -e "${CYAN}Konfigurasi UFW...${RESET}"
  # deduplicate list
  local uniq
  uniq=$(echo "$_ports" | tr ',' '\n' | sort -u | tr '\n' ' ')
  for p in $uniq; do
    [ -z "$p" ] && continue
    echo -e "${CYAN}  ufw allow $p/tcp${RESET}"
    ufw allow "$p/tcp" >/dev/null 2>&1 || ufw allow "$p" >/dev/null 2>&1 || true
  done
  # UDP yang WAJIB terbuka: 7300 (UDPGW/badvpn publik, HTTP Custom), 53+5300
  # (SlowDNS), OPENVPN_UDP_PORT. Daftar port di ports.conf, tapi 7300 selalu
  # dibuka karena wrapper udpgw memang bind 0.0.0.0:7300.
  # 7300 dibuka utk TCP dan UDP: badvpn-udpgw default menerima koneksi TCP dari
  # klien (HTTP Custom/KPN), bukan UDP. UDP ikut dibuka hanya utk jaga-jaga.
  for _p in 7300; do
    ufw allow "$_p/tcp" >/dev/null 2>&1 || true
    ufw allow "$_p/udp" >/dev/null 2>&1 || true
  done
  for var in SLOWDNS_PORT OPENVPN_UDP_PORT; do
    val="${!var}" 2>/dev/null || true; [ -z "${val+x}" ] && continue
    [ -z "$val" ] && continue
    val=$(echo "$val" | tr ',' ' ')
    for p in $val; do
      p=$(echo "$p" | tr -d ' ' | cut -d'-' -f1)
      case "$p" in ''|*[!0-9]*) continue;; *) ufw allow "$p/udp" >/dev/null 2>&1 || true;; esac
    done
  done
  # optional: allow 22 for safety before enable
  ufw allow 22/tcp >/dev/null 2>&1 || ufw allow 22 >/dev/null 2>&1 || true
  ufw --force enable >/dev/null 2>&1 || true
  ufw default deny incoming >/dev/null 2>&1 || true
  ufw default allow outgoing >/dev/null 2>&1 || true
  echo -e "${GREEN}UFW aktif: $uniq allow${RESET}"
  ufw status verbose 2>/dev/null | head -n 30 || true
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ufw enabled: $uniq" >> "$LOG" 2>/dev/null || true
}

# fail2ban: proteksi brute-force SSH ADMIN saja.
# Port 90 (Dropbear pelanggan) SENGAJA tidak dimasukkan: pelanggan sering salah
# password/berhenti di tengah auth, jail di port 90 akan mem-ban IP pelanggan sah.
# Port admin: 22 (OpenSSH), 444 (OpenSSH alt).
setup_fail2ban() {
  command -v fail2ban-client >/dev/null 2>&1 || {
    echo -e "${YELLOW}[fail2ban] tidak terpasang, dilewati${RESET}" | tee -a "$LOG" 2>/dev/null || true
    return 0
  }
  local jail="/etc/fail2ban/jail.d/mytunnel-sshd.conf"
  mkdir -p "$(dirname "$jail")" 2>/dev/null || true
  cat > "$jail" <<'JAIL'
# mytunnel - managed by installer, jangan edit manual
[mytunnel-sshd]
enabled  = true
port     = 22,444
filter   = sshd
logpath  = /var/log/auth.log
maxretry = 5
findtime = 600
bantime  = 3600
ignoreip = 127.0.0.1/8 ::1

# Dropbear port 90: filter sshd bawaan TIDAK mengenali format log dropbear
# ("Bad password attempt for 'x' from ip" / "Login attempt for nonexistent user"),
# sehingga port pelanggan tanpa proteksi. Jail terpisah dengan filter sendiri.
# maxretry lebih longgar (8) karena pelanggan sah sering salah ketik.
[mytunnel-dropbear]
enabled  = true
port     = 90
filter   = mytunnel-dropbear
logpath  = /var/log/auth.log
maxretry = 8
findtime = 600
bantime  = 1800
ignoreip = 127.0.0.1/8 ::1
JAIL
  chmod 644 "$jail" 2>/dev/null || true
  local flt="/etc/fail2ban/filter.d/mytunnel-dropbear.conf"
  cat > "$flt" <<'FLT'
# mytunnel - filter Dropbear (format lognya beda dari OpenSSH)
# Dropbear 2019 melog kegagalan utama sbg "Exit before auth" TANPA IP, sedangkan
# IP hanya muncul di baris "Child connection from <IP>:<port>" (PID sama).
# %(__prefix_line) TIDAK dipakai (tak selalu terdefinisi di fail2ban Debian 12),
# jadi regex ditulis tanpa prefregex dan tiap pola menangkap HOST sendiri.
# "Child connection from <HOST>" adalah anchor IP: setiap koneksi mencatatnya,
# sehingga brute force (banyak koneksi gagal dari 1 IP) tetap terhitung.
[Definition]
_daemon = dropbear
# Setiap failregex WAJIB mengandung <HOST> (fail2ban pakai utk failure-id).
# "Exit before auth" sendiri tanpa IP -> dideteksi lewat "Child connection from"
# yang selalu tercatat dengan IP untuk setiap koneksi gagal (termasuk root -w).
failregex = ^.*dropbear\[\d+\]: Child connection from <HOST>:\d+$
            ^.*dropbear\[\d+\]: Bad password attempt for .+ from <HOST>:\d+$
            ^.*dropbear\[\d+\]: Login attempt for nonexistent user ('.+?' )?from <HOST>:\d+$
ignoreregex = ^.*Child connection from 127\.0\.0\.1.*$
              ^.*Child connection from ::1.*$
FLT
  chmod 644 "$flt" 2>/dev/null || true
  systemctl enable fail2ban >/dev/null 2>&1 || true
  systemctl restart fail2ban >/dev/null 2>&1 || service fail2ban restart >/dev/null 2>&1 || true
  sleep 1
  if systemctl is-active --quiet fail2ban; then
    echo -e "${GREEN}[fail2ban] aktif, jail mytunnel-sshd (port 22,444)${RESET}" | tee -a "$LOG" 2>/dev/null || true
  else
    echo -e "${YELLOW}[fail2ban] gagal start, cek journalctl -u fail2ban${RESET}" | tee -a "$LOG" 2>/dev/null || true
  fi
}

main() {
  echo -e "${CYAN}[firewall] Setup UFW + BBR + swap...${RESET}" | tee -a "$LOG" 2>/dev/null || true
  ensure_swap
  enable_bbr
  setup_ufw
  setup_fail2ban
  echo -e "${GREEN}[firewall] Selesai${RESET}" | tee -a "$LOG" 2>/dev/null || true
}
main "$@"

# Fix DNS - persist 1.1.1.1 8.8.8.8 to avoid ISP NXDOMAIN (pertahankan)
if [ -f /etc/systemd/resolved.conf ]; then
  if grep -q "^#DNS=" /etc/systemd/resolved.conf 2>/dev/null; then sed -i "s/^#DNS=.*/DNS=1.1.1.1 8.8.8.8/" /etc/systemd/resolved.conf 2>/dev/null || true
  elif grep -q "^DNS=" /etc/systemd/resolved.conf 2>/dev/null; then sed -i "s/^DNS=.*/DNS=1.1.1.1 8.8.8.8/" /etc/systemd/resolved.conf 2>/dev/null || true
  else echo "DNS=1.1.1.1 8.8.8.8" >> /etc/systemd/resolved.conf 2>/dev/null || true
  fi
  systemctl restart systemd-resolved 2>/dev/null || true
fi


__EMBED_EOF__
chmod 755 "$ETC/setup/firewall.sh"
cat > "$ETC/setup/cert.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/cert.sh - TLS via acme.sh (Let's Encrypt, standalone 80)
# shellcheck disable=SC1091,SC1090
set -e
# Helper lokal: script ini berdiri sendiri (tidak mewarisi _mt_step dari installer).
# `cmd | tee` selalu return status tee (0); ambil status asli dari PIPESTATUS[0].
_mt_step(){ "$@" 2>&1 | tee -a "$LOG" 2>/dev/null; return "${PIPESTATUS[0]}"; }
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
DOMAIN_FILE="$ETC/config/domain.txt"
CERT_DIR="$ETC/cert"
ACME_HOME="$HOME/.acme.sh"
[ -n "$BASE" ] && ACME_HOME="$BASE$ACME_HOME"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

die() { echo -e "${RED}✗ $1${RESET}" | tee -a "$LOG" 2>/dev/null || true; echo -e "${YELLOW}Penyebab: $2${RESET}" >&2; exit 1; }

get_domain() {
  if [ -f "$DOMAIN_FILE" ]; then head -1 "$DOMAIN_FILE" 2>/dev/null | tr -d ' \n' | tr '[:upper:]' '[:lower:]'; else echo ""; fi
}


# _log tidak di-export dari installer; fallback agar set -e tidak mematikan
# script saat _log dipanggil (path fallback ACME juga memakai _log).
command -v _log >/dev/null 2>&1 || _log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$LOG" 2>/dev/null || true; }

# ── argumen ──────────────────────────────────────────────────
#   --force  : paksa issue ULANG walau cert sudah ada (dipakai setelah
#              fallback self-signed terpasang karena ACME gagal/429)
FORCE=0
for _a in "$@"; do
  case "$_a" in
    --force) FORCE=1 ;;
    --help|-h) echo "Usage: bash cert.sh [--force]"; echo "  --force  paksa issue ulang Let's Encrypt (abaikan cert yang sudah ada)"; exit 0 ;;
    *) echo "opsi tidak dikenal: $_a (lihat --help)" >&2 ;;
  esac
done


install_acme() {
  if [ -x "$ACME_HOME/acme.sh" ]; then echo -e "${GREEN}acme.sh sudah ada: $ACME_HOME/acme.sh${RESET}"; return 0; fi
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi install acme.sh ke $ACME_HOME${RESET}"
    mkdir -p "$ACME_HOME" 2>/dev/null || true
    cat > "$ACME_HOME/acme.sh" << 'ACME_STUB'
#!/bin/bash
echo "acme.sh stub 3.0.0"
if [[ "$*" == *"--issue"* ]]; then echo "[stub] issue"; mkdir -p "$(dirname "$4")"; fi
ACME_STUB
    chmod +x "$ACME_HOME/acme.sh" 2>/dev/null || true
    return 0
  fi
  echo -e "${CYAN}Install acme.sh...${RESET}"
  local _acme_mail
  # Email acme.sh: MYTUNNEL_ACME_EMAIL (env/--acme-mail) > admin@<domain> > admin@example.com
  # Let's Encrypt MENOLAK domain reserved 'example.com' (invalidContact), jadi
  # hanya pakai itu sebagai fallback terakhir.
  _acme_mail="${MYTUNNEL_ACME_EMAIL:-}"
  # Fallback: admin@<domain> dari domain.txt (dipakai install via env/--domain).
  # get_domain() tak dipakai di sini karena bisa kembali "-" bila path beda.
  if { [ -z "$_acme_mail" ] || [ "$_acme_mail" = "-" ]; }; then
    _d=$(head -1 "$ETC/config/domain.txt" 2>/dev/null | tr -d ' \n\r' | tr '[:upper:]' '[:lower:]')
    case "$_d" in
      ""|"-") _acme_mail="" ;;
      *.*[a-zA-Z]) _acme_mail="admin@$_d" ;;
      *) _acme_mail="" ;;
    esac
  fi
  # Email HARUS bukan domain reserved. Tanpa email valid LE menolak (invalidContact).
  if ! printf '%s' "$_acme_mail" | grep -qE '^[^@[:space:]]+@[^@[:space:]]+\.[a-zA-Z]{2,}$' \
     || printf '%s' "$_acme_mail" | grep -qiE '@(example|test|invalid|localhost)\.'; then
    _acme_mail=""
    echo -e "${YELLOW}! Email acme.sh tak valid/tak diset - Let's Encrypt akan menolak (invalidContact).${RESET}"
    echo -e "${YELLOW}  Set: MYTUNNEL_ACME_EMAIL=you@domain.com bash $ETC/setup/cert.sh${RESET}" >&2
    echo -e "${YELLOW}  Untuk sementara dipasang self-signed; menu 6 -> 9 ganti domain lalu issue ulang.${RESET}" >&2
  fi
  if [ -n "$_acme_mail" ]; then
    if command -v curl >/dev/null 2>&1; then
      curl -s https://get.acme.sh 2>/dev/null | sh -s email="$_acme_mail" >/dev/null 2>&1 || true
    elif command -v wget >/dev/null 2>&1; then
      wget -qO- https://get.acme.sh 2>/dev/null | sh -s email="$_acme_mail" >/dev/null 2>&1 || true
    fi
  else
    if command -v curl >/dev/null 2>&1; then
      curl -s https://get.acme.sh 2>/dev/null | sh >/dev/null 2>&1 || true
    elif command -v wget >/dev/null 2>&1; then
      wget -qO- https://get.acme.sh 2>/dev/null | sh >/dev/null 2>&1 || true
    fi
  fi
  if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    die "curl/wget tidak ada, tidak bisa install acme.sh" "Install curl dulu: apt install curl"
  fi
  [ -x "$ACME_HOME/acme.sh" ] || [ -x "$HOME/.acme.sh/acme.sh" ] || die "acme.sh gagal terinstall" "Cek koneksi ke https://get.acme.sh"
  [ -x "$ACME_HOME/acme.sh" ] || ACME_HOME="$HOME/.acme.sh"
  echo -e "${GREEN}acme.sh terinstall: $ACME_HOME/acme.sh${RESET}"
}

# pastikan semua service yang sempat dimatikan hidup lagi walau cert.sh keluar di tengah
_nginx_restore() {
  local _u
  for _u in $_prev_active; do
    if ! systemctl start "$_u" 2>/dev/null; then
      echo -e "${RED}Gagal start $_u setelah cert - cek: systemctl status $_u${RESET}" >&2 || true
    fi
  done
}
trap '_nginx_restore' EXIT

issue_cert() {
  local domain cert_crt cert_key
  domain=$(get_domain)
  cert_crt="$CERT_DIR/fullchain.crt"
  cert_key="$CERT_DIR/private.key"
  mkdir -p "$CERT_DIR" 2>/dev/null || true
  # Domain belum di-set (install dilewati): pasang self-signed sementara agar
  # nginx/443 tetap bisa listen. Ganti domain asli: menu 6 -> 9 Change Domain.
  if [ -z "$domain" ] || [ "$domain" = "-" ]; then
    local _cn
    _cn=$(curl -s4 --max-time 5 https://api.ipify.org 2>/dev/null | tr -d ' \n')
    [ -z "$_cn" ] && _cn=$(hostname -I 2>/dev/null | awk '{print $1}')
    [ -z "$_cn" ] && _cn="mytunnel.local"
    echo -e "${YELLOW}Domain belum diset - pasang self-signed sementara (CN=$_cn)${RESET}"
    echo -e "${YELLOW}Set domain nanti: menu -> 6 FEATURES -> 9 Change Domain VPS${RESET}"
    openssl req -x509 -nodes -days 3650 -newkey rsa:2048 \
      -keyout "$cert_key" -out "$cert_crt" \
      -subj "/CN=$_cn/O=MyTunnel" -addext "subjectAltName=IP:$_cn" >/dev/null 2>&1 || \
    openssl req -x509 -nodes -days 3650 -newkey rsa:2048 \
      -keyout "$cert_key" -out "$cert_crt" -subj "/CN=$_cn/O=MyTunnel" >/dev/null 2>&1 || true
    [ -s "$cert_crt" ] && [ -s "$cert_key" ] || die "Self-signed gagal dipasang" "Cek izin tulis $CERT_DIR"
    chmod 600 "$cert_key" 2>/dev/null || true
    chmod 644 "$cert_crt" 2>/dev/null || true
    _log "cert: domain belum diset, self-signed dipasang (CN=$_cn)"
    return 0
  fi

  # cert LE milik domain ini & masih valid -> skip issue (kecuali --force)
  if [ "$FORCE" != "1" ] && [ -s "$cert_crt" ] && [ -s "$cert_key" ]; then
    local _cn _exp _now
    _exp=$(date -d "$(openssl x509 -in "$cert_crt" -noout -enddate 2>/dev/null | cut -d= -f2)" +%s 2>/dev/null || echo 0)
    _now=$(date +%s)
    _cn=$(openssl x509 -in "$cert_crt" -noout -subject -nameopt RFC2253 2>/dev/null | tr ',' '\n' | sed -n 's/^\(subject=\)\{0,1\}CN=//p' | head -1 | tr -d '\n' | tr '[:upper:]' '[:lower:]')
    if [ "$_exp" -gt "$_now" ] && [ "$_cn" = "$domain" ]; then
      echo -e "${GREEN}Cert untuk $domain masih valid - skip issue (pakai --force untuk paksa)${RESET}" | tee -a "$LOG" 2>/dev/null || true
      _log "cert: skip issue, cert $domain masih valid"
      return 0
    fi
  fi

  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi issue cert untuk $domain${RESET}"
    mkdir -p "$CERT_DIR" 2>/dev/null || true
    # buat self-signed dummy agar nginx -t bisa lewat di test
    if command -v openssl >/dev/null 2>&1; then
      openssl req -x509 -nodes -days 90 -newkey rsa:2048 \
        -keyout "$cert_key" -out "$cert_crt" -subj "/CN=$domain" >/dev/null 2>&1 || {
        echo "dummy cert" > "$cert_crt"; echo "dummy key" > "$cert_key";
      }
    else
      echo "-----BEGIN CERTIFICATE-----" > "$cert_crt"
      echo "MIID...dummy...TEST" >> "$cert_crt"
      echo "-----END CERTIFICATE-----" >> "$cert_crt"
      echo "dummy-key" > "$cert_key"
    fi
    chmod 600 "$cert_key" 2>/dev/null || true
    chmod 644 "$cert_crt" 2>/dev/null || true
    echo -e "${GREEN}[TEST MODE] Cert dummy dibuat: $cert_crt${RESET}"
    return 0
  fi

  # real mode: lepas SEMUA listener port 80, bukan cuma nginx.
  # httpmux (python3) juga megang :80 - kalau cuma stop nginx, httpmux tetap listener
  # dan acme.sh gagal: "tcp port 80 is already used by python3".
  # PENTING: _prev_active harus global (tanpa local) - trap berjalan di luar scope fungsi
  _prev_active=""; local _u
  for _u in nginx stunnel4 mytunnel-httpmux mytunnel-sshws; do
    if systemctl is-active --quiet "$_u" 2>/dev/null; then
      _prev_active="$_prev_active $_u"
      systemctl stop "$_u" 2>/dev/null || true
    fi
  done
  # bersihkan sisa listener apa pun (fallback)
  fuser -k 80/tcp 2>/dev/null || true
  sleep 1
  # pastikan benar-benar bebas sebelum lanjut
  local _still
  _still=$(ss -tlnp 2>/dev/null | grep -a ":80 " | head -1)
  if [ -n "$_still" ]; then
    echo -e "${YELLOW}Port 80 masih dipakai: ${_still}${RESET}"
    echo -e "${YELLOW}Tutup dulu proses di port 80 lalu ulangi, atau pakai DNS-01${RESET}"
    for _u in $_prev_active; do systemctl start "$_u" 2>/dev/null || true; done
    die "Port 80 tidak bisa dibebaskan" "Lihat: ss -tlnp | grep ':80 '"
  fi

  local acme="$ACME_HOME/acme.sh"
  [ -x "$acme" ] || acme="$HOME/.acme.sh/acme.sh"
  echo -e "${CYAN}Issue sertifikat Let's Encrypt untuk $domain (standalone)...${RESET}"
  # CA eksplisit: default acme.sh = ZeroSSL yang butuh EAB & punya rate limit 1 hari.
  # Let's Encrypt tidak butuh EAB dan lebih toleran untuk issue ulang.
  if ! _mt_step "$acme" --issue --standalone -d "$domain" --server letsencrypt --keylength ec-256; then
    # fallback rsa
    echo -e "${YELLOW}EC gagal, coba RSA...${RESET}"
    if ! _mt_step "$acme" --issue --standalone -d "$domain" --server letsencrypt; then
      # nginx harus hidup lagi walau ACME gagal - cert lama masih utuh (install jalan)
      systemctl start nginx 2>/dev/null || true
      # JANGAN mati install. Rate limit LE (429, 5/domain/minggu) atau DNS belum
      # propagasi bukan alasan membatalkan setup port/xray/dropbear/menu.
      # Pasang self-signed supaya 443 tetap listen TLS, user ulangi issue nanti.
      echo -e "${YELLOW}Issue Let's Encrypt gagal (kemungkinan rate limit 5/domain/minggu atau DNS belum siap)${RESET}" | tee -a "$LOG"
      echo -e "${YELLOW}Pasang sertifikat self-signed sementara supaya 443 tetap jalan...${RESET}" | tee -a "$LOG"
      _log "cert: ACME gagal ($domain), pasang self-signed"
      mkdir -p "$CERT_DIR" 2>/dev/null || true
      [ -f "$cert_crt" ] && cp -a "$cert_crt" "${cert_crt}.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
      [ -f "$cert_key" ] && cp -a "$cert_key" "${cert_key}.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
      if ! openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
           -keyout "$cert_key" -out "$cert_crt" \
           -subj "/CN=$domain/O=MyTunnel" -addext "subjectAltName=DNS:$domain" 2>>"$LOG"; then
        die "Self-signed ikut gagal dipasang" "Cek $LOG dan izin tulis $CERT_DIR"
      fi
      chmod 600 "$cert_key" 2>/dev/null || true
      chmod 644 "$cert_crt" 2>/dev/null || true
      echo -e "${YELLOW}Sertifikat self-signed terpasang - browser akan warning 'untrusted'.${RESET}" | tee -a "$LOG"
echo -e "${YELLOW}Ulangi issue LE setelah rate limit reset (7 hari): bash $ETC/setup/cert.sh --force${RESET}" | tee -a "$LOG"
      _log "cert self-signed dipasang untuk $domain"
      return 0
    fi
  fi

  # install ke STAGING dulu - cert lama masih dipakai nginx/stunnel, jangan ditimpa
  # sebelum tau issue benar-benar sukses (acme.sh truncate file tujuan saat write)
  # cert berhasil issue tapi --install-cert ke staging gagal (mis. acme.sh
  # menjalankan --install-cert SEBELUM issue, atau rate-limit 429) -> pasang
  # self-signed supaya nginx tetap punya cert dan 443 bisa listen.
  fallback_selfsigned(){
    echo -e "${YELLOW}Install cert ACME gagal, pasang self-signed supaya 443 tetap listen...${RESET}" | tee -a "$LOG"
    [ -f "$cert_crt" ] && cp -a "$cert_crt" "${cert_crt}.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
    [ -f "$cert_key" ] && cp -a "$cert_key" "${cert_key}.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
    if ! openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
         -keyout "$cert_key" -out "$cert_crt" \
         -subj "/CN=$domain/O=MyTunnel" -addext "subjectAltName=DNS:$domain" 2>>"$LOG"; then
      die "Self-signed juga gagal dipasang" "Cek izin tulis $CERT_DIR dan $LOG"
    fi
    chmod 600 "$cert_key" 2>/dev/null || true
    chmod 644 "$cert_crt" 2>/dev/null || true
    echo -e "${YELLOW}Self-signed terpasang. Ulangi LE nanti: bash $ETC/setup/cert.sh --force${RESET}" | tee -a "$LOG"
    _log "cert self-signed dipasang untuk $domain"
  }

  local stg_crt="$CERT_DIR/.fullchain.crt.new" stg_key="$CERT_DIR/.private.key.new"
  echo -e "${CYAN}Install cert ke staging...${RESET}"
  _mt_step "$acme" --install-cert -d "$domain" --ecc \
    --fullchain-file "$stg_crt" \
    --key-file "$stg_key" || \
    _mt_step "$acme" --install-cert -d "$domain" --server letsencrypt \
    --fullchain-file "$stg_crt" \
    --key-file "$stg_key" || {
      rm -f "$stg_crt" "$stg_key"
      fallback_selfsigned
      return 0
    }

  [ -s "$stg_crt" ] && [ -s "$stg_key" ] || { rm -f "$stg_crt" "$stg_key"; fallback_selfsigned; return 0; }

  # validasi pair: cert public key harus == key public key
  local _cp _kp
  _cp=$(openssl x509 -in "$stg_crt" -noout -pubkey 2>/dev/null | openssl md5)
  _kp=$(openssl pkey -in "$stg_key" -pubout 2>/dev/null | openssl md5)
  if [ -z "$_cp" ] || [ "$_cp" != "$_kp" ]; then
    rm -f "$stg_crt" "$stg_key"
    die "Cert/key tidak pasangan" "Cert lama tidak disentuh. Cek log acme.sh"
  fi

  # baru sekarang pasang ke live path, dengan backup
  cp -a "$cert_crt" "${cert_crt}.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
  cp -a "$cert_key" "${cert_key}.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
  mv -f "$stg_crt" "$cert_crt" || die "Gagal pasang cert" ""
  mv -f "$stg_key" "$cert_key" || die "Gagal pasang key" ""
  chmod 600 "$cert_key" 2>/dev/null || true
  chmod 644 "$cert_crt" 2>/dev/null || true

  # stunnel (443) punya cert sendiri -> harus ikut ganti, kalau tidak 443 tetap pakai cert lama
  if [ -f /etc/stunnel/stunnel.conf ] && grep -q "stunnel.pem" /etc/stunnel/stunnel.conf 2>/dev/null; then
    if cat "$cert_crt" "$cert_key" > /etc/stunnel/stunnel.pem 2>/dev/null; then
      chmod 600 /etc/stunnel/stunnel.pem 2>/dev/null || true
      _st_ok=1
      echo -e "${GREEN}stunnel.pem diperbarui (cert baru)${RESET}" 2>/dev/null || echo "stunnel.pem diperbarui (cert baru)"
    else
      echo -e "${YELLOW}Gagal update /etc/stunnel/stunnel.pem${RESET}" >&2 || echo "Gagal update stunnel.pem" >&2
    fi
  fi

  # cron auto-renew: acme.sh sudah pasang cron, tambah reload hook
  # cert di-issue dengan --standalone (Le_Webroot=no), jadi 80 sengaja TIDAK dipakai nginx
  local cron_reload="0 2 * * * \"$acme\" --cron --home \"$ACME_HOME\" >/dev/null 2>&1 && systemctl reload nginx 2>/dev/null; systemctl restart xray 2>/dev/null || true"
  (crontab -l 2>/dev/null | grep -v "mytunnel.*reload"; echo "$cron_reload # mytunnel reload") | crontab - 2>/dev/null || true

  # hidupkan lagi service yang sempat dimatikan (stunnel restart = muat cert baru)
  # httpmux butuh port 80 benar-benar free -> start dengan retry, jangan sekali terus
  sleep 1
  for _u in $_prev_active; do
    if [ "$_u" = "stunnel4" ]; then
      systemctl restart "$_u" 2>/dev/null || true
    else
      systemctl start "$_u" 2>/dev/null || true
      # retry 3x kalau masih belum active (port belum release)
      local _try=0
      while [ "$_try" -lt 3 ] && ! systemctl is-active --quiet "$_u" 2>/dev/null; do
        sleep 1; _try=$((_try+1)); systemctl start "$_u" 2>/dev/null || true
      done
    fi
  done
  _prev_active=""
  echo -e "${GREEN}Sertifikat OK: $cert_crt${RESET}"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] cert issued: $domain -> $cert_crt" >> "$LOG" 2>/dev/null || true
}

main() {
  echo -e "${CYAN}[cert] Setup TLS...${RESET}" | tee -a "$LOG" 2>/dev/null || true
  install_acme
  issue_cert
  echo -e "${GREEN}[cert] Selesai${RESET}" | tee -a "$LOG" 2>/dev/null || true
}
main "$@"
__EMBED_EOF__
chmod 755 "$ETC/setup/cert.sh"
mkdir -p "$ETC/usr/local/bin" 2>/dev/null || true
cat > "$ETC/usr/local/bin/mytunnel-tlsmux.py" << '__EMBED_EOF__'
#!/usr/bin/env python3
import socket, threading, select, sys
LISTEN_HOST="127.0.0.1"
LISTEN_PORT=1443
SSH_HOST="127.0.0.1"
SSH_PORT=90
HTTP_HOST="127.0.0.1"
HTTP_PORT=80
def pipe(a,b):
    try:
        while True:
            rr,_,_ = select.select([a,b], [], [], 60)
            if not rr:
                break
            for sock in rr:
                try:
                    data = sock.recv(8192)
                except:
                    return
                if not data:
                    return
                try:
                    (b if sock is a else a).sendall(data)
                except:
                    return
    except:
        pass
    finally:
        try: a.close()
        except: pass
        try: b.close()
        except: pass
def handle(conn, addr):
    conn.settimeout(3)
    peek = b""
    try:
        peek = conn.recv(8192, socket.MSG_PEEK)
    except: peek = b""
    is_http = False
    if peek:
        if peek.startswith((b"GET ", b"POST ", b"HEAD ", b"PUT ", b"DELETE ", b"OPTIONS ", b"CONNECT ", b"PATCH ", b"PRI * HTTP/2")):
            is_http = True
        elif b"HTTP/1." in peek[:1024]:
            is_http = True
    target_host = HTTP_HOST if is_http else SSH_HOST
    target_port = HTTP_PORT if is_http else SSH_PORT
    try:
        upstream = socket.create_connection((target_host, target_port), timeout=5)
    except Exception as e:
        sys.stderr.write(f"mux connect {target_host}:{target_port} fail {e} peer {addr}\n")
        try: conn.close()
        except: pass
        return
    t1 = threading.Thread(target=pipe, args=(conn, upstream), daemon=True)
    t2 = threading.Thread(target=pipe, args=(upstream, conn), daemon=True)
    t1.start(); t2.start()
    t1.join(); t2.join()
def main():
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind((LISTEN_HOST, LISTEN_PORT))
    s.listen(128)
    sys.stderr.write(f"mux listening {LISTEN_HOST}:{LISTEN_PORT} -> ssh {SSH_HOST}:{SSH_PORT} http {HTTP_HOST}:{HTTP_PORT}\n")
    while True:
        conn, addr = s.accept()
        threading.Thread(target=handle, args=(conn, addr), daemon=True).start()
if __name__ == "__main__":
    main()

__EMBED_EOF__
chmod 755 "$ETC/usr/local/bin/mytunnel-tlsmux.py"
cat > "$ETC/setup/xray.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/xray.sh - install & config Xray (9 inbounds (ws/grpc/hu + api): ws+grpc+httpupgrade)
# shellcheck disable=SC1091,SC1090
set -e
# Helper lokal: script ini berdiri sendiri (tidak mewarisi _mt_step dari installer).
# `cmd | tee` selalu return status tee (0); ambil status asli dari PIPESTATUS[0].
_mt_step(){ "$@" 2>&1 | tee -a "$LOG" 2>/dev/null; return "${PIPESTATUS[0]}"; }
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
XRAY_ETC="${BASE}/usr/local/etc/xray"
XRAY_BIN="${BASE}/usr/local/bin/xray"
XRAY_CFG="$XRAY_ETC/config.json"
XRAY_LOGDIR="${BASE}/var/log/xray"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

# Baris edukasi (sumber/checksum/peringatan lisensi/backup) hanya dicetak saat
# skrip dipanggil MANUAL atau dengan MYTUNNEL_VERBOSE=1. Installer otomatis
# menyalakan MYTUNNEL_QUIET=1 supaya terminal hanya berisi proses instalasi.
_q() { [ "${MYTUNNEL_QUIET:-0}" = "1" ] && return 0; echo -e "$@"; }


die() { echo -e "${RED}✗ $1${RESET}" | tee -a "$LOG" 2>/dev/null || true; echo -e "${YELLOW}Penyebab: $2${RESET}" >&2; exit 1; }

# Sediakan `unzip` tanpa bergantung apt (mirror bisa timeout). Official installer
# Xray memanggil `unzip -q ... -d ...`; busybox menyediakan applet unzip, python3
# jadi shim cadangan.
ensure_unzip() {
  command -v unzip >/dev/null 2>&1 && return 0
  if command -v busybox >/dev/null 2>&1 && busybox --list 2>/dev/null | grep -qx unzip; then
    ln -sf "$(command -v busybox)" /usr/local/bin/unzip 2>/dev/null || true
    command -v unzip >/dev/null 2>&1 && return 0
  fi
  command -v python3 >/dev/null 2>&1 || return 1
  cat > /usr/local/bin/unzip <<'PYUNZIP'
#!/usr/bin/env python3
import sys, zipfile
args = sys.argv[1:]
out = "."; list_only = False; files = []; src = None; i = 0
while i < len(args):
    a = args[i]
    if a == "-d" and i + 1 < len(args):
        out = args[i + 1]; i += 2; continue
    if a == "-x":
        i += 2; continue
    if a.startswith("-") and len(a) > 1 and all(c in "lnojpq" for c in a[1:]):
        if "l" in a[1:]:
            list_only = True
        i += 1; continue
    if src is None:
        src = a
    else:
        files.append(a)
    i += 1
if not src:
    sys.stderr.write("usage: unzip [-lnojpq] FILE [FILE]... [-d DIR]\n")
    sys.exit(1)
with zipfile.ZipFile(src) as z:
    if list_only:
        for n in z.namelist():
            print(n)
    elif files:
        for f in files:
            try:
                z.extract(f, out)
            except KeyError:
                pass
    else:
        z.extractall(out)
PYUNZIP
  chmod +x /usr/local/bin/unzip 2>/dev/null || true
  command -v unzip >/dev/null 2>&1
}

install_xray() {
  if [ -x "$XRAY_BIN" ] || command -v xray >/dev/null 2>&1; then
    echo -e "${GREEN}Xray sudah terinstall: $(command -v xray 2>/dev/null || echo "$XRAY_BIN")${RESET}"
    return 0
  fi
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi install Xray (skip download)${RESET}"
    mkdir -p "$(dirname "$XRAY_BIN")" 2>/dev/null || true
    if command -v xray >/dev/null 2>&1; then cp "$(command -v xray)" "$XRAY_BIN" 2>/dev/null || true; fi
    return 0
  fi
  echo -e "${CYAN}Install Xray-core (XTLS resmi)...${RESET}"
  if ! command -v curl >/dev/null 2>&1; then apt-get update -y >/dev/null 2>&1 || true; apt-get install -y curl >/dev/null 2>&1 || true; fi
  ensure_unzip || die "unzip tidak tersedia" "Pastikan busybox atau python3 terpasang; cek /usr/local/bin/unzip"
  bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install 2>&1 | tee -a "$LOG" || \
    die "Gagal install Xray" "Cek koneksi ke github.com/XTLS/Xray-install dan jalankan manual: bash <(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh) install"
  command -v xray >/dev/null 2>&1 || [ -x /usr/local/bin/xray ] || die "Binary xray tidak ditemukan setelah install" "Cek /usr/local/bin/xray"
  echo -e "${GREEN}Xray terinstall: $(xray version 2>&1 | head -1)${RESET}"
}

write_config() {
  mkdir -p "$XRAY_ETC" "$XRAY_LOGDIR" 2>/dev/null || true
  if [ -f "$XRAY_CFG" ]; then
    local bak
    bak="$XRAY_CFG.bak-$(date +%Y%m%d-%H%M%S)"
    cp -a "$XRAY_CFG" "$bak" 2>/dev/null || true
    _q "${YELLOW}Backup config lama: $bak${RESET}"
  fi
  local keep_vmess_ws="[]" keep_vmess_grpc="[]" keep_vmess_hu="[]"
  local keep_vless_ws="[]" keep_vless_grpc="[]" keep_vless_hu="[]"
  local keep_trojan_ws="[]" keep_trojan_grpc="[]" keep_trojan_hu="[]"
  local keep_outbounds="[]" keep_routing="[]"
  if [ -f "$XRAY_CFG" ] && command -v jq >/dev/null 2>&1; then
    keep_vmess_ws=$(jq -c '[.inbounds[] | select(.tag=="vmess-ws") | .settings.clients] | .[0] // []' "$XRAY_CFG" 2>/dev/null || echo "[]")
    keep_vmess_grpc=$(jq -c '[.inbounds[] | select(.tag=="vmess-grpc") | .settings.clients] | .[0] // []' "$XRAY_CFG" 2>/dev/null || echo "[]")
    keep_vmess_hu=$(jq -c '[.inbounds[] | select(.tag=="vmess-hu") | .settings.clients] | .[0] // []' "$XRAY_CFG" 2>/dev/null || echo "[]")
    keep_vless_ws=$(jq -c '[.inbounds[] | select(.tag=="vless-ws") | .settings.clients] | .[0] // []' "$XRAY_CFG" 2>/dev/null || echo "[]")
    keep_vless_grpc=$(jq -c '[.inbounds[] | select(.tag=="vless-grpc") | .settings.clients] | .[0] // []' "$XRAY_CFG" 2>/dev/null || echo "[]")
    keep_vless_hu=$(jq -c '[.inbounds[] | select(.tag=="vless-hu") | .settings.clients] | .[0] // []' "$XRAY_CFG" 2>/dev/null || echo "[]")
    keep_trojan_ws=$(jq -c '[.inbounds[] | select(.tag=="trojan-ws") | .settings.clients] | .[0] // []' "$XRAY_CFG" 2>/dev/null || echo "[]")
    keep_trojan_grpc=$(jq -c '[.inbounds[] | select(.tag=="trojan-grpc") | .settings.clients] | .[0] // []' "$XRAY_CFG" 2>/dev/null || echo "[]")
    keep_trojan_hu=$(jq -c '[.inbounds[] | select(.tag=="trojan-hu") | .settings.clients] | .[0] // []' "$XRAY_CFG" 2>/dev/null || echo "[]")
    for v in keep_vmess_ws keep_vmess_grpc keep_vmess_hu keep_vless_ws keep_vless_grpc keep_vless_hu keep_trojan_ws keep_trojan_grpc keep_trojan_hu; do
      # no eval: cek via indirect expansion, reset jika bukan array JSON
      _val="${!v}"
      if ! printf '%s' "$_val" | jq -e 'type=="array"' >/dev/null 2>&1; then
        printf -v "$v" '%s' "[]"
      fi
      unset _val
    done
    keep_outbounds=$(jq -c '[.outbounds[] | select(.tag!="direct" and .tag!="blocked" and .tag!="api")]' "$XRAY_CFG" 2>/dev/null || echo "[]")
    echo "$keep_outbounds" | jq -e 'type=="array"' >/dev/null 2>&1 || keep_outbounds="[]"
    keep_routing=$(jq -c '[.routing.rules[] | select(.inboundTag != ["api"])]' "$XRAY_CFG" 2>/dev/null || echo "[]")
    echo "$keep_routing" | jq -e 'type=="array"' >/dev/null 2>&1 || keep_routing="[]"
  fi
  cat > "$XRAY_CFG" << CFG_EOF
{
  "log": {
    "loglevel": "warning",
    "access": "$XRAY_LOGDIR/access.log",
    "error": "$XRAY_LOGDIR/error.log"
  },
  "dns": {
    "servers": ["1.1.1.1","8.8.8.8","8.8.4.4"]
  },
  "stats": {},
  "api": {
    "tag": "api",
    "services": ["StatsService"]
  },
  "policy": {
    "levels": { "0": { "statsUserUplink": true, "statsUserDownlink": true, "statsUserOnline": true } },
    "system": { "statsInboundUplink": true, "statsInboundDownlink": true }
  },
  "inbounds": [
    {
      "tag": "vmess-ws",
      "port": 10001,
      "listen": "127.0.0.1",
      "protocol": "vmess",
      "settings": { "clients": [] },
      "streamSettings": { "network": "ws", "wsSettings": { "path": "/vmess" } }
    },
    {
      "tag": "vmess-grpc",
      "port": 10011,
      "listen": "127.0.0.1",
      "protocol": "vmess",
      "settings": { "clients": [] },
      "streamSettings": { "network": "grpc", "grpcSettings": { "serviceName": "vmess" } }
    },
    {
      "tag": "vmess-hu",
      "port": 10021,
      "listen": "127.0.0.1",
      "protocol": "vmess",
      "settings": { "clients": [] },
      "streamSettings": { "network": "httpupgrade", "httpupgradeSettings": { "path": "/upvmess" } }
    },
    {
      "tag": "vless-ws",
      "port": 10002,
      "listen": "127.0.0.1",
      "protocol": "vless",
      "settings": { "clients": [], "decryption": "none" },
      "streamSettings": { "network": "ws", "wsSettings": { "path": "/vless" } }
    },
    {
      "tag": "vless-grpc",
      "port": 10012,
      "listen": "127.0.0.1",
      "protocol": "vless",
      "settings": { "clients": [], "decryption": "none" },
      "streamSettings": { "network": "grpc", "grpcSettings": { "serviceName": "vless" } }
    },
    {
      "tag": "vless-hu",
      "port": 10022,
      "listen": "127.0.0.1",
      "protocol": "vless",
      "settings": { "clients": [], "decryption": "none" },
      "streamSettings": { "network": "httpupgrade", "httpupgradeSettings": { "path": "/upvless" } }
    },
    {
      "tag": "trojan-ws",
      "port": 10003,
      "listen": "127.0.0.1",
      "protocol": "trojan",
      "settings": { "clients": [] },
      "streamSettings": { "network": "ws", "wsSettings": { "path": "/trojan" } }
    },
    {
      "tag": "trojan-grpc",
      "port": 10013,
      "listen": "127.0.0.1",
      "protocol": "trojan",
      "settings": { "clients": [] },
      "streamSettings": { "network": "grpc", "grpcSettings": { "serviceName": "trojan" } }
    },
    {
      "tag": "trojan-hu",
      "port": 10023,
      "listen": "127.0.0.1",
      "protocol": "trojan",
      "settings": { "clients": [] },
      "streamSettings": { "network": "httpupgrade", "httpupgradeSettings": { "path": "/uptrojan" } }
    },
    {
      "tag": "vmess-xh",
      "port": 10031,
      "listen": "127.0.0.1",
      "protocol": "vmess",
      "settings": { "clients": [] },
      "streamSettings": { "network": "xhttp", "xhttpSettings": { "path": "/xvmess/" } }
    },
    {
      "tag": "vless-xh",
      "port": 10032,
      "listen": "127.0.0.1",
      "protocol": "vless",
      "settings": { "clients": [], "decryption": "none" },
      "streamSettings": { "network": "xhttp", "xhttpSettings": { "path": "/xvless/" } }
    },
    {
      "tag": "trojan-xh",
      "port": 10033,
      "listen": "127.0.0.1",
      "protocol": "trojan",
      "settings": { "clients": [] },
      "streamSettings": { "network": "xhttp", "xhttpSettings": { "path": "/xtrojan/" } }
    },
    {
      "tag": "api",
      "port": 10085,
      "listen": "127.0.0.1",
      "protocol": "dokodemo-door",
      "settings": { "address": "127.0.0.1" }
    }
  ],
  "outbounds": [
    { "protocol": "freedom", "tag": "direct" },
    { "protocol": "blackhole", "tag": "blocked" },
    { "protocol": "freedom", "tag": "api" }
  ],
  "routing": {
    "rules": [
      { "type": "field", "inboundTag": ["api"], "outboundTag": "api" }
    ]
  }
}
CFG_EOF
  if command -v jq >/dev/null 2>&1; then
    local tmp="$XRAY_CFG.tmp"
    jq --argjson a "$keep_vmess_ws" --argjson b "$keep_vmess_grpc" --argjson c "$keep_vmess_hu"        --argjson d "$keep_vless_ws" --argjson e "$keep_vless_grpc" --argjson f "$keep_vless_hu"        --argjson g "$keep_trojan_ws" --argjson h "$keep_trojan_grpc" --argjson i "$keep_trojan_hu"        --argjson extra_out "$keep_outbounds" --argjson extra_rules "$keep_routing" '
      (.inbounds[] | select(.tag=="vmess-ws") | .settings.clients) = $a |
      (.inbounds[] | select(.tag=="vmess-grpc") | .settings.clients) = $b |
      (.inbounds[] | select(.tag=="vmess-hu") | .settings.clients) = $c |
      (.inbounds[] | select(.tag=="vless-ws") | .settings.clients) = $d |
      (.inbounds[] | select(.tag=="vless-grpc") | .settings.clients) = $e |
      (.inbounds[] | select(.tag=="vless-hu") | .settings.clients) = $f |
      (.inbounds[] | select(.tag=="trojan-ws") | .settings.clients) = $g |
      (.inbounds[] | select(.tag=="trojan-grpc") | .settings.clients) = $h |
      (.inbounds[] | select(.tag=="trojan-hu") | .settings.clients) = $i |
      .outbounds += $extra_out |
      .routing.rules += $extra_rules |
      (.inbounds[] | select(.protocol != "dokodemo-door") | .streamSettings.sockopt.trustedXForwardedFor) = ["CF-Connecting-IP","X-Forwarded-For"]
    ' "$XRAY_CFG" > "$tmp" 2>/dev/null && mv "$tmp" "$XRAY_CFG" || echo -e "${YELLOW}jq inject gagal, lanjut default${RESET}"
  fi
  # Real IP fixup juga untuk kasus tanpa jq (atau jq inject gagal): pastikan sockopt
  # trustedXForwardedFor tersedia supaya access.log xray mencatat IP asli klien (di balik Cloudflare).
  if command -v jq >/dev/null 2>&1; then
    local tmp2="$XRAY_CFG.tmp2"
    jq '
      (.inbounds[] | select(.protocol != "dokodemo-door") | .streamSettings.sockopt.trustedXForwardedFor) = ["CF-Connecting-IP","X-Forwarded-For"]
    ' "$XRAY_CFG" > "$tmp2" 2>/dev/null && mv "$tmp2" "$XRAY_CFG" || true
  fi
  chmod 644 "$XRAY_CFG" 2>/dev/null || true
  touch "$XRAY_LOGDIR/access.log" "$XRAY_LOGDIR/error.log" 2>/dev/null || true
  chmod 644 "$XRAY_LOGDIR/"*.log 2>/dev/null || true
  # Unit resmi Xray (XTLS/Xray-install) jalan sebagai User=xray/Group=xray,
  # BUKAN nobody. Installer resmi membuat /var/log/xray mode 700 xray:xray;
  # kalau kita chown nobody:nogroup, user xray tidak bisa buka access.log ->
  # xray MATI saat start: "app/log: failed to initialize access logger >
  # permission denied" (gejala: "Service xray gagal start" di installer).
  # Ikuti user/group dari unit asli; fallback nobody untuk unit lama.
  local _xu _xg
  _xu=$(sed -n 's/^[[:space:]]*User=[[:space:]]*//p' /etc/systemd/system/xray.service 2>/dev/null | head -1 | tr -d ' \r')
  [ -z "$_xu" ] && _xu=nobody
  _xg=$(sed -n 's/^[[:space:]]*Group=[[:space:]]*//p' /etc/systemd/system/xray.service 2>/dev/null | head -1 | tr -d ' \r')
  [ -z "$_xg" ] && _xg=$(id -gn "$_xu" 2>/dev/null || echo nogroup)
  chown "$_xu:$_xg" "$XRAY_LOGDIR" 2>/dev/null || true
  chown "$_xu:$_xg" "$XRAY_LOGDIR/"*.log 2>/dev/null || true
  echo -e "${GREEN}Config Xray ditulis: $XRAY_CFG (9 inbounds ws+grpc+hu)${RESET}"
}

validate_config() {
  local xbin="xray"
  [ -x "$XRAY_BIN" ] && xbin="$XRAY_BIN"
  command -v xray >/dev/null 2>&1 && xbin="xray"
  if command -v "$xbin" >/dev/null 2>&1 || [ -x "$xbin" ]; then
    echo -e "${CYAN}Validasi xray run -test -config $XRAY_CFG...${RESET}"
    # CATATAN: JANGAN `if ! ... | tee` — status pipeline = status tee (selalu 0),
    # jadi kegagalan xray run -test SELALU ketutup dan config rusak lolos.
    # `| tee || true` maupun `| tee || _rc=...` me-reset PIPESTATUS —
    # pakai _mt_step (tanpa ||, PIPESTATUS[0] tertangkap murni).
    if ! _mt_step "$xbin" run -test -config "$XRAY_CFG"; then
      echo -e "${RED}Validasi Xray gagal${RESET}"
      jq . "$XRAY_CFG" 2>&1 | head -n 50 || cat "$XRAY_CFG" | head -n 50
      return 1
    fi
    echo -e "${GREEN}Validasi Xray OK${RESET}"
  else
    echo -e "${YELLOW}Binary xray tidak ada, validasi via jq...${RESET}"
    if command -v jq >/dev/null 2>&1; then jq . "$XRAY_CFG" >/dev/null 2>&1 || die "Config JSON tidak valid" "Cek $XRAY_CFG dengan jq"
    else python3 -m json.tool "$XRAY_CFG" >/dev/null 2>&1 || die "Config JSON tidak valid" "Cek $XRAY_CFG"
    fi
    echo -e "${GREEN}JSON valid (xray binary belum ada)${RESET}"
  fi
}

enable_service() {
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Skip systemd enable (prefix set)${RESET}"
    mkdir -p "$BASE/etc/systemd/system" 2>/dev/null || true
    cat > "$BASE/etc/systemd/system/xray.service.sim" << 'SVC'
[Unit]
Description=mytunnel Xray
After=network.target
[Service]
Type=simple
ExecStart=/usr/local/bin/xray run -config /usr/local/etc/xray/config.json
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
SVC
    chmod 644 "$BASE/etc/systemd/system/xray.service.sim" 2>/dev/null || true
    return 0
  fi
  systemctl daemon-reload 2>/dev/null || true
  systemctl enable xray 2>/dev/null || systemctl enable xray.service 2>/dev/null || true
  systemctl restart xray 2>/dev/null || systemctl start xray 2>/dev/null || service xray restart 2>/dev/null || true
  sleep 1
  systemctl is-active xray >/dev/null 2>&1 || die "Service xray gagal start" "Cek journalctl -u xray -n 50 dan $XRAY_CFG"
  echo -e "${GREEN}Service xray aktif${RESET}"
  systemctl status xray --no-pager 2>/dev/null | head -n 20 || true
}

main() {
  echo -e "${CYAN}[xray] Setup Xray...${RESET}" | tee -a "$LOG" 2>/dev/null || true
  install_xray
  write_config
  validate_config || die "Validasi Xray gagal" "Cek $XRAY_CFG"
  enable_service
  echo -e "${GREEN}[xray] Selesai${RESET}" | tee -a "$LOG" 2>/dev/null || true
}
main "$@"

__EMBED_EOF__
chmod 755 "$ETC/setup/xray.sh"
# ── xray watchdog: config rusak -> restore backup valid + restart xray ──
# "Xray sering mati" biasanya config.json invalid setelah ditulis ulang
# (jq inject gagal / nginx.sh rewrite / cert reload). Guard menangani ini
# otomatis tiap 60 detik tanpa perlu user sadar.
cat > "$ETC/setup/xray-guard.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel xray-guard - dipanggil systemd timer tiap 60s. Diam bila xray sehat.
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
CFG="${BASE}/usr/local/etc/xray/config.json"
[ -n "$BASE" ] && exit 0   # test mode: no-op
XRAY_BIN=$(command -v xray 2>/dev/null || true)
[ -n "$XRAY_BIN" ] || XRAY_BIN=/usr/local/bin/xray
[ -x "$XRAY_BIN" ] || exit 0
_log(){ echo "[$(date '+%Y-%m-%d %H:%M:%S')] xray-guard: $1" >> "$LOG" 2>/dev/null || true; }
systemctl is-active --quiet xray && exit 0
_log "xray TIDAK aktif - investigasi"
# 1) config rusak? cari backup valid terbaru
if [ -f "$CFG" ] && ! "$XRAY_BIN" run -test -config "$CFG" >/dev/null 2>&1; then
  _log "config.json tidak valid - cari backup valid"
  for b in $(ls -t "$CFG".bak-* 2>/dev/null | head -10); do
    if "$XRAY_BIN" run -test -config "$b" >/dev/null 2>&1; then
      cp -a "$CFG" "$CFG.broken-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
      cp -a "$b" "$CFG" 2>/dev/null || true
      chmod 644 "$CFG" 2>/dev/null || true
      chown nobody:nogroup "$CFG" 2>/dev/null || true
      _log "config rusak -> restore dari $b"
      break
    fi
  done
fi
# 2) restart (jaring pengaman di atas Restart=always systemd)
if systemctl restart xray >/dev/null 2>&1; then
  sleep 2
  if systemctl is-active --quiet xray; then
    _log "xray direstart, aktif kembali"
    exit 0
  fi
fi
_log "GAGAL menghidupkan xray - cek: journalctl -u xray -n 50"
exit 1
__EMBED_EOF__
chmod 755 "$ETC/setup/xray-guard.sh"
if [ -z "${MYTUNNEL_PREFIX:-}" ]; then
  cat > /etc/systemd/system/mytunnel-xray-guard.service << 'SVCEOF'
[Unit]
Description=mytunnel Xray watchdog (restore config rusak + restart)
After=xray.service

[Service]
Type=oneshot
ExecStart=/etc/mytunnel/setup/xray-guard.sh

[Install]
WantedBy=multi-user.target
SVCEOF
  cat > /etc/systemd/system/mytunnel-xray-guard.timer << 'TMREOF'
[Unit]
Description=mytunnel Xray watchdog timer (60s)

[Timer]
OnBootSec=45
OnUnitActiveSec=60
AccuracySec=5s

[Install]
WantedBy=timers.target
TMREOF
  chmod 644 /etc/systemd/system/mytunnel-xray-guard.service /etc/systemd/system/mytunnel-xray-guard.timer
  systemctl daemon-reload 2>/dev/null || true
  systemctl enable --now mytunnel-xray-guard.timer 2>/dev/null || true
  echo -e "${GREEN}Xray watchdog terpasang (cek tiap 60s)${RESET}"
fi
cat > "$ETC/setup/nginx.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/nginx.sh - install & config Nginx (80 WS+HU + 443 TLS WS/HU/gRPC)
# shellcheck disable=SC1091,SC1090,SC2034,SC2155
set -e
# Helper lokal: script ini berdiri sendiri (tidak mewarisi _mt_step dari installer).
# `cmd | tee` selalu return status tee (0); ambil status asli dari PIPESTATUS[0].
_mt_step(){ "$@" 2>&1 | tee -a "$LOG" 2>/dev/null; return "${PIPESTATUS[0]}"; }
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
DOMAIN_FILE="$ETC/config/domain.txt"
CERT_CRT="$ETC/cert/fullchain.crt"
CERT_KEY="$ETC/cert/private.key"
NGINX_CONF_DIR="${BASE}/etc/nginx"
NGINX_SITE="$NGINX_CONF_DIR/conf.d/mytunnel.conf"
NGINX_MAIN="$NGINX_CONF_DIR/nginx.conf"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

# Baris edukasi (sumber/checksum/peringatan lisensi/backup) hanya dicetak saat
# skrip dipanggil MANUAL atau dengan MYTUNNEL_VERBOSE=1. Installer otomatis
# menyalakan MYTUNNEL_QUIET=1 supaya terminal hanya berisi proses instalasi.
_q() { [ "${MYTUNNEL_QUIET:-0}" = "1" ] && return 0; echo -e "$@"; }


die() { echo -e "${RED}✗ $1${RESET}" | tee -a "$LOG" 2>/dev/null || true; echo -e "${YELLOW}Penyebab: $2${RESET}" >&2; exit 1; }

get_domain() {
  if [ -f "$DOMAIN_FILE" ]; then head -1 "$DOMAIN_FILE" 2>/dev/null | tr -d ' \n' | tr '[:upper:]' '[:lower:]'; else echo ""; fi
}

# nginx >= 1.25.1: `listen ... ssl http2` DIDEPREKASI (warning tiap reload).
# Bentuk baru: `listen ... ssl;` lalu `http2 on;` di dalam server.
# Deteksi sekali, hasil: H2_STYLE=on|inline
H2_STYLE="inline"
_h2_style() {
  local v maj min
  v=$(nginx -v 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
  [ -n "$v" ] || { echo inline; return; }
  maj=${v%%.*}; v=${v#*.}; min=${v%%.*}
  if [ "${maj:-0}" -gt 1 ] || { [ "${maj:-0}" -eq 1 ] && [ "${min:-0}" -ge 25 ]; }; then
    echo on
  else
    echo inline
  fi
}
H2_STYLE=$(_h2_style)
# baris tambahan setelah daftar listen (kosong bila nginx lama)
_h2_line() { [ "$H2_STYLE" = "on" ] && printf '  http2 on;\n'; return 0; }
# daftar listen TLS untuk satu port, sesuai gaya http2 nginx yang terpasang.
# nginx lama: `listen ... ssl http2` (inline). nginx >= 1.25.1: `listen ... ssl`
# saja, dan `http2 on;` ditambahkan lewat _h2_line.
_https_listen() {
  local p="$1"
  if [ "$H2_STYLE" = "on" ]; then
    printf '  listen %s ssl;\n  listen [::]:%s ssl;\n' "$p" "$p"
  else
    printf '  listen %s ssl http2;\n  listen [::]:%s ssl http2;\n' "$p" "$p"
  fi
}

# pastikan modul stream tersedia + dimuat (blok `stream {}` butuh ini di 443)
ensure_nginx_stream() {
  # Debian/Ubuntu pakai --with-stream=dynamic: modul .so ada tapi tetap WAJIB
  # dimuat lewat load_module di nginx.conf. Deteksi "static compiled" secara ketat.
  if nginx -V 2>&1 | grep -q -- '--with-stream[^=]'; then return 0; fi
  if [ ! -f /usr/lib/nginx/modules/ngx_stream_module.so ]; then
    [ -n "$BASE" ] && return 0
    echo -e "${YELLOW}Modul stream nginx belum ada - memasang libnginx-mod-stream...${RESET}"
    DEBIAN_FRONTEND=noninteractive apt-get install -y libnginx-mod-stream >/dev/null 2>&1 || true
  fi
  [ -f /usr/lib/nginx/modules/ngx_stream_module.so ] || \
    die "modul nginx stream tidak bisa dipasang" "apt-get install -y libnginx-mod-stream"
  if ! grep -qs 'ngx_stream_module\.so' /etc/nginx/nginx.conf 2>/dev/null && ! { grep -rqs 'ngx_stream_module\.so' /etc/nginx/modules-enabled/ 2>/dev/null && grep -qsE 'include[[:space:]][^;]*modules-enabled' /etc/nginx/nginx.conf 2>/dev/null; }; then
    echo -e "${YELLOW}Menambahkan load_module ngx_stream_module.so...${RESET}"
    if grep -qE '^\\s*load_module' /etc/nginx/nginx.conf; then
      awk 'BEGIN{d=0} /^\\s*load_module/ && !d {print "load_module modules/ngx_stream_module.so;"; d=1} {print}' \
        /etc/nginx/nginx.conf > /etc/nginx/nginx.conf.new && mv -f /etc/nginx/nginx.conf.new /etc/nginx/nginx.conf
    else
      printf 'load_module modules/ngx_stream_module.so;\\n' | cat - /etc/nginx/nginx.conf > /etc/nginx/nginx.conf.new \
        && mv -f /etc/nginx/nginx.conf.new /etc/nginx/nginx.conf
    fi
    nginx -t >/dev/null 2>&1 || die "nginx.conf rusak setelah load_module" "Cek: nginx -t"
  fi
  return 0
}

# Tambah repo resmi nginx.org (mainline) supaya apt menarik versi terbaru dengan
# perbaikan CVE nginx 2026. Distro repo (Ubuntu 22.04) membekukan 1.18.0 yang rentan.
add_nginx_official_repo() {
  [ -n "$BASE" ] && return 0
  local codename arch
  codename=$(. /etc/os-release 2>/dev/null; echo "${VERSION_CODENAME:-}")
  [ -z "$codename" ] && return 0
  arch=$(dpkg --print-architecture 2>/dev/null || echo amd64)
  mkdir -p /usr/share/keyrings 2>/dev/null || true
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --max-time 20 https://nginx.org/keys/nginx_signing.key 2>/dev/null | gpg --dearmor -o /usr/share/keyrings/nginx-archive-keyring.gpg 2>/dev/null || true
  fi
  if [ ! -s /usr/share/keyrings/nginx-archive-keyring.gpg ]; then
    wget -qO- --timeout=20 https://nginx.org/keys/nginx_signing.key 2>/dev/null | gpg --dearmor -o /usr/share/keyrings/nginx-archive-keyring.gpg 2>/dev/null || true
  fi
  [ -s /usr/share/keyrings/nginx-archive-keyring.gpg ] || { echo -e "${YELLOW}Keyring nginx.org gagal diunduh - pakai repo distro${RESET}"; return 0; }
  echo "deb [signed-by=/usr/share/keyrings/nginx-archive-keyring.gpg arch=$arch] http://nginx.org/packages/${OS:-ubuntu} $codename nginx" > /etc/apt/sources.list.d/nginx.list 2>/dev/null || true
  apt-get update -y >/dev/null 2>&1 || true
}

# Update nginx + seluruh komponen mytunnel saat script dipanggil ulang (install
# di atas install lama = update). Juga tempat perbaikan CVE nginx 2026 otomatis.
update_nginx_cve() {
  [ -n "$BASE" ] && return 0
  command -v apt-get >/dev/null 2>&1 || return 0
  if command -v nginx >/dev/null 2>&1; then
    local cur; cur=$(nginx -v 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')
    echo -e "${CYAN}[nginx] Versi terpasang: $cur — cek update CVE...${RESET}"
    add_nginx_official_repo
    DEBIAN_FRONTEND=noninteractive apt-get install -y --only-upgrade nginx libnginx-mod-stream 2>/dev/null \
      || DEBIAN_FRONTEND=noninteractive apt-get install -y nginx 2>/dev/null || true
    local new; new=$(nginx -v 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')
    if [ "$cur" != "$new" ]; then
      echo -e "${GREEN}[nginx] Upgrade $cur -> $new (patch CVE nginx 2026)${RESET}"
      nginx -t 2>/dev/null && systemctl restart nginx 2>/dev/null || true
      echo "[$(date '+%Y-%m-%d %H:%M:%S')] nginx upgraded $cur -> $new (CVE 2026)" >> "$LOG" 2>/dev/null || true
    else
      echo -e "${GREEN}[nginx] Sudah versi terbaru ($cur)${RESET}"
    fi
  fi
}

install_nginx() {
  if command -v nginx >/dev/null 2>&1; then
    echo -e "${GREEN}Nginx sudah terinstall: $(nginx -v 2>&1)${RESET}"
    ensure_nginx_stream || true
    update_nginx_cve
    return 0
  fi
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi install nginx (skip apt)${RESET}"
    mkdir -p "$NGINX_CONF_DIR/conf.d" 2>/dev/null || true
    return 0
  fi
  echo -e "${CYAN}Install nginx...${RESET}"
  apt-get update -y >/dev/null 2>&1 || true
  # repo nginx.org lebih dulu: apt mengambil mainline terbaru (CVE 2026 terbarui)
  add_nginx_official_repo
  apt-get install -y nginx libnginx-mod-stream >/dev/null 2>&1 || apt-get install -y nginx >/dev/null 2>&1 || die "Gagal install nginx" "Cek apt dan koneksi"
  ensure_nginx_stream || true
  echo -e "${GREEN}Nginx terinstall${RESET}"
}

write_config() {
  local domain pf tls_ports nontls_ports any_ports config_port http_listens https_listens
  domain=$(get_domain)
  # Domain belum di-set (install dilewati): nginx pakai IP VPS sebagai
  # server_name. Ganti domain asli nanti: menu 6 -> 9 Change Domain VPS.
  if [ -z "$domain" ] || [ "$domain" = "-" ]; then
    domain=$(curl -s4 --max-time 5 https://api.ipify.org 2>/dev/null | tr -d ' \n')
    [ -z "$domain" ] && domain=$(hostname -I 2>/dev/null | awk '{print $1}')
    [ -z "$domain" ] && domain="_"
    echo -e "${YELLOW}Domain belum diset - nginx sementara pakai: $domain${RESET}"
    echo -e "${YELLOW}Set domain nanti: menu -> 6 FEATURES -> 9 Change Domain VPS${RESET}"
  fi
  pf="$ETC/config/ports.conf"
  # shellcheck disable=SC1090
  [ -f "$pf" ] && . "$pf" 2>/dev/null || true
  tls_ports="${TLS_PORT:-443}"
  nontls_ports="${NONTLS_PORT:-80}"
  any_ports="${ANY_PORT:-}"
  config_port="${CONFIG_PORT:-81}"
  # build listen directives dedup (keep order, unique)
  http_listens=""
  https_listens=""
  # dedupe helper via associative seen
  declare -A _seen_http=() _seen_https=()
  for _p in $(echo "$nontls_ports" | tr ',' ' '); do
    _p=$(echo "$_p" | tr -d ' ' | cut -d'-' -f1)
    case "$_p" in ''|*[!0-9]*) continue;; esac
    _lp="$_p"; [ "$_p" = "80" ] && _lp=8080
    if [ -z "${_seen_http[$_lp]:-}" ]; then
      _seen_http[$_lp]=1
      if [ "$_p" = "80" ]; then
        http_listens="${http_listens}  listen 8080 default_server;
  listen [::]:8080 default_server;
"
      else
        http_listens="${http_listens}  listen $_p;
  listen [::]:$_p;
"
      fi
    fi
  done
  for _p in $(echo "$any_ports" | tr ',' ' '); do
    _p=$(echo "$_p" | tr -d ' ' | cut -d'-' -f1)
    case "$_p" in ''|*[!0-9]*) continue;; esac
    _lp="$_p"; [ "$_p" = "80" ] && _lp=8080
    if [ -z "${_seen_http[$_lp]:-}" ]; then
      _seen_http[$_lp]=1
      http_listens="${http_listens}  listen $_p;
  listen [::]:$_p;
"
    fi
  done
  for _p in $(echo "$tls_ports" | tr ',' ' '); do
    _p=$(echo "$_p" | tr -d ' ' | cut -d'-' -f1)
    case "$_p" in ''|*[!0-9]*) continue;; esac
    if [ -z "${_seen_https[$_p]:-}" ]; then
      _seen_https[$_p]=1
      https_listens="${https_listens}$(_https_listen "$_p")
"
    fi
  done
  # fallback if empty
  [ -n "$http_listens" ] || http_listens="  listen 8080 default_server;
  listen [::]:8080 default_server;
"
  [ -n "$https_listens" ] || https_listens="$(_https_listen 443)
"
  # jika stunnel aktif di 443, jangan listen 443 di nginx (avoid bind conflict)
  if [ -z "$BASE" ] && ss -tlnp 2>/dev/null | grep -q ":443 "; then
    if systemctl is-active --quiet stunnel4 2>/dev/null || ss -tlnp 2>/dev/null | grep -q "stunnel"; then
      https_listens=$(echo "$https_listens" | grep -v "  listen 443" | grep -v "  listen \[::\]:443" || true)
      [ -z "$https_listens" ] && https_listens="$(_https_listen 8443)
"
      echo -e "${YELLOW}Stunnel terdeteksi di 443, nginx skip listen 443 -> $(echo "$https_listens" | tr -d '\n' | cut -c1-80)${RESET}" | head -n 5
    fi
  fi
  declare _www_root="/var/www/html"
  [ -n "$BASE" ] && _www_root="${BASE}/var/www/html"
  mkdir -p "$_www_root" 2>/dev/null || true
  if [ ! -f "$CERT_CRT" ] || [ ! -f "$CERT_KEY" ]; then
    if [ -n "$BASE" ]; then
      echo -e "${YELLOW}[TEST MODE] Cert belum ada, buat dummy agar nginx -t lewat${RESET}"
      mkdir -p "$(dirname "$CERT_CRT")" 2>/dev/null || true
      if command -v openssl >/dev/null 2>&1; then
        openssl req -x509 -nodes -days 90 -newkey rsa:2048 -keyout "$CERT_KEY" -out "$CERT_CRT" -subj "/CN=$domain" >/dev/null 2>&1 || true
      else
        echo "dummy" > "$CERT_CRT"; echo "dummy" > "$CERT_KEY"
      fi
      chmod 600 "$CERT_KEY" 2>/dev/null || true; chmod 644 "$CERT_CRT" 2>/dev/null || true
    else
      die "Sertifikat tidak ditemukan: $CERT_CRT" "Jalankan setup/cert.sh dulu"
    fi
  fi
  mkdir -p "$NGINX_CONF_DIR/conf.d" "$(dirname "$NGINX_SITE")" 2>/dev/null || true
  # shared locations include — biar 80 (non-TLS) dan 8443 (TLS) tidak bisa berbeda
  local LOC_INC="$NGINX_CONF_DIR/conf.d/mytunnel-locations.inc"
  cat > "$LOC_INC" << 'LOC_EOF'
location = /vmess {
  proxy_pass http://127.0.0.1:10001;
  proxy_http_version 1.1;
  proxy_set_header Upgrade $http_upgrade;
  proxy_set_header Connection $connection_upgrade;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $cf_ip;
  proxy_set_header X-Forwarded-For $cf_ip;
  proxy_read_timeout 3600s;
  proxy_buffering off;
  proxy_send_timeout 3600s;
}
# Exact-match location only. Map /whatever to Xray's /vmess endpoint via proxy_pass URI;
# avoid rewrite rules whose regex may accidentally match extra path variants.
location = /whatever {
  proxy_pass http://127.0.0.1:10001/vmess;
  proxy_http_version 1.1;
  proxy_set_header Upgrade $http_upgrade;
  proxy_set_header Connection $connection_upgrade;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $cf_ip;
  proxy_set_header X-Forwarded-For $cf_ip;
  proxy_read_timeout 3600s;
  proxy_buffering off;
  proxy_send_timeout 3600s;
}
location = /vless {
  proxy_pass http://127.0.0.1:10002;
  proxy_http_version 1.1;
  proxy_set_header Upgrade $http_upgrade;
  proxy_set_header Connection $connection_upgrade;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $cf_ip;
  proxy_set_header X-Forwarded-For $cf_ip;
  proxy_read_timeout 3600s;
  proxy_buffering off;
  proxy_send_timeout 3600s;
}
location = /trojan {
  proxy_pass http://127.0.0.1:10003;
  proxy_http_version 1.1;
  proxy_set_header Upgrade $http_upgrade;
  proxy_set_header Connection $connection_upgrade;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $cf_ip;
  proxy_set_header X-Forwarded-For $cf_ip;
  proxy_read_timeout 3600s;
  proxy_buffering off;
  proxy_send_timeout 3600s;
}
location = /upvmess {
  proxy_pass http://127.0.0.1:10021;
  proxy_http_version 1.1;
  proxy_set_header Upgrade $http_upgrade;
  proxy_set_header Connection $connection_upgrade;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $cf_ip;
  proxy_set_header X-Forwarded-For $cf_ip;
  proxy_read_timeout 3600s;
  proxy_buffering off;
  proxy_send_timeout 3600s;
}
location = /upvless {
  proxy_pass http://127.0.0.1:10022;
  proxy_http_version 1.1;
  proxy_set_header Upgrade $http_upgrade;
  proxy_set_header Connection $connection_upgrade;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $cf_ip;
  proxy_set_header X-Forwarded-For $cf_ip;
  proxy_read_timeout 3600s;
  proxy_buffering off;
  proxy_send_timeout 3600s;
}
location = /uptrojan {
  proxy_pass http://127.0.0.1:10023;
  proxy_http_version 1.1;
  proxy_set_header Upgrade $http_upgrade;
  proxy_set_header Connection $connection_upgrade;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $cf_ip;
  proxy_set_header X-Forwarded-For $cf_ip;
  proxy_read_timeout 3600s;
  proxy_buffering off;
  proxy_send_timeout 3600s;
}
location = /ssh-ws {
  proxy_pass http://127.0.0.1:10004;
  proxy_http_version 1.1;
  proxy_set_header Upgrade $http_upgrade;
  proxy_set_header Connection $connection_upgrade;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $cf_ip;
  proxy_set_header X-Forwarded-For $cf_ip;
  proxy_read_timeout 3600s;
  proxy_buffering off;
  proxy_send_timeout 3600s;
}
# XHTTP (SplitHTTP): path WAJIB trailing slash — Xray menolak tanpa itu (404).
# Prefix location (bukan exact) karena klien XHTTP mengakses sub-path
# /xproto/<uuid> untuk upload/download stream. proxy_pass TANPA URI agar
# path apa adanya diteruskan ke Xray.
location /xvmess/ {
  proxy_pass http://127.0.0.1:10031;
  proxy_http_version 1.1;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $cf_ip;
  proxy_set_header X-Forwarded-For $cf_ip;
  proxy_read_timeout 3600s;
  proxy_buffering off;
  proxy_send_timeout 3600s;
  proxy_request_buffering off;
  chunked_transfer_encoding on;
}
location /xvless/ {
  proxy_pass http://127.0.0.1:10032;
  proxy_http_version 1.1;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $cf_ip;
  proxy_set_header X-Forwarded-For $cf_ip;
  proxy_read_timeout 3600s;
  proxy_buffering off;
  proxy_send_timeout 3600s;
  proxy_request_buffering off;
  chunked_transfer_encoding on;
}
location /xtrojan/ {
  proxy_pass http://127.0.0.1:10033;
  proxy_http_version 1.1;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $cf_ip;
  proxy_set_header X-Forwarded-For $cf_ip;
  proxy_read_timeout 3600s;
  proxy_buffering off;
  proxy_send_timeout 3600s;
  proxy_request_buffering off;
  chunked_transfer_encoding on;
}
LOC_EOF
  chmod 644 "$LOC_INC" 2>/dev/null || true
  # mytunnel realip: $cf_ip HARUS terdefinisi (dipakai mytunnel-locations.inc),
  # bukan hanya di test-mode ($BASE). Bug produksi: blok map hanya ditulis di cabang
  # [ -n "$BASE" ], jadi di VPS nyata nginx.conf distro tanpa $cf_ip -> nginx gagal start.
  # Heredoc ber-quote: $ bebas tanpa escaping (anti regressi $ ter-expand kosong).
  local REALIP_INC="$NGINX_CONF_DIR/conf.d/mytunnel-realip.conf"
  cat > "$REALIP_INC" << 'REALIP_EOF'
# IP klien asli: Cloudflare / proxy tepercaya menulis ulang $remote_addr.
# real_ip hanya berlaku untuk sumber di set_real_ip_from, jadi header
# CF-Connecting-IP dari klien langsung TIDAK bisa dipalsukan.
set_real_ip_from 173.245.48.0/20;
set_real_ip_from 103.21.244.0/22;
set_real_ip_from 103.22.200.0/22;
set_real_ip_from 103.31.4.0/22;
set_real_ip_from 141.101.64.0/18;
set_real_ip_from 108.162.192.0/18;
set_real_ip_from 190.93.240.0/20;
set_real_ip_from 188.114.96.0/20;
set_real_ip_from 197.234.240.0/22;
set_real_ip_from 198.41.128.0/17;
set_real_ip_from 162.158.0.0/15;
set_real_ip_from 104.16.0.0/13;
set_real_ip_from 104.24.0.0/14;
set_real_ip_from 172.64.0.0/13;
set_real_ip_from 131.0.72.0/22;
set_real_ip_from 2400:cb00::/32;
set_real_ip_from 2606:4700::/32;
set_real_ip_from 2803:f800::/32;
set_real_ip_from 2405:b500::/32;
set_real_ip_from 2405:8100::/32;
set_real_ip_from 2a06:98c0::/29;
set_real_ip_from 2c0f:f248::/32;
real_ip_header CF-Connecting-IP;
real_ip_recursive on;

# $cf_ip dipakai mytunnel-locations.inc (X-Real-IP / X-Forwarded-For ke Xray).
# Setelah real_ip, $remote_addr SUDAH IP klien -> map ini tidak mempercayai
# header apa pun dari klien langsung.
log_format realip '$remote_addr - $cf_ip [$time_local] "$request" $status $body_bytes_sent "$http_user_agent"';
# Sumber IP klien, berurutan:
#   1) PROXY protocol dari nginx stream 443 (backend 9443/8444, peer 127.0.0.1)
#   2) X-Real-IP dari mux lokal (httpmux :80 / tlsmux), peer 127.0.0.1
#   3) $remote_addr (koneksi langsung ke 8443; sudah ditulis ulang real_ip CF)
map "$remote_addr|$proxy_protocol_addr|$http_x_real_ip" $mt_peer {
  "~^127\.0\.0\.1\|(?<pp>[0-9a-fA-F.:]+)\|"   $pp;
  "~^127\.0\.0\.1\|\|(?<mx>[0-9a-fA-F.:]+)$"  $mx;
  default                                        $remote_addr;
}
# Lewat stream 443 / httpmux peer nginx selalu 127.0.0.1, jadi real_ip di atas tak
# berlaku dan $mt_peer = IP edge Cloudflare. CF-Connecting-IP dipakai HANYA bila
# $mt_peer memang milik Cloudflare; dari klien langsung header itu diabaikan.
geo $mt_peer $mt_peer_cf {
  default 0;
  173.245.48.0/20 1; 103.21.244.0/22 1; 103.22.200.0/22 1; 103.31.4.0/22 1;
  141.101.64.0/18 1; 108.162.192.0/18 1; 190.93.240.0/20 1; 188.114.96.0/20 1;
  197.234.240.0/22 1; 198.41.128.0/17 1; 162.158.0.0/15 1; 104.16.0.0/13 1;
  104.24.0.0/14 1; 172.64.0.0/13 1; 131.0.72.0/22 1;
  2400:cb00::/32 1; 2606:4700::/32 1; 2803:f800::/32 1; 2405:b500::/32 1;
  2405:8100::/32 1; 2a06:98c0::/29 1; 2c0f:f248::/32 1;
}
map "$mt_peer_cf|$http_cf_connecting_ip" $cf_ip {
  "~^1\|(?<cc>[0-9a-fA-F.:]+)$"  $cc;
  default                        $mt_peer;
}
access_log /var/log/nginx/access.log realip;
REALIP_EOF
  chmod 644 "$REALIP_INC" 2>/dev/null || true
  if [ -f "$NGINX_SITE" ]; then
    local bak
    bak="$NGINX_SITE.bak-$(date +%Y%m%d-%H%M%S)"
    cp -a "$NGINX_SITE" "$bak" 2>/dev/null || true
    _q "${YELLOW}Backup nginx conf: $bak${RESET}"
  fi
  if [ -n "$BASE" ]; then
    mkdir -p "$(dirname "$NGINX_MAIN")" 2>/dev/null || true
    if [ ! -f "$NGINX_MAIN" ]; then
      cat > "$NGINX_MAIN" << 'MAIN_EOF'
user www-data;
worker_processes auto;
# NOTE: map $cf_ip + log_format realip + access_log realip ada di conf.d/mytunnel-realip.conf
# (satu sumber). Jangan tulis duplikat di sini - nginx menolak log_format/map dobel.
pid /run/nginx.pid;
include /etc/nginx/modules-enabled/*.conf;
worker_rlimit_nofile 65535;
events { worker_connections 16384; }
http {
  sendfile on;
  include /etc/nginx/mime.types;
  default_type application/octet-stream;
  # access_log realip dipasang di conf.d/mytunnel.conf SETELAH log_format realip
  # didefinisikan di sana; mendahului include di sini -> unknown log format.
  error_log /var/log/nginx/error.log;
  include /etc/nginx/conf.d/*.conf;
}
MAIN_EOF
      if ! grep -q "${BASE}/etc/nginx" "$NGINX_MAIN" 2>/dev/null; then
        sed -i "s|/etc/nginx|${BASE}/etc/nginx|g; s|/var/log/nginx|${BASE}/var/log/nginx|g; s|/run/nginx.pid|${BASE}/run/nginx.pid|g" "$NGINX_MAIN" 2>/dev/null || true
      fi
      sed -i "s|include /etc/nginx/mime.types|include ${BASE}/etc/nginx/mime.types|g" "$NGINX_MAIN" 2>/dev/null || true
      chmod 644 "$NGINX_MAIN" 2>/dev/null || true
      mkdir -p "${BASE}/var/log/nginx" "${BASE}/run" 2>/dev/null || true
      if [ ! -f "$NGINX_CONF_DIR/mime.types" ] && [ -f /etc/nginx/mime.types ]; then cp /etc/nginx/mime.types "$NGINX_CONF_DIR/mime.types" 2>/dev/null || true; fi
      if [ ! -f "$NGINX_CONF_DIR/mime.types" ]; then mkdir -p "$NGINX_CONF_DIR" && echo 'types { }' > "$NGINX_CONF_DIR/mime.types" 2>/dev/null || true; fi
    fi
  fi

  cat > "$NGINX_SITE" << CFG_EOF
map \$http_upgrade \$connection_upgrade {
  default upgrade;
  ''      close;
}

# HTTP (80,8080,ANY) - WS + HTTPUpgrade non-TLS (ports dari ports.conf)
server {
$http_listens
  server_name $domain vplay.iflix.com *.iflix.com _;

  location ^~ /.well-known/acme-challenge/ {
    default_type "text/plain";
    root /var/www/html;
  }

  include $NGINX_CONF_DIR/conf.d/mytunnel-locations.inc;

  # gRPC also on plain HTTP (h2c) for :80/:8080 fallback — allow gun via 80
  location ~ ^/vmess/.* {
    grpc_pass grpc://127.0.0.1:10011;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
  }
  location ~ ^/vless/.* {
    grpc_pass grpc://127.0.0.1:10012;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
  }
  location ~ ^/trojan/.* {
    grpc_pass grpc://127.0.0.1:10013;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
  }
  location = /vmess.Tun {
    grpc_pass grpc://127.0.0.1:10011;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
  }
  location = /vless.Tun {
    grpc_pass grpc://127.0.0.1:10012;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
  }
  location = /trojan.Tun {
    grpc_pass grpc://127.0.0.1:10013;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
  }

  location / {
    error_page 418 = @sshws;
    if (\$http_upgrade ~* websocket) { return 418; }
    default_type text/html;
    return 204;
  }
  location @sshws {
    proxy_pass http://127.0.0.1:10004;
    proxy_http_version 1.1;
    proxy_set_header Upgrade \$http_upgrade;
    proxy_set_header Connection \$connection_upgrade;
    proxy_set_header Host \$host;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;
    proxy_buffering off;
    proxy_request_buffering off;
  }
}

# HTTPS (443,8443) - TLS + WS + HTTPUpgrade + gRPC (http2 wajib, ports dari ports.conf)
server {
$https_listens$(_h2_line)
  server_name $domain vplay.iflix.com *.iflix.com _;

  ssl_certificate $CERT_CRT;
  ssl_certificate_key $CERT_KEY;
  ssl_protocols TLSv1.2 TLSv1.3;
  ssl_prefer_server_ciphers on;
  ssl_ciphers ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305:DHE-RSA-AES128-GCM-SHA256:DHE-RSA-AES256-GCM-SHA384;
  ssl_session_cache shared:SSL:10m;
  ssl_session_timeout 10m;

  add_header X-Frame-Options DENY always;
  add_header X-Content-Type-Options nosniff always;

  include $NGINX_CONF_DIR/conf.d/mytunnel-locations.inc;

  # gRPC - wajib http2, path /<serviceName>/Tun (client pakai mode gun)
  location ~ ^/vmess/.* {
    grpc_pass grpc://127.0.0.1:10011;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
  }
  location ~ ^/vless/.* {
    grpc_pass grpc://127.0.0.1:10012;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
  }
  location ~ ^/trojan/.* {
    grpc_pass grpc://127.0.0.1:10013;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
  }
  # fallback exact serviceName tanpa trailing (beberapa client)
  location = /vmess.Tun {
    grpc_pass grpc://127.0.0.1:10011;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
  }
  location = /vless.Tun {
    grpc_pass grpc://127.0.0.1:10012;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
  }
  location = /trojan.Tun {
    grpc_pass grpc://127.0.0.1:10013;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
  }

  location / {
    error_page 418 = @sshws;
    if (\$http_upgrade ~* websocket) { return 418; }
    default_type text/html;
    return 404 'Not Found - Use /vmess /vless /trojan /upvmess or gRPC';
  }
  location @sshws {
    proxy_pass http://127.0.0.1:10004;
    proxy_http_version 1.1;
    proxy_set_header Upgrade \$http_upgrade;
    proxy_set_header Connection \$connection_upgrade;
    proxy_set_header Host \$host;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;
    proxy_buffering off;
    proxy_request_buffering off;
  }
}

# Config zip (port $config_port) - myvpn-config.zip (OpenVPN Langkah 3)
# Port ini hanya menyajikan SATU file. autoindex dimatikan: daftar isi
# /var/www/html tidak boleh bocor (pernah aktif dan mengekspos seluruh direktori).
server {
  listen $config_port;
  listen [::]:$config_port;
  server_name $domain vplay.iflix.com *.iflix.com _;
  root $_www_root;
  # default: tutup semua selain file yang diizinkan
  location / {
    return 404;
  }
  location = /myvpn-config.zip {
    root $_www_root;
    add_header Content-Disposition 'attachment; filename="myvpn-config.zip"';
    add_header X-Content-Type-Options nosniff always;
    limit_except GET HEAD { deny all; }
  }
}
CFG_EOF
  chmod 644 "$NGINX_SITE" 2>/dev/null || true
  echo -e "${GREEN}Nginx config ditulis: $NGINX_SITE (WS+HU+gRPC)${RESET}"
}

validate_config() {
  local nginx_bin="nginx"
  [ -n "$BASE" ] && [ -x "$NGINX_CONF_DIR/../bin/nginx" ] && nginx_bin="$NGINX_CONF_DIR/../bin/nginx"
  if command -v nginx >/dev/null 2>&1; then
    local flag="-t"
    if [ -n "$BASE" ]; then
      if [ -f "$NGINX_MAIN" ]; then
        echo -e "${CYAN}Validasi nginx -t -c $NGINX_MAIN ...${RESET}"
        if ! _mt_step nginx -t -c "$NGINX_MAIN"; then
          echo -e "${YELLOW}nginx -t dengan prefix gagal, cek $NGINX_SITE${RESET}"
          nginx -t 2>&1 | head -n 20 || true
          grep -q "ssl_certificate" "$NGINX_SITE" || die "Nginx config tidak mengandung ssl_certificate" "Cek $NGINX_SITE"
          grep -q "proxy_pass" "$NGINX_SITE" || die "Nginx config tidak mengandung proxy_pass" "Cek $NGINX_SITE"
          grep -q "grpc_pass" "$NGINX_SITE" || die "Nginx config tidak mengandung grpc_pass" "Cek $NGINX_SITE"
          echo -e "${YELLOW}Skip strict nginx -t di test mode, lanjut (file ada)${RESET}"
          return 0
        fi
      else
        nginx -t 2>&1 | tee -a "$LOG" || true
      fi
    else
      echo -e "${CYAN}Validasi nginx -t...${RESET}"
      nginx -t 2>&1 | tee -a "$LOG" || die "nginx -t gagal" "Cek $NGINX_SITE dan $CERT_CRT/$CERT_KEY"
    fi
    echo -e "${GREEN}nginx -t OK${RESET}"
  else
    echo -e "${YELLOW}nginx binary tidak ada, validasi via grep...${RESET}"
    grep -q "ssl_certificate" "$NGINX_SITE" || die "Nginx config tidak valid" "Cek $NGINX_SITE"
    grep -q "proxy_pass http://127.0.0.1:1000" "$NGINX_SITE" || die "Nginx config proxy tidak ditemukan" "Cek $NGINX_SITE"
    grep -q "grpc_pass" "$NGINX_SITE" || die "Nginx grpc_pass tidak ditemukan" "Cek $NGINX_SITE"
    echo -e "${GREEN}Nginx config ada (binary belum ada)${RESET}"
  fi
}

enable_service() {
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Skip systemd reload nginx${RESET}"
    mkdir -p "$BASE/etc/systemd/system" 2>/dev/null || true
    echo "nginx simulated" > "$BASE/var/log/nginx-sim.log" 2>/dev/null || true
    chmod 644 "$BASE/var/log/nginx-sim.log" 2>/dev/null || true
    chmod 644 "$BASE/var/log"/*.sim.log 2>/dev/null || true
    chmod 644 "$BASE/var/log/ufw-sim.log" 2>/dev/null || true
    return 0
  fi
  systemctl daemon-reload 2>/dev/null || true
  # unit bisa ter-mask dari instalasi versi lama -> enable/reload akan gagal senyap
  systemctl is-enabled nginx 2>/dev/null | grep -q '^masked' && systemctl unmask nginx >/dev/null 2>&1 || true
  systemctl enable nginx 2>/dev/null || true
  systemctl reload nginx 2>/dev/null || systemctl restart nginx 2>/dev/null || service nginx restart 2>/dev/null || nginx -s reload 2>/dev/null || true
  sleep 1
  systemctl is-active nginx >/dev/null 2>&1 || die "Service nginx gagal start" "Cek journalctl -u nginx -n 50 dan nginx -t"
  echo -e "${GREEN}Service nginx aktif${RESET}"
  systemctl status nginx --no-pager 2>/dev/null | head -n 20 || true
}

main() {
  echo -e "${CYAN}[nginx] Setup Nginx...${RESET}" | tee -a "$LOG" 2>/dev/null || true
  install_nginx
  write_config
  validate_config || die "Validasi nginx gagal" "Cek $NGINX_SITE"
  enable_service
  # PENTING: write_config menulis ulang mytunnel.conf dari template (hanya 8080/8443/81).
  # Tanpa ini, listener 8444 (gRPC/h2) & 127.0.0.1:9443 (WS TLS) HILANG setiap kali
  # nginx.sh dijalankan ulang (mis. ganti domain / proto create) -> 443 tak lagi
  # melayani h2/WS dan semua vmess/vless/trojan/ssh-ws mati. Panggil migration
  # final-443 di sini agar idempotent & selalu konsisten.
  _f443="${BASE:-/root}/configure-final-443.sh"
  [ -f "$_f443" ] || _f443="/root/configure-final-443.sh"
  if [ ! -f "${BASE:+$BASE}/etc/stunnel/stunnel.conf" ]; then
    echo -e "${CYAN}[nginx] Route 443 ditunda: stunnel belum terpasang (tahap 9b)${RESET}" | tee -a "$LOG" 2>/dev/null || true
  elif [ -f "$_f443" ]; then
    echo -e "${CYAN}[nginx] Pasang ulang route 443 (8444 gRPC/h2 + 9443 WS)...${RESET}" | tee -a "$LOG" 2>/dev/null || true
    bash "$_f443" 2>&1 | tee -a "$LOG" | tail -n 8 || \
      echo -e "${YELLOW}Route 443 gagal dipasang; jalankan manual: bash $_f443${RESET}" | tee -a "$LOG" 2>/dev/null || true
  else
    echo -e "${YELLOW}configure-final-443.sh tidak ditemukan - 8444/9443 belum dipasang${RESET}" | tee -a "$LOG" 2>/dev/null || true
  fi
  echo -e "${GREEN}[nginx] Selesai${RESET}" | tee -a "$LOG" 2>/dev/null || true
}
main "$@"

__EMBED_EOF__
chmod 755 "$ETC/setup/nginx.sh"
cat > "$ETC/setup/dropbear.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/dropbear.sh - Dropbear 109,143 + OpenSSH 22 + banner
# shellcheck disable=SC1091,SC1090
set -e
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
DB_CONF="${BASE}/etc/default/dropbear"
BANNER_SRC="$ETC/config/banner.txt"
BANNER_DST="${BASE}/etc/mytunnel/banner.txt"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

die() { echo -e "${RED}✗ $1${RESET}" | tee -a "$LOG" 2>/dev/null || true; echo -e "${YELLOW}Penyebab: $2${RESET}" >&2; exit 1; }

ensure_shell() {
  grep -qx "/bin/false" "${BASE}/etc/shells" 2>/dev/null || grep -qx "/bin/false" /etc/shells 2>/dev/null || {
    if [ -n "$BASE" ]; then
      mkdir -p "${BASE}/etc" 2>/dev/null || true
      echo "/bin/false" >> "${BASE}/etc/shells" 2>/dev/null || true
    else
      echo "/bin/false" >> /etc/shells 2>/dev/null || true
    fi
  }
  echo -e "${GREEN}Shell /bin/false OK${RESET}"
}

ensure_banner() {
  mkdir -p "$(dirname "$BANNER_SRC")" "$(dirname "$BANNER_DST")" 2>/dev/null || true
  if [ ! -f "$BANNER_SRC" ]; then
    cat > "$BANNER_SRC" << 'BNR'
  SUNEK VPN - No hacking, use legally
BNR
    chmod 644 "$BANNER_SRC" 2>/dev/null || true
  fi
  mkdir -p "$(dirname "${BASE}/etc/dropbear/banner")" 2>/dev/null || true
  cp -a "$BANNER_SRC" "${BASE}/etc/dropbear/banner" 2>/dev/null || cp -a "$BANNER_SRC" "$BANNER_DST" 2>/dev/null || true
  # also ensure /etc/dropbear/banner for real mode
  if [ -z "$BASE" ]; then
    mkdir -p /etc/dropbear 2>/dev/null || true
    cp -a "$BANNER_SRC" /etc/dropbear/banner 2>/dev/null || true
  fi
}

install_dropbear() {
  # Dropbear WAJIB 2019.78 (bukan 2020+/apt). v2020+ mengubah perilaku banner &
  # format yang dipakai klien tunneling (HTTP Custom dkk). apt Ubuntu 22.04
  # memberi 2020.81 -> tidak boleh dipakai. Build dari source resmi.
  if [ -x /usr/sbin/dropbear ] && /usr/sbin/dropbear -V 2>&1 | grep -q 'v2019\.'; then
    echo -e "${GREEN}Dropbear 2019 sudah terpasang: $(/usr/sbin/dropbear -V 2>&1 | head -1)${RESET}"
    return 0
  fi
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi install dropbear${RESET}"
    mkdir -p "${BASE}/usr/sbin" "${BASE}/etc/default" 2>/dev/null || true
    cat > "${BASE}/usr/sbin/dropbear" << 'STUB'
#!/bin/bash
echo "dropbear stub"
STUB
    chmod +x "${BASE}/usr/sbin/dropbear" 2>/dev/null || true
    return 0
  fi
  echo -e "${CYAN}Install Dropbear 2019.78 dari source...${RESET}"
  # bzip2 + toolchain: kalau salah satu tidak ada, build gagal dengan pesan
  # menyesatkan ("Extract Dropbear gagal" / "Build gagal"). Pasang & buktikan.
  local _need=""
  command -v gcc >/dev/null 2>&1 || _need="$_need build-essential"
  command -v bzip2 >/dev/null 2>&1 || _need="$_need bzip2"
  dpkg -s zlib1g-dev >/dev/null 2>&1 || _need="$_need zlib1g-dev"
  if [ -n "$_need" ]; then
    echo -e "${CYAN}Pasang dependensi build:$_need${RESET}"
    # shellcheck disable=SC2086
    apt-get update -y >/dev/null 2>&1 || true
    # shellcheck disable=SC2086
    apt-get install -y $_need 2>&1 | tail -n 3 || true
  fi
  command -v gcc >/dev/null 2>&1 || die "gcc tidak tersedia" "apt-get install -y build-essential"
  command -v bzip2 >/dev/null 2>&1 || die "bzip2 tidak tersedia" "apt-get install -y bzip2 (dipakai tar -xjf)"
  dpkg -s zlib1g-dev >/dev/null 2>&1 || die "zlib1g-dev tidak tersedia" "apt-get install -y zlib1g-dev"

  # GCC 10+ default -fno-common: dropbear 2019 gagal link tanpa -fcommon.
  local db_cflags=""
  if gcc -dumpversion 2>/dev/null | cut -d. -f1 | grep -qE '^([1-9][0-9]+)$'; then db_cflags="-fcommon"; fi

  local _dbtmp _ok=0
  _dbtmp=$(mktemp -d) || die "mktemp gagal" "Cek /tmp"
  local _m
  for _m in "https://matt.ucc.asn.au/dropbear/releases" "https://dropbear.nl/mirror/releases"; do
    if curl -fsSL --max-time 120 "$_m/dropbear-2019.78.tar.bz2" -o "$_dbtmp/db.tar.bz2" 2>/dev/null \
       || wget -q -T 120 -O "$_dbtmp/db.tar.bz2" "$_m/dropbear-2019.78.tar.bz2" 2>/dev/null; then
      local _got
      _got=$(sha256sum "$_dbtmp/db.tar.bz2" 2>/dev/null | awk '{print $1}')
      if [ "$_got" = "525965971272270995364a0eb01f35180d793182e63dd0b0c3eb0292291644a4" ]; then _ok=1; break; fi
      echo -e "${YELLOW}Checksum mirror $_m tidak cocok, coba mirror lain${RESET}"
    fi
  done
  [ "$_ok" = "1" ] || die "Unduh Dropbear 2019.78 gagal/checksum salah" "Cek koneksi ke matt.ucc.asn.au atau dropbear.nl"
  tar -xjf "$_dbtmp/db.tar.bz2" -C "$_dbtmp" 2>/dev/null || die "Extract Dropbear gagal" "Cek arsip di $_dbtmp"
  ( cd "$_dbtmp/dropbear-2019.78" \
      && CFLAGS="-O2 ${db_cflags} -Wno-error -Wno-unused-result" ./configure --prefix=/usr/local --sysconfdir=/etc/dropbear >/dev/null 2>&1 \
      && make -j"$(nproc)" PROGRAMS="dropbear dropbearkey dbclient" >/dev/null 2>&1 ) \
      || die "Build Dropbear 2019.78 gagal" "Cek build-essential/gcc zlib1g-dev; coba manual di $_dbtmp"
  [ -x "$_dbtmp/dropbear-2019.78/dropbear" ] || die "Binary dropbear tidak dihasilkan" "Cek $_dbtmp/dropbear-2019.78"

  # Pasang binary; jangan timpa paket apt (init.d menunjuk /usr/sbin/dropbear).
  install -m 755 "$_dbtmp/dropbear-2019.78/dropbear" /usr/local/sbin/dropbear-2019
  install -m 755 "$_dbtmp/dropbear-2019.78/dropbearkey" /usr/local/bin/dropbearkey-2019
  ln -sf /usr/local/sbin/dropbear-2019 /usr/local/sbin/dropbear
  # Wrapper di /usr/sbin/dropbear (jalur init.d Debian/Ubuntu) supaya service
  # benar-benar menjalankan 2019.78, bukan paket apt 2020.81.
  if [ -f /usr/sbin/dropbear ] && [ ! -L /usr/sbin/dropbear ]; then
    cp -a /usr/sbin/dropbear "/usr/sbin/dropbear.apt-$(date +%Y%m%d)" 2>/dev/null || true
  fi
  cat > /usr/sbin/dropbear <<'WRAP'
#!/bin/sh
exec /usr/local/sbin/dropbear-2019 "$@"
WRAP
  chmod 755 /usr/sbin/dropbear

  # Host keys: 2019.78 hanya mendukung rsa/ecdsa/dss (TIDAK ada ed25519).
  # Key ed25519 sisa paket 2020 tidak dipakai; dropbear 2019 cukup rsa+ecdsa.
  mkdir -p /etc/dropbear 2>/dev/null || true
  if [ ! -f /etc/dropbear/dropbear_rsa_host_key ]; then
    /usr/local/bin/dropbearkey-2019 -t rsa -s 2048 -f /etc/dropbear/dropbear_rsa_host_key >/dev/null 2>&1 \
      || die "Generate host key RSA gagal" "Entropi rendah? apt-get install -y haveged && systemctl start haveged"
  fi
  [ -f /etc/dropbear/dropbear_ecdsa_host_key ] \
    || /usr/local/bin/dropbearkey-2019 -t ecdsa -f /etc/dropbear/dropbear_ecdsa_host_key >/dev/null 2>&1 || true
  chmod 600 /etc/dropbear/dropbear_*_host_key 2>/dev/null || true

  rm -rf "$_dbtmp" 2>/dev/null || true
  hash -r 2>/dev/null || true
  # Verifikasi lewat path absolut: `dropbear` di PATH bisa jadi binary paket apt.
  local _dbver; _dbver=$(/usr/sbin/dropbear -V 2>&1 | head -1)
  case "$_dbver" in
    *2019.*) echo -e "${GREEN}Dropbear 2019.78 terpasang: $_dbver${RESET}" ;;
    *) die "Dropbear di /usr/sbin/dropbear bukan 2019: $_dbver" "Cek wrapper /usr/sbin/dropbear -> /usr/local/sbin/dropbear-2019" ;;
  esac
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] dropbear 2019.78 built from source (CFLAGS=${db_cflags:--O2})" >> "$LOG" 2>/dev/null || true
}

write_config() {
  ensure_banner
  ensure_shell
  mkdir -p "$(dirname "$DB_CONF")" "${BASE}/etc/dropbear" 2>/dev/null || true
  local banner_path="/etc/dropbear/banner"
  [ -n "$BASE" ] && banner_path="${BASE}/etc/dropbear/banner"
  # baca port dari ports.conf (single source; ex: DROPBEAR_PORT=90)
  local pf="$ETC/config/ports.conf"
  dport="90"
  # shellcheck disable=SC1090
  [ -f "$pf" ] && . "$pf" 2>/dev/null || true
  if [ -n "${DROPBEAR_PORT:-}" ]; then dport=$(echo "$DROPBEAR_PORT" | cut -d',' -f1 | tr -d ' '); fi
  [ -z "$dport" ] && dport="90"
  DROPBEAR_LISTEN_PORT="$dport"
  # backup
  [ -f "$DB_CONF" ] && cp -a "$DB_CONF" "$DB_CONF.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
  # PENTING: JANGAN tambahkan -s atau -g di sini.
  #   -s = matikan SEMUA login password,  -g = matikan password login untuk root.
  # Dropbear ini adalah pintu masuk akun tunneling (user/password buatan menu),
  # jadi flag itu membuat port 90 menolak semua akun: klien hanya melihat
  # "Permission denied (publickey)". Diverifikasi live di VPS.
  cat > "$DB_CONF" << CFG_EOF
# mytunnel dropbear - managed by mytunnel (password login WAJIB aktif)
NO_START=0
DROPBEAR_PORT=$dport
DROPBEAR_EXTRA_ARGS="-b $banner_path"
DROPBEAR_BANNER="$banner_path"
CFG_EOF
  chmod 644 "$DB_CONF" 2>/dev/null || true

  # Unit systemd sendiri bila VPS tidak punya paket dropbear (Ubuntu 22.04 minimal,
  # image cloud). Tanpa unit, `systemctl restart dropbear` tidak melakukan apa pun
  # dan wrapper /usr/sbin/dropbear tidak pernah jalan -> port 90 mati tanpa error.
  if [ -z "$BASE" ] && [ ! -e /etc/init.d/dropbear ] && [ ! -e /lib/systemd/system/dropbear.service ] \
     && [ ! -e /etc/systemd/system/dropbear.service ]; then
    mkdir -p /etc/dropbear 2>/dev/null || true
    cp -a "$BANNER_SRC" /etc/dropbear/banner 2>/dev/null || true
    cat > /etc/systemd/system/dropbear.service <<UNIT_EOF
[Unit]
Description=Dropbear SSH server (mytunnel)
After=network.target
[Service]
Type=forking
PIDFile=/run/dropbear.pid
ExecStart=/usr/sbin/dropbear -p $dport -b /etc/dropbear/banner -P /run/dropbear.pid -K 10 -w
ExecReload=/bin/kill -HUP \$MAINPID
[Install]
WantedBy=multi-user.target
UNIT_EOF
    chmod 644 /etc/systemd/system/dropbear.service
    # Drop-in: jaga -K 10 tahan update paket / edit manual (idempoten).
    # Sesi terhubung TIDAK boleh diputus; -K 10 kirim keepalive SSH tiap 10s (anti NAT-idle).
    # -w = tolak login root lewat Dropbear. Port Dropbear terbuka publik utk akun
    # tunnel (shell /bin/false), jadi root tak boleh lewat sini; root tetap via
    # OpenSSH :22 yang dilindungi fail2ban jail sshd.
    mkdir -p /etc/systemd/system/dropbear.service.d
    cat > /etc/systemd/system/dropbear.service.d/keepalive.conf <<DROPIN_EOF
[Service]
ExecStart=
ExecStart=/usr/sbin/dropbear -p $dport -b /etc/dropbear/banner -P /run/dropbear.pid -K 10 -w
DROPIN_EOF
    chmod 644 /etc/systemd/system/dropbear.service.d/keepalive.conf
    # Anti-disconnect OS-level: NAT memutus idle 60-120s -> keepalive 60s + intvl 10s.
    # 99-zz-* = dibaca paling akhir oleh sysctl.d agar tak tertimpa file lain.
    cat > /etc/sysctl.d/99-zz-keepalive.conf <<SYSCTL_EOF
# mytunnel anti-disconnect: sesi terhubung TIDAK BOLEH diputus
net.ipv4.tcp_keepalive_time = 60
net.ipv4.tcp_keepalive_intvl = 10
net.ipv4.tcp_keepalive_probes = 6
net.netfilter.nf_conntrack_tcp_timeout_established = 86400
net.netfilter.nf_conntrack_tcp_timeout_close_wait = 60
net.netfilter.nf_conntrack_tcp_timeout_fin_wait = 120
net.netfilter.nf_conntrack_tcp_timeout_time_wait = 30
net.netfilter.nf_conntrack_max = 262144
SYSCTL_EOF
    sysctl --system >/dev/null 2>&1 || true 2>/dev/null || true
    echo -e "${GREEN}Unit systemd dropbear dibuat (port $dport)${RESET}"
  fi
  echo -e "${GREEN}Dropbear config: $DB_CONF ($dport)${RESET}"
  # ensure sshd still 22
  if [ -z "$BASE" ] && [ -f /etc/ssh/sshd_config ]; then
    if ! grep -q "^Port 22" /etc/ssh/sshd_config 2>/dev/null; then
      echo "Port 22" >> /etc/ssh/sshd_config 2>/dev/null || true
    fi
  fi
}

validate_and_restart() {
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Skip validate & restart dropbear${RESET}"
    mkdir -p "${BASE}/etc/systemd/system" "${BASE}/var/log" 2>/dev/null || true
    echo "dropbear simulated 109,143" > "${BASE}/var/log/dropbear-sim.log" 2>/dev/null || true
    chmod 644 "$BASE/var/log/dropbear-sim.log" 2>/dev/null || true; chmod 644 "${BASE}/var/log/dropbear-sim.log" 2>/dev/null || true
    return 0
  fi
  local dport="${DROPBEAR_LISTEN_PORT:-90}"
  echo -e "${CYAN}Validasi dropbear config...${RESET}"
  if command -v dropbear >/dev/null 2>&1; then
    dropbear -h 2>&1 | head -1 || true
  fi
  # check port not conflict
  if ss -tlnp 2>/dev/null | grep -q ":22 "; then echo -e "${GREEN}sshd 22 OK${RESET}"; fi
  systemctl daemon-reload 2>/dev/null || true
  systemctl enable dropbear 2>/dev/null || true
  systemctl restart dropbear 2>/dev/null || service dropbear restart 2>/dev/null || /etc/init.d/dropbear restart 2>/dev/null || true
  sleep 1
  if ! systemctl is-active dropbear >/dev/null 2>&1 && ! pgrep dropbear >/dev/null 2>&1; then
    echo -e "${YELLOW}Dropbear belum aktif, cek: journalctl -u dropbear -n 20${RESET}"
  else
    echo -e "${GREEN}Dropbear aktif (port $dport)${RESET}"
  fi
  # Pastikan password auth TIDAK dimatikan: penanda "publickey" saja di respons
  # berarti -s/-g aktif dan semua akun tunneling akan gagal login.
  if pgrep -af dropbear | grep -qE '(^| )-[sg]( |$)'; then
    echo -e "${RED}Peringatan: dropbear jalan dengan -s/-g -> login password mati.${RESET}"
    echo -e "${YELLOW}Perbaiki: hapus flag itu di $DB_CONF lalu systemctl restart dropbear${RESET}"
  fi
  ss -tlnp 2>/dev/null | grep -E ":(109|143|22)" | head -n 10 || true
}

main() {
  echo -e "${CYAN}[dropbear] Setup Dropbear...${RESET}" | tee -a "$LOG" 2>/dev/null || true
  # /bin/false WAJIB terdaftar di /etc/shells SEBELUM akun dibuat: dropbear 2019
  # menolak login ("User X has invalid shell, rejected") bila shell tidak terdaftar,
  # walau password benar. Harus jalan juga saat build ulang gagal.
  ensure_shell
  install_dropbear
  write_config
  validate_and_restart
  echo -e "${GREEN}[dropbear] Selesai${RESET}" | tee -a "$LOG" 2>/dev/null || true
}
main "$@"

__EMBED_EOF__
chmod 755 "$ETC/setup/dropbear.sh"
cat > "$ETC/setup/openssh.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/openssh.sh - pindah OpenSSH ke 444 (keep 22 sampai terbukti), backup/validate/rollback
# shellcheck disable=SC1091,SC1090
set -e
# Helper lokal: script ini berdiri sendiri (tidak mewarisi _mt_step dari installer).
# `cmd | tee` selalu return status tee (0); ambil status asli dari PIPESTATUS[0].
_mt_step(){ "$@" 2>&1 | tee -a "$LOG" 2>/dev/null; return "${PIPESTATUS[0]}"; }
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
PF="${ETC}/config/ports.conf"
SSHD_CFG="${BASE}/etc/ssh/sshd_config"
[ -z "$BASE" ] && SSHD_CFG="/etc/ssh/sshd_config"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

# Baris edukasi (sumber/checksum/peringatan lisensi/backup) hanya ditampilkan
# saat skrip dipanggil MANUAL atau dengan --verbose. Installer otomatis
# menyalakan MYTUNNEL_QUIET=1 supaya terminal hanya berisi proses install.
_q() { [ "${MYTUNNEL_QUIET:-0}" = "1" ] && return 0; echo -e "$@"; }


die() { echo -e "${RED}✗ $1${RESET}" | tee -a "$LOG" 2>/dev/null || true; echo -e "${YELLOW}Penyebab: $2${RESET}" >&2; exit 1; }

get_port() {
  local def="$1"
  local p="$def"
  # shellcheck disable=SC1090
  [ -f "$PF" ] && . "$PF" 2>/dev/null || true
  # OPENSSH_PORT from ports.conf
  if [ -n "${OPENSSH_PORT:-}" ]; then p="$OPENSSH_PORT"; fi
  # take first csv
  echo "$p" | cut -d',' -f1 | tr -d ' ' | tr -d '\n'
  return 0
}

backup_cfg() {
  if [ -f "$SSHD_CFG" ]; then
    local bak
    bak="${SSHD_CFG}.bak-$(date +%Y%m%d-%H%M%S 2>/dev/null)"
    cp -a "$SSHD_CFG" "$bak" 2>/dev/null || true
    _q "${YELLOW}Backup sshd: $bak${RESET}"
    echo "$bak"
  fi
}

allow_ufw() {
  local port="$1"
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] simulasi ufw allow $port/tcp${RESET}"
    mkdir -p "$BASE/var/log" 2>/dev/null || true
    mkdir -p "$BASE/var/log" 2>/dev/null || true; echo "allow $port/tcp" >> "$BASE/var/log/ufw-sim.log" 2>/dev/null || true; sort -u "$BASE/var/log/ufw-sim.log" -o "$BASE/var/log/ufw-sim.log" 2>/dev/null || true
    chmod 644 "$BASE/var/log"/*.sim.log 2>/dev/null || true
    chmod 644 "$BASE/var/log/ufw-sim.log" 2>/dev/null || true
    return 0
  fi
  if command -v ufw >/dev/null 2>&1; then
    echo -e "${CYAN}UFW allow $port/tcp (sebelum restart sshd)...${RESET}"
    ufw allow "$port/tcp" >/dev/null 2>&1 || ufw allow "$port" >/dev/null 2>&1 || true
    # ensure 22 tetap allow (anti-lockout)
    ufw allow 22/tcp >/dev/null 2>&1 || true
    echo -e "${GREEN}UFW $port/tcp allowed, 22 tetap allowed${RESET}"
  else
    echo -e "${YELLOW}ufw tidak ada, skip allow $port${RESET}"
  fi
}

write_sshd() {
  local new_port="$1"
  mkdir -p "$(dirname "$SSHD_CFG")" 2>/dev/null || true
  if [ ! -f "$SSHD_CFG" ]; then
    # minimal stub for TEST MODE
    if [ -n "$BASE" ]; then
      cat > "$SSHD_CFG" <<EOF
Port 22
Port $new_port
PermitRootLogin yes
PasswordAuthentication yes
ChallengeResponseAuthentication no
UsePAM yes
X11Forwarding yes
PrintMotd no
AcceptEnv LANG LC_*
Subsystem sftp /usr/lib/openssh/sftp-server
EOF
      chmod 644 "$SSHD_CFG" 2>/dev/null || true
      # MaxStartups/MaxSessions for high concurrency (HC many PATCH)
      if ! grep -q "^MaxStartups" "$SSHD_CFG" 2>/dev/null; then echo "MaxStartups 100:30:1000" >> "$SSHD_CFG"; else sed -i 's/^MaxStartups.*/MaxStartups 100:30:1000/' "$SSHD_CFG"; fi
      if ! grep -q "^MaxSessions" "$SSHD_CFG" 2>/dev/null; then echo "MaxSessions 100" >> "$SSHD_CFG"; else sed -i 's/^MaxSessions.*/MaxSessions 100/' "$SSHD_CFG"; fi
      if grep -q "^ClientAliveInterval" "$SSHD_CFG" 2>/dev/null; then sed -i 's/^ClientAliveInterval.*/ClientAliveInterval 30/' "$SSHD_CFG"; else echo "ClientAliveInterval 30" >> "$SSHD_CFG"; fi
      if grep -q "^ClientAliveCountMax" "$SSHD_CFG" 2>/dev/null; then sed -i 's/^ClientAliveCountMax.*/ClientAliveCountMax 8/' "$SSHD_CFG"; else echo "ClientAliveCountMax 8" >> "$SSHD_CFG"; fi
      if grep -q "^TCPKeepAlive" "$SSHD_CFG" 2>/dev/null; then sed -i 's/^TCPKeepAlive.*/TCPKeepAlive yes/' "$SSHD_CFG"; else echo "TCPKeepAlive yes" >> "$SSHD_CFG"; fi
      echo -e "${YELLOW}[TEST MODE] sshd_config stub dibuat: $SSHD_CFG${RESET}"
      return 0
    else
      die "sshd_config tidak ditemukan: $SSHD_CFG" "Cek /etc/ssh/sshd_config"
    fi
  fi
  local bak
  bak=$(backup_cfg)
  # idempotent: ensure both Port 22 and Port new_port exist
  # keep existing Port lines, add missing
  if ! grep -qE "^Port[[:space:]]+22\b" "$SSHD_CFG" 2>/dev/null; then
    # if no Port 22, add it before any Port line or at top
    if grep -qE "^Port\b" "$SSHD_CFG" 2>/dev/null; then
      sed -i "1iPort 22" "$SSHD_CFG" 2>/dev/null || echo "Port 22" >> "$SSHD_CFG"
    else
      echo "Port 22" >> "$SSHD_CFG" 2>/dev/null || true
    fi
    echo -e "${CYAN}Tambah Port 22 (keep)${RESET}"
  fi
  if ! grep -qE "^Port[[:space:]]+${new_port}\b" "$SSHD_CFG" 2>/dev/null; then
    echo "Port $new_port" >> "$SSHD_CFG" 2>/dev/null || true
    echo -e "${GREEN}Tambah Port $new_port${RESET}"
  else
    echo -e "${GREEN}Port $new_port sudah ada${RESET}"
  fi
  # enforce keepalive (anti reconnect) idempotent
  if grep -q "^ClientAliveInterval" "$SSHD_CFG" 2>/dev/null; then sed -i 's/^ClientAliveInterval.*/ClientAliveInterval 30/' "$SSHD_CFG"; else echo "ClientAliveInterval 30" >> "$SSHD_CFG"; fi
  if grep -q "^ClientAliveCountMax" "$SSHD_CFG" 2>/dev/null; then sed -i 's/^ClientAliveCountMax.*/ClientAliveCountMax 8/' "$SSHD_CFG"; else echo "ClientAliveCountMax 8" >> "$SSHD_CFG"; fi
  if grep -q "^TCPKeepAlive" "$SSHD_CFG" 2>/dev/null; then sed -i 's/^TCPKeepAlive.*/TCPKeepAlive yes/' "$SSHD_CFG"; else echo "TCPKeepAlive yes" >> "$SSHD_CFG"; fi
  if grep -q "^MaxStartups" "$SSHD_CFG" 2>/dev/null; then sed -i 's/^MaxStartups.*/MaxStartups 100:30:1000/' "$SSHD_CFG"; else echo "MaxStartups 100:30:1000" >> "$SSHD_CFG"; fi
  if grep -q "^MaxSessions" "$SSHD_CFG" 2>/dev/null; then sed -i 's/^MaxSessions.*/MaxSessions 100/' "$SSHD_CFG"; else echo "MaxSessions 100" >> "$SSHD_CFG"; fi
  # Jamin akses root password tidak hilang setelah install/update/restore.
  # (Drop-in hardening 99-mytunnel-harden.conf tetap menang bila sengaja dipasang;
  #  banner guard mencegah reload yang mengunci saat drop-in aktif.)
  if grep -qE '^[[:space:]]*PasswordAuthentication[[:space:]]' "$SSHD_CFG" 2>/dev/null; then
    sed -i -E 's/^[[:space:]]*PasswordAuthentication[[:space:]].*/PasswordAuthentication yes/' "$SSHD_CFG" 2>/dev/null || true
  else
    echo "PasswordAuthentication yes" >> "$SSHD_CFG" 2>/dev/null || true
  fi
  if grep -qE '^[[:space:]]*PermitRootLogin[[:space:]]' "$SSHD_CFG" 2>/dev/null; then
    sed -i -E 's/^[[:space:]]*PermitRootLogin[[:space:]].*/PermitRootLogin yes/' "$SSHD_CFG" 2>/dev/null || true
  else
    echo "PermitRootLogin yes" >> "$SSHD_CFG" 2>/dev/null || true
  fi
  # Drop-in distro/cloud (mis. 60-cloudimg-settings.conf) memuat
  # PasswordAuthentication no dan menang karena Include ada di atas (first-value-wins).
  # Normalisasi semua drop-in non-harden; harden mytunnel dipindah ke 00- agar tetap menang.
  if [ -d "$SSHD_D" ]; then
    if [ -f "$SSHD_D/99-mytunnel-harden.conf" ] && [ ! -f "$SSHD_D/00-mytunnel-harden.conf" ]; then
      mv -f "$SSHD_D/99-mytunnel-harden.conf" "$SSHD_D/00-mytunnel-harden.conf" 2>/dev/null || true
    fi
    local _df _db
    for _df in "$SSHD_D"/*.conf; do
      [ -f "$_df" ] || continue
      _db=${_df##*/}
      case "$_db" in *mytunnel-harden*) continue ;; esac
      if grep -qE '^[[:space:]]*PasswordAuthentication[[:space:]]+no' "$_df" 2>/dev/null; then
        sed -i -E 's/^[[:space:]]*PasswordAuthentication[[:space:]]+no.*/PasswordAuthentication yes/' "$_df" 2>/dev/null || true
      fi
    done
  fi
  echo "$bak"
}

validate_sshd() {
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Skip sshd -t (simulasi)${RESET}"
    return 0
  fi
  echo -e "${CYAN}Validasi sshd -t...${RESET}"
  if ! _mt_step sshd -t; then
    return 1
  fi
  echo -e "${GREEN}sshd -t OK${RESET}"
  return 0
}

restart_sshd() {
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi restart sshd${RESET}"
    mkdir -p "$BASE/var/log" "$BASE/run" 2>/dev/null || true
    echo "sshd simulated 444" > "$BASE/var/log/sshd-sim.log" 2>/dev/null || true
    chmod 644 "$BASE/var/log/sshd-sim.log" 2>/dev/null || true 2>/dev/null || true
    chmod 644 "$BASE/var/log"/*.sim.log 2>/dev/null || true
    chmod 644 "$BASE/var/log/ufw-sim.log" 2>/dev/null || true
    return 0
  fi
  echo -e "${CYAN}Restart sshd...${RESET}"
  systemctl daemon-reload 2>/dev/null || true
  # try ssh then sshd
  if systemctl restart ssh 2>/dev/null; then :;
  elif systemctl restart sshd 2>/dev/null; then :;
  elif service ssh restart 2>/dev/null; then :;
  elif /etc/init.d/ssh restart 2>/dev/null; then :;
  else
    echo -e "${YELLOW}Restart via systemd gagal, coba sshd${RESET}"
    systemctl restart sshd 2>/dev/null || true
  fi
  sleep 1
}

verify_port() {
  local port="$1"
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] anggap port $port OK (simulasi)${RESET}"
    return 0
  fi
  echo -e "${CYAN}Verifikasi port $port listening...${RESET}"
  local ok=0
  if command -v ss >/dev/null 2>&1; then
    if ss -tlnp 2>/dev/null | grep -q ":${port} " ; then ok=1; fi
  fi
  if [ "$ok" = "1" ]; then
    echo -e "${GREEN}Port $port LISTEN OK${RESET}"
    return 0
  fi
  # fallback systemctl
  if systemctl is-active ssh >/dev/null 2>&1 || systemctl is-active sshd >/dev/null 2>&1; then
    echo -e "${YELLOW}ss tidak detek :$port tapi service ssh aktif, coba nc${RESET}"
    if command -v nc >/dev/null 2>&1 && nc -z 127.0.0.1 "$port" 2>/dev/null; then
      echo -e "${GREEN}nc 127.0.0.1:$port OK${RESET}"
      return 0
    fi
    # still consider ok if sshd -t ok
    echo -e "${YELLOW}Asumsi OK (sshd aktif)${RESET}"
    return 0
  fi
  echo -e "${RED}Port $port BELUM listen${RESET}"
  return 1
}

test_login() {
  local port="$1"
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] simulasi login port $port OK${RESET}"
    return 0
  fi
  echo -e "${CYAN}Tes konek ssh -p $port localhost (timeout 3s)...${RESET}"
  if command -v ssh >/dev/null 2>&1; then
    if timeout 3 ssh -p "$port" -o ConnectTimeout=3 -o StrictHostKeyChecking=no -o BatchMode=yes 127.0.0.1 true 2>&1 | head -n 5; then
      : # could fail auth but port responding with ssh banner is enough
    fi
    # if ssh banner received, consider ok
    if timeout 3 bash -c "exec 3<>/dev/tcp/127.0.0.1/$port && echo ok >&3 && cat <&3" 2>&1 | grep -qi "ssh" ; then
      echo -e "${GREEN}SSH banner terdeteksi di $port${RESET}"
      return 0
    fi
    # fallback nc banner
    if timeout 3 nc 127.0.0.1 "$port" 2>&1 | head -n 1 | grep -qi "ssh"; then
      echo -e "${GREEN}SSH banner via nc OK${RESET}"
      return 0
    fi
  fi
  # at least port listen is enough for anti-lockout not closing 22
  echo -e "${YELLOW}Tes banner tidak konklusif, tapi port listen OK -> anggap berhasil (22 tetap dibuka)${RESET}"
  return 0
}

install_openssh() {
  local port
  port=$(get_port "444")
  echo -e "${CYAN}[openssh] Setup OpenSSH port $port (keep 22)...${RESET}" | tee -a "$LOG" 2>/dev/null || true
  allow_ufw "$port"
  local bak
  bak=$(write_sshd "$port" | tail -n 1)
  if ! validate_sshd; then
    echo -e "${RED}sshd -t gagal, rollback${RESET}"
    if [ -n "$bak" ] && [ -f "$bak" ]; then cp -a "$bak" "$SSHD_CFG" 2>/dev/null || true; fi
    return 1
  fi
  restart_sshd
  if ! verify_port "$port"; then
    echo -e "${RED}Port $port belum listen, rollback${RESET}"
    if [ -n "$bak" ] && [ -f "$bak" ]; then cp -a "$bak" "$SSHD_CFG" 2>/dev/null || true; restart_sshd; fi
    return 1
  fi
  if ! verify_port 22; then
    echo -e "${YELLOW}Warning: Port 22 tidak listen lagi (harusnya keep). Rollback? Tetap lanjut karena 444 OK${RESET}"
  fi
  test_login "$port" || true
  echo -e "${GREEN}[openssh] Selesai: 22 (keep) + $port aktif. JANGAN tutup 22 sampai tes login manual berhasil!${RESET}" | tee -a "$LOG" 2>/dev/null || true
  echo -e "${YELLOW}Tes manual: ssh -p $port user@IP${RESET}"
}

uninstall_openssh() {
  local port
  port=$(get_port "444")
  echo -e "${CYAN}[openssh] Uninstall port $port (kembalikan hanya 22)...${RESET}"
  if [ ! -f "$SSHD_CFG" ]; then echo -e "${YELLOW}sshd_config tidak ada, skip${RESET}"; return 0; fi
  local bak
  bak=$(backup_cfg)
  # hapus baris Port $port, pastikan Port 22 tetap
  sed -i "/^Port[[:space:]]\+${port}\b/d" "$SSHD_CFG" 2>/dev/null || true
  if ! grep -qE "^Port[[:space:]]+22\b" "$SSHD_CFG" 2>/dev/null; then echo "Port 22" >> "$SSHD_CFG" 2>/dev/null || true; fi
  if ! validate_sshd; then
    echo -e "${RED}Validasi gagal setelah uninstall, rollback${RESET}"
    [ -n "$bak" ] && [ -f "$bak" ] && cp -a "$bak" "$SSHD_CFG" 2>/dev/null || true
    return 1
  fi
  restart_sshd
  verify_port 22 || echo -e "${YELLOW}22 belum listen setelah uninstall${RESET}"
  echo -e "${GREEN}[openssh] Uninstall selesai, hanya Port 22${RESET}"
}

case "${1:-install}" in
  install) install_openssh ;;
  uninstall|remove) uninstall_openssh ;;
  status)
    port=$(get_port "444")
    echo "OPENSSH_PORT=$port"
    if [ -f "$SSHD_CFG" ]; then grep -E "^Port" "$SSHD_CFG" 2>/dev/null || echo "(no Port line)"
    else echo "(no sshd_config)"
    fi
    if command -v ss >/dev/null 2>&1; then ss -tlnp 2>/dev/null | grep -E ":(22|${port}) " | head -n 10 || echo "(ss no match)"
    fi
    ;;
  *) echo "Usage: $0 [install|uninstall|status]" >&2; exit 2 ;;
esac

__EMBED_EOF__
chmod 755 "$ETC/setup/openssh.sh"
cat > "$ETC/setup/squid.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/squid.sh - Squid 3128 secure (JANGAN open proxy)
# Hanya localhost, bukan 0.0.0.0. Validasi + rollback.
# shellcheck disable=SC1091,SC1090
set -e
# Helper lokal: script ini berdiri sendiri (tidak mewarisi _mt_step dari installer).
# `cmd | tee` selalu return status tee (0); ambil status asli dari PIPESTATUS[0].
_mt_step(){ "$@" 2>&1 | tee -a "$LOG" 2>/dev/null; return "${PIPESTATUS[0]}"; }
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
PF="${ETC}/config/ports.conf"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

# Baris edukasi (sumber/checksum/peringatan lisensi/backup) hanya ditampilkan
# saat skrip dipanggil MANUAL atau dengan --verbose. Installer otomatis
# menyalakan MYTUNNEL_QUIET=1 supaya terminal hanya berisi proses install.
_q() { [ "${MYTUNNEL_QUIET:-0}" = "1" ] && return 0; echo -e "$@"; }


die(){ echo -e "${RED}✗ $1${RESET}" | tee -a "$LOG" 2>/dev/null || true; echo -e "${YELLOW}Penyebab: $2${RESET}" >&2; exit 1; }

_get_port(){
  local def="$1"
  local p="$def"
  # shellcheck disable=SC1090
  [ -f "$PF" ] && . "$PF" 2>/dev/null || true
  if [ -n "${SQUID_PORT:-}" ]; then p=$(echo "$SQUID_PORT" | cut -d',' -f1 | tr -d ' '); fi
  echo "$p" | tr -d '\n' | tr -d ' '
}

_squid_conf(){
  if [ -n "$BASE" ]; then echo "${BASE}/etc/squid/squid.conf"; else echo "/etc/squid/squid.conf"; fi
}

install_squid(){
  local port
  port=$(_get_port "3128")
  [ -z "$port" ] && { echo -e "${YELLOW}SQUID_PORT kosong, skip${RESET}"; return 0; }
  echo -e "${CYAN}[squid] Setup Squid $port (127.0.0.1 only, bukan open proxy)...${RESET}" | tee -a "$LOG" 2>/dev/null || true
  _q "${YELLOW}Sumber: apt (official Ubuntu/Debian) - squid (https)${RESET}"
  _q "${YELLOW}Checksum: apt verify (Release.gpg) - tidak perlu manual${RESET}"

  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi install squid${RESET}"
    mkdir -p "$(dirname "$(_squid_conf)")" "${BASE}/var/log/squid" "${BASE}/var/spool/squid" 2>/dev/null || true
    # stub binary
    mkdir -p "${BASE}/usr/sbin" 2>/dev/null || true
    if [ ! -x "${BASE}/usr/sbin/squid" ]; then
      cat > "${BASE}/usr/sbin/squid" <<'STUB'
#!/bin/bash
if [ "$1" = "-k" ] && [ "$2" = "parse" ]; then echo "squid parse OK (sim)"; exit 0; fi
echo "squid stub"
STUB
      chmod +x "${BASE}/usr/sbin/squid" 2>/dev/null || true
    fi
  else
    if ! command -v squid >/dev/null 2>&1 && ! command -v squid3 >/dev/null 2>&1; then
      echo -e "${CYAN}Install squid via apt...${RESET}"
      apt-get update -y >/dev/null 2>&1 || true
      apt-get install -y squid >/dev/null 2>&1 || die "Gagal install squid" "Cek apt dan koneksi"
    else
      echo -e "${GREEN}Squid sudah terinstall: $(squid -v 2>&1 | head -1)${RESET}"
    fi
  fi

  local conf
  conf=$(_squid_conf)
  mkdir -p "$(dirname "$conf")" 2>/dev/null || true
  local bak=""
  if [ -f "$conf" ]; then
    bak="${conf}.bak-$(date +%Y%m%d-%H%M%S 2>/dev/null)"
    cp -a "$conf" "$bak" 2>/dev/null || true
    _q "${YELLOW}Backup squid.conf: $bak${RESET}"
  fi

  # Secure config: listen 127.0.0.1 only, allow localhost, deny all
  cat > "$conf" <<CFG_EOF
# mytunnel squid - managed by mytunnel (SECURE - bukan open proxy)
# Listen hanya localhost, deny open proxy. Ubah via $PF jika perlu, tapi JANGAN 0.0.0.0 tanpa ACL auth.
acl localnet src 127.0.0.1/32 ::1
acl SSL_ports port 443
acl Safe_ports port 80 443 21 70 210 1025-65535 280 488 591 777
acl CONNECT method CONNECT
http_access deny !Safe_ports
http_access deny CONNECT !SSL_ports
http_access allow localhost
http_access allow localnet
http_access deny all
http_port 127.0.0.1:$port
coredump_dir /var/spool/squid
access_log /var/log/squid/access.log
cache_log /var/log/squid/cache.log
visible_hostname mytunnel
CFG_EOF
  # adjust paths for TEST MODE
  if [ -n "$BASE" ]; then
    sed -i "s|/var/log/squid|${BASE}/var/log/squid|g; s|/var/spool/squid|${BASE}/var/spool/squid|g" "$conf" 2>/dev/null || true
  fi
  chmod 644 "$conf" 2>/dev/null || true
  echo -e "${GREEN}Squid config: $conf (127.0.0.1:$port, deny all kecuali localhost)${RESET}"

  # validate
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi squid -k parse${RESET}"
    mkdir -p "${BASE}/var/log" 2>/dev/null || true
    echo "squid parse OK sim" > "${BASE}/var/log/squid-sim.log" 2>/dev/null || true
    chmod 644 "$BASE/var/log/squid-sim.log" 2>/dev/null || true; chmod 644 "${BASE}/var/log/squid-sim.log" 2>/dev/null || true
  else
    echo -e "${CYAN}Validasi squid -k parse...${RESET}"
    if command -v squid >/dev/null 2>&1; then
      if ! _mt_step squid -k parse; then
        echo -e "${RED}squid -k parse gagal, rollback${RESET}"
        if [ -n "$bak" ] && [ -f "$bak" ]; then cp -a "$bak" "$conf" 2>/dev/null || true; fi
        return 1
      fi
    else
      echo -e "${YELLOW}squid binary tidak ada, skip parse${RESET}"
    fi
  fi

  # UFW (if needed, but listen localhost so tidak perlu expose; tetap allow untuk dokumentasi)
  if [ -z "$BASE" ] && command -v ufw >/dev/null 2>&1; then
    echo -e "${CYAN}UFW allow $port/tcp (note: squid listen 127.0.0.1, tidak terexpose)${RESET}"
    ufw allow "$port/tcp" >/dev/null 2>&1 || true
  fi

  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi systemd enable squid${RESET}"
    mkdir -p "${BASE}/etc/systemd/system" 2>/dev/null || true
    cat > "${BASE}/etc/systemd/system/mytunnel-squid.service" <<EOF2
[Unit]
Description=mytunnel squid (sim)
After=network.target
[Service]
ExecStart=${BASE}/usr/sbin/squid -N
Restart=always
[Install]
WantedBy=multi-user.target
EOF2
    echo "squid sim 127.0.0.1:$port" > "${BASE}/var/log/squid-sim.log" 2>/dev/null || true
    chmod 644 "$BASE/var/log/squid-sim.log" 2>/dev/null || true; chmod 644 "${BASE}/var/log/squid-sim.log" 2>/dev/null || true
  else
    systemctl daemon-reload 2>/dev/null || true
    systemctl enable squid 2>/dev/null || systemctl enable squid3 2>/dev/null || true
    systemctl restart squid 2>/dev/null || systemctl restart squid3 2>/dev/null || service squid restart 2>/dev/null || true
    sleep 1
    if systemctl is-active squid >/dev/null 2>&1 || systemctl is-active squid3 >/dev/null 2>&1 || pgrep squid >/dev/null 2>&1; then
      echo -e "${GREEN}Squid aktif (127.0.0.1:$port)${RESET}"
    else
      echo -e "${YELLOW}Squid belum aktif, cek: journalctl -u squid -n 20${RESET}"
    fi
    ss -tlnp 2>/dev/null | grep -E ":${port} " | head -n 5 || true
  fi
  echo -e "${GREEN}[squid] Selesai: 127.0.0.1:$port (bukan open proxy)${RESET}" | tee -a "$LOG" 2>/dev/null || true
}

uninstall_squid(){
  local port bak conf
  port=$(_get_port "3128")
  conf=$(_squid_conf)
  echo -e "${CYAN}[squid] Uninstall...${RESET}"
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi uninstall squid${RESET}"
    rm -f "$conf" "${BASE}/etc/systemd/system/mytunnel-squid.service" 2>/dev/null || true
    rm -f "${BASE}/var/log/squid-sim.log" 2>/dev/null || true
    # clean bak after uninstall (do not restore - fresh install has no original)
    rm -f "${conf}.bak-"* 2>/dev/null || true
    echo -e "${GREEN}[TEST MODE] squid uninstall sim selesai${RESET}"
    return 0
  fi
  systemctl stop squid 2>/dev/null || systemctl stop squid3 2>/dev/null || service squid stop 2>/dev/null || true
  systemctl disable squid 2>/dev/null || systemctl disable squid3 2>/dev/null || true
  if [ -f "$conf" ]; then
    bak=$(ls -1 "${conf}.bak-"* 2>/dev/null | sort | tail -1)
    if [ -n "$bak" ] && [ -f "$bak" ]; then
      echo -e "${YELLOW}Restore backup: $bak${RESET}"
      cp -a "$bak" "$conf" 2>/dev/null || true
    else
      rm -f "$conf" 2>/dev/null || true
    fi
  fi
  rm -f /etc/systemd/system/mytunnel-squid.service 2>/dev/null || true
  systemctl daemon-reload 2>/dev/null || true
  echo -e "${GREEN}[squid] Uninstall selesai${RESET}"
}

status_squid(){
  local port conf
  port=$(_get_port "3128")
  conf=$(_squid_conf)
  echo "SQUID_PORT=$port"
  echo "conf: $conf"
  [ -f "$conf" ] && grep -E "http_port|http_access" "$conf" 2>/dev/null | head -n 20 || echo "(no conf)"
  if command -v ss >/dev/null 2>&1; then ss -tlnp 2>/dev/null | grep -E ":${port} " | head -n 10 || echo "(ss no :$port)"
  fi
  if [ -z "$BASE" ]; then systemctl is-active squid 2>/dev/null || systemctl is-active squid3 2>/dev/null || echo "inactive"
  else [ -f "${BASE}/etc/systemd/system/mytunnel-squid.service" ] && echo "sim active" || echo "sim inactive"
  fi
}

case "${1:-install}" in
  install) install_squid ;;
  uninstall|remove) uninstall_squid ;;
  status) status_squid ;;
  *) echo "Usage: $0 [install|uninstall|status]" >&2; exit 2 ;;
esac

__EMBED_EOF__
chmod 755 "$ETC/setup/squid.sh"
cat > "$ETC/setup/udpgw.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/udpgw.sh - badvpn-udpgw 127.0.0.1:7100-7600 (official, checksum, systemd)
# shellcheck disable=SC1091,SC1090
set -e
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
PF="${ETC}/config/ports.conf"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

# Baris edukasi (sumber/checksum/peringatan lisensi/backup) hanya ditampilkan
# saat skrip dipanggil MANUAL atau dengan --verbose. Installer otomatis
# menyalakan MYTUNNEL_QUIET=1 supaya terminal hanya berisi proses install.
_q() { [ "${MYTUNNEL_QUIET:-0}" = "1" ] && return 0; echo -e "$@"; }


die(){ echo -e "${RED}✗ $1${RESET}" | tee -a "$LOG" 2>/dev/null || true; echo -e "${YELLOW}Penyebab: $2${RESET}" >&2; exit 1; }

_get_ports(){
  local def="7100-7600"
  # shellcheck disable=SC1090
  [ -f "$PF" ] && . "$PF" 2>/dev/null || true
  if [ -n "${UDPGW_PORT:-}" ]; then echo "$UDPGW_PORT" | tr -d ' '; else echo "$def"; fi | tr -d '\n'
}

_parse_range(){
  local r="$1"
  local s e
  if [[ "$r" == *"-"* ]]; then s=$(echo "$r" | cut -d'-' -f1 | tr -d ' '); e=$(echo "$r" | cut -d'-' -f2 | tr -d ' '); else s="$r"; e="$r"; fi
  # fallback single port
  [[ "$s" =~ ^[0-9]+$ ]] || s=7100
  [[ "$e" =~ ^[0-9]+$ ]] || e="$s"
  echo "$s $e"
}

BIN_DST(){
  if [ -n "$BASE" ]; then echo "${BASE}/usr/local/bin/badvpn-udpgw"; else echo "/usr/local/bin/badvpn-udpgw"; fi
}

install_udpgw(){
  local ports
  ports=$(_get_ports)
  echo -e "${CYAN}[udpgw] Setup badvpn-udpgw on public 0.0.0.0:7300 (HTTP Custom + compatible clients)...${RESET}" | tee -a "$LOG" 2>/dev/null || true
  _q "${YELLOW}Sumber: https://github.com/ambrop72/badvpn (official)${RESET}"
  _q "${YELLOW}UDP gateway: public UDP/7300; sample loopback listeners remain optional.${RESET}"
  _q "${YELLOW}UDPGW_PORT tetap mendukung port lokal tambahan via $PF.${RESET}"

  local bin
  bin=$(BIN_DST)

  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi build badvpn-udpgw${RESET}"
    mkdir -p "$(dirname "$bin")" "${BASE}/var/log" "${BASE}/etc/systemd/system" 2>/dev/null || true
    # stub binary
    cat > "$bin" <<'STUB'
#!/bin/bash
# badvpn-udpgw stub for TEST MODE
echo "badvpn-udpgw stub listening $*"
while true; do sleep 3600; done
STUB
    chmod +x "$bin" 2>/dev/null || true
    echo -e "${GREEN}Stub badvpn-udpgw: $bin${RESET}"
  else
    # real build
    if [ -x "$bin" ]; then
      echo -e "${GREEN}badvpn-udpgw sudah ada: $bin ($($bin --help 2>&1 | head -1 || echo "bin"))${RESET}"
    else
      echo -e "${CYAN}Build badvpn dari source...${RESET}"
      apt-get update -y >/dev/null 2>&1 || true
      apt-get install -y build-essential cmake git 2>/dev/null || apt-get install -y build-essential cmake 2>/dev/null || true
      local tmp
      tmp=$(mktemp -d)
      if [ ! -d "$tmp" ]; then tmp="/tmp/badvpn-build-$$"; mkdir -p "$tmp"; fi
      echo -e "${CYAN}Clone https://github.com/ambrop72/badvpn.git -> $tmp${RESET}"
      if command -v git >/dev/null 2>&1; then
        git clone --depth 1 https://github.com/ambrop72/badvpn.git "$tmp/badvpn" 2>&1 | tail -n 20 || die "Clone badvpn gagal" "Cek koneksi https://github.com/ambrop72/badvpn"
      else
        # fallback wget zip
        if command -v curl >/dev/null 2>&1; then curl -fsSL https://github.com/ambrop72/badvpn/archive/refs/heads/master.tar.gz -o "$tmp/master.tar.gz" 2>&1 || die "Download badvpn tar gagal" "Cek curl https"
        elif command -v wget >/dev/null 2>&1; then wget -q https://github.com/ambrop72/badvpn/archive/refs/heads/master.tar.gz -O "$tmp/master.tar.gz" 2>&1 || die "Download badvpn tar gagal" "Cek wget https"
        else die "git/curl/wget tidak ada" "Install git atau curl"; fi
        mkdir -p "$tmp/badvpn" 2>/dev/null || true
        tar -xzf "$tmp/master.tar.gz" -C "$tmp" 2>&1 | head -n 20 || true
        mv "$tmp"/badvpn-* "$tmp/badvpn" 2>/dev/null || true
      fi
      # checksum via git log
      if [ -d "$tmp/badvpn/.git" ]; then
        _q "${CYAN}Checksum (git rev): $(git -C "$tmp/badvpn" rev-parse --short HEAD 2>/dev/null || echo "-")${RESET}"
      else
        _q "${CYAN}Checksum (tar sha256): $(sha256sum "$tmp/master.tar.gz" 2>/dev/null | awk '{print $1}' || echo "-")${RESET}"
      fi
      mkdir -p "$tmp/badvpn/build" 2>/dev/null || true
      (cd "$tmp/badvpn/build" && cmake .. -DBUILD_NOTHING_BY_DEFAULT=1 -DBUILD_UDPGW=1 2>&1 | tail -n 20 && make -j"$(nproc)" 2>&1 | tail -n 20) || die "Build badvpn gagal" "Cek cmake/make log"
      if [ -f "$tmp/badvpn/build/udpgw/badvpn-udpgw" ]; then
        cp -a "$tmp/badvpn/build/udpgw/badvpn-udpgw" "$bin" 2>/dev/null || true
        chmod +x "$bin" 2>/dev/null || true
        echo -e "${GREEN}badvpn-udpgw terinstall: $bin${RESET}"
        ls -lh "$bin" 2>&1 | sed 's/^/  /'
        sha256sum "$bin" 2>/dev/null | awk '{print "  sha256: " $1}' || true
      else
        die "Binary badvpn-udpgw tidak ditemukan setelah build" "Cek $tmp/badvpn/build"
      fi
      rm -rf "$tmp" 2>/dev/null || true
    fi
    # validate binary
    if [ ! -x "$bin" ]; then die "badvpn-udpgw tidak executable: $bin" "Cek build"; fi
  fi

  # backup
  local wrapper="/usr/local/bin/mytunnel-udpgw-wrapper.sh"
  [ -n "$BASE" ] && wrapper="${BASE}/usr/local/bin/mytunnel-udpgw-wrapper.sh"
  mkdir -p "$(dirname "$wrapper")" 2>/dev/null || true

  # HTTP Custom and similar clients connect directly to server UDP/7300.
  # Expose only one gateway process; avoid 501-process range and unintended UDP exposure.
  local plist=(7300)
  echo -e "${CYAN}Public UDPGW listener: 0.0.0.0:7300${RESET}"

  cat > "$wrapper" <<WR_EOF
#!/bin/bash
# mytunnel udpgw wrapper - single public badvpn udpgw on UDP/7300
# Generated $(date) - PUBLIC listener 0.0.0.0:7300 (HTTP Custom / badvpn clients)
set -e
BIN="$bin"
# --listen-addr 0.0.0.0:7300 wajib publik: klien HTTP Custom menembak UDP/7300 langsung.
exec "\$BIN" --listen-addr 0.0.0.0:7300 --max-clients 512 --max-connections-for-client 8 --udp-mtu 65507
WR_EOF
  chmod +x "$wrapper" 2>/dev/null || true
  echo -e "${GREEN}Wrapper: $wrapper${RESET}"

  local svc="/etc/systemd/system/mytunnel-udpgw.service"
  [ -n "$BASE" ] && svc="${BASE}/etc/systemd/system/mytunnel-udpgw.service"
  mkdir -p "$(dirname "$svc")" 2>/dev/null || true
  cat > "$svc" <<SVC_EOF
[Unit]
Description=mytunnel UDPGW (badvpn-udpgw public UDP/7300)
After=network.target

[Service]
Type=simple
ExecStart=$wrapper
Restart=always
RestartSec=3
LimitNOFILE=65535
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE

[Install]
WantedBy=multi-user.target
SVC_EOF
  chmod 644 "$svc" 2>/dev/null || true
  echo -e "${GREEN}Service: $svc${RESET}"

  # UFW: TCP/7300 publik (badvpn-udpgw default menerima koneksi TCP dari
  # HTTP Custom/KPN — bukan UDP; UDP dibuka juga utk jaga-jaga)
  if [ -z "$BASE" ]; then
    if command -v ufw >/dev/null 2>&1; then
      ufw allow 7300/tcp >/dev/null 2>&1 || true
      ufw allow 7300/udp >/dev/null 2>&1 || true
      echo -e "${GREEN}UFW: 7300/tcp + 7300/udp dibuka${RESET}"
    fi
  else
    echo -e "${YELLOW}[TEST MODE] UFW 7300/tcp+udp simulasi${RESET}"
    mkdir -p "${BASE}/var/log" 2>/dev/null || true
    echo "allow 7300/tcp" >> "${BASE}/var/log/ufw-sim.log" 2>/dev/null || true
    echo "allow 7300/udp" >> "${BASE}/var/log/ufw-sim.log" 2>/dev/null || true
    sort -u "${BASE}/var/log/ufw-sim.log" -o "${BASE}/var/log/ufw-sim.log" 2>/dev/null || true
  fi

  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi enable udpgw${RESET}"
    mkdir -p "${BASE}/var/log" 2>/dev/null || true
    echo "udpgw sim: public UDP/7300" > "${BASE}/var/log/udpgw-sim.log" 2>/dev/null || true
    chmod 644 "$BASE/var/log/udpgw-sim.log" 2>/dev/null || true; chmod 644 "${BASE}/var/log/udpgw-sim.log" 2>/dev/null || true
  else
    systemctl daemon-reload 2>/dev/null || true
    systemctl enable mytunnel-udpgw 2>/dev/null || true
    systemctl restart mytunnel-udpgw 2>/dev/null || true
    sleep 1
    if systemctl is-active mytunnel-udpgw >/dev/null 2>&1 || pgrep -f badvpn-udpgw >/dev/null 2>&1; then
      echo -e "${GREEN}UDPGW aktif (publik 0.0.0.0:7300)${RESET}"
    else
      echo -e "${YELLOW}UDPGW belum aktif, cek: journalctl -u mytunnel-udpgw -n 20${RESET}"
    fi
    ss -tlnp 2>/dev/null | grep -E ":7300 " | head -n 5 || true
  fi
  echo -e "${GREEN}[udpgw] Selesai: UDP/7300 publik (HTTP Custom ready)${RESET}" | tee -a "$LOG" 2>/dev/null || true
}

uninstall_udpgw(){
  echo -e "${CYAN}[udpgw] Uninstall...${RESET}"
  local bin svc wrapper
  bin=$(BIN_DST)
  svc="/etc/systemd/system/mytunnel-udpgw.service"
  wrapper="/usr/local/bin/mytunnel-udpgw-wrapper.sh"
  if [ -n "$BASE" ]; then svc="${BASE}/etc/systemd/system/mytunnel-udpgw.service"; wrapper="${BASE}/usr/local/bin/mytunnel-udpgw-wrapper.sh"; fi
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi uninstall udpgw${RESET}"
    rm -f "$svc" "$wrapper" "${BASE}/var/log/udpgw-sim.log" 2>/dev/null || true
    rm -f "${svc}.bak-"* 2>/dev/null || true
    echo -e "${GREEN}[TEST MODE] udpgw uninstall sim selesai${RESET}"
    return 0
  fi
  systemctl stop mytunnel-udpgw 2>/dev/null || true
  systemctl disable mytunnel-udpgw 2>/dev/null || true
  pkill -f badvpn-udpgw 2>/dev/null || true
  rm -f "$svc" "$wrapper" 2>/dev/null || true
  systemctl daemon-reload 2>/dev/null || true
  # keep binary (optional) - comment to keep
  # rm -f "$bin" 2>/dev/null || true
  echo -e "${GREEN}[udpgw] Uninstall selesai (binary $bin dipertahankan)${RESET}"
}

status_udpgw(){
  local ports bin svc
  ports=$(_get_ports)
  bin=$(BIN_DST)
  svc="/etc/systemd/system/mytunnel-udpgw.service"
  [ -n "$BASE" ] && svc="${BASE}/etc/systemd/system/mytunnel-udpgw.service"
  echo "UDPGW_PORT=$ports"
  echo "bin: $bin $([ -x "$bin" ] && echo "exists" || echo "missing")"
  echo "svc: $svc $([ -f "$svc" ] && echo "exists" || echo "missing")"
  if [ -f "$svc" ]; then grep -E "ExecStart|Description" "$svc" 2>/dev/null | head -n 5; fi
  if command -v ss >/dev/null 2>&1; then ss -ulnp 2>/dev/null | grep -E "127.0.0.1:" | head -n 10 || echo "(ss no match)"; fi
  if [ -z "$BASE" ]; then systemctl is-active mytunnel-udpgw 2>/dev/null || echo "inactive"; else [ -f "${BASE}/var/log/udpgw-sim.log" ] && cat "${BASE}/var/log/udpgw-sim.log" || echo "sim inactive"; fi
    chmod 644 "$BASE/var/log/udpgw-sim.log" 2>/dev/null || true; chmod 644 "${BASE}/var/log/udpgw-sim.log" 2>/dev/null || true
}

case "${1:-install}" in
  install) install_udpgw ;;
  uninstall|remove) uninstall_udpgw ;;
  status) status_udpgw ;;
  *) echo "Usage: $0 [install|uninstall|status]" >&2; exit 2 ;;
esac

__EMBED_EOF__
chmod 755 "$ETC/setup/udpgw.sh"
cat > "$ETC/setup/udp-custom.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/udp-custom.sh - UDP-Custom (ePro v1.4) - OPSIONAL
#
# CATATAN PENTING
#  - Binary ini pihak ketiga / closed-source. SHA256 dipin di UDP_CUSTOM_SHA
#    supaya versi yang dijalankan selalu identik & terverifikasi; ganti hanya
#    kalau memang mau upgrade, dan catat hash barunya.
#  - `listen` HANYA menerima SATU port. Rentang 1-65535 ditangani binary
#    lewat iptables DNAT (PREROUTING) untuk semua port kecuali --exclude.
#  - Karena DNAT terjadi SEBELUM filter/INPUT, firewall melihat port tujuan
#    hasil terjemahan (LISTEN_PORT), bukan port aslinya. Jadi rule firewall
#    yang benar hanya LISTEN_PORT/udp - bukan seluruh rentang.
# shellcheck disable=SC1091,SC2154,SC1090,SC2034
set -e
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
PF="${ETC}/config/ports.conf"
CONF="${BASE}/etc/udp/config.json"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

# Baris edukasi (sumber/checksum/peringatan lisensi/backup) hanya ditampilkan
# saat skrip dipanggil MANUAL atau dengan --verbose. Installer otomatis
# menyalakan MYTUNNEL_QUIET=1 supaya terminal hanya berisi proses install.
_q() { [ "${MYTUNNEL_QUIET:-0}" = "1" ] && return 0; echo -e "$@"; }


UDP_CUSTOM_URL="${UDP_CUSTOM_URL:-https://github.com/zhets/udp-custom/raw/main/udp-custom-linux-amd64}"
UDP_CUSTOM_SHA="2a1b5584c7947feb5a02e847e09795751024f63ce7137a353c2b9c2a4282d636"
UDP_CUSTOM_BIN="${BASE}/usr/local/bin/udp-custom"
[ -z "$BASE" ] && UDP_CUSTOM_BIN="/usr/local/bin/udp-custom"
[ -z "$BASE" ] && CONF="/etc/udp/config.json"
SERVICE="udp-custom"
LISTEN_PORT="${UDP_CUSTOM_LISTEN:-36712}"
# port yang TIDAK boleh dialihkan (dipakai layanan lain di server ini)
EXCLUDE_PORTS="22,444,90,80,443,53,5300,81,8080,8443,2082,2083,8880,3128,7100,9080,9088,1194,442,25000,7300,5667,6000-19999"

_get_ports(){
  # shellcheck disable=SC1090
  [ -f "$PF" ] && . "$PF" 2>/dev/null || true
  local p="1-65535"
  [ -n "${UDP_CUSTOM_PORT:-}" ] && p="$UDP_CUSTOM_PORT"
  p=$(printf '%s' "$p" | tr -d ' ' | tr ':' '-' | head -c 20)
  [ -z "$p" ] && p="1-65535"
  printf '%s' "$p"
}

_sha_of(){
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" 2>/dev/null | awk '{print $1}'
  else shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'; fi
}

_ufw_open(){
  command -v ufw >/dev/null 2>&1 || return 0
  ufw status 2>/dev/null | grep -q "Status: active" || return 0
  ufw status 2>/dev/null | grep -q "^${LISTEN_PORT}/udp" && { echo -e "${DIM}UFW: ${LISTEN_PORT}/udp sudah terbuka${RESET}"; return 0; }
  ufw allow "${LISTEN_PORT}/udp" >/dev/null 2>&1 && echo -e "${GREEN}UFW: ${LISTEN_PORT}/udp dibuka${RESET}" || echo -e "${YELLOW}UFW: gagal buka ${LISTEN_PORT}/udp (buka manual)${RESET}"
}

_ufw_close(){
  command -v ufw >/dev/null 2>&1 || return 0
  ufw status 2>/dev/null | grep -q "^${LISTEN_PORT}/udp" && ufw delete allow "${LISTEN_PORT}/udp" >/dev/null 2>&1 || true
}

_status(){
  echo -e "${CYAN}=== UDP-CUSTOM STATUS ===${RESET}"
  _q "${DIM}Sumber: $UDP_CUSTOM_URL${RESET}"
  echo -e "${DIM}SHA256 pin: $UDP_CUSTOM_SHA${RESET}"
  _q "${YELLOW}PERINGATAN: binary pihak ketiga / closed-source. Jalankan hanya kalau kamu percaya sumbernya.${RESET}"
  echo -e "${DIM}Rentang ports.conf: $(_get_ports) | listen internal :$LISTEN_PORT | exclude: $EXCLUDE_PORTS${RESET}"
  if [ -f "$CONF" ]; then echo -e "Config: ${GREEN}$CONF OK${RESET}"; sed 's/^/  /' "$CONF" 2>/dev/null; else echo -e "Config: ${YELLOW}belum ada ($CONF)${RESET}"; fi
  if [ -x "$UDP_CUSTOM_BIN" ]; then
    local got; got=$(_sha_of "$UDP_CUSTOM_BIN")
    if [ -n "$BASE" ]; then echo -e "Binary : ${GREEN}$UDP_CUSTOM_BIN OK (sim)${RESET}"
    elif [ "$got" = "$UDP_CUSTOM_SHA" ]; then echo -e "Binary : ${GREEN}$UDP_CUSTOM_BIN OK (sha cocok)${RESET}"
    else echo -e "Binary : ${RED}$UDP_CUSTOM_BIN sha BEDA${RESET}"; echo -e "  got: ${got:0:16}... expect ${UDP_CUSTOM_SHA:0:16}..."; fi
  else echo -e "Binary : ${YELLOW}belum terinstall${RESET}"; fi
  if [ -n "$BASE" ]; then
    [ -f "$BASE/etc/systemd/system/${SERVICE}.service" ] && echo -e "Service: ${GREEN}ON (sim)${RESET}" || echo -e "Service: ${YELLOW}OFF (sim)${RESET}"
  else
    echo -e "Service: $([ "$(systemctl is-active $SERVICE 2>/dev/null)" = active ] && echo "${GREEN}active${RESET}" || echo "${YELLOW}inactive${RESET}")"
    command -v ss >/dev/null 2>&1 && echo -e "Listen : $(ss -lunp 2>/dev/null | grep -c "$LISTEN_PORT") socket di :$LISTEN_PORT"
    iptables -t nat -S 2>/dev/null | grep -c "to-destination :$LISTEN_PORT" | sed 's/^/DNAT rules: /'
    command -v ufw >/dev/null 2>&1 && echo -e "UFW    : $(ufw status 2>/dev/null | grep -c "^${LISTEN_PORT}/udp") rule ${LISTEN_PORT}/udp"
  fi
}

_install(){
  echo -e "${CYAN}=== Install UDP-Custom (listen :$LISTEN_PORT, rentang $(_get_ports)) ===${RESET}"
  _q "${YELLOW}PERINGATAN KEAMANAN: binary UDP-Custom closed-source, tanpa lisensi resmi.${RESET}"
  _q "${YELLOW}Integritas dijaga lewat SHA256 yang dipin di script ini.${RESET}"
  echo -e "${DIM}Exclude (tidak dialihkan): $EXCLUDE_PORTS${RESET}"
  if [ -t 0 ] && [ -z "$MYTUNNEL_YES" ]; then
    echo -ne "${YELLOW}Lanjut install UDP-Custom? [y/N]: ${RESET}"; read -r ans; case "$ans" in y|Y|yes|YES) ;; *) echo "Batal"; return 1;; esac
  fi
  mkdir -p "$(dirname "$UDP_CUSTOM_BIN")" "$(dirname "$CONF")" "${BASE}/var/log" "${BASE}/etc/systemd/system" 2>/dev/null || true

  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi download -> $UDP_CUSTOM_BIN${RESET}"
    printf '#!/bin/bash\necho "udp-custom sim listen %s exclude %s"\nwhile true; do sleep 3600; done\n' "$LISTEN_PORT" "$EXCLUDE_PORTS" > "$UDP_CUSTOM_BIN"
    chmod 755 "$UDP_CUSTOM_BIN"
  else
    echo -ne "${DIM}Download $UDP_CUSTOM_URL ...${RESET}"
    if command -v curl >/dev/null 2>&1; then curl -4 -fsSL --max-time 120 -o "$UDP_CUSTOM_BIN.part" "$UDP_CUSTOM_URL" || { echo -e " ${RED}gagal${RESET}"; rm -f "$UDP_CUSTOM_BIN.part"; return 1; }
    else wget -q -O "$UDP_CUSTOM_BIN.part" "$UDP_CUSTOM_URL" || { echo -e " ${RED}gagal${RESET}"; rm -f "$UDP_CUSTOM_BIN.part"; return 1; }; fi
    echo -e " ${GREEN}ok${RESET}"
    local got; got=$(_sha_of "$UDP_CUSTOM_BIN.part")
    if [ "$got" != "$UDP_CUSTOM_SHA" ]; then
      echo -e "${RED}SHA256 TIDAK COCOK - dibatalkan.${RESET}"
      echo -e "  got   : $got"
      echo -e "  expect: $UDP_CUSTOM_SHA"
      rm -f "$UDP_CUSTOM_BIN.part"
      return 1
    fi
    echo -e "${GREEN}SHA256 cocok${RESET}"
    mv -f "$UDP_CUSTOM_BIN.part" "$UDP_CUSTOM_BIN"
    chmod 755 "$UDP_CUSTOM_BIN"
  fi

  cat > "$CONF" <<JSONEOF
{
  "listen": ":${LISTEN_PORT}",
  "stream_buffer": 33554432,
  "receive_buffer": 83886080,
  "auth": {
    "mode": "passwords"
  }
}
JSONEOF
  chmod 644 "$CONF"

  cat > "${BASE}/etc/systemd/system/${SERVICE}.service" <<SVCEOF
[Unit]
Description=mytunnel UDP-Custom (ePro v1.4) listen :${LISTEN_PORT}
After=network-pre.target zivpn.service
Before=zivpn.service
Wants=network-pre.target
DefaultDependencies=no

[Service]
Type=simple
# PENTING: binary udp-custom (zhets v1.4) TIDAK memasang iptables DNAT sendiri
# (tidak ada string iptables di dalam binary), meski komentar lama mengira sebaliknya.
# Tanpa DNAT, rentang 1-65535 mati -> klien "host:1-65535@user:pass" (SSH UDP /
# HTTP Custom) tak bisa konek. Karena itu DNAT dipasang DI SINI.
# ZiVPN WAJIB di-ACCEPT lebih dulu agar tak tertelan redirect 1-65535.
# SlowDNS (:53) + :5300 WAJIB di-RETURN juga. Tanpa ini, REDIRECT 1-65535
# menangkap UDP :53 SEBELUM sampai ke socket slowdns-server -> slowdns tak
# pernah menerima query (balasan timeout dari luar). --exclude 53 hanya
# memengaruhi binary udp-custom, bukan rule kernel PREROUTING ini.
# Sama untuk OpenVPN-DNS :53 (protokol udp, ikut tertelan).
# RETURN bukan ACCEPT: biarkan paket lanjut ke socket slowdns (listener :53).
ExecStartPre=-/bin/bash -c '\
iptables -t nat -C PREROUTING -p udp --dport ${LISTEN_PORT} -j ACCEPT 2>/dev/null || \
iptables -t nat -I PREROUTING -p udp --dport ${LISTEN_PORT} -j ACCEPT; \
iptables -t nat -C PREROUTING -p udp --dport 53 -j RETURN 2>/dev/null || \
iptables -t nat -I PREROUTING -p udp --dport 53 -j RETURN; \
iptables -t nat -C PREROUTING -p udp --dport 5300 -j RETURN 2>/dev/null || \
iptables -t nat -I PREROUTING -p udp --dport 5300 -j RETURN; \
iptables -t nat -C PREROUTING -p udp --dport 1:65535 -j REDIRECT --to-ports ${LISTEN_PORT} 2>/dev/null || \
iptables -t nat -A PREROUTING -p udp --dport 1:65535 -j REDIRECT --to-ports ${LISTEN_PORT}'
ExecStop=-/bin/bash -c 'iptables -t nat -D PREROUTING -p udp --dport 1:65535 -j REDIRECT --to-ports ${LISTEN_PORT} 2>/dev/null; iptables -t nat -D PREROUTING -p udp --dport ${LISTEN_PORT} -j ACCEPT 2>/dev/null'
ExecStart=${UDP_CUSTOM_BIN} server --config ${CONF} --exclude ${EXCLUDE_PORTS}
WorkingDirectory=$(dirname "$CONF")
Restart=always
RestartSec=2s
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
SVCEOF

  if [ -n "$BASE" ]; then
    echo -e "${GREEN}[TEST MODE] unit ${SERVICE}.service dibuat${RESET}"
    ah_log "udp-custom install sim listen $LISTEN_PORT" 2>/dev/null || true
    return 0
  fi

  systemctl daemon-reload 2>/dev/null || true
  systemctl enable "$SERVICE" >/dev/null 2>&1 || true
  systemctl restart "$SERVICE" 2>/dev/null || true
  sleep 3
  if [ "$(systemctl is-active "$SERVICE" 2>/dev/null)" != "active" ]; then
    echo -e "${RED}Service gagal start. Log terakhir:${RESET}"
    journalctl -u "$SERVICE" --no-pager -n 8 2>/dev/null | tail -8
    return 1
  fi
  echo -e "${GREEN}Service $SERVICE active (listen UDP :$LISTEN_PORT)${RESET}"
  _ufw_open
  local n
  n=$(iptables -t nat -S 2>/dev/null | grep -c "to-destination :$LISTEN_PORT" || true)
  echo -e "DNAT rules dibuat: ${GREEN}${n}${RESET} (rentang minus exclude)"
  ah_log "udp-custom install ok listen $LISTEN_PORT dnats $n" 2>/dev/null || true
}

_uninstall(){
  echo -e "${CYAN}=== Uninstall UDP-Custom ===${RESET}"
  _ufw_close
  if [ -n "$BASE" ]; then
    rm -f "$BASE/etc/systemd/system/${SERVICE}.service" "$UDP_CUSTOM_BIN" "$CONF"
    echo -e "${GREEN}[TEST MODE] dibersihkan${RESET}"
    return 0
  fi
  systemctl stop "$SERVICE" 2>/dev/null || true
  systemctl disable "$SERVICE" 2>/dev/null || true
  # DNAT rules dibuat runtime oleh binary -> hapus manual kalau masih tersisa
  iptables -t nat -S 2>/dev/null | grep "to-destination :$LISTEN_PORT" | sed 's/^-A /-D /' | while read -r rule; do
    # shellcheck disable=SC2086
    iptables -t nat $rule 2>/dev/null || true
  done
  rm -f "/etc/systemd/system/${SERVICE}.service" "$UDP_CUSTOM_BIN" "$CONF"
  rmdir "$(dirname "$CONF")" 2>/dev/null || true
  systemctl daemon-reload 2>/dev/null || true
  echo -e "${GREEN}Dihapus.${RESET}"
}

case "${1:-status}" in
  install)   _install ;;
  uninstall) _uninstall ;;
  status)    _status ;;
  *) echo "Pakai: $0 {install|uninstall|status}"; exit 1 ;;
esac
__EMBED_EOF__
chmod 755 "$ETC/setup/udp-custom.sh"
cat > "$ETC/setup/ohp.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/ohp.sh - Open HTTP Puncher (OHP) 9080->SSH, 9088->OpenVPN
# Sumber resmi: https://github.com/lfasmpao/open-http-puncher (MIT)
# Alternatif build: joawardjan/ohp - kedua HTTPS github.com
# shellcheck disable=SC1091,SC1090
set -e
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
PF="${ETC}/config/ports.conf"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

# Baris edukasi (sumber/checksum/peringatan lisensi/backup) hanya ditampilkan
# saat skrip dipanggil MANUAL atau dengan --verbose. Installer otomatis
# menyalakan MYTUNNEL_QUIET=1 supaya terminal hanya berisi proses install.
_q() { [ "${MYTUNNEL_QUIET:-0}" = "1" ] && return 0; echo -e "$@"; }


die(){ echo -e "${RED}✗ $1${RESET}" | tee -a "$LOG" 2>/dev/null || true; echo -e "${YELLOW}Penyebab: $2${RESET}" >&2; exit 1; }

_get_ports(){
  # shellcheck disable=SC1090
  [ -f "$PF" ] && . "$PF" 2>/dev/null || true
  local ssh_p ovpn_p
  ssh_p="9080"; ovpn_p="9088"
  [ -n "${OHP_SSH_PORT:-}" ] && ssh_p=$(echo "$OHP_SSH_PORT" | cut -d',' -f1 | tr -d ' ')
  [ -n "${OHP_OVPN_PORT:-}" ] && ovpn_p=$(echo "$OHP_OVPN_PORT" | cut -d',' -f1 | tr -d ' ')
  [ -z "$ssh_p" ] && ssh_p="9080"
  [ -z "$ovpn_p" ] && ovpn_p="9088"
  echo "$ssh_p $ovpn_p"
}

BIN_DST(){
  if [ -n "$BASE" ]; then echo "${BASE}/usr/local/bin/ohp"; else echo "/usr/local/bin/ohp"; fi
}

# Official sources (HTTPS only)
OHP_URL_AMD64="https://github.com/darkrenz/open-http-puncher/releases/download/0.1/ohpserver-linux32.zip"
OHP_URL_ALT="https://github.com/Erwingwapo999/Open-http-puncher/releases/download/1.0/ohpserver-linux32.zip"
# sha256 binary `ohpserver` di dalam zip (kedua mirror menghasilkan zip identik:
# 809338129e9aa43b9267731530869a211627c99fe9cb7155fb31021bfec8f781).
# Dipin supaya versi yang dijalankan selalu sama; kosongkan hanya bila memang
# ingin menerima build upstream apa pun (tidak disarankan).
OHP_SHA256="${OHP_SHA256:-0ffa04128f8f4fa194ea78ac37bd9c87ab014e2e2d4a84c2221b5fac2ce2584e}"

install_ohp(){
  local ssh_port ovpn_port
  read -r ssh_port ovpn_port <<< "$(_get_ports)"
  echo -e "${CYAN}[ohp] Setup OHP: $ssh_port->SSH, $ovpn_port->OpenVPN...${RESET}" | tee -a "$LOG" 2>/dev/null || true
  _q "${YELLOW}Sumber: $OHP_URL_AMD64 (github.com/lfasmpao/open-http-puncher, MIT)${RESET}"
  _q "${YELLOW}Alternatif: $OHP_URL_ALT (github.com/joawardjan/ohp)${RESET}"
  _q "${YELLOW}Download: HTTPS only, checksum sha256 ditampilkan${RESET}"
  if [ -n "$OHP_SHA256" ]; then _q "${YELLOW}Expect sha256: $OHP_SHA256${RESET}"; else _q "${YELLOW}Expect sha256: (upstream tidak publish, tampilkan got hash)${RESET}"; fi
  _q "${YELLOW}Peringatan: Jika sumber tertutup/pihak ketiga, hash ditampilkan untuk audit manual${RESET}"

  local bin
  bin=$(BIN_DST)

  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi download ohp${RESET}"
    mkdir -p "$(dirname "$bin")" "${BASE}/var/log" "${BASE}/etc/systemd/system" 2>/dev/null || true
    cat > "$bin" <<'STUB'
#!/bin/bash
# ohp stub for TEST MODE - args: -a 127.0.0.1:22 -b 0.0.0.0:9080  atau -a 127.0.0.1:1194 -b 0.0.0.0:9088
echo "ohp stub $@"
while true; do sleep 3600; done
STUB
    chmod +x "$bin" 2>/dev/null || true
    echo -e "${GREEN}Stub ohp: $bin${RESET}"
    sha256sum "$bin" 2>/dev/null | awk '{print "  sha256: " $1}' || true
  else
    if [ -x "$bin" ]; then
      echo -e "${GREEN}ohp sudah ada: $bin ($("$bin" 2>&1 | head -1 || echo "bin"))${RESET}"
      sha256sum "$bin" 2>/dev/null | awk '{print "  sha256 existing: " $1}' || true
    else
      _q "${CYAN}Download ohp dari sumber resmi (HTTPS)...${RESET}"
      local tmp
      tmp=$(mktemp)
      local ok=0
      # coba sumber 1
      if command -v curl >/dev/null 2>&1; then
        echo -e "${CYAN}curl -fsSL $OHP_URL_AMD64 -> $tmp${RESET}"
        if curl -fsSL --proto '=https' --tlsv1.2 "$OHP_URL_AMD64" -o "$tmp" 2>&1; then
          ok=1
        else
          echo -e "${YELLOW}Sumber 1 gagal, coba alternatif...${RESET}"
          if curl -fsSL --proto '=https' --tlsv1.2 "$OHP_URL_ALT" -o "$tmp" 2>&1; then ok=1; fi
        fi
      elif command -v wget >/dev/null 2>&1; then
        echo -e "${CYAN}wget $OHP_URL_AMD64 -> $tmp${RESET}"
        if wget -q --https-only "$OHP_URL_AMD64" -O "$tmp" 2>&1; then ok=1
        else wget -q --https-only "$OHP_URL_ALT" -O "$tmp" 2>&1 && ok=1 || true; fi
      else
        rm -f "$tmp" 2>/dev/null || true
        die "curl/wget tidak ada" "Install curl"
      fi
      if [ "$ok" != "1" ] || [ ! -s "$tmp" ]; then
        rm -f "$tmp" 2>/dev/null || true
        die "Download ohp gagal dari kedua sumber" "Cek koneksi https://github.com/lfasmpao/open-http-puncher"
      fi
      # verify checksum
      local got=""
      if command -v sha256sum >/dev/null 2>&1; then got=$(sha256sum "$tmp" 2>/dev/null | awk '{print $1}')
      elif command -v shasum >/dev/null 2>&1; then got=$(shasum -a 256 "$tmp" 2>/dev/null | awk '{print $1}')
      fi
      echo -e "${CYAN}sha256 got: ${got:-unknown}${RESET}"
      # (verifikasi SHA256 dilakukan setelah ekstrak zip: lihat di bawah)
      # upstream hanya merilis ZIP (statik 32-bit, jalan di x86_64) -> ekstrak bila zip
      if head -c 2 "$tmp" 2>/dev/null | grep -q "PK"; then
        command -v unzip >/dev/null 2>&1 || apt-get install -y unzip >/dev/null 2>&1 || true
        local _dz; _dz=$(mktemp -d)
        unzip -o -q "$tmp" -d "$_dz" >/dev/null 2>&1 || die "unzip ohp gagal" "Cek unzip"
        local _exe; _exe=$(find "$_dz" -type f \( -name "ohpserver*" -o -name "ohp" \) 2>/dev/null | head -1)
        [ -z "$_exe" ] && _exe=$(find "$_dz" -type f 2>/dev/null | head -1)
        [ -n "$_exe" ] && cp -a "$_exe" "$tmp.bin" 2>/dev/null && mv -f "$tmp.bin" "$tmp"
        rm -rf "$_dz" 2>/dev/null || true
      fi
      # verifikasi SHA256 binary hasil ekstrak (zip di-repack upstream tanpa
      # mengubah binary, jadi hash binary-lah yang stabil untuk dipin).
      local got2; got2=$(sha256sum "$tmp" 2>/dev/null | awk '{print $1}')
      _q "${CYAN}sha256 binary: ${got2:-unknown}${RESET}"
      if [ -n "$OHP_SHA256" ] && [ -n "$got2" ] && [ "$got2" != "$OHP_SHA256" ]; then
        rm -f "$tmp" 2>/dev/null || true
        die "checksum mismatch" "exp $OHP_SHA256 got $got2 (sumber berubah? audit manual sebelum menerima)"
      fi
      _q "${GREEN}sha256 cocok - binary sesuai yang di-pin${RESET}"
      # basic file check (should be ELF)
      if command -v file >/dev/null 2>&1; then file "$tmp" 2>&1 | head -1 || true; fi
      # install
      mkdir -p "$(dirname "$bin")" 2>/dev/null || true
      cp -a "$tmp" "$bin" 2>/dev/null || true
      chmod +x "$bin" 2>/dev/null || true
      rm -f "$tmp" 2>/dev/null || true
      if [ ! -x "$bin" ]; then die "ohp tidak executable setelah install: $bin" "Cek $bin"; fi
      echo -e "${GREEN}ohp terinstall: $bin${RESET}"
      ls -lh "$bin" 2>&1 | sed 's/^/  /'
      sha256sum "$bin" 2>/dev/null | awk '{print "  sha256: " $1}' || true
    fi
  fi

  # Determine SSH target (prefer 444, fallback 22)
  local ssh_target="127.0.0.1:22"
  # shellcheck disable=SC1090
  [ -f "$PF" ] && . "$PF" 2>/dev/null || true
  if [ -n "${OPENSSH_PORT:-}" ]; then
    local op
    op=$(echo "$OPENSSH_PORT" | cut -d',' -f1 | tr -d ' ')
    if [ -n "$op" ]; then ssh_target="127.0.0.1:$op"; fi
  fi
  local ovpn_target="127.0.0.1:1194"
  if [ -n "${OPENVPN_TCP_PORT:-}" ]; then
    local otp
    otp=$(echo "$OPENVPN_TCP_PORT" | cut -d',' -f1 | tr -d ' ')
    [ -n "$otp" ] && ovpn_target="127.0.0.1:$otp"
  fi

  echo -e "${CYAN}Target: OHP $ssh_port -> $ssh_target, OHP $ovpn_port -> $ovpn_target${RESET}"

  # Services
  local svc_ssh="/etc/systemd/system/mytunnel-ohp-ssh.service"
  local svc_ovpn="/etc/systemd/system/mytunnel-ohp-ovpn.service"
  if [ -n "$BASE" ]; then
    svc_ssh="${BASE}/etc/systemd/system/mytunnel-ohp-ssh.service"
    svc_ovpn="${BASE}/etc/systemd/system/mytunnel-ohp-ovpn.service"
  fi
  mkdir -p "$(dirname "$svc_ssh")" 2>/dev/null || true

  # Backup existing
  for svc in "$svc_ssh" "$svc_ovpn"; do
    if [ -f "$svc" ]; then cp -a "$svc" "${svc}.bak-$(date +%Y%m%d-%H%M%S 2>/dev/null)" 2>/dev/null || true; fi
  done

  cat > "$svc_ssh" <<SVC_EOF
[Unit]
Description=mytunnel OHP SSH $ssh_port -> $ssh_target
After=network.target

[Service]
Type=simple
ExecStart=$bin -port $ssh_port -proxy $ssh_target -tunnel 127.0.0.1:2222
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
SVC_EOF
  cat > "$svc_ovpn" <<SVC_EOF2
[Unit]
Description=mytunnel OHP OVPN $ovpn_port -> $ovpn_target
After=network.target

[Service]
Type=simple
ExecStart=$bin -port $ovpn_port -proxy $ovpn_target -tunnel 127.0.0.1:2223
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
SVC_EOF2
  chmod 644 "$svc_ssh" "$svc_ovpn" 2>/dev/null || true
  echo -e "${GREEN}Service: $svc_ssh & $svc_ovpn${RESET}"

  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi enable ohp${RESET}"
    mkdir -p "${BASE}/var/log" 2>/dev/null || true
    echo "ohp sim $ssh_port->$ssh_target $ovpn_port->$ovpn_target" > "${BASE}/var/log/ohp-sim.log" 2>/dev/null || true
    chmod 644 "$BASE/var/log/ohp-sim.log" 2>/dev/null || true; chmod 644 "${BASE}/var/log/ohp-sim.log" 2>/dev/null || true
  else
    systemctl daemon-reload 2>/dev/null || true
    systemctl enable mytunnel-ohp-ssh 2>/dev/null || true
    systemctl enable mytunnel-ohp-ovpn 2>/dev/null || true
    systemctl restart mytunnel-ohp-ssh 2>/dev/null || true
    systemctl restart mytunnel-ohp-ovpn 2>/dev/null || true
    sleep 1
    for s in mytunnel-ohp-ssh mytunnel-ohp-ovpn; do
      if systemctl is-active "$s" >/dev/null 2>&1 || pgrep -f "ohp.*:.*$ssh_port" >/dev/null 2>&1; then
        echo -e "${GREEN}$s aktif${RESET}"
      else
        echo -e "${YELLOW}$s belum aktif, cek: journalctl -u $s -n 20${RESET}"
      fi
    done
    ss -tlnp 2>/dev/null | grep -E ":(${ssh_port}|${ovpn_port}) " | head -n 10 || true
  fi
  echo -e "${GREEN}[ohp] Selesai: $ssh_port->SSH, $ovpn_port->OVPN${RESET}" | tee -a "$LOG" 2>/dev/null || true
}

uninstall_ohp(){
  echo -e "${CYAN}[ohp] Uninstall...${RESET}"
  local bin svc_ssh svc_ovpn
  bin=$(BIN_DST)
  svc_ssh="/etc/systemd/system/mytunnel-ohp-ssh.service"
  svc_ovpn="/etc/systemd/system/mytunnel-ohp-ovpn.service"
  if [ -n "$BASE" ]; then svc_ssh="${BASE}/etc/systemd/system/mytunnel-ohp-ssh.service"; svc_ovpn="${BASE}/etc/systemd/system/mytunnel-ohp-ovpn.service"; fi
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi uninstall ohp${RESET}"
    rm -f "$svc_ssh" "$svc_ovpn" "${BASE}/var/log/ohp-sim.log" 2>/dev/null || true
    rm -f "${svc_ssh}.bak-"* "${svc_ovpn}.bak-"* 2>/dev/null || true
    echo -e "${GREEN}[TEST MODE] ohp uninstall sim selesai${RESET}"
    return 0
  fi
  systemctl stop mytunnel-ohp-ssh mytunnel-ohp-ovpn 2>/dev/null || true
  systemctl disable mytunnel-ohp-ssh mytunnel-ohp-ovpn 2>/dev/null || true
  pkill -f "ohp.*-b 0.0.0.0" 2>/dev/null || true
  rm -f "$svc_ssh" "$svc_ovpn" 2>/dev/null || true
  systemctl daemon-reload 2>/dev/null || true
  # keep binary (optional)
  # rm -f "$bin" 2>/dev/null || true
  echo -e "${GREEN}[ohp] Uninstall selesai (binary $bin dipertahankan)${RESET}"
}

status_ohp(){
  local ssh_port ovpn_port bin svc_ssh svc_ovpn
  read -r ssh_port ovpn_port <<< "$(_get_ports)"
  bin=$(BIN_DST)
  svc_ssh="/etc/systemd/system/mytunnel-ohp-ssh.service"
  svc_ovpn="/etc/systemd/system/mytunnel-ohp-ovpn.service"
  if [ -n "$BASE" ]; then svc_ssh="${BASE}/etc/systemd/system/mytunnel-ohp-ssh.service"; svc_ovpn="${BASE}/etc/systemd/system/mytunnel-ohp-ovpn.service"; fi
  echo "OHP_SSH_PORT=$ssh_port OHP_OVPN_PORT=$ovpn_port"
  echo "bin: $bin $([ -x "$bin" ] && echo "exists" || echo "missing")"
  [ -x "$bin" ] && sha256sum "$bin" 2>/dev/null | awk '{print "  sha256: " $1}' || true
  echo "svc ssh: $svc_ssh $([ -f "$svc_ssh" ] && echo "exists" || echo "missing")"
  echo "svc ovpn: $svc_ovpn $([ -f "$svc_ovpn" ] && echo "exists" || echo "missing")"
  if [ -f "$svc_ssh" ]; then grep -E "ExecStart|Description" "$svc_ssh" 2>/dev/null | head -n 5; fi
  if [ -f "$svc_ovpn" ]; then grep -E "ExecStart|Description" "$svc_ovpn" 2>/dev/null | head -n 5; fi
  if command -v ss >/dev/null 2>&1; then ss -tlnp 2>/dev/null | grep -E ":(${ssh_port}|${ovpn_port}) " | head -n 10 || echo "(ss no :$ssh_port/$ovpn_port)"; fi
  if [ -z "$BASE" ]; then for s in mytunnel-ohp-ssh mytunnel-ohp-ovpn; do echo -n "$s: "; systemctl is-active "$s" 2>/dev/null || echo "inactive"; done
  else [ -f "${BASE}/var/log/ohp-sim.log" ] && cat "${BASE}/var/log/ohp-sim.log" || echo "sim inactive"; fi
}

case "${1:-install}" in
  install) install_ohp ;;
  uninstall|remove) uninstall_ohp ;;
  status) status_ohp ;;
  *) echo "Usage: $0 [install|uninstall|status]" >&2; exit 2 ;;
esac

__EMBED_EOF__
chmod 755 "$ETC/setup/ohp.sh"
cat > "$ETC/setup/openvpn.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/openvpn.sh - OpenVPN TCP 1194 / UDP 25000 / SSL 442 + PAM + zip :81
# Sumber resmi: apt openvpn + easy-rsa (https, apt verify)
# 80/443 exclusive nginx -> SSL pakai 442 (bukan 443), TUNNELING prioritas. Validasi + rollback.
# shellcheck disable=SC1091,SC1090
set -e
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
PF="${ETC}/config/ports.conf"
DOMAIN_FILE="${ETC}/config/domain.txt"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

# Baris edukasi (sumber/checksum/peringatan lisensi/backup) hanya ditampilkan
# saat skrip dipanggil MANUAL atau dengan --verbose. Installer otomatis
# menyalakan MYTUNNEL_QUIET=1 supaya terminal hanya berisi proses install.
_q() { [ "${MYTUNNEL_QUIET:-0}" = "1" ] && return 0; echo -e "$@"; }


die(){ echo -e "${RED}✗ $1${RESET}" | tee -a "$LOG" 2>/dev/null || true; echo -e "${YELLOW}Penyebab: $2${RESET}" >&2; return 1; }

_get_domain(){
  local d=""
  if [ -f "$DOMAIN_FILE" ]; then d=$(head -1 "$DOMAIN_FILE" 2>/dev/null | tr -d ' \n' | tr '[:upper:]' '[:lower:]'); fi
  [ -z "$d" ] || [ "$d" = "-" ] && d="example.com"
  echo "$d"
}

_get_ports(){
  # shellcheck disable=SC1090
  [ -f "$PF" ] && . "$PF" 2>/dev/null || true
  local tcp_p udp_p ssl_p dns_p ohp_p cfg_p
  tcp_p="1194"; udp_p="25000"; ssl_p="442"; dns_p="53"; ohp_p="9088"; cfg_p="81"
  [ -n "${OPENVPN_TCP_PORT:-}" ] && tcp_p=$(echo "$OPENVPN_TCP_PORT" | cut -d',' -f1 | tr -d ' ')
  [ -n "${OPENVPN_UDP_PORT:-}" ] && udp_p=$(echo "$OPENVPN_UDP_PORT" | cut -d',' -f1 | tr -d ' ')
  [ -n "${OPENVPN_SSL_PORT:-}" ] && ssl_p=$(echo "$OPENVPN_SSL_PORT" | cut -d',' -f1 | tr -d ' ')
  [ -n "${OPENVPN_DNS_PORT:-}" ] && dns_p=$(echo "$OPENVPN_DNS_PORT" | cut -d',' -f1 | tr -d ' ')
  [ -n "${OHP_OVPN_PORT:-}" ] && ohp_p=$(echo "$OHP_OVPN_PORT" | cut -d',' -f1 | tr -d ' ')
  [ -n "${CONFIG_PORT:-}" ] && cfg_p=$(echo "$CONFIG_PORT" | cut -d',' -f1 | tr -d ' ')
  [ -z "$tcp_p" ] && tcp_p="1194"
  [ -z "$udp_p" ] && udp_p="25000"
  [ -z "$ssl_p" ] && ssl_p="442"
  echo "$tcp_p $udp_p $ssl_p $dns_p $ohp_p $cfg_p"
}

_ovpn_dir(){
  if [ -n "$BASE" ]; then echo "${BASE}/etc/openvpn"; else echo "/etc/openvpn"; fi
}

_www_root(){
  if [ -n "$BASE" ]; then echo "${BASE}/var/www/html"; else echo "/var/www/html"; fi
}

_find_pam_plugin(){
  local p=""
  # universal: find via find /usr/lib -name openvpn-plugin-auth-pam.so
  p=$(find /usr/lib -name "openvpn-plugin-auth-pam.so" 2>/dev/null | head -1)
  if [ -z "$p" ] && [ -n "$BASE" ]; then
    # test mode fallback: check common paths
    for cand in "/usr/lib/x86_64-linux-gnu/openvpn/plugins/openvpn-plugin-auth-pam.so" "/usr/lib/openvpn/plugins/openvpn-plugin-auth-pam.so" "/usr/lib64/openvpn/plugins/openvpn-plugin-auth-pam.so"; do
      if [ -f "$cand" ]; then p="$cand"; break; fi
    done
  fi
  # test mode stub if not found
  if [ -z "$p" ] && [ -n "$BASE" ]; then p="/usr/lib/x86_64-linux-gnu/openvpn/plugins/openvpn-plugin-auth-pam.so"; fi
  echo "$p"
}

_gen_certs(){
  local ovpn_dir domain
  ovpn_dir=$(_ovpn_dir)
  domain=$(_get_domain)
  mkdir -p "$ovpn_dir" 2>/dev/null || true

  # backup existing easy-rsa/pki
  if [ -d "$ovpn_dir/pki" ] || [ -d "$ovpn_dir/easy-rsa" ]; then
    local bak
    bak="$ovpn_dir.bak-$(date +%Y%m%d-%H%M%S 2>/dev/null)"
    cp -a "$ovpn_dir" "$bak" 2>/dev/null || true
    _q "${YELLOW}Backup openvpn: $bak${RESET}"
  fi

  # check existing ca/server cert - reuse if valid
  if [ -f "$ovpn_dir/ca.crt" ] && [ -f "$ovpn_dir/server.crt" ] && [ -f "$ovpn_dir/server.key" ]; then
    echo -e "${GREEN}CA/server cert sudah ada, reuse (hapus $ovpn_dir/ca.crt untuk regenerate)${RESET}"
    return 0
  fi

  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Generate dummy CA/server cert via openssl${RESET}"
    # dummy CA
    openssl req -x509 -nodes -days 3650 -newkey rsa:2048 -keyout "$ovpn_dir/ca.key" -out "$ovpn_dir/ca.crt" -subj "/CN=$domain CA" >/dev/null 2>&1 || true
    openssl req -nodes -newkey rsa:2048 -keyout "$ovpn_dir/server.key" -out "$ovpn_dir/server.csr" -subj "/CN=$domain" >/dev/null 2>&1 || true
    openssl x509 -req -in "$ovpn_dir/server.csr" -CA "$ovpn_dir/ca.crt" -CAkey "$ovpn_dir/ca.key" -CAcreateserial -out "$ovpn_dir/server.crt" -days 3650 >/dev/null 2>&1 || cp "$ovpn_dir/ca.crt" "$ovpn_dir/server.crt" 2>/dev/null || true
    chmod 644 "$ovpn_dir/ca.srl" 2>/dev/null || true; chmod 644 "$ovpn_dir/server.csr" 2>/dev/null || true
    # dh dummy
    openssl dhparam -out "$ovpn_dir/dh.pem" 1024 >/dev/null 2>&1 || echo "dummy dh" > "$ovpn_dir/dh.pem" 2>/dev/null || true
    # ta.key dummy (openvpn --genkey)
    if command -v openvpn >/dev/null 2>&1; then openvpn --genkey --secret "$ovpn_dir/ta.key" 2>/dev/null || true; fi
    [ -f "$ovpn_dir/ta.key" ] || echo "dummy ta" > "$ovpn_dir/ta.key" 2>/dev/null || true
    chmod 600 "$ovpn_dir/ca.key" "$ovpn_dir/server.key" 2>/dev/null || true
    chmod 644 "$ovpn_dir/ca.crt" "$ovpn_dir/server.crt" "$ovpn_dir/dh.pem" 2>/dev/null || true
    echo -e "${GREEN}[TEST MODE] Dummy certs created${RESET}"
    ls -lh "$ovpn_dir/ca.crt" "$ovpn_dir/server.crt" 2>&1 | sed 's/^/  /'
    return 0
  fi

  echo -e "${CYAN}Generate CA/server cert via easy-rsa (official, HTTPS apt)...${RESET}"
  # install deps
  if ! command -v openssl >/dev/null 2>&1; then apt-get update -y >/dev/null 2>&1 || true; apt-get install -y openssl >/dev/null 2>&1 || true; fi
  if ! dpkg -l | grep -q easy-rsa 2>/dev/null && ! command -v easyrsa >/dev/null 2>&1; then
    echo -e "${CYAN}Install easy-rsa via apt...${RESET}"
    apt-get update -y >/dev/null 2>&1 || true
    apt-get install -y easy-rsa 2>/dev/null || apt-get install -y easy-rsa openvpn 2>/dev/null || true
  fi

  local easy_src="/usr/share/easy-rsa"
  if [ ! -d "$easy_src" ]; then easy_src=$(find /usr -name "easyrsa" -type f 2>/dev/null | head -1 | xargs dirname 2>/dev/null); fi
  if [ ! -d "$easy_src" ] || [ ! -f "$easy_src/easyrsa" ]; then
    echo -e "${YELLOW}easy-rsa tidak ditemukan, fallback openssl self-signed${RESET}"
    openssl req -x509 -nodes -days 3650 -newkey rsa:2048 -keyout "$ovpn_dir/ca.key" -out "$ovpn_dir/ca.crt" -subj "/CN=$domain CA" >/dev/null 2>&1 || true
    openssl req -nodes -newkey rsa:2048 -keyout "$ovpn_dir/server.key" -out "$ovpn_dir/server.csr" -subj "/CN=$domain" >/dev/null 2>&1 || true
    openssl x509 -req -in "$ovpn_dir/server.csr" -CA "$ovpn_dir/ca.crt" -CAkey "$ovpn_dir/ca.key" -CAcreateserial -out "$ovpn_dir/server.crt" -days 3650 >/dev/null 2>&1 || true
    chmod 644 "$ovpn_dir/ca.srl" 2>/dev/null || true; chmod 644 "$ovpn_dir/server.csr" 2>/dev/null || true
    openssl dhparam -out "$ovpn_dir/dh.pem" 2048 >/dev/null 2>&1 || openssl dhparam -out "$ovpn_dir/dh.pem" 1024 >/dev/null 2>&1 || true
    if command -v openvpn >/dev/null 2>&1; then openvpn --genkey --secret "$ovpn_dir/ta.key" 2>/dev/null || true; fi
    chmod 600 "$ovpn_dir/ca.key" "$ovpn_dir/server.key" 2>/dev/null || true
    chmod 644 "$ovpn_dir/ca.crt" "$ovpn_dir/server.crt" 2>/dev/null || true
    return 0
  fi

  echo -e "${CYAN}easy-rsa: $easy_src${RESET}"
  rm -rf "$ovpn_dir/easy-rsa" "$ovpn_dir/pki" 2>/dev/null || true
  mkdir -p "$ovpn_dir/easy-rsa" 2>/dev/null || true
  cp -a "$easy_src"/* "$ovpn_dir/easy-rsa/" 2>/dev/null || true
  chmod +x "$ovpn_dir/easy-rsa/easyrsa" 2>/dev/null || true

  # init pki non-interaktif
  export EASYRSA_BATCH=1
  export EASYRSA_REQ_CN="$domain"
  (
    cd "$ovpn_dir/easy-rsa" 2>/dev/null || exit 1
    ./easyrsa init-pki 2>&1 | tail -n 20 || true
    echo -e "${CYAN}Build CA...${RESET}"
    ./easyrsa --req-cn="$domain CA" build-ca nopass 2>&1 | tail -n 20 || true
    echo -e "${CYAN}Build server cert...${RESET}"
    ./easyrsa --req-cn="$domain" build-server-full server nopass 2>&1 | tail -n 20 || true
    ./easyrsa gen-dh 2>&1 | tail -n 20 || true
    if command -v openvpn >/dev/null 2>&1; then openvpn --genkey --secret "$ovpn_dir/ta.key" 2>/dev/null || true; fi
    # copy to ovpn_dir
    cp -a "pki/ca.crt" "$ovpn_dir/ca.crt" 2>/dev/null || true
    cp -a "pki/issued/server.crt" "$ovpn_dir/server.crt" 2>/dev/null || cp -a "pki/issued/server.crt" "$ovpn_dir/server.crt" 2>/dev/null || true
    cp -a "pki/private/ca.key" "$ovpn_dir/ca.key" 2>/dev/null || true
    cp -a "pki/private/server.key" "$ovpn_dir/server.key" 2>/dev/null || true
    if [ -f "pki/dh.pem" ]; then cp -a "pki/dh.pem" "$ovpn_dir/dh.pem" 2>/dev/null || true; fi
  ) || true

  # verify files exist
  for f in ca.crt server.crt server.key dh.pem; do
    if [ -f "$ovpn_dir/$f" ]; then echo -e "${GREEN}  $f OK${RESET}"; else echo -e "${YELLOW}  $f missing (akan fallback)${RESET}"; fi
  done
  # ta.key
  if [ ! -f "$ovpn_dir/ta.key" ] && command -v openvpn >/dev/null 2>&1; then openvpn --genkey --secret "$ovpn_dir/ta.key" 2>/dev/null || true; fi
  chmod 600 "$ovpn_dir/ca.key" "$ovpn_dir/server.key" 2>/dev/null || true
  chmod 644 "$ovpn_dir/ca.crt" "$ovpn_dir/server.crt" 2>/dev/null || true
  if [ ! -f "$ovpn_dir/ca.crt" ] || [ ! -f "$ovpn_dir/server.crt" ]; then
    echo -e "${YELLOW}Cert belum lengkap, fallback openssl${RESET}"
    openssl req -x509 -nodes -days 3650 -newkey rsa:2048 -keyout "$ovpn_dir/ca.key" -out "$ovpn_dir/ca.crt" -subj "/CN=$domain CA" >/dev/null 2>&1 || true
    openssl req -nodes -newkey rsa:2048 -keyout "$ovpn_dir/server.key" -out "$ovpn_dir/server.csr" -subj "/CN=$domain" >/dev/null 2>&1 || true
    openssl x509 -req -in "$ovpn_dir/server.csr" -CA "$ovpn_dir/ca.crt" -CAkey "$ovpn_dir/ca.key" -CAcreateserial -out "$ovpn_dir/server.crt" -days 3650 >/dev/null 2>&1 || true
    chmod 644 "$ovpn_dir/ca.srl" 2>/dev/null || true; chmod 644 "$ovpn_dir/server.csr" 2>/dev/null || true
  fi
  echo -e "${GREEN}Certs ready: $ovpn_dir${RESET}"
  ls -lh "$ovpn_dir/ca.crt" "$ovpn_dir/server.crt" 2>&1 | sed 's/^/  /'
  # checksum
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$ovpn_dir/ca.crt" 2>/dev/null | awk '{print "  sha256 ca.crt: " $1}' || true; fi
}

_write_server_conf(){
  local proto="$1" port="$2" dev="$3" ovpn_dir pam_plugin domain www_root
  # "ssl"/"dns" hanya NAMA PROFIL, bukan protokol OpenVPN. Map ke protokol valid.
  local ovpn_proto="$proto"
  case "$proto" in ssl) ovpn_proto="tcp" ;; dns) ovpn_proto="udp" ;; esac
  # Ubuntu/Debian 12: systemd-resolved menahan :53 di 127.0.0.53 (DNSStubListener).
  # OpenVPN-DNS port 53 tak bisa bind -> "Address already in use" (errno=98), restart
  # loop. Matikan stub SEBELUM menulis config. Idempoten + simpan backup utk uninstall.
  if [ "$proto" = "dns" ] && [ -z "$BASE" ]; then
    if [ -f /etc/systemd/resolved.conf ] && ! grep -qE "^\s*DNSStubListener\s*=\s*no" /etc/systemd/resolved.conf 2>/dev/null; then
      local _rb="/etc/systemd/resolved.conf.bak-openvpndns-$(date +%Y%m%d-%H%M%S)"
      cp -a /etc/systemd/resolved.conf "$_rb" 2>/dev/null || true
      mkdir -p /etc/systemd/resolved.conf.d 2>/dev/null || true
      printf "\n[Resolve]\nDNSStubListener=no\n" > /etc/systemd/resolved.conf.d/99-mytunnel-openvpndns.conf 2>/dev/null || true
      systemctl restart systemd-resolved 2>/dev/null || true
      echo -e "${YELLOW}DNSStubListener dimatikan utk OpenVPN-DNS :53 (backup $_rb)${RESET}"
    fi
  fi
  ovpn_dir=$(_ovpn_dir)
  domain=$(_get_domain)
  pam_plugin=$(_find_pam_plugin)
  www_root=$(_www_root)
  local conf="$ovpn_dir/server-${proto}.conf"
  mkdir -p "$(dirname "$conf")" 2>/dev/null || true
  if [ -f "$conf" ]; then cp -a "$conf" "${conf}.bak-$(date +%Y%m%d-%H%M%S 2>/dev/null)" 2>/dev/null || true; fi

  # find PAM plugin fallback
  if [ ! -f "$pam_plugin" ] && [ -z "$BASE" ]; then
    pam_plugin=$(find /usr -name "openvpn-plugin-auth-pam.so" 2>/dev/null | head -1)
    [ -z "$pam_plugin" ] && pam_plugin="/usr/lib/x86_64-linux-gnu/openvpn/plugins/openvpn-plugin-auth-pam.so"
  fi

  # DNS push: Cloudflare + Google
  cat > "$conf" <<CFG_EOF
# mytunnel openvpn $proto $port - managed by mytunnel
port $port
proto $ovpn_proto
dev $dev
ca $ovpn_dir/ca.crt
cert $ovpn_dir/server.crt
key $ovpn_dir/server.key
dh $ovpn_dir/dh.pem
auth SHA256
tls-auth $ovpn_dir/ta.key 0
topology subnet
server 10.8.0.0 255.255.255.0
ifconfig-pool-persist $ovpn_dir/ipp.txt
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 1.1.1.1"
push "dhcp-option DNS 8.8.8.8"
keepalive 10 120
cipher AES-256-GCM
data-ciphers AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305
persist-key
persist-tun
status $ovpn_dir/openvpn-status-$proto.log
verb 3
explicit-exit-notify 1
# PAM auth - username/password SSH yang sama (tanpa client cert)
plugin $pam_plugin login
username-as-common-name
verify-client-cert none
# revoke list (jika ada)
crl-verify $ovpn_dir/crl.pem
# allow duplicate cn handled via limitip? allow
duplicate-cn
CFG_EOF
  # if crl not exists, comment it
  if [ ! -f "$ovpn_dir/crl.pem" ]; then sed -i "s|^crl-verify|#crl-verify|" "$conf" 2>/dev/null || true; fi
  # if ta.key missing
  if [ ! -f "$ovpn_dir/ta.key" ]; then sed -i "/tls-auth/d" "$conf" 2>/dev/null || true; fi
  # explicit-exit-notify HANYA valid utk proto udp. Opsi ini di-heredoc utk SEMUA
  # proto, jadi di TCP/SSL openvpn error "Options error: --explicit-exit-notify
  # can only be used with --proto udp" -> service restart loop. Pemetaan: $ovpn_proto
  # = "udp" hanya utk proto udp & dns; tcp & ssl = tcp. Hapus di yang non-UDP.
  if [ "$ovpn_proto" != "udp" ]; then
    sed -i "/^explicit-exit-notify /d" "$conf" 2>/dev/null || true
  fi
  chmod 644 "$conf" 2>/dev/null || true
  echo -e "${GREEN}Server conf: $conf (port $port proto $proto)${RESET}"
}

_gen_client_ovpn(){
  local domain ovpn_dir www_root tcp_p udp_p ssl_p ohp_p
  domain=$(_get_domain)
  ovpn_dir=$(_ovpn_dir)
  www_root=$(_www_root)
  read -r tcp_p udp_p ssl_p _dns_p ohp_p _cfg_p <<< "$(_get_ports)"
  mkdir -p "$www_root" "$ovpn_dir/clients" 2>/dev/null || true

  # ensure ca.crt exists
  if [ ! -f "$ovpn_dir/ca.crt" ]; then echo -e "${YELLOW}ca.crt tidak ada, generate cert dulu${RESET}"; _gen_certs; fi

  local ca_content=""
  if [ -f "$ovpn_dir/ca.crt" ]; then ca_content=$(cat "$ovpn_dir/ca.crt" 2>/dev/null); fi
  local ta_content=""
  if [ -f "$ovpn_dir/ta.key" ]; then ta_content=$(cat "$ovpn_dir/ta.key" 2>/dev/null); fi

  # Helper to write ovpn
  _write_ovpn(){
    local name="$1" remote_port="$2" proto="$3" extra="$4"
    local f="$ovpn_dir/clients/$name.ovpn"
    cat > "$f" <<OVPN_EOF
client
dev tun
proto $proto
remote $domain $remote_port
resolv-retry infinite
nobind
persist-key
persist-tun
remote-cert-tls server
auth SHA256
cipher AES-256-GCM
data-ciphers AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305
verb 3
auth-user-pass
$extra
<ca>
$ca_content
</ca>
OVPN_EOF
    # ta.key optional
    if [ -n "$ta_content" ]; then
      cat >> "$f" <<TA_EOF
key-direction 1
<tls-auth>
$ta_content
</tls-auth>
TA_EOF
    fi
    chmod 644 "$f" 2>/dev/null || true
    echo -e "${GREEN}  $name.ovpn OK${RESET}"
  }

  # TCP 1194
  _write_ovpn "myvpn-tcp" "$tcp_p" "tcp" ""
  # UDP 25000
  _write_ovpn "myvpn-udp" "$udp_p" "udp" ""
  # SSL 442 (443 exclusive -> 442)
  _write_ovpn "myvpn-ssl" "$ssl_p" "tcp" ""
  # OHP 9088 -> via http-proxy? For OHP, client uses http-proxy to OHP port, then connect to OpenVPN
  # Simple: remote via OHP port + http-proxy directive
  _write_ovpn "myvpn-ohp" "$ohp_p" "tcp" "http-proxy $domain $ohp_p"

  # verify no private key leaked
  for f in "$ovpn_dir/clients"/*.ovpn; do
    if grep -q "BEGIN PRIVATE KEY\|BEGIN RSA PRIVATE KEY" "$f" 2>/dev/null; then
      echo -e "${RED}FAIL: private key bocor di $f${RESET}"
      rm -f "$f" 2>/dev/null || true
    fi
    if grep -q "BEGIN.*PRIVATE" "$f" 2>/dev/null; then echo -e "${RED}Private key leak check fail $f${RESET}"; fi
  done

  # zip: hanya .ovpn + ca.crt (DILARANG private key/password)
  local zipf="$www_root/myvpn-config.zip"
  mkdir -p "$www_root" 2>/dev/null || true
  # backup old zip
  if [ -f "$zipf" ]; then cp -a "$zipf" "${zipf}.bak-$(date +%Y%m%d-%H%M%S 2>/dev/null)" 2>/dev/null || true; fi
  if command -v zip >/dev/null 2>&1; then
    (cd "$ovpn_dir/clients" 2>/dev/null && zip -j "$zipf" ./*.ovpn 2>&1 | tail -n 20) || true
    (cd "$ovpn_dir" 2>/dev/null && zip -j "$zipf" ca.crt 2>&1 | tail -n 20) || true
  elif command -v python3 >/dev/null 2>&1; then
    python3 <<PYEOF 2>&1 | tail -n 20
import zipfile, os, glob
www="$www_root"
ovpn_dir="$ovpn_dir"
zipf=os.path.join(www, "myvpn-config.zip")
clients=glob.glob(os.path.join(ovpn_dir, "clients", "*.ovpn"))
with zipfile.ZipFile(zipf, 'w', zipfile.ZIP_DEFLATED) as z:
    for f in clients:
        z.write(f, os.path.basename(f))
    ca=os.path.join(ovpn_dir, "ca.crt")
    if os.path.exists(ca):
        z.write(ca, "ca.crt")
print("zip via python3 OK")
PYEOF
  else
    # fallback tar.gz then rename? but spec wants zip
    tar -czf "$zipf" -C "$ovpn_dir/clients" . 2>&1 | head -n 10 || true
    echo -e "${YELLOW}zip binary tidak ada, fallback tar.gz: $zipf${RESET}"
  fi

  # verify zip contents: must not contain private key or .key
  if command -v unzip >/dev/null 2>&1 && [ -f "$zipf" ]; then
    echo -e "${CYAN}Zip contents:${RESET}"
    unzip -l "$zipf" 2>&1 | head -n 30 || true
    if unzip -l "$zipf" 2>&1 | grep -qi "private\|\.key\|ta\.key"; then
      echo -e "${RED}FAIL: zip mengandung private key/ta.key${RESET}"
      # remove offending
      if [ -f "$zipf" ]; then rm -f "$zipf" 2>/dev/null || true; echo -e "${YELLOW}Zip dihapus karena leak${RESET}"; fi
      return 1
    fi
    echo -e "${GREEN}Zip aman: hanya .ovpn + ca.crt, tanpa private key${RESET}"
  elif [ -f "$zipf" ]; then
    echo -e "${CYAN}Zip dibuat: $zipf${RESET}"
    ls -lh "$zipf" 2>&1 | sed 's/^/  /'
  fi

  chmod 644 "$zipf" 2>/dev/null || true
  echo -e "${GREEN}Zip: $zipf${RESET}"
  ls -lh "$zipf" 2>&1 | sed 's/^/  /'
  # sha256
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$zipf" 2>/dev/null | awk '{print "  sha256: " $1}' || true; fi
}

_validate_openvpn(){
  local ovpn_dir
  ovpn_dir=$(_ovpn_dir)
  # simple validate: files exist + ovpn syntax if binary available
  for f in ca.crt server.crt server.key dh.pem; do
    if [ -f "$ovpn_dir/$f" ]; then echo -e "${GREEN}  $f OK${RESET}"; else echo -e "${YELLOW}  $f missing${RESET}"; fi
  done
  for proto in tcp udp ssl; do
    local conf="$ovpn_dir/server-$proto.conf"
    if [ -f "$conf" ]; then
      echo -e "${GREEN}  server-$proto.conf OK${RESET}"
      if [ -z "$BASE" ] && command -v openvpn >/dev/null 2>&1; then
        # validate via openvpn --config (dry, timeout 2s)
        timeout 2 openvpn --config "$conf" --verb 0 2>&1 | head -n 20 || true
      fi
    fi
  done
  # nginx 81 check
  local conf_nginx="${BASE}/etc/nginx/conf.d/mytunnel.conf"
  [ -z "$BASE" ] && conf_nginx="/etc/nginx/conf.d/mytunnel.conf"
  if [ -f "$conf_nginx" ]; then grep -q "listen 81" "$conf_nginx" && echo -e "${GREEN}  nginx 81 OK${RESET}" || echo -e "${YELLOW}  nginx 81 missing${RESET}"; fi
  return 0
}

install_openvpn(){
  local domain tcp_p udp_p ssl_p dns_p ohp_p cfg_p ovpn_dir www_root
  domain=$(_get_domain)
  read -r tcp_p udp_p ssl_p dns_p ohp_p cfg_p <<< "$(_get_ports)"
  ovpn_dir=$(_ovpn_dir)
  www_root=$(_www_root)
  echo -e "${CYAN}[openvpn] Setup OpenVPN TCP $tcp_p / UDP $udp_p / SSL $ssl_p (PAM, no client cert)...${RESET}" | tee -a "$LOG" 2>/dev/null || true
  _q "${YELLOW}Sumber: apt openvpn + easy-rsa (official Ubuntu/Debian, HTTPS apt verify)${RESET}"
  _q "${YELLOW}Auth: PAM plugin login (username/password SSH sama, tanpa client cert per akun)${RESET}"
  echo -e "${YELLOW}CA/server cert: easy-rsa batch (backup before, rollback on fail)${RESET}"
  _q "${YELLOW}Zip: $www_root/myvpn-config.zip (hanya .ovpn + ca.crt, DILARANG private key) via nginx :$cfg_p${RESET}"
  _q "${YELLOW}Note: 80/443 exclusive nginx -> SSL pakai $ssl_p (bukan 443, tunneling prioritas)${RESET}"
  # Check SlowDNS mutual exclusion for DNS 53
  local slowdns_active=0
  if [ -f "${ETC}/config/slowdns.conf" ] || [ -f "${ETC}/slowdns/server.key" ] || [ -n "$BASE" ] && [ -f "${BASE}/etc/mytunnel/slowdns/server.key" ]; then slowdns_active=1; fi
  if [ -f "/etc/mytunnel/slowdns/server.key" ]; then slowdns_active=1; fi
  if [ "$slowdns_active" = "1" ] && [ "$dns_p" = "53" ]; then
    echo -e "${YELLOW}SlowDNS aktif -> OpenVPN DNS 53 OFF (mutual exclusion, UDP 53->5300). Pakai TCP $tcp_p / UDP $udp_p / SSL $ssl_p + OHP $ohp_p${RESET}"
    dns_p=""
  fi

  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi install openvpn${RESET}"
    mkdir -p "$ovpn_dir" "$www_root" "${BASE}/etc/systemd/system" "${BASE}/var/log" 2>/dev/null || true
    # stub binary
    mkdir -p "${BASE}/usr/sbin" 2>/dev/null || true
    if ! command -v openvpn >/dev/null 2>&1 && [ ! -x "${BASE}/usr/sbin/openvpn" ]; then
      cat > "${BASE}/usr/sbin/openvpn" <<'STUB'
#!/bin/bash
if [ "$1" = "--genkey" ]; then echo "dummy ta" > "$3" 2>/dev/null || true; exit 0; fi
if [ "$1" = "--config" ]; then echo "openvpn stub config $2"; exit 0; fi
echo "openvpn stub $@"
STUB
      chmod +x "${BASE}/usr/sbin/openvpn" 2>/dev/null || true
    fi
    if ! command -v zip >/dev/null 2>&1 && ! command -v python3 >/dev/null 2>&1; then echo -e "${YELLOW}zip/python3 tidak ada, tapi fallback tar${RESET}"; fi
  else
    if ! command -v openvpn >/dev/null 2>&1; then
      echo -e "${CYAN}Install openvpn...${RESET}"
      apt-get update -y >/dev/null 2>&1 || true
      apt-get install -y openvpn easy-rsa zip openssl 2>/dev/null || apt-get install -y openvpn easy-rsa openssl 2>/dev/null || die "Gagal install openvpn" "Cek apt"
    fi
    if ! command -v zip >/dev/null 2>&1; then apt-get install -y zip >/dev/null 2>&1 || true; fi
    if ! dpkg -l | grep -q easy-rsa 2>/dev/null; then apt-get install -y easy-rsa >/dev/null 2>&1 || true; fi
  fi

  # UFW allow before start (keep 22/444)
  if [ -z "$BASE" ] && command -v ufw >/dev/null 2>&1; then
    for p in $tcp_p $udp_p $ssl_p $ohp_p $cfg_p; do
      [ -z "$p" ] && continue
      case "$p" in ''|*[!0-9]*) continue;; esac
      ufw allow "$p/tcp" >/dev/null 2>&1 || true
    done
    # udp for udp port + dns if needed
    for p in $udp_p $dns_p; do
      [ -z "$p" ] && continue
      case "$p" in ''|*[!0-9]*) continue;; esac
      ufw allow "$p/udp" >/dev/null 2>&1 || true
    done
    echo -e "${GREEN}UFW allow TCP $tcp_p,$ssl_p,$ohp_p,$cfg_p UDP $udp_p${RESET}"
  elif [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] simulasi ufw allow $tcp_p $udp_p $ssl_p $ohp_p $cfg_p${RESET}"
    mkdir -p "${BASE}/var/log" 2>/dev/null || true
    for p in $tcp_p $udp_p $ssl_p $ohp_p $cfg_p; do [ -n "$p" ] && echo "allow $p/tcp" >> "${BASE}/var/log/ufw-sim.log" 2>/dev/null || true; done
    chmod 644 "$BASE/var/log/ufw-sim.log" 2>/dev/null || true; chmod 644 "${BASE}/var/log/ufw-sim.log" 2>/dev/null || true
    for p in $udp_p $dns_p; do [ -n "$p" ] && echo "allow $p/udp" >> "${BASE}/var/log/ufw-sim.log" 2>/dev/null || true; done
    chmod 644 "$BASE/var/log/ufw-sim.log" 2>/dev/null || true; chmod 644 "${BASE}/var/log/ufw-sim.log" 2>/dev/null || true
    sort -u "${BASE}/var/log/ufw-sim.log" -o "${BASE}/var/log/ufw-sim.log" 2>/dev/null || true
  fi

  # backup before
  local ovpn_bak=""
  if [ -d "$ovpn_dir" ]; then
    ovpn_bak="${ovpn_dir}.bak-$(date +%Y%m%d-%H%M%S 2>/dev/null)"
    cp -a "$ovpn_dir" "$ovpn_bak" 2>/dev/null || true
  fi

  # gen certs
  if ! _gen_certs; then
    echo -e "${RED}Gagal generate certs, rollback${RESET}"
    if [ -n "$ovpn_bak" ] && [ -d "$ovpn_bak" ]; then rm -rf "$ovpn_dir" 2>/dev/null || true; cp -a "$ovpn_bak" "$ovpn_dir" 2>/dev/null || true; fi
    return 1
  fi

  # write server configs
  _write_server_conf "tcp" "$tcp_p" "tun0"
  _write_server_conf "udp" "$udp_p" "tun1"
  _write_server_conf "ssl" "$ssl_p" "tun2"
  # DNS 53 optional (if not slowdns)
  if [ -n "$dns_p" ]; then
    # Check if 53 already used by slowdns or systemd-resolved
    local use_dns=1
    if command -v ss >/dev/null 2>&1 && ss -ulnp 2>/dev/null | grep -q ":53 " && [ -z "$BASE" ]; then
      # check if slowdns or systemd-resolved owns 53
      if ss -ulnp 2>/dev/null | grep -q "slowdns\|dnstt" ; then
        echo -e "${YELLOW}Port 53 sudah dipakai SlowDNS, skip OpenVPN DNS 53 (rollback safe)${RESET}"
        use_dns=0
      elif [ -f "/etc/mytunnel/slowdns/server.key" ]; then
        echo -e "${YELLOW}SlowDNS config ada, skip DNS 53${RESET}"
        use_dns=0
      fi
    fi
    if [ "$use_dns" = "1" ]; then
      _write_server_conf "dns" "$dns_p" "tun3"
      # override proto for dns to udp
      sed -i "s/^proto .*/proto udp/" "$ovpn_dir/server-dns.conf" 2>/dev/null || true
      echo -e "${CYAN}OpenVPN DNS 53 server-dns.conf dibuat${RESET}"
    else
      echo -e "${YELLOW}Skip OpenVPN DNS 53 (mutual exclusion)${RESET}"
    fi
  fi

  # client ovpn + zip
  if ! _gen_client_ovpn; then
    echo -e "${RED}Gagal generate client ovpn/zip, rollback${RESET}"
    if [ -n "$ovpn_bak" ] && [ -d "$ovpn_bak" ]; then rm -rf "$ovpn_dir" 2>/dev/null || true; cp -a "$ovpn_bak" "$ovpn_dir" 2>/dev/null || true; fi
    return 1
  fi

  # validate
  if ! _validate_openvpn; then
    echo -e "${RED}Validasi OpenVPN gagal, rollback${RESET}"
    if [ -n "$ovpn_bak" ] && [ -d "$ovpn_bak" ]; then rm -rf "$ovpn_dir" 2>/dev/null || true; cp -a "$ovpn_bak" "$ovpn_dir" 2>/dev/null || true; fi
    return 1
  fi

  # systemd services (one per server conf)
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi systemd enable openvpn${RESET}"
    for proto in tcp udp ssl; do
      local svc="${BASE}/etc/systemd/system/mytunnel-openvpn-$proto.service"
      cat > "$svc" <<SVC_EOF
[Unit]
Description=mytunnel OpenVPN $proto
After=network.target

[Service]
Type=simple
ExecStart=${BASE}/usr/sbin/openvpn --config $ovpn_dir/server-$proto.conf
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
SVC_EOF
      chmod 644 "$svc" 2>/dev/null || true
    done
    if [ -f "$ovpn_dir/server-dns.conf" ]; then
      cat > "${BASE}/etc/systemd/system/mytunnel-openvpn-dns.service" <<SVC_EOF2
[Unit]
Description=mytunnel OpenVPN DNS 53
After=network.target
[Service]
Type=simple
ExecStart=${BASE}/usr/sbin/openvpn --config $ovpn_dir/server-dns.conf
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
SVC_EOF2
      chmod 644 "${BASE}/etc/systemd/system/mytunnel-openvpn-dns.service" 2>/dev/null || true
    fi
    mkdir -p "${BASE}/var/log" 2>/dev/null || true
    echo "openvpn sim $tcp_p $udp_p $ssl_p" > "${BASE}/var/log/openvpn-sim.log" 2>/dev/null || true
    chmod 644 "$BASE/var/log/openvpn-sim.log" 2>/dev/null || true; chmod 644 "${BASE}/var/log/openvpn-sim.log" 2>/dev/null || true
    # also sim for nginx 81 root already via nginx.sh
    mkdir -p "$www_root" 2>/dev/null || true
    echo -e "${GREEN}[TEST MODE] openvpn sim OK${RESET}"
  else
    # real: enable via systemd (openvpn@.service or custom)
    # Prefer openvpn@server-tcp etc, but use custom if needed
    systemctl daemon-reload 2>/dev/null || true
    # Try to use openvpn@ template if exists, else custom
    for proto in tcp udp ssl dns; do
      local conf="$ovpn_dir/server-$proto.conf"
      [ -f "$conf" ] || continue
      local svc="mytunnel-openvpn-$proto"
      local svcfile="/etc/systemd/system/${svc}.service"
      cat > "$svcfile" <<SVC_EOF3
[Unit]
Description=mytunnel OpenVPN $proto $proto
After=network.target

[Service]
Type=simple
ExecStart=/usr/sbin/openvpn --config $conf
Restart=always
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
SVC_EOF3
      chmod 644 "$svcfile" 2>/dev/null || true
      systemctl enable "$svc" 2>/dev/null || true
      systemctl restart "$svc" 2>/dev/null || true
    done
    sleep 1
    for proto in tcp udp ssl dns; do
      local svc="mytunnel-openvpn-$proto"
      if systemctl is-active "$svc" >/dev/null 2>&1 || pgrep -f "openvpn.*server-$proto" >/dev/null 2>&1; then
        echo -e "${GREEN}OpenVPN $proto aktif${RESET}"
      else
        echo -e "${YELLOW}OpenVPN $proto belum aktif, cek: journalctl -u $svc -n 20${RESET}"
      fi
    done
    ss -tlnp 2>/dev/null | grep -E ":($tcp_p|$ssl_p|$ohp_p) " | head -n 10 || true
    ss -ulnp 2>/dev/null | grep -E ":($udp_p|$dns_p) " | head -n 10 || true
  fi

  echo -e "${GREEN}[openvpn] Selesai: TCP $tcp_p / UDP $udp_p / SSL $ssl_p + zip $www_root/myvpn-config.zip${RESET}" | tee -a "$LOG" 2>/dev/null || true
  echo -e "${YELLOW}Isi zip: hanya .ovpn + ca.crt (tanpa private key). Test: unzip -l $www_root/myvpn-config.zip${RESET}"
}

uninstall_openvpn(){
  local ovpn_dir www_root domain
  ovpn_dir=$(_ovpn_dir)
  www_root=$(_www_root)
  echo -e "${CYAN}[openvpn] Uninstall...${RESET}"
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi uninstall openvpn${RESET}"
    rm -f "${BASE}/etc/systemd/system/mytunnel-openvpn-"*.service 2>/dev/null || true
    rm -rf "$ovpn_dir" 2>/dev/null || true
    rm -f "$www_root/myvpn-config.zip" "$www_root/myvpn-config.zip.bak-"* 2>/dev/null || true
    rm -f "${BASE}/var/log/openvpn-sim.log" 2>/dev/null || true
    # keep ca? remove all
    echo -e "${GREEN}[TEST MODE] openvpn uninstall sim selesai${RESET}"
    return 0
  fi
  for proto in tcp udp ssl dns; do
    systemctl stop "mytunnel-openvpn-$proto" 2>/dev/null || true
    systemctl disable "mytunnel-openvpn-$proto" 2>/dev/null || true
    rm -f "/etc/systemd/system/mytunnel-openvpn-$proto.service" 2>/dev/null || true
  done
  systemctl daemon-reload 2>/dev/null || true
  # do not delete ca/server cert automatically? But spec wants clean uninstall
  if [ -d "$ovpn_dir" ]; then
    echo -e "${YELLOW}Hapus $ovpn_dir (backup dulu)${RESET}"
    local bak
    bak="${ovpn_dir}.bak-uninstall-$(date +%Y%m%d-%H%M%S 2>/dev/null)"
    cp -a "$ovpn_dir" "$bak" 2>/dev/null || true
    rm -rf "$ovpn_dir" 2>/dev/null || true
    echo -e "${GREEN}Backup uninstall: $bak${RESET}"
  fi
  rm -f "$www_root/myvpn-config.zip" 2>/dev/null || true
  # restore nginx 81? keep
  echo -e "${GREEN}[openvpn] Uninstall selesai (bersih)${RESET}"
}

status_openvpn(){
  local ovpn_dir www_root domain tcp_p udp_p ssl_p dns_p ohp_p cfg_p
  ovpn_dir=$(_ovpn_dir)
  www_root=$(_www_root)
  read -r tcp_p udp_p ssl_p dns_p ohp_p cfg_p <<< "$(_get_ports)"
  domain=$(_get_domain)
  echo "OPENVPN_TCP_PORT=$tcp_p OPENVPN_UDP_PORT=$udp_p OPENVPN_SSL_PORT=$ssl_p OPENVPN_DNS_PORT=$dns_p OHP_OVPN_PORT=$ohp_p CONFIG_PORT=$cfg_p"
  echo "domain: $domain"
  echo "ovpn_dir: $ovpn_dir $([ -d "$ovpn_dir" ] && echo "exists" || echo "missing")"
  echo "www_root: $www_root $([ -d "$www_root" ] && echo "exists" || echo "missing")"
  if [ -d "$ovpn_dir" ]; then ls -lh "$ovpn_dir/ca.crt" "$ovpn_dir/server.crt" "$ovpn_dir/server.key" "$ovpn_dir/dh.pem" "$ovpn_dir/ta.key" 2>&1 | sed 's/^/  /' || true
    ls -lh "$ovpn_dir/server-"*.conf 2>&1 | sed 's/^/  /' || true
    ls -lh "$ovpn_dir/clients/"*.ovpn 2>&1 | sed 's/^/  /' || true
  fi
  if [ -f "$www_root/myvpn-config.zip" ]; then
    echo "zip: $www_root/myvpn-config.zip exists"
    ls -lh "$www_root/myvpn-config.zip" 2>&1 | sed 's/^/  /' || true
    if command -v unzip >/dev/null 2>&1; then unzip -l "$www_root/myvpn-config.zip" 2>&1 | head -n 30 || true; fi
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$www_root/myvpn-config.zip" 2>/dev/null | awk '{print "  sha256: " $1}' || true; fi
  else
    echo "zip: $www_root/myvpn-config.zip missing"
  fi
  if [ -z "$BASE" ]; then
    for proto in tcp udp ssl dns; do echo -n "mytunnel-openvpn-$proto: "; systemctl is-active "mytunnel-openvpn-$proto" 2>/dev/null || echo "inactive"; done
    ss -tlnp 2>/dev/null | grep -E ":($tcp_p|$ssl_p|$ohp_p) " | head -n 10 || echo "(ss tcp no :$tcp_p/$ssl_p)"
    ss -ulnp 2>/dev/null | grep -E ":($udp_p|$dns_p) " | head -n 10 || echo "(ss udp no :$udp_p)"
  else
    echo "sim: $(cat ${BASE}/var/log/openvpn-sim.log 2>&1 || echo "no sim")"
    chmod 644 "$BASE/var/log/openvpn-sim.log" 2>/dev/null || true; chmod 644 "${BASE}/var/log/openvpn-sim.log" 2>/dev/null || true
    ls -lh "${BASE}/etc/systemd/system/mytunnel-openvpn-"*.service 2>&1 | sed 's/^/  /' || true
  fi
  echo "PAM plugin: $(_find_pam_plugin) $([ -f "$(_find_pam_plugin)" ] && echo "exists" || echo "missing (test mode ok)")"
}

revoke_openvpn(){
  local user="$1"
  [ -z "$user" ] && { echo -e "${RED}Usage: $0 revoke <username>${RESET}" >&2; return 2; }
  local ovpn_dir
  ovpn_dir=$(_ovpn_dir)
  echo -e "${CYAN}[openvpn] Revoke belum diimplementasi penuh (easy-rsa revoke + gen-crl)${RESET}"
  echo -e "${YELLOW}Untuk now, hapus user via menu SSH > Delete (PAM blocked)${RESET}"
  # TODO: easy-rsa revoke + gen-crl -> update crl.pem, systemctl restart
  return 0
}

case "${1:-install}" in
  install) install_openvpn ;;
  uninstall|remove) uninstall_openvpn ;;
  status) status_openvpn ;;
  revoke) revoke_openvpn "$2" ;;
  *) echo "Usage: $0 [install|uninstall|status|revoke <user>]" >&2; exit 2 ;;
esac

__EMBED_EOF__
chmod 755 "$ETC/setup/openvpn.sh"
cat > "$ETC/setup/logrotate.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/logrotate.sh - install logrotate config
# shellcheck disable=SC1091,SC1090
set -e
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done
install_logrotate(){
  local src="$ETC/logrotate.d/mytunnel"
  local dst="/etc/logrotate.d/mytunnel"
  [ -n "$BASE" ] && dst="$BASE/etc/logrotate.d/mytunnel"
  if [ -f "$src" ]; then
    mkdir -p "$(dirname "$dst")" 2>/dev/null || true
    cp -a "$src" "$dst" 2>/dev/null || true
    # blok nginx hanya bila paket nginx tidak membawa file sendiri (path dobel = error)
    if [ ! -f "$(dirname "$dst")/nginx" ] && [ -f "$ETC/logrotate.d/nginx.fallback" ]; then
      cat "$ETC/logrotate.d/nginx.fallback" >> "$dst" 2>/dev/null || true
    fi
    chmod 644 "$dst" 2>/dev/null || true
    echo -e "${GREEN}logrotate: $dst${RESET}"
  fi
  # stunnel dijalankan unit mytunnel-stunnel, bukan init.d -> reopen-logs bawaan gagal
  local st; st="$(dirname "$dst")/stunnel4"
  if [ -f "$st" ] && grep -q '/etc/init.d/stunnel4 reopen-logs' "$st"; then
    sed -i 's#^\([[:space:]]*\)/etc/init.d/stunnel4 reopen-logs.*#\1systemctl kill --kill-who=main -s USR1 mytunnel-stunnel.service 2>/dev/null || true#' "$st"
  fi
  if [ -z "$BASE" ] && command -v logrotate >/dev/null 2>&1; then
    # logrotate.timer distro hanya harian; maxsize 50M baru berguna kalau
    # dijalankan lebih sering -> cron per jam memakai state file yang sama.
    printf '%s\n' '17 * * * * root /usr/sbin/logrotate /etc/logrotate.d/mytunnel >/dev/null 2>&1' \
      > /etc/cron.d/mytunnel-logrotate 2>/dev/null || true
    chmod 644 /etc/cron.d/mytunnel-logrotate 2>/dev/null || true
    # Blok /var/log/xray memakai `create 644 xray xray`. Di tahap [4/13] user
    # xray BELUM dibuat (dibuat di [8/13] oleh XTLS installer) -> logrotate
    # melaporkan "unknown user 'xray'" lalu MELEWATI seluruh file, termasuk
    # blok mytunnel.log. Jadi validasi hanya bila user xray sudah ada;
    # installer memanggil ulang skrip ini setelah [8/13].
    if id xray >/dev/null 2>&1; then
      # -d = debug (tidak merotate). Hanya error yang ditampilkan.
      logrotate -d "$dst" 2>&1 | grep -aiE '^error|insecure|duplicate' || true
    else
      echo -e "  ${DIM}validasi logrotate ditunda: user 'xray' belum ada (dibuat di tahap Xray)${RESET}"
    fi
  fi
}
main(){ install_logrotate; }
main "$@"

__EMBED_EOF__
chmod 755 "$ETC/setup/logrotate.sh"
cat > "$ETC/logrotate.d/mytunnel" << '__EMBED_EOF__'
# mytunnel logrotate - managed by mytunnel
/var/log/mytunnel.log {
    # /var/log pada Ubuntu/Debian = root:syslog 775 (group-writable), sehingga
    # logrotate MENOLAK file ini ("parent directory has insecure permissions")
    # dan log tumbuh tanpa batas. `su` memberi tahu user/group yang dipakai.
    su root root
    daily
    rotate 7
    compress
    delaycompress
    missingok
    notifempty
    create 644 root root
    postrotate
        systemctl reload rsyslog 2>/dev/null || true
    endscript
}
/var/log/xray/access.log /var/log/xray/error.log {
    daily
    maxsize 50M
    rotate 7
    compress
    delaycompress
    missingok
    notifempty
    create 644 xray xray
    postrotate
        systemctl restart xray 2>/dev/null || true
    endscript
}
__EMBED_EOF__
# Blok log nginx TIDAK selalu ditulis: Debian/Ubuntu sudah membawa file
# /etc/logrotate.d/nginx untuk path yang sama. Menulis dobel bikin logrotate
# error "duplicate log entry" dan SELURUH file config di-skip. Tulis hanya
# bila distro tak menyediakannya. Keputusan diambil setup/logrotate.sh saat
# dijalankan, bukan di sini: paket nginx baru terpasang di tahap [9/13].
cat > "$ETC/logrotate.d/nginx.fallback" << '__EMBED_EOF__'
/var/log/nginx/access.log /var/log/nginx/error.log {
    daily
    rotate 14
    compress
    delaycompress
    missingok
    notifempty
    create 644 www-data adm
    postrotate
        nginx -s reopen 2>/dev/null || systemctl reload nginx 2>/dev/null || true
    endscript
}
__EMBED_EOF__
chmod 644 "$ETC/logrotate.d/nginx.fallback"
chmod 644 "$ETC/logrotate.d/mytunnel"
cat > "$ETC/setup/sshws.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/sshws.sh - SSH over WebSocket proxy 127.0.0.1:10004 + nginx /ssh-ws
# shellcheck disable=SC1091,SC1090,SC2016
set -e
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
PY_BIN="${BASE}/usr/local/bin/mytunnel-sshws.py"
SVC_FILE="${BASE}/etc/systemd/system/mytunnel-sshws.service"
NGINX_SITE="${BASE}/etc/nginx/conf.d/mytunnel.conf"
NGINX_MAIN="${BASE}/etc/nginx/nginx.conf"
# CERT paths kept for docs (used via nginx, not direct)
# CERT_CRT="$ETC/cert/fullchain.crt"
# CERT_KEY="$ETC/cert/private.key"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

die() { echo -e "${RED}✗ $1${RESET}" | tee -a "$LOG" 2>/dev/null || true; echo -e "${YELLOW}Penyebab: $2${RESET}" >&2; exit 1; }

write_proxy() {
  mkdir -p "$(dirname "$PY_BIN")" 2>/dev/null || true
  cat > "$PY_BIN" << 'PY_EOF'
#!/usr/bin/env python3
import socket, threading, hashlib, base64, re, time, os, struct
LISTEN_HOST="127.0.0.1"
LISTEN_PORT=10004
SSH_HOST="127.0.0.1"
SSH_PORT=90
LOG="/tmp/sshws.log"
def log(msg):
    try:
        with open(LOG,"a") as f: f.write(time.strftime("%Y-%m-%d %H:%M:%S ")+msg+"\n")
    except: pass
def recvall(sock, n):
    buf=b""
    while len(buf)<n:
        try: chunk=sock.recv(n-len(buf))
        except: return None
        if not chunk: return None
        buf+=chunk
    return buf
def handle_client(conn, addr):
    conn.settimeout(8)
    leftover=b""
    try:
        data=b""
        while b"\r\n\r\n" not in data:
            c=conn.recv(4096)
            if not c: break
            data+=c
            if len(data)>16384: break
        if not data:
            log(f"{addr} no data")
            conn.close(); return
        idx=data.find(b"\r\n\r\n")
        header=data[:idx]
        leftover=data[idx+4:]
        txt=header.decode(errors="ignore")
        import re as _re
        _m=_re.search(r"(?i)x-real-ip:\s*([^\r\n]+)", txt)
        _rip=_m.group(1).strip() if _m else "-"
        log(f"{addr} realip={_rip} {txt.splitlines()[0] if txt else ''} len={len(data)} upgrade={'upgrade: websocket' in txt.lower()}")
        if "upgrade: websocket" not in txt.lower():
            log(f"{addr} no upgrade header -> close")
            conn.close(); return
        m=re.search(r"Sec-WebSocket-Key:\s*(.+)\r\n", txt, re.I)
        key=m.group(1).strip() if m else "dGhlIHNhbXBsZSBub25jZQ=="
        accept=base64.b64encode(hashlib.sha1((key+"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        resp=f"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n"
        conn.sendall(resp.encode())
        # HTTP Custom PATCH/PUT = raw tunnel (tanpa framing WS); GET/OPTIONS = WS framing
        _method=txt.split(" ",1)[0].upper() if txt else ""
        RAWMODE = _method in ("PATCH","PUT")
        log(f"{addr} 101 sent leftover={len(leftover)} method={_method} raw={RAWMODE}")
    except Exception as e:
        log(f"{addr} handshake exc {e}")
        try: conn.close()
        except: pass
        return
    try:
        ssh=socket.create_connection((SSH_HOST, SSH_PORT), timeout=5)
        ssh.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY,1)
        conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY,1)
        for _s in (ssh, conn):
            try:
                _s.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
                _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPIDLE, 30)
                _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPINTVL, 30)
                _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPCNT, 8)
            except: pass
        conn.settimeout(None); ssh.settimeout(None)
        # kirim byte banner yang terlanjur dibaca saat membaca header HTTP
        if leftover:
            ssh.sendall(leftover)
        log(f"{addr} ssh connected {SSH_HOST}:{SSH_PORT} left={len(leftover)}")
    except Exception as e:
        log(f"{addr} ssh connect fail {e}")
        try: conn.close()
        except: pass
        return
    def ws_encode(payload):
        # server->client WAJIB frame WS: FIN+binary (0x82), tanpa mask
        ln=len(payload)
        if ln<126: hdr=struct.pack("!BB",0x82,ln)
        elif ln<65536: hdr=struct.pack("!BBH",0x82,126,ln)
        else: hdr=struct.pack("!BBQ",0x82,127,ln)
        return hdr+payload
    def ws_decode(data):
        # client->server frame: opcode byte 0, len byte 1 (bit 0x80 = masked)
        if len(data)<2: return None
        op=data[0]&0x0f
        ln=data[1]&0x7f; off=2
        if ln==126:
            if len(data)<4: return None
            ln=struct.unpack("!H",data[2:4])[0]; off=4
        elif ln==127:
            if len(data)<10: return None
            ln=struct.unpack("!Q",data[2:10])[0]; off=10
        if data[1]&0x80:
            mk=data[off:off+4]; off+=4
            payload=data[off:off+ln]
            if len(payload)<ln: return None
            return bytes(b^mk[i%4] for i,b in enumerate(payload))
        payload=data[off:off+ln]
        return payload if len(payload)==ln else None
    def pipe(a,b, name):
        try:
            while True:
                d=a.recv(8192)
                if not d: break
                if name=="s2c":
                    if RAWMODE:
                        b.sendall(d)
                    else:
                        b.sendall(ws_encode(d))
                else:
                    if not RAWMODE:
                        payload=ws_decode(d)
                        if payload is not None:
                            b.sendall(payload); continue
                    # HC PATCH = raw tunnel / fallback
                    b.sendall(d)
        except Exception as e:
            log(f"{name} exc {e}")
        finally:
            try: a.shutdown(socket.SHUT_RDWR)
            except: pass
            try: b.shutdown(socket.SHUT_RDWR)
            except: pass
            try: a.close()
            except: pass
            try: b.close()
            except: pass
            log(f"{name} done")
    t1=threading.Thread(target=pipe, args=(conn,ssh,"c2s"), daemon=True)
    t2=threading.Thread(target=pipe, args=(ssh,conn,"s2c"), daemon=True)
    t1.start(); t2.start(); t1.join(); t2.join()
    log(f"{addr} done")

def main():
    s=socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR,1)
    try: s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT,1)
    except: pass
    s.bind((LISTEN_HOST, LISTEN_PORT))
    s.listen(128)
    print(f"mytunnel-sshws raw listening {LISTEN_HOST}:{LISTEN_PORT} -> {SSH_HOST}:{SSH_PORT}", flush=True)
    log("raw proxy started")
    while True:
        conn,addr=s.accept()
        threading.Thread(target=handle_client, args=(conn,addr), daemon=True).start()
if __name__=="__main__": main()

PY_EOF
  chmod 755 "$PY_BIN" 2>/dev/null || true
  echo -e "${GREEN}Proxy WS ditulis: $PY_BIN${RESET}"
}

write_service() {
  mkdir -p "$(dirname "$SVC_FILE")" 2>/dev/null || true
  cat > "$SVC_FILE" << SVC_EOF
[Unit]
Description=mytunnel SSH WS Proxy
After=network.target

[Service]
Type=simple
ExecStart=/usr/bin/python3 $PY_BIN
Restart=always
RestartSec=3
User=root

[Install]
WantedBy=multi-user.target
SVC_EOF
  chmod 644 "$SVC_FILE" 2>/dev/null || true
  # real path is /etc/systemd/system/mytunnel-sshws.service when BASE empty
  if [ -z "$BASE" ]; then
    mkdir -p /etc/systemd/system 2>/dev/null || true
    cp -a "$SVC_FILE" /etc/systemd/system/mytunnel-sshws.service 2>/dev/null || true
  fi
}

patch_nginx() {
  # idempotent: tambah location = /ssh-ws jika belum ada
  local site=""
  # find site file
  if [ -f "$NGINX_SITE" ]; then site="$NGINX_SITE"
  elif [ -f "${BASE}/etc/nginx/conf.d/mytunnel.conf" ]; then site="${BASE}/etc/nginx/conf.d/mytunnel.conf"
  elif [ -f /etc/nginx/conf.d/mytunnel.conf ]; then site="/etc/nginx/conf.d/mytunnel.conf"
  else
    echo -e "${YELLOW}Nginx site belum ada, skip patch (akan dibuat saat nginx.sh)${RESET}"
    return 0
  fi
  # skip if already via include or inline (avoid duplicate)
  local _inc=""
  _inc=$(grep -oE "include[^;]*mytunnel-locations\.inc[^;]*" "$site" 2>/dev/null | head -1 | awk '{print $2}' | tr -d ';')
  [ -z "$_inc" ] && _inc="/etc/nginx/conf.d/mytunnel-locations.inc"
  # support BASE prefix
  if [ -n "$BASE" ] && [ ! -f "$_inc" ]; then _inc="${BASE}$_inc"; fi
  if grep -q "location.*\/ssh-ws" "$site" 2>/dev/null; then
    echo -e "${GREEN}Nginx sudah ada /ssh-ws (inline)${RESET}"
    return 0
  fi
  if [ -n "$_inc" ] && [ -f "$_inc" ] && grep -q "location.*\/ssh-ws" "$_inc" 2>/dev/null; then
    echo -e "${GREEN}Nginx sudah ada /ssh-ws via $_inc (include)${RESET}"
    return 0
  fi
  # backup
  cp -a "$site" "$site.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
  # insert before first "location / {" in each server block
  # simple: replace the block
  local tmp
  tmp=$(mktemp)
  awk '
    /location \/ \{/ && !done80 { 
      print "  location = /ssh-ws {"
      print "    proxy_pass http://127.0.0.1:10004;"
      print "    proxy_http_version 1.1;"
      print "    proxy_set_header Upgrade $http_upgrade;"
      print "    proxy_set_header Connection $connection_upgrade;"
      print "    proxy_set_header Host $host;"
      print "    proxy_set_header X-Real-IP $remote_addr;"
      print "    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;"
      print "    proxy_read_timeout 3600s;"
      print "    proxy_send_timeout 3600s;"
      print "  }"
      print ""
    }
    {print}
  ' "$site" > "$tmp" 2>/dev/null && cat "$tmp" > "$site" 2>/dev/null || {
    # fallback sed insert
    sed -i "s|location / {|location = /ssh-ws {\n    proxy_pass http://127.0.0.1:10004;\n    proxy_http_version 1.1;\n    proxy_set_header Upgrade \$http_upgrade;\n    proxy_set_header Connection \$connection_upgrade;\n    proxy_set_header Host \$host;\n    proxy_read_timeout 3600s;\n    proxy_send_timeout 3600s;\n  }\n  location / {|" "$site" 2>/dev/null || true
  }
  rm -f "$tmp" 2>/dev/null || true
  echo -e "${GREEN}Nginx patch /ssh-ws -> 10004${RESET}"
  # validate
  if command -v nginx >/dev/null 2>&1; then
    if [ -n "$BASE" ] && [ -f "$NGINX_MAIN" ]; then
      nginx -t -c "$NGINX_MAIN" 2>&1 | head -n 20 || true
      if ! nginx -t -c "$NGINX_MAIN" 2>&1 | grep -q "syntax is ok"; then
        echo -e "${YELLOW}nginx -t gagal, rollback${RESET}"
        local bak
        bak=$(ls -t "$site.bak-"* 2>/dev/null | head -1)
        [ -n "$bak" ] && cp -a "$bak" "$site" 2>/dev/null || true
      fi
    else
      nginx -t 2>&1 | head -n 20 || true
    fi
  fi
}

enable_service() {
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST MODE] Skip systemd enable ssh-ws${RESET}"
    mkdir -p "${BASE}/var/log" 2>/dev/null || true
    echo "sshws simulated" > "${BASE}/var/log/sshws-sim.log" 2>/dev/null || true
    chmod 644 "$BASE/var/log/sshws-sim.log" 2>/dev/null || true; chmod 644 "${BASE}/var/log/sshws-sim.log" 2>/dev/null || true
    return 0
  fi
  systemctl daemon-reload 2>/dev/null || true
  systemctl enable mytunnel-sshws 2>/dev/null || true
  systemctl restart mytunnel-sshws 2>/dev/null || systemctl start mytunnel-sshws 2>/dev/null || true
  sleep 1
  if systemctl is-active mytunnel-sshws >/dev/null 2>&1; then echo -e "${GREEN}Service mytunnel-sshws aktif${RESET}"; else echo -e "${YELLOW}Service mytunnel-sshws belum aktif${RESET}"; fi
  # nginx reload
  systemctl reload nginx 2>/dev/null || nginx -s reload 2>/dev/null || true
}

main() {
  echo -e "${CYAN}[ssh-ws] Setup SSH WS...${RESET}" | tee -a "$LOG" 2>/dev/null || true
  write_proxy
  write_service
  patch_nginx
  enable_service
  echo -e "${GREEN}[ssh-ws] Selesai${RESET}" | tee -a "$LOG" 2>/dev/null || true
}
main "$@"

__EMBED_EOF__
chmod 755 "$ETC/setup/sshws.sh"
cat > "$ETC/setup/httpmux.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/httpmux.sh - HTTP mux port 80 (CONNECT enhanced support for HC)
# shellcheck disable=SC1091,SC1090,SC2034,SC2155
set -e
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
BIN="${BASE}/usr/local/bin"
LOG="${BASE}/var/log/mytunnel.log"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

_unmask_nginx(){
  # nginx pernah di-mask (temuan lapangan: unit ter-mask -> nginx mati, semua
  # port 8080/2082/2083/8880/8443/81 hilang walau httpmux :80 hidup).
  if systemctl is-enabled nginx 2>/dev/null | grep -q '^masked'; then
    systemctl unmask nginx >/dev/null 2>&1 || true
    systemctl enable nginx >/dev/null 2>&1 || true
    echo -e "${YELLOW}nginx: unit ter-mask, di-unmask + enable${RESET}"
  fi
  if command -v nginx >/dev/null 2>&1 && ! systemctl is-active --quiet nginx 2>/dev/null; then
    systemctl start nginx >/dev/null 2>&1 || true
  fi
}

_free_port80(){
  # Pemegang "listen 80" bawaan paket nginx bikin httpmux gagal bind :80
  # (EADDRINUSE). Ubuntu 22.04 pakai /etc/nginx/conf.d/default.conf, Debian
  # pakai /etc/nginx/sites-enabled/default -> cek KEDUANYA.
  # Jangan sentuh config mytunnel (mytunnel.conf sengaja TIDAK listen 80).
  local f moved=0
  for f in /etc/nginx/sites-enabled/* /etc/nginx/conf.d/*.conf; do
    [ -e "$f" ] || continue
    grep -qE '^[[:space:]]*listen[[:space:]]+(\[::\]:)?80([[:space:];])' "$f" 2>/dev/null || continue
    mkdir -p /root/backup 2>/dev/null || true
    # Jika $f adalah symlink (mis. sites-enabled/default -> ../sites-available/default),
    # jangan pindahkan symlink-nya (meninggalkan symlink mati di /root/backup yang
    # merusak listing SFTP). Pindahkan FILE TARGET-nya, lalu hapus symlink-nya.
    if [ -L "$f" ]; then
      _tgt="$(readlink -f "$f" 2>/dev/null)"
      if [ -n "$_tgt" ] && [ -f "$_tgt" ]; then
        mv -f "$_tgt" "/root/backup/nginx-default.pre-httpmux-$(date +%Y%m%d-%H%M%S)-$(basename "$_tgt")" 2>/dev/null || true
      fi
      rm -f "$f" 2>/dev/null || true
    else
      mv -f "$f" "/root/backup/nginx-default.pre-httpmux-$(date +%Y%m%d-%H%M%S)-$(basename "$f")" 2>/dev/null \
        || rm -f "$f" 2>/dev/null || true
    fi
    echo -e "${YELLOW}httpmux: nginx site pemegang :80 dipindah ke /root/backup ($f)${RESET}"
    moved=1
  done
  if [ "$moved" = 1 ] && command -v nginx >/dev/null 2>&1 && nginx -t >/dev/null 2>&1; then
    systemctl reload nginx 2>/dev/null || systemctl restart nginx 2>/dev/null || true
  fi
  _unmask_nginx
  # pastikan benar-benar bebas (listener httpmux sendiri tidak dihitung)
  if ss -ltn 2>/dev/null | grep -q ':80 ' && ! systemctl is-active --quiet mytunnel-httpmux 2>/dev/null; then
    echo -e "${YELLOW}PERINGATAN: masih ada listener di :80 (httpmux bisa gagal bind)${RESET}"
    ss -ltnp 2>/dev/null | grep -a ':80 ' | head -3
  fi
}

install_httpmux() {
  local dst="$BIN/mytunnel-httpmux.py"
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST] httpmux -> $dst${RESET}"
    return 0
  fi
  # httpmux WAJIB bisa bind :80 -> singkirkan dulu pemegangnya
  _free_port80
  cat > "$dst" << 'PYEOF'
#!/usr/bin/env python3
import socket, threading, time, hashlib, base64, re
LISTEN_HOST="0.0.0.0"
LISTEN_PORT=80
SSH_HOST="127.0.0.1"
SSH_PORT=90
NGINX_BACKEND_HOST="127.0.0.1"
NGINX_BACKEND_PORT=8080
LOG="/tmp/httpmux.log"
def log(msg):
    try:
        with open(LOG,"a") as f: f.write(time.strftime("%Y-%m-%d %H:%M:%S ")+msg+"\n")
    except: pass
def pipe(a,b):
    try:
        while True:
            d=a.recv(8192)
            if not d: break
            b.sendall(d)
    except: pass
    finally:
        try: a.shutdown(socket.SHUT_RDWR)
        except: pass
        try: b.shutdown(socket.SHUT_RDWR)
        except: pass
def ws_accept(key):
    return base64.b64encode(hashlib.sha1((key+"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
def handle_client(conn, addr):
    conn.set
__EMBED_EOF__
chmod 755 "$ETC/setup/sshws.sh"
cat > "$ETC/setup/httpmux.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/httpmux.sh - HTTP mux port 80 (CONNECT enhanced support for HC)
# shellcheck disable=SC1091,SC1090,SC2034,SC2155
set -e
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
BIN="${BASE}/usr/local/bin"
LOG="${BASE}/var/log/mytunnel.log"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

_unmask_nginx(){
  # nginx pernah di-mask (temuan lapangan: unit ter-mask -> nginx mati, semua
  # port 8080/2082/2083/8880/8443/81 hilang walau httpmux :80 hidup).
  if systemctl is-enabled nginx 2>/dev/null | grep -q '^masked'; then
    systemctl unmask nginx >/dev/null 2>&1 || true
    systemctl enable nginx >/dev/null 2>&1 || true
    echo -e "${YELLOW}nginx: unit ter-mask, di-unmask + enable${RESET}"
  fi
  if command -v nginx >/dev/null 2>&1 && ! systemctl is-active --quiet nginx 2>/dev/null; then
    systemctl start nginx >/dev/null 2>&1 || true
  fi
}

_free_port80(){
  # Pemegang "listen 80" bawaan paket nginx bikin httpmux gagal bind :80
  # (EADDRINUSE). Ubuntu 22.04 pakai /etc/nginx/conf.d/default.conf, Debian
  # pakai /etc/nginx/sites-enabled/default -> cek KEDUANYA.
  # Jangan sentuh config mytunnel (mytunnel.conf sengaja TIDAK listen 80).
  local f moved=0
  for f in /etc/nginx/sites-enabled/* /etc/nginx/conf.d/*.conf; do
    [ -e "$f" ] || continue
    grep -qE '^[[:space:]]*listen[[:space:]]+(\[::\]:)?80([[:space:];])' "$f" 2>/dev/null || continue
    mkdir -p /root/backup 2>/dev/null || true
    # Jika $f adalah symlink (mis. sites-enabled/default -> ../sites-available/default),
    # jangan pindahkan symlink-nya (meninggalkan symlink mati di /root/backup yang
    # merusak listing SFTP). Pindahkan FILE TARGET-nya, lalu hapus symlink-nya.
    if [ -L "$f" ]; then
      _tgt="$(readlink -f "$f" 2>/dev/null)"
      if [ -n "$_tgt" ] && [ -f "$_tgt" ]; then
        mv -f "$_tgt" "/root/backup/nginx-default.pre-httpmux-$(date +%Y%m%d-%H%M%S)-$(basename "$_tgt")" 2>/dev/null || true
      fi
      rm -f "$f" 2>/dev/null || true
    else
      mv -f "$f" "/root/backup/nginx-default.pre-httpmux-$(date +%Y%m%d-%H%M%S)-$(basename "$f")" 2>/dev/null \
        || rm -f "$f" 2>/dev/null || true
    fi
    echo -e "${YELLOW}httpmux: nginx site pemegang :80 dipindah ke /root/backup ($f)${RESET}"
    moved=1
  done
  if [ "$moved" = 1 ] && command -v nginx >/dev/null 2>&1 && nginx -t >/dev/null 2>&1; then
    systemctl reload nginx 2>/dev/null || systemctl restart nginx 2>/dev/null || true
  fi
  _unmask_nginx
  # pastikan benar-benar bebas (listener httpmux sendiri tidak dihitung)
  if ss -ltn 2>/dev/null | grep -q ':80 ' && ! systemctl is-active --quiet mytunnel-httpmux 2>/dev/null; then
    echo -e "${YELLOW}PERINGATAN: masih ada listener di :80 (httpmux bisa gagal bind)${RESET}"
    ss -ltnp 2>/dev/null | grep -a ':80 ' | head -3
  fi
}

install_httpmux() {
  local dst="$BIN/mytunnel-httpmux.py"
  if [ -n "$BASE" ]; then
    echo -e "${YELLOW}[TEST] httpmux -> $dst${RESET}"
    return 0
  fi
  # httpmux WAJIB bisa bind :80 -> singkirkan dulu pemegangnya
  _free_port80
  cat > "$dst" << 'PYEOF'
#!/usr/bin/env python3
import socket, threading, time, hashlib, base64, re
LISTEN_HOST="0.0.0.0"
LISTEN_PORT=80
SSH_HOST="127.0.0.1"
SSH_PORT=90
NGINX_BACKEND_HOST="127.0.0.1"
NGINX_BACKEND_PORT=8080
LOG="/tmp/httpmux.log"
def log(msg):
    try:
        with open(LOG,"a") as f: f.write(time.strftime("%Y-%m-%d %H:%M:%S ")+msg+"\n")
    except: pass
def pipe(a,b):
    try:
        while True:
            d=a.recv(8192)
            if not d: break
            b.sendall(d)
    except: pass
    finally:
        try: a.shutdown(socket.SHUT_RDWR)
        except: pass
        try: b.shutdown(socket.SHUT_RDWR)
        except: pass
def ws_accept(key):
    return base64.b64encode(hashlib.sha1((key+"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
def handle_client(conn, addr):
    conn.settimeout(8)
    try:
        data=b""
        while b"\r\n\r\n" not in data:
            c=conn.recv(4096)
            if not c: break
            data+=c
            # banner SSH ("SSH-2.0-...") tidak pernah memuat \r\n\r\n -> deteksi
            # lebih awal, kalau tidak loop menunggu sampai timeout
            if data.lstrip().startswith(b"SSH-"): break
            if len(data)>16384: break
        if not data:
            log(f"{addr} no data"); conn.close(); return
        txt=data.decode(errors="ignore")
        first_line=txt.splitlines()[0] if txt else ""
        log(f"{addr} {first_line} len={len(data)}")
        is_connect = txt.lstrip().upper().startswith("CONNECT")
        is_rawssh = data.lstrip().startswith(b"SSH-")
        has_upgrade = "upgrade: websocket" in txt.lower()
        m=re.search(r"Sec-WebSocket-Key:\s*(.+)\r\n", txt, re.I)
        key=m.group(1).strip() if m else "dGhlIHNhbXBsZSBub25jZQ=="
        accept=ws_accept(key)
        hdr_end=data.find(b"\r\n\r\n")+4
        leftover=data[hdr_end:] if hdr_end>3 else b""
        if is_connect:
            if has_upgrade:
                conn.sendall(f"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n".encode())
                log(f"{addr} CONNECT+Upgrade ->101")
                if leftover.startswith(b"HTTP/"):
                    leftover=b""
                try:
                    ssh=socket.create_connection((SSH_HOST, SSH_PORT), timeout=5)
                    ssh.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY,1)
                    conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY,1)
                    for _s in (ssh, conn):
                        try:
                            _s.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
                            _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPIDLE, 120)
                            _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPINTVL, 30)
                            _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPCNT, 8)
                        except: pass
                    conn.settimeout(None); ssh.settimeout(None)
                    if leftover: ssh.sendall(leftover)
                    log(f"{addr} ssh connected via CONNECT+Upgrade")
                except Exception as e:
                    log(f"{addr} ssh fail {e}"); conn.close(); return
                t1=threading.Thread(target=pipe, args=(conn,ssh), daemon=True)
                t2=threading.Thread(target=pipe, args=(ssh,conn), daemon=True)
                t1.start(); t2.start(); t1.join(); t2.join()
                log(f"{addr} CONNECT+Upgrade done"); return
            else:
                conn.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
                log(f"{addr} CONNECT ->200")
                if leftover and b"upgrade: websocket" in leftover.lower():
                    mm=re.search(br"Sec-WebSocket-Key:\s*(.+)\r\n", leftover, re.I)
                    k2=mm.group(1).strip().decode() if mm else key
                    acc2=ws_accept(k2)
                    conn.sendall(f"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {acc2}\r\n\r\n".encode())
                    log(f"{addr} pipelined inner Upgrade ->101")
                    hh=leftover.rfind(b"\r\n\r\n")
                    leftover=leftover[hh+4:] if hh!=-1 else b""
                    if leftover.startswith(b"HTTP/"): leftover=b""
                elif leftover.startswith(b"HTTP/"):
                    leftover=b""
                try:
                    ssh=socket.create_connection((SSH_HOST, SSH_PORT), timeout=5)
                    ssh.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY,1)
                    conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY,1)
                    for _s in (ssh, conn):
                        try:
                            _s.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
                            _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPIDLE, 120)
                            _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPINTVL, 30)
                            _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPCNT, 8)
                        except: pass
                    if not leftover or len(leftover)==0:
                        conn.settimeout(3)
                        try:
                            nxt=conn.recv(4096)
                            if nxt:
                                if b"upgrade: websocket" in nxt.lower():
                                    mm=re.search(br"Sec-WebSocket-Key:\s*(.+)\r\n", nxt, re.I)
                                    k2=mm.group(1).strip().decode() if mm else key
                                    acc2=ws_accept(k2)
                                    conn.sendall(f"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {acc2}\r\n\r\n".encode())
                                    log(f"{addr} inner Upgrade ->101")
                                    hh=nxt.rfind(b"\r\n\r\n")
                                    rest=nxt[hh+4:] if hh!=-1 else b""
                                    if rest.startswith(b"HTTP/"): rest=b""
                                    if rest: ssh.sendall(rest)
                                elif nxt.lstrip().startswith(b"HTTP/") or nxt.lstrip().startswith(b"GET "):
                                    log(f"{addr} inner GET without Upgrade ignored {nxt[:50]!r}")
                                    try:
                                        conn.settimeout(2)
                                        nxt2=conn.recv(4096)
                                        if nxt2 and b"upgrade: websocket" in nxt2.lower():
                                            mm2=re.search(br"Sec-WebSocket-Key:\s*(.+)\r\n", nxt2, re.I)
                                            k3=mm2.group(1).strip().decode() if mm2 else key
                                            acc3=ws_accept(k3)
                                            conn.sendall(f"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {acc3}\r\n\r\n".encode())
                                            log(f"{addr} second inner Upgrade ->101")
                                            hh2=nxt2.rfind(b"\r\n\r\n")
                                            rest2=nxt2[hh2+4:] if hh2!=-1 else b""
                                            if not rest2.startswith(b"HTTP/") and rest2: ssh.sendall(rest2)
                                        elif nxt2 and not nxt2.startswith(b"HTTP/"):
                                            ssh.sendall(nxt2)
                                    except socket.timeout:
                                        log(f"{addr} no second PATCH after GET")
                                else:
                                    ssh.sendall(nxt)
                        except socket.timeout:
                            log(f"{addr} no inner Upgrade within 3s, raw SSH pipe")
                        finally:
                            conn.settimeout(None)
                    else:
                        if leftover: ssh.sendall(leftover)
                    ssh.settimeout(None); conn.settimeout(None)
                    log(f"{addr} ssh connected via CONNECT tunnel")
                except Exception as e:
                    log(f"{addr} ssh fail after CONNECT {e}"); conn.close(); return
                t1=threading.Thread(target=pipe, args=(conn,ssh), daemon=True)
                t2=threading.Thread(target=pipe, args=(ssh,conn), daemon=True)
                t1.start(); t2.start(); t1.join(); t2.join()
                log(f"{addr} CONNECT tunnel done"); return
        elif is_rawssh:
            # SSH polos ke :80 (app tidak pakai CONNECT/WS) -> teruskan ke SSH
            try:
                ssh=socket.create_connection((SSH_HOST, SSH_PORT), timeout=5)
                ssh.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY,1)
                conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY,1)
                for _s in (ssh, conn):
                    try:
                        _s.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
                        _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPIDLE, 120)
                        _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPINTVL, 30)
                        _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPCNT, 8)
                    except: pass
                conn.settimeout(None); ssh.settimeout(None)
                if data: ssh.sendall(data)
                log(f"{addr} raw SSH -> {SSH_HOST}:{SSH_PORT}")
            except Exception as e:
                log(f"{addr} raw ssh fail {e}"); conn.close(); return
            t1=threading.Thread(target=pipe, args=(conn,ssh), daemon=True)
            t2=threading.Thread(target=pipe, args=(ssh,conn), daemon=True)
            t1.start(); t2.start(); t1.join(); t2.join()
            log(f"{addr} raw SSH done"); return
        else:
            try:
                backend=socket.create_connection((NGINX_BACKEND_HOST, NGINX_BACKEND_PORT), timeout=5)
                backend.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY,1)
                conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY,1)
                for _s in (backend, conn):
                    try:
                        _s.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
                        _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPIDLE, 120)
                        _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPINTVL, 30)
                        _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPCNT, 8)
                    except: pass
                # Sisipkan IP klien asli untuk nginx; hanya dipercaya bila peer
                # loopback (lihat map di conf.d/mytunnel-realip.conf). Header dari
                # klien dibuang dulu supaya tidak bisa dipalsukan.
                if data.startswith((b"GET ", b"POST ", b"PATCH ", b"PUT ", b"HEAD ", b"OPTIONS ")):
                    _line, _sep, _rest = data.partition(b"\r\n")
                    _keep = [ln for ln in _rest.split(b"\r\n")
                             if not ln.lower().startswith((b"x-real-ip:", b"x-forwarded-for:"))]
                    _ip = (addr[0] if isinstance(addr, tuple) else "127.0.0.1").encode()
                    data = (_line + _sep + b"X-Real-IP: " + _ip + b"\r\n"
                            + b"X-Forwarded-For: " + _ip + b"\r\n" + b"\r\n".join(_keep))
                backend.sendall(data)
                conn.settimeout(None); backend.settimeout(None)
                log(f"{addr} forward to nginx {NGINX_BACKEND_PORT}")
            except Exception as e:
                log(f"{addr} backend fail {e}"); conn.close(); return
            t1=threading.Thread(target=pipe, args=(conn,backend), daemon=True)
            t2=threading.Thread(target=pipe, args=(backend,conn), daemon=True)
            t1.start(); t2.start(); t1.join(); t2.join()
            log(f"{addr} forward done"); return
    except Exception as e:
        log(f"{addr} exc {e}")
        try: conn.close()
        except: pass

def main():
    s=socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR,1)
    try: s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT,1)
    except: pass
    s.bind((LISTEN_HOST, LISTEN_PORT))
    s.listen(128)
    print(f"mytunnel-httpmux listening {LISTEN_HOST}:{LISTEN_PORT} -> ssh {SSH_HOST}:{SSH_PORT} / nginx {NGINX_BACKEND_HOST}:{NGINX_BACKEND_PORT}", flush=True)
    log("httpmux started")
    while True:
        conn,addr=s.accept()
        threading.Thread(target=handle_client, args=(conn,addr), daemon=True).start()
if __name__=="__main__": main()
PYEOF
  chmod 755 "$dst"
  cat > /etc/systemd/system/mytunnel-httpmux.service << EOF
[Unit]
Description=mytunnel HTTP mux port 80 (CONNECT enhanced support)
After=network.target nginx.service
Wants=nginx.service

[Service]
Type=simple
ExecStart=/usr/bin/python3 $dst
Restart=always
RestartSec=2
User=root

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload 2>/dev/null || true
  systemctl enable mytunnel-httpmux 2>/dev/null || true
  systemctl restart mytunnel-httpmux 2>/dev/null || true
  echo -e "${GREEN}httpmux installed on :80 -> ssh :22 / nginx :8080${RESET}"
}

uninstall_httpmux() {
  systemctl stop mytunnel-httpmux 2>/dev/null || true
  systemctl disable mytunnel-httpmux 2>/dev/null || true
  rm -f /etc/systemd/system/mytunnel-httpmux.service /usr/local/bin/mytunnel-httpmux.py 2>/dev/null || true
  systemctl daemon-reload 2>/dev/null || true
}

case "${1:-install}" in
  install) install_httpmux ;;
  uninstall) uninstall_httpmux ;;
  *) echo "Usage: $0 {install|uninstall}" >&2; exit 1 ;;
esac

__EMBED_EOF__
chmod 755 "$ETC/setup/httpmux.sh"
cat > "$ETC/setup/tlsmux.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/tlsmux.sh - tlsmux 127.0.0.1:1443 (ssh/http) + stunnel 127.0.0.1:4443 -> 1443
set -e
BASE="${MYTUNNEL_PREFIX:-}"
CERT_CRT="${BASE}/etc/mytunnel/cert/fullchain.crt"
CERT_KEY="${BASE}/etc/mytunnel/cert/private.key"
cat > "${BASE}/usr/local/bin/mytunnel-tlsmux.py" << 'PYEOF'
#!/usr/bin/env python3
import socket, threading, select, sys, time, os
LISTEN_HOST="127.0.0.1"
LISTEN_PORT=1443
SSH_HOST="127.0.0.1"
SSH_PORT=90
HTTP_HOST="127.0.0.1"
HTTP_PORT=8080
LOG="/tmp/tlsmux.log"
def log(m):
    try:
        with open(LOG,"a") as f: f.write(time.strftime("%Y-%m-%d %H:%M:%S ")+m+"\n")
    except: pass
def pipe(a,b, tag):
    try:
        while True:
            d=a.recv(16384)
            if not d: return
            b.sendall(d)
    except Exception as e:
        try: log(f"{tag} pipe exc {e}")
        except: pass
        return
    finally:
        try: a.shutdown(socket.SHUT_RDWR)
        except: pass
        try: b.shutdown(socket.SHUT_RDWR)
        except: pass
        try: a.close()
        except: pass
        try: b.close()
        except: pass
def handle(conn, addr):
    peer=str(addr)
    conn.settimeout(5)
    peek=b""
    try: peek = conn.recv(4096, socket.MSG_PEEK)
    except Exception as e: peek=b""; log(f"{peer} peek exc {e}")
    if not peek:
        # Klien diam (mis. `ssh -p 443` polos): JANGAN tutup. Dropbear bicara
        # duluan, jadi biarkan jatuh ke jalur SSH generik di bawah. Bug lama:
        # koneksi diputus setelah 5s -> klien lihat "Connection closed".
        log(f"{peer} empty peek -> sshd raw (fallback)")
    else:
        log(f"{peer} peek {peek[:120]!r} len={len(peek)}")
    # CONNECT -> raw SSH (SNI bugfix)
    if peek.lstrip().startswith(b"CONNECT "):
        log(f"{peer} CONNECT branch")
        try:
            data=b""
            while b"\r\n\r\n" not in data:
                c=conn.recv(4096)
                if not c: break
                data+=c
                if len(data)>8192: break
            log(f"{peer} CONNECT hdr {data[:200]!r}")
        except Exception as e: data=peek; log(f"{peer} CONNECT read exc {e}")
        try: conn.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
        except Exception as e:
            log(f"{peer} send 200 fail {e}")
            try: conn.close()
            except: pass
            return
        hdr_end=data.find(b"\r\n\r\n")
        leftover=data[hdr_end+4:] if hdr_end!=-1 else b""
        if leftover: log(f"{peer} leftover {leftover[:120]!r}")
        try:
            upstream = socket.create_connection((SSH_HOST, SSH_PORT), timeout=5)
            upstream.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            for _s in (upstream, conn):
                try:
                    _s.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
                    _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPIDLE, 120)
                    _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPINTVL, 30)
                    _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPCNT, 8)
                except: pass
            if leftover and not leftover.lstrip().startswith(b"HTTP/"):
                upstream.sendall(leftover)
                log(f"{peer} sent leftover to sshd {len(leftover)}")
            elif leftover: log(f"{peer} discard HTTP leftover")
        except Exception as e:
            log(f"{peer} CONNECT upstream fail {e}")
            try: conn.close()
            except: pass
            return
        try:
            conn.settimeout(None)
            upstream.settimeout(None)
        except: pass
        t1=threading.Thread(target=pipe, args=(conn, upstream, f"{peer} c2s"), daemon=True)
        t2=threading.Thread(target=pipe, args=(upstream, conn, f"{peer} s2c"), daemon=True)
        t1.start(); t2.start()
        t1.join(); t2.join()
        log(f"{peer} CONNECT done")
        return
    # HTTP via nginx: any method starting with GET/POST/PATCH etc (including GET-WSS hyphen)
    stripped=peek.lstrip()
    if stripped.startswith((b"GET",b"POST",b"HEAD",b"PUT",b"DELETE",b"OPTIONS",b"PATCH",b"PRI")):
        target_host, target_port = HTTP_HOST, HTTP_PORT
        log(f"{peer} -> nginx {target_port} (method)")
    elif b"upgrade: websocket" in peek.lower() or b"http/" in peek.lower():
        target_host, target_port = HTTP_HOST, HTTP_PORT
        log(f"{peer} -> nginx {target_port} (http hint)")
    else:
        target_host, target_port = SSH_HOST, SSH_PORT
        log(f"{peer} -> sshd raw")
    try:
        upstream = socket.create_connection((target_host, target_port), timeout=5)
        upstream.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        for _s in (upstream, conn):
            try:
                _s.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
                _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPIDLE, 120)
                _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPINTVL, 30)
                _s.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPCNT, 8)
            except: pass
    except Exception as e:
        log(f"{peer} connect {target_host}:{target_port} fail {e}")
        try: conn.close()
        except: pass
        return
    # WAJIB: buang timeout dari fase deteksi (conn.settimeout(5) di awal handle).
    # Tanpa ini recv() di pipe melempar socket.timeout tiap 5s idle -> sesi SSH
    # putus sendiri walau server tidak reboot (dropbear -K 10 kirim keepalive
    # tiap 10s, jadi 5s < 10s selalu kena). Jalur CONNECT sudah reset; jalur
    # generik ini yang dulu lupa.
    try:
        conn.settimeout(None)
        upstream.settimeout(None)
    except Exception:
        pass
    t1=threading.Thread(target=pipe, args=(conn, upstream, f"{peer} c2s"), daemon=True)
    t2=threading.Thread(target=pipe, args=(upstream, conn, f"{peer} s2c"), daemon=True)
    t1.start(); t2.start()
    t1.join(); t2.join()
    log(f"{peer} pipe done")
def main():
    s=socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind((LISTEN_HOST, LISTEN_PORT))
    s.listen(256)
    msg=f"mux listening {LISTEN_HOST}:{LISTEN_PORT} -> ssh {SSH_HOST}:{SSH_PORT} http {HTTP_HOST}:{HTTP_PORT} (CONNECT->raw) log {LOG}"
    sys.stderr.write(msg+"\n"); log(msg)
    while True:
        conn, addr = s.accept()
        threading.Thread(target=handle, args=(conn, addr), daemon=True).start()
if __name__ == "__main__": main()

PYEOF
chmod 755 "${BASE}/usr/local/bin/mytunnel-tlsmux.py"

# --- test mode: hanya tulis file, jangan sentuh systemd/apt ---
if [ -n "$BASE" ]; then
  echo "tlsmux: test mode (BASE=$BASE), skip systemd/stunnel"
  exit 0
fi

# ============ 1. systemd unit tlsmux (127.0.0.1:1443) ============
cat > /etc/systemd/system/mytunnel-tlsmux.service << 'UNITEOF'
[Unit]
Description=mytunnel tlsmux 1443 -> ssh/http
After=network.target nginx.service
[Service]
Type=simple
ExecStart=/usr/bin/python3 /usr/local/bin/mytunnel-tlsmux.py
Restart=always
RestartSec=3
LimitNOFILE=65535
[Install]
WantedBy=multi-user.target
UNITEOF
systemctl daemon-reload
systemctl enable mytunnel-tlsmux >/dev/null 2>&1 || true
systemctl restart mytunnel-tlsmux >/dev/null 2>&1 || systemctl start mytunnel-tlsmux >/dev/null 2>&1 || true

# ============ 2. stunnel4 (jalur legacy SSH-TLS tanpa ALPN) ============
if ! command -v stunnel >/dev/null 2>&1 && ! command -v stunnel4 >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get install -y stunnel4 >/dev/null 2>&1 \
    || DEBIAN_FRONTEND=noninteractive apt-get install -y stunnel >/dev/null 2>&1 || true
fi

if command -v stunnel >/dev/null 2>&1 || command -v stunnel4 >/dev/null 2>&1; then
  # /usr/bin/stunnel = binary asli (dukung "foreground = yes"); stunnel4 = wrapper init
  STUNNEL_EXEC="$(command -v stunnel || command -v stunnel4)"
  mkdir -p /etc/stunnel /var/log/stunnel4 2>/dev/null || true

  # stunnel.pem dari cert LE; fallback self-signed bila cert belum ada
  if [ -f "$CERT_CRT" ] && [ -f "$CERT_KEY" ]; then
    cat "$CERT_CRT" "$CERT_KEY" > /etc/stunnel/stunnel.pem 2>/dev/null || true
  else
    openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
      -keyout /tmp/mt-stunnel-key.pem -out /tmp/mt-stunnel-crt.pem \
      -subj "/CN=mytunnel" >/dev/null 2>&1 || true
    cat /tmp/mt-stunnel-crt.pem /tmp/mt-stunnel-key.pem > /etc/stunnel/stunnel.pem 2>/dev/null || true
    rm -f /tmp/mt-stunnel-key.pem /tmp/mt-stunnel-crt.pem 2>/dev/null || true
  fi
  chmod 600 /etc/stunnel/stunnel.pem 2>/dev/null || true

  # Konfigurasi final: stunnel LOKAL 4444 -> tlsmux 1443.
  # 4443 dipegang mytunnel-proxystrip (menelan baris PROXY dari nginx stream).
  # JANGAN 0.0.0.0:443 — 443 milik nginx stream ssl_preread (bind() 98 bila dobel).
  cat > /etc/stunnel/stunnel.conf << 'STUNEOF'
foreground = yes
pid = /run/mytunnel-stunnel/stunnel.pid
output = /var/log/stunnel4/stunnel.log
[legacy-ssh-tls]
accept = 127.0.0.1:4444
connect = 127.0.0.1:1443
cert = /etc/stunnel/stunnel.pem
STUNEOF

  # PROXY-stripper: nginx stream 443 mengirim "PROXY ...\r\n" lebih dulu;
  # stunnel tak paham header itu (TLS gagal "wrong version number").
  cat > /usr/local/bin/mytunnel-proxystrip.py << 'PYEOF'
#!/usr/bin/env python3
"""Buang baris PROXY protocol v1, teruskan sisanya ke stunnel 4444."""
import socket, sys, threading

LISTEN = ("127.0.0.1", 4443)
UPSTREAM = ("127.0.0.1", 4444)
MAX_HEAD = 108


def read_head(conn, timeout=5.0):
    conn.settimeout(timeout)
    buf = b""
    while b"\r\n" not in buf and len(buf) < MAX_HEAD:
        chunk = conn.recv(MAX_HEAD - len(buf))
        if not chunk:
            return buf
        buf += chunk
    if not buf.startswith(b"PROXY "):
        return buf
    return buf.partition(b"\r\n")[2]


def pipe(src, dst):
    try:
        while True:
            data = src.recv(65536)
            if not data:
                break
            dst.sendall(data)
    except Exception:
        pass
    finally:
        for s in (src, dst):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except Exception:
                pass


def handle(conn):
    up = None
    try:
        rest = read_head(conn)
        up = socket.create_connection(UPSTREAM, timeout=10)
        if rest:
            up.sendall(rest)
        conn.settimeout(None)
        up.settimeout(None)
        t = threading.Thread(target=pipe, args=(up, conn), daemon=True)
        t.start()
        pipe(conn, up)
        t.join(timeout=1)
    except Exception:
        pass
    finally:
        for s in (conn, up):
            try:
                s.close()
            except Exception:
                pass


def main():
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(LISTEN)
    srv.listen(128)
    while True:
        try:
            conn, _ = srv.accept()
        except Exception:
            continue
        threading.Thread(target=handle, args=(conn,), daemon=True).start()


if __name__ == "__main__":
    sys.exit(main())
PYEOF
  chmod 755 /usr/local/bin/mytunnel-proxystrip.py

  cat > /etc/systemd/system/mytunnel-proxystrip.service << 'PSUNITEOF'
[Unit]
Description=mytunnel proxystrip 4443 -> stunnel 4444
After=network.target mytunnel-stunnel.service
[Service]
Type=simple
ExecStart=/usr/bin/python3 /usr/local/bin/mytunnel-proxystrip.py
Restart=always
RestartSec=2
[Install]
WantedBy=multi-user.target
PSUNITEOF
  systemctl enable mytunnel-proxystrip >/dev/null 2>&1 || true
  systemctl restart mytunnel-proxystrip >/dev/null 2>&1 || systemctl start mytunnel-proxystrip >/dev/null 2>&1 || true

  cat > /etc/systemd/system/mytunnel-stunnel.service << SUNITEOF
[Unit]
Description=mytunnel stunnel legacy SSH-TLS 127.0.0.1:4443
After=network.target mytunnel-tlsmux.service
[Service]
Type=simple
ExecStart=${STUNNEL_EXEC} /etc/stunnel/stunnel.conf
Restart=always
RestartSec=3
RuntimeDirectory=mytunnel-stunnel
PIDFile=/run/mytunnel-stunnel/stunnel.pid
[Install]
WantedBy=multi-user.target
SUNITEOF
  # SysV stunnel4 (init.d) menabrak unit kita -> matikan
  systemctl disable stunnel4 >/dev/null 2>&1 || true
  systemctl stop stunnel4 >/dev/null 2>&1 || true
  systemctl daemon-reload
  systemctl enable mytunnel-stunnel >/dev/null 2>&1 || true
  systemctl restart mytunnel-stunnel >/dev/null 2>&1 || systemctl start mytunnel-stunnel >/dev/null 2>&1 || true
  echo "tlsmux 127.0.0.1:1443 + proxystrip 4443 + stunnel 127.0.0.1:4444 terpasang"
else
  echo "PERINGATAN: stunnel tidak bisa dipasang — jalur legacy SSH-TLS 4443 nonaktif"
fi
__EMBED_EOF__
chmod 755 "$ETC/setup/tlsmux.sh"
cat > "$ETC/setup/zivpn.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel setup/zivpn.sh - ZiVPN UDP server (binary resmi zahidbd2/udp-zivpn)
# Port listen 5667; iptables NAT redirect UDP 6000-19999 -> 5667.
# shellcheck disable=SC1091,SC1090
set -e
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done
die(){ echo -e "${RED}✗ $1${RESET}" | tee -a "$LOG" 2>/dev/null || true; echo -e "${YELLOW}Penyebab: $2${RESET}" >&2; exit 1; }
_log(){ echo "[$(date '+%Y-%m-%d %H:%M:%S')] zivpn: $1" >> "$LOG" 2>/dev/null || true; }

ZIV_VER="udp-zivpn_1.4.9"
ZIV_DIR="/etc/zivpn"
ZIV_BIN="/usr/local/bin/zivpn"
ZIV_CFG="$ZIV_DIR/config.json"

# TEST MODE: hanya simulasi (prefix diset)
if [ -n "$BASE" ]; then
  echo -e "${YELLOW}[TEST MODE] Simulasi setup zivpn${RESET}"
  mkdir -p "${BASE}${ZIV_DIR}" 2>/dev/null || true
  echo "zivpn simulated" > "${BASE}${ZIV_DIR}/zivpn-sim.log" 2>/dev/null || true
  exit 0
fi

# dependensi
command -v jq >/dev/null 2>&1 || apt-get install -y jq >/dev/null 2>&1 || true
command -v jq >/dev/null 2>&1 || die "jq tidak tersedia" "Cek: apt-get install -y jq"
command -v openssl >/dev/null 2>&1 || apt-get install -y openssl >/dev/null 2>&1 || true
command -v openssl >/dev/null 2>&1 || die "openssl tidak tersedia" "Cek: apt-get install -y openssl"

mkdir -p "$ZIV_DIR"

# 1) binary sesuai arsitektur
if [ ! -x "$ZIV_BIN" ]; then
  _arch="$(uname -m)"
  case "$_arch" in
    x86_64)  _url="https://github.com/zahidbd2/udp-zivpn/releases/download/${ZIV_VER}/udp-zivpn-linux-amd64" ;;
    aarch64) _url="https://github.com/zahidbd2/udp-zivpn/releases/download/${ZIV_VER}/udp-zivpn-linux-arm64" ;;
    *) die "Arsitektur tidak didukung: $_arch" "ZiVPN menyediakan binary amd64/arm64 saja" ;;
  esac
  echo -e "${CYAN}Unduh ZiVPN (${_arch})...${RESET}"
  curl -fsSL --max-time 120 "$_url" -o "$ZIV_BIN" 2>/dev/null \
    || wget -q --timeout=120 -O "$ZIV_BIN" "$_url" 2>/dev/null \
    || die "Unduh binary ZiVPN gagal" "Cek koneksi ke github.com/zahidbd2/udp-zivpn (release ${ZIV_VER})"
  chmod +x "$ZIV_BIN"
  [ -x "$ZIV_BIN" ] || die "Binary zivpn tidak bisa dieksekusi" "Cek $ZIV_BIN"
  _log "binary zivpn terpasang (${_arch})"
else
  echo -e "${GREEN}ZiVPN sudah terpasang: $ZIV_BIN${RESET}"
fi

# 2) sertifikat self-signed 10 tahun
if [ ! -f "$ZIV_DIR/zivpn.crt" ] || [ ! -f "$ZIV_DIR/zivpn.key" ]; then
  echo -e "${CYAN}Buat sertifikat self-signed ZiVPN (10 tahun)...${RESET}"
  openssl req -new -newkey rsa:2048 -days 3650 -nodes -x509 \
    -subj "/C=ID/ST=Jakarta/L=Jakarta/O=VPN/CN=zivpn" \
    -keyout "$ZIV_DIR/zivpn.key" -out "$ZIV_DIR/zivpn.crt" >/dev/null 2>&1 \
    || die "Gagal membuat sertifikat ZiVPN" "Cek openssl dan izin tulis $ZIV_DIR"
  chmod 600 "$ZIV_DIR/zivpn.key" 2>/dev/null || true
  chmod 644 "$ZIV_DIR/zivpn.crt" 2>/dev/null || true
  _log "sertifikat zivpn dibuat (10 tahun)"
fi

# 3) config.json
if [ ! -f "$ZIV_CFG" ]; then
  echo -e "${CYAN}Tulis config ZiVPN ($ZIV_CFG)...${RESET}"
  cat > "$ZIV_CFG" <<JSON_EOF
{
  "listen": ":5667",
  "cert": "${ZIV_DIR}/zivpn.crt",
  "key": "${ZIV_DIR}/zivpn.key",
  "obfs": "zivpn",
  "auth": {
    "mode": "passwords",
    "config": ["zivpn"]
  }
}
JSON_EOF
  chmod 644 "$ZIV_CFG" 2>/dev/null || true
  _log "config zivpn ditulis (password default: zivpn)"
fi

# 4) systemd unit
# ExecStartPre memasang iptables idempoten SAAT BOOT: tanpa ini rule REDIRECT
# hanya di memori dan hilang setelah reboot -> klien ZiVPN "connect timeout".
# -C dulu baru -A/-I agar idempoten.
cat > /etc/systemd/system/zivpn.service <<'UNIT_EOF'
[Unit]
Description=ZiVPN UDP Server
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/etc/zivpn
ExecStartPre=/bin/bash -c 'iptables -t nat -C PREROUTING -p udp --dport 5667 -j ACCEPT 2>/dev/null || iptables -t nat -I PREROUTING 1 -p udp --dport 5667 -j ACCEPT; iptables -t nat -C PREROUTING -p udp --dport 6000:19999 -j REDIRECT --to-ports 5667 2>/dev/null || iptables -t nat -A PREROUTING -p udp --dport 6000:19999 -j REDIRECT --to-ports 5667; iptables -C INPUT -p udp --dport 5667 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 5667 -j ACCEPT; iptables -C INPUT -p udp --dport 6000:19999 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 6000:19999 -j ACCEPT'
ExecStart=/usr/local/bin/zivpn server -c /etc/zivpn/config.json
Restart=always
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
UNIT_EOF
chmod 644 /etc/systemd/system/zivpn.service

systemctl daemon-reload 2>/dev/null || true
systemctl enable --now zivpn >/dev/null 2>&1 || true

# 5) iptables NAT: redirect UDP 6000-19999 -> 5667
if command -v iptables >/dev/null 2>&1; then
  iptables -t nat -C PREROUTING -p udp --dport 6000:19999 -j REDIRECT --to-ports 5667 2>/dev/null || \
    iptables -t nat -A PREROUTING -p udp --dport 6000:19999 -j REDIRECT --to-ports 5667
  iptables -C INPUT -p udp --dport 5667 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 5667 -j ACCEPT
  iptables -C INPUT -p udp --dport 6000:19999 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 6000:19999 -j ACCEPT
  command -v netfilter-persistent >/dev/null 2>&1 && netfilter-persistent save >/dev/null 2>&1 || true
fi

# 5b) ufw: buka UDP ZiVPN (bila ufw aktif) agar tidak bergantung manual
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
  echo -e "${CYAN}Buka UDP ZiVPN di ufw (5667 + 6000-19999)...${RESET}"
  ufw allow 5667/udp   comment 'ZiVPN UDP'   >/dev/null 2>&1 || true
  ufw allow 6000:19999/udp comment 'ZiVPN redirect' >/dev/null 2>&1 || true
  _log "ufw: allow 5667/udp + 6000:19999/udp"
fi

sleep 1
if systemctl is-active --quiet zivpn 2>/dev/null; then
  echo -e "${GREEN}✓ ZiVPN UDP aktif (listen :5667, redirect UDP 6000-19999)${RESET}"
  _log "zivpn aktif"
else
  echo -e "${YELLOW}! ZiVPN terpasang tapi belum aktif${RESET}"
  echo -e "${YELLOW}  cek: systemctl status zivpn ; journalctl -u zivpn -n 20${RESET}"
fi
__EMBED_EOF__
cat > "$ETC/cron/autoexpire.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel cron/autoexpire.sh - hapus/kunci akun SSH lewat expiry harian 00:00
# shellcheck disable=SC1091,SC1090
set -e
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
DB="$ETC/db/ssh.txt"
LOG="${BASE}/var/log/mytunnel.log"
# LOCK_STATE_DIR kept for compatibility (was unused)
# LOCK_STATE_DIR="${BASE}/var/lib/mytunnel/limit"
for f in "$ETC/lib/ssh_helpers.sh" "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

_ensure_db() { mkdir -p "$(dirname "$DB")" 2>/dev/null || true; [ -f "$DB" ] || touch "$DB" 2>/dev/null || true; }
EXP_DB="$ETC/db/ssh_expired.txt"

_today_epoch() { date +%s 2>/dev/null; }  # now, not midnight — expiry uses 23:59:59
_expiry_epoch() {
  local d="$1"
  case "$d" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
    *) echo 0; return 0 ;;
  esac
  date -d "$d 23:59:59" +%s 2>/dev/null || date -d "$d" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$d" +%s 2>/dev/null || echo 0
}

main() {
  _ensure_db
  [ -s "$DB" ] || exit 0
  local today exp user pass limit status
  today=$(_today_epoch)
  local tmp
  tmp=$(mktemp)
  cp -a "$DB" "$tmp" 2>/dev/null || true
  while IFS='|' read -r user pass exp limit status; do
    [ -z "$user" ] && continue
    [[ "$user" =~ ^# ]] && continue
    local exp_s
    exp_s=$(_expiry_epoch "$exp")
    [ "$exp_s" -eq 0 ] && continue
    if [ "$exp_s" -lt "$today" ]; then
      echo "[$(date '+%Y-%m-%d %H:%M:%S')] autoexpire: $user exp=$exp lewat, hapus" >> "$LOG" 2>/dev/null || true
      if [ -n "$BASE" ]; then
        # TEST MODE: hanya log
        echo "TEST autoexpire would delete $user" >> "$LOG" 2>/dev/null || true
      else
        pkill -u "$user" 2>/dev/null || true
        userdel -r "$user" 2>/dev/null || userdel "$user" 2>/dev/null || true
        # ZiVPN UDP: cabut username kedaluwarsa dari password list (jaga minimal "zivpn")
        _zivpn_del "$user"
      fi
      # remove from DB copy (defer)
    fi
  done < "$DB"
  # actually remove expired lines in one pass with flock
  local db_lock="$ETC/db/.ssh.lock"
  [ -f "$db_lock" ] || touch "$db_lock" 2>/dev/null || true
  local filtered exp_tmp
  filtered=$(mktemp); exp_tmp=$(mktemp)
  (
    flock -x 200
    while IFS='|' read -r user pass exp limit status; do
      [ -z "$user" ] && continue
      local exp_s
      exp_s=$(_expiry_epoch "$exp")
      if [ "$exp_s" -ne 0 ] && [ "$exp_s" -lt "$today" ] 2>/dev/null; then
        # archive expired for Recovery (600, flock)
        echo "$user|$pass|$exp|$limit|$status" >> "$exp_tmp" 2>/dev/null || true
        continue
      fi
      echo "$user|$pass|$exp|$limit|$status" >> "$filtered" 2>/dev/null || true
    done < "$DB"
    cat "$filtered" > "$DB" 2>/dev/null
    chmod 600 "$DB" 2>/dev/null || true
    # append expired to archive (dedup by user, keep latest)
    if [ -s "$exp_tmp" ]; then
      touch "$EXP_DB" 2>/dev/null || true; chmod 600 "$EXP_DB" 2>/dev/null || true
      # remove already archived users to avoid dup, then append
      local _tmp2; _tmp2=$(mktemp)
      while IFS='|' read -r eu _ep _ee _el _es; do [ -n "$eu" ] && grep -v "^${eu}|" "$EXP_DB" > "$_tmp2" 2>/dev/null && cat "$_tmp2" > "$EXP_DB" 2>/dev/null || true; done < "$exp_tmp"
      cat "$exp_tmp" >> "$EXP_DB" 2>/dev/null || true
      chmod 600 "$EXP_DB" 2>/dev/null || true
      rm -f "$_tmp2" 2>/dev/null || true
    fi
  ) 200>"$db_lock" 2>/dev/null || {
    # fallback without flock
    while IFS='|' read -r user pass exp limit status; do
      [ -z "$user" ] && continue
      local exp_s; exp_s=$(_expiry_epoch "$exp")
      [ "$exp_s" -ne 0 ] && [ "$exp_s" -le "$today" ] && { echo "$user|$pass|$exp|$limit|$status" >> "$exp_tmp" 2>/dev/null || true; continue; }
      echo "$user|$pass|$exp|$limit|$status"
    done < "$DB" > "$filtered" 2>/dev/null && cat "$filtered" > "$DB" 2>/dev/null
    chmod 600 "$DB" 2>/dev/null || true
    if [ -s "$exp_tmp" ]; then touch "$EXP_DB" 2>/dev/null || true; chmod 600 "$EXP_DB" 2>/dev/null || true; cat "$exp_tmp" >> "$EXP_DB" 2>/dev/null || true; chmod 600 "$EXP_DB" 2>/dev/null || true; fi
  }
  # notifikasi expired (sekali per akun per tanggal expiry)
  if [ -s "$exp_tmp" ] && [ -r "$ETC/lib/notify.sh" ]; then
    . "$ETC/lib/notify.sh"
    awk -F'|' 'NF {print $1 "|" $3}' "$exp_tmp" | ntf_expired "SSH/Dropbear Account Expired"
  fi
  rm -f "$tmp" "$filtered" "$exp_tmp" 2>/dev/null || true
}
# Rekonsiliasi ZiVPN: buang password yang user sistemnya sudah tidak ada.
# Semua jalur hapus (create gagal, trial, hapus manual bot/menu, xp) pasti
# meninggalkan sisa kalau tidak dibersihkan terpusat di sini.
_zivpn_reconcile(){
  [ -f /etc/zivpn/config.json ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  local ghost
  ghost=$(jq -r '.auth.config[]' /etc/zivpn/config.json 2>/dev/null | while IFS= read -r u; do
    [ "$u" = "zivpn" ] && continue
    id "$u" >/dev/null 2>&1 || echo "$u"
  done)
  [ -z "$ghost" ] && return 0
  local tmp; tmp=$(mktemp)
  printf '%s\n' "$ghost" > "$tmp"
  jq --rawfile g "$tmp" '
    ($g | split("\n") | map(select(length>0))) as $ghosts
    | .auth.config |= (map(select(. as $x | ($ghosts | index($x)) == null)))
    | if (.auth.config | length) == 0 then .auth.config = ["zivpn"] else . end
  ' /etc/zivpn/config.json > /tmp/zivpn_recon.json 2>/dev/null \
    && mv /tmp/zivpn_recon.json /etc/zivpn/config.json 2>/dev/null \
    && systemctl restart zivpn >/dev/null 2>&1
  rm -f "$tmp" 2>/dev/null || true
  local LOGZ="${LOG:-/var/log/mytunnel.log}"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] zivpn-reconcile: hapus $(printf '%s' "$ghost" | tr '\n' ' ')" >> "$LOGZ" 2>/dev/null || true
}
_zivpn_reconcile

main "$@"
__EMBED_EOF__
chmod 755 "$ETC/cron/autoexpire.sh"
cat > "$ETC/cron/limitip.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel cron/limitip.sh - tegakkan limit IP/device + limit PID per akun SSH (tiap 1 menit)
#
# Sumber kebenaran sesi: lib/ssh_sessions.py (auth.log) karena child dropbear-2019
# berjalan sebagai root -> `pgrep -u <user>` selalu kosong.
# IP dinormalkan: IPv6 -> /64, v4-mapped -> IPv4, loopback/link-local dibuang.
# Sesi yang IP-nya tak terlihat (lewat mux WS/loopback) dihitung 1 device.
#
# Limit per user: db/ssh.txt kolom 4 (limit_ip) + sidecar db/ssh_pidlimit.txt
# (user|limit_pid). Nilai 0 = nonaktif.
# shellcheck disable=SC1091,SC1090,SC2129
# sengaja TANPA set -u: lib yang di-source memakai variabel opsional
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
DB="$ETC/db/ssh.txt"
LOG="${BASE}/var/log/mytunnel.log"
STATE_DIR="${BASE}/var/lib/mytunnel/limit"
for f in "$ETC/lib/ssh_helpers.sh" "$ETC/lib/colors.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

LOCK_MIN=15; LIMIT_GRACE=0
[ -f "$ETC/config/lock_time.conf" ] && . "$ETC/config/lock_time.conf" 2>/dev/null || true
[ -f "$ETC/config/limit.conf" ] && . "$ETC/config/limit.conf" 2>/dev/null || true
[[ "$LOCK_MIN" =~ ^[0-9]+$ ]] || LOCK_MIN=15
[[ "$LIMIT_GRACE" =~ ^[0-9]+$ ]] || LIMIT_GRACE=0

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] limitip: $*" >> "$LOG" 2>/dev/null || true; }

db_status() { # $1=user $2=status
  local lock="$ETC/db/.ssh.lock" tmp
  [ -f "$lock" ] || touch "$lock" 2>/dev/null || true
  tmp=$(mktemp) || return 1
  awk -F'|' -v OFS='|' -v u="$1" -v s="$2" 'BEGIN{done=0} $1==u && !done {$5=s; done=1} {print}' "$DB" > "$tmp" 2>/dev/null || true
  ( flock -x 9; cat "$tmp" > "$DB" ) 9>"$lock" 2>/dev/null || cat "$tmp" > "$DB" 2>/dev/null || true
  chmod 600 "$DB" 2>/dev/null || true
  rm -f "$tmp" 2>/dev/null || true
}

unlock_user() { # $1=user
  if [ -n "$BASE" ]; then
    log "unlock $1 (TEST)"
  else
    usermod -U "$1" 2>/dev/null || true
  fi
  db_status "$1" active
  rm -f "$STATE_DIR/$1.lock" 2>/dev/null || true
  date +%s > "$STATE_DIR/$1.unlock" 2>/dev/null || true
  log "auto-unlock $1 setelah ${LOCK_MIN}m"
}

lock_user() { # $1=user $2=alasan $3=pids(spasi)
  local u="$1" why="$2" pids="$3" detail=""
  # detail sesi (jam + IP) HARUS diambil sebelum PID dibunuh
  if [ -r "$ETC/lib/notify.sh" ]; then
    . "$ETC/lib/notify.sh"
    detail=$(ntf_ssh_details "$u" 2>/dev/null || true)
  fi
  if [ -n "$BASE" ]; then
    log "TEST lock $u: $why"
  else
    # kill per PID: child dropbear milik root, `pkill -u` tidak menyentuhnya
    [ -n "$pids" ] && kill -TERM $pids 2>/dev/null || true
    sleep 1
    [ -n "$pids" ] && kill -KILL $pids 2>/dev/null || true
    usermod -L "$u" 2>/dev/null || true
  fi
  touch "$STATE_DIR/$u.lock" 2>/dev/null || true
  rm -f "$STATE_DIR/$u.unlock" 2>/dev/null || true
  db_status "$u" locked
  log "LOCK $u ($why) pids=[${pids:-}]"
  # notifikasi multi login ke bot (detail diambil sebelum sesi dibunuh)
  if [ -n "$detail" ] && declare -f ntf_multilogin >/dev/null 2>&1; then
    printf '%s\n' "$detail" | ntf_multilogin "Multi Login SSH" "$u"
  fi
}

# akun sistem yang tidak boleh disentuh
_sys_deny() { case "$1" in root|debian|ubuntu|admin|lighthouse|sshd|dropbear|nobody) return 0;; esac; return 1; }

main() {
  mkdir -p "$STATE_DIR" 2>/dev/null || true
  [ -s "$DB" ] || exit 0
  local now user pass exp limit status rest pid_limit pids ips devices sess_cnt why
  now=$(date +%s)
  while IFS='|' read -r user pass exp limit status rest; do
    [ -z "$user" ] && continue
    case "$user" in \#*) continue ;; esac
    _sys_deny "$user" && continue
    pid_limit=$(_ssh_pidlimit "$user" 2>/dev/null); [[ "$pid_limit" =~ ^[0-9]+$ ]] || pid_limit=0

    if [ "$status" = "locked" ]; then
      local lockf="$STATE_DIR/$user.lock" ltm diff
      if [ ! -f "$lockf" ]; then
        # Lock manual (menu) / state hilang: buat patokan waktu SEKARANG supaya
        # akun tetap terkunci LOCK_MIN lalu auto-unlock (jangan backdate: itu
        # membuat lock manual langsung dilepas pada run berikutnya).
        touch "$lockf" 2>/dev/null || true
        log "$user: state lock hilang, timer LOCK_MIN mulai dari sekarang"
      fi
      if [ -f "$lockf" ]; then
        ltm=$(stat -c %Y "$lockf" 2>/dev/null || echo 0)
        diff=$((now - ltm))
        [ "$diff" -ge $((LOCK_MIN * 60)) ] && unlock_user "$user"
      fi
      continue
    fi

    # grace pasca-unlock: baris auth.log sesi yang baru dibunuh masih di window
    local uf="$STATE_DIR/$user.unlock"
    if [ -f "$uf" ]; then
      local ut; ut=$(stat -c %Y "$uf" 2>/dev/null || echo 0)
      [ $((now - ut)) -lt "${ONLINE_WINDOW:-90}" ] && continue
      rm -f "$uf" 2>/dev/null || true
    fi
    [[ "$limit" =~ ^[0-9]+$ ]] || limit=0
    [ "$limit" -eq 0 ] && [ "$pid_limit" -eq 0 ] && continue

    local rows; rows=$(_ssh_sessions "$user" 2>/dev/null)
    [ -n "$rows" ] || continue
    pids=$(printf '%s\n' "$rows" | cut -f1 | paste -sd' ' -)
    sess_cnt=$(printf '%s\n' "$rows" | awk 'NF' | wc -l)
    ips=$(_ssh_online_ips "$user" 2>/dev/null)
    devices=$(_ssh_device_cnt "$user" 2>/dev/null)
    [[ "$devices" =~ ^[0-9]+$ ]] || devices=0
    [[ "$sess_cnt" =~ ^[0-9]+$ ]] || sess_cnt=0

    why=""
    if [ "$limit" -gt 0 ] && [ "$devices" -gt $((limit + LIMIT_GRACE)) ]; then
      why="device $devices > limit_ip $limit (+grace $LIMIT_GRACE)"
    fi
    if [ "$pid_limit" -gt 0 ] && [ "$sess_cnt" -gt "$pid_limit" ]; then
      why="${why:+$why; }pid $sess_cnt > limit_pid $pid_limit"
    fi
    [ -n "$why" ] || continue
    log "$user: $why ips=[${ips:-}]"
    lock_user "$user" "$why" "$pids"
  done < "$DB"
}

main "$@"
__EMBED_EOF__
chmod 755 "$ETC/cron/limitip.sh"
cat > "$ETC/cron/autoexpire_xray.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel cron/autoexpire_xray.sh - hapus akun Xray kedaluwarsa (harian 00:00, flock per DB)
# shellcheck disable=SC1091,SC1090
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/xray_helpers.sh" "$ETC/lib/proto_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done
# ponytail: single reload after batch; upgrade to debounce/queue if churn tinggi

_expiry_epoch() {
  local d="$1"
  # Hanya terima tanggal valid YYYY-MM-DD. Nilai seperti "0"/kosong bukan
  # tanggal kedaluwarsa dan tidak boleh dihapus/dinotifkan.
  case "$d" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
    *) echo 0; return 0 ;;
  esac
  date -d "$d 23:59:59" +%s 2>/dev/null || date -d "$d" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$d" +%s 2>/dev/null || echo 0
}

_today_epoch() { date +%s 2>/dev/null; }
_archive_expired(){
  local proto="$1" user="$2" line="$3"
  local adb="$ETC/db/${proto}_expired.txt" lock="$ETC/db/.${proto}.lock"
  touch "$adb" 2>/dev/null || true; chmod 600 "$adb" 2>/dev/null || true
  # dedup: remove old entry for same user then append
  local _tmp; _tmp=$(mktemp)
  grep -v "^${user}|" "$adb" > "$_tmp" 2>/dev/null || true
  cat "$_tmp" > "$adb" 2>/dev/null; chmod 600 "$adb" 2>/dev/null || true
  echo "$line" >> "$adb" 2>/dev/null || true
  chmod 600 "$adb" 2>/dev/null || true
  rm -f "$_tmp" 2>/dev/null || true
}

run_once() {
  local changed=0 proto db user exp exp_s today_s
  local ntf_list; ntf_list=$(mktemp 2>/dev/null || echo /tmp/.ntf.$$)
  today_s=$(_today_epoch)
  for proto in vmess vless trojan; do
    db="$ETC/db/${proto}.txt"
    [ -f "$db" ] || continue
    # collect expired users first (avoid mutating while iterating)
    while IFS='|' read -r user _uuid exp _lip _quota _used _status 2>/dev/null; do
      [ -z "$user" ] && continue
      # trial: hapus bersih, TIDAK masuk recovery (do_trial yang urus)
      case "$user" in trial*) xray_del_client "$proto" "$user" 2>/dev/null || true; _db_expire_remove "$proto" "$user"; changed=1; continue ;; esac
      exp_s=$(_expiry_epoch "$exp")
      [ "$exp_s" -eq 0 ] && continue
      if [ "$exp_s" -lt "$today_s" ]; then
        local _line; _line=$(grep "^${user}|" "$db" 2>/dev/null | head -1)
        [ -n "$_line" ] && _archive_expired "$proto" "$user" "$_line"
        xray_del_client "$proto" "$user" 2>/dev/null || true
        _db_expire_remove "$proto" "$user"
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] autoexpire_xray $proto $user exp=$exp" >> "$LOG" 2>/dev/null || true
        echo "$user|$exp" >> "$ntf_list" 2>/dev/null || true
        changed=1
      fi
    done < "$db" 2>/dev/null
    # notifikasi expired untuk protokol ini (sekali per akun per expiry)
    if [ -s "$ntf_list" ] && [ -r "$ETC/lib/notify.sh" ]; then
      sort -u "$ntf_list" -o "$ntf_list" 2>/dev/null || true
      . "$ETC/lib/notify.sh"
      case "$proto" in
        vmess)  ntf_expired "VMess Account Expired"  < "$ntf_list" ;;
        vless)  ntf_expired "VLess Account Expired"  < "$ntf_list" ;;
        trojan) ntf_expired "Trojan Account Expired" < "$ntf_list" ;;
      esac
      : > "$ntf_list" 2>/dev/null || true
    fi
  done
  rm -f "$ntf_list" 2>/dev/null || true
  if [ "$changed" -eq 1 ]; then
    xray_reload 2>/dev/null || true
  fi
}

_db_expire_remove() {
  local proto="$1" user="$2"
  local db lock tmp
  db="$ETC/db/${proto}.txt"; lock="$ETC/db/.${proto}.lock"
  tmp=$(mktemp)
  (
    flock -x 200
    grep -v "^${user}|" "$db" > "$tmp" 2>/dev/null || true
    cat "$tmp" > "$db" 2>/dev/null
    chmod 600 "$db" 2>/dev/null || true
  ) 200>"$lock" 2>/dev/null || {
    grep -v "^${user}|" "$db" > "$tmp" 2>/dev/null || true
    cat "$tmp" > "$db" 2>/dev/null
    chmod 600 "$db" 2>/dev/null || true
  }
  rm -f "$tmp" 2>/dev/null || true
}

# allow direct run
if [ "${1:-}" != "--sourced" ]; then run_once; fi
__EMBED_EOF__
chmod 755 "$ETC/cron/autoexpire_xray.sh"
cat > "$ETC/cron/purge_orphan_xray.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel cron/purge_orphan_xray.sh - hapus client Xray yang tidak punya baris di DB.
# Jalankan harian setelah autoexpire_xray.sh. Aman diulang (idempotent).
# shellcheck disable=SC1090,SC1091,SC2155
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/xray_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

# Whitelist: akun kepunyaan admin/bawaan — jangan pernah dihapus walau tidak ada di DB.
# Cocokkan pada nama dasar (email tanpa -<proto>@tunnel).
_WHITELIST=" admin root "
_wl_load() { _db_u=""; for _w in "$ETC"/db/vless.txt "$ETC"/db/trojan.txt "$ETC"/db/vmess.txt; do
    [ -f "$_w" ] || continue
    _db_u="$_db_u $(cut -d"|" -f1 "$_w" 2>/dev/null | tr -d "\r")"
  done; _WHITELIST="$_WHITELIST$_db_u "; }

_is_whitelisted() {
  case "$_WHITELIST" in *" $1 "*) return 0 ;; esac
  return 1
}

# muat whitelist sekali saat start (idempotent, murah)
type _wl_load >/dev/null 2>&1 && _wl_load

# pemakaian: purge_orphan_xray.sh [--dry-run]
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

_xray_bin_bin=$(_xray_bin 2>/dev/null)
[ -n "$_xray_bin_bin" ] || _xray_bin_bin="xray"
CFG=$(_xray_cfg 2>/dev/null); [ -f "$CFG" ] || CFG="/usr/local/etc/xray/config.json"

_total_purged=0
for proto in vmess vless trojan; do
  db="$ETC/db/${proto}.txt"
  [ -f "$db" ] || continue
  # nama user yang sah (kolom 1, di-trim \r)
  _db_users=$(cut -d'|' -f1 "$db" 2>/dev/null | tr -d '\r' | sed '/^$/d' | sort -u)
  # semua email di config untuk proto ini
  _cfg_emails=$(jq -r ".inbounds[] | select(.protocol==\"$proto\") | .settings.clients[]?.email // empty" "$CFG" 2>/dev/null | sort -u)
  [ -z "$_cfg_emails" ] && continue
  for _email in $_cfg_emails; do
    # nama dasar: buang suffix -<proto>@tunnel
    _user=$(printf '%s' "$_email" | sed "s/-${proto}@tunnel\$//")
    _is_whitelisted "$_user" && continue
    if ! printf '%s\n' "$_db_users" | grep -qxF "$_user"; then
      if [ "$DRY" -eq 1 ]; then
        echo "[dry-run] purge $proto email=$_email user=$_user"
      else
        if xray_del_client "$proto" "$_user" 2>/dev/null; then
          echo "[$(date '+%Y-%m-%d %H:%M:%S')] purge_orphan_xray $proto user=$_user email=$_email" >> "$LOG" 2>/dev/null || true
          echo "purged $proto $email"
        else
          echo "[$(date '+%Y-%m-%d %H:%M:%S')] purge_orphan_xray FAILED $proto user=$_user" >> "$LOG" 2>/dev/null || true
        fi
      fi
      _total_purged=$((_total_purged + 1))
    fi
  done
done

if [ "$DRY" -eq 0 ] && [ "$_total_purged" -gt 0 ]; then
  # satu reload untuk semua perubahan di atas
  xray_reload 2>/dev/null || true
fi
echo "total_orphan=${_total_purged}"
exit 0
__EMBED_EOF__
chmod 755 "$ETC/cron/purge_orphan_xray.sh"
# ── BEGIN login-report (tool mandiri) ──
# Tool login-report — mandiri, READ-ONLY terhadap db mytunnel.
LR_DIR="$ETC/login-report"   # sumber embed di /etc/mytunnel/login-report
mkdir -p "$LR_DIR/lib" 2>/dev/null || true

cat > "$LR_DIR/lib/common.sh" <<'__EMBED_EOF__'
#!/bin/bash
# login-report — helper umum (config, log, warna, validasi)
# shellcheck disable=SC2034,SC1091
LR_VERSION="1.0.0"

# ── warna ───────────────────────────────────────────────────
# SATU sumber palet (sama dengan /etc/mytunnel/lib/colors.sh):
#   border #40C4FF | brand #FF80AB | label #00E5FF | value #B2FF59 | red #FF5252
LR_BORDER=$'\033[38;2;64;196;255m'; LR_BRAND=$'\033[38;2;255;128;171m'
LR_LABEL=$'\033[38;2;0;229;255m';   LR_VALUE=$'\033[38;2;178;255;89m'
LR_RED=$'\033[38;2;255;82;82m';     LR_RESET=$'\033[0m'; LR_BOLD=$'\033[1m'
if [ -t 1 ] && [ "${NO_COLOR:-}" != "1" ]; then
  R="$LR_RED"; G="$LR_VALUE"; Y="$LR_RED"; B="$LR_BORDER"; C="$LR_LABEL"
  N="$LR_RESET"; BOLD="$LR_BOLD"; BRAND_C="$LR_BRAND"
else R=""; G=""; Y=""; B=""; C=""; N=""; BOLD=""; BRAND_C=""; fi

lr_die(){ printf '%s[!]%s %s\n' "$R" "$N" "$*" >&2; exit 1; }
lr_ok(){  printf '%s[+]%s %s\n' "$G" "$N" "$*"; }
lr_warn(){ printf '%s[!]%s %s\n' "$Y" "$N" "$*"; }
lr_head(){ printf '\n%s%s%s\n' "$BOLD$C" "$*" "$N"; }
lr_line(){ printf '%s\n' "--------------------------------------------"; }

# ── konfigurasi ─────────────────────────────────────────────
LR_CONF="${LR_CONF:-/etc/login-report/config.conf}"
# default semua key — pastikan tidak ada unbound variable walau config hilang/rusak
lr_defaults(){
  BOT_TOKEN=""; CHAT_ID=""; ENABLED="off"; INTERVAL_MIN="30"; DAILY_AT=""
  SEND_SSH="on"; SEND_VMESS="on"; SEND_VLESS="on"; SEND_TROJAN="on"; SEND_EXPIRED="on"
  XRAY_LOG_MINUTES="15"; XRAY_ACCESS_LOG="/var/log/xray/access.log"
  XRAY_CONFIG="/usr/local/etc/xray/config.json"; XRAY_API_ADDR="127.0.0.1:10085"
  DOMAIN="auto"; INFO_COLUMNS=""; CURL_RETRY="2"; CURL_TIMEOUT="20"
}
lr_load_conf(){
  lr_defaults
  [ -r "$LR_CONF" ] || { printf '[!] config tidak ada: %s\n' "$LR_CONF" >&2; return 1; }
  local line key val
  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    key=${line%%=*}; val=${line#*=}
    key=$(printf '%s' "$key" | tr -d ' ' | tr -c 'A-Za-z0-9_' '_')
    case "$key" in
      BOT_TOKEN|CHAT_ID|ENABLED|INTERVAL_MIN|DAILY_AT|SEND_SSH|SEND_VMESS|SEND_VLESS|SEND_TROJAN|SEND_EXPIRED|XRAY_LOG_MINUTES|DOMAIN|INFO_COLUMNS|XRAY_ACCESS_LOG|XRAY_CONFIG|XRAY_API_ADDR|CURL_RETRY|CURL_TIMEOUT)
        # buang kutip pembungkus ("..." atau '...')
        val=${val%\"}; val=${val#\"}; val=${val%\'}; val=${val#\'}
        eval "$key=\$val" ;;
    esac
  done < "$LR_CONF"
  return 0
}

# tulis nilai ke config (preserve komentar & urutan, tanpa sed -i pada file asli)
lr_set_conf(){
  local key="$1" val="$2" tmp
  # config hilang? buat dari default dulu supaya menu 1 tetap bisa menyimpan token
  if [ ! -f "$LR_CONF" ]; then
    local d; d=$(dirname "$LR_CONF")
    mkdir -p "$d" 2>/dev/null || true
    [ -w "$d" ] || return 1
    lr_defaults
    { printf '# login-report config (auto-created)\n'
      printf 'BOT_TOKEN=""\nCHAT_ID=""\nENABLED=off\nINTERVAL_MIN=30\nDAILY_AT=""\n'
      printf 'SEND_SSH=on\nSEND_VMESS=on\nSEND_VLESS=on\nSEND_TROJAN=on\nSEND_EXPIRED=on\n'
      printf 'XRAY_LOG_MINUTES=15\nXRAY_ACCESS_LOG=/var/log/xray/access.log\n'
      printf 'XRAY_CONFIG=/usr/local/etc/xray/config.json\nXRAY_API_ADDR=127.0.0.1:10085\n'
      printf 'DOMAIN=auto\nINFO_COLUMNS=""\nCURL_RETRY=2\nCURL_TIMEOUT=20\n'
    } > "$LR_CONF" 2>/dev/null || return 1
    chmod 600 "$LR_CONF" 2>/dev/null || true
  fi
  [ -r "$LR_CONF" ] || return 1
  [ -w "$LR_CONF" ] || return 1
  val=$(printf '%s' "$val" | tr -d '\n\r')
  tmp=$(mktemp)
  awk -v k="$key" -v v="$val" '
    BEGIN{ done=0; FS="="; OFS="=" }
    /^[A-Za-z_][A-Za-z0-9_]*=/ {
      key=$1
      if (key==k && !done) { $0=k"="v; done=1 }
    }
    { print }
    END{ if(!done) print k"="v }
  ' "$LR_CONF" > "$tmp"
  chmod --reference="$LR_CONF" "$tmp" 2>/dev/null || chmod 600 "$tmp"
  mv -f "$tmp" "$LR_CONF"
  # sinkronkan variabel di memori supaya pemanggil (menu/timer) langsung pakai nilai baru
  eval "$key=\$val"
}

# ── logging (token TIDAK pernah masuk log) ──────────────────
LR_LOG="${LR_LOG:-/var/log/login-report.log}"
lr_log(){
  local f="$LR_LOG" d
  d=$(dirname "$f")
  [ -d "$d" ] && [ -w "$d" ] || f="${TMPDIR:-/tmp}/login-report.log"
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$f" 2>/dev/null || true
}

# ── validasi ────────────────────────────────────────────────
lr_valid_interval(){ case "$1" in 5|10|15|30|60|180|360|720|1440) return 0 ;; *) return 1 ;; esac; }
lr_valid_hhmm(){ [[ "$1" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; }

# ── mono Telegram: escape HTML + bungkus <code> ─────────────
# Semua nilai dinamis WAJIB lewat sini supaya &, <, > tidak merusak parse_mode.
lr_esc(){
  local s="${1:-}"
  s=${s//&/&amp;}; s=${s//</&lt;}; s=${s//>/&gt;}
  printf '%s' "$s"
}
lr_code(){ printf '<code>%s</code>' "$(lr_esc "${1:-}")"; }

# ── mask token: tampilkan prefix, sisanya **** ──────────────
lr_mask_token(){
  local t="${1:-}"
  [ -z "$t" ] && { echo "-"; return; }
  case "$t" in
    *:*) printf '%s:%s****' "${t%%:*}" "$(printf '%s' "${t#*:}" | cut -c1-3)" ;;
    *)   printf '%s****' "$(printf '%s' "$t" | cut -c1-4)" ;;
  esac
}

lr_valid_chat_id(){ [[ "${1:-}" =~ ^-?[0-9]+$ ]]; }

# bersihkan input user sebelum disimpan (hanya karakter valid token bot Telegram)
lr_sanitize(){
  printf '%s' "${1:-}" | tr -d '\r\n\t ' | sed 's/[^0-9A-Za-z:_\-]//g'
}
__EMBED_EOF__
chmod 644 "$LR_DIR/lib/common.sh"

cat > "$LR_DIR/lib/collector.sh" <<'__EMBED_EOF__'
#!/bin/bash
# login-report — collector (READ-ONLY terhadap milik tunneling lama)
# Format access.log Xray: "<ts> from <client_ip>:<port> accepted tcp:<dst> [<inboundTag> >> <outbound>] email: <email>"
# shellcheck disable=SC2034,SC2154,SC2317,SC2312

# ── identitas VPS ───────────────────────────────────────────
lr_public_ip(){
  local ip c="/tmp/.lr_pubip" age
  if [ -r "$c" ]; then age=$(( $(date +%s) - $(stat -c %Y "$c" 2>/dev/null || echo 0) ))
    [ "$age" -lt 300 ] && { cat "$c"; return; }; fi
  ip=$(curl -4 -fsS --max-time 6 https://api.ipify.org 2>/dev/null)
  [ -z "$ip" ] && ip=$(curl -4 -fsS --max-time 6 https://ifconfig.me 2>/dev/null)
  [ -z "$ip" ] && ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}' | head -1)
  [ -z "$ip" ] && ip="unknown"
  echo "$ip" > "$c" 2>/dev/null || true
  echo "$ip"
}

lr_domain(){
  local d f
  if [ "${DOMAIN:-auto}" != "auto" ] && [ -n "${DOMAIN:-}" ]; then echo "$DOMAIN"; return; fi
  for f in /etc/mytunnel/config/domain.txt /etc/xray/domain.txt; do
    [ -r "$f" ] || continue
    d=$(head -1c40 "$f" 2>/dev/null | tr -d '[:space:]')
    [ -n "$d" ] && { echo "$d"; return; }
  done
  for f in /root/.acme.sh/*.conf /etc/letsencrypt/renewal/*.conf; do
    [ -r "$f" ] || continue
    d=$(grep -m1 -E "^(Le_Domain|domains.?=)" "$f" 2>/dev/null | cut -d"'" -f2 | head -1 | tr -d '[:space:]')
    [ -z "$d" ] && d=$(grep -m1 -E "^(Le_Domain|aliases)" "$f" 2>/dev/null | tr -d '" ' | cut -d= -f2 | tr ',' '\n' | grep -v '^$' | head -1)
    [ -n "$d" ] && { echo "$d"; return; }
  done
  for f in /etc/mytunnel/cert/fullchain.crt /etc/letsencrypt/live/*/fullchain.pem; do
    [ -r "$f" ] || continue
    d=$(openssl x509 -in "$f" -noout -subject 2>/dev/null | sed -n 's/.*CN *= *//p' | tr -d '[:space:]')
    [ -n "$d" ] && { echo "$d"; return; }
  done
  echo "unknown"
}

lr_isp_clean(){
  local v="${1:-}"
  v="${v#"${v%%[![:space:]]*}"}"
  if [[ "$v" =~ ^AS[0-9]+[[:space:]]+ ]]; then v="${v#${BASH_REMATCH[0]}}"; fi
  printf '%s' "$v"
}
lr_isp(){
  local ip="$1" c age out
  c="/tmp/.lr_isp_$ip"
  if [ -r "$c" ]; then age=$(( $(date +%s) - $(stat -c %Y "$c" 2>/dev/null || echo 0) ))
    if [ "$age" -lt 21600 ]; then out=$(cat "$c"); lr_isp_clean "$out"; return; fi; fi
  out=$(curl -4 -fsS --max-time 8 "http://ip-api.com/json/$ip?fields=isp,org,as" 2>/dev/null \
        | jq -r '.isp // .org // .as // empty' 2>/dev/null | head -1)
  [ -z "$out" ] && out="unknown"
  out=$(lr_isp_clean "$out")
  printf '%s' "$out" > "$c" 2>/dev/null || true
  echo "$out"
}

# ── SSH / Dropbear ──────────────────────────────────────────
# Hitung SESI (bukan proses): sshd "sshd: <user> [priv]" = 1 sesi (parent root),
# anak "sshd: <user>" (EUID=<user>) = 1 sesi juga. Dropbear: 1 proses = 1 sesi.
# Keluaran baris: "<user> <sesi>"
lr_ssh_rows(){
  # Sesi SSH aktif per user. Dropbear 2019 di build ini TIDAK turun hak ke user
  # (semua proses anak tetap root), jadi kolom user ps TIDAK bisa dipakai.
  # Pendekatan: PID proses anak dropbear (PPID != 1) dipetakan ke username
  # lewat log auth "dropbear[<pid>]: Password auth succeeded for '<user>'".
  # Sesi sshd (OpenSSH) tetap dibaca dari nama user di args.
  ps -eo pid,ppid,user,args --no-headers 2>/dev/null | awk -v db="/etc/mytunnel/db/ssh.txt" -v authlog="/var/log/auth.log" '
    BEGIN{
      while((getline line < db)>0){
        if(line=="" || line ~ /^#/) continue
        n=split(line, f, "|")
        st = (n>=5 ? f[n] : "")
        if(f[1]=="" || st !~ /active/) continue
        known[f[1]]=1
      }
      close(db)
    }
    /sshd: / {
      u=""; priv=0
      for(i=1;i<=NF;i++) if($i=="sshd:"){ u=$(i+1); if($(i+2)=="[priv]") priv=1; break }
      if(!priv && u!="" && u!="root" && u!~/^\/usr\/sbin\/sshd$/ && (u in known)) cnt[u]++
      next
    }
    $0 ~ /dropbear/ {
      if($2==1) next                      # proses induk (listener), bukan sesi
      pid[$1]=1
      next
    }
    END{
      # petakan PID sesi -> username dari log auth terbaru
      if(authlog != ""){
        while((getline line < authlog)>0){
          if(line !~ /dropbear\[/) continue
          if(line !~ /Password auth succeeded/) continue
          pid_s=""; user_s=""
          if(match(line, /dropbear\[[0-9]+\]/)) pid_s=substr(line, RSTART+9, RLENGTH-10)
          q=sprintf("%c",39)
          if(match(line, "Password auth succeeded for " q "[^" q "]+" q)){
            user_s=substr(line, RSTART+29, RLENGTH-30)
          }
          if(pid_s=="" || user_s=="") continue
          if(user_s in known) owner[pid_s]=user_s
        }
        close(authlog)
      }
      for(p in pid) if(p in owner) cnt[owner[p]]++
      for(u in cnt) print u, cnt[u]
    }
  ' | sort -k1,1
}

# Blok SSH. KOSONG bila tak ada user aktif -> pemanggil tidak mengirim protokol ini.
lr_ssh_block(){
  local rows u c body="" total=0
  rows=$(lr_ssh_rows)
  [ -z "$rows" ] && return 0
  while read -r u c; do
    [ -z "$u" ] && continue
    [[ "$c" =~ ^[0-9]+$ ]] || c=0
    body+="$(lr_esc "$u") ${c} PID"$'\n'
    total=$((total + 1))
  done <<< "$rows"
  printf '<blockquote><b>Users Login SSH/Dropbear</b></blockquote>\n%s\n\n<b>Total : %d</b>' \
    "${body%$'\n'}" "$total"
}

# ── Xray: user per protokol dari config.json (READ-ONLY) ────
# keluarkan: "<PROTO>|<email>|<tag>|<id>"
lr_xray_config_rows(){
  [ -r "$XRAY_CONFIG" ] || return 0
  jq -r '
    .inbounds[]?
    | select(.settings.clients != null)
    | . as $ib
    | ($ib.protocol // "" | ascii_upcase) as $proto
    | $ib.settings.clients[]
    | select(.email != null and .email != "")
    | "\($proto)|\(.email)|\($ib.tag)|\(.id // "-")"
  ' "$XRAY_CONFIG" 2>/dev/null
}

# ── Xray: log dalam window N menit ──────────────────────────
# keluarkan baris normal: "<ts> <client_ip> <proto> <email> <tag>"
lr_xray_log_rows(){
  local minutes="${1:-15}" root="${XRAY_ACCESS_LOG}"
  [ -r "$root" ] || return 0
  # cutoff sebagai STRING "YYYY/MM/DD HH:MM:SS"; format log fixed-width sehingga
  # perbandingan leksikal = perbandingan waktu. Tidak butuh mktime (mawk-safe)
  # dan tidak fork `date` per baris.
  local cutstr
  cutstr=$(date -d "@$(( $(date +%s) - minutes*60 ))" '+%Y/%m/%d %H:%M:%S')

  # hanya EKOR log dibaca (file besar tidak boleh dimuat seluruhnya)
  { tail -c 1048576 "$root" 2>/dev/null; [ -r "${root}.1" ] && tail -c 262144 "${root}.1" 2>/dev/null; } | awk -v cut="$cutstr" '
    /accepted/ && /email:/ {
      if (($1 " " $2) < cut) next
      src="?"; for(i=1;i<=NF;i++){ if($i=="from"){ src=$(i+1); break } }
      gsub(/^\[/, "", src); sub(/\]:[0-9]+$/, "", src)
      if (src ~ /:/) sub(/:[0-9]+$/, "", src); else sub(/:.*/, "", src)
      ip=src
      email=""; for(i=1;i<=NF;i++){ if($i=="email:"){ email=$(i+1); break } }
      tag="?"; for(i=1;i<=NF;i++){ if($i ~ /^\[/) { tag=$i; gsub(/^\[|\]$/,"",tag); sub(/ *>>.*/,"",tag); break } }
      split(tag,t,"-"); p=t[1]
      if (p=="vmess") proto="VMESS"; else if (p=="vless") proto="VLESS"; else if (p=="trojan") proto="TROJAN"; else proto="?"
      print ip, proto, email, tag
    }'
}

# ── Xray: Stats API (per-inbound, karena stats per-user ─────
# Butuh policy.system.statsInboundUplink/Downlink = true (cek, jangan ubah)
lr_xray_stats_ready(){
  command -v xray >/dev/null 2>&1 || return 1
  command -v jq  >/dev/null 2>&1 || return 1
  [ -r "$XRAY_CONFIG" ] || return 1
  local up
  up=$(jq -r '.policy.system.statsInboundUplink // false' "$XRAY_CONFIG" 2>/dev/null)
  [ "$up" = "true" ] || return 1
  return 0
}

# ── IP online per user: Stats API dulu, fallback ekor access.log ────────────
# Butuh policy.levels."0".statsUserOnline=true + inbound dokodemo-door tag "api".
# Di belakang nginx (inbound Xray listen 127.0.0.1) Xray membuang loopback dari
# OnlineMap -> API kosong dan fallback log yang dipakai; log tetap memuat IP asli
# klien dari header X-Forwarded-For yang dipasang nginx.
LR_ONLINE_WINDOW="${LR_ONLINE_WINDOW:-90}"
LR_ONLINE_TAIL_BYTES="${LR_ONLINE_TAIL_BYTES:-262144}"
lr_online_py(){
  local f
  for f in "${LR_BASE:-/opt/login-report}/lib/online_ips.py" /etc/mytunnel/lib/online_ips.py; do
    [ -r "$f" ] && { printf '%s' "$f"; return 0; }
  done
  return 1
}
lr_online_cnt(){    # $1 = email penuh Xray, mis. "sunek-vless@tunnel"
  local em="${1:-}" py ips
  [ -n "$em" ] || { echo 0; return; }
  py=$(lr_online_py) || { echo 0; return; }
  command -v python3 >/dev/null 2>&1 || { echo 0; return; }
  ips=$(timeout 6 xray api statsonlineiplist -s "$XRAY_API_ADDR" -email "$em" 2>/dev/null \
        | python3 "$py" api --window "${LR_ONLINE_WINDOW:-90}" 2>/dev/null)
  [ -n "$ips" ] || ips=$(python3 "$py" log --log "$XRAY_ACCESS_LOG" --window "$LR_ONLINE_WINDOW" \
        --tail-bytes "$LR_ONLINE_TAIL_BYTES" --email "$em" 2>/dev/null)
  printf '%s\n' "$ips" | awk 'NF' | sort -u | wc -l | tr -d ' '
}

lr_stat_bytes(){
  local name="$1" bin out
  bin=$(command -v xray)
  out=$(timeout 8 "$bin" api statsquery --server="$XRAY_API_ADDR" -pattern="inbound>>>$name" 2>/dev/null \
        | jq -r --arg k "inbound>>>$name" '.stat[]? | select(.name==$k) | .value // empty' 2>/dev/null | head -1)
  echo "${out:-0}"
}

# total bytes (rx+tx) sebuah inbound tag
lr_inbound_bytes(){
  local tag="$1" rx tx
  rx=$(lr_stat_bytes "$tag>>>traffic>>>downlink")
  tx=$(lr_stat_bytes "$tag>>>traffic>>>uplink")
  echo $(( ${rx:-0} + ${tx:-0} ))
}

lr_fmt_gb(){
  awk -v b="${1:-0}" 'BEGIN{ if(b<=0){print "-"; exit} printf "%.2f", b/1073741824 }'
}
# usage bulat integer gaya bot lama: 30GB
# format ringkas untuk laporan: 0 -> "0GB", <1GB -> "512MB", sisanya "1.24GB"
lr_fmt_gb_short(){
  awk -v b="${1:-0}" 'BEGIN{
    if (b+0 <= 0) { print "0GB"; exit }
    if (b < 1073741824) { printf "%.0fMB\n", b/1048576; exit }
    printf "%.0fGB\n", b/1073741824
  }'
}
lr_fmt_gb_int(){
  awk -v b="${1:-0}" 'BEGIN{ if(b<=0){print "0"; exit} printf "%d", (b/1073741824)+0.5 }'
}

# ── db mytunnel (READ-ONLY): user|id|expiry|limit_ip|quota|used_bytes|status
# db memakai nama bebas ("sunek"); email Xray = "<nama>-<proto>@tunnel" → normalkan suffix
lr_db_file(){ printf '/etc/mytunnel/db/%s.txt' "$(printf '%s' "${1,,}")"; }
lr_db_norm_user(){
  # buang "-vless/-trojan/-vmess" dan "@domain" supaya cocok dengan key db
  local u="${1%%@*}"
  printf '%s' "$u" | sed -E 's/-?(vmess|vless|trojan)$//'
}
lr_db_used_bytes(){
  local f v u; f=$(lr_db_file "$1"); [ -r "$f" ] || { echo 0; return; }
  u=$(lr_db_norm_user "$2")
  v=$(awk -F'|' -v u="$u" '$1==u{print $6}' "$f" 2>/dev/null | head -1 | tr -dc '0-9')
  case "$v" in "") echo 0;; *) echo "$v";; esac
}
lr_db_quota(){
  local f v u; f=$(lr_db_file "$1"); [ -r "$f" ] || { echo "-"; return; }
  u=$(lr_db_norm_user "$2")
  v=$(awk -F'|' -v u="$u" '$1==u{print $5}' "$f" 2>/dev/null | head -1 | tr -dc '0-9')
  case "$v" in ""|0) echo "Unlimited";; *) echo "${v}GB";; esac
}
lr_db_limit_ip(){
  local f v u; f=$(lr_db_file "$1"); [ -r "$f" ] || { echo "-"; return; }
  u=$(lr_db_norm_user "$2")
  v=$(awk -F'|' -v u="$u" '$1==u{print $4}' "$f" 2>/dev/null | head -1 | tr -dc '0-9')
  case "$v" in ""|0) echo "-";; *) echo "$v";; esac
}

# ── expired users ────────────────────────────────────────────
# keluarkan baris: "user | YYYY-MM-DD" (hanya yang expired / non-active)
lr_expired_list(){
  local proto="$1" f line u exp st now
  f=$(lr_db_file "$proto")
  [ -r "$f" ] || return 0
  now=$(date +%s)
  # Format DB beda per protokol (ssh 5 kolom, xray 7 kolom) -> status = kolom
  # TERAKHIR, exp = kolom ke-3. Baris berstatus "active" tidak pernah expired.
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    u=${line%%|*}
    [ -z "$u" ] && continue
    st=${line##*|}
    [ "$st" = "active" ] && continue
    exp=$(printf '%s' "$line" | cut -d'|' -f3)
    [ -z "$exp" ] && continue
    # YYYY-MM-DD berlaku sampai 23:59:59 hari itu (sama dengan autoexpire/menu)
    if [[ "$exp" =~ ^[0-9]{10}$ ]]; then
      [ "$exp" -gt "$now" ] && continue
    elif [[ "$exp" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
      [ "$(date -d "$exp 23:59:59" +%s 2>/dev/null || echo 0)" -gt "$now" ] && continue
    fi
    printf '%s | %s\n' "$u" "$exp"
  done < "$f" 2>/dev/null | sort -f
}

# Blok expired. KOSONG bila tak ada yang expired -> protokol tidak dikirim.
lr_expired_block(){
  local proto="$1" rows line body="" total=0
  rows=$(lr_expired_list "$proto")
  [ -z "$rows" ] && return 0
  while read -r line; do
    [ -z "$line" ] && continue
    body+="$(lr_esc "$line")"$'\n'
    total=$((total+1))
  done <<< "$rows"
  printf '<blockquote><b>Account Expired %s</b></blockquote>\n%s\n\n<b>Total : %d</b>' \
    "$proto" "${body%$'\n'}" "$total"
}

# ── Xray: blok per protokol ─────────────────────────────────
# keluarkan <pre> blok untuk satu protokol (VMESS|VLESS|TROJAN)
lr_xray_block(){
  local proto="$1"
  local total=0 body email tag idx active_ips line sorted out_html="" used_b port
  local logrows
  logrows=$(lr_xray_log_rows "$XRAY_LOG_MINUTES")

  # daftar user & tag dari config Xray (dipakai untuk memetakan email → tag inbound)
  local -A cfg=()
  while IFS='|' read -r p e t i; do
    [ "$p" = "$proto" ] && [ -n "$e" ] && cfg["$e"]="$t|$i"
  done < <(lr_xray_config_rows)

  # gabung email dari log — HANYA user yang aktif dalam window (sesuai spesifikasi:
  # "hanya tampilkan user yang aktif saat ini") DAN terdaftar di db mytunnel
  local -A all=() tagof=() fullof=()
  local e pfx udb
  pfx="/etc/mytunnel/db/${proto,,}.txt"
  udb=$(awk -F'|' '!/^#/ && NF>=7 && $7 ~ /active/ {print $1}' "$pfx" 2>/dev/null | sort -u)
  local -A known=()
  while read -r k; do [ -n "$k" ] && known["$k"]=1; done <<< "$udb"

  while read -r ip p em t; do
    [ "$p" = "$proto" ] || continue
    e="${em%%@*}"                  # buang domain @tunnel
    [ -z "$e" ] && continue
    # cocokkan ke db: "sunek-vless" atau "sunek"
    [ -z "${known[$e]+x}" ] && [ -z "${known[$(lr_db_norm_user "$e")]+x}" ] && continue
    [ -z "${all[$e]+x}" ] && { all[$e]=1; tagof[$e]="${t:-?}|-"; fullof[$e]="$em"; }
  done <<< "$logrows"

  # ── IP online: Stats API dulu, fallback ekor access.log (lihat lr_online_cnt) ──
  # dulu dihitung dari uniqip[] hasil logrows; sekarang per user lewat API/log
  # supaya IPv6 /64 + v4-mapped + Cloudflare ikut ternormalisasi.

  # urut abjad
  sorted=$(printf '%s\n' "${!all[@]}" | sort -f)
  # TIDAK ada user aktif pada protokol ini -> blok kosong, protokol tak dikirim
  [ -z "$sorted" ] && return 0
  while read -r e; do
    [ -z "$e" ] && continue
    IFS='|' read -r tag idx <<< "${tagof[$e]:-?|-}"
    # tampil: nama saja (buang "-vless/-trojan/-vmess" dan "@domain")
    local disp name usage ips
    disp=$(printf '%s' "$e" | cut -d@ -f1 | sed -E 's/-?(vmess|vless|trojan)$//')
    name="$disp"
    # kolom 6 db = BYTE mentah, bukan GB -> konversi (0 tetap "0GB")
    used_b=$(lr_db_used_bytes "$proto" "$e")
    usage="$(lr_fmt_gb_short "$used_b")"
    # IP online: Stats API (statsonlineiplist) dulu, fallback ekor access.log
    ips=$(lr_online_cnt "${fullof[$e]:-$e}")
    [ "${ips:-0}" -eq 0 ] && ips=1
    # satu baris: "<nama> <pakai> <n>IP | <port inbound>"
    port=$(lr_inbound_port "${tag:-}"); [ -n "$port" ] && [ "$port" != "null" ] || port=443
    body+="$(lr_esc "$disp") ${usage} ${ips}IP | ${port}"$'\n'
    total=$((total+1))
  done <<< "$sorted"
  printf '<blockquote><b>Users Login %s</b></blockquote>\n%s\n\n<b>Total : %d</b>' \
    "$proto" "${body%$'\n'}" "$total"
}

# kolom info opsional: port | id | quota
lr_extra_info(){
  local tag="$1" email="$2" parts=() p IFS=','
  [ -z "${INFO_COLUMNS:-}" ] && return 0
  for p in $INFO_COLUMNS; do
    p=$(echo "$p" | tr -d ' ')
    case "$p" in
      port) parts+=("port $(lr_inbound_port "$tag")") ;;
      id)   parts+=("$(lr_user_id "$email")") ;;
      quota) parts+=("kuota $(lr_user_quota "$email")") ;;
    esac
  done
  [ "${#parts[@]}" -gt 0 ] && echo "${parts[*]}"
}

lr_inbound_port(){
  jq -r --arg t "$1" '.inbounds[]? | select(.tag==$t) | .port // "-"' "$XRAY_CONFIG" 2>/dev/null | head -1
}
lr_user_id(){
  jq -r --arg e "$1" '.inbounds[]? | select(.settings.clients) | .settings.clients[] | select(.email==$e) | .id // "-"' \
    "$XRAY_CONFIG" 2>/dev/null | head -1
}
lr_user_quota(){
  local e="$1" f v
  for f in /etc/mytunnel/db/quota.db /etc/mytunnel/db/xray_quota.db /etc/mytunnel/xray/quota.txt; do
    [ -r "$f" ] || continue
    v=$(grep -m1 -F "$e" "$f" 2>/dev/null | awk -F'[:=]' '{print $2}' | tr -d ' ')
    [ -n "$v" ] && { echo "$v"; return; }
  done
  echo "-"
}
__EMBED_EOF__
chmod 644 "$LR_DIR/lib/collector.sh"

cat > "$LR_DIR/lib/core.sh" <<'__EMBED_EOF__'
#!/bin/bash
# login-report — core: kirim laporan ke Telegram + kelola schedule
# Dipanggil oleh: lreport (menu), login-report.service (systemd)
# shellcheck disable=SC2034,SC2154,SC1091
set -uo pipefail

LR_BASE="${LR_BASE:-/opt/login-report}"
. "$LR_BASE/lib/common.sh"
. "$LR_BASE/lib/collector.sh"

# ── kirim ke Telegram (retry 2x, HTML, split >4000 char) ────
lr_tg_send(){
  local chat="$1" msg="$2" resp code desc i
  [ -z "${BOT_TOKEN:-}" ] && { lr_log "gagal: BOT_TOKEN kosong"; return 3; }
  [ -z "$chat" ] && { lr_log "gagal: CHAT_ID kosong"; return 3; }

  local i=0
  while [ "$i" -le "${CURL_RETRY:-2}" ]; do
    resp=$(curl -4 -sS --max-time "${CURL_TIMEOUT:-20}" \
      "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" \
      -d "chat_id=${chat}" \
      --data-urlencode "text=${msg}" \
      -d "parse_mode=HTML" \
      -d "disable_web_page_preview=true" 2>/dev/null || true)
    code=$(printf '%s' "$resp" | jq -r '.ok // false' 2>/dev/null)
    if [ "$code" = "true" ]; then return 0; fi
    desc=$(printf '%s' "$resp" | jq -r '.description // empty' 2>/dev/null)
    [ -n "$desc" ] && lr_log "telegram error: $desc"
    i=$((i+1)); sleep 1
  done
  lr_log "gagal kirim setelah $((CURL_RETRY+1)) percobaan (chat=$chat)"
  return 1
}

# kirim laporan: satu pesan per protokol
lr_send_report(){
  local chat="${CHAT_ID:-}"
  [ -z "$chat" ] && { lr_warn "CHAT_ID belum diatur"; return 2; }

  local -a msgs=()
  lr_build_messages msgs
  [ "${#msgs[@]}" -eq 0 ] && { lr_log "tidak ada user online (tidak ada blok aktif)"; return 4; }

  # bila satu pesan terlalu panjang, pecah lagi di batas <pre>
  local parts=() cur="" chunk m
  for m in "${msgs[@]}"; do
    if [ "${#m}" -le 3900 ]; then parts+=("$m"); continue; fi
    cur=""
    while IFS= read -r chunk; do
      [ -z "$chunk" ] && continue
      if [ $(( ${#cur} + ${#chunk} + 1 )) -gt 3800 ]; then
        parts+=("$cur"); cur="$chunk"$'\n'
      else
        cur+="$chunk"$'\n'
      fi
    done < <(lr_split_pre "$m")
    cur="${cur%$'\n'}"; [ -n "$cur" ] && parts+=("$cur")
  done

  local n=0 failed=0 sent=0 w
  for w in "${parts[@]}"; do
    n=$((n+1))
    if lr_tg_send "$chat" "$w"; then sent=$((sent+1))
    else failed=1; fi
    # jeda antar pesan supaya tidak kena rate limit Telegram
    [ "$n" -lt "${#parts[@]}" ] && sleep "${SEND_DELAY:-1.5}"
  done
  if [ "$failed" -eq 1 ]; then
    lr_log "laporan GAGAL terkirim ($sent/$n pesan, chat $chat) — lihat error di atas"
    return 1
  fi
  lr_log "laporan terkirim ($n pesan, chat $chat)"
  return 0
}

# pesan uji: format sama dengan laporan asli tapi pakai data contoh.
# Dipakai menu 5 saat belum ada user online supaya token/chat/format tetap teruji.
lr_send_test(){
  local chat="${CHAT_ID:-}" dom isp msg hdr ip
  [ -z "${BOT_TOKEN:-}" ] && { lr_log "gagal: BOT_TOKEN kosong"; return 3; }
  [ -z "$chat" ] && { lr_log "gagal: CHAT_ID kosong"; return 3; }
  ip=$(lr_public_ip); dom=$(lr_domain); isp=$(lr_isp "$ip")
  hdr=$(lr_code "$(printf 'DOMAIN : %s\nISP    : %s' "$dom" "$isp")")
  msg="$hdr"$'\n<i>pesan uji — data contoh</i>\n\n'
  msg+="<blockquote><b>Users Login SSH/Dropbear</b></blockquote>"$'\n'
  msg+="contoh1 1 PID"$'\n'"contoh2 2 PID"$'\n\n'
  msg+="<b>Total : 2</b>"$'\n\n'
  msg+="<blockquote><b>Users Login VMESS</b></blockquote>"$'\n'
  msg+="contoh1 54GB 1IP | 443"$'\n'"contoh2 12GB 1IP | 443"$'\n\n'
  msg+="<b>Total : 2</b>"
  lr_tg_send "$chat" "$msg" && lr_log "pesan uji terkirim (chat $chat)"
}

# pecah html jadi potongan per baris utuh (tidak memotong di tengah <code>)
lr_split_pre(){ awk 'NF{ print }'; }

# ── susun laporan ─────────────────────────────────────────
# Output: satu PESAN per protokol (SSH|VMESS|VLESS|TROJAN), setiap pesan = header + 1 blok.
# Header identitas hanya di pesan pertama.
# Kegunaan: lr_build_messages mengisi array MMGS[] (pass by name), dan
# lr_build_messages_print() mencetak semua pesan untuk CLI/preview.
lr_build_messages(){
  local ip dom isp header="" first=1 spec block out
  ip=$(lr_public_ip); dom=$(lr_domain); isp=$(lr_isp "$ip")
  header=$(lr_code "$(printf 'DOMAIN : %s\nISP    : %s' "$dom" "$isp")")

  # $1 = nama array output
  local __out="${1:-LR_MSGS}"
  eval "$__out=()"

  local specs=()
  [ "${SEND_SSH:-on}"    = "on" ] && specs+=("SSH")
  [ "${SEND_VMESS:-on}"  = "on" ] && specs+=("VMESS")
  [ "${SEND_VLESS:-on}"  = "on" ] && specs+=("VLESS")
  [ "${SEND_TROJAN:-on}" = "on" ] && specs+=("TROJAN")

  for spec in "${specs[@]}"; do
    case "$spec" in
      SSH) block=$(lr_ssh_block) ;;
      *)   block=$(lr_xray_block "$spec") ;;
    esac
    [ -z "$block" ] && continue
    out="$header"$'\n'"$block"
    eval "$__out+=(\"\$out\")"
  done
}

lr_build_messages_print(){
  local -a _m=()
  lr_build_messages _m
  local i
  for i in "${!_m[@]}"; do
    echo "########## PESAN $((i+1)) ##########"
    printf '%s\n' "${_m[$i]}"
  done
}

# kompatibilitas: satu string (dipakai menu/preview)
lr_build_html(){
  local -a _m=()
  lr_build_messages _m
  # preview gabungan (menu); pemisah antar pesan
  local out="" i
  for i in "${!_m[@]}"; do out+="${_m[$i]}"$'\n'; done
  printf '%s' "${out%$'\n'}"
}

# ── susun laporan expired ──────────────────────────────────
lr_build_expired_messages(){
  local ip dom isp header="" first=1 spec block out
  ip=$(lr_public_ip); dom=$(lr_domain); isp=$(lr_isp "$ip")
  header=$(lr_code "$(printf 'DOMAIN : %s\nISP    : %s' "$dom" "$isp")")

  local __out="${1:-LR_MSGS}"
  eval "$__out=()"

  local specs=()
  [ "${SEND_SSH:-on}"    = "on" ] && specs+=("SSH")
  [ "${SEND_VMESS:-on}"  = "on" ] && specs+=("VMESS")
  [ "${SEND_VLESS:-on}"  = "on" ] && specs+=("VLESS")
  [ "${SEND_TROJAN:-on}" = "on" ] && specs+=("TROJAN")

  for spec in "${specs[@]}"; do
    block=$(lr_expired_block "$spec")
    [ -z "$block" ] && continue
    out="$header"$'\n'"$block"
    eval "$__out+=(\"\$out\")"
  done
}

lr_send_expired_report(){
  [ "${SEND_EXPIRED:-on}" != "on" ] && return 0
  local chat="${CHAT_ID:-}"
  [ -z "$chat" ] && { lr_warn "CHAT_ID belum diatur"; return 2; }

  local -a msgs=()
  lr_build_expired_messages msgs
  [ "${#msgs[@]}" -eq 0 ] && { lr_log "tidak ada user expired"; return 0; }

  local parts=() cur="" chunk m
  for m in "${msgs[@]}"; do
    if [ "${#m}" -le 3900 ]; then parts+=("$m"); continue; fi
    cur=""
    while IFS= read -r chunk; do
      [ -z "$chunk" ] && continue
      if [ $(( ${#cur} + ${#chunk} + 1 )) -gt 3800 ]; then
        parts+=("$cur"); cur="$chunk"$'\n'
      else
        cur+="$chunk"$'\n'
      fi
    done < <(lr_split_pre "$m")
    cur="${cur%$'\n'}"; [ -n "$cur" ] && parts+=("$cur")
  done

  local n=0 failed=0 sent=0 w
  for w in "${parts[@]}"; do
    n=$((n+1))
    if lr_tg_send "$chat" "$w"; then sent=$((sent+1))
    else failed=1; fi
    [ "$n" -lt "${#parts[@]}" ] && sleep "${SEND_DELAY:-1.5}"
  done
  if [ "$failed" -eq 1 ]; then
    lr_log "laporan expired GAGAL ($sent/$n pesan, chat $chat)"
    return 1
  fi
  lr_log "laporan expired terkirim ($n pesan, chat $chat)"
  return 0
}

# ── schedule systemd timer ──────────────────────────────────
lr_timer_apply(){
  # on-calendar based; dipanggil setiap INTERVAL_MIN/DAILY_AT berubah
  # Tulis unit lebih dulu supaya OnCalendar selalu sinkron walau laporan OFF
  local unit=/etc/systemd/system/login-report.timer oc="" m="${INTERVAL_MIN:-30}"
  if [ -n "${DAILY_AT:-}" ]; then
    oc="OnCalendar=*-*-* ${DAILY_AT}:00"
  elif [ "$m" -ge 1440 ] 2>/dev/null; then
    # 24 jam sekali → tengah malam, bukan *:00/1440 yang tak valid
    oc="OnCalendar=*-*-* 00:00:00"
  elif [ $((m % 60)) -eq 0 ] && [ $((24 % (m / 60))) -eq 0 ]; then
    # kolom menit hanya 0-59: "*:00/60" ke atas ditolak systemd -> pakai kolom jam
    oc="OnCalendar=*-*-* 00/$((m / 60)):00:00"
  elif [ $((60 % m)) -eq 0 ]; then
    oc="OnCalendar=*-*-* *:00/${m}:00"
  else
    # interval yang tidak membagi habis jam/hari (mis. 45, 90)
    oc="OnActiveSec=${m}min"$'\n'"OnUnitActiveSec=${m}min"
  fi
  cat > "$unit" <<EOF
[Unit]
Description=login-report schedule (auto-generated)
Documentation=man:systemd.timer(5)

[Timer]
${oc}
Persistent=true
AccuracySec=1min
Unit=login-report.service

[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload

  if [ "${ENABLED:-off}" != "on" ]; then
    systemctl stop    login-report.timer 2>/dev/null || true
    systemctl disable login-report.timer 2>/dev/null || true
    return 0
  fi
  systemctl enable  login-report.timer >/dev/null 2>&1 || true
  systemctl restart login-report.timer >/dev/null 2>&1 || true
  return 0
}

# ── entry point CLI (dipakai systemd service) ───────────────
main(){
  lr_load_conf || exit 1
  local rc=0
  lr_send_report || rc=$?
  # 4 = tidak ada user online: bukan kegagalan, laporan expired tetap dikirim
  case "$rc" in
    0|4) lr_send_expired_report || rc=1; [ "$rc" -eq 4 ] && rc=0 ;;
  esac
  [ "$rc" -eq 0 ] && exit 0
  lr_warn "pengiriman gagal — cek: lreport → 6 (status)"
  exit 1
}
# hanya jalan kalau dieksekusi langsung, bukan di-source (menu butuh fungsi ini)
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
# TIDAK pakai exit di sini — file ini sering di-source oleh menu & test
:
__EMBED_EOF__
chmod 755 "$LR_DIR/lib/core.sh"

cat > "$LR_DIR/config.conf" <<'__EMBED_EOF__'
# login-report — konfigurasi (600, root-only)
# Diisi/diubah lewat menu: lreport

# ─── Telegram ──────────────────────────────────────────────
BOT_TOKEN=""
CHAT_ID=""

# ─── Laporan ───────────────────────────────────────────────
# on/off — aktifkan pengiriman terjadwal
ENABLED=off
# 5 | 10 | 15 | 30 | 60 | 180 | 360 | 720 | 1440 (menit)
INTERVAL_MIN=30
# jam tertentu harian (format 24 jam, jam:menit) — kosongkan kalau pakai interval
DAILY_AT=""
# SSH | VMESS | VLESS | TROJAN (on/off masing-masing)
SEND_SSH=on
SEND_VMESS=on
SEND_VLESS=on
SEND_TROJAN=on
SEND_EXPIRED=on

# ─── Sumber data ───────────────────────────────────────────
# window log Xray (menit) untuk hitung user aktif
XRAY_LOG_MINUTES=15
# path — RELATIVE read-only, tidak pernah diubah tool ini
XRAY_ACCESS_LOG=/var/log/xray/access.log
XRAY_CONFIG=/usr/local/etc/xray/config.json
XRAY_API_ADDR=127.0.0.1:10085
# domain: auto | atau isi manual (misal my.domain.com)
DOMAIN=auto
# kolom info setelah "|" — comma separated dari: port,id,quota  (kosong = mati)
INFO_COLUMNS=""
# gpg/curl retry
CURL_RETRY=2
CURL_TIMEOUT=20
__EMBED_EOF__
chmod 600 "$LR_DIR/config.conf"

cat > "$LR_DIR/menu.sh" <<'__EMBED_EOF__'
#!/bin/bash
# login-report — menu "lreport"
# shellcheck disable=SC2034,SC2154,SC1091
set -uo pipefail
LR_BASE="${LR_BASE:-/opt/login-report}"
. "$LR_BASE/lib/common.sh"
. "$LR_BASE/lib/core.sh"

# jangan jalan sebagai service (menu butuh terminal)
if [ "${1:-}" = "--service" ]; then main; exit $?; fi

pause(){ echo; read -r -p "  Enter untuk lanjut..." _ || true; }

# ── tampilan status ringkas ─────────────────────────────────
lr_show_status(){
  lr_load_conf
  local timer_enabled
  timer_enabled=$(systemctl is-enabled login-report.timer 2>/dev/null || echo disabled)
  printf '  Status          : %s\n' "$([ "${ENABLED:-off}" = on ] && echo "${G}ON${N}" || echo "${Y}OFF${N}")"
  printf '  Timer enabled   : %s\n' "$timer_enabled"
  if [ -n "${DAILY_AT:-}" ]; then printf '  Jadwal berikut  : harian %s\n' "$DAILY_AT"
  else printf '  Jadwal berikut  : tiap %s menit\n' "${INTERVAL_MIN:-30}"; fi
  printf '  Interval        : %s menit%s\n' "${INTERVAL_MIN:-30}" \
    "$([ "${INTERVAL_MIN:-30}" -ge 1440 ] 2>/dev/null && echo ' (harian 00:00)')"
  [ -n "${DAILY_AT:-}" ] && printf '  Jam harian      : %s\n' "$DAILY_AT"
  printf '  Token           : %s\n' "$(lr_mask_token "${BOT_TOKEN:-}")"
  printf '  Chat ID         : %s\n' "${CHAT_ID:--}"
  printf '  Protokol        : SSH=%s VMESS=%s VLESS=%s TROJAN=%s\n' \
    "${SEND_SSH:-on}" "${SEND_VMESS:-on}" "${SEND_VLESS:-on}" "${SEND_TROJAN:-on}"
  printf '  Notif expired   : %s\n' "$([ "${SEND_EXPIRED:-on}" = on ] && echo "${G}ON${N}" || echo "${Y}OFF${N}")"
  printf '  Window log      : %s menit\n' "${XRAY_LOG_MINUTES:-15}"
  printf '  Stats API       : %s\n' "$(lr_xray_stats_ready && echo 'READY (per-inbound)' || echo "${Y}TIDAK — per-user butuh loglevel detail${N}")"
  printf '  Log file        : %s\n' "$LR_LOG"
}

# ── menu utama ──────────────────────────────────────────────
while true; do
  clear 2>/dev/null || true
  printf '%s\n' "+--------------------------------------------------+"
  printf '%s\n' "|   LOGIN REPORT v$LR_VERSION   by SUNEK VPN   |"
  printf '%s\n' "+--------------------------------------------------+"
  echo
  lr_show_status
  echo
  printf '%s\n' "  1) Set Bot Token & Chat ID"
  printf '%s\n' "  2) Atur interval / jam laporan"
  printf '%s\n' "  3) Aktifkan / matikan laporan"
  printf '%s\n' "  4) Pilih protokol yang dikirim"
  printf '%s\n' "  5) Kirim laporan test sekarang"
  printf '%s\n' "  6) Lihat status detail"
  printf '%s\n' "  7) Uninstall"
  printf '%s\n' "  8) Atur notifikasi expired"
  printf '%s\n' "  9) Atur notifikasi multi login"
  printf '%s\n' " 10) Test notifikasi (expired + multi login)"
  printf '%s\n' "  0) Keluar"
  echo
  printf '  Pilih: '
  read -r c || exit 0
  case "$c" in
    1) # ── token & chat ────────────────────────────────────
      lr_load_conf
      echo
      echo "  Masukkan Bot Token dari @BotFather"
      printf '  Token (kosongkan utk batal): '; read -r t
      [ -z "$t" ] && continue
      t=$(lr_sanitize "$t")
      lr_set_conf BOT_TOKEN "$t"; lr_log "BOT_TOKEN diperbarui (redacted)"
      printf '  Chat ID (mis. 1732345678): '; read -r cid
      cid=$(echo "$cid" | tr -d ' ')
      if lr_valid_chat_id "$cid"; then
        lr_set_conf CHAT_ID "$cid"; lr_log "CHAT_ID diperbarui"
      else lr_warn "Chat ID tidak valid"; fi
      # verifikasi token
      tok_ok=$(curl -4 -sS --max-time 10 "https://api.telegram.org/bot${t}/getMe" 2>/dev/null | jq -r '.ok // false' 2>/dev/null)
      [ "$tok_ok" = "true" ] && lr_ok "Token valid" || lr_warn "Token tidak diverifikasi (cek jaringan/token)"
      ;;
    2) # ── interval ────────────────────────────────────────
      lr_load_conf; echo
      printf '%s\n' "  1) 5 menit     2) 10 menit    3) 15 menit   4) 30 menit"
      printf '%s\n' "  5) 1 jam      6) 3 jam       7) 6 jam       8) 12 jam"
      printf '%s\n' "  9) 24 jam    10) jam tertentu harian  11) manual (menit)"
      printf '  Pilih: '; read -r k
      case "$k" in
        1) m=5;;   2) m=10;;  3) m=15;;  4) m=30;;
        5) m=60;;  6) m=180;; 7) m=360;; 8) m=720;;
        9) m=1440;;
        10) printf '  Jam (HH:MM, 24 jam): '; read -r h
            if lr_valid_hhmm "$h"; then
              lr_set_conf DAILY_AT "$h"; lr_set_conf INTERVAL_MIN "${INTERVAL_MIN:-30}"
              lr_timer_apply; lr_ok "Jadwal harian $h diterapkan"; pause; continue
            else lr_warn "Format jam salah"; pause; continue; fi ;;
        11) printf '  Menit (1-1440): '; read -r m
            if ! [[ "$m" =~ ^[0-9]+$ ]] || [ "$m" -lt 1 ] || [ "$m" -gt 1440 ]; then
              lr_warn "Interval tidak valid (harus 1-1440 menit)"; pause; continue
            fi ;;
        *) continue ;;
      esac
      [ "$m" = "1440" ] && m=1440
      lr_set_conf INTERVAL_MIN "$m"; lr_set_conf DAILY_AT ""
      lr_timer_apply; lr_ok "Interval ${m} menit diterapkan"; pause ;;
    3) # ── on/off ──────────────────────────────────────────
      lr_load_conf
      if [ "${ENABLED:-off}" = "on" ]; then
        lr_set_conf ENABLED off; lr_timer_apply; lr_ok "Laporan dimatikan"
      else
        if [ -z "${BOT_TOKEN:-}" ] || [ -z "${CHAT_ID:-}" ]; then
          lr_warn "Token/Chat belum lengkap"; pause; continue
        fi
        lr_set_conf ENABLED on; lr_timer_apply; lr_ok "Laporan diaktifkan"
      fi
      pause ;;
    4) # ── protokol ────────────────────────────────────────
      lr_load_conf; echo
      printf '%s\n' "  Toggle masing-masing dengan y/n:"
      for p in SSH VMESS VLESS TROJAN; do
        var="SEND_$p"; cur="${!var:-on}"
        printf '  %s [%s] (y/n): ' "$p" "$cur"; read -r a
        case "$a" in y|Y) lr_set_conf "$var" on;; n|N) lr_set_conf "$var" off;; esac
      done
      lr_ok "Protokol diperbarui"; pause ;;
    5) # ── test kirim ──────────────────────────────────────
      lr_load_conf
      if [ -z "${BOT_TOKEN:-}" ] || [ -z "${CHAT_ID:-}" ]; then
        lr_warn "Token/Chat belum lengkap (menu 1)"; pause; continue
      fi
      echo "  Kirim test ke chat ${CHAT_ID} ..."
      if lr_send_report; then
        lr_ok "Terkirim — cek Telegram"
      elif [ "$?" = "4" ]; then
        echo "  Tidak ada user online — kirim pesan uji (data contoh) ..."
        if lr_send_test; then lr_ok "Pesan uji terkirim — cek Telegram"
        else lr_warn "Gagal kirim pesan uji (cek log: $LR_LOG)"; fi
      else
        lr_warn "Gagal kirim (cek log: $LR_LOG)"
      fi
      if [ "${SEND_EXPIRED:-on}" = "on" ]; then
        echo "  Kirim test expired ..."
        if lr_send_expired_report; then lr_ok "Expired terkirim — cek Telegram"
        else lr_warn "Gagal kirim expired (cek log: $LR_LOG)"; fi
      fi
      pause ;;
    6) # ── status detail ───────────────────────────────────
      lr_load_conf; echo; lr_show_status; echo
      [ -s "$LR_LOG" ] && { echo "  20 baris log terakhir:"; tail -20 "$LR_LOG" | sed "s/\(BOT_TOKEN[^ ]*\).*/\1**REDACTED**/;s/\(bot[0-9]*:\)[A-Za-z0-9_-]*/\1REDACTED/g;s/[0-9]\{9,\}:[A-Za-z0-9_-]\{30,\}/TOKEN_REDACTED/g; s/^/    /"; }
      echo
      pause ;;
    7) # ── uninstall ───────────────────────────────────────
      echo; lr_warn "Ini akan menghapus SELURUH milik login-report"
      printf '  Ketik "uninstall" untuk lanjut: '; read -r u
      if [ "$u" = "uninstall" ]; then
        systemctl stop login-report.timer 2>/dev/null || true
        systemctl disable login-report.timer 2>/dev/null || true
        systemctl stop login-report.service 2>/dev/null || true
        systemctl disable login-report.service 2>/dev/null || true
        systemctl daemon-reload
        rm -f /etc/systemd/system/login-report.service /etc/systemd/system/login-report.timer
        rm -f /usr/local/bin/lreport
        rm -rf /opt/login-report /etc/login-report
        rm -f /var/log/login-report.log
        lr_ok "Uninstall selesai — tunneling lama tidak disentuh"
        exit 0
      else lr_warn "Dibatalkan"; fi
      pause ;;
    8) # ── notifikasi expired ───────────────────────────────
      lr_load_conf; echo
      printf '  Notifikasi expired user [%s] (y/n): ' "$([ "${SEND_EXPIRED:-on}" = on ] && echo ON || echo OFF)"
      read -r a
      case "$a" in
        y|Y) lr_set_conf SEND_EXPIRED on;  . /etc/mytunnel/lib/notify.sh 2>/dev/null; declare -f ntf_toggle >/dev/null 2>&1 && [ "$(sed -n 's/^NOTIFY_EXPIRED=//p' /etc/mytunnel/config/notify.conf 2>/dev/null)" != on ] && ntf_toggle expired >/dev/null; lr_ok "Notifikasi expired: ON" ;;
        n|N) lr_set_conf SEND_EXPIRED off; . /etc/mytunnel/lib/notify.sh 2>/dev/null; declare -f ntf_toggle >/dev/null 2>&1 && [ "$(sed -n 's/^NOTIFY_EXPIRED=//p' /etc/mytunnel/config/notify.conf 2>/dev/null)" != off ] && ntf_toggle expired >/dev/null; lr_ok "Notifikasi expired: OFF" ;;
        *) lr_warn "Dibatalkan" ;;
      esac
      pause ;;
    9) # ── notifikasi multi login ───────────────────────────
      echo
      if [ -r /etc/mytunnel/lib/notify.sh ]; then
        . /etc/mytunnel/lib/notify.sh
        cur=$(sed -n 's/^NOTIFY_MULTILOGIN=//p' /etc/mytunnel/config/notify.conf 2>/dev/null | head -1); [ -n "$cur" ] || cur=on
        printf '  Notifikasi multi login [%s] (y/n): ' "$(echo "$cur" | tr a-z A-Z)"
        read -r a
        case "$a" in
          y|Y|n|N) ntf_toggle multilogin >/dev/null; lr_ok "Notifikasi multi login: $(sed -n 's/^NOTIFY_MULTILOGIN=//p' /etc/mytunnel/config/notify.conf | head -1 | tr a-z A-Z)" ;;
          *) lr_warn "Dibatalkan" ;;
        esac
      else lr_warn "lib/notify.sh tidak ditemukan"; fi
      pause ;;
    10) # ── test notifikasi format baru ─────────────────────
      echo
      if [ -r /etc/mytunnel/lib/notify.sh ]; then
        . /etc/mytunnel/lib/notify.sh
        ntf_test
        lr_ok "Contoh notifikasi dikirim (cek Telegram: DOMAIN/ISP + blockquote)"
      else lr_warn "lib/notify.sh tidak ditemukan"; fi
      pause ;;
    0) exit 0 ;;
    *) : ;;
  esac
done
__EMBED_EOF__
chmod 755 "$LR_DIR/menu.sh"

cat > "$LR_DIR/uninstall.sh" <<'__EMBED_EOF__'
#!/bin/bash
# login-report uninstaller — hapus semua milik tool login-report
# TIDAK menyentuh script/menu tunneling lain.
# shellcheck disable=SC2035,SC2046
set -euo pipefail

VERSION="1.0.0"
BIN=/usr/local/bin/lreport
ETC=/etc/login-report
LOG=/var/log/login-report.log

say(){ printf '%s\n' "$*"; }
hr(){ printf '%s\n' "════════════════════════════════════════"; }

if [ "$(id -u)" -ne 0 ]; then
  say "ERROR: harus root (sudo -i / su -)"
  exit 1
fi

hr
say "  login-report uninstaller v$VERSION"
hr

# ── konfirmasi ─────────────────────────────────────────────
# --yes untuk pemanggilan otomatis (mis. dari uninstall.sh mytunnel)
ASSUME_YES=0
for a in "$@"; do [ "$a" = "--yes" ] || [ "$a" = "-y" ] && ASSUME_YES=1; done

if [ "$ASSUME_YES" = "0" ] && [ -t 0 ]; then
  read -r -p "Hapus login-report beserta config, timer, dan log? [y/N] " ans
  case "$ans" in
    y|Y|yes|YES) ;;
    *) say "Dibatalkan."; exit 0 ;;
  esac
fi

# ── hentikan timer & service ───────────────────────────────
say "▸ Stop timer & service..."
systemctl stop login-report.timer 2>/dev/null || true
systemctl disable login-report.timer 2>/dev/null || true
systemctl stop login-report.service 2>/dev/null || true
systemctl disable login-report.service 2>/dev/null || true
systemctl daemon-reload 2>/dev/null || true
say "  OK"

# ── hapus unit systemd ─────────────────────────────────────
say "▸ Hapus unit systemd..."
rm -f /etc/systemd/system/login-report.service
rm -f /etc/systemd/system/login-report.timer
say "  OK"

# ── hapus binary & config ──────────────────────────────────
say "▸ Hapus binary & config..."
rm -f "$BIN"
rm -rf "$ETC"
say "  OK"

# ── hapus log ──────────────────────────────────────────────
say "▸ Hapus log..."
rm -f "$LOG"
say "  OK"

# ── verifikasi tidak ada sisa ──────────────────────────────
say ""
hr
LEFT=0
for p in "$BIN" "$ETC" "$LOG" \
         /etc/systemd/system/login-report.service \
         /etc/systemd/system/login-report.timer; do
  if [ -e "$p" ]; then say "  SISA: $p"; LEFT=$((LEFT+1)); fi
done

if [ "$LEFT" -eq 0 ]; then
  say "  ✓ Uninstall bersih — tidak ada sisa."
else
  say "  ! $LEFT path masih ada, cek manual."
fi
hr
say "  Catatan: script/menu tunneling lama (menu, features/*) TIDAK disentuh."
hr
exit 0
__EMBED_EOF__
chmod 755 "$LR_DIR/uninstall.sh"

# ── BEGIN login-report (tool mandiri) ──
# systemd unit login-report (jadwal = timer, laporan = oneshot)
LR_OPT="${BASE:-}/opt/login-report"
LR_ETC="${BASE:-}/etc/login-report"
LR_UNIT="${BASE:-}/etc/systemd/system"
mkdir -p "$LR_OPT/lib" "$LR_ETC" "$LR_UNIT" 2>/dev/null || true
chmod 755 "$LR_OPT" "$LR_OPT/lib" 2>/dev/null || true
chmod 700 "$LR_ETC" 2>/dev/null || true
install -m 644 "$LR_DIR/lib/common.sh"    "$LR_OPT/lib/common.sh"    2>/dev/null || true
install -m 644 "$LR_DIR/lib/collector.sh" "$LR_OPT/lib/collector.sh" 2>/dev/null || true
install -m 755 "$ETC/lib/online_ips.py"     "$LR_OPT/lib/online_ips.py"  2>/dev/null || true
install -m 755 "$LR_DIR/lib/core.sh"      "$LR_OPT/lib/core.sh"      2>/dev/null || true
install -m 755 "$LR_DIR/menu.sh"          "$LR_OPT/menu.sh"          2>/dev/null || true
install -m 755 "$LR_DIR/uninstall.sh"     "$LR_OPT/uninstall.sh"     2>/dev/null || true
ln -sf "$LR_OPT/menu.sh" "${BASE:-}/usr/local/bin/lreport" 2>/dev/null || true
# config hanya sekali; JANGAN timpa config yang sudah ada (isi token user)
if [ ! -f "$LR_ETC/config.conf" ]; then
  sed -e "s#^XRAY_CONFIG=.*#XRAY_CONFIG=/usr/local/etc/xray/config.json#"       "$ETC/login-report/config.conf" > "$LR_ETC/config.conf.new" 2>/dev/null || true
  if [ -s "$LR_ETC/config.conf.new" ]; then
    mv -f "$LR_ETC/config.conf.new" "$LR_ETC/config.conf"
  else
    rm -f "$LR_ETC/config.conf.new" 2>/dev/null || true
    # default: file lengkap dengan semua key, nilai kosong — lr_load_conf tidak lagi error
    cat > "$LR_ETC/config.conf" << '__LR_CONF_EOF__'
# login-report config
# Isi BOT_TOKEN dari @BotFather, CHAT_ID dari menu (10) / lreport
BOT_TOKEN=""
CHAT_ID=""
ENABLED="off"
INTERVAL_MIN="60"
DAILY_AT="08:00"
SEND_SSH="yes"
SEND_VMESS="yes"
SEND_VLESS="yes"
SEND_TROJAN="yes"
XRAY_LOG_MINUTES="1440"
DOMAIN=""
INFO_COLUMNS="36"
XRAY_ACCESS_LOG="/var/log/nginx/access.log"
XRAY_CONFIG="/usr/local/etc/xray/config.json"
__LR_CONF_EOF__
  fi
  chmod 600 "$LR_ETC/config.conf" 2>/dev/null || true
fi

cat > "$LR_UNIT/login-report.service" << '__EMBED_EOF__'
[Unit]
Description=login-report — kirim laporan login ke Telegram
After=network-online.target xray.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/opt/login-report/lib/core.sh
WorkingDirectory=/opt/login-report
TimeoutStartSec=180

[Install]
WantedBy=multi-user.target
__EMBED_EOF__

cat > "$LR_UNIT/login-report.timer" << '__EMBED_EOF__'
[Unit]
Description=login-report schedule (otomatis ditulis oleh menu lreport)

[Timer]
OnCalendar=*-*-* *:00/30
Persistent=true
AccuracySec=1min
Unit=login-report.service

[Install]
WantedBy=timers.target
__EMBED_EOF__

systemctl daemon-reload 2>/dev/null || true
# ── END login-report ──




cat > "$ETC/cron/quota.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel cron/quota.sh - kumpulkan trafik Xray, lock jika melebihi kuota (tiap 1 menit)
# shellcheck disable=SC1091,SC1090
# Catatan: xray api statsquery perlu xray binary + api port 10085. Jika xray tidak jalan, script no-op.
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
XRAY_CFG="${BASE}/usr/local/etc/xray/config.json"
LOG="${BASE}/var/log/mytunnel.log"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/xray_helpers.sh" "$ETC/lib/proto_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

# Batasan metode: statsquery reset per 1 menit; jika VPS restart, counter reset. Akurasi best-effort.
# ponytail: simpan used_bytes per DB saja; upgrade ke sqlite/rrd untuk histori harian.

_get_api_port() {
  local p
  if [ -f "$XRAY_CFG" ] && command -v jq >/dev/null 2>&1; then
    p=$(jq -r '.inbounds[] | select(.tag=="api") | .port // empty' "$XRAY_CFG" 2>/dev/null | head -1)
  fi
  [ -z "$p" ] && p=10085
  echo "$p" | tr -d ' \n'
}

_xray_bin() {
  if [ -x "${BASE}/usr/local/bin/xray" ]; then echo "${BASE}/usr/local/bin/xray"
  elif command -v xray >/dev/null 2>&1; then command -v xray
  else echo "xray"
  fi
}

_add_used() {
  local proto="$1" user="$2" add="$3"
  local db lock tmp cur used new
  : "${cur:-}" "${new:-}"  # reserved for future quota math
  db="$ETC/db/${proto}.txt"; lock="$ETC/db/.${proto}.lock"
  [ -f "$db" ] || return 0
  [[ "$add" =~ ^[0-9]+$ ]] || return 0
  [ "$add" -eq 0 ] && return 0
  tmp=$(mktemp)
  (
    flock -x 200
    awk -F'|' -v OFS='|' -v u="$user" -v a="$add" '
      $1==u { $6 = ($6 ~ /^[0-9]+$/ ? $6 : 0) + a; print; next } {print}
    ' "$db" > "$tmp" 2>/dev/null && cat "$tmp" > "$db" 2>/dev/null
    chmod 600 "$db" 2>/dev/null || true
  ) 200>"$lock" 2>/dev/null || {
    awk -F'|' -v OFS='|' -v u="$user" -v a="$add" '
      $1==u { $6 = ($6 ~ /^[0-9]+$/ ? $6 : 0) + a; print; next } {print}
    ' "$db" > "$tmp" 2>/dev/null && cat "$tmp" > "$db" 2>/dev/null
    chmod 600 "$db" 2>/dev/null || true
  }
  rm -f "$tmp" 2>/dev/null || true
}

run_once() {
  local bin port raw changed=0
  bin=$(_xray_bin); port=$(_get_api_port)
  # cek api reachable; jika tidak ada binary atau api down -> skip
  if ! command -v "$bin" >/dev/null 2>&1 && [ ! -x "$bin" ]; then return 0; fi
  # CATATAN: `xray api statsquery` mengembalikan JSON, bukan "name: value" satu baris.
  # Parser regex lama TIDAK PERNAH cocok -> used_bytes di DB tak pernah tercatat ->
  # kolom Kuota/Terpakai di notif login-report selalu "0GB". Parse JSON via jq.
  raw=$("$bin" api statsquery --server="127.0.0.1:${port}" -reset 2>/dev/null || true)
  [ -z "$raw" ] && return 0
  # kumpulkan per user: uplink + downlink
  declare -A sum
  if command -v jq >/dev/null 2>&1; then
    while IFS=$'\t' read -r email _typ val; do
      [ -n "$email" ] || continue
      [[ "$val" =~ ^[0-9]+$ ]] || continue
      sum["$email"]=$(( ${sum["$email"]:-0} + val ))
    done < <(printf '%s' "$raw" | jq -r '
      .stat[]? | select(.name | startswith("user>>>"))
      | .name as $n
      | ($n | split(">>>")) as $p
      | "\($p[1])\t\($p[-1])\t\(.value // 0)"
    ' 2>/dev/null)
  else
    # tanpa jq: tidak ada cara aman parse JSON di bash murni -> skip cycle ini
    return 0
  fi

  local email total proto quota used quota_bytes key
  for email in "${!sum[@]}"; do
    total="${sum[$email]}"
    [ "$total" -eq 0 ] && continue
    # key stats API = email "<nama>-<proto>@tunnel", tetapi kolom 1 db = nama polos
    # ("jose"). Tanpa normalisasi ini grep/awk "$1==email" TIDAK PERNAH cocok, jadi
    # used_bytes tak pernah tercatat dan kuota tak pernah mengunci akun.
    key=$(printf '%s' "$email" | sed -E 's/@.*$//; s/-?(vmess|vless|trojan)$//')
    # cari proto untuk user
    for proto in vmess vless trojan; do
      if grep -q "^${key}|" "$ETC/db/${proto}.txt" 2>/dev/null; then
        _add_used "$proto" "$key" "$total"
        quota=$(awk -F'|' -v u="$key" '$1==u{print $5}' "$ETC/db/${proto}.txt" 2>/dev/null | head -1)
        used=$(awk -F'|' -v u="$key" '$1==u{print $6}' "$ETC/db/${proto}.txt" 2>/dev/null | head -1)
        [[ "$quota" =~ ^[0-9]+$ ]] || quota=0
        [[ "$used" =~ ^[0-9]+$ ]] || used=0
        quota_bytes=$((quota*1024*1024*1024))
        if [ "$quota" -gt 0 ] && [ "$used" -ge "$quota_bytes" ]; then
          # lock jika masih active
          local st; st=$(awk -F'|' -v u="$key" '$1==u{print $7}' "$ETC/db/${proto}.txt" 2>/dev/null | head -1)
          if [ "$st" = "active" ]; then
            # client di config memakai email penuh, db memakai nama -> hapus via email
            xray_del_client "$proto" "$email" 2>/dev/null || true
            # set status locked (db key = nama polos)
            proto_set_field "$proto" "$key" 7 locked
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] quota lock $proto $email used=$used quota=${quota}GB" >> "$LOG" 2>/dev/null || true
            changed=1
          fi
        fi
        break
      fi
    done
  done
  if [ "$changed" -eq 1 ]; then xray_reload 2>/dev/null || true; fi
}

if [ "${1:-}" != "--sourced" ]; then run_once; fi
__EMBED_EOF__
chmod 755 "$ETC/cron/quota.sh"
cat > "$ETC/cron/limitip_xray.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel cron/limitip_xray.sh - lock akun Xray yang IP online-nya > limit (tiap 1 menit)
# shellcheck disable=SC1091,SC1090
# Sumber IP: Stats API Xray per email (statsonlineiplist) = IP yang sedang tersambung
# untuk AKUN itu. Bila API mati: ekor xray access.log per email.
# JANGAN join dengan nginx access.log: log itu tidak memuat nama akun, sehingga IP
# semua pelanggan pada path yang sama ikut terhitung untuk setiap akun.
# LOCK_MIN dibaca dari config/lock_time.conf, diatur lewat Menu 7.) SET REDUCE/TIME.
set -u
MYTUNNEL_PREFIX="${MYTUNNEL_PREFIX:-}"
ETC="${MYTUNNEL_PREFIX}/etc/mytunnel"
[ -d "$ETC" ] || ETC="/etc/mytunnel"
LOG_FILE="${MYTUNNEL_PREFIX}/var/log/mytunnel.log"
[ -f "$LOG_FILE" ] || LOG_FILE="/var/log/mytunnel.log"
STATE_DIR="${MYTUNNEL_PREFIX}/var/lib/mytunnel/state"
[ -d "$(dirname "$STATE_DIR")" ] || STATE_DIR="/var/lib/mytunnel/state"
XRAY_LOG="${MYTUNNEL_PREFIX}/var/log/xray/access.log"
[ -f "$XRAY_LOG" ] || XRAY_LOG="/var/log/xray/access.log"

for f in colors helpers sysinfo xray_helpers proto_helpers; do
  [ -f "$ETC/lib/$f.sh" ] && . "$ETC/lib/$f.sh" 2>/dev/null
done

LOCK_MIN=15
[ -f "$ETC/config/lock_time.conf" ] && . "$ETC/config/lock_time.conf" 2>/dev/null
LOCK_MIN="${LOCK_MIN:-15}"
[[ "$LOCK_MIN" =~ ^[0-9]+$ ]] || LOCK_MIN=15
# grace IP (default 0 = ketat: limit 1 -> device ke-2 langsung lock).
# Set 1 hanya bila ingin toleransi 1 IP lebih (NAT / IP flip saat reconnect).
LIMIT_GRACE="${LIMIT_GRACE:-0}"
[[ "$LIMIT_GRACE" =~ ^[0-9]+$ ]] || LIMIT_GRACE=0

WIN_SEC=180         # jeda setelah auto-unlock sebelum boleh lock lagi (detik)
# 1 = lock hanya bila limit terlampaui pada 2 pengecekan berturut-turut, supaya
# HP yang ganti IP (seluler <-> wifi) dengan koneksi lama belum putus tidak terkunci.
LIMIT_CONFIRM="${LIMIT_CONFIRM:-1}"

# Kuota habis = tetap terkunci sampai kuota ditambah/direset, bukan LOCK_MIN.
_over_quota() { # $1=proto $2=user
  awk -F'|' -v u="$2" '$1==u && $5+0>0 && $6+0 >= $5*1073741824 {f=1} END{exit !f}' \
    "$ETC/db/$1.txt" 2>/dev/null
}

API_OK=""
_account_ips() { # $1=proto $2=user -> satu IP per baris
  local em="$2-$1@tunnel"
  if [ -z "$API_OK" ]; then
    if timeout 6 "$(_xray_bin)" api statssys -s "$(_xray_api_port_safe)" >/dev/null 2>&1; then API_OK=1; else API_OK=0; fi
  fi
  # API hidup + akun tak ditemukan = tidak online; jangan jatuh ke log (IP lama).
  if [ "$API_OK" = 1 ]; then printf '%s\n' "$em" | _xray_online_ips_api
  else printf '%s\n' "$em" | _xray_online_ips_log; fi | awk 'NF' | sort -u
}

_ensure_lockfiles() {
  # Akun locked tanpa state file (lock manual sebelum patch / file terhapus) akan
  # terkunci selamanya. Buat sekarang supaya LOCK_MIN mulai dihitung dari sini.
  local proto db user _a _b _c _d _e st f
  for proto in vmess vless trojan; do
    db="$ETC/db/${proto}.txt"
    [ -f "$db" ] || continue
    while IFS='|' read -r user _a _b _c _d _e st; do
      [ -n "$user" ] || continue
      [ "$st" = "locked" ] || continue
      _over_quota "$proto" "$user" && continue
      f="$STATE_DIR/limitip_${proto}_${user}.lock"
      if [ ! -f "$f" ]; then
        # backdate: lock tanpa state file dianggap waktunya sudah lewat
        touch -d "@$(( $(date +%s) - LOCK_MIN*60 ))" "$f" 2>/dev/null || touch "$f" 2>/dev/null || true
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] limitip: state file dibuat untuk $proto $user (timer LOCK_MIN mulai)" >> "$LOG_FILE" 2>/dev/null || true
      fi
    done < "$db"
  done
}

run_once() {
  mkdir -p "$STATE_DIR" 2>/dev/null || true
  _ensure_lockfiles
  _unlock_expired

  local changed=0 proto db user limit cnt
  for proto in vmess vless trojan; do
    db="$ETC/db/${proto}.txt"
    [ -f "$db" ] || continue
    while IFS='|' read -r user _id _exp limit _quota _used status; do
      [ -z "$user" ] && continue
      [[ "$limit" =~ ^[0-9]+$ ]] || limit=0
      [ "$limit" -eq 0 ] && continue
      [ "$status" = "locked" ] && continue

      # Habis auto-unlock: beri jeda WIN_SEC sebelum boleh lock lagi. Tanpa ini
      # baris nginx 180 detik terakhir (dari device yang tadi bikin lock) langsung
      # memicu lock ulang di detik yang sama -> akun tampak terkunci selamanya.
      local unlock_f="$STATE_DIR/limitip_${proto}_${user}.unlock" skip_ts=0 now_s
      [ -f "$unlock_f" ] && skip_ts=$(cat "$unlock_f" 2>/dev/null || echo 0)
      [[ "$skip_ts" =~ ^[0-9]+$ ]] || skip_ts=0
      now_s=$(date +%s)
      if [ "$skip_ts" -gt 0 ] && [ $((now_s - skip_ts)) -lt "$WIN_SEC" ]; then
        continue
      fi

      # grace pasca-unlock: baris nginx/xray lama masih ada di window WIN_SEC
      local uf="$STATE_DIR/limitip_${proto}_${user}.unlock"
      if [ -f "$uf" ]; then
        local ut; ut=$(stat -c %Y "$uf" 2>/dev/null || echo 0)
        [ $(( $(date +%s) - ut )) -lt "$WIN_SEC" ] && continue
        rm -f "$uf" 2>/dev/null || true
      fi

      local ips cnt detail over_f="$STATE_DIR/limitip_${proto}_${user}.over"
      _account_ips "$proto" "$user" > "$STATE_DIR/.limitip_ips.$$" 2>/dev/null
      ips=$(cat "$STATE_DIR/.limitip_ips.$$" 2>/dev/null)
      cnt=$(printf '%s\n' "$ips" | grep -cE '^[0-9a-fA-F:.]')
      detail=$(printf '%s\n' "$ips" | awk -v t="$(date +%H:%M:%S)" 'NF {print t, $1}' | tail -8)

      [[ "$cnt" =~ ^[0-9]+$ ]] || cnt=0
      # Lock bila IP unik > limit + LIMIT_GRACE (default 0: limit 1 -> 2 IP = lock).
      local eff=$((limit + LIMIT_GRACE))
      if [ "$cnt" -le "$eff" ]; then
        rm -f "$over_f" 2>/dev/null || true
      else
        if [ "$LIMIT_CONFIRM" = 1 ]; then
          local ot=0; [ -f "$over_f" ] && ot=$(stat -c %Y "$over_f" 2>/dev/null || echo 0)
          if [ $((now_s - ot)) -gt 150 ]; then touch "$over_f" 2>/dev/null || true; continue; fi
          rm -f "$over_f" 2>/dev/null || true
        fi
        xray_del_client "$proto" "$user" 2>/dev/null || true
        proto_set_field "$proto" "$user" 7 locked
        touch "$STATE_DIR/limitip_${proto}_${user}.lock" 2>/dev/null || true
        rm -f "$STATE_DIR/limitip_${proto}_${user}.unlock" 2>/dev/null || true
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] limitip lock $proto $user ips=$cnt limit=$limit" >> "$LOG_FILE" 2>/dev/null || true
        if [ -r "$ETC/lib/notify.sh" ]; then
          . "$ETC/lib/notify.sh"
          printf '%s\n' "$detail" | ntf_multilogin "Multi Login ${proto^^}" "$user"
        fi
        changed=1
      fi
    done < "$db"
  done
  [ "$changed" -eq 1 ] && xray_reload 2>/dev/null || true
  rm -f "$STATE_DIR/.limitip_ips.$$" 2>/dev/null || true
}

_unlock_expired() {
  local f now_m
  now_m=$(date +%s)
  for f in "$STATE_DIR"/limitip_*.lock; do
    [ -f "$f" ] || continue
    local exp_s base proto user
    exp_s=$(stat -c %Y "$f" 2>/dev/null || echo 0)
    if [ $((now_m - exp_s)) -ge $((LOCK_MIN*60)) ]; then
      base=$(basename "$f")
      proto=$(echo "$base" | sed 's/^limitip_//' | cut -d'_' -f1)
      user=$(echo "$base" | sed "s/^limitip_${proto}_//" | sed 's/\.lock$//')
      [ -n "$proto" ] && [ -n "$user" ] || continue
      local st id
      st=$(awk -F'|' -v u="$user" '$1==u{print $7}' "$ETC/db/${proto}.txt" 2>/dev/null | head -1)
      [ "$st" = "locked" ] || continue
      _over_quota "$proto" "$user" && continue
      id=$(awk -F'|' -v u="$user" '$1==u{print $2}' "$ETC/db/${proto}.txt" 2>/dev/null | head -1)
      if [ -n "$id" ]; then
        xray_add_client "$proto" "$id" "$user" 2>/dev/null || true
        proto_set_field "$proto" "$user" 7 active
        date +%s > "$STATE_DIR/limitip_${proto}_${user}.unlock" 2>/dev/null || true
        xray_reload 2>/dev/null || true
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] limitip auto-unlock $proto $user" >> "$LOG_FILE" 2>/dev/null || true
        rm -f "$f"
      fi
    fi
  done
}

[ "${1:-}" != "--sourced" ] && run_once
__EMBED_EOF__
chmod 755 "$ETC/cron/limitip_xray.sh" 2>/dev/null || true
cat > "$ETC/cron/bot_notify.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel cron/bot_notify.sh - notifikasi H-3, lock, service down -> admin (quiet if no bot.conf)
# shellcheck disable=SC1091
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
CONF="$ETC/config/bot.conf"
[ -f "$CONF" ] || exit 0
# shellcheck disable=SC1090
. "$CONF" 2>/dev/null || exit 0
[ -z "${BOT_TOKEN:-}" ] || [ -z "${ADMIN_ID:-}" ] && exit 0
[ -f "$ETC/lib/advanced_helpers.sh" ] && . "$ETC/lib/advanced_helpers.sh" 2>/dev/null || true
[ -f "$ETC/lib/features_helpers.sh" ] && . "$ETC/lib/features_helpers.sh" 2>/dev/null || true
# H-3 expiry check (ssh + vmess/vless/trojan)
_now=$(date +%s 2>/dev/null)
for db in "$ETC/db/ssh.txt" "$ETC/db/vmess.txt" "$ETC/db/vless.txt" "$ETC/db/trojan.txt"; do
  [ -f "$db" ] || continue
  while IFS='|' read -r user _ exp _ _ _ status; do
    [ -z "$user" ] || [ -z "$exp" ] && continue
    # only active
    case "$status" in locked) continue;; esac
    # 23:59:59: expiry = akhir hari, agar left=3 tepat H-3 (bukan telat 1 hari)
    exp_s=$(date -d "$exp 23:59:59" +%s 2>/dev/null || date -d "$exp" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$exp" +%s 2>/dev/null || echo 0)
    [ "$exp_s" -eq 0 ] && continue
    left=$(( (exp_s - _now) / 86400 ))
    if [ "$left" -eq 3 ] 2>/dev/null; then
      # avoid spam: state file per user per day
      state="$ETC/../var/lib/mytunnel/state/notify_${user}_H3"
      [ -n "$BASE" ] && state="$BASE/var/lib/mytunnel/state/notify_${user}_H3"
      mkdir -p "$(dirname "$state")" 2>/dev/null || true
      if [ ! -f "$state" ] || [ "$(cat "$state" 2>/dev/null)" != "$(date +%Y-%m-%d 2>/dev/null)" ]; then
        ah_notify_admin "⚠️ Akun $user kedaluwarsa H-3 ($exp) — $(basename "$db" .txt)" 2>/dev/null || true
        date +%Y-%m-%d > "$state" 2>/dev/null || true
      fi
    fi
  done < "$db" 2>/dev/null || true
done
# service down check (once per hour, state)
for s in xray nginx dropbear mytunnel-sshws mytunnel-bot mytunnel-slowdns; do
  # fh_svc_status if available
  st="OFF"
  if declare -f fh_svc_status >/dev/null 2>&1; then st=$(fh_svc_status "$s" 2>/dev/null || echo OFF)
  elif declare -f ah_log >/dev/null 2>&1; then st="OFF"
  fi
  if [ "$st" = "OFF" ] && [ "$s" = "xray" ]; then
    # only notify for critical
    state2="$ETC/../var/lib/mytunnel/state/notify_svc_${s}"
    [ -n "$BASE" ] && state2="$BASE/var/lib/mytunnel/state/notify_svc_${s}"
    mkdir -p "$(dirname "$state2")" 2>/dev/null || true
    # throttle 1h
    if [ ! -f "$state2" ] || [ $(( _now - $(cat "$state2" 2>/dev/null || echo 0) )) -gt 3600 ] 2>/dev/null; then
      # check real service only if not sim
      if [ -z "$BASE" ]; then
        ah_notify_admin "🔴 Service $s OFF — cek systemctl status $s" 2>/dev/null || true
        echo "$_now" > "$state2" 2>/dev/null || true
      fi
    fi
  fi
done

__EMBED_EOF__
cat > "$ETC/cron/brand_guard.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel cron/brand_guard.sh - enforce brand TETAP (immutable + restore dari canon)
# shellcheck disable=SC1091,SC1090,SC2154
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
if [ -f "$ETC/lib/brand_guard.sh" ]; then . "$ETC/lib/brand_guard.sh" 2>/dev/null || exit 0; else exit 0; fi
bg_enforce >/dev/null 2>&1 || true
exit 0
__EMBED_EOF__
chmod 755 "$ETC/cron/brand_guard.sh" 2>/dev/null || true
# cron/banner_guard.sh juga dulu hanya di-chmod tanpa ditulis -> cron */5 selalu
# gagal diam-diam. Isinya: paksa banner kembali ke isi config/banner.txt.
cat > "$ETC/cron/banner_guard.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel cron/banner_guard.sh - paksa banner SSH sesuai config/banner.txt
# shellcheck disable=SC1091,SC1090,SC2154
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
if [ -f "$ETC/lib/banner_guard.sh" ]; then . "$ETC/lib/banner_guard.sh" 2>/dev/null || exit 0; else exit 0; fi
bg_enforce >/dev/null 2>&1 || true
exit 0
__EMBED_EOF__
chmod 755 "$ETC/cron/banner_guard.sh" 2>/dev/null || true
chmod 755 "$ETC/cron/bot_notify.sh"
cat > "$ETC/cron/export_json.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel cron/export_json.sh - export akun ke JSON (harian) lalu kirim ke admin via Telegram
# Dipakai untuk migrasi akun ke VPS baru: JSON tidak membawa sertifikat/domain.
BASE="${MYTUNNEL_PREFIX:-}"
ETC="$( [ -n "$BASE" ] && echo "$BASE/etc/mytunnel" || echo "/etc/mytunnel" )"
JSON=$(bash "$ETC/features/backup.sh" export-json 2>/dev/null)
[ -s "$JSON" ] || exit 0
CONF="$ETC/config/bot.conf"
[ -f "$CONF" ] || exit 0
# shellcheck disable=SC1090
. "$CONF" 2>/dev/null || exit 0
[ -z "${BOT_TOKEN:-}" ] || [ -z "${ADMIN_ID:-}" ] && exit 0
curl -s -m 60 -o /dev/null -F "chat_id=$ADMIN_ID" -F "document=@$JSON" \
  "https://api.telegram.org/bot${BOT_TOKEN}/sendDocument" 2>/dev/null || true
echo "[$(date '+%F %T')] export_json $(basename "$JSON")" >> "$( [ -n "$BASE" ] && echo "$BASE" || echo "" )/var/log/mytunnel.log" 2>/dev/null || true
__EMBED_EOF__
chmod 755 "$ETC/cron/export_json.sh" 2>/dev/null || true
cat > "$ETC/bot/bot.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel bot/bot.sh - daemon long-polling (curl + jq, admin-only) - READ-ONLY + backup/restore
# Bot TIDAK bisa buat akun; hanya notifikasi create/delete dari menu + /status /list /backup + restore via file
# shellcheck disable=SC1091,SC2154,SC1090,SC2034
set -e
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
CONF="$ETC/config/bot.conf"
LOG="${BASE}/var/log/mytunnel.log"
OFFSET_FILE="$ETC/bot/offset.txt"
[ -f "$CONF" ] || { echo "bot.conf tidak ada: $CONF" >&2; exit 1; }
# shellcheck disable=SC1090
. "$CONF" 2>/dev/null || { echo "gagal load $CONF" >&2; exit 1; }
[ -z "${BOT_TOKEN:-}" ] || [ -z "${ADMIN_ID:-}" ] && { echo "BOT_TOKEN/ADMIN_ID kosong" >&2; exit 1; }
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/advanced_helpers.sh" "$ETC/bot/handlers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

# never log token
ah_log "bot daemon start admin $ADMIN_ID token $(ah_mask_token "$BOT_TOKEN")"

mkdir -p "$(dirname "$OFFSET_FILE")" 2>/dev/null || true
OFFSET=0
[ -f "$OFFSET_FILE" ] && OFFSET=$(cat "$OFFSET_FILE" 2>/dev/null | tr -dc '0-9' | head -c 20)
[ -z "$OFFSET" ] && OFFSET=0
ah_log "bot polling offset=$OFFSET"

send_msg(){
  local chat_id="$1" text="$2"
  curl -4 -fsS --max-time 15 "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d "chat_id=${chat_id}" --data-urlencode "text=${text}" >/dev/null 2>&1 || true
}

handle_update(){
  local upd="$1"
  local chat_id from_id text update_id
  update_id=$(echo "$upd" | jq -r '.update_id // empty' 2>/dev/null | tr -dc '0-9')
  [ -n "$update_id" ] || return 0
  chat_id=$(echo "$upd" | jq -r '.message.chat.id // empty' 2>/dev/null)
  from_id=$(echo "$upd" | jq -r '.message.from.id // empty' 2>/dev/null)
  # update offset supaya tidak proses update yang sama lagi
  OFFSET=$((update_id + 1))
  echo "$OFFSET" > "$OFFSET_FILE" 2>/dev/null || true
  # --- handle document (backup restore) ---
  local doc_id doc_name doc_size
  doc_id=$(echo "$upd" | jq -r '.message.document.file_id // empty' 2>/dev/null)
  doc_name=$(echo "$upd" | jq -r '.message.document.file_name // empty' 2>/dev/null)
  doc_size=$(echo "$upd" | jq -r '.message.document.file_size // 0' 2>/dev/null | tr -dc '0-9')
  [ -z "$doc_size" ] && doc_size=0
  if [ -n "$doc_id" ]; then
    if [ "$chat_id" != "$ADMIN_ID" ] && [ "$from_id" != "$ADMIN_ID" ]; then return 0; fi
    # terima arsip backup (.zip/.tar.gz) dan JSON akun (mytunnel-accounts-*.json)
    case "$doc_name" in
      *.zip|*.tar.gz|*.tgz|*.tar|*.gz) ;;
      *.json) ;;
      *) send_msg "$ADMIN_ID" "Restore ditolak: kirim .zip / .tar.gz atau .json (mytunnel-accounts-*.json)"; return 0;;
    esac
    if [ "$doc_size" -gt 25000000 ] 2>/dev/null; then send_msg "$ADMIN_ID" "File terlalu besar (>25MB)"; return 0; fi
    local reply
    case "$doc_name" in
      *.json) reply=$(bh_restore_json_from_telegram "$doc_id" "$doc_name" 2>&1 | head -n 40) ;;
      *)      reply=$(bh_restore_from_telegram "$doc_id" "$doc_name" 2>&1 | head -n 40) ;;
    esac
    [ -z "$reply" ] && reply="Restore selesai (cek log)"
    reply=$(echo "$reply" | head -c 4000)
    send_msg "$ADMIN_ID" "$reply"
    ah_log "bot document $doc_name from $from_id"
    return 0
  fi
  text=$(echo "$upd" | jq -r '.message.text // empty' 2>/dev/null)
  [ -z "$chat_id" ] && return 0
  # HANYA admin
  if [ "$chat_id" != "$ADMIN_ID" ] && [ "$from_id" != "$ADMIN_ID" ]; then
    return 0
  fi
  text=$(echo "$text" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  [ -z "$text" ] && return 0
  local cmd arg1
  cmd=$(echo "$text" | awk '{print $1}' | tr -d ' \n')
  arg1=$(echo "$text" | awk '{print $2}' | tr -d ' \n')
  local reply=""
  case "$cmd" in
    /backup)
      reply=$(bh_backup_send 2>&1 | head -n 20)
      ;;
    /create_ssh|/create_vmess|/create_vless|/create_trojan|/delete|/renew|/trial|/start|/help|/status|/list)
      # silent: tak merespons perintah manajemen akun
      ;;
    *)
      # silent: tak merespons teks acak
      ;;
  esac
  reply=$(echo "$reply" | head -c 4000)
  [ -z "$reply" ] && return 0
  send_msg "$ADMIN_ID" "$reply"
  ah_log "bot cmd $cmd from $from_id"
}

# main loop long-polling
while true; do
  resp=$(curl -4 -fsS --max-time 35 "https://api.telegram.org/bot${BOT_TOKEN}/getUpdates" -d "offset=${OFFSET}" -d "timeout=30" 2>&1 || true)
  if echo "$resp" | jq -e '.ok == true' >/dev/null 2>&1; then
    cnt=$(echo "$resp" | jq '.result | length' 2>/dev/null || echo 0)
    if [ "$cnt" -gt 0 ] 2>/dev/null; then
      echo "$resp" | jq -c '.result[]' 2>/dev/null | while IFS= read -r upd; do
        handle_update "$upd" </dev/null || true
        uid=$(echo "$upd" | jq -r '.update_id // empty' 2>/dev/null | tr -dc '0-9')
        if [ -n "$uid" ]; then
          OFFSET=$((uid + 1))
          echo "$OFFSET" > "$OFFSET_FILE" 2>/dev/null || true
        fi
      done
      [ -f "$OFFSET_FILE" ] && OFFSET=$(cat "$OFFSET_FILE" 2>/dev/null | tr -dc '0-9' | head -c 20)
    fi
  else
    sleep 5
  fi
  sleep 1
done

__EMBED_EOF__
chmod 755 "$ETC/bot/bot.sh"
cat > "$ETC/bot/handlers.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel bot/handlers.sh - command handlers (no eval, quoted)
# shellcheck disable=SC1091,SC1090,SC2034,SC2154,SC2154
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/sysinfo.sh" "$ETC/lib/ssh_helpers.sh" "$ETC/lib/proto_helpers.sh" "$ETC/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done
LOG="${BASE}/var/log/mytunnel.log"
DB_SSH="$ETC/db/ssh.txt"

bh_log(){ echo "[$(date '+%Y-%m-%d %H:%M:%S')] [bot] $1" >> "$LOG" 2>/dev/null || true; }

# Kirim blok akun ke admin via notif mono (HTML). Diam bila helper tak ada.
_bh_notify_block(){
  local block="${1:-}"
  [ -z "$block" ] && return 0
  if declare -f ah_notify_admin_mono >/dev/null 2>&1; then
    ah_notify_admin_mono "$block" 2>/dev/null || true
  fi
}

bh_status_text(){
  local os ip dom xray nginx ver
  os=$(get_os 2>/dev/null || echo "-")
  ip=$(cat "$ETC/config/domain.txt" 2>/dev/null | head -1)
  [ -z "$ip" ] && ip=$(ah_get_ip 2>/dev/null || echo "-")
  xray=$(fh_svc_status xray 2>/dev/null || echo "OFF")
  nginx=$(fh_svc_status nginx 2>/dev/null || echo "OFF")
  ver=$(cat "$ETC/config/version.txt" 2>/dev/null | head -1)
  [ -z "$ver" ] && ver="v1.0"
  printf "SUNEK VPN %s\nOS: %s\nDomain: %s\nXRAY: %s | NGINX: %s\nSSH: %s | Dropbear: %s\nUptime: %s" \
    "$ver" "$os" "$ip" "$xray" "$nginx" \
    "$(fh_svc_status mytunnel-sshws 2>/dev/null || echo OFF)" \
    "$(fh_svc_status dropbear 2>/dev/null || echo OFF)" \
    "$(get_uptime 2>/dev/null || echo -)"
}

bh_create_ssh(){
  local user="$1" days="$2" limit_ip="$3" quota="$4"
  validate_ssh_username "$user" 2>/dev/null || { echo "Username invalid (a-z0-9_ 3-16)"; return 1; }
  [[ "$days" =~ ^[0-9]+$ ]] || { echo "Hari harus angka"; return 1; }
  [ "$days" -ge 1 ] && [ "$days" -le 3650 ] || { echo "Hari 1-3650"; return 1; }
  limit_ip="${limit_ip:-0}"; quota="${quota:-0}"
  [[ "$limit_ip" =~ ^[0-9]+$ ]] || limit_ip=0
  local pass
  pass=$(_random_pass 2>/dev/null || openssl rand -base64 12 2>/dev/null | tr -dc 'a-zA-Z0-9' | head -c 8)
  [ -z "$pass" ] && pass="Pass$(date +%s | tail -c 5)"
  if declare -f ssh_create >/dev/null 2>&1; then
    if ! ssh_create "$user" "$pass" "$days" "$limit_ip" 2>&1; then return 1; fi
    local exp
    exp=$(ssh_get_field "$user" 3 2>/dev/null || echo "-")
    # render sekali (output SSH asli) -> tampilkan & kirim notif mono dari teks yang sama
    local _out
    if declare -f print_ssh_account_info >/dev/null 2>&1; then
      _out=$(print_ssh_account_info "$user" "$pass" "$exp" "$limit_ip" 2>/dev/null)
    else
      _out="User $user pass $pass exp $exp"
    fi
    printf "%s\n" "$_out"
    _bh_notify_block "$_out"
  else
    echo "ssh_create belum tersedia"
    return 1
  fi
  bh_log "bot create_ssh $user ${days}d"
}

bh_create_proto(){
  local proto="$1" user="$2" days="$3" limit_ip="$4" quota="$5"
  [[ "$proto" =~ ^(vmess|vless|trojan)$ ]] || { echo "proto vmess/vless/trojan"; return 1; }
  validate_proto_user "$user" 2>/dev/null || { echo "Username invalid (a-z0-9 3-16, huruf kecil saja)"; return 1; }
  [[ "$days" =~ ^[0-9]+$ ]] || { echo "Hari harus angka"; return 1; }
  limit_ip="${limit_ip:-2}"; quota="${quota:-0}"
  [[ "$limit_ip" =~ ^[0-9]+$ ]] || limit_ip=2
  [[ "$quota" =~ ^[0-9]+$ ]] || quota=0
  if proto_exists "$proto" "$user" >/dev/null 2>&1; then echo "User $user sudah ada di $proto"; return 1; fi
  local id
  if [ "$proto" = "trojan" ]; then id=$(gen_password); else id=$(gen_uuid); fi
  if [ "$proto" != "trojan" ]; then validate_uuid "$id" || { echo "UUID gagal"; return 1; }; fi
  if ! proto_create "$proto" "$user" "$id" "$days" "$limit_ip" "$quota" 2>&1 | tail -n 5; then
    return 1
  fi
  # render sekali -> tampilkan ke user & kirim notif mono dari teks yang sama
  local _out
  _out=$(print_proto_account_info "$proto" "$user" 2>/dev/null || gen_links "$proto" "$user" 2>/dev/null || echo "Akun $proto $user dibuat")
  printf "%s\n" "$_out"
  _bh_notify_block "$_out"
  bh_log "bot create $proto $user ${days}d"
}

bh_delete(){
  local user="$1"
  [[ "$user" =~ ^[a-z0-9_]{3,16}$ ]] || { echo "Username invalid"; return 1; }
  local found=0
  if grep -q "^${user}|" "$DB_SSH" 2>/dev/null; then
    if declare -f ssh_delete >/dev/null 2>&1; then ssh_delete "$user" 2>&1 | tail -n 5; fi
    echo "SSH $user dihapus"
    found=1
  fi
  for p in vmess vless trojan; do
    if proto_exists "$p" "$user" 2>/dev/null; then
      proto_delete "$p" "$user" 2>&1 | tail -n 5
      echo "$p $user dihapus"
      found=1
    fi
  done
  [ "$found" = "1" ] || echo "User $user tidak ditemukan"
  bh_log "bot delete $user"
}

bh_renew(){
  local user="$1" days="$2"
  [[ "$user" =~ ^[a-z0-9_]{3,16}$ ]] || { echo "Username invalid"; return 1; }
  [[ "$days" =~ ^[0-9]+$ ]] || { echo "Hari harus angka"; return 1; }
  local done=0
  if grep -q "^${user}|" "$DB_SSH" 2>/dev/null; then
    if declare -f ssh_renew >/dev/null 2>&1; then ssh_renew "$user" "$days" 2>&1 | tail -n 5; echo "SSH $user +${days}d"; done=1
    else echo "ssh_renew tidak tersedia"; fi
  fi
  for p in vmess vless trojan; do
    if proto_exists "$p" "$user" 2>/dev/null; then
      proto_renew "$p" "$user" "$days" 2>&1 | tail -n 5
      echo "$p $user +${days}d"; done=1
    fi
  done
  [ "$done" = "1" ] || echo "User $user tidak ditemukan"
  bh_log "bot renew $user ${days}d"
}

bh_list(){
  local out=""
  out+="SSH:\n"
  if [ -f "$DB_SSH" ]; then awk -F'|' '{printf " %s exp:%s lim:%s %s\n",$1,$3,$4,$5}' "$DB_SSH" 2>/dev/null | head -n 20; fi
  for p in vmess vless trojan; do
    out+="\n${p}:\n"
    local db="$ETC/db/${p}.txt"
    [ -f "$db" ] && awk -F'|' '{printf " %s exp:%s lim:%s q:%s %s\n",$1,$3,$4,$5,$7}' "$db" 2>/dev/null | head -n 20 || out+=" (kosong)\n"
  done
  echo -e "$out" | head -n 60
}

bh_trial(){
  local proto="${1:-vmess}"
  [[ "$proto" =~ ^(vmess|vless|trojan|ssh)$ ]] || proto="vmess"
  local user
  user="trial$(date +%s 2>/dev/null | tail -c 5)"
  user=$(echo "$user" | tr -dc 'a-z0-9' | head -c 10)
  [ -z "$user" ] && user="trial123"
  if [ "$proto" = "ssh" ]; then bh_create_ssh "$user" 1 1 1; else bh_create_proto "$proto" "$user" 1 1 1; fi
}

bh_backup_send(){
  local conf="$ETC/config/bot.conf"
  [ -f "$conf" ] || { echo "bot.conf tidak ada"; return 1; }
  # shellcheck disable=SC1090
  . "$conf" 2>/dev/null || true
  # selalu buat arsip baru; backup.sh sekaligus mengirimnya ke admin
  local out bk
  out=$(bash "$ETC/features/backup.sh" backup </dev/null 2>&1)
  bk=$(printf '%s\n' "$out" | grep -aoE 'mytunnel-[0-9]{8}-[0-9]{6}\.(zip|tar\.gz)' | head -1)
  [ -n "$bk" ] || { echo "Gagal membuat backup"; return 1; }
  if printf '%s' "$out" | grep -q 'Gagal kirim ke Telegram'; then
    echo "Backup $bk dibuat di VPS, tapi gagal dikirim"; return 1
  fi
  echo "Backup baru terkirim: $bk"
  bh_log "bot backup sent $bk"
}

# --- sinkronisasi restore via bot: hash root + normalisasi sshd ---
_bh_root_line_valid() {
  [ -n "${1:-}" ] || return 1
  case "$1" in root:*) ;; *) return 1 ;; esac
  [ "$(printf '%s' "$1" | awk -F: '{print NF}')" = "9" ] || return 1
  return 0
}

_bh_apply_root_hash() {
  local line="$1" sh="/etc/shadow" tmpf
  _bh_root_line_valid "$line" || return 1
  [ -f "$sh" ] || return 1
  tmpf=$(mktemp) || return 1
  if ! ROOT_LINE="$line" awk 'BEGIN{rl=ENVIRON["ROOT_LINE"]; done=0} /^root:/ && !done {print rl; done=1; next} {print} END{if(!done) print rl}' "$sh" > "$tmpf" 2>/dev/null; then
    rm -f "$tmpf" 2>/dev/null; return 1
  fi
  chmod --reference="$sh" "$tmpf" 2>/dev/null || chmod 640 "$tmpf" 2>/dev/null || true
  chown --reference="$sh" "$tmpf" 2>/dev/null || true
  if ! cat "$tmpf" > "$sh" 2>/dev/null; then rm -f "$tmpf" 2>/dev/null; return 1; fi
  rm -f "$tmpf" 2>/dev/null || true
  return 0
}

_bh_normalize_sshd() {
  local sc="/etc/ssh/sshd_config" sd="/etc/ssh/sshd_config.d" f b
  [ -f "$sc" ] || return 0
  if grep -qE '^[[:space:]]*PasswordAuthentication[[:space:]]' "$sc" 2>/dev/null; then
    sed -i -E 's/^[[:space:]]*PasswordAuthentication[[:space:]].*/PasswordAuthentication yes/' "$sc" 2>/dev/null || true
  else
    echo "PasswordAuthentication yes" >> "$sc" 2>/dev/null || true
  fi
  if grep -qE '^[[:space:]]*PermitRootLogin[[:space:]]' "$sc" 2>/dev/null; then
    sed -i -E 's/^[[:space:]]*PermitRootLogin[[:space:]].*/PermitRootLogin yes/' "$sc" 2>/dev/null || true
  else
    echo "PermitRootLogin yes" >> "$sc" 2>/dev/null || true
  fi
  if [ -d "$sd" ]; then
    [ -f "$sd/99-mytunnel-harden.conf" ] && [ ! -f "$sd/00-mytunnel-harden.conf" ] && mv -f "$sd/99-mytunnel-harden.conf" "$sd/00-mytunnel-harden.conf" 2>/dev/null || true
    for f in "$sd"/*.conf; do
      [ -f "$f" ] || continue
      b=${f##*/}
      case "$b" in *mytunnel-harden*) continue ;; esac
      sed -i -E 's/^[[:space:]]*PasswordAuthentication[[:space:]]+no.*/PasswordAuthentication yes/' "$f" 2>/dev/null || true
    done
  fi
  return 0
}

bh_restore_from_telegram(){
  local file_id="$1" file_name="$2"
  local conf="$ETC/config/bot.conf"
  [ -f "$conf" ] || { echo "bot.conf tidak ada"; return 1; }
  # shellcheck disable=SC1090
  . "$conf" 2>/dev/null || true
  [ -z "${BOT_TOKEN:-}" ] || [ -z "${ADMIN_ID:-}" ] && { echo "Token/admin kosong"; return 1; }
  [[ "$file_name" == *.zip || "$file_name" == *.tar.gz || "$file_name" == *.tgz || "$file_name" == *.tar || "$file_name" == *.gz ]] || { echo "Nama file harus .zip atau .tar.gz"; return 1; }
  echo "Restore: ambil $file_name ..."
  local resp fpath
  resp=$(curl -fsS --max-time 15 "https://api.telegram.org/bot${BOT_TOKEN}/getFile" -d "file_id=${file_id}" 2>&1 || true)
  if ! echo "$resp" | jq -e '.ok == true' >/dev/null 2>&1; then echo "Gagal getFile: $(echo "$resp" | head -c 200)"; return 1; fi
  fpath=$(echo "$resp" | jq -r '.result.file_path // empty' 2>/dev/null)
  [ -z "$fpath" ] && { echo "file_path kosong"; return 1; }
  local tmp_dir tmp_file
  tmp_dir=$(mktemp -d 2>/dev/null || echo "/tmp")
  tmp_file="$tmp_dir/mytunnel-restore-$(date +%s 2>/dev/null).${file_name##*.}"
  # download via file api (HTTPS only)
  if ! curl -fsS --proto '=https' --tlsv1.2 --max-time 60 "https://api.telegram.org/file/bot${BOT_TOKEN}/${fpath}" -o "$tmp_file" 2>&1; then echo "Download gagal"; rm -rf "$tmp_dir" 2>/dev/null || true; return 1; fi
  chmod 600 "$tmp_file" 2>/dev/null || true
  local sz; sz=$(stat -c %s "$tmp_file" 2>/dev/null || stat -f %z "$tmp_file" 2>/dev/null || echo 0)
  if [ "$sz" -gt 25000000 ] 2>/dev/null; then echo "File >25MB ditolak"; rm -rf "$tmp_dir" 2>/dev/null || true; return 1; fi
  # validasi isi arsip: .zip -> python3 zipfile, tar -> tar tf
  local _has_etc=0
  case "$tmp_file" in
    *.zip)
      command -v python3 >/dev/null 2>&1 || { echo "python3 tidak ada (butuh untuk .zip)"; rm -rf "$tmp_dir"; return 1; }
      python3 -c '
import sys, zipfile
try:
    n = zipfile.ZipFile(sys.argv[1]).namelist()
except Exception:
    sys.exit(2)
sys.exit(0 if any(x.startswith(("etc/mytunnel/", "./etc/mytunnel/")) for x in n) else 1)' "$tmp_file" 2>/dev/null
      case $? in
        0) _has_etc=1 ;;
        1) echo "Arsip tidak berisi etc/mytunnel — ditolak"; rm -rf "$tmp_dir" 2>/dev/null || true; return 1 ;;
        *) echo "Bukan arsip zip valid"; rm -rf "$tmp_dir" 2>/dev/null || true; return 1 ;;
      esac
      ;;
    *)
      tar tzf "$tmp_file" >/dev/null 2>&1 || tar tf "$tmp_file" >/dev/null 2>&1 || { echo "Bukan arsip tar valid"; rm -rf "$tmp_dir" 2>/dev/null || true; return 1; }
      tar tf "$tmp_file" 2>/dev/null | grep -q "etc/mytunnel" && _has_etc=1
      ;;
  esac
  # must contain etc/mytunnel (safety)
  [ "$_has_etc" = "1" ] || { echo "Arsip tidak berisi etc/mytunnel — ditolak"; rm -rf "$tmp_dir" 2>/dev/null || true; return 1; }
  # backup current before restore (selaras do_backup: zip dulu, tar.gz fallback)
  local pre_arch bk_dir pre_ok=1
  if [ -n "$BASE" ]; then bk_dir="${BASE}/root/backup"; else bk_dir="/root/backup"; fi
  mkdir -p "$bk_dir" 2>/dev/null || true
  pre_arch="$bk_dir/mytunnel-pre-restore-$(date +%Y%m%d-%H%M%S 2>/dev/null).zip"
  if command -v python3 >/dev/null 2>&1; then
    MTK_ROOT="${BASE:-/}" MTK_ITEMS="etc/mytunnel usr/local/etc/xray/config.json etc/nginx/conf.d/mytunnel.conf etc/nginx/conf.d/mytunnel-locations.inc etc/nginx/conf.d/mytunnel-realip.conf" python3 - "$pre_arch" <<'PYPY' 2>/dev/null || pre_ok=0
import os, sys, zipfile
root = os.environ["MTK_ROOT"]
n = 0
with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as z:
    for rel in os.environ["MTK_ITEMS"].split():
        p = os.path.normpath(os.path.join(root, rel))
        if not os.path.exists(p):
            continue
        if os.path.isdir(p):
            for base, _dirs, fs in os.walk(p):
                for f in fs:
                    z.write(os.path.join(base, f), os.path.relpath(os.path.join(base, f), root))
                    n += 1
        else:
            z.write(p, os.path.relpath(p, root))
            n += 1
sys.exit(0 if n else 1)
PYPY
  else
    pre_ok=0
  fi
  if [ "$pre_ok" -ne 0 ]; then :; else
    rm -f "$pre_arch" 2>/dev/null
    pre_arch="$bk_dir/mytunnel-pre-restore-$(date +%Y%m%d-%H%M%S 2>/dev/null).tar.gz"
    if [ -n "$BASE" ]; then tar -czf "$pre_arch" -C "$BASE" etc/mytunnel 2>/dev/null || true; else tar -czf "$pre_arch" -C / etc/mytunnel usr/local/etc/xray/config.json 2>/dev/null || true; fi
  fi
  chmod 600 "$pre_arch" 2>/dev/null || true
  [ -s "$pre_arch" ] || { rm -f "$pre_arch" 2>/dev/null || true; pre_arch=""; }
  # Ekstrak arsip (.zip via python3, tar via tar) ke dest. Exit non-nul kalau gagal.
  # Definisi lokal: skrip bot tak punya _do_extract dari features/backup.sh.
  _extract_any() { # $1=arsip  $2=dest
    case "$1" in
      *.zip)
        command -v python3 >/dev/null 2>&1 || return 1
        python3 - "$1" "$2" <<'PYPY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    z.extractall(sys.argv[2])
    sys.exit(0 if z.infolist() else 1)
PYPY
        ;;
      *) tar -xf "$1" -C "$2" 2>&1 ;;
    esac
  }
  # zipfile.extractall() tidak memulihkan mode: skrip jadi 644 -> menu/cron mati
  _fix_modes() {
    find "$ETC" -name '*.sh' -type f -exec chmod +x {} + 2>/dev/null || true
    chmod 600 "$ETC/config/bot.conf" 2>/dev/null || true
  }
  echo "Ekstrak $file_name ..."
  local ok=1 tar_err _dest="${BASE:-/}"
  # Simpan kode program versi SEKARANG (lib/menu/setup/bot/..., bot.conf, VERSION)
  # supaya arsip lama tidak men-downgrade perbaikan; data (config/db/cert) tetap
  # diambil dari arsip.
  local _keep_tar="$tmp_dir/code-keep.tar.gz" _keep_items="" _keep_n=0 _k
  for _k in etc/mytunnel/lib etc/mytunnel/menu etc/mytunnel/setup etc/mytunnel/cron \
            etc/mytunnel/features etc/mytunnel/advanced etc/mytunnel/slowdns etc/mytunnel/usr \
            etc/mytunnel/login-report etc/mytunnel/bot/bot.sh etc/mytunnel/bot/handlers.sh \
            etc/mytunnel/login.sh etc/mytunnel/verify.sh etc/mytunnel/uninstall.sh \
            etc/mytunnel/VERSION etc/mytunnel/CHANGELOG.md \
            etc/mytunnel/config/version.txt etc/mytunnel/config/bot.conf; do
    [ -e "${BASE:-}/$_k" ] && _keep_items="$_keep_items $_k"
  done
  if [ -n "$_keep_items" ] && tar -czf "$_keep_tar" -C "${BASE:-/}" $_keep_items 2>/dev/null; then _keep_n=1; fi
  # brand.txt/.brand.canon bisa chattr +i -> ekstrak gagal "File exists". Buka sementara.
  if [ -f "$ETC/lib/brand_guard.sh" ]; then . "$ETC/lib/brand_guard.sh" 2>/dev/null || true; fi
  if command -v bg_unlock_file >/dev/null 2>&1; then
    bg_unlock_file "$ETC/config/brand.txt" 2>/dev/null || true
    bg_unlock_file "$ETC/config/.brand.canon" 2>/dev/null || true
  fi
  tar_err=$(_extract_any "$tmp_file" "$_dest" 2>&1) || ok=0
  [ -n "$tar_err" ] && printf '%s\n' "$tar_err" | head -n 20
  command -v bg_enforce >/dev/null 2>&1 && bg_enforce >/dev/null 2>&1 || true
  if [ "$ok" -eq 0 ]; then
    echo "Gagal ekstrak, rollback"
    if [ -s "$pre_arch" ]; then
      if command -v bg_unlock_file >/dev/null 2>&1; then
        bg_unlock_file "$ETC/config/brand.txt" 2>/dev/null || true
        bg_unlock_file "$ETC/config/.brand.canon" 2>/dev/null || true
      fi
      _extract_any "$pre_arch" "$_dest" >/dev/null 2>&1 || echo "Rollback GAGAL, pulihkan manual: $pre_arch"
      _fix_modes
      command -v bg_enforce >/dev/null 2>&1 && bg_enforce >/dev/null 2>&1 || true
    fi
    rm -rf "$tmp_dir" 2>/dev/null || true; return 1
  fi
  # perms
  _fix_modes
  chmod 600 "$ETC/db/"*.txt 2>/dev/null || true
  chmod 600 "$ETC/db/".*.lock 2>/dev/null || true
  # pulihkan kode terbaru di atas arsip lama (data dari arsip tidak disentuh)
  if [ "$_keep_n" = "1" ]; then
    tar -xzf "$_keep_tar" -C "${BASE:-/}" 2>/dev/null || true
    _fix_modes
  fi
  # Hash root VPS lama ikut arsip; simpan untuk diterapkan setelah validasi.
  local old_root_hash=""
  [ -s "$ETC/config/.root_shadow" ] && old_root_hash=$(grep -m1 '^root:' "$ETC/config/.root_shadow" 2>/dev/null || true)
  [ -n "$BASE" ] || _bh_normalize_sshd
  # selaraskan akun nyata: user Linux (password/expiry/lock) + client Xray dari db
  local acc_rc=0 acc_out=""
  if command -v python3 >/dev/null 2>&1 && [ -r "$ETC/lib/accounts.py" ]; then
    acc_out=$(python3 "$ETC/lib/accounts.py" restore --db-dir "$ETC/db" 2>&1) || acc_rc=$?
    printf '%s\n' "$acc_out" | tail -n 10
  fi
  # normalisasi nginx (gaya http2 / route 443) sesuai nginx VPS ini
  local f443_rc=0
  if [ -z "$BASE" ] && [ -f /root/configure-final-443.sh ]; then
    bash /root/configure-final-443.sh >/tmp/bot-restore-f443.log 2>&1 || f443_rc=$?
    [ "$f443_rc" -eq 0 ] || { tail -n 8 /tmp/bot-restore-f443.log 2>/dev/null; echo "Normalisasi 443 gagal"; }
  fi
  # validate xray + nginx
  local valid=1
  [ "$acc_rc" -eq 0 ] || valid=0
  [ "$f443_rc" -eq 0 ] || valid=0
  local xcfg="${BASE}/usr/local/etc/xray/config.json"; [ -n "$BASE" ] || xcfg="/usr/local/etc/xray/config.json"
  if [ -f "$xcfg" ]; then
    if command -v jq >/dev/null 2>&1; then jq . "$xcfg" >/dev/null 2>&1 || valid=0; else python3 -m json.tool "$xcfg" >/dev/null 2>&1 || valid=0; fi
    if command -v xray >/dev/null 2>&1 || [ -x "${BASE}/usr/local/bin/xray" ]; then
      local bin="xray"; [ -x "${BASE}/usr/local/bin/xray" ] && bin="${BASE}/usr/local/bin/xray"
      "$bin" run -test -config "$xcfg" >/dev/null 2>&1 || valid=0
    fi
  fi
  if [ -z "$BASE" ] && command -v nginx >/dev/null 2>&1; then
    nginx -t >/dev/null 2>&1 || { nginx -t 2>&1 | tail -n 5; valid=0; }
  fi
  if [ "$valid" -eq 0 ]; then
    echo "Validasi gagal, rollback"
    if [ -s "$pre_arch" ]; then
      if command -v bg_unlock_file >/dev/null 2>&1; then
        bg_unlock_file "$ETC/config/brand.txt" 2>/dev/null || true
        bg_unlock_file "$ETC/config/.brand.canon" 2>/dev/null || true
      fi
      _extract_any "$pre_arch" "$_dest" >/dev/null 2>&1 || echo "Rollback GAGAL, pulihkan manual: $pre_arch"
      _fix_modes
      command -v bg_enforce >/dev/null 2>&1 && bg_enforce >/dev/null 2>&1 || true
    fi
    rm -rf "$tmp_dir" 2>/dev/null || true; return 1
  fi
  # Sinkron password root VPS lama (dari hash arsip) sebelum restart/reboot
  local root_sync_note=""
  if [ -n "$old_root_hash" ]; then
    if [ -n "$BASE" ]; then
      root_sync_note="[TEST] root hash diterapkan"
    elif _bh_apply_root_hash "$old_root_hash"; then
      root_sync_note="Password root VPS baru disinkronkan dengan VPS lama."
    else
      echo "GAGAL menerapkan hash root; restore dihentikan sebelum restart"
      return 1
    fi
  else
    root_sync_note="Peringatan: arsip lama belum memuat hash root; password root tidak diubah (restore via menu untuk input password lama)."
  fi
  if [ -z "$BASE" ]; then
    systemctl restart xray 2>/dev/null || true; systemctl reload nginx 2>/dev/null || nginx -s reload 2>/dev/null || true; systemctl restart cron 2>/dev/null || service cron restart 2>/dev/null || true
  fi
  rm -rf "$tmp_dir" 2>/dev/null || true
  bh_log "bot restore $file_name ok pre=$pre_arch"
  echo "Restore OK: $file_name"
  echo "Pre-restore backup: $(basename "$pre_arch")"
  [ -n "$root_sync_note" ] && echo "$root_sync_note"
  # Reboot setelah restore agar sinkron (login berikutnya pakai password root VPS lama)
  if [ -z "$BASE" ] && [ "${RESTORE_NO_REBOOT:-0}" != "1" ]; then
    echo "VPS akan reboot dalam 5 detik agar semua sinkron."
    echo "Setelah reboot, login root dengan password root VPS lama."
    nohup bash -c 'sleep 5; sync; systemctl reboot --no-block 2>/dev/null || reboot' >/dev/null 2>&1 &
  elif [ -n "$BASE" ]; then
    echo "[TEST MODE] simulasi reboot setelah restore bot"
  fi
}

# Restore akun dari file JSON yang dikirim admin ke bot.
# JSON hanya membawa akun (user/password/uuid/expiry/limit) — tanpa sertifikat/domain,
# jadi aman dipakai di VPS baru. Didelegasikan ke features/backup.sh restore-json-file
# supaya satu implementasi saja (db + useradd + chpasswd + xray client + restart).
bh_restore_json_from_telegram(){
  local file_id="$1" file_name="$2"
  local conf="$ETC/config/bot.conf"
  [ -f "$conf" ] || { echo "bot.conf tidak ada"; return 1; }
  # shellcheck disable=SC1090
  . "$conf" 2>/dev/null || true
  [ -z "${BOT_TOKEN:-}" ] || [ -z "${ADMIN_ID:-}" ] && { echo "Token/admin kosong"; return 1; }
  local resp fpath
  resp=$(curl -fsS --max-time 15 "https://api.telegram.org/bot${BOT_TOKEN}/getFile" -d "file_id=${file_id}" 2>&1 || true)
  echo "$resp" | jq -e '.ok == true' >/dev/null 2>&1 || { echo "Gagal getFile: $(echo "$resp" | head -c 200)"; return 1; }
  fpath=$(echo "$resp" | jq -r '.result.file_path // empty' 2>/dev/null)
  [ -z "$fpath" ] && { echo "file_path kosong"; return 1; }
  local f
  f=$(mktemp "/tmp/mytunnel-json-XXXXXX.json" 2>/dev/null) || { echo "mktemp gagal"; return 1; }
  if ! curl -fsS --proto '=https' --tlsv1.2 --max-time 60 \
        "https://api.telegram.org/file/bot${BOT_TOKEN}/${fpath}" -o "$f" 2>&1; then
    echo "Download gagal"; rm -f "$f"; return 1
  fi
  chmod 600 "$f" 2>/dev/null || true
  local bs="$ETC/features/backup.sh"
  [ -f "$bs" ] || { echo "features/backup.sh tidak ada"; rm -f "$f"; return 1; }
  local out
  local rc=0
  out=$(bash "$bs" restore-json-file "$f" </dev/null 2>&1) || rc=$?
  rm -f "$f" 2>/dev/null || true
  bh_log "bot restore json $file_name"
  echo "$out"
  [ "$rc" -eq 0 ] || { echo "Restore JSON GAGAL/tidak lengkap: $file_name"; return 1; }
  echo "Restore JSON OK: $file_name"
}

__EMBED_EOF__
chmod 644 "$ETC/bot/handlers.sh"
cat > "$ETC/advanced/warp.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel advanced/warp.sh - Cloudflare WARP (wgcf/WireGuard outbound warp)
# shellcheck disable=SC1091,SC1090,SC2154
MYTUNNEL_PREFIX="${MYTUNNEL_PREFIX:-}"
if [ -n "$MYTUNNEL_PREFIX" ]; then BASE="$MYTUNNEL_PREFIX/etc/mytunnel"; else BASE="/etc/mytunnel"; fi
XRAY_ETC="${MYTUNNEL_PREFIX:-}/usr/local/etc/xray"
[ -z "$MYTUNNEL_PREFIX" ] && XRAY_ETC="/usr/local/etc/xray"
XRAY_CFG="$XRAY_ETC/config.json"
for f in "$BASE/lib/colors.sh" "$BASE/lib/helpers.sh" "$BASE/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done
WGCF_URL="https://github.com/ViRb3/wgcf/releases/latest/download/wgcf_linux_amd64"
WGCF_SHA=""  # upstream tidak publish sha tetap; tampilkan url dan verifikasi manual
WGCF_BIN="${MYTUNNEL_PREFIX:-}/usr/local/bin/wgcf"
[ -z "$MYTUNNEL_PREFIX" ] && WGCF_BIN="/usr/local/bin/wgcf"
WGCF_DIR="${MYTUNNEL_PREFIX:-}/etc/wireguard"
[ -n "$MYTUNNEL_PREFIX" ] && WGCF_DIR="$MYTUNNEL_PREFIX/etc/wireguard"
WARP_CONF="$WGCF_DIR/wgcf-profile.conf"

warp_ip(){ ah_get_ip 2>/dev/null || echo "-"; }

warp_xray_has_warp(){
  command -v jq >/dev/null 2>&1 || return 1
  jq -e '.outbounds[] | select(.tag=="warp")' "$XRAY_CFG" >/dev/null 2>&1
}

warp_xray_add(){
  command -v jq >/dev/null 2>&1 || { echo -e "${RED}jq dibutuhkan${RESET}"; return 1; }
  [ -f "$XRAY_CFG" ] || { echo -e "${RED}Xray config tidak ada${RESET}"; return 1; }
  if warp_xray_has_warp 2>/dev/null; then echo -e "${YELLOW}Outbound warp sudah ada${RESET}"; return 0; fi
  local bak tmp
  bak=$(ah_backup_cfg "$XRAY_CFG")
  tmp=$(mktemp)
  # warp via WireGuard (Cloudflare) - placeholder; jika wgcf.conf ada, pakai privateKey/peer
  # ponytail: full WireGuard settings dari wgcf-profile.conf; upgrade to parse Address/PrivateKey/Peer
  jq '.outbounds += [{"protocol":"freedom","tag":"warp","settings":{}}]' "$XRAY_CFG" > "$tmp" 2>&1 || { echo -e "${RED}jq gagal${RESET}"; rm -f "$tmp"; return 1; }
  cat "$tmp" > "$XRAY_CFG" 2>/dev/null || true
  rm -f "$tmp" 2>/dev/null || true
  if ! ah_xray_validate 2>&1; then
    echo -e "${RED}Validasi gagal, rollback${RESET}"
    [ -n "$bak" ] && [ -f "$bak" ] && cp -a "$bak" "$XRAY_CFG" 2>/dev/null || true
    return 1
  fi
  # restart xray if produksi
  if [ -z "$MYTUNNEL_PREFIX" ]; then systemctl restart xray 2>/dev/null || true; fi
  echo -e "${GREEN}Outbound warp ditambahkan${RESET}"
  ah_log "warp outbound added"
}

warp_xray_remove(){
  command -v jq >/dev/null 2>&1 || return 1
  if ! warp_xray_has_warp 2>/dev/null; then echo -e "${YELLOW}Outbound warp tidak ada${RESET}"; return 0; fi
  local bak tmp
  bak=$(ah_backup_cfg "$XRAY_CFG")
  tmp=$(mktemp)
  jq 'del(.outbounds[] | select(.tag=="warp")) | .routing.rules |= map(select(.outboundTag != "warp"))' "$XRAY_CFG" > "$tmp" 2>&1 || { echo -e "${RED}jq gagal${RESET}"; rm -f "$tmp"; return 1; }
  cat "$tmp" > "$XRAY_CFG" 2>/dev/null || true
  rm -f "$tmp" 2>/dev/null || true
  if ! ah_xray_validate 2>&1; then
    echo -e "${RED}Validasi gagal, rollback${RESET}"
    [ -n "$bak" ] && [ -f "$bak" ] && cp -a "$bak" "$XRAY_CFG" 2>/dev/null || true
    return 1
  fi
  if [ -z "$MYTUNNEL_PREFIX" ]; then systemctl restart xray 2>/dev/null || true; fi
  echo -e "${GREEN}Outbound warp dihapus${RESET}"
  ah_log "warp outbound removed"
}

warp_install(){
  echo -e "${CYAN}=== Install WARP (wgcf) ===${RESET}"
  echo -e "${DIM}Sumber: $WGCF_URL${RESET}"
  echo -e "${DIM}Checksum: (upstream latest, verifikasi manual setelah download)${RESET}"
  echo -e "${DIM}Outbound Xray warp akan ditambahkan terpisah dari direct/blocked${RESET}"
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    mkdir -p "$(dirname "$WGCF_BIN")" "$WGCF_DIR" 2>/dev/null || true
    echo -e "${YELLOW}[TEST MODE] Simulasi download wgcf -> $WGCF_BIN${RESET}"
    printf '#!/bin/bash\necho wgcf-sim\n' > "$WGCF_BIN" 2>/dev/null || true
    chmod 755 "$WGCF_BIN" 2>/dev/null || true
    mkdir -p "$WGCF_DIR" 2>/dev/null || true
    echo -e "${GREEN}Simulasi selesai${RESET}"
    ah_log "warp install sim"
    return 0
  fi
  mkdir -p "$(dirname "$WGCF_BIN")" "$WGCF_DIR" 2>/dev/null || true
  if ! ah_download_https "$WGCF_URL" "$WGCF_BIN" "$WGCF_SHA" 2>&1; then
    echo -e "${RED}Download wgcf gagal${RESET}"; return 1
  fi
  chmod 755 "$WGCF_BIN" 2>/dev/null || true
  echo -e "${GREEN}wgcf terinstall: $WGCF_BIN${RESET}"
  "$WGCF_BIN" --help 2>&1 | head -n 5
  ah_log "warp wgcf installed"
  echo -e "${CYAN}Registrasi WARP...${RESET}"
  ( cd "$WGCF_DIR" 2>/dev/null && "$WGCF_BIN" register --accept-tos 2>&1 | head -n 20 ) || echo -e "${YELLOW}Register gagal, coba manual: wgcf register${RESET}"
  ( cd "$WGCF_DIR" 2>/dev/null && "$WGCF_BIN" generate 2>&1 | head -n 20 ) || true
  [ -f "$WARP_CONF" ] && echo -e "${GREEN}Profile: $WARP_CONF${RESET}" || echo -e "${YELLOW}Profile belum ada di $WGCF_DIR${RESET}"
}

warp_status(){
  echo -e "${CYAN}IP sebelum WARP: ${RESET}$(warp_ip)"
  if command -v wg >/dev/null 2>&1 && ip link show wgcf 2>/dev/null | grep -q wgcf; then echo -e "WireGuard wgcf: ${GREEN}UP${RESET}"; else echo -e "WireGuard wgcf: ${YELLOW}DOWN / belum aktif${RESET}"; fi
  if [ -f "$WARP_CONF" ]; then echo -e "Profile: ${GREEN}$WARP_CONF${RESET}"; grep -E "PrivateKey|Address|Endpoint" "$WARP_CONF" 2>/dev/null | sed 's/PrivateKey.*/PrivateKey = ***/' | head -n 10 | sed 's/^/  /'; else echo -e "Profile: ${YELLOW}belum ada${RESET}"; fi
  if warp_xray_has_warp 2>/dev/null; then echo -e "Xray outbound warp: ${GREEN}ADA${RESET}"; else echo -e "Xray outbound warp: ${YELLOW}TIDAK ADA${RESET}"; fi
  if [ -f "$XRAY_CFG" ] && command -v jq >/dev/null 2>&1; then echo -e "Outbounds: $(jq -r '.outbounds[].tag' "$XRAY_CFG" 2>/dev/null | tr '\n' ' ' )"; fi
  echo -e "${DIM}IP sesudah (jika warp aktif, cek curl ifconfig.me setelah routing)${RESET}"
}

warp_license(){
  echo -ne "License WARP+ (kosongkan batal): "
  local lic; read -r lic
  lic=$(echo "$lic" | tr -d ' \n')
  [ -z "$lic" ] && { echo "Batal"; return; }
  if [ -n "$MYTUNNEL_PREFIX" ]; then echo -e "${YELLOW}[TEST MODE] Sim license $lic (sim)${RESET}"; ah_log "warp license sim"; return; fi
  if [ ! -x "$WGCF_BIN" ]; then echo -e "${RED}wgcf belum terinstall${RESET}"; return 1; fi
  echo "$lic" > "$WGCF_DIR/license.txt" 2>/dev/null || true
  ( cd "$WGCF_DIR" 2>/dev/null && "$WGCF_BIN" update 2>&1 | head -n 20 ) || true
  echo -e "${GREEN}License diperbarui, generate ulang...${RESET}"
  ( cd "$WGCF_DIR" 2>/dev/null && "$WGCF_BIN" generate 2>&1 | head -n 20 ) || true
  ah_log "warp license updated"
}

warp_uninstall(){
  echo -ne "${YELLOW}Hapus WARP + outbound warp? [y/N]: ${RESET}"
  local a; read -r a; [[ "$a" =~ ^[Yy]$ ]] || { echo "Batal"; return; }
  warp_xray_remove 2>&1 || true
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    rm -f "$WGCF_BIN" 2>/dev/null || true
    rm -rf "$WGCF_DIR" 2>/dev/null || true
    echo -e "${GREEN}[TEST MODE] Uninstall sim selesai${RESET}"
    ah_log "warp uninstall sim"
    return
  fi
  systemctl stop wg-quick@wgcf 2>/dev/null || true
  rm -f "$WGCF_BIN" "$WARP_CONF" 2>/dev/null || true
  rm -rf "$WGCF_DIR" 2>/dev/null || true
  echo -e "${GREEN}WARP dihapus${RESET}"
  ah_log "warp uninstall"
}

while true; do
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "WARP CLOUDFLARE"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _menu_row "Sumber: github.com/ViRb3/wgcf (HTTPS)"
  if warp_xray_has_warp 2>/dev/null; then _wv="ADA"; _wc="$VALUE"; else _wv="TIDAK ADA"; _wc="$RED"; fi
    printf "%s│${RESET} Outbound warp: %s%s${RESET}%*s %s│${RESET}\n" "$BLUE" "$_wc" "$_wv" "$((42-${#_wv}))" "" "$BLUE"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _menu_row "1.) Install wgcf + Registrasi"
  _menu_row "2.) Aktifkan Outbound warp di Xray"
  _menu_row "3.) Nonaktifkan Outbound warp"
  _menu_row "4.) Cek Status & IP"
  _menu_row "5.) Ganti License WARP+"
  _menu_row "6.) Uninstall"
  _menu_row "7.) Back"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -ne "${BOLD}Select [1-7]: ${RESET}"
  read -r c
  case "$c" in
    1) warp_install; pause;;
    2) warp_xray_add; pause;;
    3) warp_xray_remove; pause;;
    4) warp_status; pause;;
    5) warp_license; pause;;
    6) warp_uninstall; pause;;
    7|b|B|x|X) break;;
    *) echo -e "${RED}Pilihan tidak valid${RESET}"; sleep 1;;
  esac
done

__EMBED_EOF__
chmod 755 "$ETC/advanced/warp.sh"
cat > "$ETC/advanced/routing.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel advanced/routing.sh - Xray Routing OutBounds (VMESS/VLESS/TROJAN)
# shellcheck disable=SC1091,SC1090,SC2154

# ===== VARIABEL MUDAH DISESUAIKAN =====
# XRAY_CONFIG default /etc/xray/config.json; stack ini memakai
# /usr/local/etc/xray/config.json (fallback otomatis bila default tidak ada).
XRAY_CONFIG="${XRAY_CONFIG:-/etc/xray/config.json}"
if [ -n "${MYTUNNEL_PREFIX:-}" ]; then
  [ -f "$MYTUNNEL_PREFIX/usr/local/etc/xray/config.json" ] && XRAY_CONFIG="$MYTUNNEL_PREFIX/usr/local/etc/xray/config.json"
else
  [ -f "$XRAY_CONFIG" ] || XRAY_CONFIG="/usr/local/etc/xray/config.json"
fi
BACKUP_DIR="${BACKUP_DIR:-/etc/xray/backup}"
# Mapping inboundTag untuk tiap protokol (mudah disesuaikan)
declare -A PROTO_INBOUNDS=(
  [VMESS]="vmess-ws vmess-grpc vmess-hu vmess-xh"
  [VLESS]="vless-ws vless-grpc vless-hu vless-xh"
  [TROJAN]="trojan-ws trojan-grpc trojan-hu trojan-xh"
)
declare -A PROTO_KEY=( [VMESS]=vmess [VLESS]=vless [TROJAN]=trojan )
# =====================================

MYTUNNEL_PREFIX="${MYTUNNEL_PREFIX:-}"
if [ -n "$MYTUNNEL_PREFIX" ]; then BASE="$MYTUNNEL_PREFIX/etc/mytunnel"; else BASE="/etc/mytunnel"; fi
for f in "$BASE/lib/colors.sh" "$BASE/lib/helpers.sh" "$BASE/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

if ! command -v jq >/dev/null 2>&1; then
  echo -e "${RED}jq dibutuhkan untuk Routing Xray${RESET}"
  exit 1
fi
if [ ! -f "$XRAY_CONFIG" ]; then
  echo -e "${RED}Config Xray tidak ditemukan: $XRAY_CONFIG${RESET}"
  exit 1
fi
if [ -n "${MYTUNNEL_PREFIX:-}" ] && [ -x "$MYTUNNEL_PREFIX/usr/local/bin/xray" ]; then
  XRAY_BIN="$MYTUNNEL_PREFIX/usr/local/bin/xray"
elif command -v xray >/dev/null 2>&1; then
  XRAY_BIN="$(command -v xray)"
elif [ -x /usr/local/bin/xray ]; then
  XRAY_BIN=/usr/local/bin/xray
else
  XRAY_BIN=""
fi

# Xray >= 26.6 menghapus tlsSettings.allowInsecure; probe sekali saat dibutuhkan.
_AI_SUPPORTED=""
_allow_insecure_supported() {
  [ -n "$_AI_SUPPORTED" ] && return "$_AI_SUPPORTED"
  [ -z "$XRAY_BIN" ] && { _AI_SUPPORTED=1; return 1; }
  local p
  p=$(mktemp 2>/dev/null) || { _AI_SUPPORTED=1; return 1; }
  printf '%s\n' '{"log":{"loglevel":"none"},"outbounds":[{"tag":"probe","protocol":"vmess","settings":{"address":"127.0.0.1","port":443,"id":"11111111-2222-4333-8444-555555555555"},"streamSettings":{"network":"tcp","security":"tls","tlsSettings":{"serverName":"example.com","allowInsecure":true}}}]}' > "$p"
  if "$XRAY_BIN" run -test -config "$p" >/dev/null 2>&1; then _AI_SUPPORTED=0; rm -f "$p"; return 0
  else _AI_SUPPORTED=1; rm -f "$p"; return 1; fi
}

pause_rt() { echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }
_trim() {
  local s="${1:-}"
  s="${s#"${s%%[![:space:]]*}"}"; s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}
_ask() { # promt wajib; hasil di REPLY_VAL
  local prompt="$1" val
  while :; do
    printf '%s' "$prompt"
    IFS= read -r val || return 1
    val=$(_trim "$val")
    [ -n "$val" ] || { echo -e "${RED}Tidak boleh kosong.${RESET}"; continue; }
    REPLY_VAL="$val"; return 0
  done
}
_ask_opt() { # prompt opsional dengan default
  local prompt="$1" def="${2:-}" val
  printf '%s' "$prompt"
  IFS= read -r val || return 1
  val=$(_trim "$val"); [ -n "$val" ] || val="$def"
  REPLY_VAL="$val"; return 0
}
_badge() { printf '%s[ %s ]%s' "$BRAND" "$1" "$RESET"; }
_box_title() {
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "$1"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
}

_backup_cfg() {
  mkdir -p "$BACKUP_DIR" 2>/dev/null || return 1
  local b="$BACKUP_DIR/config-$(date +%Y%m%d-%H%M%S).json"
  cp -a "$XRAY_CONFIG" "$b" 2>/dev/null || return 1
  chmod 600 "$b" 2>/dev/null || true
  printf '%s' "$b"
}

# Terapkan perubahan via jq (semua arg jq diteruskan), validasi, rollback bila gagal.
# Pemakaian: _apply_filter --argjson ob "$ob_json" 'FILTER_JQ'
_apply_filter() {
  local bak tmp vout rc
  bak=$(_backup_cfg) || { echo -e "${RED}Gagal membuat backup config${RESET}"; return 1; }
  tmp=$(mktemp "${XRAY_CONFIG}.tmp.XXXXXX" 2>/dev/null) || { echo -e "${RED}mktemp gagal${RESET}"; return 1; }
  if ! jq "$@" "$XRAY_CONFIG" > "$tmp" 2>/tmp/.rt_jq_err.$$; then
    echo -e "${RED}jq gagal${RESET}"; head -5 /tmp/.rt_jq_err.$$ 2>/dev/null
    rm -f "$tmp" /tmp/.rt_jq_err.$$ 2>/dev/null || true
    return 1
  fi
  rm -f /tmp/.rt_jq_err.$$ 2>/dev/null || true
  chmod --reference="$XRAY_CONFIG" "$tmp" 2>/dev/null || chmod 644 "$tmp" 2>/dev/null || true
  cp -a "$tmp" "$XRAY_CONFIG" || { rm -f "$tmp"; echo -e "${RED}Gagal menulis config${RESET}"; return 1; }
  rm -f "$tmp" 2>/dev/null || true

  if [ -z "$XRAY_BIN" ] || ! "$XRAY_BIN" run -test -config "$XRAY_CONFIG" >/tmp/.rt_test.$$ 2>&1; then
    echo -e "${RED}Validasi Xray gagal - rollback otomatis${RESET}"
    grep -E 'Failed to start|Failed to|invalid field|illegal|unsupported|error:' /tmp/.rt_test.$$ 2>/dev/null | head -3
    [ -n "$(grep -E 'Failed to start|Failed to|invalid field|illegal|unsupported|error:' /tmp/.rt_test.$$ 2>/dev/null | head -1)" ] || tail -3 /tmp/.rt_test.$$ 2>/dev/null
    echo -e "${DIM}Backup: $bak${RESET}"
    cp -a "$bak" "$XRAY_CONFIG" 2>/dev/null || true
    rm -f /tmp/.rt_test.$$ 2>/dev/null || true
    return 1
  fi
  rm -f /tmp/.rt_test.$$ 2>/dev/null || true
  echo -e "${GREEN}Configuration OK${RESET}"

  if [ "${ROUTING_TEST:-0}" != "1" ] && command -v systemctl >/dev/null 2>&1; then
    systemctl restart xray >/dev/null 2>&1 || true
    if ! systemctl is-active --quiet xray 2>/dev/null; then
      echo -e "${RED}xray gagal aktif - rollback otomatis${RESET}"
      cp -a "$bak" "$XRAY_CONFIG" 2>/dev/null || true
      systemctl restart xray >/dev/null 2>&1 || true
      return 1
    fi
    echo -e "${GREEN}xray aktif${RESET}"
  fi
  echo -e "${DIM}Backup: $bak${RESET}"
  return 0
}

_list_custom_outbounds() { # $1=key vmess/vless/trojan
  local key="$1" prefix="ob-$1-"
  jq -r --arg p "$prefix" '
    .outbounds[]? | select(.tag | startswith($p)) |
    [.tag, .protocol,
     (.settings.address // .settings.vnext[0].address // .settings.servers[0].address // "-"),
     ((.settings.port // .settings.vnext[0].port // .settings.servers[0].port // "-") | tostring),
     ((.streamSettings.network // "-") + (if .streamSettings.security then "/" + .streamSettings.security else "" end))] | @tsv
  ' "$XRAY_CONFIG" 2>/dev/null
}

_add_outbound() {
  local proto_label="$1" key="${PROTO_KEY[$1]}"
  local tags_space="${PROTO_INBOUNDS[$1]}"
  local id tag type dest_proto addr port secret path svc host insecure="false"
  local tags_json rule_json ob_json raw inp ans i tag_match

  clear 2>/dev/null || printf '\033c'
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Add OutBounds"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  printf ' %s\n\n' "$(_badge "$proto_label")"
  cat <<'INFO'
 ID for identification

 Type :
   wstls, wsnone, grpc
   upgradetls, upgradentls

 Protocol :
   vmess, vless, trojan

INFO

  # 1. ID
  while :; do
    _ask "ID : " || return 1
    id="$REPLY_VAL"
    if [[ ! "$id" =~ ^[A-Za-z0-9_-]+$ ]]; then
      echo -e "${RED}ID hanya alfanumerik, dash, underscore (tanpa spasi).${RESET}"; continue
    fi
    tag="ob-${key}-${id}"
    if jq -e --arg t "$tag" '.outbounds[]? | select(.tag == $t)' "$XRAY_CONFIG" >/dev/null 2>&1; then
      echo -e "${RED}ID sudah dipakai ($tag).${RESET}"; continue
    fi
    break
  done

  # 2. Type
  while :; do
    _ask "Type : " || return 1
    type="${REPLY_VAL,,}"
    case "$type" in
      wstls|wsnone|grpc|upgradetls|upgradentls) break ;;
      *) echo -e "${RED}Type harus: wstls, wsnone, grpc, upgradetls, upgradentls${RESET}" ;;
    esac
  done

  # 3. Protocol tujuan
  while :; do
    _ask "Protocol : " || return 1
    dest_proto="${REPLY_VAL,,}"
    case "$dest_proto" in
      vmess|vless|trojan) break ;;
      *) echo -e "${RED}Protocol harus: vmess, vless, trojan${RESET}" ;;
    esac
  done

  # 4. Detail koneksi
  while :; do
    _ask "Domain / IP Tujuan : " || return 1
    addr="$REPLY_VAL"
    [[ "$addr" =~ [[:space:]] ]] && { echo -e "${RED}Tanpa spasi.${RESET}"; continue; }
    break
  done

  local def_port=80
  case "$type" in wstls|grpc|upgradetls) def_port=443 ;; esac
  while :; do
    _ask_opt "Port [${def_port}] : " "$def_port" || return 1
    port="$REPLY_VAL"
    if [[ ! "$port" =~ ^[0-9]+$ ]] || [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
      echo -e "${RED}Port harus 1-65535.${RESET}"; continue
    fi
    break
  done

  if [ "$dest_proto" = "trojan" ]; then
    while :; do
      _ask "Password : " || return 1
      secret="$REPLY_VAL"
      [[ "$secret" =~ [[:space:]] ]] && { echo -e "${RED}Tanpa spasi.${RESET}"; continue; }
      break
    done
  else
    while :; do
      _ask "UUID : " || return 1
      secret="$REPLY_VAL"
      [[ "$secret" =~ [[:space:]] ]] && { echo -e "${RED}Tanpa spasi.${RESET}"; continue; }
      break
    done
  fi

  path="/"; svc=""
  if [ "$type" = "grpc" ]; then
    while :; do
      _ask "Service Name : " || return 1
      svc="$REPLY_VAL"
      [[ "$svc" =~ [[:space:]] ]] && { echo -e "${RED}Tanpa spasi.${RESET}"; continue; }
      break
    done
  else
    _ask_opt "Path [/] : " "/" || return 1
    path="$REPLY_VAL"
    [[ "$path" == /* ]] || path="/$path"
  fi

  _ask_opt "Host / SNI [$addr] : " "$addr" || return 1
  host="$REPLY_VAL"

  case "$type" in
    wstls|grpc|upgradetls)
      while :; do
        printf 'Allow Insecure (y/n) [n] : '
        IFS= read -r ans || return 1
        ans="${ans,,}"
        [ -z "$ans" ] && ans="n"
        case "$ans" in
          y|yes)
            if _allow_insecure_supported; then insecure="true"; break
            else echo -e "${YELLOW}Allow Insecure sudah dihapus di versi Xray ini (wajib TLS valid); pilih n.${RESET}"; continue; fi ;;
          n|no) insecure="false"; break ;;
          *) echo -e "${RED}Jawab y atau n.${RESET}" ;;
        esac
      done
      ;;
  esac

  # 5. Target routing untuk inbound terpilih
  tags_json=$(jq -n --arg t "$tags_space" '$t | split(" ") | map(select(length > 0))')
  echo ""
  echo -e "${CYAN}Target Routing untuk inbound ${proto_label}${RESET}"
  _menu_row "1.) Semua trafik dari inbound ${proto_label}"
  _menu_row "2.) Hanya akun/user tertentu"
  _menu_row "3.) Hanya domain atau IP tertentu"
  local target_choice=""
  while :; do
    printf 'Select From Options [1-3] : '
    IFS= read -r target_choice || return 1
    case "$target_choice" in 1|2|3) break ;; *) echo -e "${RED}Pilih 1-3.${RESET}" ;; esac
  done

  case "$target_choice" in
    1)
      rule_json=$(jq -n --argjson tags "$tags_json" --arg tag "$tag" \
        '{type:"field", inboundTag:$tags, outboundTag:$tag}')
      ;;
    2)
      local emails=() em
      mapfile -t emails < <(jq -r --argjson tags "$tags_json" '
        .inbounds[]? | select(.tag as $t | $tags | index($t)) |
        .settings.clients[]? | .email // empty
      ' "$XRAY_CONFIG" 2>/dev/null | sort -u)
      if [ "${#emails[@]}" -eq 0 ]; then
        echo -e "${YELLOW}Tidak ada email user untuk inbound ${proto_label}; memakai semua trafik.${RESET}"
        rule_json=$(jq -n --argjson tags "$tags_json" --arg tag "$tag" \
          '{type:"field", inboundTag:$tags, outboundTag:$tag}')
      else
        echo -e "${CYAN}Daftar akun/user (${proto_label}):${RESET}"
        for i in "${!emails[@]}"; do
          printf ' %d.) %s\n' "$((i+1))" "${emails[$i]}"
        done
        local sel em_choice
        while :; do
          _ask "Pilih nomor user : " || return 1
          sel="$REPLY_VAL"
          if [[ "$sel" =~ ^[0-9]+$ ]] && [ "$sel" -ge 1 ] && [ "$sel" -le "${#emails[@]}" ]; then
            em_choice="${emails[$((sel-1))]}"; break
          fi
          echo -e "${RED}Nomor tidak valid.${RESET}"
        done
        rule_json=$(jq -n --argjson tags "$tags_json" --arg tag "$tag" --arg em "$em_choice" \
          '{type:"field", inboundTag:$tags, user:[$em], outboundTag:$tag}')
      fi
      ;;
    3)
      printf 'Domain / IP (pisah koma; kosong = semua trafik) : '
      IFS= read -r raw || return 1
      rule_json=$(jq -n --argjson tags "$tags_json" --arg tag "$tag" --arg raw "$raw" '
        def tr: gsub("^\\s+|\\s+$";"");
        ($raw | split(",") | map(tr) | map(select(length > 0))) as $tok |
        ($tok | map(select(test("^geoip:") or test("^[0-9a-fA-F:.]+(/[0-9]+)?$")))) as $iph |
        ($tok | map(select((test("^geoip:") or test("^[0-9a-fA-F:.]+(/[0-9]+)?$")) | not)
                 | if test(":") then . else "domain:" + . end)) as $dom |
        ({type:"field", inboundTag:$tags}
         + (if ($dom|length) > 0 then {domain:$dom} else {} end)
         + (if ($iph|length) > 0 then {ip:$iph} else {} end)
         + {outboundTag:$tag})
      ')
      ;;
  esac

  # Bangun objek outbound via jq (mapping Type & Protocol)
  ob_json=$(jq -n \
    --arg tag "$tag" --arg proto "$dest_proto" --arg addr "$addr" --argjson port "$port" \
    --arg secret "$secret" --arg type "$type" --arg path "$path" --arg svc "$svc" \
    --arg host "$host" --argjson insecure "$insecure" '
    # Xray-core baru (>= v26) memakai settings flat; vnext/servers dihapus.
    (if $proto == "trojan" then
       {address:$addr, port:$port, password:$secret}
     elif $proto == "vless" then
       {address:$addr, port:$port, id:$secret, encryption:"none"}
     else
       {address:$addr, port:$port, id:$secret, security:"auto"}
     end) as $settings |
    (if $type == "grpc" then
       {network:"grpc", security:"tls",
        grpcSettings:{serviceName:$svc},
        tlsSettings:{serverName:$host, allowInsecure:$insecure}}
     elif $type == "wstls" then
       {network:"ws", security:"tls",
        wsSettings:{path:$path, headers:{Host:$host}},
        tlsSettings:{serverName:$host, allowInsecure:$insecure}}
     elif $type == "wsnone" then
       {network:"ws", security:"none",
        wsSettings:{path:$path, headers:{Host:$host}}}
     elif $type == "upgradetls" then
       {network:"httpupgrade", security:"tls",
        httpupgradeSettings:{host:$host, path:$path},
        tlsSettings:{serverName:$host, allowInsecure:$insecure}}
     else
       {network:"httpupgrade", security:"none",
        httpupgradeSettings:{host:$host, path:$path}}
     end) as $stream |
    {tag:$tag, protocol:$proto, settings:$settings, streamSettings:$stream}
  ') || { echo -e "${RED}Gagal membangun JSON outbound${RESET}"; return 1; }

  # Tambah outbound + sisipkan rule di atas catch-all/default (via jq)
  if _apply_filter --argjson ob "$ob_json" --argjson rule "$rule_json" '
      def emptyarr: (. == null) or ((type == "array") and (length == 0)) or ((type == "string") and (length == 0));
      def is_catchall:
        ((.inboundTag | emptyarr) and (.user | emptyarr) and (.domain | emptyarr) and
         (.ip | emptyarr) and (.protocol | emptyarr) and (.source | emptyarr) and
         (((.attrs // {}) | length) == 0) and
         (((.network // "tcp,udp") | gsub(" ";"")) as $n | ($n == "tcp,udp" or $n == "udp,tcp")) and
         (((.port // "0-65535") | tostring) as $p | ($p == "0-65535" or $p == "1-65535")));
      ($ob) as $o | ($rule) as $nr |
      .outbounds = ((.outbounds // []) + [$o]) |
      (.routing // {}) as $rt |
      ($rt.rules // []) as $r |
      ($r | map(is_catchall) | index(true)) as $idx |
      .routing = ($rt + {rules: (if $idx == null then ($r + [$nr]) else ($r[0:$idx] + [$nr] + $r[$idx:]) end)})
    '; then
    echo -e "${GREEN}OutBounds $tag ($dest_proto/$type) ditambahkan${RESET}"
    command -v ah_log >/dev/null 2>&1 && ah_log "routing add outbound $tag"
    return 0
  else
    echo -e "${RED}Gagal menambahkan OutBounds $tag${RESET}"
    return 1
  fi
}

_delete_outbound() {
  local proto_label="$1" key="${PROTO_KEY[$1]}" prefix="ob-${PROTO_KEY[$1]}-"
  local rows=() line tag proto addr port net sel i chosen=""
  clear 2>/dev/null || printf '\033c'
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Delete OutBounds"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  printf ' %s\n\n' "$(_badge "$proto_label")"

  mapfile -t rows < <(_list_custom_outbounds "$key")
  if [ "${#rows[@]}" -eq 0 ]; then
    echo -e "${YELLOW}Belum ada OutBounds kustom untuk ${proto_label} (prefix ${prefix}).${RESET}"
    return 0
  fi
  echo -e "${CYAN}Daftar OutBounds ${proto_label}:${RESET}"
  for i in "${!rows[@]}"; do
    IFS=$'\t' read -r tag proto addr port net <<< "${rows[$i]}"
    printf ' %d.) %s  (%s %s %s:%s)\n' "$((i+1))" "${tag#"$prefix"}" "$proto" "${net:-tcp}" "$addr" "$port"
  done
  echo ""
  while :; do
    _ask "ID atau nomor yang dihapus : " || return 1
    sel="$REPLY_VAL"
    chosen=""
    if [[ "$sel" =~ ^[0-9]+$ ]] && [ "$sel" -ge 1 ] && [ "$sel" -le "${#rows[@]}" ]; then
      IFS=$'\t' read -r tag proto addr port net <<< "${rows[$((sel-1))]}"
      chosen="$tag"
    else
      for i in "${!rows[@]}"; do
        IFS=$'\t' read -r tag proto addr port net <<< "${rows[$i]}"
        if [ "${tag#"$prefix"}" = "$sel" ] || [ "$tag" = "$sel" ]; then chosen="$tag"; break; fi
      done
    fi
    [ -n "$chosen" ] && break
    echo -e "${RED}ID/nomor tidak ditemukan.${RESET}"
  done

  case "$chosen" in
    direct|blocked|freedom|blackhole|api|"")
      echo -e "${RED}Outbound sistem tidak boleh dihapus.${RESET}"; return 1 ;;
  esac
  if [[ "$chosen" != "$prefix"* ]]; then
    echo -e "${RED}Outbound bukan milik ${proto_label} (${prefix}...).${RESET}"; return 1
  fi

  if _apply_filter --arg t "$chosen" '
      del(.outbounds[]? | select(.tag == $t)) |
      .routing.rules = ((.routing.rules // []) | map(select(.outboundTag != $t)))
    '; then
    echo -e "${GREEN}OutBounds $chosen beserta rule-nya dihapus${RESET}"
    command -v ah_log >/dev/null 2>&1 && ah_log "routing del outbound $chosen"
    return 0
  else
    echo -e "${RED}Gagal menghapus OutBounds $chosen${RESET}"
    return 1
  fi
}

_proto_menu() {
  local proto_label="$1" key="${PROTO_KEY[$1]}" c cnt
  while true; do
    clear 2>/dev/null || printf '\033c'
    _box_title "Routing Xray (OutBounds)"
    printf ' %s\n' "$(_badge "$proto_label")"
    cnt=$(_list_custom_outbounds "$key" | wc -l 2>/dev/null || echo 0)
    echo -e " ${DIM}OutBounds ${proto_label}: ${cnt}${RESET}"
    echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
    _menu_row "1.) Add OutBounds"
    _menu_row "2.) Delete OutBounds"
    _menu_row "3.) Back"
    _menu_row "x.) Exit"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    echo -ne "${BOLD}Select From Options [1-3 or x] : ${RESET}"
    read -r c || return
    case "$c" in
      1) _add_outbound "$proto_label"; pause_rt ;;
      2) _delete_outbound "$proto_label"; pause_rt ;;
      3|b|B) return ;;
      x|X) exit 0 ;;
      *) echo -e "${RED}Pilihan tidak valid${RESET}"; sleep 1 ;;
    esac
  done
}

while true; do
  clear 2>/dev/null || printf '\033c'
  _box_title "Routing Xray (OutBounds)"
  _menu_row "1.) VMESS"
  _menu_row "2.) VLESS"
  _menu_row "3.) TROJAN"
  _menu_row "4.) Back to Menu"
  _menu_row "x.) Exit"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -ne "${BOLD}Select From Options [1-4 or x] : ${RESET}"
  read -r c || break
  case "$c" in
    1) _proto_menu VMESS ;;
    2) _proto_menu VLESS ;;
    3) _proto_menu TROJAN ;;
    4|b|B) break ;;
    x|X) exit 0 ;;
    *) echo -e "${RED}Pilihan tidak valid${RESET}"; sleep 1 ;;
  esac
done
__EMBED_EOF__
chmod 755 "$ETC/advanced/routing.sh"
cat > "$ETC/advanced/slowdns.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel advanced/slowdns.sh - SlowDNS (DNS tunneling -> SSH) multi-record
# Mendukung record TXT / NULL / CNAME / NS / MX / SRV di sisi domain.
# Server binary: vaydns fork (multi-record + fallback), diunduh dari GitHub Releases
# repo tunnel-allinone-patch (tag dnstt-multi) dengan verifikasi SHA256.
# shellcheck disable=SC1091,SC1090,SC2154
MYTUNNEL_PREFIX="${MYTUNNEL_PREFIX:-}"
if [ -n "$MYTUNNEL_PREFIX" ]; then BASE="$MYTUNNEL_PREFIX/etc/mytunnel"; else BASE="/etc/mytunnel"; fi
for f in "$BASE/lib/colors.sh" "$BASE/lib/helpers.sh" "$BASE/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done
CONF="$BASE/config/slowdns.conf"
KEYDIR="$BASE/slowdns"
SERVICE="mytunnel-slowdns"

# Binary multi-record (vaydns fork). Fallback URL bila release tak terjangkau.
SLOWDNS_REL="https://github.com/Emans27/tunnel-allinone-patch/releases/download/dnstt-multi"
# Binary "multi-record" (auto TXT/NULL/CNAME/... ; kompatibel HTTP Custom) untuk amd64.
SLOWDNS_MULTI_REL="$SLOWDNS_REL/slowdns-server-multi-linux-amd64"
SLOWDNS_MULTI_RAW="https://raw.githubusercontent.com/sunekugg/tunelv2/main/bin/slowdns-server-linux-amd64"
SHA_MULTI_AMD64="0a0a024f6fe98d79c2f67563b46cdfa0ac9431abef6697cd291d4c9860d71343"
# vaydns upstream sebagai fallback arm64/arsitektur lain.
SHA_AMD64="d5ee3483d80d14a186f00e332d2b4cf805e84e862fed0fd31342a9a3478dbc38"
SHA_ARM64="8ebb70258ed510a3cf9a38e2d0cb7f8ad48fb1814a790bb7c483945f3035ea35"

# daftar tipe record yang didukung + cara aplikasi klien memakainya
RECORD_TYPES="TXT NULL CNAME NS MX SRV"

_slowdns_arch(){
  case "$(uname -m)" in
    x86_64|amd64) echo "amd64" ;;
    aarch64|arm64) echo "arm64" ;;
    *) echo "" ;;
  esac
}

_slowdns_multi_urls(){
  echo "$SLOWDNS_MULTI_REL"
  echo "$SLOWDNS_MULTI_RAW"
}

_slowdns_urls(){
  local a; a=$(_slowdns_arch)
  [ -z "$a" ] && return 1
  if [ "$a" = "amd64" ]; then
    _slowdns_multi_urls
    return 0
  fi
  echo "$SLOWDNS_REL/slowdns-server-linux-$a"
  # fallback upstream rilis v0.3.0 (binary identik, diverifikasi SHA256)
  echo "https://github.com/net2share/vaydns/releases/download/v0.3.0/vaydns-server-linux-$a"
}

_slowdns_url(){
  _slowdns_urls 2>/dev/null | head -1
}

_slowdns_is_multi(){
  local bin; bin=$(_slowdns_bin)
  [ -x "$bin" ] && "$bin" -h 2>&1 | grep -q 'DNS mode: auto'
}

_slowdns_sha(){
  case "$(_slowdns_arch)" in
    amd64) echo "$SHA_AMD64" ;;
    arm64) echo "$SHA_ARM64" ;;
    *) echo "" ;;
  esac
}

# path binary: hormati MYTUNNEL_PREFIX untuk test mode
_slowdns_bin(){
  if [ -n "$MYTUNNEL_PREFIX" ]; then echo "${MYTUNNEL_PREFIX}/usr/local/bin/slowdns-server"; else echo "/usr/local/bin/slowdns-server"; fi
}

_slowdns_log(){ command -v ah_log >/dev/null 2>&1 && ah_log "$1" || echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "${BASE}/var/log/mytunnel.log" 2>/dev/null || true; }
_slowdns_ip(){ command -v ah_get_ip >/dev/null 2>&1 && ah_get_ip 2>/dev/null | tr -d '\n' || curl -s4 --max-time 5 https://api.ipify.org 2>/dev/null | tr -d '\n' || echo "-"; }

# validasi nama domain NS (dipakai saat instal & ganti NS)
_slowdns_valid_ns(){
  local d="$1"
  [ -z "$d" ] && return 1
  case "$d" in *[!a-zA-Z0-9.-]*) return 1 ;; esac
  case "$d" in .*|*..*|*.) return 1 ;; esac
  [[ "$d" == *.* ]] || return 1
  echo "$d" | grep -qE '^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?)+$'
}

_slowdns_read_conf(){
  NS_DOMAIN=""; SSH_PORT="22"; RTYPE="TXT"; FALLBACK=""; MTU="1232"; DNSTT_COMPAT="1"; RESOLVED_BAK=""
  if [ -f "$CONF" ]; then
    # shellcheck disable=SC1090
    . "$CONF" 2>/dev/null || true
  fi
}

# bangun argumen ExecStart sesuai tipe record & opsi aktif.
# Binary vaydns memakai flag -record-type (nilai huruf kecil: txt,null,cname,a,aaaa,mx,ns,srv,caa)
# dan -domain/-upstream sebagai FLAG (bukan positional). -dnstt-compat ON = format wire
# lama agar kompatibel aplikasi SlowDNS/DNSTT yang beredar.
_slowdns_args(){
  _slowdns_read_conf
  # Binary multi-record (gaya VPS referensi): domain & upstream POSISIONAL,
  # record-type auto (menangani TXT/NULL/etc dari HTTP Custom).
  if _slowdns_is_multi; then
    echo "-udp :5300 -privkey-file $KEYDIR/server.key -mtu ${MTU:-1232} -record-type auto ${NS_DOMAIN:-} 127.0.0.1:${SSH_PORT:-22}"
    return 0
  fi
  local rt; rt=$(printf '%s' "${RTYPE:-TXT}" | tr '[:upper:]' '[:lower:]')
  local args="-udp :5300 -privkey-file $KEYDIR/server.key -domain ${NS_DOMAIN:-} -upstream 127.0.0.1:${SSH_PORT:-22} -record-type $rt"
  [ -n "${FALLBACK:-}" ] && args="$args -fallback $FALLBACK"
  # -dnstt-compat hanya untuk TXT (binary memaksa record-type txt saat compat);
  # tipe NULL/CNAME/NS/MX/SRV butuh mode native vaydns.
  if [ "${DNSTT_COMPAT:-1}" = "1" ] && [ "$rt" = "txt" ]; then
    args="$args -dnstt-compat"
  fi
  [ -n "${MTU:-}" ] && args="$args -mtu ${MTU}"
  echo "$args"
}

slowdns_status(){
  _slowdns_read_conf
  echo -e "${CYAN}=== SLOWDNS STATUS ===${RESET}"
  echo -e "NS domain : ${NS_DOMAIN:-(-)}"
  echo -e "Tipe record: ${RTYPE:-TXT}  (didukung: ${RECORD_TYPES})"
  echo -e "SSH target: 127.0.0.1:${SSH_PORT:-22}"
  [ -n "${FALLBACK:-}" ] && echo -e "Fallback  : ${FALLBACK}"
  local bin; bin=$(_slowdns_bin)
  if [ -f "$KEYDIR/server.key" ]; then
    echo -e "Privkey   : ${GREEN}$KEYDIR/server.key${RESET} $(stat -c '%a %U:%G' "$KEYDIR/server.key" 2>/dev/null)"
  else
    echo -e "Privkey   : ${YELLOW}belum ada${RESET}"
  fi
  if [ -f "$KEYDIR/server.pub" ]; then
    echo -e "Pubkey    : ${GREEN}$(cut -c1-64 "$KEYDIR/server.pub" 2>/dev/null)${RESET}"
  else
    echo -e "Pubkey    : ${YELLOW}belum ada${RESET}"
  fi
  echo -e "Binary    : $( [ -x "$bin" ] && echo "${GREEN}$bin OK${RESET}" || echo "${YELLOW}belum terinstall${RESET}")"
  local st
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    [ -f "$BASE/etc/systemd/system/${SERVICE}.service" ] && st="ON (sim)" || st="OFF"
  else
    systemctl is-active --quiet "$SERVICE" 2>/dev/null && st="ON" || st="OFF"
  fi
  echo -e "Service   : $st"
  echo -e "Port 53   : $(ss -tulnp 2>/dev/null | grep -qE ':53 ' && echo LISTEN || echo '-')"
  if [ -f /etc/systemd/resolved.conf ]; then
    echo -e "resolved stub: $(grep -E 'DNSStubListener' /etc/systemd/resolved.conf 2>/dev/null | head -1 || echo '-')"
  fi
  echo
  _slowdns_dns_help
}

# petunjuk record DNS sesuai tipe yang dipilih
_slowdns_dns_help(){
  local ip ns rt
  ip=$(_slowdns_ip)
  ns="${NS_DOMAIN:-ns.domain-kamu.com}"
  rt="${RTYPE:-TXT}"
  echo -e "${DIM}Record DNS yang harus dibuat di panel domain:${RESET}"
  echo -e "  1. A     ns.<domain>      -> ${ip}   (IP VPS)"
  echo -e "  2. NS    tunnel.<domain>  -> ${ns}."
  echo
  case "$rt" in
    TXT)
      echo -e "  Tipe tunnel: ${GREEN}TXT${RESET} (kompatibel semua klien SlowDNS)"
      echo -e "  ${DIM}Klien: SlowDNS mode TXT / default. Payload dibungkus TXT base64.${RESET}" ;;
    NULL)
      echo -e "  Tipe tunnel: ${GREEN}NULL${RESET} (payload biner, overhead paling kecil)"
      echo -e "  ${DIM}Klien: SlowDNS dengan pilihan Type = NULL. Paling cepat untuk DNS murni.${RESET}" ;;
    CNAME)
      echo -e "  Tipe tunnel: ${GREEN}CNAME${RESET}"
      echo -e "  ${DIM}Buat juga CNAME: t.<domain> -> ${ns}. (klien menembak CNAME, server jawab sama).${RESET}" ;;
    NS)
      echo -e "  Tipe tunnel: ${GREEN}NS${RESET}"
      echo -e "  ${DIM}Paling tahan filtering DNS: query ke subdomain apa pun diarahkan ke NS kita.${RESET}" ;;
    MX)
      echo -e "  Tipe tunnel: ${GREEN}MX${RESET}"
      echo -e "  ${DIM}Buat MX: <domain> -> ${ns}. (prioritas 10). Berguna saat TXT/NULL diblokir.${RESET}" ;;
    SRV)
      echo -e "  Tipe tunnel: ${GREEN}SRV${RESET}"
      echo -e "  ${DIM}Buat SRV: _tunnel._udp.<domain> -> 10 10 53 ${ns}. (jalur alternatif saat blokir ketat).${RESET}" ;;
  esac
  echo
  echo -e "  ${DIM}HTTP Custom/HTTP Injector (SlowDNS publik/dnstt) memakai tipe TXT.${RESET}"
  echo -e "  ${DIM}Aplikasi klien yang punya pilihan Type (Automatic/TXT/NULL/dll) otomatis cocok.${RESET}"
}

_slowdns_download(){
  local bin sha a
  bin=$(_slowdns_bin); a=$(_slowdns_arch)
  if [ "$a" = "amd64" ]; then sha="$SHA_MULTI_AMD64"; else sha=$(_slowdns_sha); fi
  local urls=() u got ok=0
  if ! mapfile -t urls < <(_slowdns_urls) || [ "${#urls[@]}" -eq 0 ]; then
    echo -e "${RED}Arsitektur $(uname -m) belum didukung binary SlowDNS${RESET}"
    return 1
  fi
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    echo -e "${YELLOW}[TEST MODE] Simulasi unduh ${urls[0]} -> $bin${RESET}"
    printf '#!/bin/bash\necho slowdns-sim\n' > "$bin" 2>/dev/null || true
    chmod 755 "$bin" 2>/dev/null || true
    return 0
  fi
  mkdir -p "$(dirname "$bin")" 2>/dev/null || true
  local tmp; tmp=$(mktemp 2>/dev/null || echo "/tmp/slowdns.$$")
  for u in "${urls[@]}"; do
    [ -n "$u" ] || continue
    rm -f "$tmp" 2>/dev/null || true
    if curl -fsSL --max-time 120 "$u" -o "$tmp" 2>/dev/null || wget -qO "$tmp" "$u" 2>/dev/null; then
      got=$(sha256sum "$tmp" 2>/dev/null | awk '{print $1}')
      if [ -n "$sha" ] && [ "$got" != "$sha" ]; then
        echo -e "${YELLOW}Checksum tidak cocok dari $u, mencoba sumber lain...${RESET}"
        rm -f "$tmp" 2>/dev/null || true
        continue
      fi
      ok=1; break
    fi
    rm -f "$tmp" 2>/dev/null || true
  done
  if [ "$ok" != "1" ]; then
    echo -e "${RED}Unduh SlowDNS server gagal:${RESET}"
    for u in "${urls[@]}"; do echo -e "  ${DIM}- $u${RESET}"; done
    echo -e "${YELLOW}Cek koneksi VPS ke github.com / releases${RESET}"
    rm -f "$tmp" 2>/dev/null || true
    return 1
  fi
  install -m 755 "$tmp" "$bin" 2>/dev/null || { mv -f "$tmp" "$bin" && chmod 755 "$bin"; }
  rm -f "$tmp" 2>/dev/null || true
  echo -e "${GREEN}SlowDNS server terpasang: $bin${RESET}"
  return 0
}

slowdns_install(){
  echo -e "${CYAN}=== Install SlowDNS (multi-record) ===${RESET}"
  echo -e "${DIM}Binary: SlowDNS multi-record (auto TXT/NULL/...), unduh dari release repo patch + SHA256${RESET}"
  local ns ssh_port rtype fb
  echo -ne "NS domain (contoh ns.example.com): "
  read -r ns
  ns=$(echo "$ns" | tr -d ' \n' | tr '[:upper:]' '[:lower:]')
  [ -z "$ns" ] && { echo "Batal"; return; }
  if ! _slowdns_valid_ns "$ns"; then echo -e "${RED}Format NS domain tidak valid${RESET}"; return 1; fi
  local def_ssh=90 _dp=""
  if [ -f "$BASE/config/ports.conf" ]; then
    _dp=$(grep -E '^DROPBEAR_PORT=' "$BASE/config/ports.conf" 2>/dev/null | tail -1 | cut -d= -f2 | tr -dc '0-9')
    [ -n "$_dp" ] && def_ssh="$_dp"
  fi
  echo -ne "Port SSH target [$def_ssh]: "
  read -r ssh_port
  ssh_port=$(echo "$ssh_port" | tr -dc '0-9' | head -c 5)
  [ -z "$ssh_port" ] && ssh_port="$def_ssh"
  if [ "$ssh_port" -lt 1 ] || [ "$ssh_port" -gt 65535 ] 2>/dev/null; then echo -e "${RED}Port harus 1-65535${RESET}"; return 1; fi
  # 53/5300 milik SlowDNS sendiri -> upstream ke situ = loop, tunnel mustahil konek
  case "$ssh_port" in
    53|5300) echo -e "${RED}Port $ssh_port dipakai SlowDNS sendiri (53/5300). Pakai 22 atau 10004.${RESET}"; return 1 ;;
  esac
  echo -e "Tipe record: 1)TXT 2)NULL 3)CNAME 4)NS 5)MX 6)SRV  [1]  (HTTP Custom/SlowDNS publik: pilih 1 TXT)"
  read -rp " Pilih [1-6]: " _rt
  case "${_rt:-1}" in
    2) rtype="NULL" ;; 3) rtype="CNAME" ;; 4) rtype="NS" ;;
    5) rtype="MX" ;; 6) rtype="SRV" ;; *) rtype="TXT" ;;
  esac
  echo -ne "Fallback UDP (opsional, contoh 127.0.0.1:7300 untuk lokal atau IP_VPS:7300 untuk koneksi dari luar jaringan, Enter kosongkan): "
  read -r fb
  fb=$(echo "$fb" | tr -d ' \n')
  case "$fb" in *:*) : ;; *) fb="" ;; esac

  mkdir -p "$KEYDIR" "$(dirname "$(_slowdns_bin)")" "$(dirname "$CONF")" 2>/dev/null || true

  _slowdns_download || return 1

  echo -e "${CYAN}Generate keypair...${RESET}"
  local bin; bin=$(_slowdns_bin)
  if [ -s "$KEYDIR/server.key" ] && [ -s "$KEYDIR/server.pub" ]; then
    echo -e "${DIM}Keypair sudah ada, dipakai ulang.${RESET}"
  elif [ -n "$MYTUNNEL_PREFIX" ]; then
    head -c 32 /dev/urandom | base64 | tr -d '\n' | head -c 64 > "$KEYDIR/server.key" 2>/dev/null || true
    head -c 32 /dev/urandom | base64 | tr -d '\n' | head -c 64 > "$KEYDIR/server.pub" 2>/dev/null || true
  else
    if ! "$bin" -gen-key -privkey-file "$KEYDIR/server.key" -pubkey-file "$KEYDIR/server.pub" >/dev/null 2>&1; then
      echo -e "${RED}Generate keypair gagal${RESET}"
      return 1
    fi
  fi
  chmod 600 "$KEYDIR/server.key" 2>/dev/null || true
  chmod 644 "$KEYDIR/server.pub" 2>/dev/null || true

  # port 53: matikan stub systemd-resolved bila aktif
  local resolved_bak=""
  if [ -f /etc/systemd/resolved.conf ] && grep -qE '^\s*#?\s*DNSStubListener=yes' /etc/systemd/resolved.conf 2>/dev/null; then
    echo -e "${YELLOW}systemd-resolved stub aktif, menonaktifkan agar port 53 bebas...${RESET}"
    if [ -z "$MYTUNNEL_PREFIX" ]; then
      resolved_bak="/etc/systemd/resolved.conf.bak-$(date +%Y%m%d-%H%M%S)"
      cp -a /etc/systemd/resolved.conf "$resolved_bak" 2>/dev/null || true
      mkdir -p /etc/systemd/resolved.conf.d 2>/dev/null || true
      if grep -q '^\[Resolve\]' /etc/systemd/resolved.conf 2>/dev/null; then
        sed -i 's/^#*DNSStubListener=.*/DNSStubListener=no/' /etc/systemd/resolved.conf 2>/dev/null || echo "DNSStubListener=no" >> /etc/systemd/resolved.conf
      else
        printf '\n[Resolve]\nDNSStubListener=no\n' >> /etc/systemd/resolved.conf 2>/dev/null || true
      fi
      if [ -f /etc/resolv.conf ] && ! grep -q nameserver /etc/resolv.conf 2>/dev/null; then
        printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' >> /etc/resolv.conf 2>/dev/null || true
      fi
      systemctl restart systemd-resolved 2>/dev/null || true
      echo -e "${GREEN}stub dinonaktifkan (backup $resolved_bak)${RESET}"
      _slowdns_log "slowdns: resolved stub off, backup $resolved_bak"
    else
      echo -e "${YELLOW}[TEST MODE] Simulasi nonaktifkan stub${RESET}"
    fi
  fi


  cat > "$CONF" <<CFEOF
NS_DOMAIN="$ns"
SSH_PORT="$ssh_port"
RTYPE="$rtype"
FALLBACK="$fb"
MTU="1232"
DNSTT_COMPAT="1"
RESOLVED_BAK="$resolved_bak"
CFEOF
  chmod 644 "$CONF" 2>/dev/null || true

  local pubkey; pubkey=$(cut -c1-64 "$KEYDIR/server.pub" 2>/dev/null)
  echo -e "${GREEN}Keypair dibuat${RESET}"
  echo -e "  priv: $KEYDIR/server.key (600)"
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  echo -e "${BLUE}│${RESET} ${BOLD}PUBLIC KEY (masukkan di aplikasi SlowDNS klien)${RESET}         ${BLUE}│${RESET}"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  echo -e "  ${GREEN}${pubkey}${RESET}"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e "  ${DIM}Tempel key di atas ke kolom Public Key / PUBKEY aplikasi klien.${RESET}"
  echo -e "${CYAN}NS domain: $ns -> SSH 127.0.0.1:$ssh_port  [tipe ${rtype}]${RESET}"

  if [ -z "$MYTUNNEL_PREFIX" ]; then
    if command -v ufw >/dev/null 2>&1; then
      ufw allow 53/udp >/dev/null 2>&1 || true
      ufw allow 53/tcp >/dev/null 2>&1 || true
      ufw allow 5300/udp >/dev/null 2>&1 || true
      echo -e "${GREEN}UFW: 53/udp, 53/tcp, 5300/udp dibuka${RESET}"
    fi
  else
    echo -e "${YELLOW}[TEST MODE] UFW 53 + 5300 simulasi${RESET}"
  fi
  _slowdns_log "slowdns: install ns $ns port $ssh_port tipe $rtype"
  _slowdns_dns_help
  slowdns_enable
}

_slowdns_setup_redirect(){
  local to="5300"
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    echo "53 -> $to" > "$BASE/var/log/slowdns-redirect.sim" 2>/dev/null || true
    echo -e "${DIM}[TEST MODE] REDIRECT 53 -> $to sim${RESET}"
    return 0
  fi
  iptables -t nat -D PREROUTING -p udp --dport 53 -j REDIRECT --to-port $to 2>/dev/null || true
  iptables -t nat -D OUTPUT -o lo -p udp --dport 53 -j REDIRECT --to-port $to 2>/dev/null || true
  if command -v nft >/dev/null 2>&1; then nft delete rule ip nat PREROUTING udp dport 53 redirect to :$to 2>/dev/null || true; fi
  if command -v iptables >/dev/null 2>&1; then
    iptables -t nat -A PREROUTING -p udp --dport 53 -j REDIRECT --to-port $to 2>/dev/null || true
    iptables -t nat -A OUTPUT -o lo -p udp --dport 53 -j REDIRECT --to-port $to 2>/dev/null || true
    echo -e "${GREEN}iptables: UDP 53 -> $to${RESET}"
    if command -v netfilter-persistent >/dev/null 2>&1; then netfilter-persistent save >/dev/null 2>&1 || true; fi
    if command -v iptables-save >/dev/null 2>&1 && [ -d /etc/iptables ]; then iptables-save > /etc/iptables/rules.v4 2>/dev/null || true; fi
  elif command -v nft >/dev/null 2>&1; then
    nft add rule ip nat PREROUTING udp dport 53 redirect to :$to 2>/dev/null || true
    echo -e "${GREEN}nft: UDP 53 -> $to${RESET}"
  else
    echo -e "${YELLOW}iptables/nft tidak ada — SlowDNS hanya listen :$to${RESET}"
  fi
  if ss -ulnp 2>/dev/null | grep -q ':53 ' && ! ss -ulnp 2>/dev/null | grep -q slowdns; then
    echo -e "${YELLOW}Peringatan: port 53 dipakai proses lain${RESET}"
  fi
  _slowdns_log "slowdns: redirect 53->$to"
}

_slowdns_remove_redirect(){
  local to="5300"
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    rm -f "$BASE/var/log/slowdns-redirect.sim" 2>/dev/null || true
    return 0
  fi
  iptables -t nat -D PREROUTING -p udp --dport 53 -j REDIRECT --to-port $to 2>/dev/null || true
  iptables -t nat -D OUTPUT -o lo -p udp --dport 53 -j REDIRECT --to-port $to 2>/dev/null || true
  if command -v nft >/dev/null 2>&1; then nft delete rule ip nat PREROUTING udp dport 53 redirect to :$to 2>/dev/null || true; fi
  echo -e "${YELLOW}REDIRECT 53 -> $to dihapus${RESET}"
  _slowdns_log "slowdns: remove redirect"
}

_slowdns_write_unit(){
  local args svc
  args=$(_slowdns_args)
  if [ -n "$MYTUNNEL_PREFIX" ]; then svc="$BASE/etc/systemd/system/${SERVICE}.service"; else svc="/etc/systemd/system/${SERVICE}.service"; fi
  mkdir -p "$(dirname "$svc")" 2>/dev/null || true
  cat > "$svc" <<SVCEOF
[Unit]
Description=mytunnel SlowDNS (multi-record DNS tunnel)
After=network.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=/bin/sh -c 'if command -v iptables >/dev/null 2>&1; then iptables -t nat -C PREROUTING -p udp --dport 53 -j REDIRECT --to-port 5300 2>/dev/null || iptables -t nat -A PREROUTING -p udp --dport 53 -j REDIRECT --to-port 5300; iptables -t nat -C OUTPUT -o lo -p udp --dport 53 -j REDIRECT --to-port 5300 2>/dev/null || iptables -t nat -A OUTPUT -o lo -p udp --dport 53 -j REDIRECT --to-port 5300; fi; exit 0'
ExecStart=$(_slowdns_bin) $args
Restart=always
RestartSec=5
LimitNOFILE=65535
AmbientCapabilities=CAP_NET_BIND_SERVICE CAP_NET_ADMIN
CapabilityBoundingSet=CAP_NET_BIND_SERVICE CAP_NET_ADMIN

[Install]
WantedBy=multi-user.target
SVCEOF
  chmod 644 "$svc" 2>/dev/null || true
  echo "$svc"
}

slowdns_enable(){
  [ -f "$CONF" ] || { echo -e "${RED}Config belum ada, install dulu${RESET}"; return 1; }
  local svc
  svc=$(_slowdns_write_unit)
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    touch "$BASE/var/log/${SERVICE}.sim" 2>/dev/null || true
    _slowdns_setup_redirect >/dev/null 2>&1
    echo -e "${GREEN}[TEST MODE] unit $svc dibuat${RESET}"
    _slowdns_log "slowdns: enable sim"
    return 0
  fi
  systemctl daemon-reload 2>/dev/null || true
  systemctl enable "$SERVICE" >/dev/null 2>&1 || true
  systemctl restart "$SERVICE" 2>/dev/null || true
  sleep 1
  if systemctl is-active --quiet "$SERVICE" 2>/dev/null; then
    echo -e "${GREEN}Service $SERVICE aktif${RESET}"
    _slowdns_setup_redirect
    ss -ulnp 2>/dev/null | grep -E ':5300 ' | head -3 || true
  else
    echo -e "${RED}Service $SERVICE gagal start${RESET}"
    echo -e "${DIM}journalctl -u $SERVICE -n 30 --no-pager${RESET}"
    journalctl -u "$SERVICE" -n 10 --no-pager 2>/dev/null | tail -10 || true
    return 1
  fi
  _slowdns_log "slowdns: enable"
}

slowdns_disable(){
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    rm -f "$BASE/var/log/${SERVICE}.sim" 2>/dev/null || true
    _slowdns_remove_redirect >/dev/null 2>&1
    echo -e "${YELLOW}[TEST MODE] service dimatikan (sim)${RESET}"
    return 0
  fi
  systemctl disable --now "$SERVICE" >/dev/null 2>&1 || systemctl stop "$SERVICE" >/dev/null 2>&1 || true
  _slowdns_remove_redirect
  echo -e "${YELLOW}Service $SERVICE dimatikan${RESET}"
  _slowdns_log "slowdns: disable"
}

# ganti NS domain (nama nameserver) tanpa install ulang; keypair tetap
slowdns_change_ns(){
  [ -f "$CONF" ] || { echo -e "${RED}SlowDNS belum terinstall${RESET}"; return 1; }
  _slowdns_read_conf
  echo -e "${CYAN}=== Ganti Nameserver SlowDNS ===${RESET}"
  echo -e "NS sekarang : ${NS_DOMAIN:-( - )}"
  echo -e "Tipe record : ${RTYPE:-TXT}"
  echo -ne "NS domain baru (Enter = batal): "
  local ns; read -r ns
  ns=$(echo "$ns" | tr -d ' \n' | tr '[:upper:]' '[:lower:]')
  [ -z "$ns" ] && { echo "Batal"; return; }
  if ! _slowdns_valid_ns "$ns"; then echo -e "${RED}Format NS domain tidak valid${RESET}"; return 1; fi
  local bak="$CONF.bak-$(date +%Y%m%d-%H%M%S)"
  cp -a "$CONF" "$bak" 2>/dev/null || true
  sed -i "s|^NS_DOMAIN=.*|NS_DOMAIN=\"$ns\"|" "$CONF" 2>/dev/null || \
    { grep -v '^NS_DOMAIN=' "$CONF" > "$CONF.tmp" && printf 'NS_DOMAIN="%s"\n' "$ns" >> "$CONF.tmp" && mv "$CONF.tmp" "$CONF"; }
  chmod 644 "$CONF" 2>/dev/null || true
  _slowdns_log "slowdns: NS diganti ${NS_DOMAIN:-} -> $ns (backup $bak)"
  echo -e "${GREEN}NS diganti ke: $ns${RESET}  (backup: $bak)"
  # restart agar unit baru memakai domain baru
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    _slowdns_write_unit >/dev/null 2>&1 || true
    echo -e "${YELLOW}[TEST MODE] unit ditulis ulang${RESET}"
  else
    _slowdns_write_unit >/dev/null 2>&1 || true
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl restart "$SERVICE" >/dev/null 2>&1 || true
    sleep 1
    if systemctl is-active --quiet "$SERVICE" 2>/dev/null; then
      echo -e "${GREEN}Service restarted OK${RESET}"
    else
      echo -e "${RED}Service gagal start — rollback config${RESET}"
      cp -a "$bak" "$CONF" 2>/dev/null || true
      _slowdns_write_unit >/dev/null 2>&1 || true
      systemctl daemon-reload >/dev/null 2>&1 || true
      systemctl restart "$SERVICE" >/dev/null 2>&1 || true
      return 1
    fi
  fi
  _slowdns_dns_help
}

# ganti tipe record saja (tanpa sentuh domain/keys) + tulis ulang unit & restart
slowdns_change_rtype(){
  [ -f "$CONF" ] || { echo -e "${RED}SlowDNS belum terinstall${RESET}"; return 1; }
  _slowdns_read_conf
  echo -e "Tipe sekarang: ${RTYPE:-TXT}"
  echo -e "1)TXT 2)NULL 3)CNAME 4)NS 5)MX 6)SRV"
  local c rtype
  read -rp " Pilih [1-6]: " c
  case "${c:-}" in
    1) rtype="TXT" ;; 2) rtype="NULL" ;; 3) rtype="CNAME" ;;
    4) rtype="NS" ;; 5) rtype="MX" ;; 6) rtype="SRV" ;;
    *) echo "Batal"; return ;;
  esac
  local bak="$CONF.bak-$(date +%Y%m%d-%H%M%S)"
  cp -a "$CONF" "$bak" 2>/dev/null || true
  sed -i "s|^RTYPE=.*|RTYPE=\"$rtype\"|" "$CONF" 2>/dev/null || true
  _slowdns_log "slowdns: tipe record -> $rtype (backup $bak)"
  echo -e "${GREEN}Tipe record: $rtype${RESET}"
  if [ -n "$MYTUNNEL_PREFIX" ]; then
    _slowdns_write_unit >/dev/null 2>&1 || true
    echo -e "${YELLOW}[TEST MODE] unit ditulis ulang${RESET}"
  else
    _slowdns_write_unit >/dev/null 2>&1 || true
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl restart "$SERVICE" >/dev/null 2>&1 || true
    sleep 1
    if systemctl is-active --quiet "$SERVICE" 2>/dev/null; then
      echo -e "${GREEN}Service restarted OK${RESET}"
    else
      echo -e "${RED}Service gagal start — rollback config${RESET}"
      cp -a "$bak" "$CONF" 2>/dev/null || true
      _slowdns_write_unit >/dev/null 2>&1 || true
      systemctl daemon-reload >/dev/null 2>&1 || true
      systemctl restart "$SERVICE" >/dev/null 2>&1 || true
      return 1
    fi
  fi
  _slowdns_dns_help
}

slowdns_uninstall(){
  echo -ne "${YELLOW}Hapus SlowDNS + kembalikan resolver? [y/N]: ${RESET}"
  local a; read -r a; [[ "$a" =~ ^[Yy]$ ]] || { echo "Batal"; return; }
  slowdns_disable >/dev/null 2>&1 || true
  _slowdns_remove_redirect >/dev/null 2>&1 || true
  _slowdns_read_conf
  local bak="${RESOLVED_BAK:-}"
  if [ -n "$bak" ] && [ -f "$bak" ] && [ -z "$MYTUNNEL_PREFIX" ]; then
    cp -a "$bak" /etc/systemd/resolved.conf 2>/dev/null || true
    systemctl restart systemd-resolved 2>/dev/null || true
    echo -e "${GREEN}Resolver dikembalikan dari $bak${RESET}"
  elif [ -z "$MYTUNNEL_PREFIX" ] && [ -f /etc/systemd/resolved.conf ]; then
    sed -i '/DNSStubListener=no/d' /etc/systemd/resolved.conf 2>/dev/null || true
    systemctl restart systemd-resolved 2>/dev/null || true
  fi
  local bin svc; bin=$(_slowdns_bin)
  if [ -n "$MYTUNNEL_PREFIX" ]; then svc="$BASE/etc/systemd/system/${SERVICE}.service"; else svc="/etc/systemd/system/${SERVICE}.service"; fi
  rm -f "$bin" "$svc" "$CONF" 2>/dev/null || true
  rm -rf "$KEYDIR" 2>/dev/null || true
  [ -z "$MYTUNNEL_PREFIX" ] && systemctl daemon-reload 2>/dev/null || true
  if command -v ufw >/dev/null 2>&1; then
    ufw delete allow 53/udp >/dev/null 2>&1 || true
    ufw delete allow 53/tcp >/dev/null 2>&1 || true
    ufw delete allow 5300/udp >/dev/null 2>&1 || true
  fi
  echo -e "${GREEN}SlowDNS dihapus${RESET}"
  _slowdns_log "slowdns: uninstall"
}

while true; do
  clear 2>/dev/null || true
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "SLOWDNS (DNS tunneling -> SSH)"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  if [ -f "$CONF" ]; then
    _slowdns_read_conf
    printf "${BLUE}│${RESET} NS   : %-49s ${BLUE}│${RESET}\n" "${NS_DOMAIN:-(-)}"
    printf "${BLUE}│${RESET} SSH  : 127.0.0.1:%-35s ${BLUE}│${RESET}\n" "${SSH_PORT:-22}"
    printf "${BLUE}│${RESET} Tipe : %-49s ${BLUE}│${RESET}\n" "${RTYPE:-TXT} (TXT/NULL/CNAME/NS/MX/SRV)"
    if [ -f "$KEYDIR/server.pub" ]; then printf "${BLUE}│${RESET} Pub  : %-49s ${BLUE}│${RESET}\n" "$(cut -c1-49 "$KEYDIR/server.pub" 2>/dev/null)"; fi
  else
    _menu_row "Belum terinstall"
  fi
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _menu_row "1.) Install & Setup (NS + keypair + tipe record)"
  _menu_row "2.) Cek Status & Info DNS"
  _menu_row "3.) Aktifkan Service"
  _menu_row "4.) Nonaktifkan Service"
  _menu_row "5.) Ganti Nameserver (NS domain)"
  _menu_row "6.) Ganti Tipe Record (TXT/NULL/CNAME/NS/MX/SRV)"
  _menu_row "7.) Uninstall (kembalikan resolver)"
  _menu_row "8.) Back"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -ne "${BOLD}Select [1-8]: ${RESET}"
  read -r c
  case "$c" in
    1) slowdns_install; pause ;;
    2) slowdns_status; pause ;;
    3) slowdns_enable; pause ;;
    4) slowdns_disable; pause ;;
    5) slowdns_change_ns; pause ;;
    6) slowdns_change_rtype; pause ;;
    7) slowdns_uninstall; pause ;;
    8|b|B|x|X) break ;;
    *) echo -e "${RED}Pilihan tidak valid${RESET}"; sleep 1 ;;
  esac
done

__EMBED_EOF__
chmod 755 "$ETC/advanced/slowdns.sh"
cat > "$ETC/advanced/ssh_extra.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel advanced/ssh_extra.sh - Layanan SSH Tambahan (Squid/UDPGW/OHP) - OPSIONAL
# Dipasang via FEATURES > Advanced > Install Layanan SSH Tambahan
# Semua install/uninstall bersih, tidak merusak layanan lain.
# shellcheck disable=SC1091,SC1090,SC2154
BASE="${MYTUNNEL_PREFIX:-}"
if [ -n "$BASE" ]; then ETC="$BASE/etc/mytunnel"; else ETC="/etc/mytunnel"; fi
PF="$ETC/config/ports.conf"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/advanced_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

pause(){ echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }

_get_pf(){
  # shellcheck disable=SC1090
  [ -f "$PF" ] && . "$PF" 2>/dev/null || true
}

_status_one(){
  local name="$1" svc="$2" port_csv="$3"
  local st="OFF"
  # check via systemctl or ss or sim file
  if [ -n "$BASE" ]; then
    case "$name" in
      squid) [ -f "$BASE/etc/systemd/system/mytunnel-squid.service" ] && st="ON(sim)" || st="OFF" ;;
      udpgw) [ -f "$BASE/var/log/udpgw-sim.log" ] && st="ON(sim)" || st="OFF" ;;
      ohp-ssh) [ -f "$BASE/etc/systemd/system/mytunnel-ohp-ssh.service" ] && st="ON(sim)" || st="OFF" ;;
      ohp-ovpn) [ -f "$BASE/etc/systemd/system/mytunnel-ohp-ovpn.service" ] && st="ON(sim)" || st="OFF" ;;
      slowdns) [ -f "$BASE/etc/mytunnel/config/slowdns.conf" ] && st="ON(sim)" || [ -f "$BASE/etc/mytunnel/slowdns/server.key" ] && st="ON(sim)" || [ -f "$BASE/var/log/slowdns-sim.log" ] && st="ON(sim)" || [ -f "$BASE/var/log/slowdns-redirect.sim" ] && st="ON(sim)" || st="OFF" ;;
      udp-custom) [ -f "$BASE/etc/mytunnel/config/udp-custom.conf" ] && st="ON(sim)" || [ -f "$BASE/var/log/udp-custom-sim.log" ] && st="ON(sim)" || st="OFF" ;;
      *) st="OFF" ;;
    esac
  else
    if command -v systemctl >/dev/null 2>&1; then
      if systemctl is-active --quiet "$svc" 2>/dev/null; then st="ON"
      elif pgrep -f "$svc" >/dev/null 2>&1; then st="ON"
      else st="OFF"
      fi
    else
      if pgrep -f "$svc" >/dev/null 2>&1; then st="ON"; else st="OFF"; fi
    fi
    # fallback ss
    if [ "$st" = "OFF" ] && command -v ss >/dev/null 2>&1 && [ -n "$port_csv" ]; then
      local p
      IFS=',' read -ra _pp <<< "$port_csv"
      for p in "${_pp[@]}"; do
        p=$(echo "$p" | tr -d ' ' | cut -d'-' -f1)
        [ -z "$p" ] && continue
        if ss -tlnp 2>/dev/null | grep -q ":$p " || ss -ulnp 2>/dev/null | grep -q ":$p "; then st="ON(ss)"; break; fi
      done
    fi
  fi
  echo "$st"
}

show_status(){
  _get_pf
  local squid_p="${SQUID_PORT:-3128}" udpgw_p="${UDPGW_PORT:-7100-7600}" ohp_ssh_p="${OHP_SSH_PORT:-9080}" ohp_ovpn_p="${OHP_OVPN_PORT:-9088}"
  local s_squid s_udpgw s_ohp_ssh s_ohp_ovpn s_slow s_udp
  s_squid=$(_status_one "squid" "squid" "$squid_p")
  s_udpgw=$(_status_one "udpgw" "mytunnel-udpgw" "$udpgw_p")
  s_ohp_ssh=$(_status_one "ohp-ssh" "mytunnel-ohp-ssh" "$ohp_ssh_p")
  s_ohp_ovpn=$(_status_one "ohp-ovpn" "mytunnel-ohp-ovpn" "$ohp_ovpn_p")
  s_slow=$(_status_one "slowdns" "mytunnel-slowdns" "53,5300")
  s_udp=$(_status_one "udp-custom" "mytunnel-udp-custom" "1-65535")
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Layanan SSH Tambahan (OPSIONAL)"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  printf "${BLUE}│${RESET} Squid  3128 (127.0.0.1 only) : %-10s              ${BLUE}│${RESET}\n" "$s_squid"
  printf "${BLUE}│${RESET} UDPGW  7100-7600 (127.0.0.1) : %-10s              ${BLUE}│${RESET}\n" "$s_udpgw"
  printf "${BLUE}│${RESET} OHP SSH 9080 -> SSH        : %-10s              ${BLUE}│${RESET}\n" "$s_ohp_ssh"
  printf "${BLUE}│${RESET} OHP OVPN 9088 -> OVPN       : %-10s              ${BLUE}│${RESET}\n" "$s_ohp_ovpn"
  printf "${BLUE}│${RESET} SlowDNS 53,5300 -> 5300    : %-10s              ${BLUE}│${RESET}\n" "$s_slow"
  printf "${BLUE}│${RESET} UDP-Custom 1-65535 exclude : %-10s              ${BLUE}│${RESET}\n" "$s_udp"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _menu_row "Port dari $PF"
  _menu_row "80/443 exclusive nginx (no mux, tunneling prio)"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
}

confirm(){
  local msg="$1"
  echo -e "${YELLOW}$msg [y/N]: ${RESET}" | tr -d '\n'
  read -r ans 2>/dev/null || ans="n"
  case "$ans" in y|Y|yes|YES) return 0;; *) echo "Batal"; return 1;; esac
}

main(){
  while true; do
    clear 2>/dev/null || true
    show_status
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    _menu_row "1.) Install Squid 3128 (secure, localhost only)"
    _menu_row "2.) Uninstall Squid"
    _menu_row "3.) Install UDPGW 7100-7600 (badvpn 127.0.0.1)"
    _menu_row "4.) Uninstall UDPGW"
    _menu_row "5.) Install OHP 9080/9088 (SSH+OVPN)"
    _menu_row "6.) Uninstall OHP"
    _menu_row "7.) Install OpenVPN (1194/25000/442+PAM+zip :81)"
    _menu_row "8.) Uninstall OpenVPN"
    _menu_row "9.) Install SlowDNS 53->5300 (redirect)"
    _menu_row "10.) Uninstall SlowDNS"
    _menu_row "11.) Install UDP-Custom 1-65535 (exclude)"
    _menu_row "12.) Uninstall UDP-Custom"
    _menu_row "13.) Install SEMUA (Squid+UDPGW+OHP+OVPN+SD+UC)"
    _menu_row "14.) Uninstall SEMUA"
    _menu_row "15.) Status detail"
    _menu_row "b.) Back"
    _menu_row "x.) Exit"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    echo -ne "${BOLD}Select [1-15,b,x]: ${RESET}"
    read -r c
    case "$c" in
      1)
        echo -e "${YELLOW}Squid: apt squid (official), http_port 127.0.0.1:3128, deny all kecuali localhost${RESET}"
        echo -e "${YELLOW}Bukan open proxy - hanya localhost boleh pakai.${RESET}"
        confirm " Install Squid?" || { pause; continue; }
        bash "$ETC/setup/squid.sh" install 2>&1 || echo -e "${RED}Install squid gagal${RESET}"
        pause;;
      2)
        confirm " Uninstall Squid?" || { pause; continue; }
        bash "$ETC/setup/squid.sh" uninstall 2>&1 || true
        pause;;
      3)
        echo -e "${YELLOW}UDPGW: github.com/ambrop72/badvpn (official), 127.0.0.1:7100-7600 sample 5 ports${RESET}"
        echo -e "${YELLOW}Build via cmake, sha256 ditampilkan. Install 501 ports sekaligus boros RAM, jadi sample.${RESET}"
        confirm " Install UDPGW?" || { pause; continue; }
        bash "$ETC/setup/udpgw.sh" install 2>&1 || echo -e "${RED}Install udpgw gagal${RESET}"
        pause;;
      4)
        confirm " Uninstall UDPGW?" || { pause; continue; }
        bash "$ETC/setup/udpgw.sh" uninstall 2>&1 || true
        pause;;
      5)
        echo -e "${YELLOW}OHP: github.com/lfasmpao/open-http-puncher (MIT) / alt joawardjan/ohp${RESET}"
        echo -e "${YELLOW}HTTPS only, sha256 ditampilkan. OHP 9080->SSH (127.0.0.1:444) 9088->OVPN (127.0.0.1:1194)${RESET}"
        confirm " Install OHP?" || { pause; continue; }
        bash "$ETC/setup/ohp.sh" install 2>&1 || echo -e "${RED}Install ohp gagal${RESET}"
        pause;;
      6)
        confirm " Uninstall OHP?" || { pause; continue; }
        bash "$ETC/setup/ohp.sh" uninstall 2>&1 || true
        pause;;
      7)
        echo -e "${YELLOW}OpenVPN: apt openvpn+easy-rsa (official, HTTPS apt verify), PAM login, zip :81${RESET}"
        echo -e "${YELLOW}80/443 exclusive -> SSL pakai 442, no client cert, zip hanya .ovpn+ca.crt${RESET}"
        confirm " Install OpenVPN?" || { pause; continue; }
        bash "$ETC/setup/openvpn.sh" install 2>&1 || echo -e "${RED}OpenVPN gagal, lanjut${RESET}"
        pause;;
      8)
        confirm " Uninstall OpenVPN?" || { pause; continue; }
        bash "$ETC/setup/openvpn.sh" uninstall 2>&1 || true
        pause;;
      9)
        echo -e "${YELLOW}SlowDNS: dnstt 53->5300 via iptables REDIRECT, tangani systemd-resolved${RESET}"
        echo -e "${YELLOW}Port 5300 real listen, 53 redirect. Cek DNS A+NS dulu (lihat Advanced > SlowDNS).${RESET}"
        confirm " Install SlowDNS (non-interaktif? isi NS via menu SlowDNS)?" || { pause; continue; }
        echo -e "${YELLOW}Jalankan via: Advanced > SlowDNS > Install (isi NS domain)${RESET}"
        echo -e "${DIM}Atau simulasi: bash \$ETC/advanced/slowdns.sh${RESET}"
        pause;;
      10)
        confirm " Uninstall SlowDNS (kembalikan resolver)?" || { pause; continue; }
        if [ -f "$ETC/advanced/slowdns.sh" ]; then bash "$ETC/advanced/slowdns.sh" 2>&1 <<'UNIN_SLOW'
5
y
UNIN_SLOW
        fi
        echo -e "${GREEN}Uninstall SlowDNS selesai${RESET}"
        pause;;
      11)
        echo -e "${YELLOW}UDP-Custom: binary pihak ketiga, tampilkan URL+hash, exclude $EXCLUDE_PORTS${RESET}"
        echo -e "${YELLOW}PERINGATAN closed-source tanpa audit - cek hash manual!${RESET}"
        confirm " Install UDP-Custom?" || { pause; continue; }
        bash "$ETC/setup/udp-custom.sh" install 2>&1 || echo -e "${RED}UDP-Custom gagal, lanjut${RESET}"
        pause;;
      12)
        confirm " Uninstall UDP-Custom?" || { pause; continue; }
        bash "$ETC/setup/udp-custom.sh" uninstall 2>&1 || true
        pause;;
      13)
        echo -e "${YELLOW}Install SEMUA: Squid+UDPGW+OHP+OpenVPN+SlowDNS+UDP-Custom${RESET}"
        confirm " Install SEMUA?" || { pause; continue; }
        bash "$ETC/setup/squid.sh" install 2>&1 || echo -e "${RED}Squid gagal, lanjut${RESET}"
        bash "$ETC/setup/udpgw.sh" install 2>&1 || echo -e "${RED}UDPGW gagal, lanjut${RESET}"
        bash "$ETC/setup/ohp.sh" install 2>&1 || echo -e "${RED}OHP gagal, lanjut${RESET}"
        bash "$ETC/setup/openvpn.sh" install 2>&1 || echo -e "${RED}OpenVPN gagal, lanjut${RESET}"
        # SlowDNS butuh NS interaktif - skip di SEMUA, suruh manual
        echo -e "${YELLOW}SlowDNS skip (butuh NS domain) - install manual via Advanced > SlowDNS${RESET}"
        bash "$ETC/setup/udp-custom.sh" install 2>&1 || echo -e "${RED}UDP-Custom gagal, lanjut${RESET}"
        echo -e "${GREEN}Install SEMUA selesai (cek status 15)${RESET}"
        pause;;
      14)
        confirm " Uninstall SEMUA (Squid+UDPGW+OHP+OpenVPN+SlowDNS+UDP-Custom)?" || { pause; continue; }
        bash "$ETC/setup/udp-custom.sh" uninstall 2>&1 || true
        if [ -f "$ETC/advanced/slowdns.sh" ]; then bash "$ETC/advanced/slowdns.sh" 2>&1 <<'UNIN2_SLOW'
5
y
UNIN2_SLOW
        fi
        bash "$ETC/setup/openvpn.sh" uninstall 2>&1 || true
        bash "$ETC/setup/ohp.sh" uninstall 2>&1 || true
        bash "$ETC/setup/udpgw.sh" uninstall 2>&1 || true
        bash "$ETC/setup/squid.sh" uninstall 2>&1 || true
        echo -e "${GREEN}Uninstall SEMUA selesai${RESET}"
        pause;;
      15)
        echo -e "${CYAN}=== Detail Status ===${RESET}"
        bash "$ETC/setup/squid.sh" status 2>&1 || true
        echo ""
        bash "$ETC/setup/udpgw.sh" status 2>&1 || true
        echo ""
        bash "$ETC/setup/ohp.sh" status 2>&1 || true
        echo ""
        _get_pf
        echo -e "${DIM}ports.conf: SQUID=$SQUID_PORT UDPGW=$UDPGW_PORT OHP_SSH=$OHP_SSH_PORT OHP_OVPN=$OHP_OVPN_PORT${RESET}"
        pause;;
      b|B) break;;
      x|X) exit 0;;
      *) echo -e "${RED}Pilihan tidak valid${RESET}"; sleep 1;;
    esac
  done
}

main "$@"

__EMBED_EOF__
chmod 755 "$ETC/advanced/ssh_extra.sh"
cat > "$ETC/features/lock_time.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel features/lock_time.sh - SET REDUCE/TIME / Time Banned 
# shellcheck disable=SC1091,SC1090
MYTUNNEL_PREFIX="${MYTUNNEL_PREFIX:-}"

pause() { echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }
if [ -n "$MYTUNNEL_PREFIX" ]; then BASE="$MYTUNNEL_PREFIX/etc/mytunnel"; else BASE="/etc/mytunnel"; fi
for f in "$BASE/lib/colors.sh" "$BASE/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done
CONF="$BASE/config/lock_time.conf"
_get_cur() { local v=15; [ -f "$CONF" ] && . "$CONF" 2>/dev/null || true; v="${LOCK_MIN:-15}"; [[ "$v" =~ ^[0-9]+$ ]] || v=15; echo "$v"; }
lock_time_menu() {
  while true; do
    cur=$(_get_cur)
    clear 2>/dev/null || true
    if declare -f draw_box >/dev/null 2>&1; then draw_box "SUNEK VPN" 60; else echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"; center_in_box "SUNEK VPN"; echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"; fi
    # Time Banned Active line - centered inside 60 box
    _t="Time Banned Active : ${cur}m:0s"
    _len=${#_t}; _inner=58; _left=$(( (_inner - _len)/2 )); _right=$(( _inner - _len - _left ))
    printf "${BLUE}│${RESET}%*s${BOLD}%s${RESET}%*s${BLUE}│${RESET}\n" "$_left" "" "$_t" "$_right" ""
    echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
    _menu_row "1.) Set Time Banned"
    _menu_row "2.) Back to Menu"
    _menu_row "x.) Exit"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    echo -ne "${VALUE}Select From Options [1-2 or x] : ${RESET}"
    read -r c || break
    case "$c" in
      1)
        echo ""
        echo -ne "${CYAN}Set lock time (1-1440 menit, kosongkan batal) [${cur}]: ${RESET}"
        read -r inp || continue
        [ -z "$inp" ] && continue
        inp=$(echo "$inp" | tr -d ' ')
        if ! [[ "$inp" =~ ^[0-9]+$ ]] || [ "$inp" -lt 1 ] || [ "$inp" -gt 1440 ]; then echo -e "${RED}Harus angka 1-1440${RESET}"; sleep 1; continue; fi
        mkdir -p "$(dirname "$CONF")" 2>/dev/null || true
        if [ -f "$CONF" ]; then grep -v '^LOCK_MIN=' "$CONF" 2>/dev/null > "$CONF.tmp" || true; echo "LOCK_MIN=$inp" >> "$CONF.tmp"; cat "$CONF.tmp" > "$CONF" 2>/dev/null; rm -f "$CONF.tmp" 2>/dev/null || true; else echo "LOCK_MIN=$inp" > "$CONF" 2>/dev/null; fi
        chmod 644 "$CONF" 2>/dev/null || true
        echo -e "${GREEN}✓ Time Banned diubah: ${cur}m -> ${inp}m${RESET}"
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] set lock_time ${cur} -> ${inp}" >> "${MYTUNNEL_PREFIX:-}/var/log/mytunnel.log" 2>/dev/null || true
        sleep 1
        ;;
      2|b|B) break ;;
      x|X) exit 0 ;;
      *) echo -e "${YELLOW}Pilihan tidak valid${RESET}"; sleep 1 ;;
    esac
  done
}

lock_time_menu

__EMBED_EOF__
chmod 755 "$ETC/features/lock_time.sh"
cat > "$ETC/features/bandwidth.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel features/bandwidth.sh - vnstat harian/bulanan/live (60 kolom)
# shellcheck disable=SC1091,SC1090,SC2154
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/sysinfo.sh" "$ETC/lib/features_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

pause() { echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }

show_bandwidth() {
  if ! command -v vnstat >/dev/null 2>&1; then
    echo -e "${YELLOW}vnstat belum terinstall${RESET}"
    echo -ne " Install sekarang? [y/N]: "; read -r a 2>/dev/null || true
    if [[ "$a" =~ ^[Yy]$ ]]; then
      if [ -z "$BASE" ]; then apt-get update -y >/dev/null 2>&1; apt-get install -y vnstat >/dev/null 2>&1 && echo -e "${GREEN}vnstat terinstall${RESET}" || echo -e "${RED}Gagal install${RESET}"
      else echo -e "${DIM}[TEST MODE] simulasi install vnstat${RESET}"; fi
    fi
    pause; return
  fi
  while true; do
    clear 2>/dev/null || printf "\033c"
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    center_in_box "Check Bandwidth"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    _menu_row "1.) Hari ini"
    _menu_row "2.) Bulan ini"
    _menu_row "3.) 5 menit terakhir (vnstat -5)"
    _menu_row "4.) Live (vnstat -l)"
    _menu_row "5.) Kembali"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    read -rp " Pilih [1-5]: " c 2>/dev/null || c=5
    case "$c" in
      1) echo -e "${CYAN}=== Hari ini ===${RESET}"; vnstat -d 2>&1 | head -n 30; echo ""; vnstat --oneline 2>&1 | tr ';' ' ' | head -n 5; pause ;;
      2) echo -e "${CYAN}=== Bulan ini ===${RESET}"; vnstat -m 2>&1 | head -n 30; pause ;;
      3) echo -e "${CYAN}=== 5 menit ===${RESET}"; vnstat -5 2>&1 | head -n 30; pause ;;
      4) echo -e "${CYAN}=== Live (Ctrl+C untuk keluar) ===${RESET}"; timeout 10 vnstat -l 2>&1 || vnstat -l 2>&1 | head -n 30; pause ;;
      5) break ;;
      *) echo -e "${RED}Tidak valid${RESET}"; sleep 1 ;;
    esac
  done
}

# if sourced, don't auto-run; if executed, run
if [ "${0##*/}" = "bandwidth.sh" ] || [[ "$0" == *"bandwidth.sh" ]]; then show_bandwidth; fi

__EMBED_EOF__
chmod 755 "$ETC/features/bandwidth.sh"
cat > "$ETC/features/reboot.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel features/reboot.sh - reboot & auto reboot terjadwal (cron)
# shellcheck disable=SC1091,SC1090,SC2154
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
CRON_FILE="${BASE}/etc/cron.d/mytunnel-reboot"
[ -z "$BASE" ] && CRON_FILE="/etc/cron.d/mytunnel-reboot"
LOG="${BASE}/var/log/mytunnel.log"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/features_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

pause() { echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }

do_reboot_now() {
  echo -e "${YELLOW}VPS akan reboot sekarang!${RESET}"
  if ! fh_need_confirm " Yakin reboot?"; then echo "Batal."; pause; return; fi
  fh_log "reboot now requested"
  echo -e "${GREEN}Reboot...${RESET}"
  if [ -n "$BASE" ]; then echo "[TEST MODE] simulasi reboot" | tee -a "$LOG" 2>/dev/null; pause; return; fi
  sync 2>/dev/null || true
  reboot 2>/dev/null || shutdown -r now 2>/dev/null || echo -e "${RED}Gagal reboot${RESET}"
}

show_schedule() {
  if [ -f "$CRON_FILE" ]; then echo -e "${CYAN}Jadwal aktif:${RESET}"; cat "$CRON_FILE" 2>/dev/null | sed 's/^/  /'; else echo -e "${DIM}Belum ada jadwal${RESET}"; fi
}

set_schedule() {
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Set Auto Reboot"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e " 1.) Harian   2.) Mingguan   3.) Bulanan   4.) Nonaktifkan"
  read -rp " Pilih [1-4]: " t 2>/dev/null || t=4
  case "$t" in
    4) rm -f "$CRON_FILE" 2>/dev/null || true
       [ -z "$BASE" ] && rm -f /etc/cron.d/mytunnel-reboot 2>/dev/null || true
       fh_log "auto-reboot disabled"; echo -e "${GREEN}Auto reboot dinonaktifkan${RESET}"; pause; return ;;
  esac
  read -rp " Jam (0-23) [4]: " hh 2>/dev/null || true; hh=${hh:-4}; [[ "$hh" =~ ^[0-9]+$ ]] || hh=4; [ "$hh" -gt 23 ] && hh=4
  read -rp " Menit (0-59) [0]: " mm 2>/dev/null || true; mm=${mm:-0}; [[ "$mm" =~ ^[0-9]+$ ]] || mm=0; [ "$mm" -gt 59 ] && mm=0
  local cron_line=""
  case "$t" in
    1) cron_line="$mm $hh * * * root /sbin/reboot 2>/dev/null || /sbin/shutdown -r now" ;;
    2) read -rp " Hari (0=Min 1=Sen .. 6=Sab) [0]: " wd 2>/dev/null || true; wd=${wd:-0}; [[ "$wd" =~ ^[0-9]$ ]] || wd=0
       cron_line="$mm $hh * * $wd root /sbin/reboot 2>/dev/null || /sbin/shutdown -r now" ;;
    3) read -rp " Tanggal (1-28) [1]: " dm 2>/dev/null || true; dm=${dm:-1}; [[ "$dm" =~ ^[0-9]+$ ]] || dm=1; [ "$dm" -gt 28 ] && dm=28
       cron_line="$mm $hh $dm * * root /sbin/reboot 2>/dev/null || /sbin/shutdown -r now" ;;
    *) echo -e "${RED}Tidak valid${RESET}"; pause; return ;;
  esac
  mkdir -p "$(dirname "$CRON_FILE")" 2>/dev/null || true
  printf "# mytunnel auto-reboot - managed\nSHELL=/bin/bash\nPATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n%s\n" "$cron_line" > "$CRON_FILE" 2>/dev/null
  chmod 644 "$CRON_FILE" 2>/dev/null || true
  if [ -n "$BASE" ]; then mkdir -p /etc/cron.d 2>/dev/null || true; cp -a "$CRON_FILE" /etc/cron.d/mytunnel-reboot 2>/dev/null || true; fi
  fh_log "auto-reboot set: $cron_line"
  echo -e "${GREEN}Jadwal disimpan: $CRON_FILE${RESET}"
  cat "$CRON_FILE" 2>/dev/null | sed 's/^/  /'
  pause
}

main() {
  while true; do
    clear 2>/dev/null || printf "\033c"
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    center_in_box "Reboot VPS"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    show_schedule
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    _menu_row "1.) Set jadwal auto reboot"
    _menu_row "2.) Reboot sekarang"
    _menu_row "3.) Kembali"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    read -rp " Pilih [1-3]: " c 2>/dev/null || c=3
    case "$c" in 1) set_schedule ;; 2) do_reboot_now ;; 3) break ;; *) echo -e "${RED}Tidak valid${RESET}"; sleep 1 ;; esac
  done
}

if [ "${0##*/}" = "reboot.sh" ] || [[ "$0" == *"reboot.sh" ]]; then main "$@"; fi

__EMBED_EOF__
chmod 755 "$ETC/features/reboot.sh"
cat > "$ETC/features/speedtest.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel features/speedtest.sh - speedtest-cli atau curl uji unduh (60 kolom)
# shellcheck disable=SC1091,SC1090,SC2154
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/features_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

pause() { echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }

run_speedtest() {
  echo -e "${CYAN}=== Speed VPS ===${RESET}"
  if command -v speedtest-cli >/dev/null 2>&1; then
    echo -e "${DIM}Menjalankan speedtest-cli...${RESET}"
    speedtest-cli --simple 2>&1 | head -n 20
    pause; return
  fi
  if command -v speedtest >/dev/null 2>&1; then
    # Ookla speedtest 1.2.x TIDAK punya --simple (itu milik speedtest-cli).
    # Pakai --format untuk output ringkas yang bisa dibaca.
    local _f="" _v
    _v=$(speedtest --version 2>/dev/null | grep -oE "1\.[0-9]+\.?[0-9]*" | head -1)
    speedtest --help 2>/dev/null | grep -q -- "--format" && _f="--format=csv"
    echo -e "${DIM}Menjalankan speedtest (Ookla ${_v:-?})...${RESET}"
    if [ -n "$_f" ]; then
      # csv: server,id,lat,lon,ping,download(bps),upload(bps),...
      local _raw
      _raw=$(speedtest -f csv 2>/dev/null | head -1)
      if [ -n "$_raw" ]; then
        printf '%s\n' "$_raw" | awk -F'","' '{
          srv=$1; gsub(/"/,"",srv);
          dl=$6/1000000; ul=$7/1000000;
          # kolom Ookla csv: 0 server,1 id,2 latency,3 jitter,4 packet-loss,5 dl,6 ul
          printf "  Server   : %s\n  Ping     : %.1f ms\n  Download : %.1f Mbps\n  Upload   : %.1f Mbps\n", srv, $3, dl, ul
        }'
      else
        echo -e "${RED}speedtest gagal (cek koneksi)${RESET}"
      fi
    else
      speedtest 2>&1 | head -n 20
    fi
    pause; return
  fi
  echo -e "${YELLOW}speedtest-cli belum ada${RESET}"
  echo -ne " Install? [y/N]: "; read -r a 2>/dev/null || true
  if [[ "$a" =~ ^[Yy]$ ]]; then
    if [ -z "$BASE" ]; then
      apt-get update -y >/dev/null 2>&1; apt-get install -y speedtest-cli >/dev/null 2>&1 && echo -e "${GREEN}Terinstall${RESET}" || pip install speedtest-cli 2>&1 | head -5
    else echo -e "${DIM}[TEST MODE] simulasi install speedtest${RESET}"; fi
    if command -v speedtest-cli >/dev/null 2>&1; then speedtest-cli --simple 2>&1 | head -n 20; pause; return; fi
  fi
  echo -e "${DIM}Fallback: uji unduh 10MB via curl...${RESET}"
  local url="https://cachefly.cachefly.net/10mb.test"
  echo -e " URL: $url"
  local t0 t1 elapsed size_kb speed
  t0=$(date +%s 2>/dev/null)
  size_kb=$(curl -o /dev/null -s -w "%{size_download}" "$url" 2>&1 | head -1)
  t1=$(date +%s 2>/dev/null)
  elapsed=$((t1 - t0)); [ "$elapsed" -eq 0 ] && elapsed=1
  # also try ping
  echo -e " Ping 1.1.1.1: $(ping -c 1 -W 2 1.1.1.1 2>&1 | grep 'time=' | sed 's/.*time=//;s/ ms.*//' | head -1) ms"
  echo -e " Size: $size_kb bytes in ${elapsed}s"
  if [ -n "$size_kb" ] && [[ "$size_kb" =~ ^[0-9]+$ ]]; then
    speed=$((size_kb * 8 / elapsed / 1000))
    echo -e " Speed ~ ${speed} Kbit/s (kasar)"
  fi
  echo -e "${DIM}Untuk hasil akurat, install speedtest-cli${RESET}"
  pause
}

if [ "${0##*/}" = "speedtest.sh" ] || [[ "$0" == *"speedtest.sh" ]]; then run_speedtest; fi

__EMBED_EOF__
chmod 755 "$ETC/features/speedtest.sh"
cat > "$ETC/features/services.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel features/services.sh - cek/start/stop/restart service (60 kolom)
# shellcheck disable=SC1091,SC1090,SC2154
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/features_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

# Daftar lengkap; sebelumnya hanya 8 entri sehingga 9 layanan inti
# (zivpn, squid, slowdns, openvpn, ohp, udpgw, udp-custom, fail2ban, bot)
# tidak pernah ikut diperiksa.
SERVICES="xray nginx sshd dropbear mytunnel-sshws mytunnel-tlsmux mytunnel-stunnel mytunnel-slowdns zivpn squid mytunnel-udpgw mytunnel-ohp-ssh mytunnel-openvpn-tcp mytunnel-openvpn-udp mytunnel-openvpn-ssl udp-custom fail2ban mytunnel-bot cron vnstat ufw"

pause() { echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }

show_all() {
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Check All Service"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  local s st col
  for s in $SERVICES; do
    st=$(fh_svc_status "$s" 2>/dev/null || echo "OFF")
    if [ "$st" = "ON" ]; then col="$GREEN"; else col="$RED"; fi
    printf "${BLUE}│${RESET} %-22s${BOLD}:${RESET} ${col}%-4s${RESET}%-29s${BLUE}│${RESET}\n" "$s" "$st" ""
  done
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _accts=""; for _p in ssh vmess vless trojan; do _n=$(grep -c . "$ETC/db/$_p.txt" 2>/dev/null || true); [[ "$_n" =~ ^[0-9]+$ ]] || _n=0; [ -n "$_accts" ] && _accts="$_accts "; _accts="$_accts$_p=$_n"; done
  printf "%s│${RESET} ${DIM}%s${RESET}%*s %s│${RESET}\n" "$BLUE" "Akun: $_accts" "$((56-${#_accts}-6))" "" "$BLUE"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
}

restart_dead() {
  local s st
  echo -e "${DIM}Restart service yang OFF?${RESET}"
  for s in $SERVICES; do
    [ "$s" = "ufw" ] && continue
    st=$(fh_svc_status "$s" 2>/dev/null || echo "OFF")
    if [ "$st" = "OFF" ]; then
      echo -ne " ${YELLOW}$s OFF, restart? [y/N]: ${RESET}"; read -r a 2>/dev/null || true
      if [[ "$a" =~ ^[Yy]$ ]]; then
        if [ -n "$BASE" ]; then echo "[TEST MODE] simulasi restart $s" | tee -a "$LOG" 2>/dev/null; else
          systemctl restart "$s" 2>/dev/null || service "$s" restart 2>/dev/null || echo -e "${RED}Gagal restart $s${RESET}"; fi
        fh_log "restart $s (from check)"
      fi
    fi
  done
}

manage_one() {
  echo -e "${CYAN}Start/Stop Service${RESET}"
  echo " Pilih: $SERVICES"
  read -rp " Nama service: " s 2>/dev/null || return
  s=$(echo "$s" | tr -d ' \n')
  case " $SERVICES " in *" $s "*) ;; *) echo -e "${RED}Tidak dikenal${RESET}"; pause; return;; esac
  echo " Aksi: start / stop / restart / status"
  read -rp " Aksi: " act 2>/dev/null || return
  act=$(echo "$act" | tr -d ' \n' | tr '[:upper:]' '[:lower:]')
  case "$act" in start|stop|restart|status) ;; *) echo -e "${RED}Tidak valid${RESET}"; pause; return;; esac
  echo -e "${DIM}Menjalankan $act $s...${RESET}"
  if [ -n "$BASE" ]; then
    echo "[TEST MODE] $act $s simulasi" | tee -a "$LOG" 2>/dev/null
    fh_log "$act $s (test)"
  else
    if [ "$act" = "status" ]; then systemctl status "$s" --no-pager 2>&1 | head -n 20
    else systemctl "$act" "$s" 2>&1 | head -n 20; fh_log "$act $s"
    fi
  fi
  pause
}

main() {
  case "${1:-menu}" in
    status) show_all; return ;;
    restart-dead) restart_dead; return ;;
  esac
  while true; do
    clear 2>/dev/null || printf "\033c"
    show_all
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    _menu_row "1.) Restart yang OFF"
    _menu_row "2.) Start/Stop/Restart satu service"
    _menu_row "3.) Refresh"
    _menu_row "4.) Kembali"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    read -rp " Pilih [1-4]: " c 2>/dev/null || c=4
    case "$c" in 1) restart_dead; pause ;; 2) manage_one ;; 3) continue ;; 4) break ;; *) echo -e "${RED}Tidak valid${RESET}"; sleep 1;; esac
  done
}

if [ "${0##*/}" = "services.sh" ] || [[ "$0" == *"services.sh" ]]; then main "$@"; fi

__EMBED_EOF__
chmod 755 "$ETC/features/services.sh"
cat > "$ETC/features/backup.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel features/backup.sh - backup & restore lengkap (kotak biru, 600, validasi, rollback)
# shellcheck disable=SC1091,SC1090,SC2154
set -u
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
[ -z "$BASE" ] && ETC="/etc/mytunnel"
if [ -n "$BASE" ]; then REAL_BACKUP_DIR="$BASE/root/backup"; else REAL_BACKUP_DIR="/root/backup"; fi
LOG="${BASE}/var/log/mytunnel.log"
[ -z "$BASE" ] && LOG="/var/log/mytunnel.log"
XRAY_CFG="/usr/local/etc/xray/config.json"
[ -n "$BASE" ] && [ -f "$BASE/usr/local/etc/xray/config.json" ] && XRAY_CFG="$BASE/usr/local/etc/xray/config.json"
TAR_ROOT="${BASE:-/}"
VERSION="$(cat "${BASE}/etc/mytunnel/VERSION" 2>/dev/null || echo v1.10.5)"
# lib/helpers.sh memakai $MYTUNNEL_PREFIX tanpa default; set -u akan mematikan skrip
# saat source. Isi dulu sebelum memuat helper.
: "${MYTUNNEL_PREFIX:=}"
# Helper bersama (features_helpers -> fh_log/fh_need_confirm, advanced_helpers -> ah_notify_admin)
for _f in "$ETC/lib/features_helpers.sh" "$ETC/lib/advanced_helpers.sh" \
          "$ETC/lib/xray_helpers.sh" "$ETC/lib/proto_helpers.sh" \
          "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do
  [ -f "$_f" ] && . "$_f" 2>/dev/null || true
done
# Sumber di atas boleh mengubah BASE/ETC/XRAY_CFG; paksa lagi agar konsisten.
BASE="${MYTUNNEL_PREFIX:-}"; ETC="${BASE}/etc/mytunnel"; [ -z "$BASE" ] && ETC="/etc/mytunnel"
XRAY_CFG="/usr/local/etc/xray/config.json"
[ -n "$BASE" ] && [ -f "$BASE/usr/local/etc/xray/config.json" ] && XRAY_CFG="$BASE/usr/local/etc/xray/config.json"
TAR_ROOT="${BASE:-/}"

# Ambil entri root dari /etc/shadow untuk ikut backup -> setelah restore,
# password root VPS baru = password root VPS lama (login setelah reboot).
_export_root_shadow_hash() {
  local sh="${TAR_ROOT}/etc/shadow" out="${ETC}/config/.root_shadow"
  [ -f "$sh" ] || return 0
  mkdir -p "${ETC}/config" 2>/dev/null || true
  awk -F: '$1=="root"{print; exit}' "$sh" > "$out" 2>/dev/null || true
  chmod 600 "$out" 2>/dev/null || true
  return 0
}

_root_shadow_line_valid() {
  [ -n "${1:-}" ] || return 1
  case "$1" in root:*) ;; *) return 1 ;; esac
  [ "$(printf '%s' "$1" | awk -F: '{print NF}')" = "9" ] || return 1
  return 0
}

_restore_apply_root_hash() {
  local line="$1" sh="${TAR_ROOT}/etc/shadow" tmpf
  _root_shadow_line_valid "$line" || return 1
  [ -f "$sh" ] || return 1
  tmpf=$(mktemp) || return 1
  if ! ROOT_LINE="$line" awk 'BEGIN{rl=ENVIRON["ROOT_LINE"]; done=0} /^root:/ && !done {print rl; done=1; next} {print} END{if(!done) print rl}' "$sh" > "$tmpf" 2>/dev/null; then
    rm -f "$tmpf" 2>/dev/null; return 1
  fi
  chmod --reference="$sh" "$tmpf" 2>/dev/null || chmod 640 "$tmpf" 2>/dev/null || true
  chown --reference="$sh" "$tmpf" 2>/dev/null || true
  if ! cat "$tmpf" > "$sh" 2>/dev/null; then
    rm -f "$tmpf" 2>/dev/null; return 1
  fi
  rm -f "$tmpf" 2>/dev/null || true
  return 0
}

pause() { [ -n "$MYTUNNEL_PREFIX" ] && return 0; [ ! -t 0 ] && return 0; echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }
_confirm() { declare -f fh_need_confirm >/dev/null 2>&1 && fh_need_confirm "$1" || { local a; read -rp "$1 [y/N]: " a; [[ "$a" =~ ^[yY]$ ]]; }; }

# ---------- helper umum ----------
# Hitung baris akun valid di file db (abaikan komentar/baris kosong)
_count_db() {
  [ -f "$1" ] || { echo 0; return; }
  # grep -c tetap mencetak 0 saat tak ada match tapi exit 1 -> jangan tambah echo 0 lagi
  grep -cE '^[^|#]+[|]' "$1" 2>/dev/null || true
}
# true kalau user ada di /etc/passwd
_sys_user_exists() { id "$1" >/dev/null 2>&1; }
# Ambil IP publik VPS (non-private); kosong kalau tak terdeteksi
_ip_now() {
  local ips
  ips=$( { ip -o -4 addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1
           command -v curl >/dev/null 2>&1 && curl -s -m 8 ifconfig.me 2>/dev/null; } \
         | grep -E '^[0-9]+\.[0-9]+\.' | sort -u )
  echo "$ips" | grep -vE '^(10\.|172\.1[6-9]\.|172\.2[0-9]\.|172\.3[01]\.|127\.|169\.254\.)' | head -1
}
# Baca BOT_TOKEN dan ADMIN_ID dari bot/bot.conf (tanpa meng-source: hindari eksekusi)
_bot_conf() { # $1=var keluar token $2=var keluar admin (nameref)
  local -n _t="$1" _c="$2"
  _t=""; _c=""
  # config bot: bot/bot.conf atau config/bot.conf (cron/bot_notify.sh & advanced_helpers pakai yang kedua)
  local bf
  for bf in "$ETC/bot/bot.conf" "$ETC/config/bot.conf"; do
    [ -f "$bf" ] || continue
    _t=$(sed -n 's/^BOT_TOKEN=.*["'\'']\{1\}\([^"'\'']*\)["'\'']\{1\}.*$/\1/p; s/^BOT_TOKEN=\([^"'\'' ][^"'\'' ]*\).*$/\1/p' "$bf" 2>/dev/null | head -1)
    _c=$(sed -n 's/^ADMIN_ID=.*["'\'']\{1\}\([^"'\'']*\)["'\'']\{1\}.*$/\1/p; s/^ADMIN_ID=\([^"'\'' ][^"'\'' ]*\).*$/\1/p' "$bf" 2>/dev/null | head -1)
    [ -n "$_t" ] && break
  done
}
# Kirim pesan ke admin via bot Telegram; diam bila token/admin kosong
_kirim_telegram() { # $1=teks
  local token admin
  _bot_conf token admin
  { [ -z "$token" ] || [ -z "$admin" ]; } && return 0
  curl -s -m 15 -o /dev/null \
    --data-urlencode "chat_id=$admin" --data-urlencode "text=$1" \
    "https://api.telegram.org/bot${token}/sendMessage" 2>/dev/null || true
}
# Kirim dokumen (arsip/JSON) ke chat admin via sendDocument
_kirim_dokumen() { # $1=file $2=caption
  local token admin f="$1" cap="${2:-}"
  _bot_conf token admin
  { [ -z "$token" ] || [ -z "$admin" ]; } && return 0
  [ -s "$f" ] || return 0
  curl -fsS -4 -m 120 -o /dev/null -F "chat_id=$admin" -F "document=@$f" \
    ${cap:+-F "caption=$cap"} "https://api.telegram.org/bot${token}/sendDocument" 2>/dev/null
}

_kirim_telegram_html() { # $1=teks HTML (blok <pre> bisa dikutip di Telegram)
  local token admin
  _bot_conf token admin
  { [ -z "$token" ] || [ -z "$admin" ]; } && return 0
  curl -s -m 15 -o /dev/null --data-urlencode "chat_id=$admin" \
    --data-urlencode "text=$1" --data-urlencode "parse_mode=HTML" \
    "https://api.telegram.org/bot${token}/sendMessage" 2>/dev/null || true
}

# ---------- daftar item backup ----------
# Semua entri RELATIF terhadap TAR_ROOT; folder/file yang tak ada otomatis dilewati.
_backup_items() {
  BACKUP_ITEMS=()
  [ -d "$ETC" ] && BACKUP_ITEMS+=("etc/mytunnel")
  [ -d "$TAR_ROOT/var/lib/mytunnel" ] && BACKUP_ITEMS+=("var/lib/mytunnel")
  [ -d "$TAR_ROOT/etc/zivpn" ] && BACKUP_ITEMS+=("etc/zivpn")
  [ -d "$TAR_ROOT/etc/stunnel" ] && BACKUP_ITEMS+=("etc/stunnel")
  [ -d "$TAR_ROOT/etc/openvpn" ] && BACKUP_ITEMS+=("etc/openvpn")
  [ -d "$TAR_ROOT/opt/login-report" ] && BACKUP_ITEMS+=("opt/login-report")
  [ -f "$TAR_ROOT/etc/ssh/sshd_config" ] && BACKUP_ITEMS+=("etc/ssh/sshd_config")
  # dropbear: config unit + host key/banner (host key dipakai ulang agar fingerprint klien tetap)
  [ -f "$TAR_ROOT/etc/default/dropbear" ] && BACKUP_ITEMS+=("etc/default/dropbear")
  [ -d "$TAR_ROOT/etc/dropbear" ] && BACKUP_ITEMS+=("etc/dropbear")
  [ -f "$XRAY_CFG" ] && BACKUP_ITEMS+=("${XRAY_CFG#"$TAR_ROOT"}")
  [ -f "$TAR_ROOT/etc/nginx/conf.d/mytunnel.conf" ] && BACKUP_ITEMS+=("etc/nginx/conf.d/mytunnel.conf")
  # locations.inc + realip.conf WAJIB: tanpa keduanya nginx rusak saat restore
  for _inc in "$TAR_ROOT/etc/nginx/conf.d/mytunnel-locations.inc" \
              "$TAR_ROOT/etc/nginx/conf.d/mytunnel-realip.conf"; do
    [ -e "$_inc" ] && BACKUP_ITEMS+=("etc/nginx/conf.d/$(basename "$_inc")")
  done
  [ -d "$TAR_ROOT/etc/mytunnel/cert" ] && BACKUP_ITEMS+=("etc/mytunnel/cert")
  [ -d "$TAR_ROOT/root/.acme.sh" ] && BACKUP_ITEMS+=("root/.acme.sh")
  [ ${#BACKUP_ITEMS[@]} -eq 0 ] && BACKUP_ITEMS+=("etc/mytunnel")
}

# ---------- pembuat arsip zip ----------
# $1=file output ; sisa arg = path relatif terhadap TAR_ROOT.
# Pakai python3 zipfile (stdlib) supaya tidak bergantung pada binari zip.
_zip_create() {
  local out="$1"; shift
  MTK_ROOT="$TAR_ROOT" MTK_ITEMS="$*" python3 - "$out" <<'PYPY'
import os, sys, zipfile
out = sys.argv[1]
root = os.environ["MTK_ROOT"]
n = 0
seen_dirs = set()
def add_dir_entries(base):
    # Tulis entri folder induk (ending '/') dulu: tanpa ini sebagian tool zip
    # di Windows/Android menampilkan arsip 'kosong' walau isinya utuh.
    rel = os.path.relpath(base, root).replace("\\", "/")
    if rel in ("..", ".", ""): return
    parts = rel.split("/")
    for i in range(1, len(parts) + 1):
        d = "/".join(parts[:i]) + "/"
        if d not in seen_dirs:
            seen_dirs.add(d)
            zi = zipfile.ZipInfo(d, date_time=(2020, 1, 1, 0, 0, 0))
            zi.external_attr = 0o40755 << 16 | 0x10
            z.writestr(zi, "")
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    def add_file(fp, rel):
        # set external_attr supaya mode (termasuk +x) ikut tersimpan;
        # extractall() tak memulihkannya, tapi restaure handler memakainya.
        st = os.stat(fp)
        zi = zipfile.ZipInfo(rel, date_time=(2020, 1, 1, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_DEFLATED
        zi.external_attr = (st.st_mode & 0xFFFF) << 16
        with open(fp, "rb") as fh:
            z.writestr(zi, fh.read())
    for rel in os.environ["MTK_ITEMS"].split():
        p = os.path.normpath(os.path.join(root, rel))
        if not os.path.exists(p): continue
        if os.path.isdir(p):
            for base, _dirs, fs in os.walk(p):
                add_dir_entries(base)
                for f in fs:
                    fp = os.path.join(base, f)
                    add_file(fp, os.path.relpath(fp, root))
                    n += 1
        else:
            add_dir_entries(os.path.dirname(p))
            add_file(p, os.path.relpath(p, root))
            n += 1
sys.exit(0 if n else 1)
PYPY
}

# ---------- manifest ----------
# zip: MANIFEST.txt + root/crontab.txt masuk ke arsip. tar.gz: sidecar *.manifest.txt
# (gzip tak bisa di-append). Berisi versi, domain, IP lama, tanggal, jumlah akun.
_write_manifest() { # $1=arsip $2=tmpdir
  local arch="$1" tmp="$2" domain ip_now
  mkdir -p "$tmp/root" 2>/dev/null || true
  domain=$(cat "$ETC/config/domain.txt" 2>/dev/null | tr -d ' \r\n'); [ -z "$domain" ] && domain="-"
  ip_now=$(_ip_now); [ -z "$ip_now" ] && ip_now="-"
  cat > "$tmp/MANIFEST.txt" <<EOF
MYTUNNEL BACKUP MANIFEST
version=$VERSION
tanggal=$(date '+%Y-%m-%d %H:%M:%S %Z')
domain=$domain
ip_lama=$ip_now
ssh_accounts=$(_count_db "$ETC/db/ssh.txt")
vmess_accounts=$(_count_db "$ETC/db/vmess.txt")
vless_accounts=$(_count_db "$ETC/db/vless.txt")
trojan_accounts=$(_count_db "$ETC/db/trojan.txt")
arsip=$(basename "$arch")
EOF
  crontab -l 2>/dev/null > "$tmp/root/crontab.txt" || true
  case "$arch" in
    *.zip)
      python3 - "$arch" "$tmp" <<'PYPY' 2>/dev/null || true
import sys, zipfile, os
arch, tmp = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(arch, "a") as z:
    for rel in ("MANIFEST.txt", "root/crontab.txt"):
        p = os.path.join(tmp, rel)
        if os.path.exists(p) and os.path.getsize(p) > 0:
            z.write(p, rel)
PYPY
      ;;
    *) cp -f "$tmp/MANIFEST.txt" "$arch.manifest.txt" 2>/dev/null || true
       chmod 600 "$arch.manifest.txt" 2>/dev/null || true ;;
  esac
}

# ---------- export akun ke JSON ----------
# Escape aman untuk nilai string JSON (backslash, kutip, newline, tab, CR).
_json_esc() {
  local s="$1"
  s=${s//\\/\\\\}; s=${s//\"/\\\"}
  s=${s//$'\n'/\\n}; s=${s//$'\r'/}; s=${s//$'\t'/\\t}
  printf '%s' "$s"
}

# Bangun array JSON dari file db. $1=proto $2=file db $3=daftar nama field (dipisah spasi)
# Field db selalu: user|secret|expiry|limit_ip|quota|used|status (ssh: user|password|expiry|limit|status)
_json_array() { # $1=proto $2=db $3=fields
  local proto="$1" db="$2" fields="$3" line first=1 out=""
  [ -f "$db" ] || { printf '[]'; return 0; }
  out="["
  while IFS='|' read -r -a F || [ ${#F[@]} -gt 0 ]; do
    [ ${#F[@]} -eq 0 ] && continue
    [ -z "${F[0]}" ] && continue
    case "${F[0]}" in \#*) continue ;; esac
    [ $first -eq 0 ] && out+=","
    first=0
    out+="{"
    local i=0 nf name val sep=""
    for name in $fields; do
      val="${F[$i]:-}"
      if [ "$name" = "limit" ] || [ "$name" = "limit_ip" ] || [ "$name" = "quota" ] || [ "$name" = "used" ]; then
        [[ "$val" =~ ^[0-9]+$ ]] || val=0
      elif [ -z "$val" ]; then
        val="0"
        [ "$name" = "status" ] && val="active"
        [ "$name" = "expiry" ] && val="2099-01-01"
      fi
      out+="$sep\"$name\":\"$(_json_esc "$val")\""
      sep=","
      i=$((i+1))
    done
    out+="}"
  done < "$db"
  out+="]"
  printf '%s' "$out"
}

# Export semua akun ke /root/backup/mytunnel-accounts-<ts>-WIB.json (600).
# Struktur: meta + array per protokol. jq dipakai untuk validasi/pretty-print bila ada.
export_accounts_json() { # $1=opsional path output; echo path ke stdout
  local ts out domain brand total ssh_n vm_n vl_n tr_n tmpjson
  ts=$(date +%Y%m%d-%H%M%S 2>/dev/null)
  out="${1:-$REAL_BACKUP_DIR/mytunnel-accounts-$ts-WIB.json}"
  mkdir -p "$(dirname "$out")" 2>/dev/null || true
  domain=$(cat "$ETC/config/domain.txt" 2>/dev/null | tr -d ' \r\n'); [ -z "$domain" ] && domain="-"
  brand=$(cat "$ETC/config/brand.txt" 2>/dev/null | tr -d '\r\n'); [ -z "$brand" ] && brand="MyTunnel"
  # jalur utama: lib/accounts.py (memverifikasi akun vs sistem + config Xray)
  if command -v python3 >/dev/null 2>&1 && [ -r "$ETC/lib/accounts.py" ]; then
    python3 "$ETC/lib/accounts.py" export --out "$out" >/dev/null 2>&1 && { printf '%s' "$out"; return 0; }
  fi
  ssh_n=$(_count_db "$ETC/db/ssh.txt"); vm_n=$(_count_db "$ETC/db/vmess.txt")
  vl_n=$(_count_db "$ETC/db/vless.txt"); tr_n=$(_count_db "$ETC/db/trojan.txt")
  total=$((ssh_n + vm_n + vl_n + tr_n))
  tmpjson=$(mktemp)
  {
    printf '{\n"meta":{"script":"MyTunnel","version":"%s","brand":"%s","domain":"%s","ip":"%s","created":"%s","total":%d,"count":{"ssh":%d,"vmess":%d,"vless":%d,"trojan":%d}},\n' \
      "$(_json_esc "$VERSION")" "$(_json_esc "$brand")" "$(_json_esc "$domain")" "$(_json_esc "$(_ip_now)")" \
      "$(date '+%Y-%m-%d %H:%M:%S WIB' 2>/dev/null)" "$total" "$ssh_n" "$vm_n" "$vl_n" "$tr_n"
    printf '"ssh":%s,\n'    "$(_json_array ssh    "$ETC/db/ssh.txt"    "user password expiry limit status")"
    printf '"vmess":%s,\n'  "$(_json_array vmess  "$ETC/db/vmess.txt"  "user uuid expiry limit_ip quota used status")"
    printf '"vless":%s,\n'  "$(_json_array vless  "$ETC/db/vless.txt"  "user uuid expiry limit_ip quota used status")"
    printf '"trojan":%s\n'  "$(_json_array trojan "$ETC/db/trojan.txt" "user password expiry limit_ip quota used status")"
    printf '}\n'
  } > "$tmpjson" 2>/dev/null
  # jq (kalau ada) memvalidasi + merapikan; kalau tidak, hasil bash dipakai apa adanya
  if command -v jq >/dev/null 2>&1 && jq -e . "$tmpjson" >/dev/null 2>&1; then
    jq . "$tmpjson" > "$out" 2>/dev/null || cp -f "$tmpjson" "$out" 2>/dev/null
  else
    cp -f "$tmpjson" "$out" 2>/dev/null
  fi
  rm -f "$tmpjson" 2>/dev/null
  chmod 600 "$out" 2>/dev/null || true
  printf '%s' "$out"
}

# ---------- restore dari JSON ----------
# Validasi struktur JSON: harus object dengan minimal satu key akun berupa array.
_json_valid() { # $1=file
  local f="$1"
  [ -s "$f" ] || return 1
  if command -v jq >/dev/null 2>&1; then
    jq -e 'type=="object" and ((.ssh//.vmess//.vless//.trojan)|type=="array")' "$f" >/dev/null 2>&1
  else
    python3 - "$f" <<'PYPY' 2>/dev/null
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    ok = isinstance(d, dict) and any(isinstance(d.get(k), list) for k in ("ssh","vmess","vless","trojan"))
    sys.exit(0 if ok else 1)
except Exception:
    sys.exit(1)
PYPY
  fi
}
# Cetak baris "field1|field2|..." dari JSON (satu baris per akun) untuk proto tertentu.
# $1=file json $2=proto -> stdout TSV dengan pemisah "|"
_json_rows() { # $1=file $2=proto
  local f="$1" p="$2"
  if command -v jq >/dev/null 2>&1; then
    case "$p" in
      ssh)    jq -r '(.ssh//[])[] | [.user//"",.password//"",.expiry//"",(.limit//0|tostring),(.status//"active")] | join("|")' "$f" 2>/dev/null ;;
      vmess|vless) jq -r --arg p "$p" '(.[$p]//[])[] | [.user//"",.uuid//"",.expiry//"",(.limit_ip//0|tostring),(.quota//0|tostring),(.used//0|tostring),(.status//"active")] | join("|")' "$f" 2>/dev/null ;;
      trojan) jq -r '(.trojan//[])[] | [.user//"",.password//"",.expiry//"",(.limit_ip//0|tostring),(.quota//0|tostring),(.used//0|tostring),(.status//"active")] | join("|")' "$f" 2>/dev/null ;;
    esac
  else
    python3 - "$f" "$p" <<'PYPY' 2>/dev/null
import json, sys
d = json.load(open(sys.argv[1])); p = sys.argv[2]
for a in d.get(p) or []:
    if p == "ssh":
        row = [a.get("user",""), a.get("password",""), a.get("expiry",""), str(a.get("limit",0) or 0), a.get("status","active")]
    elif p == "trojan":
        row = [a.get("user",""), a.get("password",""), a.get("expiry",""), str(a.get("limit_ip",0) or 0), str(a.get("quota",0) or 0), str(a.get("used",0) or 0), a.get("status","active")]
    else:
        row = [a.get("user",""), a.get("uuid",""), a.get("expiry",""), str(a.get("limit_ip",0) or 0), str(a.get("quota",0) or 0), str(a.get("used",0) or 0), a.get("status","active")]
    print("|".join(row))
PYPY
  fi
}
# Tulis array akun dari JSON ke db/*.txt tanpa duplikat (user yang sudah ada tetap dipertahankan).
_json_to_db() { # $1=file json $2=proto $3=db target
  local f="$1" p="$2" db="$3" tmp line u added=0
  tmp=$(mktemp)
  # baris lama yang user-nya tidak ada di JSON ikut dipertahankan
  [ -f "$db" ] && cp -f "$db" "$tmp" 2>/dev/null || : > "$tmp"
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    u="${line%%|*}"
    [ -z "$u" ] && continue
    # buang baris lama dengan user sama lalu tambah baris JSON (upgrade data)
    grep -v "^${u}|" "$tmp" > "${tmp}.n" 2>/dev/null || : > "${tmp}.n"
    printf '%s\n' "$line" >> "${tmp}.n"
    mv -f "${tmp}.n" "$tmp"
    added=$((added+1))
  done < <(_json_rows "$f" "$p")
  mkdir -p "$(dirname "$db")" 2>/dev/null || true
  cp -f "$tmp" "$db" 2>/dev/null || true
  rm -f "$tmp" "${tmp}.n" 2>/dev/null
  chmod 600 "$db" 2>/dev/null || true
  echo "$added"
}

# Restore penuh dari JSON: db + user Linux + client Xray. Aman diulang (idempotent).
_restore_from_json() { # $1=file json
  local f="$1" p tdb ok=1 bin out
  local tmpd
  # jalur utama: satu implementasi (accounts.py) yang menulis db + user Linux +
  # config Xray lalu memverifikasi hasilnya.
  if command -v python3 >/dev/null 2>&1 && [ -r "$ETC/lib/accounts.py" ]; then
    echo -e "${DIM}Pulihkan akun (ssh + xray) via accounts.py...${RESET}"
    python3 "$ETC/lib/accounts.py" restore --json "$f" 2>&1 || ok=0
    [ -z "$BASE" ] && _do_restart 2>/dev/null || true
    [ "$ok" -eq 0 ] && echo -e "${RED}Restore JSON TIDAK sepenuhnya cocok — lihat baris [!] di atas.${RESET}"
    declare -f fh_log >/dev/null 2>&1 && fh_log "restore json $(basename "$f")" || true
    [ "$ok" -eq 1 ]; return
  fi
  tmpd=$(mktemp -d)
  # 1) db/*.txt (tambah akun baru, baris lama yang user-nya tak ada tetap dipertahankan)
  for p in ssh vmess vless trojan; do
    tdb="$tmpd/etc/mytunnel/db/$p.txt"
    mkdir -p "$(dirname "$tdb")" 2>/dev/null || true
    _json_to_db "$f" "$p" "$tdb" >/dev/null 2>&1 || true
    if [ -s "$tdb" ]; then
      mkdir -p "$ETC/db" 2>/dev/null || true
      cp -f "$tdb" "$ETC/db/$p.txt" 2>/dev/null || true
      chmod 600 "$ETC/db/$p.txt" 2>/dev/null || true
    fi
  done
  # 2) user Linux SSH (pakai fungsi yang sama dengan restore arsip)
  _restore_ssh "$tmpd"
  # 3) client Xray dari db hasil tulis (jika mudah)
  _xray_sync "$tmpd"
  # 4) validasi config lalu restart
  local out
  if [ -x "$TAR_ROOT/usr/local/bin/xray" ]; then bin="$TAR_ROOT/usr/local/bin/xray"; else bin=$(command -v xray || echo ""); fi
  if [ -n "$bin" ]; then out=$("$bin" run -test -config "$XRAY_CFG" 2>&1) || ok=0; fi
  if [ "$ok" -eq 0 ] && [ -n "${out:-}" ]; then
    echo -e "${RED}Validasi Xray gagal setelah restore JSON:${RESET}"; printf '%s\n' "$out" | head -10
  fi
  if [ -z "$BASE" ]; then _do_restart; fi
  echo -e "${GREEN}Restore akun dari JSON selesai.${RESET}"
  echo -e "${BLUE}┌─ Ringkasan JSON ─────────────────────────────────────────┐${RESET}"
  _menu_row "SSH    : $(_count_db "$ETC/db/ssh.txt") akun (${RESTORE_SUM_SSH_OK:-0} dibuat, ${RESTORE_SUM_SSH_SKIP:-0} skip, ${RESTORE_SUM_SSH_FAIL:-0} gagal)"
  _menu_row "VMess  : $(_count_db "$ETC/db/vmess.txt") akun"
  _menu_row "VLess  : $(_count_db "$ETC/db/vless.txt") akun"
  _menu_row "Trojan : $(_count_db "$ETC/db/trojan.txt") akun"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  [ -z "$BASE" ] && _show_status
  declare -f fh_log >/dev/null 2>&1 && fh_log "restore json $(basename "$f")" || true
  rm -rf "$tmpd" 2>/dev/null || true
  [ "$ok" -eq 1 ]; return
}

# Menu restore JSON: sumber lokal, URL, atau unduh dari bot Telegram (getUpdates).
_restore_json_menu() {
  local src=""
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Restore Akun dari JSON" 2>/dev/null || true
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _menu_row "1.) File JSON lokal"
  _menu_row "2.) URL JSON"
  _menu_row "3.) Ambil JSON terakhir dari bot Telegram"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  local c inp
  read -rp " Pilih [1-3]: " c 2>/dev/null || return
  case "$c" in
    1)
      read -rp " Path file JSON: " inp 2>/dev/null || return
      [ -f "$inp" ] && src="$inp" || { echo -e "${RED}File tidak ada${RESET}"; pause; return; }
      ;;
    2)
      read -rp " URL JSON: " inp 2>/dev/null || return
      case "$inp" in http://*|https://*) ;; *) echo -e "${RED}URL harus http/https${RESET}"; pause; return ;; esac
      src="$REAL_BACKUP_DIR/mytunnel-json-url-$(date +%Y%m%d-%H%M%S).json"
      mkdir -p "$REAL_BACKUP_DIR" 2>/dev/null || true
      curl -fsSL -m 120 -o "$src" "$inp" 2>/dev/null || wget -q -T 60 -O "$src" "$inp" 2>/dev/null || { echo -e "${RED}Unduh gagal${RESET}"; pause; return; }
      ;;
    3)
      local token admin upd file_id url
      _bot_conf token admin
      { [ -z "$token" ] || [ -z "$admin" ]; } && { echo -e "${YELLOW}Bot token/admin tidak ada di config${RESET}"; pause; return; }
      echo -e "${DIM}Mencari dokumen JSON terakhir dari bot...${RESET}"
      upd=$(curl -s -m 20 "https://api.telegram.org/bot${token}/getUpdates?limit=100" 2>/dev/null)
      if command -v jq >/dev/null 2>&1; then
        file_id=$(printf '%s' "$upd" | jq -r '[.result[]?.message.document? | select(.file_name|test("\\.json$"))] | last | .file_id // empty' 2>/dev/null)
      else
        file_id=$(printf '%s' "$upd" | grep -o '"file_id":"[^"]*"' | tail -1 | cut -d'"' -f4)
      fi
      [ -z "$file_id" ] && { echo -e "${YELLOW}Tidak ada dokumen .json di update bot.${RESET}"; pause; return; }
      url=$(curl -s -m 20 "https://api.telegram.org/bot${token}/getFile?file_id=${file_id}" 2>/dev/null | sed -n 's/.*"file_path":"\([^"]*\)".*/\1/p')
      [ -z "$url" ] && { echo -e "${RED}getFile gagal${RESET}"; pause; return; }
      src="$REAL_BACKUP_DIR/mytunnel-json-tg-$(date +%Y%m%d-%H%M%S).json"
      mkdir -p "$REAL_BACKUP_DIR" 2>/dev/null || true
      curl -fsSL -m 120 -o "$src" "https://api.telegram.org/file/bot${token}/${url}" 2>/dev/null || { echo -e "${RED}Unduh file dari Telegram gagal${RESET}"; pause; return; }
      ;;
    *) return ;;
  esac
  [ -s "$src" ] || { echo -e "${RED}File kosong${RESET}"; pause; return; }
  if ! _json_valid "$src"; then
    echo -e "${RED}JSON tidak valid atau tidak berisi array akun. Batal.${RESET}"; pause; return
  fi
  echo -e "${GREEN}JSON valid: $(basename "$src") ($(du -h "$src" | awk '{print $1}'))${RESET}"
  _confirm " Restore akun dari JSON ini? (db & user ditimpa/ditambah)" || { echo "Batal"; pause; return; }
  _restore_from_json "$src"
  pause
}

# ---------- backup ----------
do_backup() {
  mkdir -p "$REAL_BACKUP_DIR" 2>/dev/null || true
  # /root default 700 membuat folder backup tak terlihat SFTP client (Termius dkk.)
  [ -d /root/backup ] && chmod 755 /root 2>/dev/null || true
  chmod 700 "$REAL_BACKUP_DIR" 2>/dev/null || true
  local ts arch tmp json
  ts=$(date +%Y%m%d-%H%M%S 2>/dev/null)
  echo -e "${DIM}Membuat backup...${RESET}"
  # ekspor akun dulu ke etc/mytunnel/export/accounts.json supaya arsip saja
  # (tanpa JSON terpisah) tetap bisa memulihkan akun secara utuh.
  mkdir -p "$ETC/export" 2>/dev/null || true
  if command -v python3 >/dev/null 2>&1 && [ -r "$ETC/lib/accounts.py" ]; then
    python3 "$ETC/lib/accounts.py" export --out "$ETC/export/accounts.json" >/dev/null 2>&1 || true
    chmod 600 "$ETC/export/accounts.json" 2>/dev/null || true
  fi
  _export_root_shadow_hash
  _backup_items
  tmp=$(mktemp -d)
  arch="$REAL_BACKUP_DIR/mytunnel-$ts.zip"
  if ! _zip_create "$arch" "${BACKUP_ITEMS[@]}" 2>/dev/null; then
    # fallback kalau python3 absen/gagal: tar.gz (restore tetap kompatibel)
    rm -f "$arch" 2>/dev/null
    arch="$REAL_BACKUP_DIR/mytunnel-$ts.tar.gz"
    tar -czf "$arch" -C "$TAR_ROOT" "${BACKUP_ITEMS[@]}" 2>/dev/null || true
  fi
  _write_manifest "$arch" "$tmp"
  rm -rf "$tmp" 2>/dev/null || true
    if [ -s "$arch" ]; then
    # 600: arsip memuat password plaintext, UUID, dan private key TLS
    chmod 600 "$arch" 2>/dev/null || true
    echo -e "${GREEN}Backup dibuat: $arch${RESET}"
    ls -lh "$arch" 2>&1 | sed 's/^/  /'
    echo -e "${CYAN}Panduan restore dikirim ke bot (salin blok kode di pesan Telegram).${RESET}"
    declare -f fh_log >/dev/null 2>&1 && fh_log "backup $arch" || true
    _kirim_dokumen "$arch" "$(basename "$arch")" || echo -e "${RED}Gagal kirim ke Telegram${RESET}"
    local brand domain ssh_n vm_n vl_n tr_n tot
    brand=$(cat "$ETC/config/brand.txt" 2>/dev/null | tr -d '\r\n'); [ -z "$brand" ] && brand="MyTunnel"
    domain=$(cat "$ETC/config/domain.txt" 2>/dev/null | tr -d ' \r\n'); [ -z "$domain" ] && domain="-"
    ssh_n=$(_count_db "$ETC/db/ssh.txt"); vm_n=$(_count_db "$ETC/db/vmess.txt")
    vl_n=$(_count_db "$ETC/db/vless.txt"); tr_n=$(_count_db "$ETC/db/trojan.txt")
    tot=$((ssh_n + vm_n + vl_n + tr_n))
    local gtxt
    gtxt="1) SFTP Termius: upload $(basename "$arch") ke /root/backup
2) Terminal:
   bash /etc/mytunnel/features/backup.sh restore-file /root/backup/$(basename "$arch")
3) Wajib cek:
   python3 /etc/mytunnel/lib/accounts.py verify --db-dir /etc/mytunnel/db
   systemctl is-active xray nginx dropbear"
    _kirim_telegram_html "BACKUP OTOMATIS
File    : $(basename "$arch")
Total   : $tot akun
SSH     : $ssh_n
VMESS   : $vm_n
VLESS   : $vl_n
TROJAN  : $tr_n
Brand   : $brand
Domain  : $domain
Tanggal : $(date '+%d-%m-%Y %H:%M:%S WIB' 2>/dev/null)

CARA RESTORE (tekan blok di bawah untuk salin):
<pre>${gtxt}</pre>"
    # simpan 7 terbaru
    local cnt
    cnt=$(_backup_list | wc -l)
    if [ "$cnt" -gt 7 ]; then
      echo -e "${DIM}Ada $cnt backup. Simpan 7 terbaru?${RESET}"
      if _confirm " Hapus backup lama?"; then
        _backup_list | tail -n +8 | while read -r f; do rm -f "$f" 2>/dev/null && echo "  hapus $f"; done
      fi
    fi
  else
    echo -e "${RED}Gagal membuat backup${RESET}"
  fi
  pause
}

# Daftar arsip backup (.zip + .tar.gz), terbaru dulu
_backup_list() { ls -1t "$REAL_BACKUP_DIR"/mytunnel-*.zip "$REAL_BACKUP_DIR"/mytunnel-*.tar.gz 2>/dev/null; }

# ---------- validasi & ekstrak ----------
# Cek integritas arsip SEBELUM restore. 0 = valid.
_arsip_valid() { # $1=arsip
  local f="$1"
  [ -s "$f" ] || return 1
  case "$f" in
    *.zip)
      if command -v unzip >/dev/null 2>&1; then unzip -t "$f" >/dev/null 2>&1 && return 0; fi
      python3 - "$f" <<'PYPY' 2>/dev/null
import sys, zipfile
try:
    with zipfile.ZipFile(sys.argv[1]) as z:
        sys.exit(0 if (z.testzip() is None and z.infolist()) else 1)
except Exception:
    sys.exit(1)
PYPY
      ;;
    *) tar -tzf "$f" >/dev/null 2>&1 ;;
  esac
}

# Ekstrak arsip ke dest. zip -> python3 zipfile, tar.gz -> tar.
_do_extract() { # $1=arsip $2=dest
  local f="$1" dest="$2"
  case "$f" in
    *.zip)
      command -v python3 >/dev/null 2>&1 || return 1
      python3 - "$f" "$dest" <<'PYPY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    z.extractall(sys.argv[2])
    sys.exit(0 if z.infolist() else 1)
PYPY
      ;;
    *) tar -xzf "$f" -C "$dest" 2>&1 ;;
  esac
}

do_list_backup() {
  local files
  files=$(_backup_list)
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Daftar Backup" 2>/dev/null || true
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  if [ ! -d "$REAL_BACKUP_DIR" ] || [ -z "$files" ]; then
    _menu_row "(belum ada backup)"
  else
    printf '%s\n' "$files" | head -n 20 | while read -r f; do
      local sz; sz=$(du -h "$f" 2>/dev/null | awk '{print $1}')
      printf "${BLUE}│${RESET} %-40s %6s%10s${BLUE}│${RESET}\n" "$(basename "$f" | cut -c1-40)" "$sz" ""
    done
  fi
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
}

# ---------- restore akun SSH dari db ----------
# Buat user sistem sesuai cara ssh_helpers.sh: useradd -m -s /bin/false -e <exp+1>,
# chpasswd dari kolom password, chage -E <exp>, lock bila status != active.
# JANGAN sentuh /etc/passwd & /etc/shadow secara langsung; hanya lewat useradd/chpasswd/usermod.
_restore_ssh() { # $1=dir hasil ekstrak
  local db="$1/etc/mytunnel/db/ssh.txt"
  local ok=0 fail=0 skip=0 total=0 user pass exp limit status sys_exp
  RESTORE_SUM_SSH_OK=0; RESTORE_SUM_SSH_FAIL=0; RESTORE_SUM_SSH_SKIP=0
  if [ ! -f "$db" ]; then
    echo -e "${YELLOW}db/ssh.txt tidak ada di arsip, lewati restore SSH.${RESET}"; return 0
  fi
  grep -qx "/bin/false" /etc/shells 2>/dev/null || echo "/bin/false" >> /etc/shells 2>/dev/null || true
  while IFS='|' read -r user pass exp limit status || [ -n "$user" ]; do
    [ -z "$user" ] && continue
    case "$user" in \#*) continue ;; esac
    total=$((total + 1))
    # akun sistem bawaan image (Tencent/Debian) tidak boleh dibuat/diubah
    case "$user" in debian|lighthouse|ubuntu|admin|root) echo "  skip $user (akun sistem)"; skip=$((skip+1)); continue ;; esac
    [ -z "$exp" ] && exp="2099-01-01"
    [ -z "$status" ] && status="active"
    if _sys_user_exists "$user"; then
      # sudah ada: password TETAP disetel ulang dari arsip. Dulu di-skip, jadi
      # user lama dengan password beda tidak bisa login setelah restore.
      [ -n "${pass:-}" ] && printf '%s:%s\n' "$user" "$pass" | chpasswd 2>/dev/null || true
      chage -E "$exp" "$user" 2>/dev/null || usermod -e "$exp" "$user" 2>/dev/null || true
      if [ "$status" != "active" ]; then usermod -L "$user" 2>/dev/null || true; else usermod -U "$user" 2>/dev/null || true; fi
      echo "  skip $user (sudah ada, expiry disinkronkan)"
      skip=$((skip+1)); continue
    fi
    sys_exp=$(date -d "$exp +1 day" +%Y-%m-%d 2>/dev/null || echo "$exp")
    # -m bukan -M: dropbear chdir ke home setelah auth; home tak ada -> koneksi putus
    if ! useradd -m -s /bin/false -e "$sys_exp" "$user" 2>/dev/null; then
      echo -e "  ${RED}gagal useradd $user${RESET}"; fail=$((fail+1)); continue
    fi
    if ! printf '%s:%s\n' "$user" "${pass:-}" | chpasswd 2>/dev/null; then
      echo -e "  ${RED}gagal chpasswd $user${RESET}"; userdel -r "$user" 2>/dev/null || userdel "$user" 2>/dev/null || true
      fail=$((fail+1)); continue
    fi
    chage -E "$exp" "$user" 2>/dev/null || usermod -e "$exp" "$user" 2>/dev/null || true
    [ "$status" != "active" ] && usermod -L "$user" 2>/dev/null || true
    echo -e "  ${GREEN}ok $user (exp $exp, limit ${limit:-0}, $status)${RESET}"
    ok=$((ok+1))
  done < "$db"
  RESTORE_SUM_SSH_OK=$ok; RESTORE_SUM_SSH_FAIL=$fail; RESTORE_SUM_SSH_SKIP=$skip
  echo -e "${BLUE}SSH: $ok dibuat, $skip dilewati, $fail gagal (total $total)${RESET}"
}

# ---------- sinkron config Xray dengan db ----------
# Untuk setiap akun di db/*.txt, pastikan client ada di semua inbound protokolnya.
# xray_add_client sudah idempotent (deteksi email <user>-<proto>@tunnel), jadi aman diulang.
_xray_sync() { # $1=dir hasil ekstrak
  local dir="$1" p u id st db
  if ! declare -f xray_add_client >/dev/null 2>&1; then
    echo -e "${YELLOW}xray_helpers tidak tersedia, config.json dipakai apa adanya.${RESET}"; return 0
  fi
  [ -f "$XRAY_CFG" ] || { echo -e "${YELLOW}config.json tidak ada, lewati sync Xray.${RESET}"; return 0; }
  for p in vmess vless trojan; do
    db="$dir/etc/mytunnel/db/$p.txt"
    [ -f "$db" ] || continue
    while IFS='|' read -r u id exp f4 f5 f6 st || [ -n "$u" ]; do
      [ -z "$u" ] && continue
      case "$u" in \#*) continue ;; esac
      [ -z "$id" ] && continue
      # akun non-active: jangan dimasukkan ke config (expired/locked)
      [ -n "$st" ] && [ "$st" != "active" ] && continue
      xray_add_client "$p" "$id" "$u" >/dev/null 2>&1 || echo "  (gagal sync $p/$u)"
    done < "$db"
  done
}

# ---------- domain / IP berubah ----------
# Bandingkan domain di arsip dengan domain aktif. Tawarkan pakai lama atau pindah domain.
_domain_migrate() { # $1=dir hasil ekstrak
  local dir="$1" d_saved d_now ans cfg_conf="$TAR_ROOT/etc/nginx/conf.d/mytunnel.conf"
  d_saved=$(cat "$dir/etc/mytunnel/config/domain.txt" 2>/dev/null | tr -d ' \r\n')
  d_now=$(cat "$ETC/config/domain.txt" 2>/dev/null | tr -d ' \r\n')
  [ -z "$d_saved" ] && return 0
  [ "$d_saved" = "$d_now" ] && return 0
  echo -e "${YELLOW}Domain berbeda: arsip=$d_saved  sekarang=${d_now:-<kosong>}${RESET}"
  echo " (a) Pakai domain lama ($d_saved) - update A record ke IP $(_ip_now)"
  echo " (b) Pakai domain baru (${d_now:-<kosong>}) - reissue sertifikat"
  read -rp " Pilih [a/b]: " ans 2>/dev/null || ans=a
  [ -z "$ans" ] && ans=a
  case "$ans" in
    b|B)
      # ganti domain di nginx + config xray + stunnel
      [ -f "$cfg_conf" ] && sed -i "s/$d_saved/${d_now}/g" "$cfg_conf" 2>/dev/null || true
      [ -f "$XRAY_CFG" ] && sed -i "s/$d_saved/${d_now}/g" "$XRAY_CFG" 2>/dev/null || true
      if [ -d "$TAR_ROOT/etc/stunnel" ]; then
        grep -rl "$d_saved" "$TAR_ROOT/etc/stunnel" 2>/dev/null | while read -r sf; do
          sed -i "s/$d_saved/${d_now}/g" "$sf" 2>/dev/null || true
        done
      fi
      # sertifikat lama TIDAK dipakai kalau domain berubah: reissue via acme.sh
      local cert_sh="$ETC/setup/cert.sh"
      [ -x "$cert_sh" ] || cert_sh="$ETC/features/domain.sh"
      if [ -x "$cert_sh" ]; then
        echo -e "${DIM}Reissue sertifikat $d_now...${RESET}"
        bash "$cert_sh" "$d_now" >/dev/null 2>&1 || true
      else
        echo -e "${YELLOW}setup/cert.sh tak ada. Reissue manual: acme.sh --issue -d $d_now ...${RESET}"
      fi
      ;;
    *)
      echo -e "${DIM}Pakai domain lama $d_saved. Pastikan A record $d_saved -> $(_ip_now)${RESET}"
      echo "$d_saved" > "$ETC/config/domain.txt" 2>/dev/null || true
      ;;
  esac
}

# ---------- terapkan hasil ekstrak ke sistem ----------
# Idempotent: hanya menyalin yang ada di arsip, db ditaruh sebelum folder lain.
_apply_files() { # $1=dir hasil ekstrak
  local dir="$1" f d
  # db dulu (sumber kebenaran akun)
  if [ -d "$dir/etc/mytunnel/db" ]; then
    mkdir -p "$ETC/db"
    for f in ssh.txt vmess.txt vless.txt trojan.txt; do
      [ -f "$dir/etc/mytunnel/db/$f" ] && cp -f "$dir/etc/mytunnel/db/$f" "$ETC/db/$f" 2>/dev/null || true
    done
    chmod 600 "$ETC/db"/*.txt 2>/dev/null || true
  fi
  [ -d "$dir/etc/mytunnel" ] && cp -a "$dir/etc/mytunnel/." "$ETC/" 2>/dev/null || true
  chmod 600 "$ETC/db"/*.txt 2>/dev/null || true
  if [ ! -s "$ETC/db/ssh.txt" ] && [ -s "$ETC/export/accounts.json" ] && command -v python3 >/dev/null 2>&1; then
    python3 "$ETC/lib/accounts.py" restore --json "$ETC/export/accounts.json" >/dev/null 2>&1 || true
  fi
  [ -f "$dir/usr/local/etc/xray/config.json" ] && cp -f "$dir/usr/local/etc/xray/config.json" "$XRAY_CFG" 2>/dev/null || true
  for d in var/lib/mytunnel etc/zivpn etc/stunnel etc/openvpn opt/login-report; do
    [ -d "$dir/$d" ] || continue
    mkdir -p "/$d" 2>/dev/null || true
    cp -a "$dir/$d/." "/$d/" 2>/dev/null || true
  done
  if [ -f "$dir/etc/ssh/sshd_config" ]; then
    cp -f "$dir/etc/ssh/sshd_config" "$TAR_ROOT/etc/ssh/sshd_config" 2>/dev/null || true
    # Jangan biarkan restore membawa PasswordAuthentication no / drop-in cloudimg
    # yang akan mengunci root setelah _do_restart me-restart ssh.
    local _sc="$TAR_ROOT/etc/ssh/sshd_config" _sd="$TAR_ROOT/etc/ssh/sshd_config.d" _f _b
    if [ -f "$_sc" ]; then
      if grep -qE '^[[:space:]]*PasswordAuthentication[[:space:]]' "$_sc" 2>/dev/null; then
        sed -i -E 's/^[[:space:]]*PasswordAuthentication[[:space:]].*/PasswordAuthentication yes/' "$_sc" 2>/dev/null || true
      else
        echo "PasswordAuthentication yes" >> "$_sc" 2>/dev/null || true
      fi
      if grep -qE '^[[:space:]]*PermitRootLogin[[:space:]]' "$_sc" 2>/dev/null; then
        sed -i -E 's/^[[:space:]]*PermitRootLogin[[:space:]].*/PermitRootLogin yes/' "$_sc" 2>/dev/null || true
      else
        echo "PermitRootLogin yes" >> "$_sc" 2>/dev/null || true
      fi
    fi
    if [ -d "$_sd" ]; then
      [ -f "$_sd/99-mytunnel-harden.conf" ] && [ ! -f "$_sd/00-mytunnel-harden.conf" ] && mv -f "$_sd/99-mytunnel-harden.conf" "$_sd/00-mytunnel-harden.conf" 2>/dev/null || true
      for _f in "$_sd"/*.conf; do
        [ -f "$_f" ] || continue
        _b=${_f##*/}
        case "$_b" in *mytunnel-harden*) continue ;; esac
        sed -i -E 's/^[[:space:]]*PasswordAuthentication[[:space:]]+no.*/PasswordAuthentication yes/' "$_f" 2>/dev/null || true
      done
    fi
  fi
  [ -f "$dir/etc/default/dropbear" ] && cp -f "$dir/etc/default/dropbear" "$TAR_ROOT/etc/default/dropbear" 2>/dev/null || true
  if [ -d "$dir/etc/dropbear" ]; then
    mkdir -p "$TAR_ROOT/etc/dropbear" 2>/dev/null || true
    cp -a "$dir/etc/dropbear/." "$TAR_ROOT/etc/dropbear/" 2>/dev/null || true
    chmod 600 "$TAR_ROOT/etc/dropbear"/*_host_key 2>/dev/null || true
  fi
  # crontab root (termasuk job acme.sh + reload mytunnel)
  [ -s "$dir/root/crontab.txt" ] && crontab "$dir/root/crontab.txt" 2>/dev/null || true
  [ -d "$dir/root/.acme.sh" ] && cp -a "$dir/root/.acme.sh/." "$TAR_ROOT/root/.acme.sh/" 2>/dev/null || true
  # python zipfile.extractall() TIDAK memulihkan mode file -> semua .sh jadi 644 dan
  # menu gagal "Permission denied". Kembalikan bit eksekusi untuk skrip mytunnel.
  find "$ETC" -name '*.sh' -type f -exec chmod +x {} + 2>/dev/null || true
  chmod +x "$TAR_ROOT/usr/local/bin/menu" 2>/dev/null || true
}

# ---------- restart + status layanan ----------
_do_restart() {
  local s
  systemctl daemon-reload 2>/dev/null || true
  for s in nginx xray ssh dropbear stunnel4 zivpn cron; do
    systemctl restart "$s" 2>/dev/null && continue
    # nama unit varian mytunnel (stunnel/udpgw/ohp) sebagai cadangan
    case "$s" in
      stunnel4) systemctl restart mytunnel-stunnel 2>/dev/null || true ;;
    esac
  done
  systemctl restart sshd 2>/dev/null || true
}
# Tampilkan is-active semua layanan inti
_show_status() {
  local s act
  for s in nginx xray ssh dropbear stunnel4 mytunnel-stunnel zivpn cron; do
    systemctl list-unit-files "$s.service" >/dev/null 2>&1 || continue
    act=$(systemctl is-active "$s" 2>/dev/null || true)
    if [ "$act" = "active" ]; then echo -e "  ${GREEN}[aktif]${RESET} $s"
    else echo -e "  ${RED}[$act]${RESET} $s"; fi
  done
}


# Minta password root VPS lama (wajib di menu interaktif) agar password root
# VPS baru ikut tersinkron dan bisa dipakai login setelah restore.
_restore_read_old_root_pass() {
  _RESTORE_ROOT_PASS="${RESTORE_OLD_ROOT_PASS:-}"
  unset RESTORE_OLD_ROOT_PASS 2>/dev/null || true
  if [ -n "${_RESTORE_ROOT_PASS:-}" ]; then return 0; fi
  if [ -n "${BASE:-}" ]; then _RESTORE_ROOT_PASS="test-root-pass"; return 0; fi
  if [ ! -t 0 ]; then
    echo -e "${YELLOW}Peringatan: restore non-interaktif - password root tidak disinkronkan (set RESTORE_OLD_ROOT_PASS jika perlu).${RESET}"
    return 0
  fi
  local p1 p2
  echo -e "${CYAN}Sinkron login root: masukkan password root VPS lama.${RESET}"
  while true; do
    printf " Password root VPS lama (kosong = batal): "
    if ! IFS= read -rs p1; then echo; return 1; fi
    echo
    [ -z "$p1" ] && { echo -e "${YELLOW}Restore dibatalkan (password root VPS lama wajib diisi).${RESET}"; return 1; }
    printf " Ulangi password root VPS lama: "
    if ! IFS= read -rs p2; then echo; return 1; fi
    echo
    if [ "$p1" = "$p2" ]; then
      _RESTORE_ROOT_PASS="$p1"
      unset p1 p2
      return 0
    fi
    echo -e "${RED}Password tidak cocok, ulangi.${RESET}"
  done
}

# ---------- alur restore inti (dipakai do_restore & _restore_from_url) ----------
# $1=arsip. Wajib sudah lolos _arsip_valid.
_restore_apply() { # $1=arsip
  local target="$1" tmp ok=1 had_bg=0 pre_arch="" pre_items=() err
  # 1) snapshot pra-restore (untuk rollback)
  mkdir -p "$REAL_BACKUP_DIR" 2>/dev/null || true
  pre_arch="$REAL_BACKUP_DIR/mytunnel-pre-restore-$(date +%Y%m%d-%H%M%S 2>/dev/null).zip"
  [ -d "$ETC" ] && pre_items+=("etc/mytunnel")
  [ -f "$XRAY_CFG" ] && pre_items+=("${XRAY_CFG#"${TAR_ROOT}"}")
  [ -f "$TAR_ROOT/etc/nginx/conf.d/mytunnel.conf" ] && pre_items+=("etc/nginx/conf.d/mytunnel.conf")
  [ ${#pre_items[@]} -eq 0 ] && pre_items+=("etc/mytunnel")
  if ! _zip_create "$pre_arch" "${pre_items[@]}" 2>/dev/null; then
    rm -f "$pre_arch" 2>/dev/null
    pre_arch="$REAL_BACKUP_DIR/mytunnel-pre-restore-$(date +%Y%m%d-%H%M%S 2>/dev/null).tar.gz"
    tar -czf "$pre_arch" -C "$TAR_ROOT" "${pre_items[@]}" 2>/dev/null || true
  fi
  chmod 600 "$pre_arch" 2>/dev/null || true
  [ -s "$pre_arch" ] || { rm -f "$pre_arch" 2>/dev/null; pre_arch=""; }
  [ -n "$pre_arch" ] && echo -e "${DIM}Snapshot pra-restore: $(basename "$pre_arch")${RESET}"

  # 2) ekstrak ke tmp (tidak menyentuh sistem sampai valid)
  tmp=$(mktemp -d)
  echo -e "${DIM}Ekstrak $(basename "$target")...${RESET}"
  # brand.txt bisa chattr +i: buka kunci sementara
  [ -f "$ETC/lib/brand_guard.sh" ] && . "$ETC/lib/brand_guard.sh" 2>/dev/null || true
  if command -v bg_unlock_file >/dev/null 2>&1; then
    bg_unlock_file "$ETC/config/brand.txt" 2>/dev/null || true
    bg_unlock_file "$ETC/config/.brand.canon" 2>/dev/null || true
    had_bg=1
  fi
  err=$(_do_extract "$target" "$tmp" 2>&1) || ok=0
  [ -n "$err" ] && printf '%s\n' "$err" | head -n 20
  [ "$had_bg" = "1" ] && command -v bg_enforce >/dev/null 2>&1 && bg_enforce >/dev/null 2>&1 || true
  if [ "$ok" -eq 0 ]; then
    echo -e "${RED}Gagal ekstrak. Sistem tidak diubah.${RESET}"
    rm -rf "$tmp" 2>/dev/null; return 1
  fi
  # Hash root VPS lama ikut di archive (backup baru). Kalau belum ada
  # (backup lama), minta password root VPS lama sebagai fallback.
  local root_hash_file="$tmp/etc/mytunnel/config/.root_shadow" root_hash_line=""
  [ -s "$root_hash_file" ] && root_hash_line=$(grep -m1 '^root:' "$root_hash_file" 2>/dev/null || true)
  if ! _root_shadow_line_valid "$root_hash_line"; then
    root_hash_line=""
    _restore_read_old_root_pass || { rm -rf "$tmp" 2>/dev/null; return 1; }
  fi

  # 3) terapkan file + migrasi domain + akun
  _apply_files "$tmp"
  # Cache sysinfo berisi IP/CITY/ISP VPS asal; jangan dipercaya setelah restore.
  rm -f "$ETC/.cache_sysinfo" 2>/dev/null || true
  _domain_migrate "$tmp"
  # Pemulihan akun nyata: user Linux (password+expiry+lock) & client Xray
  # diselaraskan dari db hasil restore, lalu diverifikasi. Fallback lama hanya
  # dipakai bila python3/accounts.py tidak tersedia.
  local acc_ok=1
  if command -v python3 >/dev/null 2>&1 && [ -r "$ETC/lib/accounts.py" ]; then
    python3 "$ETC/lib/accounts.py" restore --db-dir "$ETC/db" 2>&1 || acc_ok=0
  else
    _restore_ssh "$tmp"
    _xray_sync "$tmp"
  fi

  # 4) validasi config SEBELUM restart
  echo -e "${DIM}Validasi config...${RESET}"
  local valid=1 out bin
  if [ -x "$TAR_ROOT/usr/local/bin/xray" ]; then bin="$TAR_ROOT/usr/local/bin/xray"; else bin=$(command -v xray || echo ""); fi
  if [ -n "$bin" ]; then
    out=$("$bin" run -test -config "$XRAY_CFG" 2>&1) || valid=0
    printf '%s\n' "$out" | head -n 15
  elif command -v jq >/dev/null 2>&1; then
    jq . "$XRAY_CFG" >/dev/null 2>&1 || valid=0
  else
    python3 -m json.tool "$XRAY_CFG" >/dev/null 2>&1 || valid=0
  fi
  if [ -z "$BASE" ] && command -v nginx >/dev/null 2>&1; then
    out=$(nginx -t 2>&1) || valid=0
    printf '%s\n' "$out" | head -n 10
  fi

  # 5) gagal validasi -> rollback snapshot
  if [ "$valid" -eq 0 ]; then
    echo -e "${RED}Validasi gagal, rollback...${RESET}"
    if [ -s "$pre_arch" ]; then
      command -v bg_unlock_file >/dev/null 2>&1 && bg_unlock_file "$ETC/config/brand.txt" 2>/dev/null || true
      _do_extract "$pre_arch" "$TAR_ROOT" >/dev/null 2>&1 || true
      command -v bg_enforce >/dev/null 2>&1 && bg_enforce >/dev/null 2>&1 || true
      echo -e "${YELLOW}Rollback selesai. Periksa log.${RESET}"
    fi
    rm -rf "$tmp" 2>/dev/null; return 1
  fi

  # 5b) sinkronkan password root VPS lama -> VPS baru (sebelum restart)
  if [ -n "$root_hash_line" ]; then
    if [ -n "$BASE" ]; then
      echo "[TEST MODE] hash root VPS lama diterapkan" | tee -a "$LOG" 2>/dev/null
    elif _restore_apply_root_hash "$root_hash_line"; then
      echo -e "${GREEN}Password root VPS baru disinkronkan dengan VPS lama.${RESET}"
    else
      echo -e "${RED}GAGAL menerapkan hash root VPS lama; restore dihentikan sebelum restart.${RESET}"
      rm -rf "$tmp" 2>/dev/null || true
      return 1
    fi
  elif [ -n "${_RESTORE_ROOT_PASS:-}" ]; then
    if [ -n "$BASE" ]; then
      echo "[TEST MODE] password root disinkronkan dengan VPS lama" | tee -a "$LOG" 2>/dev/null
    elif command -v chpasswd >/dev/null 2>&1; then
      if printf 'root:%s\n' "$_RESTORE_ROOT_PASS" | chpasswd 2>/dev/null; then
        echo -e "${GREEN}Password root VPS baru disinkronkan dengan VPS lama.${RESET}"
      else
        echo -e "${RED}GAGAL menyetel password root VPS lama; restore dihentikan sebelum restart.${RESET}"
        unset _RESTORE_ROOT_PASS
        rm -rf "$tmp" 2>/dev/null || true
        return 1
      fi
    else
      echo -e "${YELLOW}chpasswd tidak tersedia; password root tidak diubah.${RESET}"
    fi
  fi
  unset _RESTORE_ROOT_PASS 2>/dev/null || true
  # 6) restart + ringkasan
  if [ -n "$BASE" ]; then
    echo "[TEST MODE] simulasi restart layanan" | tee -a "$LOG" 2>/dev/null
  else
    _do_restart
  fi
  local ssh_n vm_n vl_n tr_n
  ssh_n=$(_count_db "$ETC/db/ssh.txt"); vm_n=$(_count_db "$ETC/db/vmess.txt")
  vl_n=$(_count_db "$ETC/db/vless.txt"); tr_n=$(_count_db "$ETC/db/trojan.txt")
  if [ "${acc_ok:-1}" -eq 0 ]; then
    echo -e "${RED}PERINGATAN: sinkronisasi akun tidak sepenuhnya cocok (lihat [!] di atas).${RESET}"
  fi
  echo -e "${GREEN}Restore selesai: $(basename "$target")${RESET}"
  echo -e "${BLUE}┌─ Ringkasan ──────────────────────────────────────────────┐${RESET}"
  _menu_row "SSH    : $ssh_n akun (akun sistem diselaraskan; lihat blok [restore]/[ssh] di atas)"
  _menu_row "VMess  : $vm_n akun"
  _menu_row "VLess  : $vl_n akun"
  _menu_row "Trojan : $tr_n akun"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  [ -z "$BASE" ] && _show_status
  declare -f fh_log >/dev/null 2>&1 && fh_log "restore $(basename "$target")" || true
  _kirim_telegram "Restore mytunnel selesai: $(basename "$target")
SSH=$ssh_n (ok ${RESTORE_SUM_SSH_OK}/skip ${RESTORE_SUM_SSH_SKIP}/fail ${RESTORE_SUM_SSH_FAIL}) VMess=$vm_n VLess=$vl_n Trojan=$tr_n"
  rm -rf "$tmp" 2>/dev/null || true
  # 7) wajib reboot agar semua sinkron; setelah reboot login root = password VPS lama
  if [ -n "$BASE" ]; then
    echo "[TEST MODE] simulasi reboot setelah restore" | tee -a "$LOG" 2>/dev/null
  elif [ "${RESTORE_NO_REBOOT:-0}" != "1" ] && [ -t 0 ]; then
    echo -e "${CYAN}Restore selesai. VPS di-reboot sekarang agar semua sinkron.${RESET}"
    echo -e "${DIM}Setelah reboot, login root VPS baru memakai password root VPS lama.${RESET}"
    sync 2>/dev/null || true
    sleep 2
    systemctl reboot --no-block 2>/dev/null || reboot >/dev/null 2>&1 || true
  else
    echo -e "${YELLOW}Restore selesai. Reboot VPS sekarang agar semua sinkron, lalu login dengan password root VPS lama: reboot${RESET}"
  fi
  return 0
}

do_restore() {
  do_list_backup
  local files n sel target
  files=$(_backup_list)
  [ -z "$files" ] && { echo -e "${YELLOW}Tidak ada backup${RESET}"; pause; return; }
  n=$(printf '%s\n' "$files" | wc -l)
  echo -e " Pilih 1-$n atau kosongkan batal"
  read -rp " Nomor: " sel 2>/dev/null || return
  [ -z "$sel" ] && { echo "Batal"; pause; return; }
  [[ "$sel" =~ ^[0-9]+$ ]] || { echo -e "${RED}Tidak valid${RESET}"; pause; return; }
  target=$(printf '%s\n' "$files" | sed -n "${sel}p" 2>/dev/null)
  { [ -z "$target" ] || [ ! -f "$target" ]; } && { echo -e "${RED}Tidak ditemukan${RESET}"; pause; return; }
  if ! _arsip_valid "$target"; then
    echo -e "${RED}Arsip rusak/tidak terbaca: $(basename "$target"). Restore dibatalkan.${RESET}"; pause; return
  fi
  echo -e "${YELLOW}Restore akan menimpa config & db sekarang!${RESET}"
  echo -e "${DIM}Jika arsip lama belum memuat data root, siapkan password root VPS lama.${RESET}"
  _confirm " Lanjut restore $(basename "$target")?" || { echo "Batal"; pause; return; }
  _restore_apply "$target"
  pause
}

# ---------- restore dari URL (arsip di host lain/Telegram CDN) ----------
_restore_from_url() {
  local url out target
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Restore dari URL" 2>/dev/null || true
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  read -rp " URL arsip (.zip/.tar.gz): " url 2>/dev/null || return
  [ -z "$url" ] && return
  case "$url" in
    http://*|https://*) ;;
    *) echo -e "${RED}URL harus http/https${RESET}"; pause; return ;;
  esac
  mkdir -p "$REAL_BACKUP_DIR" 2>/dev/null || true
  case "$url" in
    *.tar.gz|*.tgz) target="$REAL_BACKUP_DIR/mytunnel-url-$(date +%Y%m%d-%H%M%S).tar.gz" ;;
    *) target="$REAL_BACKUP_DIR/mytunnel-url-$(date +%Y%m%d-%H%M%S).zip" ;;
  esac
  echo -e "${DIM}Unduh...${RESET}"
  if command -v curl >/dev/null 2>&1; then
    out=$(curl -fsSL -m 180 -o "$target" "$url" 2>&1) || out="curl gagal"
  else
    out=$(wget -q -T 60 -O "$target" "$url" 2>&1) || out="wget gagal"
  fi
  [ -s "$target" ] || { echo -e "${RED}Unduh gagal: $out${RESET}"; rm -f "$target"; pause; return; }
  chmod 600 "$target" 2>/dev/null || true
  if ! _arsip_valid "$target"; then
    echo -e "${RED}Arsip tidak valid: $(basename "$target")${RESET}"; rm -f "$target"; pause; return
  fi
  echo -e "${GREEN}Arsip valid: $(du -h "$target" | awk '{print $1}')${RESET}"
  _confirm " Restore dari arsip ini? (config sekarang ditimpa)" || { echo "Batal"; rm -f "$target"; pause; return; }
  _restore_apply "$target" && rm -f "$target" 2>/dev/null
  pause
}

main() {
  case "${1:-menu}" in
    backup) do_backup; return ;;
    restore) do_restore; return ;;
    list) do_list_backup; return ;;
    url) _restore_from_url; return ;;
    export-json) export_accounts_json; return ;;
    restore-json) _restore_json_menu; return ;;
    restore-file) # $2=arsip zip/tar.gz (non-interaktif, dipakai bot/otomasi)
      [ -n "${2:-}" ] && [ -s "${2:-}" ] || { echo "usage: backup.sh restore-file <arsip>" >&2; return 2; }
      _arsip_valid "$2" || { echo "Arsip tidak valid: $2" >&2; return 2; }
      _restore_apply "$2"; return ;;
    restore-json-file) # $2=path json (non-interaktif, dipakai bot/otomasi)
      [ -n "${2:-}" ] && [ -s "${2:-}" ] || { echo "usage: backup.sh restore-json-file <file.json>" >&2; return 2; }
      _json_valid "$2" || { echo "JSON tidak valid" >&2; return 2; }
      _restore_from_json "$2"; return ;;
  esac
  while true; do
    clear 2>/dev/null || printf "\033c"
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    center_in_box "Backup & Restore" 2>/dev/null || true
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    do_list_backup
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    _menu_row "1.) Backup sekarang (zip + JSON + kirim bot)"
    _menu_row "2.) Restore dari backup lokal"
    _menu_row "3.) Restore dari URL"
    _menu_row "4.) Restore akun dari JSON"
    _menu_row "5.) Kembali"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    read -rp " Pilih [1-5]: " c 2>/dev/null || c=5
    case "$c" in
      1) do_backup ;;
      2) do_restore ;;
      3) _restore_from_url ;;
      4) _restore_json_menu ;;
      5) break ;;
      *) echo -e "${RED}Tidak valid${RESET}"; sleep 1 ;;
    esac
  done
}

if [ "${0##*/}" = "backup.sh" ] || [[ "$0" == *"backup.sh" ]]; then main "$@"; fi
__EMBED_EOF__
chmod 755 "$ETC/features/backup.sh"
cat > "$ETC/features/domain.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel features/domain.sh - ganti domain + cert baru (konfirmasi, validasi, rollback)
# shellcheck disable=SC1091,SC1090,SC2154
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
DOMAIN_FILE="$ETC/config/domain.txt"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/features_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

pause() { echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }

validate_domain() {
  local d="$1"
  [[ "$d" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)+$ ]] || return 1
  [ "${#d}" -le 253 ] || return 1
  return 0
}

main() {
  local cur new
  cur=$(cat "$DOMAIN_FILE" 2>/dev/null | head -1 | tr -d ' \n'); [ -z "$cur" ] && cur="-"
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Change Domain VPS"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e " Domain sekarang: ${CYAN}$cur${RESET}"
  echo -e "${YELLOW}Akun lama perlu link baru setelah ganti domain!${RESET}"
  read -rp " Domain baru (kosong batal): " new 2>/dev/null || return
  new=$(echo "$new" | tr -d ' \n' | tr '[:upper:]' '[:lower:]')
  [ -z "$new" ] && { echo "Batal"; pause; return; }
  if ! validate_domain "$new"; then echo -e "${RED}Format domain tidak valid${RESET}"; pause; return; fi
  if [ -n "$BASE" ] && [ -n "$MYTUNNEL_DOMAIN" ]; then
    # TEST MODE: respect env override? still use input
    true
  fi
  # Cek DNS A record (perlu dig/getent/host curl doh)
  local pub_ip dns_ip
  pub_ip=$(curl -s4 --max-time 5 https://api.ipify.org 2>/dev/null || curl -s4 --max-time 5 https://ifconfig.me 2>/dev/null | head -c 32)
  if command -v dig >/dev/null 2>&1; then dns_ip=$(dig +short A "$new" 2>/dev/null | head -1 | tr -d ' \n')
  elif command -v getent >/dev/null 2>&1; then dns_ip=$(getent hosts "$new" 2>/dev/null | awk '{print $1}' | head -1)
  elif command -v host >/dev/null 2>&1; then dns_ip=$(host -t A "$new" 2>/dev/null | awk '{print $4}' | head -1)
  else dns_ip=""
  fi
  if [ -n "$dns_ip" ] && [ -n "$pub_ip" ] && [ "$dns_ip" != "$pub_ip" ]; then
    echo -e "${YELLOW}Peringatan: A record $new -> $dns_ip tidak cocok IP VPS $pub_ip${RESET}"
    if ! fh_need_confirm " Tetap lanjut?"; then echo "Batal"; pause; return; fi
  elif [ -z "$dns_ip" ]; then
    echo -e "${YELLOW}Tidak bisa resolve A record $new (cek DNS)${RESET}"
    if ! fh_need_confirm " Tetap lanjut?"; then echo "Batal"; pause; return; fi
  else
    echo -e "${GREEN}DNS OK: $new -> $dns_ip${RESET}"
  fi
  if ! fh_need_confirm " Ganti domain ke $new ?"; then echo "Batal"; pause; return; fi

  local bak
  bak=$(fh_backup_file "$DOMAIN_FILE" 2>/dev/null)
  echo "$new" > "$DOMAIN_FILE" 2>/dev/null
  chmod 644 "$DOMAIN_FILE" 2>/dev/null || true
  # Backup cert & nginx conf for rollback
  local cert_bak nginx_bak
  cert_bak=$(fh_backup_file "${BASE}/etc/mytunnel/cert/fullchain.crt" 2>/dev/null)
  nginx_bak=$(fh_backup_file "${BASE}/etc/nginx/conf.d/mytunnel.conf" 2>/dev/null)
  [ -z "$cert_bak" ] && cert_bak=$(fh_backup_file "/etc/mytunnel/cert/fullchain.crt" 2>/dev/null)
  [ -z "$nginx_bak" ] && nginx_bak=$(fh_backup_file "/etc/nginx/conf.d/mytunnel.conf" 2>/dev/null)

  echo -e "${DIM}Issue sertifikat baru...${RESET}"
  local cert_ok=1
  if [ -x "$ETC/setup/cert.sh" ]; then
    # JANGAN `| tee | tail` lalu andai exit code: pipeline selalu return status terakhir
    # (tail) = 0, jadi kegagalan cert.sh selalu ketutup. Cek cert-nya langsung.
    bash "$ETC/setup/cert.sh" 2>&1 | tee -a "$LOG" 2>&1 | tail -n 30
    local _c="$ETC/cert/fullchain.crt" _k="$ETC/cert/private.key"
    if [ ! -s "$_c" ] || [ ! -s "$_k" ]; then
      cert_ok=0
    elif ! openssl x509 -in "$_c" -noout >/dev/null 2>&1; then
      cert_ok=0
    else
      local _cp _kp
      _cp=$(openssl x509 -in "$_c" -noout -pubkey 2>/dev/null | openssl md5)
      _kp=$(openssl pkey -in "$_k" -pubout 2>/dev/null | openssl md5)
      [ -z "$_cp" ] || [ "$_cp" != "$_kp" ] && cert_ok=0
    fi
    # WAJIB: cert harus milik domain BARU, bukan cert lama yang kebetulan masih valid
    # tanpa cek ini domain.txt ganti tapi 443 tetap menyajikan cert domain lama
    if [ "$cert_ok" -eq 1 ]; then
      local _cn _san
      _cn=$(openssl x509 -in "$ETC/cert/fullchain.crt" -noout -subject -nameopt RFC2253 2>/dev/null | tr ',' '\n' | sed -n 's/^\(subject=\)\{0,1\}CN=//p' | head -1 | tr -d '\n' | tr '[:upper:]' '[:lower:]')
      _san=$(openssl x509 -in "$ETC/cert/fullchain.crt" -noout -ext subjectAltName 2>/dev/null | grep -io "DNS:$new\b" | head -1)
      if [ "$_cn" != "$new" ] && [ -z "$_san" ]; then
        cert_ok=0
        echo -e "${RED}Cert hasil issue bukan untuk $new (CN=$_cn) -> rollback${RESET}"
      fi
    fi
    [ "$cert_ok" -eq 0 ] && echo -e "${RED}Cert tidak valid setelah issue -> rollback${RESET}"
  else
    # TEST MODE: dummy cert
    mkdir -p "${BASE}/etc/mytunnel/cert" 2>/dev/null || true
    openssl req -x509 -newkey rsa:2048 -nodes -keyout "${BASE}/etc/mytunnel/cert/private.key" -out "${BASE}/etc/mytunnel/cert/fullchain.crt" -days 1 -subj "/CN=$new" 2>/dev/null || true
    chmod 600 "${BASE}/etc/mytunnel/cert/private.key" 2>/dev/null || true
    chmod 644 "${BASE}/etc/mytunnel/cert/fullchain.crt" 2>/dev/null || true
  fi

  if [ "$cert_ok" -eq 0 ]; then
    echo -e "${RED}Gagal issue cert, rollback domain + pasang cert lama${RESET}"
    if [ -n "$bak" ] && [ -f "$bak" ]; then cp -a "$bak" "$DOMAIN_FILE" 2>/dev/null || true; fi
    # pasang ulang cert terakhir yang valid supaya nginx tidak mati
    local _lastc _lastk
    _lastc=$(ls -t "${ETC}"/cert/fullchain.crt.bak-* 2>/dev/null | while read -r f; do [ -s "$f" ] && openssl x509 -in "$f" -noout >/dev/null 2>&1 && { echo "$f"; break; }; done)
    _lastk=$(ls -t "${ETC}"/cert/private.key.bak-* 2>/dev/null | head -1)
    if [ -n "$_lastc" ] && [ -f "$_lastk" ]; then
      cp -f "$_lastc" "${ETC}/cert/fullchain.crt"; cp -f "$_lastk" "${ETC}/cert/private.key"
      chmod 644 "${ETC}/cert/fullchain.crt"; chmod 600 "${ETC}/cert/private.key"
      systemctl restart nginx 2>/dev/null && echo -e "${GREEN}Cert lama dipulihkan, nginx hidup lagi${RESET}"
    else
      echo -e "${YELLOW}Tidak ada backup cert valid - jalankan manual: setup/cert.sh${RESET}"
    fi
    pause; return
  fi

  # Update nginx
  echo -e "${DIM}Update Nginx...${RESET}"
  local nginx_ok=1
  if [ -x "$ETC/setup/nginx.sh" ]; then
    bash "$ETC/setup/nginx.sh" 2>&1 | tee -a "$LOG" 2>&1 | tail -n 30
  nginx -t >/dev/null 2>&1 || nginx_ok=0
  else
    # TEST: just patch server_name if exists
    if [ -f "${BASE}/etc/nginx/conf.d/mytunnel.conf" ]; then
      sed -i "s/server_name [^;]*;/server_name $new;/" "${BASE}/etc/nginx/conf.d/mytunnel.conf" 2>/dev/null || true
    fi
  fi

  if [ "$nginx_ok" -eq 0 ]; then
    echo -e "${RED}Gagal update Nginx, rollback${RESET}"
    if [ -n "$bak" ] && [ -f "$bak" ]; then cp -a "$bak" "$DOMAIN_FILE" 2>/dev/null || true; fi
    [ -n "$cert_bak" ] && [ -f "$cert_bak" ] && cp -a "$cert_bak" "${BASE}/etc/mytunnel/cert/fullchain.crt" 2>/dev/null || true
    [ -n "$nginx_bak" ] && [ -f "$nginx_bak" ] && cp -a "$nginx_bak" "${BASE}/etc/nginx/conf.d/mytunnel.conf" 2>/dev/null || true
    pause; return
  fi

  # validasi nginx -t
  if [ -z "$BASE" ]; then
    if ! nginx -t 2>&1 | head -n 10; then
      echo -e "${RED}nginx -t gagal, rollback${RESET}"
      if [ -n "$bak" ] && [ -f "$bak" ]; then cp -a "$bak" "$DOMAIN_FILE" 2>/dev/null || true; fi
      pause; return
    fi
    systemctl reload nginx 2>/dev/null || nginx -s reload 2>/dev/null || true
  else
    if [ -f "${BASE}/etc/nginx/nginx.conf" ] && command -v nginx >/dev/null 2>&1; then
      if ! nginx -t -c "${BASE}/etc/nginx/nginx.conf" 2>&1 | head -n 10; then
        echo -e "${YELLOW}nginx -t gagal (test), cek conf${RESET}"
      fi
    fi
  fi

  # semua service yang pegang cert di memori harus restart/reload, bukan cuma nginx
  if [ -z "$BASE" ]; then
    local svc
    for svc in stunnel4 xray; do
      systemctl is-active --quiet "$svc" 2>/dev/null || continue
      if systemctl restart "$svc" 2>/dev/null; then
        echo -e "${GREEN}$svc restart OK (cert baru dipakai)${RESET}"
      else
        echo -e "${RED}Restart $svc gagal - cek: systemctl status $svc${RESET}"
      fi
    done
    # stunnel belum aktif di test/skim, tetap pastikan jangan tertinggal
    grep -q "stunnel.pem" /etc/stunnel/stunnel.conf 2>/dev/null && \
      echo -e "${DIM}stunnel 443 pakai /etc/stunnel/stunnel.pem - sudah di-update cert.sh${RESET}"
  fi

  echo -e "${GREEN}Domain diganti: $new${RESET}"
  echo -e "${YELLOW}Link lama perlu generate ulang (domain di link)${RESET}"
  echo -e " menu 2/3/4 -> pilih ${CYAN}list${RESET} lalu export ulang link ${CYAN}$new${RESET}"
  fh_log "domain -> $new (xray restarted)"
  pause
}

if [ "${0##*/}" = "domain.sh" ] || [[ "$0" == *"domain.sh" ]]; then main "$@"; fi
__EMBED_EOF__
chmod 755 "$ETC/features/domain.sh" 2>/dev/null || true

cat > "$ETC/features/banner.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel features/banner.sh - edit banner SSH & response halaman web (60 kolom) - FIX HTML multiline
# shellcheck disable=SC1091,SC2154,SC1090,SC2034
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
BANNER_FILE="$ETC/config/banner.txt"
NGINX_CONF="${BASE}/etc/nginx/conf.d/mytunnel.conf"
[ -z "$BASE" ] && NGINX_CONF="/etc/nginx/conf.d/mytunnel.conf"
LOG="${BASE}/var/log/mytunnel.log"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/features_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done
# banner guard
[ -f "$ETC/lib/banner_guard.sh" ] && . "$ETC/lib/banner_guard.sh" 2>/dev/null || true

pause() { echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }

edit_banner() {
  local cur preview
  if [ -f "$BANNER_FILE" ]; then cur=$(cat "$BANNER_FILE" 2>/dev/null | head -c 200); else cur=""; fi
  [ -z "$cur" ] && cur=" | SUNEK VPN - No hacking, use legally |"
  preview=$(echo "$cur" | head -n 3 | tr -d '\r' | cut -c1-60)
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Change Banner SSH"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e " Saat ini (${CYAN}$(wc -c < "$BANNER_FILE" 2>/dev/null || echo 0) bytes${RESET}): ${CYAN}$preview${RESET} ..."
  echo -e "${DIM}Banner tampil saat SSH login (Dropbear/OpenSSH). HTML boleh, multiline OK.${RESET}"
  echo -e "${YELLOW} Paste banner baru (boleh multi-baris). Akhiri dengan baris tunggal '.' lalu Enter.${RESET}"
  echo -e "${DIM} Kosong (langsung '.' ) = batal. Ctrl+D juga bisa akhiri.${RESET}"
  local nb="" line
  nb=""
  while IFS= read -r line 2>/dev/null || [ -n "$line" ]; do
    [ "$line" = "." ] && break
    if [ -z "$nb" ]; then nb="$line"; else nb="$nb
$line"; fi
  done
  # trim leading/trailing empty lines but keep inner HTML
  # remove one leading newline if any
  if [ -z "$nb" ]; then echo "Batal"; pause; return; fi
  # validate not binary control except newline/tab
  if printf "%s" "$nb" | grep -q $'[\x00\x01\x02\x03\x04\x05\x06\x07\x08\x0B\x0C\x0E\x0F\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1A\x1B\x1C\x1D\x1E\x1F\x7F]' 2>/dev/null; then echo -e "${RED}Karakter kontrol tidak boleh${RESET}"; pause; return; fi
  if [ "${#nb}" -gt 8192 ]; then echo -e "${RED}Terlalu panjang (max 8192)${RESET}"; pause; return; fi
  local bak
  bak=$(fh_backup_file "$BANNER_FILE" 2>/dev/null || echo "")
  printf "%s" "$nb" > "$BANNER_FILE" 2>/dev/null
  chmod 644 "$BANNER_FILE" 2>/dev/null || true
  mkdir -p "${BASE}/etc/dropbear" 2>/dev/null || true
  cp -a "$BANNER_FILE" "${BASE}/etc/dropbear/banner" 2>/dev/null || true
  if [ -z "$BASE" ]; then
    mkdir -p /etc/dropbear 2>/dev/null || true
    cp -a "$BANNER_FILE" /etc/dropbear/banner 2>/dev/null || true
    # also ensure sshd banner for openssh
    if [ -f /etc/ssh/sshd_config ]; then
      if grep -q "^Banner" /etc/ssh/sshd_config 2>/dev/null; then
        sed -i "s|^Banner.*|Banner /etc/dropbear/banner|" /etc/ssh/sshd_config 2>/dev/null || true
      else
        echo "Banner /etc/dropbear/banner" >> /etc/ssh/sshd_config 2>/dev/null || true
      fi
      if command -v bg_sshd_lockout_guard >/dev/null 2>&1; then
        if bg_sshd_lockout_guard; then
          systemctl reload sshd 2>/dev/null || service ssh reload 2>/dev/null || true
        else
          echo -e "${YELLOW}Reload OpenSSH dilewati agar login tidak terkunci. Banner Dropbear tetap diperbarui.${RESET}"
        fi
      else
        systemctl reload sshd 2>/dev/null || service ssh reload 2>/dev/null || true
      fi
    fi
    systemctl restart dropbear 2>/dev/null || service dropbear restart 2>/dev/null || true
  fi
  echo -e "${GREEN}Banner diubah ($(wc -c < "$BANNER_FILE" 2>/dev/null | tr -d ' ') bytes)${RESET}"
  fh_log "banner updated $(wc -c < "$BANNER_FILE" 2>/dev/null | tr -d ' ') bytes" 2>/dev/null || true
  bg_enforce 2>/dev/null || true
  pauserce 2>/dev/null || true
}

edit_response() {
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Change Response (Nginx)"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  local cur=""
  local resp_file="${BASE}/etc/mytunnel/config/response.html"
  [ -z "$BASE" ] && resp_file="/etc/mytunnel/config/response.html"
  local www_file="/var/www/html/mytunnel-response.html"
  [ -n "$BASE" ] && www_file="${BASE}/var/www/html/mytunnel-response.html"
  if [ -f "$resp_file" ]; then cur=$(head -c 200 "$resp_file" 2>/dev/null | tr '\n' ' ' | cut -c1-80); else cur="(default 204/404)"; fi
  echo -e " Saat ini: ${DIM}$cur${RESET}"
  echo -e " HTML untuk path selain WS/gRPC (akses domain via browser)."
  echo -e " Kosong = balikin default 204. Multi-baris OK, akhiri '.'"
  echo -e "${YELLOW} Paste HTML baru (akhiri '.' di baris baru, kosong batal):${RESET}"
  local html="" line
  html=""
  while IFS= read -r line 2>/dev/null || [ -n "$line" ]; do
    [ "$line" = "." ] && break
    if [ -z "$html" ]; then html="$line"; else html="$html
$line"; fi
  done
  if [ -z "$html" ]; then echo "Batal"; pause; return; fi
  # kosong khusus: ketik 'RESET' untuk balikin default
  if [ "$html" = "RESET" ]; then
    rm -f "$resp_file" "$www_file" 2>/dev/null || true
    html=""
  fi
  if [ -n "$html" ]; then
    if printf "%s" "$html" | grep -q $'[\x00\x01\x02\x03\x04\x05\x06\x07\x08\x0B\x0C\x0E\x0F\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1A\x1B\x1C\x1D\x1E\x1F\x7F]' 2>/dev/null; then echo -e "${RED}Karakter kontrol tidak boleh${RESET}"; pause; return; fi
    if [ "${#html}" -gt 8192 ]; then echo -e "${RED}Terlalu panjang (max 8192)${RESET}"; pause; return; fi
  fi
  local bak
  bak=$(fh_backup_file "$NGINX_CONF" 2>/dev/null || echo "")
  mkdir -p "$(dirname "$resp_file")" "$(dirname "$www_file")" 2>/dev/null || true
  if [ -n "$html" ]; then
    printf "%s" "$html" > "$resp_file" 2>/dev/null
    chmod 644 "$resp_file" 2>/dev/null || true
    printf "%s" "$html" > "$www_file" 2>/dev/null
    chmod 644 "$www_file" 2>/dev/null || true
  else
    rm -f "$resp_file" "$www_file" 2>/dev/null || true
  fi
  # patch nginx: ensure location / serves custom html via try_files, not hard return
  if [ -f "$NGINX_CONF" ]; then
    # patch only if file exists and contains location / with return 204/404
    # create backup already, now apply idempotent patch using python for safety
    python3 << 'PY' 2>/dev/null || true
import pathlib, re
import os
base=os.environ.get("MYTUNNEL_PREFIX","")
conf="/etc/nginx/conf.d/mytunnel.conf" if not base else base+"/etc/nginx/conf.d/mytunnel.conf"
resp_html="/var/www/html/mytunnel-response.html" if not base else base+"/var/www/html/mytunnel-response.html"
has_custom=os.path.exists(resp_html) and os.path.getsize(resp_html)>0
p=pathlib.Path(conf)
if p.exists():
    txt=p.read_text()
    orig=txt
    # patch both server blocks' location / fallback
    # http (8080) block: return 204 -> try_files
    txt=re.sub(r"    return 204;\n", "    root /var/www/html;\n    try_files /mytunnel-response.html =204;\n", txt)
    # https (8443) block: return 404 '...' -> try_files fallback 404
    txt=re.sub(r"    return 404 '[^']*';\n", "    root /var/www/html;\n    try_files /mytunnel-response.html =404;\n", txt)
    # if already patched, ensure root present before try_files (idempotent)
    # if has_custom is False (RESET), revert try_files back to return (optional keep try_files =404 still works if file missing -> 404)
    # keep try_files even when RESET so future custom works; if file missing nginx will return 404/204 as fallback code
    if txt!=orig:
        p.write_text(txt)
        print("nginx patched response")
    else:
        print("nginx already patched")
PY
  fi
  if [ -z "$BASE" ]; then
    if ! nginx -t 2>&1 | head -n 10; then
      echo -e "${RED}nginx -t gagal, rollback${RESET}"
      [ -n "$bak" ] && [ -f "$bak" ] && cp -a "$bak" "$NGINX_CONF" 2>/dev/null || true
      pause; return
    fi
    systemctl reload nginx 2>/dev/null || nginx -s reload 2>/dev/null || true
  else
    if [ -f "${BASE}/etc/nginx/nginx.conf" ] && command -v nginx >/dev/null 2>&1; then
      nginx -t -c "${BASE}/etc/nginx/nginx.conf" 2>&1 | head -n 10 || true
    fi
  fi
  if [ -n "$html" ]; then
    echo -e "${GREEN}Response disimpan: $resp_file -> $www_file ($(wc -c < "$resp_file" 2>/dev/null | tr -d ' ') bytes)${RESET}"
    fh_log "response updated $(wc -c < "$resp_file" 2>/dev/null | tr -d ' ') bytes" 2>/dev/null || true
  else
    echo -e "${GREEN}Response direset ke default${RESET}"
  fi
  pause
}

main() {
  while true; do
    clear 2>/dev/null || printf "\033c"
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    center_in_box "Change Banner & Response"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    local bsize=0
    [ -f "$BANNER_FILE" ] && bsize=$(wc -c < "$BANNER_FILE" 2>/dev/null | tr -d ' ')
    local rsize=0
    local resp_file="${BASE}/etc/mytunnel/config/response.html"
    [ -z "$BASE" ] && resp_file="/etc/mytunnel/config/response.html"
    [ -f "$resp_file" ] && rsize=$(wc -c < "$resp_file" 2>/dev/null | tr -d ' ')
    echo -e " Banner: ${CYAN}$(cat "$BANNER_FILE" 2>/dev/null | head -n 1 | cut -c1-50)... (${bsize}b)${RESET}"
    echo -e " Response: ${CYAN}$([ -f "$resp_file" ] && echo "${rsize}b custom" || echo "default")${RESET}"
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    _menu_row "1.) Edit Banner SSH"
    _menu_row "2.) Edit Response Web (HTML custom)"
    _menu_row "3.) Jadikan banner permanen (chattr +i)"
    _menu_row "4.) Kembali"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    read -rp " Pilih [1-4]: " c 2>/dev/null || c=4
    case "$c" in 1) edit_banner ;; 2) edit_response ;; 3) if command -v bg_enforce >/dev/null 2>&1; then bg_enforce 2>/dev/null; echo -e "${GREEN}Status: $(bg_status 2>/dev/null)${RESET}"; pause; else echo -e "${YELLOW}banner_guard tidak tersedia${RESET}"; pause; fi ;; 4) break ;; *) echo -e "${RED}Tidak valid${RESET}"; sleep 1;; esac
  done
}

if [ "${0##*/}" = "banner.sh" ] || [[ "$0" == *"banner.sh" ]]; then main "$@"; fi
__EMBED_EOF__
chmod 755 "$ETC/features/banner.sh" 2>/dev/null || true

cat > "$ETC/features/security.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel features/security.sh - hardening: SYN protection, UFW, fail2ban, SSH hardening, banner lock (60 kolom)
# shellcheck disable=SC1091,SC1090,SC2154
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
SSHD_CFG="${BASE}/etc/ssh/sshd_config"
[ -z "$BASE" ] && SSHD_CFG="/etc/ssh/sshd_config"
SSHD_D="${BASE}/etc/ssh/sshd_config.d"
[ -z "$BASE" ] && SSHD_D="/etc/ssh/sshd_config.d"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/features_helpers.sh" "$ETC/lib/banner_guard.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

pause() { echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }

_cron_file() { [ -n "$BASE" ] && echo "$BASE/etc/cron.d/mytunnel" || echo "/etc/cron.d/mytunnel"; }
_real() { [ -n "$BASE" ] && echo "$BASE$1" || echo "$1"; }

_ssh_port_used() {
  # port yang WAJIB dipertahankan: 22 + OpenSSH 444 (ports.conf) + TLS/NONTLS/WS
  echo "22 444 443 8443 80 8080 90 10004 53 5300 2082 2083 8880"
}

show_status() {
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Security Status"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  local syn cookies
  syn=$(sysctl -n net.ipv4.tcp_syncookies 2>/dev/null || echo "?")
  cookies=$(sysctl -n net.ipv4.tcp_syn_retries 2>/dev/null || echo "?")
  printf "${BLUE}│${RESET} %-22s : %-31s ${BLUE}│${RESET}\n" "tcp_syncookies" "$syn"
  printf "${BLUE}│${RESET} %-22s : %-31s ${BLUE}│${RESET}\n" "tcp_syn_retries" "$cookies"
  local ufw_st fail_st
  if command -v ufw >/dev/null 2>&1; then ufw_st=$(ufw status 2>&1 | head -1 | cut -c1-30); else ufw_st="not installed"; fi
  printf "${BLUE}│${RESET} %-22s : %-31s ${BLUE}│${RESET}\n" "UFW" "$ufw_st"
  if command -v fail2ban-client >/dev/null 2>&1; then
    fail_st=$(fail2ban-client status 2>&1 | sed -n "s/.*Jail list:[[:space:]]*//p" | cut -c1-28)
    [ -z "$fail_st" ] && fail_st="no jail"
  else fail_st="not installed"; fi
  printf "${BLUE}│${RESET} %-22s : %-31s ${BLUE}│${RESET}\n" "fail2ban" "$fail_st"
  # SSH hardening state
  local pr pw mx
  pr=$(sshd -T 2>/dev/null | awk '$1=="permitrootlogin"{print $2}'); [ -z "$pr" ] && pr="?"
  pw=$(sshd -T 2>/dev/null | awk '$1=="passwordauthentication"{print $2}'); [ -z "$pw" ] && pw="?"
  mx=$(sshd -T 2>/dev/null | awk '$1=="maxauthtries"{print $2}'); [ -z "$mx" ] && mx="?"
  printf "${BLUE}│${RESET} %-22s : %-31s ${BLUE}│${RESET}\n" "ssh PermitRootLogin" "$pr"
  printf "${BLUE}│${RESET} %-22s : %-31s ${BLUE}│${RESET}\n" "ssh PasswordAuth" "$pw"
  printf "${BLUE}│${RESET} %-22s : %-31s ${BLUE}│${RESET}\n" "ssh MaxAuthTries" "$mx"
  local bg="n/a"
  if command -v bg_status >/dev/null 2>&1; then bg=$(bg_status 2>/dev/null); fi
  printf "${BLUE}│${RESET} %-22s : %-31s ${BLUE}│${RESET}\n" "banner" "$(echo "$bg" | cut -c1-30)"
  local aup="?"
  if command -v unattended-upgrade >/dev/null 2>&1; then
    if ls /etc/apt/apt.conf.d/*unattended* >/dev/null 2>&1; then aup="installed"; else aup="binary only"; fi
  else aup="not installed"; fi
  printf "${BLUE}│${RESET} %-22s : %-31s ${BLUE}│${RESET}\n" "unattended-upgrades" "$aup"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
}

enable_syncookies() {
  echo -e "${DIM}Aktifkan tcp_syncookies + syn flood protection...${RESET}"
  local conf="${BASE}/etc/sysctl.d/99-mytunnel-security.conf"
  [ -z "$BASE" ] && conf="/etc/sysctl.d/99-mytunnel-security.conf"
  mkdir -p "$(dirname "$conf")" 2>/dev/null || true
  cat > "$conf" 2>/dev/null <<'SYS'
net.ipv4.tcp_syncookies=1
net.ipv4.tcp_syn_retries=5
net.ipv4.tcp_synack_retries=5
net.ipv4.tcp_max_syn_backlog=2048
net.ipv4.tcp_keepalive_time=300
SYS
  chmod 644 "$conf" 2>/dev/null || true
  # allow port SSH dulu supaya tidak mengunci diri sendiri
  if command -v ufw >/dev/null 2>&1; then
    for p in 22 90 $(_ssh_port_used); do ufw allow "$p/tcp" >/dev/null 2>&1 || true; done
  fi
  [ -z "$BASE" ] && sysctl -p "$conf" >/dev/null 2>&1 || true
  [ -z "$BASE" ] && ufw --force enable >/dev/null 2>&1 || true
  echo -e "${GREEN}SYN protection + UFW rules siap${RESET}"
  fh_log "security: syncookies enabled"
  pause
}

setup_fail2ban() {
  echo -e "${DIM}Setup fail2ban sshd...${RESET}"
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    if [ -n "$BASE" ]; then
      echo -e "${DIM}[TEST MODE] simulasi install fail2ban${RESET}"
    else
      if fh_need_confirm "fail2ban belum terinstall. Install sekarang?"; then
        apt-get update -y >/dev/null 2>&1; apt-get install -y fail2ban >/dev/null 2>&1 && echo -e "${GREEN}Terinstall${RESET}" || { echo -e "${RED}Gagal install fail2ban${RESET}"; pause; return 1; }
      else
        echo "Batal"; pause; return
      fi
    fi
  fi
  local jail
  jail="${BASE}/etc/fail2ban/jail.d/mytunnel-sshd.conf"
  [ -z "$BASE" ] && jail="/etc/fail2ban/jail.d/mytunnel-sshd.conf"
  mkdir -p "$(dirname "$jail")" 2>/dev/null || true
  cat > "$jail" 2>/dev/null <<'JAIL'
[mytunnel-sshd]
enabled = true
port = 22,444
filter = sshd
logpath = /var/log/auth.log
            /var/log/secure
maxretry = 5
findtime = 600
bantime = 3600
ignoreip = 127.0.0.1/8 ::1

# Dropbear port 90: filter sshd tidak mengenali format log dropbear.
[mytunnel-dropbear]
enabled = true
port = 90
filter = mytunnel-dropbear
logpath = /var/log/auth.log
maxretry = 8
findtime = 600
bantime = 1800
ignoreip = 127.0.0.1/8 ::1
JAIL
  chmod 644 "$jail" 2>/dev/null || true
  local flt
  flt="${BASE}/etc/fail2ban/filter.d/mytunnel-dropbear.conf"
  [ -z "$BASE" ] && flt="/etc/fail2ban/filter.d/mytunnel-dropbear.conf"
  mkdir -p "$(dirname "$flt")" 2>/dev/null || true
  cat > "$flt" 2>/dev/null <<'FLT'
[Definition]
failregex = ^.*dropbear\[\d+\]: Bad password attempt for .* from <HOST>:\d+$
            ^.*dropbear\[\d+\]: Login attempt for nonexistent user from <HOST>:\d+$
ignoreregex =
FLT
  chmod 644 "$flt" 2>/dev/null || true
  if [ -z "$BASE" ]; then
    systemctl enable fail2ban >/dev/null 2>&1 || true
    systemctl restart fail2ban 2>/dev/null || service fail2ban restart 2>/dev/null || true
    sleep 1
    fail2ban-client status mytunnel-sshd 2>&1 | head -n 12
  else
    echo -e "${DIM}[TEST MODE] jail ditulis: $jail${RESET}"
  fi
  fh_log "security: fail2ban mytunnel-sshd enabled"
  pause
}

# --- SSH hardening: root login key-only, password auth off, maxauthtries 3 ---
# Aman karena: allow port 22/90/444 dulu, validasi sshd -t, rollback kalau gagal.
harden_ssh() {
  [ -f "$SSHD_CFG" ] || { echo -e "${RED}sshd_config tidak ada${RESET}"; pause; return 1; }
  local keys=0
  # Hanya key milik root yang dihitung: drop-in mengunci root (prohibit-password).
  [ -s /root/.ssh/authorized_keys ] && keys=1
  echo -e "${DIM}Authorized_keys root: $keys${RESET}"
  if [ "$keys" -eq 0 ]; then
    echo -e "${RED}TIDAK ADA /root/.ssh/authorized_keys - root akan terkunci. Batal.${RESET}"
    echo -e "${DIM}Tambah public key dulu: ssh-copy-id root@host${RESET}"
    pause; return 1
  fi
  if ! fh_need_confirm "Terapkan hardening (root key-only, password off, maxauthtries 3)?"; then echo "Batal"; pause; return; fi
  if command -v ufw >/dev/null 2>&1; then
    for p in 22 90 $(_ssh_port_used); do ufw allow "$p/tcp" >/dev/null 2>&1 || true; done
  fi
  local bak drop
  bak="${SSHD_CFG}.bak-$(date +%Y%m%d-%H%M%S)"
  cp -a "$SSHD_CFG" "$bak" 2>/dev/null || true
  if [ -n "$BASE" ]; then
    echo -e "${DIM}[TEST MODE] hardening ditulis ke tunel drop-in${RESET}"
    drop="$SSHD_CFG.harden.test"
    { echo "PermitRootLogin yes"; echo "PasswordAuthentication no"; echo "MaxAuthTries 3"; } > "$drop"
    chmod 644 "$drop" 2>/dev/null || true
    echo -e "${GREEN}Hardening tertulis (test mode)${RESET}"
    fh_log "security: ssh hardening (test)"
    pause
    return 0
  fi
  # drop-in lebih aman: tidak menyentuh baris lain, menang karena Include di atas
  mkdir -p "$SSHD_D" 2>/dev/null || true
  drop="$SSHD_D/00-mytunnel-harden.conf"
  cat > "$drop" 2>/dev/null <<'HARD'
# mytunnel SSH hardening - dikelola installer (hapus file ini untuk revert)
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
MaxAuthTries 3
LoginGraceTime 30
X11Forwarding no
HARD
  chmod 644 "$drop" 2>/dev/null || true
  if ! sshd -t 2>/dev/null; then
    echo -e "${RED}sshd -t gagal, rollback${RESET}"
    rm -f "$drop" 2>/dev/null || true
    [ -f "$bak" ] && cp -a "$bak" "$SSHD_CFG" 2>/dev/null || true
    pause; return 1
  fi
  echo -e "${GREEN}sshd -t OK${RESET}"
  # reload dulu; restart hanya kalau perlu
  systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null || systemctl restart sshd 2>/dev/null || service ssh restart 2>/dev/null || true
  sleep 1
  local ok=0
  for p in 22 90; do
    if ss -lnt 2>/dev/null | grep -qE "[:.]${p}[[:space:]]"; then ok=$((ok + 1)); fi
  done
  if [ "$ok" -eq 0 ]; then
    echo -e "${RED}Port SSH tidak listen setelah reload - rollback${RESET}"
    rm -f "$drop" 2>/dev/null || true
    systemctl reload sshd 2>/dev/null || service ssh restart 2>/dev/null || true
    pause; return 1
  fi
  echo -e "${GREEN}Hardening aktif. Login root tetap bisa via public key.${RESET}"
  echo -e "${DIM}Cek cepat: ssh -p 22 root@<host> sebelum tutup sesi ini.${RESET}"
  fh_log "security: ssh hardened (drop-in $drop)"
  pause
}

revert_ssh() {
  local drop="$SSHD_D/00-mytunnel-harden.conf"
  if [ ! -f "$drop" ] && [ ! -f "$SSHD_D/99-mytunnel-harden.conf" ]; then
    echo -e "${DIM}Tidak ada drop-in hardening${RESET}"; pause; return
  fi
  drop="$SSHD_D/00-mytunnel-harden.conf"
  if ! fh_need_confirm "Revert hardening SSH (password auth kembali aktif)?"; then echo "Batal"; pause; return; fi
  rm -f "$SSHD_D/00-mytunnel-harden.conf" "$SSHD_D/99-mytunnel-harden.conf" 2>/dev/null || true
  sshd -t 2>/dev/null && systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null || true
  echo -e "${GREEN}Hardening dihapus${RESET}"
  fh_log "security: ssh hardening reverted"
  pause
}

# --- banner permanen ---
make_banner_permanent() {
  if ! command -v bg_enforce >/dev/null 2>&1; then echo -e "${RED}banner_guard tidak tersedia${RESET}"; pause; return; fi
  if ! command -v chattr >/dev/null 2>&1; then
    echo -e "${YELLOW}chattr tidak tersedia (paket e2fsprogs). Banner tidak bisa dibuat immutable.${RESET}"
    pause; return 1
  fi
  echo -e "${DIM}Banner -> chmod 644 + chattr +i di semua salinan (config, /etc/dropbear, /etc/mytunnel)${RESET}"
  if ! fh_need_confirm "Jadikan banner permanen (perlu uninstall/@chattr -i untuk mengubah)?"; then echo "Batal"; pause; return; fi
  bg_enforce 2>/dev/null || true
  echo -e "${GREEN}Status: $(bg_status 2>/dev/null)${RESET}"
  fh_log "security: banner permanent"
  pause
}

unlock_banner() {
  if ! command -v bg_unlock >/dev/null 2>&1; then echo -e "${RED}banner_guard tidak tersedia${RESET}"; pause; return; fi
  echo -e "${YELLOW}Buka lock banner (bisa diedit lagi)?${RESET}"
  if ! fh_need_confirm "Lepas chattr +i dari semua salinan banner?"; then echo "Batal"; pause; return; fi
  bg_unlock 2>/dev/null || true
  echo -e "${GREEN}Lock dilepas. Status: $(bg_status 2>/dev/null)${RESET}"
  fh_log "security: banner unlocked"
  pause
}

setup_unattended() {
  if ! command -v unattended-upgrade >/dev/null 2>&1; then
    if [ -n "$BASE" ]; then echo -e "${DIM}[TEST MODE] simulasi install unattended-upgrades${RESET}"
    else
      fh_need_confirm "Install unattended-upgrades (patch keamanan otomatis)?" || { echo "Batal"; pause; return; }
      apt-get update -y >/dev/null 2>&1; apt-get install -y unattended-upgrades >/dev/null 2>&1 || { echo -e "${RED}Gagal install${RESET}"; pause; return 1; }
    fi
  fi
  local cf
  cf="${BASE}/etc/apt/apt.conf.d/20auto-upgrades"
  [ -z "$BASE" ] && cf="/etc/apt/apt.conf.d/20auto-upgrades"
  mkdir -p "$(dirname "$cf")" 2>/dev/null || true
  cat > "$cf" 2>/dev/null <<'AUTOUP'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
AUTOUP
  chmod 644 "$cf" 2>/dev/null || true
  if [ -z "$BASE" ]; then
    systemctl enable unattended-upgrades >/dev/null 2>&1 || true
    systemctl restart unattended-upgrades 2>/dev/null || true
  fi
  echo -e "${GREEN}Auto security update aktif${RESET}"
  fh_log "security: unattended-upgrades enabled"
  pause
}

# --- banner guard cron ---
install_banner_cron() {
  local cf
  cf=$(_cron_file)
  mkdir -p "$(dirname "$cf")" 2>/dev/null || true
  [ -f "$cf" ] || : > "$cf" 2>/dev/null || true
  if ! grep -q "banner_guard.sh" "$cf" 2>/dev/null; then
    echo "*/5 * * * * root $ETC/cron/banner_guard.sh 2>/dev/null" >> "$cf" 2>/dev/null || true
    echo -e "${GREEN}Cron banner_guard ditambahkan (*/5)${RESET}"
  else
    echo -e "${DIM}Cron banner_guard sudah ada${RESET}"
  fi
  chmod 644 "$cf" 2>/dev/null || true
  [ -z "$BASE" ] && systemctl restart cron 2>/dev/null || true
  fh_log "security: banner_guard cron"
  pause
}

apply_all() {
  echo -e "${BOLD}Hardening lengkap${RESET}"
  echo -e "${DIM}1) SYN protection  2) fail2ban (butuh konfirmasi)  3) SSH hardening (butuh konfirmasi)${RESET}"
  echo -e "${DIM}4) banner permanen  5) cron banner_guard  6) auto security update${RESET}"
  if ! fh_need_confirm "Jalankan semua langkah di atas sekarang?"; then echo "Batal"; pause; return; fi
  enable_syncookies_nopause 2>/dev/null || true
  setup_fail2ban_nopause 2>/dev/null || true
  install_banner_cron_nopause 2>/dev/null || true
  if command -v bg_enforce >/dev/null 2>&1; then bg_enforce 2>/dev/null || true; fi
  echo -e "${GREEN}Selesai. SSH hardening & fail2ban konfirmasi terpisah tersedia di menu.${RESET}"
  fh_log "security: apply all"
  pause
}

main() {
  while true; do
    clear 2>/dev/null || printf "\033c"
    show_status
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    _menu_row "1.) Aktifkan SYN protection (sysctl+UFW)"
    _menu_row "2.) Setup fail2ban sshd"
    _menu_row "3.) Hardening SSH (root key-only, no password)"
    _menu_row "4.) Revert hardening SSH"
    _menu_row "5.) Jadikan banner permanen"
    _menu_row "6.) Buka lock banner"
    _menu_row "7.) Pasang cron banner_guard (*/5)"
    _menu_row "8.) Auto security update (unattended-upgrades)"
    _menu_row "9.) Terapkan semua (hati-hati, tanpa SSH harden)"
    _menu_row "10.) Kembali"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    read -rp " Pilih [1-10]: " c 2>/dev/null || c=10
    case "$c" in
      1) enable_syncookies ;;
      2) setup_fail2ban ;;
      3) harden_ssh ;;
      4) revert_ssh ;;
      5) make_banner_permanent ;;
      6) unlock_banner ;;
      7) install_banner_cron ;;
      8) setup_unattended ;;
      9) apply_all ;;
      10) break ;;
      *) echo -e "${RED}Tidak valid${RESET}"; sleep 1 ;;
    esac
  done
}

if [ "${0##*/}" = "security.sh" ] || [[ "$0" == *"security.sh" ]]; then main "$@"; fi

__EMBED_EOF__
chmod 755 "$ETC/features/security.sh" 2>/dev/null || true

cat > "$ETC/features/autoupdate.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel features/autoupdate.sh - cek VERSION repo + verifikasi SHA256 sebelum eksekusi (60 kolom)
# shellcheck disable=SC1091,SC1090,SC2154
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
REPO_FILE="$ETC/config/repo.txt"
VERSION_FILE="$ETC/config/version.txt"
LOG="${BASE}/var/log/mytunnel.log"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/features_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

pause() { echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }

get_repo_url() {
  local u
  u=$(cat "$REPO_FILE" 2>/dev/null | head -1 | tr -d ' \n')
  [ -z "$u" ] && u="https://raw.githubusercontent.com/Emans27/tunnel-allinone-patch/main"
  echo "$u" | tr -d ' \n'
}

# SHA256SUMS: ambil hash untuk nama file tertentu (format: "<hash>  <name>")
_fetch_expected_sha() {
  local repo="$1" name="$2" sf
  command -v curl >/dev/null 2>&1 || return 1
  sf=$(mktemp 2>/dev/null) || return 1
  if curl -fsSL --max-time 20 "$repo/SHA256SUMS" -o "$sf" >/dev/null 2>&1 && [ -s "$sf" ]; then
    awk -v n="$name" '$2==n {print $1; exit}' "$sf"
    rm -f "$sf" 2>/dev/null || true
    return 0
  fi
  rm -f "$sf" 2>/dev/null || true
  return 1
}

_sha_file() {
  local f="$1"
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$f" 2>/dev/null | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$f" 2>/dev/null | awk '{print $1}'
  fi
}

check_update() {
  local local_ver repo remote_ver changelog
  local_ver=$(cat "$VERSION_FILE" 2>/dev/null | head -1 | tr -d ' \n'); [ -z "$local_ver" ] && local_ver="v0.0.0"
  repo=$(get_repo_url)
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Set Auto Update"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e " Lokal : ${CYAN}$local_ver${RESET}"
  echo -e " Repo  : ${DIM}$repo${RESET}"
  echo -e "${DIM}Mengecek versi remote...${RESET}"
  remote_ver=$(curl -fsSL --max-time 10 "$repo/VERSION" 2>/dev/null | head -1 | tr -d ' \n\r')
  if [ -z "$remote_ver" ]; then
    echo -e "${YELLOW}Tidak bisa ambil VERSION dari repo${RESET}"
    echo -e "${DIM}Repo harus publik (raw.githubusercontent.com tidak bisa akses repo private).${RESET}"
    echo -e "${DIM}Ganti lewat menu ini (Atur URL repo) atau edit $REPO_FILE${RESET}"
    pause; return
  fi
  echo -e " Remote: ${GREEN}$remote_ver${RESET}"
  if [ "$local_ver" = "$remote_ver" ]; then
    echo -e "${GREEN}Sudah versi terbaru${RESET}"
    pause; return
  fi
  echo -e "${YELLOW}Update tersedia: $local_ver -> $remote_ver${RESET}"
  changelog=$(curl -fsSL --max-time 10 "$repo/CHANGELOG.md" 2>/dev/null | head -n 30)
  if [ -n "$changelog" ]; then echo -e "${DIM}Changelog (30 baris):${RESET}"; echo "$changelog" | head -n 30 | sed 's/^/  /'; fi
  if ! fh_need_confirm " Update sekarang? (backup dulu)"; then echo "Batal"; pause; return; fi
  local bak_dir="${BASE}/root/backup"
  [ -z "$BASE" ] && bak_dir="/root/backup"
  mkdir -p "$bak_dir" 2>/dev/null || true
  local pre
  pre="$bak_dir/mytunnel-pre-update-$(date +%Y%m%d-%H%M%S 2>/dev/null).tar.gz"
  if [ -n "$BASE" ]; then tar -czf "$pre" -C "$BASE" etc/mytunnel 2>/dev/null || true; else tar -czf "$pre" -C / etc/mytunnel 2>/dev/null || true; fi
  chmod 600 "$pre" 2>/dev/null || true
  echo -e "${DIM}Backup: $pre${RESET}"

  local tmp expect got
  tmp=$(mktemp)
  if ! curl -fsSL --max-time 30 "$repo/install.sh" -o "$tmp" >/dev/null 2>&1; then
    echo -e "${RED}Gagal unduh install.sh${RESET}"; rm -f "$tmp" 2>/dev/null || true; pause; return 1
  fi
  # verifikasi checksum dari repo yang sama sebelum eksekusi root
  expect=$(_fetch_expected_sha "$repo" "install.sh" 2>/dev/null || echo "")
  if [ -n "$expect" ]; then
    got=$(_sha_file "$tmp")
    if [ "$got" != "$expect" ]; then
      echo -e "${RED}SHA256 mismatch - update DIBATALKAN${RESET}"
      echo -e "${DIM}expect: $expect${RESET}"
      echo -e "${DIM}got   : ${got:-none}${RESET}"
      rm -f "$tmp" 2>/dev/null || true; pause; return 1
    fi
    echo -e "${GREEN}Checksum OK${RESET}"
  else
    echo -e "${YELLOW}SHA256SUMS tidak tersedia di repo - lanjut tanpa verifikasi${RESET}"
  fi
  if ! bash -n "$tmp" 2>&1; then
    echo -e "${RED}install.sh remote tidak valid (bash -n gagal)${RESET}"; rm -f "$tmp" 2>/dev/null || true; pause; return 1
  fi
  echo -e "${GREEN}Update valid, jalankan...${RESET}"
  if [ -z "$BASE" ]; then
    # --yes wajib: installer tidak boleh menunggu prompt profil di tengah update.
    # Tanpa pipe ke tail agar progres terlihat (bukan terlihat macet).
    bash "$tmp" --no-deps --yes 2>&1
    local rc=$?
    if [ "$rc" -ne 0 ]; then
      # installer menulis version.txt di tengah jalan: kembalikan agar update ditawarkan lagi
      echo "$local_ver" > "$VERSION_FILE" 2>/dev/null || true
      fh_log "autoupdate GAGAL (exit $rc) $local_ver -> $remote_ver"
      echo -e "${RED}Update GAGAL (exit $rc). Backup: $pre${RESET}"
      rm -f "$tmp" 2>/dev/null || true; pause; return 1
    fi
    echo "$remote_ver" > "$VERSION_FILE" 2>/dev/null
    fh_log "autoupdate $local_ver -> $remote_ver"
    echo -e "${GREEN}Update selesai${RESET}"
  else
    echo "[TEST MODE] simulasi update $local_ver -> $remote_ver" | tee -a "$LOG" 2>/dev/null
    echo "$remote_ver" > "$VERSION_FILE" 2>/dev/null || true
  fi
  rm -f "$tmp" 2>/dev/null || true
  pause
}

set_repo() {
  local cur
  cur=$(cat "$REPO_FILE" 2>/dev/null | head -1); [ -z "$cur" ] && cur="(default)"
  echo -e " Repo sekarang: ${CYAN}$cur${RESET}"
  read -rp " URL repo baru (kosong batal): " nr 2>/dev/null || return
  nr=$(echo "$nr" | tr -d ' \n')
  [ -z "$nr" ] && { echo "Batal"; pause; return; }
  echo "$nr" > "$REPO_FILE" 2>/dev/null
  chmod 644 "$REPO_FILE" 2>/dev/null || true
  echo -e "${GREEN}Repo disimpan${RESET}"
  fh_log "repo -> $nr"
  pause
}

main() {
  while true; do
    clear 2>/dev/null || printf "\033c"
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    center_in_box "Auto Update"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    echo -e " Lokal: $(cat "$VERSION_FILE" 2>/dev/null | head -1 || echo v0.0.0)  Repo: $(cat "$REPO_FILE" 2>/dev/null | head -1 || echo default)"
    echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
    _menu_row "1.) Cek & update sekarang"
    _menu_row "2.) Atur URL repo"
    _menu_row "3.) Kembali"
    echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
    read -rp " Pilih [1-3]: " c 2>/dev/null || c=3
    case "$c" in 1) check_update ;; 2) set_repo ;; 3) break ;; *) echo -e "${RED}Tidak valid${RESET}"; sleep 1;; esac
  done
}

if [ "${0##*/}" = "autoupdate.sh" ] || [[ "$0" == *"autoupdate.sh" ]]; then main "$@"; fi
__EMBED_EOF__
chmod 755 "$ETC/features/autoupdate.sh" 2>/dev/null || true
cat > "$ETC/features/sysinfo_page.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel features/sysinfo_page.sh - informasi sistem lengkap (60 kolom)
# shellcheck disable=SC1091,SC1090,SC2154
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/sysinfo.sh" "$ETC/lib/features_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

pause() { echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }

show() {
  clear 2>/dev/null || printf "\033c"
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Information System"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  local os kernel cpu ram disk
  os=$(get_os 2>/dev/null || cat /etc/os-release 2>/dev/null | grep PRETTY_NAME | cut -d'"' -f2 | head -1)
  kernel=$(uname -r 2>/dev/null || echo "-")
  cpu=$(grep -m1 "model name" /proc/cpuinfo 2>/dev/null | cut -d: -f2 | sed 's/^ //;s/  */ /g' | cut -c1-36)
  [ -z "$cpu" ] && cpu=$(nproc 2>/dev/null)cores
  ram=$(free -h 2>/dev/null | awk '/Mem:/{print $2 " / " $7 " free"}' | head -1)
  disk=$(df -h / 2>/dev/null | awk 'NR==2{print $2 " / " $4 " free (" $5 " used)"}' | head -1)
  _box_row "OS" $(echo "$os" | cut -c1-44)
  _box_row "Kernel" $kernel
  _box_row "CPU" $cpu
  _box_row "RAM" $ram
  _box_row "Disk /" $disk
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  local xv nv dv
  if command -v xray >/dev/null 2>&1; then xv=$(xray version 2>&1 | head -1 | cut -c1-44); else xv="not installed"; fi
  if command -v nginx >/dev/null 2>&1; then nv=$(nginx -v 2>&1 | cut -d/ -f2 | cut -c1-44); else nv="not installed"; fi
  if command -v dropbear >/dev/null 2>&1; then dv=$(dropbear -h 2>&1 | head -1 | cut -c1-44); else dv="not installed"; fi
  _box_row "Xray" $xv
  _box_row "Nginx" $nv
  _box_row "Dropbear" $dv
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  _box_row "IP" $(get_ip_cached 2>/dev/null || hostname -I 2>/dev/null | awk '{print $1}')
  _box_row "Domain" $(cat "$ETC/config/domain.txt" 2>/dev/null | head -1 | tr -d ' \n' || echo -)
  _box_row "Brand" $(cat "$ETC/config/brand.txt" 2>/dev/null | head -1 | cut -c1-44 || echo SUNEK VPN)
  _box_row "Uptime" $(uptime -p 2>/dev/null | cut -c1-44 || echo -)
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  center_in_box "Ports (ss -tlnp)" "$DIM"
  ss -tlnp 2>/dev/null | head -n 15 | tail -n 10 | while read -r line; do
    _menu_row "$(echo "$line" | cut -c1-56)"
  done
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  pause
}

if [ "${0##*/}" = "sysinfo_page.sh" ] || [[ "$0" == *"sysinfo_page.sh" ]]; then show; fi

__EMBED_EOF__
chmod 755 "$ETC/features/sysinfo_page.sh"
cat > "$ETC/features/dropbear_version.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel features/dropbear_version.sh - ganti versi Dropbear (build from source)
# shellcheck disable=SC1091,SC1090,SC2154
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
VER_FILE="$ETC/config/dropbear_versions.txt"
LOG="${BASE}/var/log/mytunnel.log"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh" "$ETC/lib/features_helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

# CFLAGS wajib: GCC 10-14 (Ubuntu 22.04/24.04, Debian 11/12/13) memakai default
# -fno-common dan strict C99 sehingga Dropbear lama gagal link / penuh warning.
# -fcommon         -> selesaikan multiple-definition pada GCC 10+
# -w               -> hilangkan SELURUH warning (mis. scp.c)
# -Wno-error       -> jangan pernah ubah warning menjadi error
SAFE_CFLAGS="-O2 -fcommon -w -Wno-error -Wno-implicit-function-declaration -Wno-implicit-int -Wno-int-conversion -Wno-incompatible-pointer-types -Wno-unused-result"

pause() { echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }

# SHA256 resmi dari https://matt.ucc.asn.au/dropbear/releases/SHA256SUM.asc (PGP-signed)
_sha256_of() {
  case "$1" in
    2016.74) echo "2720ea54ed009af812701bcc290a2a601d5c107d12993e5d92c0f5f81f718891" ;;
    2017.75) echo "6cbc1dcb1c9709d226dff669e5604172a18cf5dbf9a201474d5618ae4465098c" ;;
    2018.76) echo "f2fb9167eca8cf93456a5fc1d4faf709902a3ab70dd44e352f3acbc3ffdaea65" ;;
    2019.78) echo "525965971272270995364a0eb01f35180d793182e63dd0b0c3eb0292291644a4" ;;
    2020.81) echo "48235d10b37775dbda59341ac0c4b239b82ad6318c31568b985730c788aac53b" ;;
    *) echo "" ;;
  esac
}

# Label tampilan: 2016.74 -> "Dropbear 2016 (v2016.74)"
_label_of() {
  local v="$1" y
  y=$(echo "$v" | cut -d. -f1)
  echo "Dropbear $y (v$v)"
}

_dl_dropbear() {
  local ver="$1" out="$2" m url
  for m in "https://matt.ucc.asn.au/dropbear/releases" "https://dropbear.nl/mirror/releases"; do
    url="$m/dropbear-$ver.tar.bz2"
    if command -v curl >/dev/null 2>&1; then
      curl -fsSL --max-time 120 "$url" -o "$out" 2>/dev/null && return 0
    fi
    if command -v wget >/dev/null 2>&1; then
      wget -q --timeout=30 -O "$out" "$url" 2>/dev/null && return 0
    fi
  done
  return 1
}

# Regenerasi host key: Dropbear 2016-2019 belum bisa membaca key ed25519 bawaan
# Ubuntu 22.04/24.04, sehingga service gagal start setelah downgrade.
# Hapus semua key lama, buat ulang RSA + ECDSA dengan dropbearkey versi BARU.
_regen_host_keys() {
  local kd=/etc/dropbear kb=/usr/bin/dropbearkey
  [ -x "$kb" ] || kb=/usr/local/bin/dropbearkey
  if [ ! -x "$kb" ]; then
    echo -e "${RED}dropbearkey tidak ditemukan - host key tidak bisa dibuat${RESET}"
    return 1
  fi
  mkdir -p "$kd" 2>/dev/null || true
  rm -f "$kd"/dropbear_*_host_key 2>/dev/null || true
  echo -e "${DIM}Regenerasi host key (RSA 2048 + ECDSA)...${RESET}"
  # entropi: dropbearkey bisa gagal di VPS baru
  dpkg -s haveged >/dev/null 2>&1 && systemctl start haveged >/dev/null 2>&1 || true
  if ! "$kb" -t rsa -s 2048 -f "$kd/dropbear_rsa_host_key" >/dev/null 2>&1; then
    echo -e "${RED}Gagal membuat RSA host key${RESET}"
    echo -e "${DIM}  Coba: apt-get install -y haveged && systemctl start haveged${RESET}"
    return 1
  fi
  "$kb" -t ecdsa -f "$kd/dropbear_ecdsa_host_key" >/dev/null 2>&1 \
    || echo -e "${YELLOW}  ECDSA host key gagal (RSA tetap dipakai)${RESET}"
  chmod 600 "$kd"/dropbear_*_host_key 2>/dev/null || true
  local n; n=$(ls -1 "$kd"/dropbear_*_host_key 2>/dev/null | wc -l)
  echo -e "${GREEN}Host key dibuat ulang: $n file${RESET}"
  return 0
}

_build_dropbear() {
  local ver="$1"
  local want_sha tmp dir got
  want_sha=$(_sha256_of "$ver")
  if [ -z "$want_sha" ]; then
    echo -e "${RED}Versi $ver tidak punya checksum resmi - DITOLAK${RESET}"
    return 1
  fi
  tmp=$(mktemp -d) || { echo -e "${RED}mktemp gagal${RESET}"; return 1; }

  echo -e "${DIM}Mengunduh dropbear-$ver.tar.bz2...${RESET}"
  if ! _dl_dropbear "$ver" "$tmp/db.tar.bz2"; then
    echo -e "${RED}Unduh gagal. Cek koneksi ke matt.ucc.asn.au / dropbear.nl${RESET}"
    rm -rf "$tmp" 2>/dev/null; return 1
  fi
  got=$(sha256sum "$tmp/db.tar.bz2" 2>/dev/null | awk '{print $1}')
  if [ "$got" != "$want_sha" ]; then
    echo -e "${RED}Checksum SHA256 TIDAK COCOK - unduhan ditolak${RESET}"
    echo -e "${DIM}  harap: $want_sha${RESET}"
    echo -e "${DIM}  dapat: ${got:-?}${RESET}"
    rm -rf "$tmp" 2>/dev/null; return 1
  fi
  echo -e "${GREEN}✓ Checksum SHA256 cocok${RESET}"

  if ! tar -xjf "$tmp/db.tar.bz2" -C "$tmp" 2>/dev/null; then
    echo -e "${RED}Extract gagal (bzip2 terpasang?)${RESET}"
    rm -rf "$tmp" 2>/dev/null; return 1
  fi
  dir=$(find "$tmp" -maxdepth 1 -type d -name "dropbear-$ver*" 2>/dev/null | head -1)
  if [ -z "$dir" ] || [ ! -f "$dir/configure" ]; then
    echo -e "${RED}Folder sumber dropbear-$ver tidak ditemukan${RESET}"
    rm -rf "$tmp" 2>/dev/null; return 1
  fi

  echo -e "${DIM}Build (gcc=$(gcc -dumpversion 2>/dev/null || echo ?), prefix=/usr)...${RESET}"
  # PENTING: CFLAGS diberikan sebagai VARIABEL LINGKUNGAN, bukan argumen make.
  # `make CFLAGS=...` menimpa (bukan menambah) CFLAGS di Makefile Dropbear,
  # sehingga `-I libtomcrypt/src/headers` hilang dan build gagal dengan
  # "fatal error: tommath.h: No such file or directory" pada versi <= 2016.
  if ! ( cd "$dir" \
        && ./configure CFLAGS="$SAFE_CFLAGS" --prefix=/usr --sysconfdir=/etc/dropbear >/dev/null 2>&1 \
        && CFLAGS="$SAFE_CFLAGS" make PROGRAMS="dropbear dbclient dropbearkey dropbearconvert scp" -j2 >/dev/null 2>&1 ); then
    echo -e "${RED}Build gagal. Pastikan build-essential zlib1g-dev bzip2 libcrypt-dev terpasang.${RESET}"
    rm -rf "$tmp" 2>/dev/null; return 1
  fi
  if [ ! -x "$dir/dropbear" ]; then
    echo -e "${RED}Binary dropbear tidak dihasilkan${RESET}"
    rm -rf "$tmp" 2>/dev/null; return 1
  fi

  # Simpan binary per versi agar bisa bolak-balik, lalu wrapper /usr/sbin/dropbear.
  local tag; tag=$(echo "$ver" | cut -d. -f1)
  install -m 755 "$dir/dropbear" "/usr/local/sbin/dropbear-$tag" || { rm -rf "$tmp"; return 1; }
  install -m 755 "$dir/dropbearkey" "/usr/local/bin/dropbearkey-$tag" 2>/dev/null || true

  # Backup binary apt asli sekali saja sebelum ditimpa
  if [ -f /usr/sbin/dropbear ] && [ ! -L /usr/sbin/dropbear ] && ! grep -q "exec /usr/local/sbin/dropbear-" /usr/sbin/dropbear 2>/dev/null; then
    cp -a /usr/sbin/dropbear "/usr/sbin/dropbear.apt-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
  fi
  # /usr/bin/dropbearkey: installer spesifikasi minta /usr/bin/dropbearkey = versi baru.
  if [ -f /usr/bin/dropbearkey ] && [ ! -L /usr/bin/dropbearkey ] && ! grep -q "exec /usr/local/bin/dropbearkey-" /usr/bin/dropbearkey 2>/dev/null; then
    cp -a /usr/bin/dropbearkey "/usr/bin/dropbearkey.apt-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
  fi
  ln -sf "/usr/local/bin/dropbearkey-$tag" /usr/bin/dropbearkey 2>/dev/null || true

  cat > /usr/sbin/dropbear <<WRAP
#!/bin/sh
# mytunnel wrapper - selalu jalankan Dropbear $ver
exec /usr/local/sbin/dropbear-$tag "\$@"
WRAP
  chmod 755 /usr/sbin/dropbear

  # scp: JANGAN timpa /usr/bin/scp milik openssh-client (dipakai admin/SCP).
  # Pasang sebagai /usr/local/bin/scp bila openssh-client memiliki /usr/bin/scp.
  if [ -x "$dir/scp" ]; then
    if dpkg -S /usr/bin/scp 2>/dev/null | grep -q openssh; then
      install -m 755 "$dir/scp" "/usr/local/bin/scp-dropbear-$tag" 2>/dev/null || true
    else
      install -m 755 "$dir/scp" /usr/bin/scp 2>/dev/null || true
    fi
  fi

  rm -rf "$tmp" 2>/dev/null
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] dropbear -> $ver built from source (prefix=/usr)" >> "$LOG" 2>/dev/null || true
  return 0
}

main() {
  local cur curver
  cur=$(/usr/sbin/dropbear -V 2>&1 | head -1 || echo "-")
  curver=$(echo "$cur" | grep -oE 'v?[0-9]{4}\.[0-9]+' | head -1 | tr -d 'v')

  if [ "${1:-}" = "list" ]; then
    echo -e " Versi sekarang: ${CYAN}$cur${RESET}"
    if [ -f "$VER_FILE" ]; then
      echo -e "${DIM}Daftar versi:${RESET}"
      local i=0 v
      while IFS= read -r v; do
        [ -z "$v" ] && continue
        i=$((i+1))
        printf "  %2d.) %s\n" "$i" "$(_label_of "$v")"
      done < "$VER_FILE"
    else
      echo -e "${DIM}(file versi kosong: $VER_FILE)${RESET}"
    fi
    # dipanggil sebagai "list" dari menu Features (opsi 15) - beri pause di sini
    # karena pemanggilnya tidak lagi pause (hindari Enter 2x).
    pause
    return
  fi

  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "Change Dropbear Version"
  echo -e "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}"
  local i=0 v
  while IFS= read -r v; do
    [ -z "$v" ] && continue
    i=$((i+1))
    local mark=""
    [ "$v" = "$curver" ] && mark="  <- aktif"
    _menu_row " $i.) $(_label_of "$v")$mark"
  done < "$VER_FILE" 2>/dev/null
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  echo -e " Versi sekarang: ${CYAN}$cur${RESET}"
  echo -e "${DIM}Kosongkan untuk batal. Port 90 tetap; host key dibuat ulang otomatis.${RESET}"
  echo -ne "${BOLD}Pilih nomor / versi: ${RESET}"
  read -r inp 2>/dev/null || return
  inp=$(echo "$inp" | tr -d ' \n')
  [ -z "$inp" ] && { echo "Batal"; pause; return; }

  local ver=""
  if [[ "$inp" =~ ^[0-9]+$ ]]; then
    ver=$(grep -v '^$' "$VER_FILE" 2>/dev/null | sed -n "${inp}p")
    [ -z "$ver" ] && { echo -e "${RED}Nomor tidak ada di daftar${RESET}"; pause; return; }
  else
    ver="$inp"
    if [[ ! "$ver" =~ ^[0-9]{4}\.[0-9]{2}$ ]]; then
      echo -e "${RED}Format versi: YYYY.NN (contoh 2019.78)${RESET}"; pause; return
    fi
  fi

  if [ "$ver" = "$curver" ]; then
    echo -e "${YELLOW}$(_label_of "$ver") sudah aktif${RESET}"; pause; return
  fi
  if ! fh_need_confirm " Install $(_label_of "$ver") dari source?"; then echo "Batal"; pause; return; fi

  if [ -n "$BASE" ]; then
    echo "[TEST MODE] simulasi install dropbear $ver" | tee -a "$LOG" 2>/dev/null
    echo "$ver" > "${BASE}/var/log/dropbear-version.sim" 2>/dev/null || true
    echo -e "${GREEN}Simulasi selesai${RESET}"; fh_log "dropbear version -> $ver (test)"; pause; return
  fi

  # Dependensi build (spesifikasi: build-essential, zlib1g-dev, bzip2, libcrypt-dev)
  echo -e "${DIM}Menyiapkan dependensi build...${RESET}"
  apt-get update -y >/dev/null 2>&1 || true
  apt-get install -y build-essential zlib1g-dev bzip2 libcrypt-dev >/dev/null 2>&1 || {
    echo -e "${RED}Gagal memasang dependensi build${RESET}"; pause; return; }

  if ! _build_dropbear "$ver"; then
    echo -e "${RED}Gagal memasang $(_label_of "$ver"). Versi lama tetap aktif.${RESET}"
    pause; return
  fi

  # Host key WAJIB dibuat ulang setelah binary diganti (2016-2019 tak dukung ed25519)
  _regen_host_keys || { echo -e "${RED}Host key gagal - service mungkin tidak start${RESET}"; }

  # Kunci paket agar update OS tidak menimpa binary hasil build
  command -v apt-mark >/dev/null 2>&1 && apt-mark hold dropbear dropbear-bin >/dev/null 2>&1 || true

  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl restart dropbear 2>/dev/null || service dropbear restart 2>/dev/null || true
  sleep 2

  local new_ver
  new_ver=$(/usr/sbin/dropbear -V 2>&1 | head -1)
  if echo "$new_ver" | grep -q "v$ver"; then
    echo -e " ${GREEN}✓ Aktif: $new_ver${RESET}"
  else
    echo -e " ${RED}✗ Service melapor: $new_ver${RESET}"
    echo -e "${DIM}  Cek: journalctl -u dropbear -n 20${RESET}"
  fi
  local st; st=$(systemctl is-active dropbear 2>/dev/null)
  echo -e " ${DIM}service=$st | port 90 | host key baru | paket di-hold${RESET}"
  fh_log "dropbear version -> $ver ($new_ver, service=$st)"
  pause
}

if [ "${0##*/}" = "dropbear_version.sh" ] || [[ "$0" == *"dropbear_version.sh" ]]; then main "$@"; fi

__EMBED_EOF__
chmod 755 "$ETC/features/dropbear_version.sh"
cat > "$ETC/login.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel login dashboard - tampil saat SSH login (60 kolom)
# dipanggil via /etc/profile.d/mytunnel.sh - hanya interactive login
MYTUNNEL_BASE="${MYTUNNEL_PREFIX:-}"
ETC_BASE="/etc/mytunnel"
[ -n "$MYTUNNEL_BASE" ] && ETC_BASE="${MYTUNNEL_BASE}/etc/mytunnel"

# source libs (jangan gagalkan login)
for f in "$ETC_BASE/lib/colors.sh" "$ETC_BASE/lib/helpers.sh" "$ETC_BASE/lib/sysinfo.sh"; do
  [ -f "$f" ] && . "$f" 2>/dev/null || true
done

# fallback colors jika belum ada

# helpers fallback jika sysinfo belum ada
command -v get_os >/dev/null 2>&1 || get_os(){ . /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-$ID $VERSION_ID}"; }
command -v get_ram >/dev/null 2>&1 || get_ram(){ free -m 2>/dev/null | awk '/^Mem:/{print $2"M"}'; }
command -v get_swap >/dev/null 2>&1 || get_swap(){ free -m 2>/dev/null | awk '/^Swap:/{print $2"M"}'; }
command -v get_uptime >/dev/null 2>&1 || get_uptime(){ uptime -p 2>/dev/null | sed 's/up //' || echo "-"; }
command -v get_domain >/dev/null 2>&1 || get_domain(){ [ -f "$ETC_BASE/config/domain.txt" ] && head -1 "$ETC_BASE/config/domain.txt" 2>/dev/null | tr -d '\n' || echo "-"; }
command -v get_ip_cached >/dev/null 2>&1 || get_ip_cached(){ hostname -I 2>/dev/null | awk '{print $1}'; }
command -v get_city_cached >/dev/null 2>&1 || get_city_cached(){ echo "-"; }
command -v get_isp_cached >/dev/null 2>&1 || get_isp_cached(){ echo "-"; }
command -v get_account_count >/dev/null 2>&1 || get_account_count(){ local f="$ETC_BASE/db/$1.txt" n=0; if [ -f "$f" ]; then n=$(grep -cve '^\s*$' "$f" 2>/dev/null || true); fi; [[ "$n" =~ ^[0-9]+$ ]] || n=0; echo "$n"; }
command -v get_brand >/dev/null 2>&1 || get_brand(){ [ -f "$ETC_BASE/config/brand.txt" ] && head -1 "$ETC_BASE/config/brand.txt" 2>/dev/null || echo "SUNEK VPN"; }
command -v get_expiry >/dev/null 2>&1 || get_expiry(){ [ -f "$ETC_BASE/config/expiry.txt" ] && head -1 "$ETC_BASE/config/expiry.txt" 2>/dev/null || echo "-"; }
command -v svc_status >/dev/null 2>&1 || svc_status(){ systemctl is-active --quiet "$1" 2>/dev/null && echo "ON" || echo "OFF"; }
command -v draw_box >/dev/null 2>&1 || draw_box(){ local t="$1" w="${2:-60}"; echo "== $t =="; }

# $1 >= $2 ? Versi format vYYYY.MM.DDx: angka dibanding numerik, suffix huruf
# (23e vs 23d) dibanding setelahnya. Dipakai agar cache repo yang basi tidak
# pernah tampil sebagai "Update" (downgrade).
_ver_ge() {
  local a="${1#v}" b="${2#v}"
  [ "$a" = "$b" ] && return 0
  local an bn ap bp
  an=$(printf '%s' "$a" | sed 's/[^0-9.].*$//'); ap=$(printf '%s' "$a" | sed 's/^[0-9.]*//')
  bn=$(printf '%s' "$b" | sed 's/[^0-9.].*$//'); bp=$(printf '%s' "$b" | sed 's/^[0-9.]*//')
  if [ "$an" != "$bn" ]; then
    [ "$(printf '%s\n%s\n' "$an" "$bn" | sort -V | tail -1)" = "$an" ]
    return
  fi
  [[ "$ap" > "$bp" || "$ap" = "$bp" ]]
}

# Versi terbaru di repo (cache 1 jam di config/.version_remote).
# Login TIDAK boleh menunggu jaringan: kalau cache masih segar, pakai cache;
# kalau tidak, coba curl dengan timeout pendek (3s). Gagal -> string kosong.
_remote_version() {
  local cache="$ETC_BASE/config/.version_remote" ttl=3600 repo rv age
  if [ -f "$cache" ]; then
    age=$(( $(date +%s) - $(stat -c %Y "$cache" 2>/dev/null || echo 0) ))
    if [ "$age" -ge 0 ] && [ "$age" -lt "$ttl" ]; then
      head -1 "$cache" 2>/dev/null | tr -d ' \r\n'; return 0
    fi
  fi
  command -v curl >/dev/null 2>&1 || { head -1 "$cache" 2>/dev/null | tr -d ' \r\n'; return 0; }
  repo=$(head -1 "$ETC_BASE/config/repo.txt" 2>/dev/null | tr -d ' \r\n')
  [ -z "$repo" ] && repo="https://raw.githubusercontent.com/Emans27/tunnel-allinone-patch/main"
  rv=$(curl -fsSL --connect-timeout 2 --max-time 2 -H 'Cache-Control: no-cache' \
       "$repo/VERSION?t=$(date +%s)" 2>/dev/null | head -1 | tr -d ' \r\n')
  if [ -n "$rv" ]; then
    mkdir -p "$ETC_BASE/config" 2>/dev/null || true
    printf '%s\n' "$rv" > "$cache" 2>/dev/null || true
    printf '%s' "$rv"; return 0
  fi
  head -1 "$cache" 2>/dev/null | tr -d ' \r\n'
}

# traffic helpers (fallback)
get_traffic_month_fallback(){ command -v vnstat >/dev/null 2>&1 && vnstat --oneline 2>/dev/null | awk -F';' '{print $11}' || echo "-"; }
get_traffic_day_fallback(){ command -v vnstat >/dev/null 2>&1 || { echo "-"; return; }
  local iface; iface=$(_traffic_iface)
  local idx
  idx=$(_traffic_day_idx)
  if command -v jq >/dev/null 2>&1; then
    vnstat -i "$iface" --json 2>/dev/null | jq -r ".interfaces[0].traffic.day[$idx].rx + .interfaces[0].traffic.day[$idx].tx" 2>/dev/null | awk '{printf "%.2f GiB", $1/1024/1024/1024}'
  else
    vnstat -i "$iface" --oneline 2>/dev/null | awk -F';' '{print $6}'
  fi
}

render_login_dashboard(){
  clear 2>/dev/null || true
  local brand os ram swap city isp ip domain uptime
  brand=$(get_brand 2>/dev/null || echo "SUNEK VPN")
  os=$(get_os 2>/dev/null || echo "-")
  ram=$(get_ram 2>/dev/null || echo "-")
  swap=$(get_swap 2>/dev/null || echo "-")
  city=$(get_city_cached 2>/dev/null | head -c 32 || echo "-")
  isp=$(get_isp_cached 2>/dev/null | head -c 40 || echo "-")
  ip=$(get_ip_cached 2>/dev/null || echo "-")
  domain=$(get_domain 2>/dev/null || echo "-")
  uptime=$(get_uptime 2>/dev/null || echo "-")

  # service status - pakai LOADBLC untuk nginx/haproxy
  local xray sshws loadblc xcol scol lcol
  xray=$(svc_status xray 2>/dev/null || echo "OFF")
  sshws=$(svc_status ssh 2>/dev/null || echo "OFF")
  if [ "$sshws" = "OFF" ]; then sshws=$(svc_status dropbear 2>/dev/null || echo "OFF"); fi
  loadblc=$(svc_status nginx 2>/dev/null || echo "OFF")
  if [ "$loadblc" = "OFF" ]; then loadblc=$(svc_status haproxy 2>/dev/null || echo "OFF"); fi
  [ "$xray" = "ON" ] && xcol="$GREEN" || xcol="$RED"
  [ "$sshws" = "ON" ] && scol="$GREEN" || scol="$RED"
  [ "$loadblc" = "ON" ] && lcol="$GREEN" || lcol="$RED"

  # account counts
  local c_ssh c_vmess c_vless c_trojan
  c_ssh=$(get_account_count ssh 2>/dev/null || echo 0)
  c_vmess=$(get_account_count vmess 2>/dev/null || echo 0)
  c_vless=$(get_account_count vless 2>/dev/null || echo 0)
  c_trojan=$(get_account_count trojan 2>/dev/null || echo 0)

  # version info
  local version
  version=$(cat "$ETC_BASE/config/version.txt" 2>/dev/null || cat /etc/mytunnel/config/version.txt 2>/dev/null || echo "v1.8.0")
  # Prefix SUNEK-VPN sama dengan menu.
  case "$version" in SUNEK-VPN*) ;; *) version="SUNEK-VPN $version" ;; esac

  # === RENDER — semua baris di dalam kotak 60 kolom ===
  # _box_* dari lib/helpers.sh; kalau lib tak ada, definisi lokal di bawah dipakai
  if ! command -v _box_top >/dev/null 2>&1; then
    BOX_W=58
    _box_top(){ printf "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}\n"; }
    _box_mid(){ printf "${BLUE}├──────────────────────────────────────────────────────────┤${RESET}\n"; }
    _box_bottom(){ printf "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}\n"; }
    _box_val(){
      local v="${1:-}" w="${2:-42}" p
      [ "${#v}" -gt "$w" ] && v="${v:0:$w}"
      p=$(( w - ${#v} )); [ "$p" -lt 0 ] && p=0
      printf '%s%s%s%*s' "$VALUE" "$v" "$RESET" "$p" ""
    }
    _box_row(){
      local label="${1:-}" value="${2:-}"
      printf "%s│${RESET} ${CYAN}%-11s${RESET} : %s %s│${RESET}\n" \
        "$BLUE" "$label" "$(_box_val "$value")" "$BLUE"
    }
    center_in_box(){
      local t="${1:-}" c="${2:-${BOLD}}" n p l r
      n=${#t}; [ "$n" -gt 58 ] && { t="${t:0:58}"; n=58; }
      l=$(( (58-n)/2 )); r=$(( 58-n-l ))
      printf "${BLUE}│${RESET}%*s${c}%s${RESET}%*s${BLUE}│${RESET}\n" "$l" "" "$t" "$r" ""
    }
  fi
  BOX_W=${BOX_W:-58}

  local _tr _lbl
  _tr(){ local v="${1:-}"; [ "${#v}" -gt 42 ] && v="${v:0:42}"; printf '%s' "$v"; }

  # 1) judul brand
  _box_top
  center_in_box "$brand" "$BRAND"
  _box_bottom

  # 1b) status bar CPU/RAM/SSD dihapus dari dashboard login (permintaan pemilik).

  # 2) info sistem (label=LABEL/cyan, nilai=VALUE/green; _box_row hitung padding
  # dari teks polos supaya garis kotak tetap rata walau nilainya berwarna)
  _box_top
  _box_row "OS"      "$os"
  printf "%s│${RESET} ${CYAN}%-11s${RESET} : %s ${CYAN}%-6s${RESET} : %s %s│${RESET}\n" \
    "$BLUE" "RAM" "$(_box_val "$ram" 16)" "SWAP" "$(_box_val "$swap" 16)" "$BLUE"
  _box_row "CITY"    "$city"
  _box_row "ISP"     "$isp"
  _box_row "IP"      "$ip"
  _box_row "DOMAIN"  "$domain"
  _box_row "UPTIME"  "$uptime"

  # 3) blok trafik (MONTH/RX/TX/DAY/TRAFFIC) dihapus dari dashboard login.

  # 4) status layanan — satu baris, di tengah
  local _splain _spad _spad_r
  # teks polos (tanpa warna) untuk menghitung padding: XRAY ON   SSH ON   NGINX : ON
  _splain=$(printf "XRAY %-3s  SSH %-3s  NGINX : %-3s" "$xray" "$sshws" "$loadblc")
  _spad=$(( (BOX_W - ${#_splain}) / 2 )); [ "$_spad" -lt 0 ] && _spad=0
  _spad_r=$(( BOX_W - ${#_splain} - _spad )); [ "$_spad_r" -lt 0 ] && _spad_r=0
  _box_mid
  printf "%s│${RESET}%*s%sXRAY${RESET} %-3s  %sSSH${RESET} %-3s  %sNGINX${RESET} : %-3s%*s%s│${RESET}\n" \
    "$BLUE" "$_spad" "" "$xcol" "$xray" "$scol" "$sshws" "$lcol" "$loadblc" "$_spad_r" "" "$BLUE"
  center_in_box "" "$VALUE"
  center_in_box "$version" "$VALUE"
  _box_bottom

  # 5) jumlah akun
  _box_top
  center_in_box "LIST ACCOUNTS" "$LABEL"
  _box_mid
  # angka akun = VALUE(green); keterangan ACCOUNT = LABEL(cyan) dgn padding manual
  printf "%s│${RESET} ${CYAN}%-11s${RESET} : %s ${CYAN}%-38s${RESET} %s│${RESET}\n" "$BLUE" "SSH/OVPN" "$(_box_val "$c_ssh" 3)" "ACCOUNT" "$BLUE"
  printf "%s│${RESET} ${CYAN}%-11s${RESET} : %s ${CYAN}%-38s${RESET} %s│${RESET}\n" "$BLUE" "VMESS"    "$(_box_val "$c_vmess" 3)" "ACCOUNT" "$BLUE"
  printf "%s│${RESET} ${CYAN}%-11s${RESET} : %s ${CYAN}%-38s${RESET} %s│${RESET}\n" "$BLUE" "VLESS"    "$(_box_val "$c_vless" 3)" "ACCOUNT" "$BLUE"
  printf "%s│${RESET} ${CYAN}%-11s${RESET} : %s ${CYAN}%-38s${RESET} %s│${RESET}\n" "$BLUE" "TROJAN"   "$(_box_val "$c_trojan" 3)" "ACCOUNT" "$BLUE"
  _box_bottom

  # 7) hint + status update
  # Dulu baris ini HARDCODE "Up to date" -- tidak pernah mengecek apa pun, jadi
  # VPS yang ketinggalan versi tetap terlihat terbaru. Sekarang dicek ke
  # repo.txt/VERSION dengan cache 1 jam (login tidak diperlambat) dan hasil
  # jujur: "Up to date" / "Update vX -> vY" / "update: offline".
  _box_top
  center_in_box "ketik: menu" "$DIM"
  local _lver _rver
  _lver=$(head -1 "$ETC_BASE/config/version.txt" 2>/dev/null | tr -d ' \r\n')
  _rver=$(_remote_version 2>/dev/null)
  if [ -z "$_rver" ]; then
    center_in_box "update: tidak terdeteksi" "$DIM"
  elif [ -n "$_lver" ] && _ver_ge "$_lver" "$_rver"; then
    # lokal >= remote (termasuk sama, atau cache repo masih basi) -> bukan update
    center_in_box "Up to date ($_lver)" "$VALUE"
  else
    center_in_box "Update ${_lver:-?} -> $_rver  (menu 6)" "$RED"
  fi
  _box_bottom
}

# jika dipanggil langsung (bukan disource), render
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  render_login_dashboard
fi

__EMBED_EOF__
chmod 755 "$ETC/login.sh"

mkdir -p "${BASE}/etc/profile.d" 2>/dev/null || true
cat > "${BASE}/etc/profile.d/mytunnel.sh" << '__EMBED_EOF__'
#!/bin/sh
# /etc/profile.d/mytunnel.sh - dashboard saat login (60 kolom)
# skip jika dimatikan
if [ -n "$MYTUNNEL_DISABLE_DASHBOARD" ]; then return 0 2>/dev/null || exit 0; fi
# jangan ganggu scp/sftp/rsync (ada SSH_CONNECTION tapi tanpa tty)
if [ -n "$SSH_CONNECTION" ] || [ -n "$SSH_TTY" ]; then
  if [ ! -t 1 ] 2>/dev/null; then return 0 2>/dev/null || exit 0; fi
else
  # bukan sesi SSH: hanya tampil jika shell interaktif + tty
  case "$-" in *i*) ;; *) return 0 2>/dev/null || exit 0;; esac
  if [ -z "$PS1" ]; then return 0 2>/dev/null || exit 0; fi
  if [ ! -t 1 ] 2>/dev/null; then return 0 2>/dev/null || exit 0; fi
fi
# anti-duplikat per sesi (bash login bisa source profile berkali-kali)
if [ -n "$MYTUNNEL_LOGIN_SHOWN" ]; then return 0 2>/dev/null || exit 0; fi
export MYTUNNEL_LOGIN_SHOWN=1
# login.sh 644 pun bisa via bash, jadi cek -f bukan -x
if [ -f /etc/mytunnel/login.sh ]; then
  bash /etc/mytunnel/login.sh 2>/dev/null || true
elif [ -f "$HOME/etc/mytunnel/login.sh" ]; then
  bash "$HOME/etc/mytunnel/login.sh" 2>/dev/null || true
fi

__EMBED_EOF__
chmod 644 "${BASE}/etc/profile.d/mytunnel.sh"
cat > "$ETC/config/banner.txt" << '__EMBED_EOF__'
┌──────────────────────────────────────────────────────────┐
│                    SUNEK VPN — SERVER                    │
│              No hacking, use legally                     │
└──────────────────────────────────────────────────────────┘
__EMBED_EOF__
chmod 644 "$ETC/config/banner.txt"
# brand.txt immutable kalau sudah terkunci -> jangan menimpa
if ! lsattr "$ETC/config/brand.txt" 2>/dev/null | grep -q "i"; then
cat > "$ETC/config/brand.txt" << '__EMBED_EOF__'
SUNEK VPN

__EMBED_EOF__
fi
chmod 644 "$ETC/config/brand.txt" 2>/dev/null || true
cat > "$ETC/config/dropbear_versions.txt" << '__EMBED_EOF__'
2016.74
2017.75
2018.76
2019.78
2020.81
__EMBED_EOF__
chmod 644 "$ETC/config/dropbear_versions.txt"
# Versi TIDAK boleh di-hardcode: dulu tertulis "v1.10.5" sehingga setiap instalasi
# baru melaporkan versi basi di menu Auto Update walau kode yang terpasang sudah
# terbaru. Sumber kebenaran: MYTUNNEL_VERSION, lalu file VERSION di sebelah
# installer, lalu nama script (mis. install-1.13.11.sh).
# Sumber kebenaran #1: di-hardcode SAAT BUILD oleh .githooks/pre-commit dari file
# VERSION. Sebelumnya manual -> sering terlewat saat bump (v1.13.34 vs VERSION v1.14.0).
_mt_version="v26.12.31"
[ -n "${MYTUNNEL_VERSION:-}" ] && _mt_version="$MYTUNNEL_VERSION"
if [ -z "$_mt_version" ] && [ -n "${0:-}" ] && [ -f "$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")/VERSION" ]; then
  _mt_version=$(head -1 "$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")/VERSION" 2>/dev/null | tr -d ' \r\n')
fi
if [ -z "$_mt_version" ] && [ -n "${0:-}" ] && [ -f "$(dirname "$0")/VERSION" ]; then
  _mt_version=$(head -1 "$(dirname "$0")/VERSION" 2>/dev/null | tr -d ' \r\n')
fi
if [ -z "$_mt_version" ]; then
  _mt_version=$(printf '%s' "${0:-}" | grep -oE 'v?[0-9]+\.[0-9]+\.[0-9]+' | head -1)
  [ -n "$_mt_version" ] && case "$_mt_version" in v*) ;; *) _mt_version="v$_mt_version";; esac
fi
[ -z "$_mt_version" ] && _mt_version="unknown"
printf '%s\n' "$_mt_version" > "$ETC/config/version.txt"
chmod 644 "$ETC/config/version.txt"
# Prime cache versi remote: dashboard login menampilkan status update tanpa
# menunggu jaringan pada login pertama (lihat _remote_version di login.sh).
if [ -z "$BASE" ]; then
  # cache-buster: CDN raw.githubusercontent menyajikan VERSION basi sampai ~5 menit
  _rv=$(curl -fsSL --connect-timeout 3 --max-time 5 -H 'Cache-Control: no-cache' \
        "https://raw.githubusercontent.com/Emans27/tunnel-allinone-patch/main/VERSION?t=$(date +%s)" \
        2>/dev/null | head -1 | tr -d ' \r\n')
  [ -n "$_rv" ] && printf '%s\n' "$_rv" > "$ETC/config/.version_remote" 2>/dev/null || true
  chmod 644 "$ETC/config/.version_remote" 2>/dev/null || true
fi
cat > "$ETC/config/repo.txt" << '__EMBED_EOF__'
https://raw.githubusercontent.com/Emans27/tunnel-allinone-patch/main
__EMBED_EOF__
chmod 644 "$ETC/config/repo.txt"
cat > "$ETC/CHANGELOG.md" << '__EMBED_EOF__'
## v1.10.4 — 2026-11-12 — Install baru tidak menggantung; Dropbear 2019 benar-benar terpasang

### BUG KRITIS: installer diam berjam-jam di VPS baru ("get release list success" / "Installing Xray")
Bukan Xray yang hang. Tiga sebab nyata, semuanya di lapisan apt:

1. `unattended-upgrades` boot-time meng-upgrade 241 paket dan memegang
   `/var/lib/dpkg/lock-frontend` >1 jam; `apt-get install unzip` di dalam
   `setup/xray.sh` menunggu lock TANPA batas (`DPkg::Lock::Timeout` default kosong).
   Gejala: output berhenti tepat setelah `info: Installing Xray ...`, CPU idle.
2. Mirror `*.clouds.archive.ubuntu.com` punya AAAA record tetapi VPS ini tidak punya
   route IPv6 → apt menggantung pada koneksi IPv6 yang tidak pernah selesai.
3. `bzip2` tidak terpasang di image minimal → `tar -xjf` gagal saat build Dropbear.

Perbaikan: `_apt_quiesce()` di awal install (stop `apt-daily*`/`unattended-upgrades`,
tulis `/etc/apt/apt.conf.d/99mytunnel-install` berisi `DPkg::Lock::Timeout "600"`,
`Acquire::ForceIPv4 "true"`, timeout 30s, retries 2, `DEBIAN_FRONTEND=noninteractive`),
`bzip2` masuk daftar dependensi wajib.

### BUG: Dropbear gagal build tetapi installer tetap lapor "selesai"
`if ! bash "$ETC/setup/dropbear.sh" 2>&1 | tee -a "$LOG"` memakai status `tee`
(selalu 0) → kegagalan tidak terdeteksi. Ganti dengan helper `_mt_step()` yang
mengembalikan `${PIPESTATUS[0]}`; dipakai untuk semua langkah setup (9 titik).

### BUG: build Dropbear bergantung pada paket yang tak diperiksa
Sekarang memeriksa `gcc`, `bzip2`, `zlib1g-dev` lebih dulu, memasang yang kurang,
dan berhenti dengan pesan yang menyebut paket persisnya.

### BUG: `/etc/shells` diperiksa setelah build
`ensure_shell` dipindah ke awal `main()`; tanpa `/bin/false` di `/etc/shells`
dropbear 2019 menolak login akun tunneling ("User 'x' has invalid shell, rejected")
walau password benar.

### BUG: unit systemd dropbear tidak ada di image minimal
Jika tidak ada `/etc/init.d/dropbear` maupun unit dari paket, installer menulis
unit `dropbear.service` sendiri (Type=forking, `-p <port> -b banner -P /run/dropbear.pid`)
sehingga wrapper 2019.78 benar-benar dijalankan dan port 90 listen.

### Lain-lain
- `write_config` mengisi `DROPBEAR_LISTEN_PORT`; pesan "Dropbear aktif (port )"
  tidak lagi kosong.
# CHANGELOG
## v1.10.3 — 2026-11-12 — SlowDNS benar-benar konek: compat wire + tolak upstream 53

### BUG KRITIS: SlowDNS jalan tapi klien tidak pernah bisa konek
Dua cacat yang saling menutupi di `advanced/slowdns.sh`:

1. `slowdns_install()` menulis `DNSTT_COMPAT="0"` **hardcoded** ke `slowdns.conf`,
   padahal `_slowdns_read_conf()` memakai default `"1"`. Akibatnya service tidak
   pernah diberi flag `-dnstt-compat`, jadi binary vaydns memakai format wire baru.
   `dnstt-client` standar (dan aplikasi SlowDNS/DNSTT yang beredar) gagal di
   `accept streams: noise handshake: timeout` — server terlihat "ready" di log
   padahal tidak ada satu pun sesi yang lolos. Gejala di klien: connect tapi tidak
   ada data / `Connection timed out during banner exchange`.
2. Prompt "Port SSH target [22]" menerima **53** apa adanya. Karena 53/5300 milik
   SlowDNS sendiri, `-upstream 127.0.0.1:53` membuat server meneruskan ke port
   kosong (atau ke dirinya sendiri) — tunnel mustahil konek walau flag benar.

Sekarang: `DNSTT_COMPAT="1"` ditulis eksplisit, dan port 53/5300 ditolak dengan
pesan jelas saat install.

Diverifikasi live di VPS <VPS-IP>: `dnstt-client -udp <ip>:5300 ... 127.0.0.1:7000`
→ `begin stream` + handshake SSH sampai (balasan `Permission denied (publickey,password)`
dari sshd = jalur sudah tembus).

### Catatan klien
Aplikasi klien memakai **port 53/UDP** (bukan 5300): iptables me-redirect
`PREROUTING udp dport 53 -> 5300`. 5300 hanya dipakai untuk uji langsung.
Record type harus sama dengan `RTYPE` di `slowdns.conf`; `NULL` paling kompatibel.

## v1.10.2 — 2026-11-12 — fix nginx mati: pemegang :80 di conf.d + unit ter-mask

### BUG: nginx mati setelah install, semua port 443/8080/2082/2083/8880/81 hilang
`_free_port80()` hanya menyingkirkan `/etc/nginx/sites-enabled/default`. Di Ubuntu 22.04
site bawaan ada di **`/etc/nginx/conf.d/default.conf`** (`listen 80;`) sehingga:
httpmux tetap bisa bind :80, tapi nginx gagal `bind() to 0.0.0.0:80 failed (98: Address
already in use)` → unit `nginx.service` mati. Pada VPS yang sebelumnya pernah di-mask,
`systemctl start nginx` malah menjawab `Unit nginx.service is masked` — tanpa error jelas
di akhir installer.

Sekarang:
- `_free_port80()` memindai **`/etc/nginx/sites-enabled/*` dan `/etc/nginx/conf.d/*.conf`**,
  memindahkan setiap file yang punya `listen 80` ke `/root/backup/` (nama file dipertahankan).
- `_unmask_nginx()` baru: `systemctl unmask` + `enable` bila unit ter-mask, lalu start bila
  belum aktif. Dipanggil dari `_free_port80()`.
- `enable_service()` di embedded `setup/nginx.sh` juga unmask sebelum enable, supaya
  instalasi ulang di VPS lama tidak lagi gagal senyap.

Diverifikasi di VPS <VPS-IP>: `nginx -t` OK, nginx aktif, listener 8080/2082/2083/8880/8443/81
semua kembali; simulasi `_free_port80()` memindahkan `conf.d/default.conf` tanpa menyentuh
`mytunnel.conf`.

## v1.10.1 — 2026-11-11 — data SlowDNS di output akun SSH + notifikasi Telegram

### Added
- Create/trial SSH menampilkan NS domain, tipe record, dan public key (64 hex) di output akun dan notifikasi Telegram. Private key tidak pernah ditampilkan.

## v1.10.0 — 2026-11-11 — Dropbear 2019.78 wajib, SlowDNS multi-record + public key, UDPGW publik 7300, nginx lebih aman

### Dropbear WAJIB 2019.78 (dibangun dari source)
`install_dropbear()` sebelumnya cuma `apt-get install -y dropbear` → di Ubuntu 22.04
menghasilkan **2020.81**, padahal 2019 yang dipakai klien tunneling. Sekarang:
- Unduh `dropbear-2019.78.tar.bz2` dari mirror resmi (`matt.ucc.asn.au` → fallback
  `dropbear.nl`), **verifikasi SHA256**
  (`525965971272270995364a0eb01f35180d793182e63dd0b0c3eb0292291644a4`).
- Build dengan `-fcommon` bila GCC ≥ 10 (default `-fno-common` membuat link gagal).
- Binary dipasang ke `/usr/local/sbin/dropbear-2019`; `/usr/sbin/dropbear` jadi
  **wrapper** ke binary itu, karena init.d Debian/Ubuntu menunjuk jalur tersebut —
  tanpa wrapper, service tetap menjalankan 2020.81 dari paket apt.
- Host key RSA/ECDSA dibuat otomatis. Catatan: **ed25519 tidak ada di 2019.78**
  (hanya rsa/dss/ecdsa) — jangan minta dropbearkey 2019 membuat ed25519, ia gagal.
- Idempoten: kalau `/usr/sbin/dropbear -V` sudah `v2019.*`, build dilewati.
- Verifikasi versi dilakukan lewat path absolut `/usr/sbin/dropbear`, bukan `dropbear`
  dari PATH (PATH bisa menunjuk binary paket apt).

### BUG KRITIS: login password Dropbear dimatikan `-s -g`
`DROPBEAR_EXTRA_ARGS` lama berisi `-b <banner> -s -g`. Pada Dropbear:
`-s` = matikan **semua** login password, `-g` = matikan password login untuk root
→ praktis semua akun tunneling ditolak, klien cuma melihat
`Permission denied (publickey)`. Sekarang flag itu dihapus (hanya `-b <banner>`),
ditambah komentar peringatan di script dan pemeriksaan pasca-restart yang
memunculkan error merah bila `-s`/`-g` muncul lagi.
Diverifikasi live: user password di port 90 → `LOGIN_OK`.

### Create/trial SSH memuat data SlowDNS
- Output akun dan notifikasi Telegram kini menampilkan NS domain, tipe record, dan public key (64 hex). Private key tidak pernah ditampilkan.

### SlowDNS multi-record + public key ditampilkan
- Binary server = vaydns fork (multi-record + fallback) dari release repo ini
  (tag `dnstt-multi`) dengan verifikasi SHA256 per arsitektur (amd64/arm64).
- `-record-type` mendukung **TXT, NULL, CNAME, NS, MX, SRV** — bisa dipilih saat
  instal dan panduan record DNS dicetak sesuai tipe. Aplikasi klien yang punya
  pilihan Type (Automatic/TXT/NULL/…) langsung cocok.
- Saat instal, **public key (64 hex) dicetak dalam blok menonjol** supaya bisa
  ditempel ke kolom PUBKEY aplikasi klien; `SlowDNS → status` juga menampilkannya penuh.
- Port 53 dibebaskan dari stub `systemd-resolved` dengan backup + rollback bila unduh gagal.

### UDPGW publik di UDP/7300
- Wrapper badvpn-udpgw sekarang **satu proses publik `0.0.0.0:7300`**
  (`--udp-mtu 65507`), bukan 5 listener loopback — UDP & DNS (HTTP Custom, klien
  badvpn) jalan lewat port ini.
- `ufw allow 7300/udp` dipanggil di dua tempat: `install_udpgw()` dan `setup_ufw()`
  (dulu firewall tidak pernah membuka 7300 → service aktif tapi klien tak bisa konek).

### Nginx: update CVE otomatis + aturan lebih aman
- `add_nginx_official_repo()` + `update_nginx_cve()`: repo resmi nginx.org
  ditambahkan, lalu `apt-get install --only-upgrade nginx libnginx-mod-stream`.
  Dijalankan setiap kali installer/auto-update dipanggil, jadi nginx distro yang
  membeku (Ubuntu 22.04 = 1.18.0) ikut terbarui. `nginx -t` dulu sebelum restart.
- **Port 81 tidak lagi `autoindex on`** (itu mengekspos seluruh isi `/var/www/html`).
  Sekarang `location /` mengembalikan 404 dan hanya `/myvpn-config.zip` yang dilayani,
  dengan `limit_except GET HEAD { deny all; }` + `X-Content-Type-Options nosniff`.
- Location `/whatever` tidak lagi memakai `rewrite ^/whatever$ /vmess break;`;
  pemetaan ke endpoint Xray dilakukan lewat URI di `proxy_pass`
  (`proxy_pass http://127.0.0.1:10001/vmess;`). Exact-match location tetap, tanpa
  regex yang bisa cocok ke varian path lain.

### Matrix OS disamakan dengan dukungan nyata
Preflight sekarang menerima **Debian 12/13 dan Ubuntu 22.04/24.04/26.04** (sebelumnya
Ubuntu 18/20 + Debian 11/12). Versi di luar matrix hanya jadi peringatan.

### Semua URL diarahkan ke repo `tunnel-allinone-patch`
`--help`, banner instruksi, dan default `config/repo.txt` (dipakai Auto Update)
menunjuk repo ini. Sebelumnya `repo.txt` menunjuk repo base yang tertinggal versi →
auto-update akan "menurunkan" VPS kembali ke rilis lama.

## v1.9.10 — 2026-11-11 — fix unit systemd xray-guard rusak + update-login-report gagal senyap


### Bug C — install tanpa domain mati diam-diam (ditemukan di VPS live)

Baris `MYTUNNEL_DOMAIN="${MYTUNNEL_DOMAIN:-$(cat /etc/mytunnel/domain.txt 2>/dev/null)}"`
gagal saat `/etc/mytunnel/domain.txt` belum ada (VPS fresh) dan `set -e` mematikan
installer tanpa pesan — gejala: prompt balik ke shell tepat setelah `Arch: x86_64 ✓`,
tidak ada tahap `[1/13]`. Diperbaiki dengan `|| true` pada substitution.

Dampak lanjutan bila dipaksa lewat (domain.txt diisi `-`): `xray.service` gagal start
(`/var/log/xray` owner `nobody:nogroup` → permission denied saat buka `access.log`),
nginx `mytunnel.conf` tak dibuat karena guard `die "Domain belum diisi"`, WS 502.
**README kini menetapkan domain WAJIB diisi saat install.**

### Bug A — unit systemd tanpa `[Unit]` / `[Install]`

`mytunnel-xray-guard.service` dan `.timer` ditulis dari heredoc yang tidak
mencantumkan header `[Unit]`, dan timer tidak punya `[Install]`. systemd
menolak unit tanpa section valid → watchdog xray mati senyap (`cat >` sukses,
tapi timer tidak pernah jalan). Diperbaiki di `install.sh` dan
`xray-guard-install.sh`.

### Bug B — `update-login-report.sh` hanya extract 3/6 file, exit 0

Split heredoc memakai `"<<'__EMBED_EOF__'"` tanpa spasi, padahal sebagian blok
ditulis `<< '__EMBED_EOF__'` → `config.conf`, `menu.sh`, `uninstall.sh`
terlewat tanpa peringatan. Regex `cat >` juga tidak match path berkutip.
Ditambah hard-fail bila jumlah file tidak sama dengan `path_map`.

### Ikut diperbaiki

- `.githooks/pre-commit`: pola PAT hanya `gh[pousr]_` → fine-grained
  `github_pat_...` lolos. Diperluas.
- `.githooks/pre-commit`: `verify.sh`, `update-login-report.sh`,
  `xray-guard-install.sh` masuk daftar cek SHA256SUMS.
- README: versi disinkronkan, entri SHA256SUMS 12, instruksi
  `git config core.hooksPath .githooks` (hook tidak aktif bawaan).

---


## v1.9.9 — 2026-11-04 — fix xray gagal start: log dir salah owner (User=xray)

### Fixed
- **"✗ Service xray gagal start" di setiap install baru.** Installer resmi Xray
  (XTLS/Xray-install versi sekarang) membuat systemd unit dengan
  `User=xray`/`Group=xray` dan `/var/log/xray` mode **700 xray:xray**. Tapi
  `setup/xray.sh` `write_config()` melakukan `chown nobody:nogroup` ke dir dan
  file log itu — user `xray` jadi tidak bisa buka `access.log` sama sekali, dan
  xray mati saat start:
  `Failed to start: main: ... app/log: failed to initialize access logger >
  open /var/log/xray/access.log: permission denied`.
  (Reproduksi + verifikasi pesan error dilakukan dengan xray 1.8.24 asli.)
  Sekarang owner log dir/file diambil dari unit asli (`User=`/`Group=`), fallback
  `nobody` untuk unit lama.
- **`validate_config()` tidak pernah bisa gagal**: `if ! xray run -test ... | tee`
  — status pipeline = status `tee` (selalu 0), jadi config rusak lolos validasi
  dan baru bunuh xray di `enable_service`. Diganti cek `PIPESTATUS[0]`
  (diverifikasi: config rusak -> exit 23 sekarang terdeteksi).


## v1.9.8 — 2026-11-04 — fix installer mati senyap setelah preflight (VPS baru)

### Fixed
- **Installer mati TANPA pesan error tepat setelah preflight** (gejala: prompt
  balik ke shell segera setelah baris `Arch: x86_64 ✓`, tidak ada tahap
  `[1/13]`). Penyebab: baris
  `MYTUNNEL_DOMAIN="${MYTUNNEL_DOMAIN:-$(cat /etc/mytunnel/domain.txt 2>/dev/null)}"`
  di bawah `set -e` — di VPS baru file itu belum ada, `cat` exit 1, status
  assignment ikut 1, script mati. Ditambah `|| true` di dalam substitution.
  Bug ini ada sejak base dan juga memengaruhi v1.9.7: fresh install
  `MYTUNNEL_YES=1 bash install.sh` (tanpa `MYTUNNEL_DOMAIN`) tidak pernah
  mencapai tahap apa pun. Diuji live mode prefix: install penuh exit 0,
  `domain.txt` = `-`, cert self-signed CN=IP, nginx `server_name` IP,
  10 inbounds xray, watchdog terpasang.


## v1.9.7 — 2026-11-04 — domain boleh dilewati saat install + xray watchdog

### Added
- **Domain bisa dilewati saat install**: prompt `setup/domain.sh` menerima Enter
  kosong -> `domain.txt` diisi `-`, install lanjut dengan cert self-signed
  (CN=IP VPS) dan nginx `server_name` pakai IP. Non-interaktif: `MYTUNNEL_YES=1`
  tanpa `MYTUNNEL_DOMAIN` (atau `MYTUNNEL_SKIP_DOMAIN=1`) langsung lewat tanpa
  prompt. Domain asli dipasang belakangan lewat **menu -> 6 FEATURES -> 9 Change
  Domain VPS** (`features/domain.sh`: issue cert LE domain baru, rollback
  otomatis kalau cert/nginx gagal).
- **Xray watchdog** (`setup/xray-guard.sh` + `mytunnel-xray-guard.timer`, cek
  tiap 60 detik): bila xray tidak aktif, config diuji dengan `xray run -test`;
  kalau rusak, backup valid terbaru di-restore (config rusak disimpan sebagai
  `.broken-*`) lalu xray di-restart. Semua tindakan dicatat di
  `/var/log/mytunnel.log` dengan prefix `xray-guard:`. Terpasang otomatis saat
  install/reinstall (production only).

### Fixed
- **cert.sh `_log` tidak terdefinisi** -> `set -e` mematikan script (exit 127)
  tepat di path fallback self-signed. Sekarang `_log` punya fallback lokal.
- **cert.sh fallback ACME gagal pakai `$CERT_CRT`/`$CERT_KEY` yang tidak pernah
  di-set** (fungsi hanya mendefinisikan `cert_crt`/`cert_key`), sehingga
  `openssl -keyout ""` gagal -> `die "Self-signed ikut gagal dipasang"` ->
  install mati di tahap [7/13] setiap kali Let's Encrypt gagal (rate limit 429,
  DNS belum propagasi). Variabel diperbaiki ke `cert_crt`/`cert_key`.
- **acme.sh email `admin@-`** saat domain belum diset -> diganti `example.com`.


## unreleased — preflight minim-error + verify.sh (gRPC 8444 sudah di rilis ini)

### Added
- **`preflight()` di `install.sh`**, dijalankan paling awal, berhenti dengan pesan
  jelas bila syarat wajib gagal. Cek: OS Ubuntu/Debian didukung; root; nginx
  terpasang **dan** modul stream (static atau `modules-enabled` + `load_module`);
  port **80/443/8443/8444/9443** tidak dipakai proses lain (proses mytunnel
  sendiri saat reinstall dikecualikan); domain resolve ke IP publik VPS
  (**peringatan**, bukan fatal, bila via Cloudflare); internet & disk (≥2 GB,
  fatal) / RAM (<512 MB, peringatan). Mode `MYTUNNEL_PREFIX` melewati cek sistem
  agar test tetap jalan.
- **`verify.sh`** (root repo, dipanggil di akhir `install.sh`, bisa manual).
  Mencetak PASS/FAIL untuk: `nginx -t`; nginx & xray active; map stream
  (`~^h2$`/`~^h2,http/1\.1$` -> 8444 di paling atas, `9443` tanpa http2, `8444`
  ssl http2); listener 8444 & 9443; `openssl -alpn h2` ke :443 = `h2`; ALPN
  `h2,http/1.1` mendarat di 8444 (`ss`); WS `101` untuk `/vmess` `/vless`
  `/trojan` (`--http1.1`); SSH-WS `101` & SSH-TLS terbuka; sertifikat valid
  (tanggal expired). Ringkasan akhir: `SEMUA LULUS` atau daftar gagal + perintah
  perbaikan. Exit 1 bila ada FAIL. Diuji live: **18 PASS, 0 FAIL**.

### Changed
- **Panduan preflight lama (inline) diganti `preflight()`** yang mencakup OS,
  root, nginx+stream, port 8443/8444/9443, dan domain resolve.
- Semua perubahan nginx (via `configure-final-443.sh`) tetap: backup `.off`,
  tulis lewat file temp, `nginx -t`, baru reload; gagal -> restore otomatis dan
  cetak penyebab.

### Fixed
- **gRPC (VMess/VLESS/Trojan) tidak konek lewat port 443.** Klien gRPC (mis.
  v2rayNG mode `gun`) menawarkan ALPN `h2,http/1.1` (dan sebagian `h2` saja),
  sementara map `$ssl_preread_alpn_protocols` mengarahkannya ke
  `127.0.0.1:9443` yang hanya `listen ... ssl` **tanpa `http2`**. Negosiasi jatuh
  ke HTTP/1.1 sehingga gRPC — yang mewajibkan HTTP/2 — tidak pernah terbentuk.
  Gejala di klien: "Unable to detect internet connection" walau server menerima
  koneksi TLS. Diverifikasi live: `curl --http2` ke `:8443` menjawab HTTP/2 (rute
  benar), sedangkan ke `:443` gagal total; `tshark` membuktikan klien WS nyata
  mengirim `http/1.1` polos dan klien gRPC mengirim `h2,http/1.1`.

### Changed
- **Listener baru `127.0.0.1:8444` bersifat gRPC-only:** `listen ... ssl http2`,
  **tanpa** `include mytunnel-locations.inc` dan **tanpa location WS** — cuma
  `grpc_pass` ke `10011/10012/10013` (termasuk varian `.Tun`) plus `404` di `/`.
  Cert, ciphers, `ssl_protocols`, `ssl_session_cache` **disamakan** dengan blok
  8443; `server_name` diambil otomatis dari blok 8443 (tidak ada domain
  hardcoded).
- **Map stream (urutan tepat):**
  `~^h2$` -> `8444`, `~^h2,http/1\.1$` -> `8444`,
  `~\bh2\b` -> `9443`, `~\bhttp/1\.1\b` -> `9443`, `default` -> `4443`.
  `9443` tetap tanpa `http2` (melayani WS/HTTP-1.1).
- **Idempotent:** dijalankan 2×+ tidak menambah server 8444 atau entri map
  dobel. `apply_grpc_h2_route()` membuang entri `~^h2$`/`~^h2,http/1.1$` lama
  yang menunjuk port lain lalu menulis ulang versi benarnya. Satu mekanisme
  (awk -> `mktemp` -> `mv`), **tidak** menggabungkan `sed -i` dengan `awk`.
  `nginx -t` sebelum reload; gagal = rollback otomatis. Backup
  `/root/nginx-backup/*.off`.

### Risiko
- **Klien WS yang mengirim ALPN `h2,http/1.1` akan mendarat di `8444` dan
  mendapat `404`.** Diuji pada klien WS nyata yang dipakai (v2rayNG) yang
  mengirim `http/1.1` polos, jadi tidak terpengaruh. Tetapi aplikasi WS lain
  yang menawarkan `h2,http/1.1` (beberapa browser/klien gabungan) tidak akan
  mendapat WS di jalur ini. Bila perlu, pisahkan lewat SNI khusus (mis.
  `grpc.<domain>` -> 8444) alih-alih memakai `h2,http/1.1`.

### Tested
- Ubuntu (24.04) + nginx 1.18.0, live: WS `/vmess` `/vless` `/trojan` @443
  balas `101`, `/ssh-ws` `101`, SSH-TLS 444 & SSH 22 terbuka, `-alpn h2` ke
  `8444` = `h2`, `9443` tetap tanpa `http2`, koneksi gRPC mendarat di `8444`.
- Nginx versi lebih baru mungkin perlu sintaks `http2 on;` (directive terpisah)
  alih-alih flag `http2` pada `listen`.
- Verifikasi live: WS `/vmess` `/vless` `/trojan` @443 = `101`; koneksi gRPC
  mendarat di `8444`; ALPN `h2`/`h2,http/1.1` -> `8444`, `http/1.1` -> `9443`.


## v1.9.6 — 2026-10-12 — fix stream module dynamic + cert 429 tidak lagi matiin install
### Fixed
- **`--with-stream=dynamic` (Debian 12)**: `nginx -V 2>&1 | grep -q -- '--with-stream'`
  ikut match nilai dynamic, sehingga guard `ensure_nginx_stream()` langsung `return 0`
  dan `load_module` tidak pernah ditambahkan — padahal modul `.so` tetap WAJIB dimuat
  lewat `load_module`. Akibatnya blok `stream { listen 443; ssl_preread on; }` tidak
  aktif, `configure-final-443.sh` rollback, dan **443 tidak listen** (80 tetap jalan
  karena tidak butuh modul stream). Semua guard diganti ke `grep -q -- '--with-stream[^=]'`
  supaya hanya static compile yang boleh skip `load_module`.
- **cert 429 / install-cert gagal tidak lagi mematikan install**: log VPS menunjukkan
  `cat: /root/.acme.sh/<domain>_ecc/fullchain.cer: No such file or directory` →
  `✗ File cert kosong setelah issue` → `die`, sehingga VPS terpasang tanpa cert apa pun
  dan 443 mati total (bukan cuma warning browser). `--install-cert` yang gagal atau
  staging yang kosong sekarang memanggil `fallback_selfsigned()` (self-signed 365 hari,
  backup + chmod yang benar) lalu `return 0`, jadi install lanjut dan 443 tetap listen TLS.

### Catatan
- Kegagalan **429 rate limit** Let's Encrypt (`new-certificates-per-exact-set-of-identifiers`,
  5 per 168 jam) adalah limit eksternal LE, tidak bisa diperbaiki dari repo. Reset otomatis
  setelah 7 hari; lalu ulangi dengan `bash /etc/mytunnel/setup/cert.sh --force`.

## v1.9.5 — 2026-10-12 — fix port 443 tidak listen: modul stream nginx tidak pernah dimuat
### Fixed
- **Penyebab utama 443 mati (80 tetap konek)**: nginx dari repo distro (`apt-get install nginx`)
  TIDAK otomatis memuat modul stream. Blok `stream { listen 443; ssl_preread on; }` yang
  dipasang `configure-final-443.sh` membuat `nginx -t` gagal ("unknown directive \"stream\""),
  sehingga script rollback dan 443 tidak pernah listen. HTTP di port 80 tidak butuh modul
  stream — itu sebab 80 konek sementara 443 mati.
- `setup/nginx.sh` `install_nginx()` sekarang memanggil `ensure_nginx_stream()`:
  pasang `libnginx-mod-stream` kalau belum ada, dan tambahkan `load_module modules/ngx_stream_module.so;`
  di baris paling atas nginx.conf (posisi wajib, sebelum `events`/`http`),
  lalu validasi `nginx -t`.
- Install nginx baru memakai `apt-get install -y nginx libnginx-mod-stream` (fallback ke `nginx` saja).
- `configure-final-443.sh` `check_prereq()` tidak lagi `die` kebetulan user tidak punya modul —
  sekarang memasang otomatis, dan menambah `load_module` ke nginx.conf sebelum melanjutkan.
- `configure-final-443.sh` (file fisik) disinkronkan dengan versi embed di `install.sh`.

### Verifikasi
- `bash -n` semua file OK; harness `MYTUNNEL_PREFIX --no-deps` OK.
- `nginx.sh` & `configure-final-443.sh` hasil harness memuat guard (7 dan 9 ref).
- Simulasi penambahan `load_module`: masuk di baris 1, sebelum `events`/`http` — divalidasi grep.

## v1.9.4 — 2026-10-12 — fix Change Domain dan --force + cert.sh idempoten
### Fixed
- `features/domain.sh` (menu 6 -> 9 Change Domain VPS): parsing `CN` dari subject cert
  pakai `sed "s/.*CN *= *//"` yang menghasilkan `new.example.com, o = mytunnel` ketika
  subject mengandung field lain (contoh `O=MyTunnel` dari self-signed). Akibatnya validasi
  "cert harus milik domain baru" salah tolak dan menggagalkan ganti domain. Sekarang pakai
  `-nameopt RFC2253` + split per-field, teruji 3 kasus (CN saja, CN+O, CN huruf besar).
- `setup/cert.sh` tidak punya parser argumen sama sekali, padahal v1.9.3 memberi instruksi
  `bash $ETC/setup/cert.sh --force` ke user. Ditambahkan parser `--force` (paksa issue ulang
  walau cert masih ada) dan `--help`.
- `cert.sh` sekarang idempoten: kalau cert untuk domain itu sudah ada dan masih valid,
  issue di-skip (bukan re-issue tiap kali dipanggil dari step install/change-domain).
  `--force` melewati skip ini — dipakai untuk mengganti self-signed fallback dengan LE asli.
- Pesan setelah fallback self-signed sekarang menyebut reset rate limit 7 hari secara eksplisit.

## v1.9.3 — 2026-10-12 — cert gagal (429 rate limit LE) tidak lagi mati total install
### Fixed
- `setup/cert.sh`: saat ACME gagal (HTTP 429 `too many certificates (5) already issued for
  this exact set of identifiers`, atau DNS belum propagasi), script sebelumnya memanggil
  `die` = `exit 1` sehingga seluruh install berhenti. Sekarang pasang **self-signed
  365 hari** sebagai fallback (cert lama di-backup `.bak-<timestamp>` dulu) dan install
  lanjut sampai selesai, supaya 443/8443/80 tetap listen dan menu/xray/dropbear tetap terpasang.
- Pesan error sekarang menyebut rate limit 5/domain/minggu secara eksplisit, dan petunjuk
  ulangi issue manual: `bash $ETC/setup/cert.sh --force`.
- Cert self-signed tetap memicu warning 'untrusted' di browser (wajar) — ini memang
  fallback sementara sampai rate limit LE reset (7 hari) dan issue ulang dimasukkan.

### Catatan
- Kegagalan 429 Let's Encrypt bukan bug script dan tidak bisa diperbaiki dari repo:
  limit LE = 5 sertifikat per exact set identifier per minggu. Solusi: tunggu reset
  seminggu, atau pakai domain lain, atau pakai DNS-01 challenge.

## v1.9.2 — 2026-10-12 — fix 443 tidak listen + login-report tidak bisa menerima token bot
### Fixed
- **PORT 443 tidak pernah ter-setup**: embed `configure-final-443.sh` menulis ke
  `${BASE}/configure-final-443.sh` yang saat produksi = `/configure-final-443.sh` (root FS),
  tapi `chmod` diarahkan ke `/root/configure-final-443.sh`. File tidak executable sehingga
  blok step `[9d/13]` selalu dilewati. Sekarang keduanya pakai variabel `F443` yang sama
  (`${BASE:-/root}/configure-final-443.sh`).
- step `[9d/13]` sekarang memverifikasi `ss -tln | grep ':443 '` dan `:80 ` setelah setup;
  kalau belum listen, paksa buka UFW + reload nginx, jalankan ulang httpmux, lalu laporkan
  status final ke layar (tidak diam-diam gagal).
- **LOGIN REPORT tidak bisa menerima token bot**: `menu 1` memanggil `lr_sanitize` yang
  tidak pernah didefinisikan di `common.sh`/`collector.sh`/`core.sh`. Akibatnya
  `t=$(lr_sanitize "$t")` menghasilkan string kosong dan token yang diketik user hilang.
  Fungsi `lr_sanitize` sekarang ada (buang karakter di luar `[0-9A-Za-z:_-]`).
- `lr_load_conf` kini memanggil `lr_defaults` lebih dulu: semua variabel config punya nilai
  default, jadi `set -u` tidak lagi melempar "unbound variable" (XRAY_CONFIG, XRAY_ACCESS_LOG,
  dll) saat `/etc/login-report/config.conf` hilang atau rusak.
- `lr_set_conf` membuat `config.conf` dari template default bila file belum ada, sehingga
  menu 1 tetap bisa menyimpan token pada instalasi baru.
- `lr_log` memilih path fallback writable (`$TMPDIR/login-report.log`) bila `/var/log` tidak bisa ditulis.
- `LR_BASE`/`LR_CONF`/`LR_LOG` di `core.sh`, `menu.sh`, `common.sh` kini memakai `${VAR:-default}`
  agar bisa di-override (test mode) tanpa mengubah perilaku produksi.
- dispatcher menu 10 tidak lagi membuang stderr (`2>/dev/null` dihapus) dan punya fallback ke
  `/etc/mytunnel/login-report/menu.sh`; kode error ditampilkan sebagai `rc=$?`.
- semua fungsi `lr_*` yang dipanggil sudah terdefinisi (scan otomatis: 0 missing).

## v1.9.1 — 2026-10-12 — install 1-perintah tanpa setting lanjutan + login-report token bisa dimasukan
### Fixed
- login-report: `/etc/login-report/config.conf` dijamin ada saat install. Sebelumnya blok copy
  hanya jalan kalau `[ -d /etc/login-report ]` dan `install -d -m 700` gagal (non-root),
  sehingga `lr_load_conf` gagal "config tidak ada" dan menu (10) tidak bisa menerima
  BOT_TOKEN / CHAT_ID. Sekarang ada fallback default berisi semua key.
- login-report: semua path install ikut prefix (`$BASE`) sehingga test mode `MYTUNNEL_PREFIX`
  tidak lagi gagal "Permission denied" saat menulis unit systemd.
- domain & brand diambil otomatis dari env atau `/etc/mytunnel/*.txt`; tidak ada lagi
  prompt konfirmasi install yang menggantung di piped input.
- brand fallback stabil ke "SUNEK VPN" (bukan "My Brand").

## v1.9.0 — 2026-10-11 — brand permanen total (tidak bisa diubah lewat jalur mana pun) + bersihkan referensi skrip lama
### Fixed
- brand permanen 4 lapis: chattr +i, canon 600 root-only, cron tiap menit, dan bg_set() menolak tanpa jalur bypass
- --brand dan MYTUNNEL_BRAND sekarang diabaikan bila brand.txt sudah immutable
- embed config/brand.txt tidak menimpa file yang sudah terkunci
- menu SET BRAND NAME (8) sepenuhnya read-only; jalur "FORCE" dihapus (dead code)
- bg_set() tidak lagi menerima parameter force sama sekali

## v1.8.1 — 2026-10-11 — brand permanen total + login-report menu 10
### Fixed
- brand_guard: brand.txt dipaksa kembali ke canon tiap menit, canon jadi 600 root-only
- brand_guard: bg_set menolak kalau sudah terkunci (return 2) — tak bisa diubah tanpa FORCE
- menu SET BRAND NAME (8) jadi read-only; perlu ketik FORCE eksplisit untuk mengubah
- config/repo.txt default disamakan ke tunnel-allinone (bukan mytunnel-installer)
### Added
- login-report: menu 10 (laporan user aktif ke Telegram via systemd timer)
- login-report: core.sh dipasang 755 (fix systemd 203/EXEC)

## v1.8.0 — 2026-10-09 — IP publik salah baca (IPv6) + xray live-apply tanpa restart
### Fixed
- `get_ip_cached()` dan `ah_get_ip()` memakai `curl` tanpa `-4`, sehingga di host
  dual-stack hasilnya bisa IPv6 (`2400:6180:...`) dan muncul di menu IP/client,
  WARP, SlowDNS, dan notifikasi bot. Keduanya sekarang memaksa IPv4 (`curl -s4`)
  dan mem-parse ulang hasilnya dengan regex IPv4; fallback `hostname -I` (yang
  mengembalikan IPv6 lebih dulu) juga difilter.
- `features/domain.sh`: `pub_ip` untuk pengecekan A-record ikut dipaksa IPv4 —
  sebelumnya bisa membandingkan A-record IPv4 dengan IP publik IPv6 dan
  melaporkan mismatch palsu.

### Added
- `_xray_live_apply()` di `lib/xray_helpers.sh`: add/del client dikirim ke instance
  Xray yang sedang berjalan lewat Xray API (HandlerService, `xray api adu/rmu`),
  lalu menulis flag `/run/mytunnel-live-apply` yang membuat `xray_reload()` melewati
  restart. Klien baru langsung aktif tanpa memutus sesi lain.
- `cron/bot_notify.sh` memuat `features_helpers.sh` (helper `fh_*` sebelumnya tidak
  tersedia di konteks cron).

### Verified (live, VPS <VPS-IP>)
- IPv6 `<VPS-IPv6>` -> regex tolak (`[]`), IPv4 -> `<VPS-IP>`.
- `ah_get_ip` = `get_ip_cached` = `<VPS-IP>`.
- Repo <-> VPS: 70/70 file embedded identik (diff per-blok + tar pull ulang).
- `bash -n` seluruh 70 blok + `install.sh` = 0 error.

## v1.7.1 — 2026-10-08 — Port 80 (SSH + enhanced mode) tidak pernah terpasang
### Fixed
- `setup/httpmux.sh` ada di installer tapi **driver tidak pernah memanggilnya**, jadi
  `mytunnel-httpmux` (listener :80) tidak pernah jalan. Akibatnya port 80 dipegang
  server default bawaan paket nginx (`sites-enabled/default`, halaman "Welcome to nginx")
  dan bukan oleh mux mytunnel -> SSH port 80 dan enhanced mode HTTP Custom mati.
  Driver sekarang memanggilnya di tahap baru `[9c/13]` setelah nginx + tlsmux.
- `install_httpmux()` sekarang menjalankan `_free_port80` lebih dulu: `sites-enabled/default`
  yang memegang `listen 80 default_server` dipindah ke `/root/backup/` lalu nginx direload.
  Tanpa ini httpmux gagal bind :80 (EADDRINUSE).
- `mytunnel-httpmux.py` hanya punya dua cabang (CONNECT -> SSH, sisanya -> nginx :8080),
  sehingga **raw SSH** di port 80 (klien mengirim banner `SSH-2.0-...`) dilempar ke nginx
  dan menggantung sampai timeout. Ditambah deteksi banner SSH + cabang ketiga
  `is_rawssh` yang meneruskan langsung ke SSH :22. Loop pembaca header juga berhenti
  lebih awal saat melihat banner SSH (banner tidak pernah memuat `\r\n\r\n`, jadi
  tanpa itu selalu menunggu sampai timeout).
- Peringatan "masih ada listener di :80" tidak lagi muncul saat httpmux sendiri yang
  memegang port itu.

### Verified (live, VPS <VPS-IP>, dari host luar)
- `mytunnel-httpmux` active, listener `0.0.0.0:80`; `/etc/nginx/sites-enabled/` kosong.
- HTTP biasa :80 -> 204 (diteruskan ke nginx :8080).
- Raw SSH :80 -> banner `SSH-2.0-OpenSSH_8.9p1 Ubuntu-3ubuntu0.17` + key exchange;
  `ssh -p 80` dari luar berhasil sampai MOTD.
- CONNECT enhanced :80 -> `HTTP/1.1 200 Connection Established` + banner SSH.
- `bash -n` + shellcheck -S error = 0 (install.sh); python `py_compile` OK.

## v1.7.0 — 2026-10-08 — Fix UDP-Custom (1-65535) tidak pernah terpasang
### Fixed
- `setup/udp-custom.sh` menunjuk URL rilis yang **404**
  (`.../releases/latest/download/udp-custom`) sehingga binary tidak pernah terunduh.
  Diganti ke lokasi file yang benar + **SHA256 dipin** dan diverifikasi sebelum
  binary dipasang (gagal = batal, tidak dieksekusi).
- `--listen $range` adalah flag yang **tidak ada** di binary ePro v1.4. Field
  `listen` hanya menerima **satu port**; rentang 1-65535 ditangani binary lewat
  iptables DNAT (PREROUTING) untuk semua port kecuali `--exclude`.
  Unit systemd diperbaiki jadi `server --config <json> --exclude <ports>`.
- Config JSON `/etc/udp/config.json` tidak pernah dibuat (script lama hanya menulis
  file shell vars). Sekarang dibuat dengan `listen`, buffer, dan auth.
- Rule firewall tidak pernah ditambahkan sehingga UDP tetap diblokir. Karena DNAT
  terjadi sebelum filter/INPUT, firewall melihat port hasil terjemahan — jadi rule
  yang benar hanya `LISTEN_PORT/udp` (bukan seluruh rentang). `ufw allow` ditambah
  otomatis (install) dan dihapus saat uninstall.
- `_status` / `_install` / `_uninstall` dirapikan: cek SHA, laporan jumlah DNAT,
  pembersihan DNAT saat uninstall, perbaikan interpolasi warna (`${RED:-...}`) yang
  kehilangan kurung kurawal.
- `_mt_port_active`: kenali `udp-custom` di samping `mytunnel-udp-custom`.

### Verified (live, VPS <VPS-IP>)
- `udp-custom` active, listen UDP :36712; 22 DNAT rule (1-65535 minus exclude).
- SHA256 binary cocok dengan yang dipin.
- Paket uji dari luar ke port acak dalam rentang: DNAT + INPUT ACCEPT naik,
  tidak ada UFW BLOCK, sampai ke socket aplikasi.
- `bash -n` + shellcheck -S error: 0 pada install.sh dan script embedded.

## v1.6.2 — 2026-10-08 — Notif recovery disamakan + hapus ssh_compact_line
### Changed
- `do_recovery()` (menu SSH no. 11/12): notif Telegram kini pakai
  `ah_notify_admin_mono "$(ssh_account_block ...)"` -> blok penuh mono per baris,
  sama seperti create/trial (sebelumnya satu baris `host:443@u:p & host:80@u:p`).

### Removed
- `ssh_compact_line()` — sudah tidak dipakai siapa pun (dead code).

## v1.6.1 — 2026-10-08 — Baris ringkas SSH dipisah jadi 2 baris
### Changed
- `ssh_account_block()`: baris ringkas akun SSH kini **dua baris terpisah**
  (`host:443@user:pass` lalu `host:80@user:pass`), bukan satu baris digabung spasi.
- Di Telegram, tiap baris tetap dibungkus `<code>` sendiri -> dua chip mono terpisah.

## v1.6.0 — 2026-10-08 — Blok akun SSH (mono per baris) + create/trial
### Added
- `ssh_account_block()` di `lib/ssh_helpers.sh`: cetak blok akun SSH persis
  (HOST/Username/Password, Expired, TLS/NoneTLS/Any/OpenSSH/Dropbear, lalu
  SlowDNS/UDP-Custom/OHP+SSH/Squid/UDPGW/OpenVPN TCP+SSL+UDP+DNS/OHP+OVPN,
  baris ringkas `host:443@user:pass  host:80@user:pass`, dan link config).
  Nilai port dibaca dari `ports.conf` (dinamis).
- `ah_notify_admin_mono()` di `lib/advanced_helpers.sh`: kirim blok ke Telegram
  dengan tiap baris dibungkus `<code>` (parse_mode=HTML) -> mono per baris,
  bukan satu code block `<pre>`. Escape `&`/`<`/`>`; fallback teks biasa.

### Changed
- `print_ssh_account_info()` = jarak + `ssh_account_block` + jarak (terminal).
- Notif Telegram saat **create** dan **trial** akun SSH kini mengirim blok lengkap
  sebagai mono per baris (sebelumnya hanya baris ringkas).
- Pemisah blok pakai 36 tanda minus biasa (`------------------------------------`),
  bukan karakter box.

### Unchanged
- Service, port, config VPS: tidak diubah (hanya file di `/etc/mytunnel`).
- `main` tidak disentuh; kerja ini di branch `final-443-stream`.

### Verified (live, VPS <VPS-IP> / <DOMAIN>)
- Blok persis sesuai spec: dash 36, label rata kolom 16, dua spasi di baris ringkas.
- Telegram API balas `"ok":true`; payload `<code>...</code>` per baris.
- `ssh_create` dgn username yang sudah ada -> pesan error + exit 2, DB tidak bertambah.
- `bash -n` + shellcheck -S error: 0.

## v1.5.0 — 2026-10-08 — Baris ringkas akun SSH + notif Telegram mono
### Added
- `ssh_compact_line(user, pass)` di `lib/ssh_helpers.sh`: hasilkan satu baris ringkas
  `host:TLS@user:pass & host:NONTLS@user:pass` (port diambil dari `ports.conf`,
  ambil port pertama dari `TLS_PORT` dan `NONTLS_PORT`).
- `print_ssh_account_info` mencetak baris ringkas itu di akhir blok (terminal).

### Changed
- Notif Telegram saat buat akun SSH (create/trial/recovery) kini mengirim HANYA baris
  ringkas dalam mono (inline code), bukan seluruh blok `Account Created Successfully`.
  Contoh: `` `host:443@user:pass & host:80@user:pass` ``

### Verified
- Harness: baris ringkas = `<DOMAIN>:443@<user>:<pass> & <DOMAIN>:80@<user>:<pass>`;
  notif Telegram = `` `<DOMAIN>:443@<user>:<pass> & <DOMAIN>:80@<user>:<pass>` ``;
  blok terminal tetap tampil + baris ringkas di akhir. `bash -n`/shellcheck -S error 0.

## v1.4.0 — 2026-10-08 — Perbaikan stunnel/tlsmux + guard listen 443 + label vless
### Fixed
- **CRITICAL** `configure-final-443.sh`: `apply_http_tls_listen()` sekarang MENGHAPUS
  `listen 443` / `listen [::]:443` dari `mytunnel.conf` saat menambah `listen 127.0.0.1:9443`.
  Sebelumnya 443 dipegang nginx (http) DAN blok `stream ssl_preread` -> nginx gagal start
  (`bind() to 0.0.0.0:443 failed (98)`) saat reload/restart. Terverifikasi live: skenario
  regresi (listen 443 ada) kini lolos, nginx tetap active.
- `setup/tlsmux.sh`: kini self-contained — tulis `mytunnel-tlsmux.py`, bikin systemd unit
  `mytunnel-tlsmux.service`, install stunnel4 (apt), tulis `/etc/stunnel/stunnel.conf`
  (`accept 127.0.0.1:4443 -> 127.0.0.1:1443`), bikin `stunnel.pem` (cert LE, fallback
  self-signed), bikin unit `mytunnel-stunnel.service`, matikan SysV `stunnel4`.
  Sebelumnya file ini hanya menulis python + chmod; tidak ada unit/conf.

### Changed
- `install.sh`: `setup/tlsmux.sh` kini DIPANGGIL di driver sebagai `[9b/13]` (setelah nginx).
  Sebelumnya ter-embed tapi tidak pernah dieksekusi -> stunnel tak terpasang, prasyarat
  `configure-final-443.sh` tidak terpenuhi.
- Label output create VLESS disederhanakan jadi 5 (sesuai transport yang tersisa):
  `VLESS WS TLS`, `VLESS WS NO TLS`, `VLESS GRPC`, `VLESS Upgrade TLS`, `VLESS Upgrade NO TLS`.
  Baris label XHTTP yang tersisa (dead, tanpa link pasangannya) dihapus.

### Verified (live, VPS <VPS-IP> / <DOMAIN>)
- stunnel dihapus (apt remove) -> `tlsmux.sh` memasangnya kembali; unit tlsmux+stunnel active,
  listen 127.0.0.1:1443 dan 127.0.0.1:4443.
- tlsmux routing: banner SSH -> sshd (`SSH-2.0-OpenSSH_8.9p1`), HTTP -> nginx 8080 (204).
- Regresi listen 443: `configure-final-443.sh` menghapus 443, `nginx -t` lulus, nginx active.
- Idempoten: run kedua -> "sistem sudah memakai konfigurasi final — tidak ada yang diubah".
- Transport: WS 443, gRPC 443 pass (exit IP <VPS-IP>); ALPN h2 -> 9443; no-ALPN -> stunnel 4443.

## v1.3.0 — 2026-10-08 — Hapus XHTTP (tidak kompatibel)
### Removed
- XHTTP transport dihapus total dari stack (9 inbounds: ws/grpc/httpupgrade, sebelumnya 12).
- Inbound `vmess-xh`/`vless-xh`/`trojan-xh` (port 10031-10033) dihapus dari config Xray.
- nginx `location /xvmess`, `/xvless`, `/xtrojan` dihapus dari mytunnel-locations.inc.
- Link generator: 2 baris `type=xhttp` per akun vless dihapus; menu info `path xhttp` dihapus.
- Doctor check: ambang "PARSIAL" 4 -> 3 transports.
- Fungsi `_proto_xhttp_path()` dihapus.

### Why
Xray server (26.3.27) memakai `xhttp` dengan path dinamis UUID (`/<uuid>?x_padding=`),
sementara config memakai path statis `/xvmess`. Hasil uji live: handshake selalu 404
dari Xray (nginx routing sudah benar, terbukti via debug log `test location`).
Tidak memperbaiki tanpa menyelaraskan versi klien/server, jadi XHTTP dihapus.

### Verified (live, VPS <VPS-IP> / <DOMAIN>)
- WS 443, WS 8443, gRPC 443, HTTPUpgrade 443: exit IP <VPS-IP> (PASS)
- ALPN `h2`/`http/1.1` -> nginx 9443; tanpa ALPN -> stunnel 4443 (PASS)
- `bash -n` exit 0, shellcheck -S error exit 0, test-mode install PASS

## v1.2.0 — 2026-10-08 — Final 443 stream + traffic fix
### Added
- `configure-final-443.sh` as a separate, idempotent final-443 migration.
- nginx `stream ssl_preread`: ALPN `h2`/`http/1.1` to local `9443`; legacy fallback to stunnel `127.0.0.1:4443`.
- nginx `worker_connections 4096` and `worker_rlimit_nofile 65535`.
- Persistent conntrack tuning: `nf_conntrack_max=65536`, `nf_conntrack_tcp_timeout_established=7200`.
- Timestamped backups, `--dry-run`, `--rollback`, automatic rollback on failed `nginx -t`.

### Fixed
- Traffic iface auto-detect (`_traffic_iface`, `ip route` default) — replaces hardcoded `<iface>` that broke on `eth0`/`<iface>`/`ens18` VPS.
- WIB day bucket single source of truth (`_traffic_day_idx`) — `get_traffic_day`, `get_traffic_rx_tx`, and fallback now read the same `day[]` index (previously inconsistent `-1` vs `-2`).
- `get_traffic_*` use `vnstat --json` + `jq` (robust field mapping vs `--oneline | awk -F';'`); `jq` guard added to fallback.
- `curl -4` on all Telegram API calls (avoids IPv6 failure path).
- Bot long-polling: persist `OFFSET=$((update_id+1))` per update — prevents reprocessing the same message.

### Note
- Traffic helpers verify: `bash -n` OK, shellcheck 0 error, 0 hardcoded iface, day-index unit tests 4/4 PASS.
- Full 443 stream path (nginx `ssl_preread`/ALPN split) still needs LIVE per-transport testing on a real VPS before relying on it in production.

## v1.1.0 — 2026-10-02 — Review Akhir BAGIAN A-C
### Added
- Audit kode: shellcheck 168 warnings → 0, eval 4 → 0, backtick 0
- Audit keamanan: chmod 600 untuk db/bot.conf/private key/backup, 664 → 0, Squid 127.0.0.1 deny all, bot admin-only mask 6 char
- Logrotate: /var/log/mytunnel.log + /var/log/xray/*.log + nginx daily rotate 7/14
- BAGIAN C: menu doctor (db vs Xray vs system), uninstall.sh bersih, VERSION/CHANGELOG, versi dinamis di menu

### Fixed
- build_tahap6.sh embed delimiter menempel → 6 setup files hilang (fixed echo "" before __EMBED_EOF__)
- server.csr/ca.srl 664 → 644, nginx-sim.log/sshd-sim.log 664 → 644
- xray.service.sim Restart=always RestartSec=3 (sebelum hanya on-failure)
- Idempotency: ports.conf preserve guard, keep clients Xray, cron dedup

### Security
- Flock semua DB write, backup .bak-TS + validasi xray -test/nginx -t + rollback
- Token mask, never log password/UUID

## v1.0.0 — 2026-10-01 — TAHAP 1-6+8 lengkap
- TAHAP 1: kerangka 60 kolom, lib/colors/helpers/sysinfo, menu/main
- TAHAP 2: domain/firewall/cert/xray(9 inbounds)/nginx(http2+grpc)
- TAHAP 3: SSH dropbear/sshws/autoexpire/limitip
- TAHAP 4: VMess/VLESS/Trojan proto_helpers gen_links
- TAHAP 5: 11 features (bandwidth/reboot/speedtest/services/backup/domain/banner/security/autoupdate)
- TAHAP 6: bot+warp+routing+slowdns (optional, admin-only, keep_outbounds preserve)
- TAHAP 8: SSH extra (Squid/UDPGW/OHP/OpenVPN/SlowDNS/UDP-Custom) exclusive 80/443
__EMBED_EOF__
chmod 644 "$ETC/CHANGELOG.md"
# VERSION di /etc/mytunnel dipakai manifest backup; jangan hardcode versi lama
printf '%s\n' "${_mt_version:-unknown}" > "$ETC/VERSION"
chmod 644 "$ETC/VERSION"
cat > "$ETC/menu/doctor.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel menu/doctor.sh - cek konsistensi db vs Xray vs system (BAGIAN C-2)
# shellcheck disable=SC1091,SC1090
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
XRAY_CFG="${BASE}/usr/local/etc/xray/config.json"
[ -z "$BASE" ] && XRAY_CFG="/usr/local/etc/xray/config.json"
DB_SSH="$ETC/db/ssh.txt"
for f in "$ETC/lib/colors.sh" "$ETC/lib/helpers.sh"; do [ -f "$f" ] && . "$f" 2>/dev/null || true; done

pause2() { [ -n "$MYTUNNEL_PREFIX" ] && return 0; [ ! -t 0 ] && return 0; echo ""; read -rp " Tekan Enter..." _ 2>/dev/null || true; }
need_confirm() {
  local p="${1:-Lanjut? [y/N]: }"
  [ -n "$MYTUNNEL_PREFIX" ] && return 0
  [ ! -t 0 ] && return 1
  local a; echo -ne "$p "; read -r a 2>/dev/null || return 1
  case "$a" in y|Y|yes|YES) return 0;; *) return 1;; esac
}

draw() { printf "${BLUE}%-60s${RESET}\n" "$(printf '─%.0s' $(seq 1 60))"; }

header() {
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  center_in_box "DOCTOR — Cek Konsistensi Data"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
}

check_ssh() {
  echo -e "${CYAN}[SSH] db vs system user${RESET}"
  if [ ! -f "$DB_SSH" ] || [ ! -s "$DB_SSH" ]; then echo -e "  ${DIM}(db ssh kosong)${RESET}"; return; fi
  local miss_sys=0 miss_db=0 expired=0 total=0
  while IFS='|' read -r user _pass exp _limit_ip _status _rest; do  # SC2034: only user+exp needed for doctor
    [ -z "$user" ] && continue
    total=$((total+1))
    if ! id "$user" >/dev/null 2>&1; then
      if [ -z "$BASE" ]; then echo -e "  ${YELLOW}⚠ $user ada di db tapi user sistem HILANG${RESET} (exp $exp)"; miss_sys=$((miss_sys+1)); fi
    else
      # also check locked/expired
      local sec_exp sec_now
      sec_exp=$(date -d "$exp 23:59:59" +%s 2>/dev/null || date -d "$exp" +%s 2>/dev/null || echo 9999999999)
      sec_now=$(date +%s 2>/dev/null || echo 0)
      if [ "$sec_exp" -lt "$sec_now" ] 2>/dev/null; then echo -e "  ${YELLOW}⚠ $user kadaluarsa $exp (masih di db+system)${RESET}"; expired=$((expired+1)); fi
    fi
  done < "$DB_SSH"
  # reverse: system users that look like mytunnel but not in db (uid >=1000, not in _SYS_DENY, home /nonexistent or shell /bin/false)
  if [ -z "$BASE" ]; then
    while IFS=: read -r u _ uid _ _ _ sh; do
      [ "$uid" -lt 1000 ] 2>/dev/null && continue
      [ "$uid" -gt 60000 ] 2>/dev/null && continue
      case "$u" in root|hermes|nobody|www-data) continue;; esac
      if ! grep -q "^${u}|" "$DB_SSH" 2>/dev/null; then
        # only report if shell is /bin/false or /usr/sbin/nologin (mytunnel style)
        case "$sh" in */false|*/nologin) echo -e "  ${YELLOW}⚠ $u ada di sistem tapi TIDAK di db${RESET} (orphan)"; miss_db=$((miss_db+1));; esac
      fi
    done < /etc/passwd
  fi
  if [ "$miss_sys" -eq 0 ] && [ "$miss_db" -eq 0 ] && [ "$expired" -eq 0 ]; then echo -e "  ${GREEN}✓ SSH konsisten ($total akun)${RESET}"; else echo -e "  ${DIM}Ringkasan: $total akun, hilang-sistem:$miss_sys orphan-sistem:$miss_db kadaluarsa:$expired${RESET}"; fi
}

check_proto() {
  local proto="$1"
  local db="$ETC/db/${proto}.txt"
  echo -e "${CYAN}[$proto] db vs Xray config${RESET}"
  if [ ! -f "$db" ] || [ ! -s "$db" ]; then echo -e "  ${DIM}(db $proto kosong)${RESET}"; return; fi
  if [ ! -f "$XRAY_CFG" ]; then echo -e "  ${YELLOW}Xray config tidak ada: $XRAY_CFG${RESET}"; return; fi
  if ! command -v jq >/dev/null 2>&1; then echo -e "  ${YELLOW}jq tidak ada, skip cek Xray${RESET}"; return; fi
  local miss_xray=0 total=0
  while IFS='|' read -r user _uuid exp _rest; do  # SC2034: only user needed
    [ -z "$user" ] && continue
    total=$((total+1))
    # email di Xray berformat "<user>-<proto>@tunnel", bukan "<user>" saja.
    cnt=$(jq --arg email "$user-" --arg prefix "$proto" '[.inbounds[] | select(.tag | startswith($prefix)) | .settings.clients[]? | select(.email | startswith($email))] | length' "$XRAY_CFG" 2>/dev/null || echo 0)
    if [ "$cnt" -eq 0 ]; then
      echo -e "  ${YELLOW}⚠ $user ada di db tapi HILANG di Xray${RESET} (exp $exp)"; miss_xray=$((miss_xray+1))
    elif [ "$cnt" -lt 3 ] 2>/dev/null; then
      echo -e "  ${YELLOW}⚠ $user ada di db tapi PARSIAL di Xray ($cnt/3 transports)${RESET} (exp $exp)"; miss_xray=$((miss_xray+1))
    fi
  done < "$db"
  # reverse: Xray clients not in db
  local orphans
  # buang akhiran "-<proto>@tunnel" supaya bisa dibandingkan dengan kolom user di db
  orphans=$(jq -r --arg prefix "$proto" '.inbounds[] | select(.tag | startswith($prefix)) | .settings.clients[]?.email // empty' "$XRAY_CFG" 2>/dev/null | sed -E 's/-[a-z]+@[^@]*$//' | sort -u)
  local orphan_cnt=0
  for email in $orphans; do
    [ -z "$email" ] && continue
    if ! grep -q "^${email}|" "$db" 2>/dev/null; then
      # only count if this email belongs to this proto's tag (avoid cross-proto false positive)
      # check tag membership: if proto==vmess, tag vmess-*, etc. But simplified: report all
      echo -e "  ${YELLOW}⚠ $email ada di Xray tapi TIDAK di db $proto${RESET}"; orphan_cnt=$((orphan_cnt+1))
    fi
  done
  if [ "$miss_xray" -eq 0 ] && [ "$orphan_cnt" -eq 0 ]; then echo -e "  ${GREEN}✓ $proto konsisten ($total akun)${RESET}"; else echo -e "  ${DIM}Ringkasan $proto: $total akun, hilang-xray:$miss_xray orphan-xray:$orphan_cnt${RESET}"; fi
}

fix_menu() {
  # skip interactive fix when non-TTY or test mode (MYTUNNEL_PREFIX)
  if [ -n "$MYTUNNEL_PREFIX" ] || [ ! -t 0 ]; then return 0; fi
  echo ""
  echo -e "${BLUE}┌──────────────────────────────────────────────────────────┐${RESET}"
  _menu_row "Perbaikan (pilih angka, kosongkan lewati)"
  _menu_row "1) Hapus akun kadaluarsa dari db+Xray+system"
  echo -e "${BLUE}│${RESET} 2) Hapus orphan Xray (ada di Xray tapi tidak di db)${BLUE}│${RESET}"
  _menu_row "3) Buat ulang user sistem yang hilang (dari db)"
  _menu_row "4) Kembali"
  echo -e "${BLUE}└──────────────────────────────────────────────────────────┘${RESET}"
  local c; read -rp " Pilih [1-4]: " c 2>/dev/null || c=4
  case "$c" in
    1)
      if need_confirm " Hapus semua kadaluarsa? [y/N]: "; then
        echo -e "${DIM}Menjalankan autoexpire...${RESET}"
        [ -x "$ETC/cron/autoexpire.sh" ] && bash "$ETC/cron/autoexpire.sh" 2>&1 | head -n 50 || true
        [ -x "$ETC/cron/autoexpire_xray.sh" ] && bash "$ETC/cron/autoexpire_xray.sh" 2>&1 | head -n 50 || true
        echo -e "${GREEN}Selesai.${RESET}"
      else echo "Batal."; fi
      ;;
    2)
      if need_confirm " Hapus orphan Xray (butuh jq)? [y/N]: "; then
        for proto in vmess vless trojan; do
          local db="$ETC/db/${proto}.txt"
          [ -f "$XRAY_CFG" ] || continue
          for email in $(jq -r --arg prefix "$proto" '.inbounds[] | select(.tag | startswith($prefix)) | .settings.clients[]?.email // empty' "$XRAY_CFG" 2>/dev/null | sort -u); do
            if ! grep -q "^${email}|" "$db" 2>/dev/null && ! grep -q "^${email}|" "$ETC/db/"*.txt 2>/dev/null; then
              echo -e "  hapus orphan $email ..."
              # use xray_helpers if available
              if [ -f "$ETC/lib/xray_helpers.sh" ]; then
                # shellcheck disable=SC1090
                . "$ETC/lib/xray_helpers.sh" 2>/dev/null || true
                if declare -f xray_del_client >/dev/null 2>&1; then xray_del_client "$proto" "$email" 2>&1 | head -n 5 || true; fi
              fi
            fi
          done
        done
        echo -e "${GREEN}Selesai.${RESET}"
      else echo "Batal."; fi
      ;;
    3)
      echo -e "${YELLOW}Buat ulang user sistem: jalankan manual 'useradd' dari db ssh.txt (butuh root, cek db dulu)${RESET}"
      ;;
    *) ;;
  esac
}

main() {
  header
  echo ""
  check_ssh; echo ""
  for p in vmess vless trojan; do check_proto "$p"; echo ""; done
  # also quick service check
  echo -e "${CYAN}[Service]${RESET}"
  for s in xray nginx dropbear fail2ban mytunnel-sshws squid mytunnel-udpgw mytunnel-ohp-ssh mytunnel-openvpn-tcp mytunnel-slowdns udp-custom mytunnel-bot; do
    if [ -n "$BASE" ]; then
      [ -f "$BASE/etc/systemd/system/${s}.service.sim" ] && echo -e "  $s: ${GREEN}sim ON${RESET}" || echo -e "  $s: ${DIM}sim OFF${RESET}"
    else
      if systemctl is-active "$s" >/dev/null 2>&1; then echo -e "  $s: ${GREEN}ON${RESET}"; else echo -e "  $s: ${DIM}OFF${RESET}"; fi
    fi
  done | head -n 30
  echo ""
  draw
  fix_menu
  pause2
}

main "$@"

__EMBED_EOF__
chmod 755 "$ETC/menu/doctor.sh"
cat > "$ETC/uninstall.sh" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel uninstall.sh
# shellcheck disable=SC2034,SC2144
# Hapus layanan, cron, config, kembalikan resolver/sshd/UFW seperti semula
# Konfirmasi + opsi backup dulu. Idempotent, aman diulang.
set -e
# Palet truecolor (sama dengan lib/colors.sh). $'...' wajib: dengan '...' isinya
# backslash LITERAL sehingga warna tidak aktif dan teks "\033[..m" ikut tercetak.
BORDER=$'\033[38;2;64;196;255m'; BRAND=$'\033[38;2;255;128;171m'
LABEL=$'\033[38;2;0;229;255m'; VALUE=$'\033[38;2;178;255;89m'
RED=$'\033[38;2;255;82;82m'; RESET=$'\033[0m'; BOLD=$'\033[1m'; DIM=$'\033[2m'
BLUE="$BORDER"; CYAN="$LABEL"; GREEN="$VALUE"; YELLOW="$RED"; WHITE="$VALUE"; GREY="$LABEL"; MAGENTA="$BRAND"
BASE="${MYTUNNEL_PREFIX:-}"
ETC="${BASE}/etc/mytunnel"
LOG="${BASE}/var/log/mytunnel.log"
REAL_BACKUP_DIR="${BASE}/root/backup"
[ -z "$BASE" ] && REAL_BACKUP_DIR="/root/backup"

# Allow non-root when MYTUNNEL_PREFIX set (test mode)
if [[ "$EUID" -ne 0 && -z "$MYTUNNEL_PREFIX" ]]; then echo -e "${RED}Jalankan sebagai root${RESET}"; exit 1; fi

confirm() {
  local p="${1:-Lanjut? [y/N]: }"
  [ -n "$MYTUNNEL_PREFIX" ] && return 0
  [ ! -t 0 ] && return 1
  local a; echo -ne "$p "; read -r a 2>/dev/null || return 1
  case "$a" in y|Y|yes|YES) return 0;; *) return 1;; esac
}

echo -e "${RED}╔══════════════════════════════════════════════════════════╗${RESET}"
echo -e "${RED}║${RESET} ${BOLD}UNINSTALL MYTUNNEL — HAPUS SEMUA${RESET}                     ${RED}║${RESET}"
echo -e "${RED}╚══════════════════════════════════════════════════════════╝${RESET}"
echo -e "${YELLOW}Akan menghapus:${RESET}"
echo "  - Service systemd: xray, nginx, dropbear, mytunnel-sshws, squid, udpgw, ohp, openvpn, slowdns, udp-custom, bot"
echo "  - Cron /etc/cron.d/mytunnel + /etc/cron.d/mytunnel-trial"
echo "  - Config /etc/mytunnel + /usr/local/etc/xray + nginx conf + /root/backup (opsional)"
echo "  - User mytunnel SISA (tanya dulu)"
echo ""
if [ -n "$BASE" ]; then echo -e "${CYAN}[TEST MODE] Prefix $BASE — tidak menyentuh host${RESET}"; fi

# Step 1: backup dulu?
echo ""
if confirm " Buat backup dulu sebelum hapus? [Y/n]: "; then
  # default Y if empty
  ans=""; 
  # re-ask with default Y
  if [ -z "$MYTUNNEL_PREFIX" ] && [ -t 0 ]; then
    echo -ne " Buat backup? [Y/n]: "; read -r ans 2>/dev/null || ans="y"
    [ -z "$ans" ] && ans="y"
  else
    ans="y"
  fi
  case "$ans" in y|Y|yes|YES|"")
    echo -e "${CYAN}Membuat backup...${RESET}"
    mkdir -p "$REAL_BACKUP_DIR" 2>/dev/null || true
    ts=$(date +%Y%m%d-%H%M%S 2>/dev/null)
    arch="$REAL_BACKUP_DIR/mytunnel-pre-uninstall-$ts.tar.gz"
    if [ -n "$BASE" ]; then
      tar -czf "$arch" -C "$BASE" etc/mytunnel 2>/dev/null || true
    else
      tar -czf "$arch" -C / etc/mytunnel usr/local/etc/xray/config.json 2>/dev/null || true
    fi
    if [ -f "$arch" ]; then chmod 600 "$arch" 2>/dev/null || true; echo -e "${GREEN}Backup: $arch${RESET}"; else echo -e "${YELLOW}Backup gagal, lanjut${RESET}"; fi
    ;;
  esac
fi

echo ""
echo -e "${RED}PERINGATAN: Semua akun (SSH/VMess/VLESS/Trojan) akan HILANG.${RESET}"
echo -ne " Ketik ${BOLD}hapus${RESET} untuk konfirmasi: "
typed=""
if [ -n "$MYTUNNEL_PREFIX" ]; then typed="hapus"; echo "hapus (auto test)"; else read -r typed 2>/dev/null || typed=""; fi
if [ "$typed" != "hapus" ]; then echo "Batal."; exit 0; fi

echo -e "\n${CYAN}[1/7] Stop & disable service...${RESET}"
services="xray nginx dropbear mytunnel-sshws squid mytunnel-udpgw mytunnel-ohp-ssh mytunnel-ohp-ovpn mytunnel-openvpn-tcp mytunnel-openvpn-udp mytunnel-openvpn-ssl slowdns mytunnel-udp-custom mytunnel-bot"
for s in $services; do
  if [ -n "$BASE" ]; then
    rm -f "$BASE/etc/systemd/system/${s}.service.sim" "$BASE/etc/systemd/system/${s}.service" 2>/dev/null || true
    rm -f "$BASE/var/log/${s}.sim.log" 2>/dev/null || true
  else
    systemctl stop "$s" 2>/dev/null || true
    systemctl disable "$s" 2>/dev/null || true
    rm -f "/etc/systemd/system/${s}.service" "/lib/systemd/system/${s}.service" 2>/dev/null || true
  fi
  echo "  stop $s"
done
if [ -z "$BASE" ]; then systemctl daemon-reload 2>/dev/null || true; fi

echo -e "${CYAN}[2/7] Hapus cron...${RESET}"
for cron in mytunnel mytunnel-trial mytunnel-reboot; do
  if [ -n "$BASE" ]; then rm -f "$BASE/etc/cron.d/$cron" 2>/dev/null || true; else rm -f "/etc/cron.d/$cron" 2>/dev/null || true; fi
  echo "  rm cron $cron"
done
# also remove acme reload line from crontab if present
if [ -z "$BASE" ] && command -v crontab >/dev/null 2>&1; then
  (crontab -l 2>/dev/null | grep -v "mytunnel.*reload" | crontab - 2>/dev/null) || true
fi
if [ -z "$BASE" ]; then systemctl restart cron 2>/dev/null || service cron restart 2>/dev/null || true; fi

echo -e "${CYAN}[3/7] Kembalikan resolver (systemd-resolved) jika diubah SlowDNS...${RESET}"
if [ -n "$BASE" ]; then
  # test mode: restore from .bak if exists
  if ls "$BASE/etc/systemd/resolved.conf.bak-"* 2>/dev/null | head -1 >/dev/null 2>&1; then
    latest=$(ls -t "$BASE/etc/systemd/resolved.conf.bak-"* 2>/dev/null | head -1)
    cp -a "$latest" "$BASE/etc/systemd/resolved.conf" 2>/dev/null || true
    echo "  restore $latest -> resolved.conf"
  fi
  rm -f "$BASE/etc/iptables/rules.v4.slowdns" "$BASE/var/log/slowdns-redirect.sim" 2>/dev/null || true
else
  # real: check if slowdns left iptables rule
  iptables-save 2>/dev/null | grep -q "5300" && {
    iptables -t nat -D PREROUTING -p udp --dport 53 -j REDIRECT --to-port 5300 2>/dev/null || true
    iptables -t nat -D OUTPUT -p udp --dport 53 -j REDIRECT --to-port 5300 2>/dev/null || true
    netfilter-persistent save 2>/dev/null || iptables-save > /etc/iptables/rules.v4 2>/dev/null || true
    echo "  hapus iptables REDIRECT 53->5300"
  } || true
  # restore resolved.conf
  if ls /etc/systemd/resolved.conf.bak-* 2>/dev/null | head -1 >/dev/null 2>&1; then
    latest=$(ls -t /etc/systemd/resolved.conf.bak-* 2>/dev/null | head -1)
    cp -a "$latest" /etc/systemd/resolved.conf 2>/dev/null || true
    systemctl restart systemd-resolved 2>/dev/null || true
    echo "  restore $latest"
  elif grep -q "DNSStubListener=no" /etc/systemd/resolved.conf 2>/dev/null; then
    sed -i 's/^DNSStubListener=no/DNSStubListener=yes/' /etc/systemd/resolved.conf 2>/dev/null || true
    systemctl restart systemd-resolved 2>/dev/null || true
    echo "  DNSStubListener -> yes"
  fi
fi

echo -e "${CYAN}[4/7] Kembalikan sshd_config jika diubah OpenSSH 444...${RESET}"
if [ -n "$BASE" ]; then
  if ls "$BASE/etc/ssh/sshd_config.bak-"* 2>/dev/null | head -1 >/dev/null 2>&1; then
    latest=$(ls -t "$BASE/etc/ssh/sshd_config.bak-"* 2>/dev/null | head -1)
    cp -a "$latest" "$BASE/etc/ssh/sshd_config" 2>/dev/null || true
    echo "  restore $latest"
  fi
else
  if ls /etc/ssh/sshd_config.bak-* 2>/dev/null | head -1 >/dev/null 2>&1; then
    latest=$(ls -t /etc/ssh/sshd_config.bak-* 2>/dev/null | head -1)
    cp -a "$latest" /etc/ssh/sshd_config 2>/dev/null || true
    sshd -t 2>/dev/null && systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null || true
    echo "  restore $latest + restart ssh"
  fi
  # also remove Port 444 if no backup and we added it
  if grep -q "^Port 444" /etc/ssh/sshd_config 2>/dev/null && ! grep -q "^Port 444" /etc/ssh/sshd_config.bak-* 2>/dev/null; then
    sed -i '/^Port 444/d' /etc/ssh/sshd_config 2>/dev/null || true
    sshd -t 2>/dev/null && systemctl restart ssh 2>/dev/null || true
    echo "  hapus Port 444"
  fi
fi

echo -e "${CYAN}[5/7] Hapus UFW rules mytunnel (tanya)...${RESET}"
if [ -z "$BASE" ] && command -v ufw >/dev/null 2>&1; then
  echo "  UFW status sekarang:"
  ufw status numbered 2>/dev/null | head -n 30 || true
  if confirm " Hapus UFW allow mytunnel (80,443,444,90 dll)? [y/N]: "; then
    for p in 80 443 8443 8080 2082 2083 8880 81 90 444 9080 9088 3128 7100 1194 442 25000 53 5300; do
      ufw delete allow "$p/tcp" 2>/dev/null || true
      ufw delete allow "$p/udp" 2>/dev/null || true
      ufw delete allow "$p" 2>/dev/null || true
    done
    echo "  UFW rules mytunnel dihapus (22 tetap allow)"
  else
    echo "  UFW dibiarkan"
  fi
else
  [ -n "$BASE" ] && rm -f "$BASE/var/log/ufw-sim.log" 2>/dev/null || true
  echo "  (test mode / ufw tidak ada, skip)"
fi

echo -e "${CYAN}[6/7] Hapus file & binary...${RESET}"
# Remove mytunnel configs (keep backup dir)
if [ -n "$BASE" ]; then
  rm -rf "$BASE/etc/mytunnel" 2>/dev/null || true
  rm -rf "$BASE/usr/local/etc/xray" 2>/dev/null || true
  rm -f "$BASE/etc/nginx/conf.d/mytunnel.conf" 2>/dev/null || true
  rm -f "$BASE/etc/nginx/nginx.conf.bak-"* 2>/dev/null || true
  rm -rf "$BASE/etc/openvpn" 2>/dev/null || true
  rm -rf "$BASE/var/www/html/myvpn-config.zip" 2>/dev/null || true
  rm -f "$BASE/usr/local/bin/menu" "$BASE/usr/local/bin/mytunnel-doctor" 2>/dev/null || true
  rm -f "$BASE/var/log/mytunnel.log" 2>/dev/null || true
  echo "  hapus PFX etc/mytunnel + xray + openvpn + nginx conf"
else
  rm -rf /etc/mytunnel 2>/dev/null || true
  rm -f /usr/local/bin/menu /usr/local/bin/mytunnel-doctor 2>/dev/null || true
  # --- login-report (tool mandiri) ---
  if [ -f /opt/login-report/uninstall.sh ]; then
    echo "  hapus login-report via uninstall.sh miliknya"
    bash /opt/login-report/uninstall.sh --yes 2>/dev/null || true
  else
    systemctl stop    login-report.timer  2>/dev/null || true
    systemctl disable login-report.timer  2>/dev/null || true
    systemctl stop    login-report.service 2>/dev/null || true
    rm -f /etc/systemd/system/login-report.timer /etc/systemd/system/login-report.service 2>/dev/null || true
    systemctl daemon-reload 2>/dev/null || true
    rm -rf /opt/login-report /etc/login-report 2>/dev/null || true
    rm -f /usr/local/bin/lreport /var/log/login-report.log 2>/dev/null || true
  fi
  echo "  hapus login-report (unit, /opt, /etc, log)"
  rm -f /etc/nginx/conf.d/mytunnel.conf 2>/dev/null || true
  # restore nginx default if we backed up
  if ls /etc/nginx/conf.d/mytunnel.conf.bak-* >/dev/null 2>&1; then
    latest=$(ls -t /etc/nginx/conf.d/mytunnel.conf.bak-* 2>/dev/null | head -1)
    cp -a "$latest" /etc/nginx/conf.d/mytunnel.conf 2>/dev/null || true
    nginx -t 2>/dev/null && systemctl reload nginx 2>/dev/null || true
  fi
  rm -rf /etc/openvpn 2>/dev/null || true
  rm -f /var/www/html/myvpn-config.zip 2>/dev/null || true
  rm -f /etc/logrotate.d/mytunnel 2>/dev/null || true
  rm -f /etc/sysctl.d/99-mytunnel-bbr.conf 2>/dev/null || true
  sysctl --system 2>/dev/null | head -n 5 || true
  echo "  hapus /etc/mytunnel + /usr/local/etc/xray (binary xray dibiarkan, hapus manual jika perlu)"
  echo "  hapus nginx conf, openvpn, logrotate, BBR"
fi

echo -e "${CYAN}[7/7] User sistem mytunnel...${RESET}"
if [ -z "$BASE" ]; then
  # List users that are likely mytunnel (shell /bin/false, uid >=1000)
  orphans=""
  while IFS=: read -r u _ uid _ _ _ sh; do
    [ "$uid" -lt 1000 ] 2>/dev/null && continue
    case "$u" in root|hermes|nobody) continue;; esac
    case "$sh" in */false|*/nologin) orphans="$orphans $u";; esac
  done < /etc/passwd
  if [ -n "$orphans" ]; then
    echo "  Kandidat user mytunnel: $orphans"
    if confirm " Hapus semua user di atas? [y/N]: "; then
      for u in $orphans; do userdel -r "$u" 2>/dev/null || userdel "$u" 2>/dev/null || true; echo "  hapus $u"; done
    else echo "  dibiarkan"; fi
  else echo "  tidak ada kandidat user"; fi
else
  echo "  [TEST MODE] skip hapus user sistem"
fi

echo ""
echo -e "${GREEN}══════════════════════════════════════════════════${RESET}"
echo -e "${GREEN}  ✓ Uninstall selesai${RESET}"
echo -e "${GREEN}══════════════════════════════════════════════════${RESET}"
echo "  Backup pre-uninstall (jika dibuat): $REAL_BACKUP_DIR/mytunnel-pre-uninstall-*.tar.gz"
echo "  Log: $LOG (sudah dihapus jika ada)"
echo "  Untuk install ulang: bash install.sh"
if [ -z "$BASE" ]; then echo "  Reboot disarankan jika BBR/resolver diubah."; fi
__EMBED_EOF__
chmod 755 "$ETC/uninstall.sh"
cat > "$ETC/verify.sh" << '__EMBED_VERIFY_EOF__'
#!/bin/bash
# mytunnel verify.sh — cek kesehatan tunnel (nginx/xray/stream/gRPC/WS/SSH/cert).
#
# Dipanggil di akhir install.sh, atau manual:
#   bash verify.sh            # auto-deteksi domain & IP VPS
#   bash verify.sh --quiet    # ringkas (hanya FAIL + ringkasan)
#   DOMAIN=example.com IP=1.2.3.4 bash verify.sh
#
# Exit 0 = SEMUA LULUS, exit 1 = ada yang gagal (daftar + perintah perbaikan).
set -uo pipefail

QUIET=0
[ "${1:-}" = "--quiet" ] && QUIET=1

BORDER=$'\033[38;2;64;196;255m'; LABEL=$'\033[38;2;0;229;255m'
VALUE=$'\033[38;2;178;255;89m'; RED=$'\033[38;2;255;82;82m'; RESET=$'\033[0m'
BLUE="$BORDER"; CYAN="$LABEL"; GREEN="$VALUE"; YELLOW="$RED"
PASS=0; FAIL=0; FAILED_ITEMS=(); FIXES=()

_r() { [ "$QUIET" = "1" ] || printf '  %b\n' "$1"; }
p() { PASS=$((PASS+1)); _r "${GREEN}PASS${RESET}  $1"; }
f() { FAIL=$((FAIL+1)); FAILED_ITEMS+=("$1"); _r "${RED}FAIL${RESET}  $1"; [ -n "${2:-}" ] && FIXES+=("$1 -> $2"); }

NGINX_CONF="/etc/nginx/nginx.conf"
SITE_CONF="/etc/nginx/conf.d/mytunnel.conf"
ETC="${MYTUNNEL_PREFIX:-}/etc/mytunnel"
CERT="${ETC}/cert/fullchain.crt"

# domain & IP
DOMAIN="${DOMAIN:-$(cat "${ETC}/config/domain.txt" 2>/dev/null)}"
[ -z "$DOMAIN" ] || [ "$DOMAIN" = "-" ] && DOMAIN="$(cat /etc/mytunnel/domain.txt 2>/dev/null)"
IP="${IP:-$(curl -fsS --max-time 6 https://api.ipify.org 2>/dev/null || echo "")}"
[ -z "$IP" ] && IP="$(hostname -I 2>/dev/null | awk '{print $1}')"

printf '%b\n' "${CYAN}=== mytunnel verify ===${RESET}"
_r "domain: ${DOMAIN:-(-)}  ip: ${IP:-(-)}"
echo

# 1. nginx -t
if nginx -t >/tmp/verify-nginxt.log 2>&1; then p "nginx -t lulus"
else f "nginx -t GAGAL" "lihat /tmp/verify-nginxt.log; perbaiki config lalu: nginx -t && systemctl reload nginx"; fi

# 2. service
for svc in nginx xray; do
  if command -v systemctl >/dev/null 2>&1; then
    if systemctl is-active --quiet "$svc" 2>/dev/null; then p "$svc active"
    else f "$svc tidak active" "systemctl status $svc; systemctl restart $svc"; fi
  fi
done

# 3. map stream: urutan & target
if [ -f "$NGINX_CONF" ]; then
  # posisi relatif: ~^h2$ dan ~^h2,http/1\.1$ harus sebelum ~\bh2\b
  L_H2=$(grep -nE '^[[:space:]]*~\^h2\$' "$NGINX_CONF" | head -1 | cut -d: -f1)
  L_H2H1=$(grep -nE '^[[:space:]]*~\^h2,http/1\\\.1\$' "$NGINX_CONF" | head -1 | cut -d: -f1)
  L_H2GEN=$(grep -nE '^[[:space:]]*~\\bh2\\b' "$NGINX_CONF" | head -1 | cut -d: -f1)
  if grep -qE '^[[:space:]]*~\^h2\$[[:space:]]+127\.0\.0\.1:8444;' "$NGINX_CONF" \
     && grep -qE '^[[:space:]]*~\^h2,http/1\\\.1\$[[:space:]]+127\.0\.0\.1:8444;' "$NGINX_CONF"; then
    p "map stream: ~^h2\$ & ~^h2,http/1\\.1\$ -> 8444"
  else
    f "map stream: entri h2 -> 8444 tidak lengkap" "bash /root/configure-final-443.sh  # pasang ulang route 8444"
  fi
  if [ -n "${L_H2:-}" ] && [ -n "${L_H2H1:-}" ] && [ -n "${L_H2GEN:-}" ] \
     && [ "$L_H2" -lt "$L_H2GEN" ] && [ "$L_H2H1" -lt "$L_H2GEN" ]; then
    p "map urutan: h2/h2,http/1.1 di atas ~\\bh2\\b"
  else
    f "map urutan salah (h2 harus paling atas)" "edit $NGINX_CONF: pindahkan ~^h2\$ & ~^h2,http/1\\.1\$ ke paling atas blok map"
  fi
else
  f "$NGINX_CONF tidak ada" "jalankan install.sh"
fi

# 4. 9443 TANPA http2, 8444 ssl http2
if grep -qE 'listen[[:space:]]+127\.0\.0\.1:9443[[:space:]]+ssl([^;]*)' "$SITE_CONF" 2>/dev/null; then
  if grep -qE 'listen[[:space:]]+127\.0\.0\.1:9443[[:space:]]+ssl[^;]*http2' "$SITE_CONF" 2>/dev/null; then
    f "9443 memakai http2 (harus TANPA)" "hapus 'http2' pada baris 'listen 127.0.0.1:9443 ssl;' di $SITE_CONF"
  else
    p "9443 tanpa http2"
  fi
else
  f "listener 9443 tidak ada di $SITE_CONF" "bash /root/configure-final-443.sh"
fi
# 8444 harus TLS+http2. nginx >= 1.25.1 memakai `listen ... ssl;` + `http2 on;`
# di dalam blok, yang lama memakai `listen ... ssl http2;`. Terima keduanya.
if awk '/listen[^;]*:8444[^;]*ssl/{found=1} found && /http2[[:space:]]+on;/{h2=1} found && /^}/{if(found)exit} END{exit !(found&&h2)}' "$SITE_CONF" 2>/dev/null \
   || grep -qE 'listen[[:space:]]+127\.0\.0\.1:8444[[:space:]]+ssl[^;]*http2' "$SITE_CONF" 2>/dev/null; then
  p "8444 TLS http2"
else
  f "8444 bukan TLS http2 di $SITE_CONF" "bash /root/configure-final-443.sh  # tambah server 8444"
fi

# 5. listener 8444 & 9443 hidup
if ss -tln 2>/dev/null | awk '{print $4}' | grep -qE '(^|:)8444$'; then p "listener 8444 ada"
else f "listener 8444 tidak listen" "systemctl restart nginx; ss -tlnp | grep :8444"; fi
if ss -tln 2>/dev/null | awk '{print $4}' | grep -qE '(^|:)9443$'; then p "listener 9443 ada"
else f "listener 9443 tidak listen" "systemctl restart nginx; ss -tlnp | grep :9443"; fi

# 6. ALPN: h2 -> :443 dan h2,http/1.1 mendarat di 8444
# Uji LOKAL ke 127.0.0.1 (SNI domain) supaya tidak false-FAIL saat DNS domain
# belum/tidak mengarah ke VPS ini. Fallback ke domain bila lokal tak tersedia.
CONNECT="${DOMAIN:-$IP}"
HOST_LOCAL="127.0.0.1"
SNI="${DOMAIN:-$CONNECT}"
_alpn_probe() { # $1=host $2=alpn -> cetak nilai ALPN atau kosong
  echo | timeout 8 openssl s_client -alpn "$2" -connect "$1:443" -servername "$SNI" 2>/dev/null \
    | grep -i 'ALPN protocol' | awk -F': ' '{print $2}' | tr -d '\r'
}
if command -v openssl >/dev/null 2>&1; then
  ALPN_H2=$(_alpn_probe "$HOST_LOCAL" h2)
  WHICH="127.0.0.1"
  if [ "$ALPN_H2" != "h2" ] && [ -n "$CONNECT" ] && [ "$CONNECT" != "$HOST_LOCAL" ]; then
    # lokal gagal -> coba domain (berguna bila layanan hanya listen di IP publik)
    _d=$(_alpn_probe "$CONNECT" h2)
    [ -n "$_d" ] && { ALPN_H2="$_d"; WHICH="$CONNECT"; }
  fi
  if [ "$ALPN_H2" = "h2" ]; then p "ALPN h2 ke :443 = h2 (via $WHICH)"
  else f "ALPN h2 ke :443 = '${ALPN_H2:-none}' (harus h2)" "cek: map stream h2 -> 8444 & 8444 ssl http2"; fi
  # h2,http/1.1 mendarat di 8444: tahan koneksi (sleep|openssl), cek ss, lalu tutup.
  _found=0
  ( sleep 12 | timeout 12 openssl s_client -alpn h2,http/1.1 -connect "127.0.0.1:443" -servername "$SNI" >/dev/null 2>&1 ) &
  _pid=$!
  for _try in $(seq 1 15); do
    if ss -tn state established 2>/dev/null | awk '{print $3, $4}' | grep -qE '127\.0\.0\.1:8444'; then _found=1; break; fi
    sleep 0.6
  done
  kill "$_pid" 2>/dev/null || true
  wait "$_pid" 2>/dev/null || true
  if [ "$_found" = "1" ]; then
    p "ALPN h2,http/1.1 mendarat di 8444"
  else
    _r "${YELLOW}SKIP${RESET}  ALPN h2,http/1.1 -> 8444 (tak ada koneksi terdeteksi saat cek)"
  fi
else
  _r "${YELLOW}SKIP${RESET}  uji ALPN (openssl tidak tersedia)"
fi

# 7. WS 101 untuk /vmess /vless /trojan (HTTP/1.1) — uji LOKAL ke 127.0.0.1
_ws_probe() { # $1=host $2=path -> cetak kode HTTP
  curl -s -D - -o /dev/null --max-time 8 --http1.1 -k \
    -H 'Host: '"$SNI" -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
    -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
    "https://$1:443/$2" 2>/dev/null | tr -d '\r' | awk '/^HTTP\//{print $2; exit}'
}
if command -v curl >/dev/null 2>&1; then
  for path in vmess vless trojan; do
    code=$(_ws_probe "$HOST_LOCAL" "$path")
    if [ "$code" != "101" ] && [ -n "$CONNECT" ] && [ "$CONNECT" != "$HOST_LOCAL" ]; then
      _c=$(_ws_probe "$CONNECT" "$path"); [ -n "$_c" ] && code="$_c"
    fi
    if [ "$code" = "101" ]; then p "WS /${path} @443 = 101"
    else f "WS /${path} @443 = ${code:-none} (harus 101)" "cek listener 9443 & blok WS di $SITE_CONF"; fi
  done
else
  _r "${YELLOW}SKIP${RESET}  uji WS (curl tidak tersedia)"
fi

# 8. SSH-WS + SSH-TLS — uji LOKAL ke 127.0.0.1
if command -v curl >/dev/null 2>&1; then
  code=$(_ws_probe "$HOST_LOCAL" "ssh-ws")
  if [ "$code" != "101" ] && [ -n "$CONNECT" ] && [ "$CONNECT" != "$HOST_LOCAL" ]; then
    _c=$(_ws_probe "$CONNECT" "ssh-ws"); [ -n "$_c" ] && code="$_c"
  fi
  if [ "$code" = "101" ]; then p "SSH-WS /ssh-ws = 101"
  else f "SSH-WS /ssh-ws = ${code:-none} (harus 101)" "cek location /ssh-ws di mytunnel-locations.inc + 10004"; fi
fi
# SSH-TLS: arsitektur final-443 memakai 127.0.0.1:4443 sebagai backend default
# nginx stream :443. Di 4443 bisa stunnel langsung (arsitektur lama) atau
# mytunnel-proxystrip yang meneruskan ke stunnel 4444 (arsitektur baru).
SSH_TLS_PORT="${SSH_TLS_PORT:-4443}"
_tls_ok=0
if command -v openssl >/dev/null 2>&1; then
  _tls_banner="$(timeout 8 openssl s_client -connect "127.0.0.1:${SSH_TLS_PORT}" -quiet </dev/null 2>/dev/null | head -c 8 || true)"
  case "$_tls_banner" in
    SSH-2.0*) p "SSH-TLS :${SSH_TLS_PORT} menjawab SSH-2.0 (proxy/stunnel -> 1443 -> SSH)"; _tls_ok=1 ;;
  esac
fi
if [ "$_tls_ok" -eq 0 ] && timeout 5 bash -c "echo > /dev/tcp/127.0.0.1/${SSH_TLS_PORT}" 2>/dev/null; then
  p "SSH-TLS :${SSH_TLS_PORT} terbuka (banner tidak terbaca)"
  _tls_ok=1
fi
if [ "$_tls_ok" -eq 0 ]; then
  f "SSH-TLS :${SSH_TLS_PORT} gagal (tidak ada banner SSH-2.0)" "systemctl status mytunnel-stunnel mytunnel-proxystrip; journalctl -u mytunnel-stunnel -n 20; cek map default di nginx.conf -> 4443"
fi
if timeout 5 bash -c "echo > /dev/tcp/127.0.0.1/22" 2>/dev/null; then p "SSH :22 terbuka"
else _r "${YELLOW}SKIP${RESET}  SSH :22 (open-ssh mungkin di port lain)"; fi

# 9. sertifikat valid (tanggal expired)
if [ -f "$CERT" ] && command -v openssl >/dev/null 2>&1; then
  END=$(openssl x509 -enddate -noout -in "$CERT" 2>/dev/null | cut -d= -f2)
  if [ -n "$END" ]; then
    END_EPOCH=$(date -d "$END" +%s 2>/dev/null || echo 0)
    NOW=$(date +%s)
    DAYS=$(( (END_EPOCH - NOW) / 86400 ))
    if [ "$END_EPOCH" -gt "$NOW" ]; then p "sertifikat valid (expired: $END, ${DAYS} hari lagi)"
    else f "sertifikat EXPIRED ($END)" "bash /etc/mytunnel/setup/cert.sh  # atau renew acme.sh"; fi
  else
    f "tidak bisa membaca tanggal expired cert" "openssl x509 -enddate -noout -in $CERT"
  fi
else
  _r "${YELLOW}SKIP${RESET}  sertifikat ($CERT tidak ada)"
fi

# ------------------------------------------------------------- ringkasan
echo
if [ "$FAIL" -eq 0 ]; then
  printf '%b\n' "${GREEN}SEMUA LULUS${RESET}  (${PASS} PASS, 0 FAIL)"
  exit 0
else
  printf '%b\n' "${RED}GAGAL: ${FAIL} item${RESET}  (${PASS} PASS, ${FAIL} FAIL)"
  printf '%b\n' "${YELLOW}Item gagal:${RESET}"
  for it in "${FAILED_ITEMS[@]}"; do echo "  - $it"; done
  echo -e "${YELLOW}Perintah perbaikan:${RESET}"
  for fx in "${FIXES[@]}"; do echo "  - $fx"; done
  exit 1
fi
__EMBED_VERIFY_EOF__
chmod 755 "$ETC/verify.sh"
cat > "$ETC/config/expiry.txt" << '__EMBED_EOF__'
SAMPE KIAMAT

__EMBED_EOF__
# izinkan override saat install: MYTUNNEL_EXPIRY=2099-12-31 bash install.sh
if [ -n "${MYTUNNEL_EXPIRY:-}" ]; then printf '%s\n' "$MYTUNNEL_EXPIRY" > "$ETC/config/expiry.txt"; fi
chmod 644 "$ETC/config/expiry.txt"
F443="${BASE:-/root}/configure-final-443.sh"
cat > "$F443" << '__EMBED_EOF__'
#!/bin/bash
# mytunnel-configure-final-443.sh - pasang arsitektur final 443 (nginx stream -> 9443 / stunnel 4443)
#
# Kenapa skrip ini ada:
#   install.sh lama memasang stunnel4 langsung di 0.0.0.0:443 + nginx 8443.
#   Arsitektur itu membuat gRPC TLS gagal (stunnel -> mux -> nginx
#   hanya membawa HTTP/1.1), sementara HTTP/2 tidak bisa lewat jalur tersebut.
#   Skrip ini memindahkan terminasi TLS 443 ke nginx (via stream ssl_preread),
#   memindahkan stunnel ke 127.0.0.1:4443 untuk klien legacy (SSH-TLS tanpa ALPN).
#
# Sifat:
#   - idempoten (aman dijalankan 2x, atau setelah patch manual di VPS)
#   - backup bertanggal sebelum setiap perubahan
#   - nginx -t sebelum reload; reload, bukan restart; rollback otomatis jika nginx -t gagal
#   - --dry-run  : tampilkan rencana tanpa mengubah apa pun
#   - --rollback : kembalikan dari backup terakhir
#
# tidak menyentuh Xray config, tidak mengubah install.sh, tidak push apa pun.

set -euo pipefail

STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_BASE="/root/nginx-backup"
BACKUP_DIR="${BACKUP_BASE}"
BACKUP_OFF_SUFFIX=".off"
NGINX_CONF="/etc/nginx/nginx.conf"
SITE_CONF="/etc/nginx/conf.d/mytunnel.conf"
# direktori tempat include XHTTP (xh_h2.inc) ditulis; wajib terdefinisi karena
# script memakai `set -u` (unbound variable = fatal). Sinkron ke SITE_CONF.
NGINX_CONF_DIR="/etc/nginx/conf.d"
STUNNEL_CONF="/etc/stunnel/stunnel.conf"
SYSCTL_CONF="/etc/sysctl.d/99-conntrack.conf"

WORKER_CONNECTIONS_VALUE="16384"
WORKER_RLIMIT_VALUE="65535"
CONNTRACK_MAX="65536"
CONNTRACK_TIMEOUT_ESTABLISHED="7200"
NGINX_HTTP_TLS_PORT="9443"      # nginx TLS server (WS/http1.1) — JANGAN pakai http2
NGINX_GRPC_H2_PORT="8443"       # nginx TLS server dgn http2 (legacy, tetap ada)
NGINX_GRPC_8444_PORT="8444"     # nginx TLS server gRPC-only (h2) — target ALPN h2/h2,http/1.1
STUNNEL_LEGACY_PORT="4443"
# nginx >= 1.25.1: `listen ... ssl http2` deprecated -> `listen ... ssl;` + `http2 on;`
_nginx_h2_style() {
  local v maj min
  v=$(nginx -v 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
  [ -n "$v" ] || { echo inline; return; }
  maj=${v%%.*}; v=${v#*.}; min=${v%%.*}
  if [ "${maj:-0}" -gt 1 ] || { [ "${maj:-0}" -eq 1 ] && [ "${min:-0}" -ge 25 ]; }; then echo on; else echo inline; fi
}
H2_STYLE="$(_nginx_h2_style)"
# $1=addr -> blok listen (+ http2 on bila perlu)
_h2_listen() { if [ "$H2_STYLE" = "on" ]; then printf '  listen %s ssl proxy_protocol;\n  http2 on;\n' "$1"; else printf '  listen %s ssl proxy_protocol http2;\n' "$1"; fi; }

# Direktif SSL untuk listener 8444 — DISAMAKAN PERSIS dengan blok 8443 live.
CERT_CRT="/etc/mytunnel/cert/fullchain.crt"
CERT_KEY="/etc/mytunnel/cert/private.key"
SSL_PROTOCOLS="TLSv1.2 TLSv1.3"
SSL_CIPHERS="ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305:DHE-RSA-AES128-GCM-SHA256:DHE-RSA-AES256-GCM-SHA384"
SSL_SESSION_CACHE="shared:SSL:10m"
SSL_SESSION_TIMEOUT="10m"
# server_name untuk blok 8444 baru: diambil OTOMATIS dari blok 8443 di SITE_CONF
# saat runtime (fungsi 8444), agar tidak ada domain hardcoded di repo.

DRY_RUN=0
DO_ROLLBACK=0
CHANGED=0
BACKED_UP=()

BORDER=$'\033[38;2;64;196;255m'; LABEL=$'\033[38;2;0;229;255m'
VALUE=$'\033[38;2;178;255;89m'; RED=$'\033[38;2;255;82;82m'
RESET=$'\033[0m'; DIM=$'\033[2m'
BLUE="$BORDER"; CYAN="$LABEL"; GREEN="$VALUE"; YELLOW="$RED"

say()  { echo -e "$*"; }
ok()   { echo -e "${GREEN}✓${RESET} $*"; }
warn() { echo -e "${YELLOW}!${RESET} $*"; }
die()  { echo -e "${RED}✗${RESET} $*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: bash configure-final-443.sh [--dry-run | --rollback] [--help]

  (tanpa opsi)  terapkan konfigurasi final 443
  --dry-run     tampilkan rencana perubahan, tidak mengubah apa pun
  --rollback    kembalikan file dari backup terakhir di ${BACKUP_BASE}
  --help        tampilkan bantuan ini
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --rollback) DO_ROLLBACK=1 ;;
    --help|-h) usage; exit 0 ;;
    *) die "opsi tidak dikenal: $1 (lihat --help)" ;;
  esac
  shift
done

[ "$(id -u)" -eq 0 ] || die "jalankan sebagai root (sudo -i dulu)"

# ---------------------------------------------------------------- prerequisites
check_prereq() {
  command -v nginx >/dev/null 2>&1 || die "nginx tidak terpasang"
  command -v ss >/dev/null 2>&1 || die "iproute2 (ss) tidak tersedia"

  if ! nginx -V 2>&1 | grep -q -- '--with-stream' && [ ! -f /usr/lib/nginx/modules/ngx_stream_module.so ]; then
    warn "modul nginx stream belum ada — memasang libnginx-mod-stream..."
    if command -v apt-get >/dev/null 2>&1; then
      DEBIAN_FRONTEND=noninteractive apt-get install -y libnginx-mod-stream >/dev/null 2>&1 || true
    fi
    if ! nginx -V 2>&1 | grep -q -- '--with-stream' && [ ! -f /usr/lib/nginx/modules/ngx_stream_module.so ]; then
      die "modul nginx stream tidak bisa dipasang" "Jalankan manual: apt-get install -y libnginx-mod-stream"
    fi
  fi
  ok "modul nginx stream tersedia"

  # nginx dari repo distro tidak otomatis load modul stream; pastikan
  # ngx_stream_module.so dimuat sebelum blok stream dipakai
  if ! nginx -V 2>&1 | grep -q -- '--with-stream' && [ -f /usr/lib/nginx/modules/ngx_stream_module.so ]; then
    if ! grep -qs 'ngx_stream_module\.so' /etc/nginx/nginx.conf 2>/dev/null && ! { grep -rqs 'ngx_stream_module\.so' /etc/nginx/modules-enabled/ 2>/dev/null && grep -qsE 'include[[:space:]][^;]*modules-enabled' /etc/nginx/nginx.conf 2>/dev/null; }; then
      warn "menambahkan load_module ngx_stream_module.so ke nginx.conf"
      if grep -qE '^\s*load_module' /etc/nginx/nginx.conf; then
        awk 'BEGIN{done=0} /^\s*load_module/ && !done {print "load_module modules/ngx_stream_module.so;"; done=1} {print}' \
          /etc/nginx/nginx.conf > /etc/nginx/nginx.conf.new && mv -f /etc/nginx/nginx.conf.new /etc/nginx/nginx.conf
      else
        printf 'load_module modules/ngx_stream_module.so;\n' | cat - /etc/nginx/nginx.conf > /etc/nginx/nginx.conf.new \
          && mv -f /etc/nginx/nginx.conf.new /etc/nginx/nginx.conf
      fi
      if ! nginx -t >/dev/null 2>&1; then
        die "nginx.conf rusak setelah menambah load_module" "Cek: nginx -t ; restore dari /etc/nginx/nginx.conf.bak-*"
      fi
      ok "load_module stream ditambahkan"
    fi
  fi
  [ -f "$SITE_CONF" ] || die "$SITE_CONF tidak ada (nginx belum dikonfigurasi mytunnel?)"
  [ -f "$STUNNEL_CONF" ] || die "$STUNNEL_CONF tidak ada (stunnel belum terpasang?)"

  local st_accept=""
  if grep -qE '^accept[[:space:]]*=[[:space:]]*(0\.0\.0\.0:443|127\.0\.0\.1:443)' "$STUNNEL_CONF"; then
    st_accept=443
  elif grep -qE '^accept[[:space:]]*=[[:space:]]*127\.0\.0\.1:4443' "$STUNNEL_CONF"; then
    st_accept=4443
  elif grep -qE '^accept[[:space:]]*=[[:space:]]*127\.0\.0\.1:4444' "$STUNNEL_CONF"; then
    st_accept=4444
  fi
  if [ -z "$st_accept" ]; then
    die "stunnel tidak listen di 443/4443/4444 — arsitektur tidak dikenali, hentikan (cek $STUNNEL_CONF)"
  fi
  if [ "$st_accept" = 4444 ]; then
    # arsitektur proxystrip: nginx stream -> proxystrip 4443 -> stunnel 4444.
    # 4443 WAJIB dipegang proxystrip; tanpa itu PROXY protocol mematikan TLS.
    if ! ss -tln 2>/dev/null | grep -qE '127\.0\.0\.1:4443[[:space:]]'; then
      die "stunnel di 4444 tetapi proxystrip 4443 tidak listen (cek: systemctl status mytunnel-proxystrip)"
    fi
    ok "stunnel dikenali (proxystrip 4443 -> stunnel 4444)"
  elif [ "$st_accept" = 4443 ]; then
    ok "stunnel dikenali (4443 final)"
  else
    ok "stunnel dikenali (443 lama)"
  fi

  if systemctl cat mytunnel-tlsmux.service >/dev/null 2>&1; then
    ok "mytunnel-tlsmux terdaftar"
  elif [ -x /usr/local/bin/mytunnel-tlsmux.py ]; then
    warn "unit mytunnel-tlsmux tidak terdaftar (binary ada) — jalur legacy mungkin perlu diaktifkan manual"
  else
    die "mytunnel-tlsmux tidak ada — jalur legacy 443 tidak bisa dipertahankan, hentikan"
  fi
}

# ------------------------------------------------------------------- backup/plan
backup_file() {
  local f="$1"
  [ -f "$f" ] || return 0
  if [ "$DRY_RUN" -eq 1 ]; then
    say "  ${DIM}[dry-run] backup ${f} -> ${BACKUP_DIR}/$(echo "$f" | tr '/' '_').<ts>.off${RESET}"
    return 0
  fi
  for entry in "${BACKED_UP[@]}"; do
    [ "${entry%%|*}" = "$f" ] && return 0
  done
  mkdir -p "$BACKUP_DIR"
  local dest="${BACKUP_DIR}/$(echo "$f" | tr '/' '_').$(date +%s).off"
  cp -a "$f" "$dest"
  BACKED_UP+=("$f|$dest")
  say "  ${DIM}backup ${f} -> ${dest}${RESET}"
}

plan_change() { say "  ${CYAN}ubah${RESET} $1"; }

nginx_test_or_rollback() {
  if nginx -t >/tmp/final443-nginxtest.log 2>&1; then
    ok "nginx -t lulus"
    return 0
  fi
  warn "nginx -t GAGAL — rollback otomatis"
  sed 's/^/    /' /tmp/final443-nginxtest.log || true
  for entry in "${BACKED_UP[@]}"; do
    local src="${entry%%|*}" dst="${entry##*|}"
    [ -f "$dst" ] && cp -a "$dst" "$src" && warn "dipulihkan: $src"
  done
  nginx -t >/dev/null 2>&1 && nginx -s reload >/dev/null 2>&1 || true
  rm -f /tmp/final443-nginxtest.log
  die "perubahan dibatalkan, sistem kembali ke kondisi sebelumnya"
}

# ------------------------------------------------------------------ transformasi
apply_nginx_stream() {
  if grep -qE '^[[:space:]]*stream[[:space:]]*\{' "$NGINX_CONF"; then
    ok "blok stream sudah ada di $NGINX_CONF (skip)"
    return 1
  fi
  plan_change "$NGINX_CONF: tambah blok stream (443 -> 9443 / 4443)"
  [ "$DRY_RUN" -eq 1 ] && return 0
  backup_file "$NGINX_CONF"
  cat >>"$NGINX_CONF" <<EOF

stream {
    map \$ssl_preread_alpn_protocols \$tls443_backend {
        # gRPC-only (h2). Klien gRPC (v2rayNG mode gun) menawarkan ALPN
        # "h2,http/1.1" — WAJIB ke 8444 yang murni HTTP/2 dan TANPA location WS.
        # Bila diarahkan ke 9443 (tanpa http2), HTTP/2 tak pernah terbentuk.
        ~^h2\$             127.0.0.1:${NGINX_GRPC_8444_PORT};
        ~^h2,http/1\\.1\$   127.0.0.1:${NGINX_GRPC_8444_PORT};
        # WS/http1.1 -> 9443 (tanpa http2).
        ~\\bh2\\b        127.0.0.1:${NGINX_HTTP_TLS_PORT};
        ~\\bhttp/1\\.1\\b 127.0.0.1:${NGINX_HTTP_TLS_PORT};
        default         127.0.0.1:${STUNNEL_LEGACY_PORT};
    }
    server {
        listen 443;
        ssl_preread on;
        # PROXY protocol dikirim ke backend supaya real-IP klien sampai ke
        # nginx 8444/9443 (variabel \$proxy_protocol_addr -> \$cf_ip -> header
        # X-Forwarded-For ke Xray = IP aktif benar di menu & laporan).
        # stunnel 4443 TIDAK paham PROXY: di depannya ada mytunnel-proxystrip
        # (4443 -> 4444) yang menelan baris PROXY lalu meneruskan sisanya.
        proxy_protocol on;
        proxy_pass \$tls443_backend;
        proxy_timeout 1h;
        proxy_connect_timeout 10s;
    }
}
EOF
  CHANGED=1
  return 0
}

# Perbaiki/pasang route ALPN gRPC di map stream yang SUDAH ADA (VPS lama).
# Menjamin DUA entri menuju listener gRPC-only (8444):
#   ~^h2$           -> 8444
#   ~^h2,http/1.1$  -> 8444
# Idempotent: bila keduanya sudah ada & benar, tidak menambah apa pun.
# Backup ke /root/nginx-backup/*.off (BUKAN conf.d, BUKAN *.conf).
# TIDAK memakai sed -i bersamaan dengan awk: satu mekanisme (awk -> mktemp -> mv).
apply_grpc_h2_route() {
  local up="${NGINX_GRPC_8444_PORT}"
  if ! grep -qE '^[[:space:]]*map[[:space:]]+\$ssl_preread_alpn_protocols' "$NGINX_CONF"; then
    ok "map ssl_preread tidak ada di $NGINX_CONF — dilewati (ditangani apply_nginx_stream)"
    return 1
  fi
  # Sudah benar? (kedua entri menunjuk 8444) — pakai fixed-string, hindari regex ganda.
  local have_h2=0 have_h2h1=0
  grep -qF "~^h2\$             127.0.0.1:${up};"      "$NGINX_CONF" && have_h2=1
  grep -qF "~^h2,http/1\\.1\$   127.0.0.1:${up};"      "$NGINX_CONF" && have_h2h1=1
  if [ "$have_h2" -eq 1 ] && [ "$have_h2h1" -eq 1 ]; then
    ok "map stream sudah punya route ALPN h2 & h2,http/1.1 -> ${up} (skip)"
    return 1
  fi
  plan_change "$NGINX_CONF: pasang route ALPN h2 & h2,http/1.1 -> ${up} di map stream"
  [ "$DRY_RUN" -eq 1 ] && return 0
  backup_file "$NGINX_CONF"
  local tmp; tmp=$(mktemp)
  awk -v up="$up" '
    BEGIN { h2done = 0; h1done = 0; indone = 0 }
    # buang entri lama ~^h2$ / ~^h2,http/1.1$ yang menunjuk port lain (mis. 8443),
    # supaya tidak dobel. Kita cetak ulang versi benarnya setelah header map.
    /^[[:space:]]*~\^h2\$[[:space:]]+127\.0\.0\.1:[0-9]+;/        { next }
    /^[[:space:]]*~\^h2,http\/1\\\.1\$[[:space:]]+127\.0\.0\.1:[0-9]+;/ { next }
    {
      print
      if (!indone && $0 ~ /map[[:space:]]+\$ssl_preread_alpn_protocols/) {
        print "        ~^h2$             127.0.0.1:" up ";"
        print "        ~^h2,http/1\\.1$   127.0.0.1:" up ";"
        indone = 1
      }
    }
  ' "$NGINX_CONF" > "$tmp" || { rm -f "$tmp"; warn "awk gagal, file tidak diubah"; return 1; }
  # Pastikan kedua entri benar-benar ada di hasil; kalau tidak, batalkan.
  grep -qF "~^h2\$             127.0.0.1:${up};"   "$tmp" \
    && grep -qF "~^h2,http/1\\.1\$   127.0.0.1:${up};"   "$tmp" \
    || { rm -f "$tmp"; warn "hasil awk tidak memuat kedua entri — file tidak diubah"; return 1; }
  mv -f "$tmp" "$NGINX_CONF" || { rm -f "$tmp"; warn "mv gagal, file tidak diubah"; return 1; }
  CHANGED=1
  return 0
}

# nginx >= 1.25.1 menolak/memperingatkan `listen ... ssl http2`. Config lama
# (dibuat versi installer sebelumnya) masih memakainya. Normalisasi: `listen` ->
# `ssl;` + satu `http2 on;` per server block. Blok 9443 tidak punya `http2` jadi
# tidak tersentuh, dan file yang sudah bersih tidak berubah.
normalize_http2() {
  if [ "$H2_STYLE" != "on" ]; then
    # nginx < 1.25.1: direktif `http2 on;` tidak dikenal (mis. hasil restore
    # backup dari VPS ber-nginx baru). Ubah ke gaya lama `listen ... ssl http2;`,
    # kecuali 9443 (WS sengaja tanpa http2).
    if ! grep -qE '^[[:space:]]*http2[[:space:]]+on;' "$SITE_CONF" 2>/dev/null; then
      ok "http2 gaya lama (nginx < 1.25.1) - tidak perlu normalisasi"; return 1
    fi
    plan_change "$SITE_CONF: 'http2 on;' -> 'listen ... ssl http2;' (nginx lama)"
    [ "$DRY_RUN" -eq 1 ] && return 0
    backup_file "$SITE_CONF"
    local tmp; tmp=$(mktemp)
    awk '
      /^[[:space:]]*http2[[:space:]]+on;[[:space:]]*$/ { next }
      {
        line = $0
        if (line ~ /^[[:space:]]*listen[^;]*ssl[^;]*;/ && line !~ /http2/ && line !~ /9443/) {
          sub(/;[[:space:]]*$/, " http2;", line)
        }
        print line
      }
    ' "$SITE_CONF" > "$tmp" || { rm -f "$tmp"; warn "awk gagal - file tidak diubah"; return 1; }
    grep -qE 'listen[^;]*ssl[[:space:]]+http2' "$tmp" || { rm -f "$tmp"; warn "hasil tanpa http2 inline - file tidak diubah"; return 1; }
    mv -f "$tmp" "$SITE_CONF" || { rm -f "$tmp"; warn "mv gagal - file tidak diubah"; return 1; }
    CHANGED=1
    return 0
  fi
  grep -qE 'listen[^;]*ssl[[:space:]]+http2' "$SITE_CONF" 2>/dev/null || { ok "tidak ada 'listen ... ssl http2' (skip)"; return 1; }
  plan_change "$SITE_CONF: 'listen ... ssl http2' -> 'listen ... ssl;' + 'http2 on;'"
  [ "$DRY_RUN" -eq 1 ] && return 0
  backup_file "$SITE_CONF"
  local tmp; tmp=$(mktemp)
  awk '
    {
      line = $0
      if (line ~ /^[[:space:]]*listen[^;]*ssl[[:space:]]+http2[[:space:]]*;/) {
        sub(/[[:space:]]+http2[[:space:]]*;/, ";", line)
        print line
        h2_block = 1          # blok ini butuh http2 on;
        after_listen = 1      # tunggu listen berikutnya selesai
        next
      }
      if (after_listen && line ~ /^[[:space:]]*listen[[:space:]]/) { print line; next }
      if (after_listen) {
        if (h2_block) { print "  http2 on;"; h2_block = 0 }
        after_listen = 0
      }
      print line
    }
    END { if (after_listen && h2_block) print "  http2 on;" }
  ' "$SITE_CONF" > "$tmp" || { rm -f "$tmp"; warn "awk gagal - file tidak diubah"; return 1; }
  grep -q 'http2 on;' "$tmp" || { rm -f "$tmp"; warn "hasil tanpa 'http2 on;' - file tidak diubah"; return 1; }
  mv -f "$tmp" "$SITE_CONF" || { rm -f "$tmp"; warn "mv gagal - file tidak diubah"; return 1; }
  CHANGED=1
  return 0
}

# Pasang listener gRPC-only 8444 di SITE_CONF (mytunnel.conf).
# WAJIB: tanpa location WS. Hanya grpc_pass ke 10011/10012/10013 + 404 di /.
# Idempotent: bila blok "listen 127.0.0.1:8444 ssl" sudah ada, skip.
apply_grpc_8444_listener() {
  local p="${NGINX_GRPC_8444_PORT}"
  if grep -qE "listen[[:space:]]+127\.0\.0\.1:${p}[[:space:]]+ssl" "$SITE_CONF" 2>/dev/null; then
    ok "listener gRPC-only ${p} sudah ada di $SITE_CONF (skip)"
    return 1
  fi
  plan_change "$SITE_CONF: tambah server gRPC-only 127.0.0.1:${p} (http2, tanpa location WS)"
  [ "$DRY_RUN" -eq 1 ] && return 0
  # Ambil server_name dari blok 8443 yang sudah ada (fallback: "_").
  local srv_names
  srv_names=$(awk '/listen[[:space:]]+8443[[:space:]]+ssl/{f=1} f && /server_name/{sub(/^[^ ]*[[:space:]]*server_name[[:space:]]*/,""); sub(/;.*/,""); print; exit}' "$SITE_CONF")
  [ -n "$srv_names" ] || srv_names="_"
  backup_file "$SITE_CONF"
  local tmp; tmp=$(mktemp)
  cat "$SITE_CONF" > "$tmp"
  cat >> "$tmp" <<EOF

# gRPC-only: HTTP/2 murni, TANPA location WS. Target ALPN h2 / h2,http/1.1 dari :443.
server {
$(_h2_listen "127.0.0.1:${NGINX_GRPC_8444_PORT}")

  server_name ${srv_names};

  ssl_certificate ${CERT_CRT};
  ssl_certificate_key ${CERT_KEY};
  ssl_protocols ${SSL_PROTOCOLS};
  ssl_prefer_server_ciphers on;
  ssl_ciphers ${SSL_CIPHERS};
  ssl_session_cache ${SSL_SESSION_CACHE};
  ssl_session_timeout ${SSL_SESSION_TIMEOUT};

  client_body_timeout 3600s;

  location ~ ^/vmess/.* {
    grpc_pass grpc://127.0.0.1:10011;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
    grpc_set_header Host \$host;
    grpc_read_timeout 3600s;
    grpc_send_timeout 3600s;
  }
  location ~ ^/vless/.* {
    grpc_pass grpc://127.0.0.1:10012;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
    grpc_set_header Host \$host;
    grpc_read_timeout 3600s;
    grpc_send_timeout 3600s;
  }
  location ~ ^/trojan/.* {
    grpc_pass grpc://127.0.0.1:10013;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
    grpc_set_header Host \$host;
    grpc_read_timeout 3600s;
    grpc_send_timeout 3600s;
  }
  location = /vmess.Tun {
    grpc_pass grpc://127.0.0.1:10011;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
    grpc_set_header Host \$host;
    grpc_read_timeout 3600s;
    grpc_send_timeout 3600s;
  }
  location = /vless.Tun {
    grpc_pass grpc://127.0.0.1:10012;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
    grpc_set_header Host \$host;
    grpc_read_timeout 3600s;
    grpc_send_timeout 3600s;
  }
  location = /trojan.Tun {
    grpc_pass grpc://127.0.0.1:10013;
    grpc_set_header X-Forwarded-For \$cf_ip;
    grpc_set_header X-Real-IP \$cf_ip;
    grpc_set_header Host \$host;
    grpc_read_timeout 3600s;
    grpc_send_timeout 3600s;
  }

  # XHTTP (SplitHTTP) butuh HTTP/2 -> hanya di server block 8444 ini
  include $NGINX_CONF_DIR/xh_h2.inc;

  location / { return 404; }
}
EOF
  # file XHTTP include utk server 8444 (path WAJIB trailing slash: Xray
  # menolak tanpa itu -> 404 "failed to validate path")
  cat > "$NGINX_CONF_DIR/xh_h2.inc" <<'XH_EOF'
# XHTTP (SplitHTTP) - HANYA untuk server block HTTP/2 (8444).
location /xvmess/ {
  proxy_pass http://127.0.0.1:10031;
  proxy_http_version 1.1;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $cf_ip;
  proxy_set_header X-Forwarded-For $cf_ip;
  proxy_read_timeout 3600s;
  proxy_buffering off;
  proxy_send_timeout 3600s;
  proxy_request_buffering off;
  chunked_transfer_encoding on;
}
location /xvless/ {
  proxy_pass http://127.0.0.1:10032;
  proxy_http_version 1.1;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $cf_ip;
  proxy_set_header X-Forwarded-For $cf_ip;
  proxy_read_timeout 3600s;
  proxy_buffering off;
  proxy_send_timeout 3600s;
  proxy_request_buffering off;
  chunked_transfer_encoding on;
}
location /xtrojan/ {
  proxy_pass http://127.0.0.1:10033;
  proxy_http_version 1.1;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $cf_ip;
  proxy_set_header X-Forwarded-For $cf_ip;
  proxy_read_timeout 3600s;
  proxy_buffering off;
  proxy_send_timeout 3600s;
  proxy_request_buffering off;
  chunked_transfer_encoding on;
}
XH_EOF
  chmod 644 "$NGINX_CONF_DIR/xh_h2.inc" 2>/dev/null || true
  mv -f "$tmp" "$SITE_CONF" || { rm -f "$tmp"; warn "mv gagal, file tidak diubah"; return 1; }
  CHANGED=1
  return 0
}

apply_worker_limits() {
  local touched=0
  if ! grep -qE '^[[:space:]]*worker_rlimit_nofile[[:space:]]+65535;' "$NGINX_CONF"; then
    plan_change "$NGINX_CONF: worker_rlimit_nofile ${WORKER_RLIMIT_VALUE}"
    [ "$DRY_RUN" -eq 0 ] && { backup_file "$NGINX_CONF"; }
    touched=1
  fi
  if ! grep -qE 'worker_connections[[:space:]]+'"${WORKER_CONNECTIONS_VALUE}"';' "$NGINX_CONF"; then
    plan_change "$NGINX_CONF: worker_connections ${WORKER_CONNECTIONS_VALUE}"
    touched=1
  fi
  [ "$touched" -eq 0 ] && { ok "worker_connections/worker_rlimit_nofile sudah final (skip)"; return 0; }
  [ "$DRY_RUN" -eq 1 ] && return 0
  python3 - "$NGINX_CONF" "$WORKER_RLIMIT_VALUE" "$WORKER_CONNECTIONS_VALUE" <<'PY'
import re, sys
path, rlimit, conns = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(path).read()
if not re.search(r'^\s*worker_rlimit_nofile\s+\d+;', s, re.M):
    m = re.search(r'^events\s*\{', s, re.M)
    anchor = m.start() if m else 0
    s = s[:anchor] + f'worker_rlimit_nofile {rlimit};\n\n' + s[anchor:]
s = re.sub(r'^\s*worker_rlimit_nofile\s+\d+;', f'worker_rlimit_nofile {rlimit};', s, count=1, flags=re.M)
if re.search(r'worker_connections\s+\d+;', s):
    s = re.sub(r'worker_connections\s+\d+;', f'worker_connections {conns};', s, count=1)
else:
    s = re.sub(r'(^events\s*\{[^\n]*\n)', r'\1    ' + f'worker_connections {conns};\n', s, count=1, flags=re.M)
open(path, 'w').write(s)
PY
  CHANGED=1
  return 0
}

apply_http_tls_listen() {
  local need_add=0 need_del=0
  grep -qE "listen[[:space:]]+127\.0\.0\.1:${NGINX_HTTP_TLS_PORT}[[:space:]]+ssl" "$SITE_CONF" || need_add=1
  grep -qE 'listen[[:space:]]+(\[::\]:)?443[[:space:]]+ssl' "$SITE_CONF" && need_del=1
  if [ "$need_add" -eq 0 ] && [ "$need_del" -eq 0 ]; then
    ok "server http ${NGINX_HTTP_TLS_PORT} ssl sudah ada + listen 443 sudah dilepas (skip)"
    return 1
  fi
  [ "$need_add" -eq 1 ] && plan_change "$SITE_CONF: tambah listen 127.0.0.1:${NGINX_HTTP_TLS_PORT} ssl (TANPA http2)"
  [ "$need_del" -eq 1 ] && plan_change "$SITE_CONF: hapus listen 443 (dipindah ke blok stream ssl_preread)"
  [ "$DRY_RUN" -eq 1 ] && return 0
  backup_file "$SITE_CONF"
  python3 - "$SITE_CONF" "$NGINX_HTTP_TLS_PORT" <<'PY'
import re, sys
path, port = sys.argv[1], sys.argv[2]
s = open(path).read()
# 1. sisipkan listen 127.0.0.1:<port> setelah listen 8443 (hanya jika belum ada).
#    Jangkar berurutan (VPS baru arsitektur stream 443 TIDAK punya `listen` di
#    blok TLS utama - 443 datang dari blok stream ssl_preread):
#      a) `listen 8443 ssl`   (arsitektur lama)
#      b) `listen [::]:443` / `listen 443` (belum dipindah ke stream)
#      c) blok server yang punya `ssl_certificate` (TLS utama, TANPA listen)
if not re.search(r'listen[ \t]+127\.0\.0\.1:%s[ \t]+ssl' % re.escape(port), s):
    m = re.search(r'^([ \t]*)listen[ \t]+8443[ \t]+ssl[^\n]*\n', s, re.M)
    if not m:
        m = re.search(r'^([ \t]*)listen[ \t]+\[::\]:443[ \t]+ssl[^\n]*\n', s, re.M)
    if not m:
        m = re.search(r'^([ \t]*)listen[ \t]+443[ \t]+ssl[^\n]*\n', s, re.M)
    if m:
        indent = m.group(1)
        s = s[:m.end()] + f'{indent}listen 127.0.0.1:{port} ssl proxy_protocol;\n' + s[m.end():]
    else:
        # jangkar (c): server TLS utama yang punya ssl_certificate tapi tak punya listen
        sc = re.search(r'^([ \t]*)ssl_certificate[ \t]+', s, re.M)
        if not sc:
            sys.exit('tidak ada jangkar listen (8443/443) maupun blok ssl_certificate utk menyisipkan %s' % port)
        # naik ke `server {` pembuka blok itu, sisip listen di bawahnya
        pre = s[:sc.start()]
        ob = None
        for mo in re.finditer(r'^([ \t]*)server[ \t]*\{[ \t]*\n', pre, re.M):
            ob = mo
        if ob is None:
            sys.exit('blok server ssl_certificate tak ditemukan')
        ind = ob.group(1)
        s = s[:ob.end()] + f'{ind}listen 127.0.0.1:{port} ssl proxy_protocol;\n' + s[ob.end():]
# 9443 SENGAJA tanpa http2: klien WS menawarkan ALPN 'h2,http/1.1'; bila 9443
# punya http2, nginx 1.18 membalas 400 dan WS mati. h2 untuk gRPC lewat 8443.
# 2. WAJIB: hapus listen 443 / [::]:443 — blok stream ssl_preread yang mengambil 443.
#    Tanpa ini nginx gagal start (bind() 98) karena 443 dobel.
s = re.sub(r'^[ \t]*listen[ \t]+(\[::\]:)?443[ \t]+ssl[^\n]*\n', '', s, flags=re.M)
open(path, 'w').write(s)
PY
  CHANGED=1
  return 0
}

apply_stunnel_port() {
  # port stunnel aktual: 4444 bila proxystrip terpasang (4443 -> 4444),
  # kalau tidak (arsitektur lama) tetap 4443 langsung.
  local want="${STUNNEL_LEGACY_PORT}"
  if [ -x /usr/local/bin/mytunnel-proxystrip.py ] || systemctl cat mytunnel-proxystrip.service >/dev/null 2>&1; then
    want="4444"
  fi
  if grep -qE "^accept[[:space:]]*=[[:space:]]*127\.0\.0\.1:${want}([[:space:]]|$)" "$STUNNEL_CONF"; then
    ok "stunnel sudah di 127.0.0.1:${want} (skip)"
    return 1
  fi
  plan_change "$STUNNEL_CONF: accept -> 127.0.0.1:${want}"
  [ "$DRY_RUN" -eq 1 ] && return 0
  backup_file "$STUNNEL_CONF"
  sed -i -E "s|^accept[[:space:]]*=[[:space:]]*(0\.0\.0\.0:443|127\.0\.0\.1:443|127\.0\.0\.1:4443|127\.0\.0\.1:4444).*|accept = 127.0.0.1:${want}|" "$STUNNEL_CONF"
  grep -qE "^accept[[:space:]]*=[[:space:]]*127\.0\.0\.1:${want}([[:space:]]|$)" "$STUNNEL_CONF" \
    || die "gagal mengubah accept stunnel"
  CHANGED=1
  return 0
}

# restart stunnel (unit mytunnel-stunnel bila ada, atau stunnel4 SysV) + proxystrip
_restart_legacy_backends() {
  if systemctl cat mytunnel-stunnel.service >/dev/null 2>&1; then
    systemctl restart mytunnel-stunnel && ok "mytunnel-stunnel restart" || warn "mytunnel-stunnel gagal restart"
  elif systemctl list-unit-files 2>/dev/null | grep -q '^stunnel4'; then
    systemctl restart stunnel4 && ok "stunnel4 restart" || warn "stunnel4 gagal restart"
  fi
  if systemctl cat mytunnel-proxystrip.service >/dev/null 2>&1; then
    systemctl restart mytunnel-proxystrip && ok "mytunnel-proxystrip restart" || warn "mytunnel-proxystrip gagal restart"
  fi
}

apply_sysctl_conntrack() {
  if [ -f "$SYSCTL_CONF" ] \
     && grep -qE "nf_conntrack_max[[:space:]]*=[[:space:]]*${CONNTRACK_MAX}" "$SYSCTL_CONF" \
     && grep -qE "nf_conntrack_tcp_timeout_established[[:space:]]*=[[:space:]]*${CONNTRACK_TIMEOUT_ESTABLISHED}" "$SYSCTL_CONF"; then
    ok "sysctl conntrack sudah final (skip)"
    return 1
  fi
  plan_change "$SYSCTL_CONF: nf_conntrack_max=${CONNTRACK_MAX}, tcp_timeout_established=${CONNTRACK_TIMEOUT_ESTABLISHED}"
  [ "$DRY_RUN" -eq 1 ] && return 0
  backup_file "$SYSCTL_CONF"
  cat >"$SYSCTL_CONF" <<EOF
# mytunnel: tabel conntrack penuh (7679/7680) membuat kernel drop packet,
# sehingga koneksi keluar (mis. Google TCP/443) timeout. Naikkan max dan
# perpanjang timeout established agar tabel tidak cepat penuh.
net.netfilter.nf_conntrack_max = ${CONNTRACK_MAX}
net.netfilter.nf_conntrack_tcp_timeout_established = ${CONNTRACK_TIMEOUT_ESTABLISHED}
EOF
  chmod 644 "$SYSCTL_CONF"
  CHANGED=1
  return 0
}

reload_services() {
  [ "$DRY_RUN" -eq 1 ] && { say "${DIM}[dry-run] skip nginx -t / reload / stunnel restart / sysctl${RESET}"; return 0; }
  nginx_test_or_rollback
  systemctl reload nginx
  ok "nginx reload"

  _restart_legacy_backends
  if [ -f "$SYSCTL_CONF" ]; then
    sysctl --system >/dev/null 2>&1 || true
    ok "sysctl dimuat"
  fi
}

verify_state() {
  # Ringkas: installer hanya butuh tahu 443 aktif atau tidak. Detail penuh di /var/log/mytunnel.log.
  [ "$DRY_RUN" -eq 1 ] && return 0
  local n listener cnt max
  n=$(nginx -T 2>/dev/null | grep -acE 'worker_connections|worker_rlimit_nofile')
  listener=$(ss -tlnp 2>/dev/null | grep -c ':443 ')
  cnt=$(cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null || echo '?')
  max=$(cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null || echo '?')
  say "  443 ${listener} listener | worker_tuning ${n} | conntrack ${cnt}/${max}"
  local _st _ps
  _st=$(systemctl is-active mytunnel-stunnel 2>/dev/null || systemctl is-active stunnel4 2>/dev/null || true)
  _ps=$(systemctl is-active mytunnel-proxystrip 2>/dev/null || echo '-')
  say "  nginx=$(systemctl is-active nginx 2>/dev/null) stunnel=${_st:-?} proxystrip=${_ps:--}"
}

do_rollback() {
  [ -d "$BACKUP_BASE" ] || die "tidak ada backup di $BACKUP_BASE"
  local latest
  latest="$(ls -1d "${BACKUP_BASE}"/*/ 2>/dev/null | sort | tail -1)"
  [ -n "$latest" ] || die "folder backup kosong"
  say "${CYAN}Rollback dari ${latest}${RESET}"
  local restored=0
  for f in "$NGINX_CONF" "$SITE_CONF" "$STUNNEL_CONF" "$SYSCTL_CONF"; do
    local src="${latest}$(echo "$f" | tr '/' '_')"
    if [ -f "$src" ]; then
      mkdir -p "$(dirname "$f")"
      cp -a "$src" "$f"
      say "  dipulihkan: $f"
      restored=1
    fi
  done
  [ "$restored" -eq 1 ] || die "tidak ada file backup yang cocok"
  if [ -f "$SYSCTL_CONF" ]; then sysctl --system >/dev/null 2>&1 || true; else
    sysctl -w net.netfilter.nf_conntrack_max="$(cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null || echo 65536)" >/dev/null 2>&1 || true
  fi
  nginx -t >/dev/null 2>&1 && systemctl reload nginx && ok "nginx reload setelah rollback" \
    || warn "nginx -t gagal setelah rollback, periksa manual"
  _restart_legacy_backends
  say "${GREEN}Rollback selesai.${RESET} Hapus $SYSCTL_CONF manual jika ingin reset conntrack."
}

# ------------------------------------------------------------------------ driver
say "${CYAN}mytunnel — konfigurasi final 443${RESET}"
if [ "$DRY_RUN" -eq 1 ]; then
  say "${YELLOW}MODE DRY-RUN: tidak ada perubahan yang ditulis${RESET}"
fi
say ""
say "${CYAN}=== prasyarat ===${RESET}"
check_prereq

if [ "$DO_ROLLBACK" -eq 1 ]; then
  do_rollback
  exit 0
fi

say ""
say "${CYAN}=== rencana perubahan ===${RESET}"
apply_nginx_stream || true
apply_grpc_8444_listener || true
apply_grpc_h2_route || true
normalize_http2 || true
apply_worker_limits || true
apply_http_tls_listen || true
apply_stunnel_port || true
apply_sysctl_conntrack || true

if [ "$DRY_RUN" -eq 1 ]; then
  say ""
  say "${GREEN}Dry-run selesai. Tidak ada perubahan.${RESET}"
  exit 0
fi

say ""
say "${CYAN}=== menerapkan ===${RESET}"
if [ "$CHANGED" -eq 0 ]; then
  ok "sistem sudah memakai konfigurasi final — tidak ada yang diubah"
else
  reload_services
  ok "selesai"
fi

say ""
say "  backup: ${BACKUP_DIR}"
say "  rollback: bash $0 --rollback"
verify_state
__EMBED_EOF__
chmod 755 "$F443" 2>/dev/null || true

echo -e "${CYAN}[4/13] Pasang perintah menu...${RESET}"
chmod +x "$ETC/menu/"*.sh "$ETC/setup/"*.sh "$ETC/cron/"*.sh "$ETC/features/"*.sh "$ETC/bot/"*.sh "$ETC/advanced/"*.sh 2>/dev/null || true
chmod 644 "$ETC/bot/handlers.sh" 2>/dev/null || true
chmod 644 "$ETC/lib/advanced_helpers.sh" 2>/dev/null || true
chmod 644 "$ETC/lib/"*.sh 2>/dev/null || true
  # pastikan file executable (menu/fitur/entrypoint) tetap +x walau ditulis ulang
  for _ex in "$ETC/menu/"*.sh "$ETC/setup/"*.sh "$ETC/cron/"*.sh "$ETC/features/"*.sh "$ETC/bot/"*.sh "$ETC/advanced/"*.sh "$ETC/menu/main.sh" "$ETC/uninstall.sh" "$ETC/lib/core.sh"; do
    [ -f "$_ex" ] && chmod +x "$_ex" 2>/dev/null || true
  done
  unset _ex
chmod 600 "$ETC/db/ssh.txt" "$ETC/db/vmess.txt" "$ETC/db/vless.txt" "$ETC/db/trojan.txt" 2>/dev/null || true
chmod 600 "$ETC/db/.ssh.lock" "$ETC/db/.vmess.lock" "$ETC/db/.vless.lock" "$ETC/db/.trojan.lock" 2>/dev/null || true
chmod 644 "$ETC/config/banner.txt" "$ETC/config/brand.txt" "$ETC/config/ports.conf" 2>/dev/null || true
chmod 644 "$ETC/config/dropbear_versions.txt" "$ETC/config/version.txt" "$ETC/config/repo.txt" "$ETC/config/expiry.txt" "$ETC/config/domain.txt" 2>/dev/null || true
ln -sf "$ETC/menu/main.sh" "$BIN/menu" 2>/dev/null || true
if [ ! -e "$BIN/menu" ]; then cp "$ETC/menu/main.sh" "$BIN/menu" 2>/dev/null || true; fi
chmod 755 "$ETC/menu/main.sh" 2>/dev/null || true
if [ ! -L "$BIN/menu" ]; then chmod 755 "$BIN/menu" 2>/dev/null || true; fi
# also expose doctor + uninstall at BIN and BASE
ln -sf "$ETC/menu/doctor.sh" "$BIN/mytunnel-doctor" 2>/dev/null || cp "$ETC/menu/doctor.sh" "$BIN/mytunnel-doctor" 2>/dev/null || true
chmod +x "$BIN/mytunnel-doctor" 2>/dev/null || true
# uninstall.sh top-level (if embedded as ETC/uninstall.sh, copy to BASE)
if [ -f "$ETC/uninstall.sh" ]; then cp -a "$ETC/uninstall.sh" "${BASE}/uninstall.sh" 2>/dev/null || true; chmod +x "${BASE}/uninstall.sh" 2>/dev/null || true; fi
# VERSION/CHANGELOG at BASE (only when test mode, else keep at ETC)
if [ -n "$BASE" ]; then
  if [ -f "$ETC/CHANGELOG.md" ]; then cp -a "$ETC/CHANGELOG.md" "${BASE}/CHANGELOG.md" 2>/dev/null || true; fi
  if [ -f "$ETC/VERSION" ]; then cp -a "$ETC/VERSION" "${BASE}/VERSION" 2>/dev/null || true; fi
fi
# logrotate (B7)
mkdir -p "${BASE}/etc/logrotate.d" 2>/dev/null || true
if [ -f "$ETC/logrotate.d/mytunnel" ]; then cp -a "$ETC/logrotate.d/mytunnel" "${BASE}/etc/logrotate.d/mytunnel" 2>/dev/null || true; chmod 644 "${BASE}/etc/logrotate.d/mytunnel" 2>/dev/null || true; fi
chmod 644 "${BASE}/var/log"/*.log "${BASE}/var/log"/*.sim.log 2>/dev/null || true; chmod 644 "${BASE}/var/log/xray"/*.log 2>/dev/null || true
if [ -f "$ETC/setup/logrotate.sh" ]; then bash "$ETC/setup/logrotate.sh" 2>&1 | tee -a "$LOG" || true; fi
chmod +x "$BIN/menu" 2>/dev/null || true
# suppress MOTD Ubuntu agar dashboard bersih (60 kolom)
touch "$HOME/.hushlogin" 2>/dev/null || touch /root/.hushlogin 2>/dev/null || true
chmod 644 "$HOME/.hushlogin" 2>/dev/null || true
chmod 644 /root/.hushlogin 2>/dev/null || true
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then touch "/home/$SUDO_USER/.hushlogin" 2>/dev/null || true; fi
_log "tahap 1 selesai"

if [ "${MYTUNNEL_SKIP_SETUP:-0}" = "1" ]; then
  echo -e "${GREEN}✓ Install TAHAP 1 selesai (skip setup)${RESET}"
  echo -e "  Brand : $(cat "$ETC/config/brand.txt" 2>/dev/null)"
  echo -e "  Jalankan: ${CYAN}menu${RESET}"
  exit 0
fi

echo -e "${CYAN}[5/13] Setup domain...${RESET}"
_log "[5/13] domain"
if ! _mt_step bash "$ETC/setup/domain.sh"; then
  _fail "Setup domain gagal" "Cek $ETC/setup/domain.sh dan $LOG"
fi

echo -e "${CYAN}[6/13] Setup firewall + BBR + swap...${RESET}"
_log "[6/13] firewall"
if ! _mt_step bash "$ETC/setup/firewall.sh"; then
  _fail "Setup firewall gagal" "Cek $ETC/setup/firewall.sh dan $LOG"
fi

echo -e "${CYAN}[7/13] Setup TLS (acme.sh + LE)...${RESET}"
_log "[7/13] cert"
if ! _mt_step bash "$ETC/setup/cert.sh"; then
  _fail "Setup TLS gagal" "Cek $ETC/setup/cert.sh dan $LOG"
fi

echo -e "${CYAN}[8/13] Setup Xray...${RESET}"
_log "[8/13] xray"
if ! _mt_step bash "$ETC/setup/xray.sh"; then
  _fail "Setup Xray gagal" "Cek $ETC/setup/xray.sh dan $LOG"
fi

# Validasi logrotate diulang di sini: user 'xray' baru ada setelah tahap ini,
# jadi "unknown user 'xray'" tidak lagi muncul dan blok mytunnel.log ikut dicek.
if [ -z "$BASE" ] && [ -f "$ETC/setup/logrotate.sh" ]; then
  bash "$ETC/setup/logrotate.sh" >/dev/null 2>&1 || true
fi

echo -e "${CYAN}[9/13] Setup Nginx...${RESET}"
_log "[9/13] nginx"
if ! _mt_step bash "$ETC/setup/nginx.sh"; then
  _fail "Setup Nginx gagal" "Cek $ETC/setup/nginx.sh dan $LOG"
fi

echo -e "${CYAN}[9b/13] Setup tlsmux + stunnel (final 443 fallback)...${RESET}"
_log "[9b/13] tlsmux+stunnel"
if ! _mt_step bash "$ETC/setup/tlsmux.sh"; then
  echo -e "${YELLOW}Setup tlsmux/stunnel gagal, lanjut (cek manual $ETC/setup/tlsmux.sh)${RESET}" | tee -a "$LOG" 2>/dev/null || true
fi
# Paket nginx & stunnel4 membawa file logrotate sendiri: sesuaikan setelah terpasang.
if [ -z "$BASE" ] && [ -f "$ETC/setup/logrotate.sh" ]; then
  bash "$ETC/setup/logrotate.sh" >/dev/null 2>&1 || true
fi

echo -e "${CYAN}[9c/13] Setup httpmux port 80 (SSH enhanced)...${RESET}"
_log "[9c/13] httpmux"
if ! _mt_step bash "$ETC/setup/httpmux.sh" install; then
  echo -e "${YELLOW}Setup httpmux gagal, lanjut (cek manual $ETC/setup/httpmux.sh)${RESET}" | tee -a "$LOG" 2>/dev/null || true
fi

echo -e "${CYAN}[9d/13] Setup final 443 (nginx stream)...${RESET}"
_log "[9d/13] final-443"
_f443=""
for _c in "${BASE:+$BASE/}configure-final-443.sh" "/root/configure-final-443.sh" "$PWD/configure-final-443.sh"; do
  [ -f "$_c" ] && { _f443="$_c"; break; }
done
if [ -n "$_f443" ]; then
  chmod 755 "$_f443" 2>/dev/null || true
  if _mt_step bash "$_f443"; then
    echo -e "  ${GREEN}✓ final 443 (nginx stream) aktif${RESET}"
    _log "final-443 ok"
  else
    echo -e "${YELLOW}Setup final 443 gagal (cek manual: bash $_f443)${RESET}" | tee -a "$LOG" 2>/dev/null || true
  fi
else
  echo -e "${YELLOW}configure-final-443.sh tidak ditemukan - port 443 belum listen${RESET}" | tee -a "$LOG" 2>/dev/null || true
fi
# verifikasi nyata: 443 HARUS listen setelah step ini, kalau tidak UFW buka + reload
if [ -z "$BASE" ]; then
  if ! ss -tln 2>/dev/null | grep -q ':443 '; then
    echo -e "${YELLOW}! 443 belum listen, paksa: buka UFW + reload nginx${RESET}" | tee -a "$LOG" 2>/dev/null || true
    ufw allow 443/tcp >/dev/null 2>&1 || true
    systemctl reload nginx 2>/dev/null || systemctl restart nginx 2>/dev/null || true
    sleep 2
    if ss -tln 2>/dev/null | grep -q ':443 '; then
      echo -e "${GREEN}✓ 443 aktif setelah paksa reload${RESET}" | tee -a "$LOG" 2>/dev/null || true
      _log "final-443 force ok"
    else
      echo -e "${RED}✗ 443 masih mati. Cek: bash $_f443 --dry-run ; nginx -t${RESET}" | tee -a "$LOG" 2>/dev/null || true
    fi
  else
    _log "final-443 verified listen"
  fi
  # 80 juga harus listen (httpmux)
  if ! ss -tln 2>/dev/null | grep -q ':80 '; then
    echo -e "${YELLOW}! 80 belum listen, jalankan ulang httpmux${RESET}" | tee -a "$LOG" 2>/dev/null || true
    _mt_step bash "$ETC/setup/httpmux.sh" install || true
    ufw allow 80/tcp >/dev/null 2>&1 || true
    sleep 2
    ss -tln 2>/dev/null | grep -q ':80 ' && { echo -e "${GREEN}✓ 80 aktif${RESET}" | tee -a "$LOG" 2>/dev/null || true; _log "port 80 verified"; }
  else
    _log "port 80 verified"
  fi
fi

echo -e "${CYAN}[10/13] Setup Dropbear...${RESET}"
_log "[10/13] dropbear"
if ! _mt_step bash "$ETC/setup/dropbear.sh"; then
  _fail "Setup Dropbear gagal" "Cek $ETC/setup/dropbear.sh dan $LOG"
fi

echo -e "${CYAN}[10b/13] Setup OpenSSH 444 (keep 22)...${RESET}"
_log "[10b/13] openssh 444"
if ! _mt_step bash "$ETC/setup/openssh.sh"; then
  echo -e "${YELLOW}Setup OpenSSH 444 gagal, lanjut (cek manual $ETC/setup/openssh.sh)${RESET}" | tee -a "$LOG" 2>/dev/null || true
fi

echo -e "${CYAN}[11/13] Setup SSH-WS...${RESET}"
_log "[11/13] sshws"
if ! _mt_step bash "$ETC/setup/sshws.sh"; then
  _fail "Setup SSH-WS gagal" "Cek $ETC/setup/sshws.sh dan $LOG"
fi

echo -e "${CYAN}Setup UDP ZiVPN...${RESET}"
_log "setup zivpn"
if ! _mt_step bash "$ETC/setup/zivpn.sh"; then
  echo -e "${YELLOW}Setup ZiVPN gagal, lanjut (cek $ETC/setup/zivpn.sh dan $LOG)${RESET}" | tee -a "$LOG" 2>/dev/null || true
fi

# UDP stack LANJUTAN: ZiVPN (sudah otomatis di atas) + UDPGW (badvpn, BSD,
# TCP 7300). UDP-Custom dipindah ke opt-in (MYTUNNEL_UDPCUSTOM=1) karena
# binary-nya closed-source tanpa lisensi; lihat catatan di blok di bawah.
# Keduanya tahan gagal: bila unduhan/certificate build gagal, install utama tetap jalan.
# MYTUNNEL_YES=1 melewati prompt y/N di dalam script (wajib saat non-interaktif).
echo -e "${CYAN}Setup UDPGW (HTTP Custom, TCP 7300)...${RESET}"
_log "setup udpgw"
if ! _mt_step env MYTUNNEL_YES=1 bash "$ETC/setup/udpgw.sh" install; then
  echo -e "${YELLOW}Setup UDPGW gagal, lanjut (cek $ETC/setup/udpgw.sh dan $LOG)${RESET}" | tee -a "$LOG" 2>/dev/null || true
fi

# UDP-Custom TIDAK auto-install: binary-nya closed-source tanpa lisensi (ePro
# fork Hysteria v1). Jalur UDP resmi yang terbuka: UDPGW (badvpn, BSD) + ZiVPN.
# Khusus yang memang butuh: MYTUNNEL_UDPCUSTOM=1 (atau menu -> UDP Custom).
if [ "${MYTUNNEL_UDPCUSTOM:-0}" = "1" ]; then
  echo -e "${CYAN}Setup UDP-Custom (SSH-UDP 1-65535)...${RESET}"
  _log "setup udp-custom (opt-in)"
  if ! _mt_step env MYTUNNEL_YES=1 bash "$ETC/setup/udp-custom.sh" install; then
    echo -e "${YELLOW}Setup UDP-Custom gagal, lanjut (cek $ETC/setup/udp-custom.sh dan $LOG)${RESET}" | tee -a "$LOG" 2>/dev/null || true
  fi
else
  _log "udp-custom dilewati (default; opt-in MYTUNNEL_UDPCUSTOM=1)"
fi

# --- Auto-install komponen opsional (keputusan pemilik: SEMUA aktif otomatis) ---
# Squid, OHP, OpenVPN sebelumnya hanya lewat menu FEATURES, jadi install segar
# menyisakan mereka OFF. Kini ikut otomatis. Semua tahan gagal (install utama
# tetap lanjut bila satu komponen gagal), tidak ada yang memanggil _fail.
_auto_opt(){
  local _name="$1"; shift
  echo -e "${CYAN}Setup ${_name}...${RESET}"
  _log "setup ${_name}"
  if ! _mt_step env MYTUNNEL_YES=1 bash "$@" install; then
    echo -e "${YELLOW}Setup ${_name} gagal, lanjut (cek $LOG)${RESET}" | tee -a "$LOG" 2>/dev/null || true
  fi
}
_auto_opt "Squid (127.0.0.1:3128)"        "$ETC/setup/squid.sh"
_auto_opt "OHP (9080->SSH, 9088->OVPN)"   "$ETC/setup/ohp.sh"
_auto_opt "OpenVPN (1194/25000/442/53)"   "$ETC/setup/openvpn.sh"

# SlowDNS butuh NS domain dari luar (tidak bisa ditebak). Otomatis HANYA bila
# pemilik memberi MYTUNNEL_NS_DOMAIN; kalau tidak, lewati dengan pesan jelas
# (install tetap sukses, SlowDNS bisa dipasang belakangan via menu Advanced).
if [ -n "${MYTUNNEL_NS_DOMAIN:-}" ]; then
  echo -e "${CYAN}Setup SlowDNS (NS ${MYTUNNEL_NS_DOMAIN})...${RESET}"
  _log "setup slowdns"
  # advanced/slowdns.sh tidak parse argumen: langsung tampilkan menu interaktif.
  # Urutan input: 1 (Install) -> NS domain -> SSH port -> tipe record -> fallback.
  if printf '1\n%s\n%s\n1\n\n' "$MYTUNNEL_NS_DOMAIN" "${MYTUNNEL_SSH_PORT:-22}" \
       | MYTUNNEL_YES=1 bash "$ETC/advanced/slowdns.sh"; then
    echo -e "  ${GREEN}✓ SlowDNS aktif${RESET}"
  else
    echo -e "${YELLOW}Setup SlowDNS gagal, lanjut (butuh NS A-record menunjuk IP ini). Cek $LOG${RESET}" | tee -a "$LOG" 2>/dev/null || true
  fi
else
  echo -e "${DIM}SlowDNS dilewati: set MYTUNNEL_NS_DOMAIN=<ns.example.com> untuk pasang otomatis, atau via menu Advanced > SlowDNS${RESET}" | tee -a "$LOG" 2>/dev/null || true
fi

echo -e "${CYAN}[12/13] Setup Cron SSH (autoexpire + limitip)...${RESET}"
_log "[12/13] cron ssh"
# tulis /etc/cron.d/mytunnel (idempotent)
CRON_FILE="${BASE}/etc/cron.d/mytunnel"
REAL_CRON="/etc/cron.d/mytunnel"
[ -n "$BASE" ] && CRON_FILE="${BASE}/etc/cron.d/mytunnel"
mkdir -p "$(dirname "$CRON_FILE")" 2>/dev/null || true
cat > "$CRON_FILE" << CRON_EOF
# mytunnel cron - managed by mytunnel (TAHAP 4)
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
0 0 * * * root $ETC/cron/autoexpire.sh 2>/dev/null
* * * * * root $ETC/cron/limitip.sh 2>/dev/null
0 0 * * * root $ETC/cron/autoexpire_xray.sh 2>/dev/null
* * * * * root $ETC/cron/quota.sh 2>/dev/null
* * * * * root $ETC/cron/limitip_xray.sh 2>/dev/null
CRON_EOF
chmod 644 "$CRON_FILE" 2>/dev/null || true
echo -e "${CYAN}[13/13] Setup Cron Xray (quota + limitip_xray + autoexpire_xray)...${RESET}"
_log "[13/13] cron xray"
# --- Xray cron (quota/limitip_xray/autoexpire_xray) merged into same cron file ---
# Ensure previous content stays, append 3 lines idempotently
if ! grep -q "autoexpire_xray.sh" "$CRON_FILE" 2>/dev/null; then echo "0 0 * * * root $ETC/cron/autoexpire_xray.sh 2>/dev/null" >> "$CRON_FILE" 2>/dev/null || true; fi
if ! grep -q "quota.sh" "$CRON_FILE" 2>/dev/null; then echo "* * * * * root $ETC/cron/quota.sh 2>/dev/null" >> "$CRON_FILE" 2>/dev/null || true; fi
if ! grep -q "purge_orphan_xray.sh" "$CRON_FILE" 2>/dev/null; then echo "30 0 * * * root $ETC/cron/purge_orphan_xray.sh 2>/dev/null" >> "$CRON_FILE" 2>/dev/null || true; fi
if ! grep -q "limitip_xray.sh" "$CRON_FILE" 2>/dev/null; then echo "* * * * * root $ETC/cron/limitip_xray.sh 2>/dev/null" >> "$CRON_FILE" 2>/dev/null || true; fi
if ! grep -q "bot_notify.sh" "$CRON_FILE" 2>/dev/null; then echo "*/5 * * * * root $ETC/cron/bot_notify.sh 2>/dev/null" >> "$CRON_FILE" 2>/dev/null || true; fi
chmod 644 "$CRON_FILE" 2>/dev/null || true
if [ -z "$BASE" ]; then
  mkdir -p /etc/cron.d 2>/dev/null || true
  cat > "$REAL_CRON" << CRON_EOF2
# mytunnel cron - managed by mytunnel (TAHAP 4)
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
0 0 * * * root $ETC/cron/autoexpire.sh 2>/dev/null
* * * * * root $ETC/cron/limitip.sh 2>/dev/null
0 0 * * * root $ETC/cron/autoexpire_xray.sh 2>/dev/null
30 0 * * * root $ETC/cron/purge_orphan_xray.sh 2>/dev/null
* * * * * root $ETC/cron/quota.sh 2>/dev/null
* * * * * root $ETC/cron/limitip_xray.sh 2>/dev/null
*/5 * * * * root $ETC/cron/bot_notify.sh 2>/dev/null
CRON_EOF2
  chmod 644 "$REAL_CRON" 2>/dev/null || true
  systemctl restart cron 2>/dev/null || service cron restart 2>/dev/null || true
fi
echo -e "${GREEN}Crontab mytunnel dipasang: $CRON_FILE${RESET}"
_log "cron installed"

# Bot Telegram: buat/refresh unit bila bot.conf sudah berisi token + admin.
# bot.conf dibuat lewat menu (SETUP BOT); reinstall tidak menghapusnya.
if [ -z "$BASE" ] && [ -f "$ETC/config/bot.conf" ]; then
  # shellcheck disable=SC1090
  . "$ETC/config/bot.conf" 2>/dev/null || true
  if [ -n "${BOT_TOKEN:-}" ] && [ -n "${ADMIN_ID:-}" ]; then
    cat > /etc/systemd/system/mytunnel-bot.service << 'BOTUNIT_EOF'
[Unit]
Description=mytunnel Telegram Bot
After=network.target

[Service]
Type=simple
ExecStart=/bin/bash /etc/mytunnel/bot/bot.sh
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
BOTUNIT_EOF
    chmod 644 /etc/systemd/system/mytunnel-bot.service 2>/dev/null || true
    systemctl daemon-reload 2>/dev/null || true
    systemctl enable mytunnel-bot >/dev/null 2>&1 || true
    systemctl restart mytunnel-bot >/dev/null 2>&1 || systemctl start mytunnel-bot >/dev/null 2>&1 || true
    echo -e "  ${GREEN}✓ bot Telegram: service mytunnel-bot aktif${RESET}"
  fi
  unset BOT_TOKEN ADMIN_ID
fi

echo ""
echo ""
echo -e "${GREEN}══════════════════════════════════════════════════${RESET}"
echo -e "${GREEN}  ✓ Install MyTunnel $(cat "$ETC/config/version.txt" 2>/dev/null || echo "v1.8.0") selesai${RESET}"
echo -e "${GREEN}══════════════════════════════════════════════════${RESET}"
DOMAIN=$(cat "$ETC/config/domain.txt" 2>/dev/null || echo "-")
BRAND=$(cat "$ETC/config/brand.txt" 2>/dev/null || echo "SUNEK VPN")
VER=$(cat "$ETC/config/version.txt" 2>/dev/null || echo "v1.8.0")
echo -e "  ${BOLD}Versi  :${RESET} $VER"
echo -e "  ${BOLD}Domain :${RESET} ${CYAN}${DOMAIN:-(-)}${RESET}"
echo -e "  ${BOLD}Brand  :${RESET} $BRAND"
echo -e "  ${BOLD}Log    :${RESET} $LOG"
# Status ringkas: satu baris, hanya service yang ada. Detail lengkap ada di
# mytunnel-doctor / systemctl (tidak perlu dicetak saat install).
if command -v systemctl >/dev/null 2>&1 && [ -z "$BASE" ]; then
  _svc_off=""
  for _s in xray nginx dropbear mytunnel-sshws mytunnel-tlsmux mytunnel-httpmux mytunnel-stunnel mytunnel-udpgw udp-custom squid mytunnel-ohp-ssh mytunnel-openvpn-tcp; do
    systemctl list-unit-files "$_s.service" >/dev/null 2>&1 || continue
    systemctl is-active --quiet "$_s" 2>/dev/null || _svc_off="$_svc_off $_s"
  done
  if [ -n "$_svc_off" ]; then
    echo -e "  ${BOLD}Service mati:${RESET}${_svc_off}  ${DIM}(cek: mytunnel-doctor)${RESET}"
  else
    echo -e "  ${BOLD}Service:${RESET} ${GREEN}semua aktif ✓${RESET}"
  fi
  unset _svc_off _s
fi
echo -e "  ${DIM}Kelola: ketik ${RESET}${CYAN}menu${RESET}${DIM} | cek kesehatan: ${RESET}${CYAN}mytunnel-doctor${RESET}"
echo ""
echo ""
# Verifikasi otomatis di akhir install (WS/gRPC/SSH/cert/map). Non-fatal: ringkas saja.
if [ -z "$BASE" ] && [ -f "$ETC/verify.sh" ]; then
  echo -e "${CYAN}[verify] menjalankan cek kesehatan...${RESET}"
  bash "$ETC/verify.sh" --quiet || echo -e "${YELLOW}  (ada item verify yang gagal di atas — jalankan: bash $ETC/verify.sh)${RESET}"
  echo ""
fi
_log "install selesai: domain=$DOMAIN brand=$BRAND ver=$VER"
