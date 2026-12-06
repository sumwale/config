#!/bin/bash

# Companion script for sq-pgp-yubikey-store.sh that constructs the password from the
# stored secret, salt and related information for a given "relying party ID" which
# is the same as the <ID> provided when storing the credentials.

set -euo pipefail

# ensure that only system paths are searched for all the utilities
export PATH="/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/sbin:/usr/local/bin"
umask 077

[ "$#" -ne 1 ] && echo "Usage: $(basename "$0") <ID>" >&2 && exit 1

# ykman might be in $HOME/.local/bin
YKMAN=ykman
if ! command -v ykman >/dev/null 2>&1; then
  YKMAN="$HOME/.local/bin/ykman"
  [ ! -x "$YKMAN" ] && echo "ykman not found" >&2 && exit 1
fi

relying_party="$1"  # ID used to identify a matching non-resident credential
# depends on yubikeys since it accesses PIV blobs at specific addresses, hence the grep
if ! yubikey_dev=$(fido2-token -L | grep -m1 "vendor=0x1050" | cut -d: -f1) \
    || [ -z "$yubikey_dev" ]; then
  echo -e "No yubikey found!" >&2 && exit 2
fi

echo -n "Enter PIN for $yubikey_dev (no touch): "
read -rs fido2_pin
echo
if ! readarray -t meta < <("$YKMAN" piv objects export --pin "$fido2_pin" 5f00ff -); then
  echo "Failed to read metadata" >&2 && exit 2
fi
[ ${#meta[@]} -ne 4 ] && echo "Unexpected metadata!" >&2 && exit 2
# Input: client data hash, RP ID, credential ID, salt
assert_output=$(printf '%s\n' "$(openssl rand -base64 32)" "$relying_party" \
  "${meta[1]}" "${meta[2]}" | fido2-assert -G -h -v "$yubikey_dev")
[ "$(wc -l <<< "$assert_output")" -ne 5 ] && echo "Unexpected assertion output" >&2 && exit 3
hmac_secret=$(tail -n 1 <<< "$assert_output")
unset assert_output

# XOR two base64-encoded 32-byte values
function xor32() {
  result=
  hex1=$(base64 -d <<< "$1" | xxd -p -c 64)
  hex2=$(base64 -d <<< "$2" | xxd -p -c 64)
  for ((i = 0; i < 64; i += 2)); do
    result+=$(printf '%02x' $((0x${hex1:i:2} ^ 0x${hex2:i:2})))
  done
  xxd -r -p <<< "$result" | base64
}

printf '%s' "$(xor32 "$hmac_secret" "${meta[3]}")"
