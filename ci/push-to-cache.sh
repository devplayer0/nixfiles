#!/bin/sh
set -e

REMOTE_STORE=/var/lib/harmonia
SSH_HOST="harmonia@object-ctr.ams1.int.nul.ie"
SSH_KEY=/tmp/harmonia.key
STORE_URI="ssh-ng://$SSH_HOST?ssh-key=$SSH_KEY&remote-store=$REMOTE_STORE"

remote_cmd() {
  ssh -i "$SSH_KEY" "$SSH_HOST" env HOME=/run/harmonia NIX_REMOTE="$REMOTE_STORE" "$@"
}

# Profiles rooting cached paths: `nixfiles` for the CI build of `master`, `openwrt-feeds` for
# OpenWrt image sources cached when the feed pin moves.
PROFILES="nixfiles openwrt-feeds"

collect_garbage() {
  echo "Collecting garbage..."
  for profile in $PROFILES; do
    # Profile generations point into the logical /nix/store, so test the link itself.
    if remote_cmd test -L "$REMOTE_STORE/nix/var/nix/profiles/$profile"; then
      remote_cmd nix-env \
        -p "$REMOTE_STORE/nix/var/nix/profiles/$profile" \
        --delete-generations 60d
    fi
  done
  remote_cmd nix-collect-garbage
}

check_missing() {
  remote_cmd xargs -r -0 nix-store --check-validity --print-invalid
}

update_profile() {
  profile="$1"
  case " $PROFILES " in
    *" $profile "*) ;;
    *)
      echo "Unknown cache profile: $profile" >&2
      exit 1
      ;;
  esac

  echo "Importing link farm..."
  farm=$(remote_cmd nix-store --import)
  if [ -z "$farm" ]; then
    echo "nix-store --import returned no store path" >&2
    exit 1
  fi

  echo "Updating profile $profile to $farm..."
  remote_cmd nix-env -p "$REMOTE_STORE/nix/var/nix/profiles/$profile" --set "$farm" </dev/null
}

umask_old=$(umask)
umask 0066
echo "$HARMONIA_SSH_KEY" | base64 -d > "$SSH_KEY"
umask "$umask_old"

mkdir -p ~/.ssh
cp ci/known_hosts ~/.ssh/

case "${1-}" in
  --gc)
    collect_garbage
    exit
    ;;
  --check-missing)
    check_missing
    exit
    ;;
  --update-profile)
    update_profile "${2:?--update-profile needs a profile name}"
    exit
    ;;
esac

echo "Pushing $# path(s) to cache..."
nix copy --no-check-sigs --to "$STORE_URI" "$@"
