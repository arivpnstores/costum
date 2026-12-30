#!/usr/bin/env bash
set -Eeuo pipefail

# Official Repository Fixer
# Ubuntu 20.04 - 24.04
# Debian 10 - 12

if [[ $EUID -ne 0 ]]; then
    echo "Jalankan script sebagai root!"
    exit 1
fi

source /etc/os-release

OS="${ID}"
VERSION="${VERSION_ID}"
CODENAME="${VERSION_CODENAME:-}"

echo "================================="
echo "       OFFICIAL REPO FIXER"
echo "================================="
echo "OS       : $OS"
echo "VERSION  : $VERSION"
echo "CODENAME : $CODENAME"
echo "================================="

# Backup repository
BACKUP="/root/apt-repo-backup-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP"
cp -a /etc/apt/. "$BACKUP/"

echo "[+] Backup: $BACKUP"

case "$OS:$VERSION" in
    ubuntu:20.04)
        BASE="http://archive.ubuntu.com/ubuntu"
        SECURITY="http://security.ubuntu.com/ubuntu"
        ;;

    ubuntu:22.04)
        BASE="http://archive.ubuntu.com/ubuntu"
        SECURITY="http://security.ubuntu.com/ubuntu"
        ;;

    ubuntu:24.04)
        BASE="http://archive.ubuntu.com/ubuntu"
        SECURITY="http://security.ubuntu.com/ubuntu"
        ;;

    debian:10|debian:11|debian:12)
        BASE="http://deb.debian.org/debian"
        SECURITY="http://security.debian.org/debian-security"
        ;;

    *)
        echo "[!] OS atau versi tidak didukung."
        exit 1
        ;;
esac

echo "[+] Mengganti repository Biznet..."

# Replace only Biznet mirror URLs, preserving suite and components
find /etc/apt -type f \( -name '*.list' -o -name '*.sources' \) \
    -exec sed -i \
    -e "s|https\?://mirror\.biznetgio\.com/ubuntu|$BASE|g" \
    -e "s|https\?://mirror\.biznetgio\.com/debian-security|$SECURITY|g" \
    -e "s|https\?://mirror\.biznetgio\.com/debian|$BASE|g" \
    {} +

echo "[+] Repository setelah perubahan:"
grep -RniE '^(deb |URIs:)' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null || true

echo "[+] Menjalankan apt update..."
if apt-get update; then
    echo "================================="
    echo "[SUCCESS] Repository berhasil diperbarui!"
    echo "Backup: $BACKUP"
    echo "================================="
else
    echo "[ERROR] apt update gagal."
    echo "Backup konfigurasi tersedia di: $BACKUP"
    exit 1
fi
