#!/usr/bin/env bash
# Alpine-specific pieces: where the image comes from, how it is signed, and
# which packages the guest gets. Sourced by acage.
#
# Alpine's official UEFI "cloudinit" qcow2 is a ready-made disk (no cloud
# provider involved). It is signed by Alpine's cloud-image key, whose
# fingerprint is published at https://alpinelinux.org/cloud/ and which ships
# with acage as share/image-signing.asc.

ALPINE_MIRROR=https://dl-cdn.alpinelinux.org/alpine
ALPINE_IMAGE_KEY_FPR=F26ADFADBAE702EF7AF637459DA7EF23BFFCDF22   # Tomalok, Alpine cloud images
ALPINE_IMAGE_KEY_URL=https://alpinelinux.org/cloud/

alpine_image_shell()         { echo /bin/ash; }   # bash is not installed by default
alpine_base_packages()       { echo "git openssh nodejs npm tmux vim acl"; }
alpine_doas_packages()       { echo doas; }
alpine_image_cloudinit_extra() { echo "package_update: true"; }

# alpine_latest_image_name ARCH < index.html -> newest matching image file name.
alpine_latest_image_name() {
  grep -oE "generic_alpine-[0-9]+\.[0-9]+\.[0-9]+-$1-uefi-cloudinit-r[0-9]+\.qcow2" \
    | sort -uV | tail -1
}

# alpine_find_image ARCH TMPDIR -> sets ALPINE_IMAGE_BASE and ALPINE_IMAGE_NAME
# to the newest published image. A new Alpine release can come out before its
# cloud images, so when latest-stable has none the newest four release branches
# (about what Alpine still supports) are tried. Returns 1 when Alpine can't be
# reached, 2 when no branch has an image.
alpine_find_image() {
  local arch=$1 tmp=$2 v branches=""
  ALPINE_IMAGE_BASE="" ALPINE_IMAGE_NAME=""
  alpine_branch_image latest-stable "$arch" "$tmp" && return 0
  curl -fsSL --max-time 30 -o "$tmp/branches.html" "$ALPINE_MIRROR/" 2>/dev/null || return 1
  branches=$(grep -oE 'v[0-9]+\.[0-9]+/' "$tmp/branches.html" | tr -d / | sort -uVr | head -4) || true
  for v in $branches; do
    alpine_branch_image "$v" "$arch" "$tmp" || continue
    log "Alpine's latest release has no VM image yet; using Alpine $v"
    return 0
  done
  return 2
}

# alpine_branch_image BRANCH ARCH TMPDIR -> like alpine_find_image, for one branch.
alpine_branch_image() {
  local base=$ALPINE_MIRROR/$1/releases/cloud name
  rm -f "$3/index.html"
  curl -fsSL --max-time 30 -o "$3/index.html" "$base/" 2>/dev/null || return 1
  name=$(alpine_latest_image_name "$2" <"$3/index.html") || return 1
  [ -n "$name" ] || return 1
  ALPINE_IMAGE_BASE=$base ALPINE_IMAGE_NAME=$name
}

# Images are cached under their own versioned Alpine file name, so a new
# release lands beside the old one and the version is visible in the name.
# alpine_cached_image ARCH -> newest cached image for ARCH, or nothing.
alpine_cached_image() {
  # The leading '|| true' keeps an empty cache from tripping set -o pipefail.
  { ls -1 "$IMAGE_CACHE"/generic_alpine-*-"$1"-uefi-cloudinit-r*.qcow2 2>/dev/null || true; } | sort -V | tail -1
}

# alpine_harness_tag HARNESS_CSV -> the harness set, deduped and sorted, joined
# with '+', or 'none'. Used to name a golden image for exactly that set.
alpine_harness_tag() {
  local t
  t=$(printf '%s\n' "${1//,/ }" | tr ' ' '\n' | awk 'NF' | sort -u | paste -sd+ -)
  printf '%s' "${t:-none}"
}

# A golden image is a flattened base with the packages and harness(es)
# pre-installed, so a create from it skips the apk/npm work (see 'acage bake').
# Its file name says what it was made from: the Alpine image, the harness set, a
# fingerprint of everything the bake installs, and the date.
GOLDEN_MAX_DAYS=14

# alpine_golden_prefix ARCH HARNESS_CSV -> the path, without the date, of a golden
# image that matches what a bake would make now; nothing if no base is cached.
alpine_golden_prefix() {
  local base tag fp
  base=$(alpine_cached_image "$1"); [ -n "$base" ] || return 0
  tag=$(alpine_harness_tag "$2")
  fp=$(HARNESS=${tag//+/,}; cloudinit_bake_userdata | sha256sum | cut -c1-12)
  echo "$IMAGE_CACHE/golden-$(basename "$base" .qcow2)__${tag}__$fp"
}

# alpine_golden_name ARCH HARNESS_CSV -> the path a bake made today gets.
alpine_golden_name() {
  local prefix; prefix=$(alpine_golden_prefix "$1" "$2")
  [ -z "$prefix" ] || echo "${prefix}__$(date +%Y%m%d).qcow2"
}

# alpine_cached_golden ARCH HARNESS_CSV -> the newest matching golden image.
alpine_cached_golden() {
  local prefix f newest=""
  prefix=$(alpine_golden_prefix "$1" "$2"); [ -n "$prefix" ] || return 0
  for f in "${prefix}"__[0-9]*.qcow2; do [ ! -f "$f" ] || newest=$f; done
  [ -z "$newest" ] || echo "$newest"
}

# alpine_golden_old FILE -> true when FILE was baked over GOLDEN_MAX_DAYS ago.
alpine_golden_old() {
  local d=${1##*__}; d=${d%.qcow2}
  [ $(( ($(date +%s) - $(date -d "$d" +%s)) / 86400 )) -gt "$GOLDEN_MAX_DAYS" ]
}

# alpine_golden_files ARCH -> every golden image for ARCH, current or not.
alpine_golden_files() {
  local f
  for f in "$IMAGE_CACHE"/golden-generic_alpine-*-"$1"-uefi-cloudinit-r*__*.qcow2; do
    [ ! -f "$f" ] || echo "$f"
  done
}

# alpine_golden_tag FILE -> its harness set, as alpine_harness_tag writes it.
alpine_golden_tag() {
  local t; t=$(basename "$1" .qcow2); t=${t#*__}
  echo "${t%%__*}"
}

# alpine_golden_outdated ARCH HARNESS_CSV -> true if there are golden images for
# this harness set, but they were made from another Alpine image or package list.
alpine_golden_outdated() {
  local f tag; tag=$(alpine_harness_tag "$2")
  [ -z "$(alpine_cached_golden "$1" "$2")" ] || return 1
  while IFS= read -r f; do
    [ "$(alpine_golden_tag "$f")" != "$tag" ] || return 0
  done < <(alpine_golden_files "$1")
  return 1
}

# alpine_prune_golden ARCH -> deletes the golden images for ARCH that new cages
# no longer use and no VM is built on.
alpine_prune_golden() {
  local f tag
  while IFS= read -r f; do
    tag=$(alpine_golden_tag "$f")
    [ "$f" != "$(alpine_cached_golden "$1" "${tag//+/,}")" ] || continue
    if image_base_in_use "$f"; then
      log "Keeping $(basename "$f"): a VM still overlays it"
    else
      rm -f "$f" && log "Removed the outdated golden image $(basename "$f")"
    fi
  done < <(alpine_golden_files "$1")
}

# alpine_prune_cache ARCH KEEP -> deletes cached images for ARCH other than KEEP.
alpine_prune_cache() {
  local arch=$1 keep=$2 f
  for f in "$IMAGE_CACHE"/generic_alpine-*-"$arch"-uefi-cloudinit-r*.qcow2; do
    [ -e "$f" ] || continue
    [ "$(basename "$f")" = "$keep" ] && continue
    if image_base_in_use "$f"; then
      log "Keeping $(basename "$f"): a VM still overlays it"
    else
      rm -f "$f" && log "Removed the older cached image $(basename "$f")"
    fi
  done
}

# alpine_image_ensure ARCH -> makes sure the latest Alpine image is cached,
# downloading and verifying it only when a newer one is published. Prints the
# cached path on stdout. Falls back to the newest cached image when Alpine
# can't be reached or offers nothing newer. The cache is $IMAGE_CACHE, owned by you (no sudo).
alpine_image_ensure() {
  local arch=$1 tmp name cached want got rc=0
  if dry; then
    run curl -fsSL "$ALPINE_MIRROR/latest-stable/releases/cloud/ (pick the newest generic_alpine-*-$arch-uefi-cloudinit-r*.qcow2)"
    echo "(dry-run) would reuse it from $IMAGE_CACHE if already there, else download and verify it" >&2
    echo "$IMAGE_CACHE/generic_alpine-<latest>-$arch-uefi-cloudinit-r0.qcow2"
    return
  fi
  need curl; need gpg
  mkdir -p "$IMAGE_CACHE"
  tmp=$IMG_TMP
  log "Resolving the latest Alpine UEFI cloud image ($arch)"
  cached=$(alpine_cached_image "$arch")
  alpine_find_image "$arch" "$tmp" || rc=$?
  if [ "$rc" != 0 ]; then
    if [ "$rc" = 1 ]; then want="Could not reach Alpine"; else want="Alpine has no VM image for $arch right now"; fi
    [ -n "$cached" ] || die "$want, and no image is cached"
    warn "$want; using the cached image $(basename "$cached")"
    echo "$cached"; return
  fi
  name=$ALPINE_IMAGE_NAME
  [[ "$name" =~ ^generic_alpine-[0-9]+\.[0-9]+\.[0-9]+-$arch-uefi-cloudinit-r[0-9]+\.qcow2$ ]] \
    || die "Could not determine the Alpine image name (got '$name')"
  # Never go back to an older image than the one already here.
  if [ -n "$cached" ] && [ "$(printf '%s\n' "$name" "$(basename "$cached")" | sort -V | tail -1)" != "$name" ]; then
    log "The cached image $(basename "$cached") is newer than what Alpine offers; using it"
    echo "$cached"; return
  fi
  if [ -e "$IMAGE_CACHE/$name" ]; then
    log "$name is already downloaded and verified"
    echo "$IMAGE_CACHE/$name"; return
  fi
  echo "Latest: $name" >&2
  curl -fsSL --max-time 30 -o "$tmp/img.sha512" "$ALPINE_IMAGE_BASE/$name.sha512" || die "Could not fetch the checksum"
  curl -fsSL --max-time 30 -o "$tmp/img.asc" "$ALPINE_IMAGE_BASE/$name.asc" || die "Could not fetch the signature"
  want=$(awk '{print $1; exit}' "$tmp/img.sha512")
  [[ "$want" =~ ^[0-9a-f]{128}$ ]] || die "Unexpected checksum file format"

  log "Downloading $name"
  curl -fL --retry 3 -o "$tmp/img" "$ALPINE_IMAGE_BASE/$name" || die "Download failed"

  log "Verifying checksum and signature"
  got=$(sha512_of "$tmp/img")
  [ "$got" = "$want" ] || die "SHA-512 mismatch; the download was discarded"
  image_verify_signature "$ALPINE_IMAGE_KEY_FPR" "$DATA_DIR/image-signing.asc" "$tmp/img.asc" "$tmp/img" \
    || die "Signature verification FAILED; the download was discarded"
  image_confirm_key "Alpine (cloud images)" "$ALPINE_IMAGE_KEY_FPR" "$ALPINE_IMAGE_KEY_URL" || die "Aborted; the download was discarded"
  # Move into place only once fully verified, so a cached file is always good.
  install -m 0644 "$tmp/img" "$IMAGE_CACHE/$name"
  log "Verified image cached at $IMAGE_CACHE/$name"
  alpine_prune_cache "$arch" "$name"
  alpine_prune_golden "$arch"
  echo "$IMAGE_CACHE/$name"
}
