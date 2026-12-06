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

# Helpers are a root action. Run the tool as root with SUDO_USER set and a
# throwaway state dir: no nested sudo prompt, and the deploy user's home is
# untouched by root-owned files.
helper_state="$(mktemp -d)"
printf '>>> installing the root helpers for %s\n' "$target"
if ! env SUDO_USER="$target" ORIKCTL_STATE="$helper_state" \
    /usr/local/bin/orikctl helpers --yes </dev/tty >/dev/tty 2>&1; then
    printf '>>> helpers failed; run "orikctl helpers --yes" as %s\n' "$target"
fi
rm -rf "$helper_state"

# A piped installer (curl | sudo bash) has no terminal on stdin, so it cannot
# host a password prompt. Finish cleanly and name the next command instead of
# waiting forever on input that can never arrive.
if [ ! -t 0 ]; then
    printf '>>> installed. The TUI needs a terminal: run "sudo -v && orikctl".\n'
    exit 0
fi
if [ ! -r /dev/tty ]; then
    printf '>>> no terminal; run "sudo -v && orikctl" as %s\n' "$target"
    exit 0
fi

# Cache sudo for the deploy user with a prompt that is actually visible here,
# not inside a piped child. If it does not stick, the TUI's E key repeats it
# with the screen suspended.
printf '>>> sudo password for %s (one prompt)\n' "$target"
sudo -u "$target" -H sudo -v </dev/tty >/dev/tty 2>&1 \
    || printf '>>> sudo not cached; press E in the TUI when it asks\n'

if ! sudo -u "$target" -H env -u SUDO_USER -u SUDO_UID -u SUDO_GID \
    sudo -n true </dev/tty >/dev/tty 2>&1; then
    printf '>>> sudo is not cached for %s; press E in the TUI when it asks\n' "$target"
fi

rm -rf "$tmp"
trap - EXIT
printf '>>> starting orikctl as %s\n' "$target"
exec sudo -u "$target" -H env -u SUDO_USER -u SUDO_UID -u SUDO_GID \
    /usr/local/bin/orikctl </dev/tty >/dev/tty 2>&1
