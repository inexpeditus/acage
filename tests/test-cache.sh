#!/usr/bin/env bash
# Image cache (lib/alpine.sh): newest-wins, pruning, and the dry run.

mk_cached() { mkdir -p "$IMAGE_CACHE"; : >"$IMAGE_CACHE/generic_alpine-$1-$2-uefi-cloudinit-r$3.qcow2"; }

test_cached_image_empty() {
  load_libs
  assert_eq "$(alpine_cached_image x86_64)" ""
}

test_cached_image_picks_newest_version() {
  load_libs
  mk_cached 3.21.0 x86_64 0
  mk_cached 3.24.1 x86_64 0
  mk_cached 3.24.10 x86_64 0
  mk_cached 3.9.2 x86_64 1
  mk_cached 3.24.1 aarch64 0   # other arch, ignored
  assert_eq "$(basename "$(alpine_cached_image x86_64)")" generic_alpine-3.24.10-x86_64-uefi-cloudinit-r0.qcow2
  assert_eq "$(basename "$(alpine_cached_image aarch64)")" generic_alpine-3.24.1-aarch64-uefi-cloudinit-r0.qcow2
}

test_prune_keeps_only_the_named_image() {
  load_libs
  mk_cached 3.24.1 x86_64 0
  mk_cached 3.24.10 x86_64 0
  mk_cached 3.24.1 aarch64 0
  alpine_prune_cache x86_64 generic_alpine-3.24.10-x86_64-uefi-cloudinit-r0.qcow2 >/dev/null
  [ -e "$IMAGE_CACHE/generic_alpine-3.24.10-x86_64-uefi-cloudinit-r0.qcow2" ] || fail "kept image was deleted"
  [ ! -e "$IMAGE_CACHE/generic_alpine-3.24.1-x86_64-uefi-cloudinit-r0.qcow2" ] || fail "older image not pruned"
  # Another architecture is left alone.
  [ -e "$IMAGE_CACHE/generic_alpine-3.24.1-aarch64-uefi-cloudinit-r0.qcow2" ] || fail "pruned another arch"
}

test_prepare_disk_needs_a_cached_image() {
  load_libs qemu
  assert_fails "No Alpine image is cached" image_prepare_disk "$TMP/disk.qcow2"
}

test_image_dry_run_downloads_nothing() {
  acage_run image -n --backend qemu --pool-dir "$POOL"
  assert_rc 0
  assert_out "would reuse it from"
  [ ! -e "$XDG_CACHE_HOME/acage/images" ] || fail "dry run created the cache"
}

# fake_mirror -> a curl that serves files under $TMP/mirror, and 404s the rest.
fake_mirror() {
  load_libs
  IMG_TMP=$TMP/img; mkdir -p "$IMG_TMP" "$TMP/mirror"
  stub curl 'while [ $# -gt 1 ]; do [ "$1" != -o ] || out=$2; shift; done
f="'"$TMP"'/mirror/${1#https://dl-cdn.alpinelinux.org/alpine/}"
case "$f" in */) f=${f}index.html ;; esac
[ -f "$f" ] || exit 22
cp "$f" "$out"'
}
mk_branch() {
  mkdir -p "$TMP/mirror/$1/releases/cloud"
  echo "<a href=\"generic_alpine-$2-x86_64-uefi-cloudinit-r0.qcow2\">" >"$TMP/mirror/$1/releases/cloud/index.html"
}
mk_branch_list() { printf '<a href="%s/">\n' "$@" >"$TMP/mirror/index.html"; }

test_find_image_uses_latest_stable() {
  fake_mirror
  mk_branch latest-stable 3.24.1; mk_branch v3.23 3.23.5; mk_branch_list v3.23 v3.24
  alpine_find_image x86_64 "$IMG_TMP"
  assert_eq "$ALPINE_IMAGE_NAME" generic_alpine-3.24.1-x86_64-uefi-cloudinit-r0.qcow2
}

test_find_image_falls_back_to_the_newest_branch_with_one() {
  fake_mirror
  mk_branch v3.9 3.9.6; mk_branch v3.23 3.23.5; mk_branch v3.24 3.24.1
  mk_branch_list edge latest-stable v3.23 v3.24 v3.25 v3.9
  alpine_find_image x86_64 "$IMG_TMP" 2>/dev/null
  assert_eq "$ALPINE_IMAGE_NAME" generic_alpine-3.24.1-x86_64-uefi-cloudinit-r0.qcow2
  assert_eq "$ALPINE_IMAGE_BASE" https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/cloud
}

test_image_ensure_without_a_usable_image() {
  fake_mirror
  assert_fails "Could not reach Alpine, and no image is cached" alpine_image_ensure x86_64
  mk_branch_list v3.24 v3.25
  assert_fails "no VM image for x86_64 right now" alpine_image_ensure x86_64
  mk_cached 3.24.1 x86_64 0
  assert_eq "$(basename "$(alpine_image_ensure x86_64 2>/dev/null)")" generic_alpine-3.24.1-x86_64-uefi-cloudinit-r0.qcow2
}

test_image_ensure_never_goes_back_to_an_older_image() {
  fake_mirror
  mk_branch latest-stable 3.23.5
  mk_cached 3.24.1 x86_64 0
  assert_eq "$(basename "$(alpine_image_ensure x86_64 2>/dev/null)")" generic_alpine-3.24.1-x86_64-uefi-cloudinit-r0.qcow2
}

test_base_in_use_sees_running_vms_and_the_saved_qemu_pool() {
  load_libs
  mk_cached 3.24.1 x86_64 0
  local base=$IMAGE_CACHE/generic_alpine-3.24.1-x86_64-uefi-cloudinit-r0.qcow2
  mkdir -p "$TMP/qpool/vms/box"; : >"$TMP/qpool/vms/box/disk.qcow2"
  ! image_base_in_use "$base" || fail "an unrelated folder was scanned"
  config_set pool_dir_qemu "$TMP/qpool"
  # Like the real one, refuses a running VM's disk unless -U is given.
  stub qemu-img "case \"\$*\" in *-U*) echo '\"backing-filename\": \"$base\"' ;; *) exit 1 ;; esac"
  image_base_in_use "$base" || fail "the running VM's base wasn't seen"
  ! image_base_in_use "$base.other" || fail "another base counted as in use"
  stub qemu-img 'exit 1'
  image_base_in_use "$base.other" || fail "an unreadable disk must count as in use"
}
