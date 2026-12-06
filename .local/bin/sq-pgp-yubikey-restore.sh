#!/bin/bash

# Companion script for sq-pgp-yubikey-store.sh that reconstructs the secret PGP key
# stored in yubikey PIV data slots.

set -euo pipefail

# ensure that only system paths are searched for all the utilities
export PATH="/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/sbin:/usr/local/bin"
umask 077

[ "$#" -ne 1 ] && echo "Usage: $(basename "$0") <SHA256 of the compressed key>" >&2 && exit 1

# ykman might be in $HOME/.local/bin
YKMAN=ykman
if ! command -v ykman >/dev/null 2>&1; then
  YKMAN="$HOME/.local/bin/ykman"
  [ ! -x "$YKMAN" ] && echo "ykman not found" >&2 && exit 1
fi

expected_sha256="$1"
! [[ "$expected_sha256" =~ ^[0-9a-fA-F]{64}$ ]] && \
  echo "Argument not a valid SHA256: $expected_sha256" >&2 && exit 1
key_file=sq-key.pgp
out_key_file="sq-key-$(date +%s).asc"
[ -e "$out_key_file" ] && echo "Output key file $out_key_file already exists!" >&2 && exit 2
tmp_dir=$(mktemp -d tmp-sq-yubikey.XXXXXXXXXX)

trap 'rm -rf "$tmp_dir"' EXIT
# also handle user interrupts
trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM

# metadata is ASCII; first line is the chunk count
echo "Reading meta-data chunk from the yubikey"
IFS= read -r n_chunks < <("$YKMAN" piv objects export 5f00ff -)
[ "$n_chunks" -lt 1 -o "$n_chunks" -gt 16 ] && echo "Invalid chunk count: $n_chunks" >&2 && exit 2
for ((i = 0; i < n_chunks; i++)); do
  echo "Reading key chunk $i from the yubikey"
  "$YKMAN" piv objects export "$(printf '5f00%02x' "$i")" - >> "$tmp_dir/$key_file.gz"
done

printf "%s *$tmp_dir/$key_file.gz" "$expected_sha256" | sha256sum --quiet --check -
echo "SHA256 match successful"

echo -e '-----BEGIN PGP PRIVATE KEY BLOCK-----\n' > "$out_key_file"
gzip -d -c "$tmp_dir/$key_file.gz" | base64 -w 64 >> "$out_key_file"
echo -e '\n-----END PGP PRIVATE KEY BLOCK-----' >> "$out_key_file"

echo "Key (in ascii armor format) written to $out_key_file"
