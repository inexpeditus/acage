#!/usr/bin/env bash
# Shared helpers. Sourced by acage; do not run directly.

# All messages go to stderr, so functions whose stdout is captured stay clean.
log()  { printf '\033[1;34m==>\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

# term_safe -> stdin without control characters (tabs and newlines kept), for
# printing text the cage wrote: escape sequences in it could otherwise drive
# your terminal.
term_safe() { LC_ALL=C tr -d '\000-\010\013-\037\177'; }
interactive() { [ -t 0 ]; }

# run CMD... -> runs a state-changing command, printing it first with
# --verbose (VERBOSE=1), so you can see exactly what acage does.
run() {
  [ "${VERBOSE:-0}" != 1 ] || printf '\033[1;36m[run]\033[0m %s\n' "$*" >&2
  "$@"
}

# Like run, but through sudo when the pool is root-owned (libvirt backend).
prun() {
  if [ "$POOL_ROOT" = 1 ]; then run sudo "$@"; else run "$@"; fi
}

# libvirt_usable -> this host can run libvirt cages, and the libvirt daemon
# answers without root. stdin is closed so virsh can't ask for a password.
libvirt_usable() {
  local c
  [ "$(uname -m)" = x86_64 ] || return 1
  for c in virsh qemu-img perl sudo; do command -v "$c" >/dev/null || return 1; done
  virsh -c qemu:///system net-list --name </dev/null 2>/dev/null | grep -qx default
}

need() { command -v "$1" >/dev/null || die "$1 is required${2:+ ($2)}"; }

# host_user -> your username here, lowercased: the default account name in a VM.
host_user() { id -un | tr 'A-Z' 'a-z'; }

# refuse_private_path PATH VERB -> dies if PATH (absolute, symlinks resolved)
# is /, your home or a folder holding it, or a folder of credentials, so it is
# never handed to the agent. VERB names the action in the message.
refuse_private_path() {
  local d=$1 home
  home=$(cd "$HOME" && pwd -P)
  [ "$d" != / ] || die "Refusing to $2 /"
  case "$home/" in
    "$d"/*) die "Refusing to $2 '$d': it is your home folder or contains it" ;;
  esac
  case "$d/" in
    "$home"/.ssh/*|"$home"/.gnupg/*|"$home"/.aws/*|"$home"/.azure/*|"$home"/.kube/*|"$home"/.docker/*|"$home"/.password-store/*|"$home"/.config/gcloud/*)
      die "Refusing to $2 '$d': it holds credentials" ;;
  esac
}

# Plain (not secure boot) UEFI firmware, as code:vars pairs, for the layouts of
# Arch, Debian/Ubuntu and Fedora; 4M builds first.
UEFI_X86_64="/usr/share/edk2/x64/OVMF_CODE.4m.fd:/usr/share/edk2/x64/OVMF_VARS.4m.fd
/usr/share/OVMF/OVMF_CODE_4M.fd:/usr/share/OVMF/OVMF_VARS_4M.fd
/usr/share/qemu/edk2-x86_64-code.fd:/usr/share/qemu/edk2-i386-vars.fd
/usr/share/OVMF/OVMF_CODE.fd:/usr/share/OVMF/OVMF_VARS.fd
/usr/share/edk2/ovmf/OVMF_CODE.fd:/usr/share/edk2/ovmf/OVMF_VARS.fd"
UEFI_AARCH64="/usr/share/qemu/edk2-aarch64-code.fd:/usr/share/qemu/edk2-arm-vars.fd
/usr/share/AAVMF/AAVMF_CODE.fd:/usr/share/AAVMF/AAVMF_VARS.fd
/usr/share/edk2/aarch64/QEMU_CODE.fd:/usr/share/edk2/aarch64/QEMU_VARS.fd"

# uefi_firmware PAIRS -> sets FW_CODE/FW_VARS to the first pair in PAIRS (one
# per line) that is installed.
uefi_firmware() {
  local pair
  while IFS= read -r pair; do
    FW_CODE=${pair%%:*} FW_VARS=${pair#*:}
    [ -f "$FW_CODE" ] && [ -f "$FW_VARS" ] && return 0
  done <<<"$1"
  die "No UEFI firmware for $IMAGE_ARCH found (Debian: apt install ovmf; Arch: pacman -S edk2-ovmf)"
}

# wait_stopped VM -> waits up to a minute for VM to power off; false if it didn't.
wait_stopped() {
  local n
  echo -n "Waiting for $1 to shut down" >&2
  for n in $(seq 1 30); do
    backend_running "$1" || { echo >&2; return 0; }
    echo -n "." >&2; sleep 2
  done
  echo >&2
  return 1
}

# Host tool checks are collected so every missing one is reported at once, with
# an install hint, instead of failing a command at a time. want() records a
# missing tool (deduplicated); report_missing() prints them all and exits.
MISSING_DEPS=()
want() {
  command -v "$1" >/dev/null 2>&1 && return 0
  case " ${MISSING_DEPS[*]} " in *" $1 "*) ;; *) MISSING_DEPS+=("$1") ;; esac
}

# Package that provides CMD on package manager MGR (apt or pacman); CMD itself
# when the names match or the manager is unknown.
dep_pkg() {
  case "$1" in
    qemu-img)       [ "$2" = apt ] && echo qemu-utils || echo qemu-img ;;
    qemu-system-*)  [ "$2" = apt ] && echo qemu-system-x86 || echo qemu-base ;;
    xorriso)        [ "$2" = apt ] && echo xorriso || echo libisoburn ;;
    virsh)          [ "$2" = apt ] && echo libvirt-daemon-system || echo libvirt ;;
    gpg)            echo gnupg ;;
    setsid)         echo util-linux ;;
    wl-paste|wl-copy) echo wl-clipboard ;;
    ssh|ssh-keygen) [ "$2" = apt ] && echo openssh-client || echo openssh ;;
    *)              echo "$1" ;;
  esac
}

# If want() found anything missing, list it all with one install command.
report_missing() {
  [ ${#MISSING_DEPS[@]} -eq 0 ] && return 0
  local mgr="" cmd pkgs="" seen=" " p
  command -v apt-get >/dev/null 2>&1 && mgr=apt || { command -v pacman >/dev/null 2>&1 && mgr=pacman; } || true
  for cmd in "${MISSING_DEPS[@]}"; do
    p=$(dep_pkg "$cmd" "$mgr")
    case "$seen" in *" $p "*) ;; *) pkgs+="$p "; seen+="$p " ;; esac
  done
  warn "missing host tools: ${MISSING_DEPS[*]}"
  case "$mgr" in
    apt)    die "install them with: sudo apt install ${pkgs% }" ;;
    pacman) die "install them with: sudo pacman -S ${pkgs% }" ;;
    *)      die "install the packages that provide them, then run acage again" ;;
  esac
}

is_uint() { [[ "$1" =~ ^[1-9][0-9]*$ ]]; }
is_yes() { case "$1" in [yY]*) return 0 ;; *) return 1 ;; esac; }

sha512_of() { sha512sum "$1" | awk '{print $1}'; }

# ask VAR "Prompt" default -> prints the prompt with [default], empty input keeps it
ask() {
  local __var=$1 prompt=$2 def=${3:-} reply=""
  read -rp "$prompt${def:+ [$def]}: " reply || true
  printf -v "$__var" '%s' "${reply:-$def}"
}

# yesno "Prompt" default(y|n)  -> returns 0 for yes; no input means the default
yesno() {
  local prompt=$1 def=${2:-y} reply="" hint="[Y/n]"
  [ "$def" = n ] && hint="[y/N]"
  read -rp "$prompt $hint " reply || true
  is_yes "${reply:-$def}"
}

# ask_password VAR "Prompt" -> asks twice (hidden) and stores a SHA-512 crypt
# hash in VAR; the plain password never leaves this function.
ask_password() {
  local __var=$1 prompt=$2 pw pw2
  need openssl "to hash the password"
  while :; do
    read -rsp "$prompt: " pw; echo >&2
    read -rsp "Again: " pw2; echo >&2
    [ "$pw" = "$pw2" ] || { echo "Passwords differ; try again." >&2; continue; }
    [ -n "$pw" ] || { echo "Empty password; try again." >&2; continue; }
    break
  done
  printf -v "$__var" '%s' "$(printf '%s' "$pw" | openssl passwd -6 -stdin)"
  pw=""; pw2=""
}
