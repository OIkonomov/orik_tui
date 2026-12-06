#!/bin/bash
# Install orikctl from a release endpoint, then hand over to the TUI. Verifies
# the checksum before replacing /usr/local/bin/orikctl.
set -Eeuo pipefail

BASE_URL="${BASE_URL:-https://github.com/OIkonomov/orik_online/releases/latest/download}"
DRY_RUN=0
RUN=1

usage() {
    cat <<'EOF'
Usage: install.sh [--base-url URL] [--dry-run] [--no-run]

Downloads orikctl-linux-<arch>, verifies it against SHA256SUMS, installs it to
/usr/local/bin/orikctl, installs the root helpers as the deploy user, checks
that user's sudo, then starts the TUI as that user. --no-run stops after the
install; --dry-run only prints the download URL.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --base-url) [ $# -ge 2 ] || { usage >&2; exit 2; }; BASE_URL="$2"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --run) RUN=1; shift ;;
        --no-run) RUN=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) printf 'unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

hash_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

arch="$(uname -m)"
case "$arch" in
    x86_64|amd64) arch=amd64 ;;
    aarch64|arm64) arch=arm64 ;;
    *) printf 'unsupported architecture: %s\n' "$arch" >&2; exit 2 ;;
esac

file="orikctl-linux-$arch"
printf '>>> downloading %s/%s\n' "$BASE_URL" "$file"

if [ "$DRY_RUN" -eq 1 ]; then
    exit 0
fi

if [ "$(id -u)" -ne 0 ]; then
    printf 'run with sudo: curl -fsSL <install.sh> | sudo bash -s -- --base-url <release-dir>\n' >&2
    exit 2
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl -fsSL --max-time 300 "$BASE_URL/$file" -o "$tmp/$file"
curl -fsSL --max-time 60 "$BASE_URL/SHA256SUMS" -o "$tmp/SHA256SUMS"

expected="$(awk -v f="$file" '$2 == f {print $1}' "$tmp/SHA256SUMS")"
[ -n "$expected" ] || { printf 'no checksum for %s in SHA256SUMS\n' "$file" >&2; exit 1; }
actual="$(hash_of "$tmp/$file")"
[ "$expected" = "$actual" ] || { printf 'checksum mismatch\n' >&2; exit 1; }

install -m 0755 "$tmp/$file" /usr/local/bin/orikctl
printf '>>> installed /usr/local/bin/orikctl (%s)\n' "$(/usr/local/bin/orikctl --version)"

if [ "$RUN" -eq 0 ]; then
    exit 0
fi

target="${SUDO_USER:-}"
if [ -z "$target" ] || [ "$target" = "root" ] || ! id -u "$target" >/dev/null 2>&1; then
    printf '>>> installed; run "orikctl" as the deploy user to finish\n'
    exit 0
fi
if [ ! -r /dev/tty ]; then
    printf '>>> no terminal; run "orikctl" as %s\n' "$target"
    exit 0
fi

# The deploy user's sudo prompt happens here, before the full-screen UI owns the
# terminal. SUDO_* is stripped so the engine treats that user as RUN_USER and
# keeps its state under that user's home.
printf '>>> installing the root helpers as %s\n' "$target"
if ! sudo -u "$target" -H env -u SUDO_USER -u SUDO_UID -u SUDO_GID \
    /usr/local/bin/orikctl helpers --yes </dev/tty >/dev/tty 2>&1; then
    printf '>>> helpers failed; run "orikctl helpers --yes" as %s later\n' "$target"
fi

# Prove sudo works as the deploy user, not as root: the TUI's clone and install
# paths use sudo -n, and a prompt behind the alt-screen would deadlock the UI.
if ! sudo -u "$target" -H env -u SUDO_USER -u SUDO_UID -u SUDO_GID \
    sudo -n true </dev/tty >/dev/tty 2>&1; then
    printf '>>> sudo is not available non-interactively for %s; run "orikctl helpers --yes" as that user\n' "$target" >&2
    exit 1
fi

rm -rf "$tmp"
trap - EXIT
printf '>>> starting orikctl as %s\n' "$target"
exec sudo -u "$target" -H env -u SUDO_USER -u SUDO_UID -u SUDO_GID \
    /usr/local/bin/orikctl </dev/tty >/dev/tty 2>&1
