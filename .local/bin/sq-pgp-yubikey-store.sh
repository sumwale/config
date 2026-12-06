#!/bin/bash

# This script generates a random password for a given sequoia-sq compliant PQC key file,
# stores that in a yubikey's FIDO2 hmac-secret, creates a key file with that password,
# then splits and stores the new key file itself in the PIV blob store area.
#
# An SHA256 file for the key file is also generated which must be stored elsewhere for
# verification later when the key file is extracted, and the password itself should also
# be stored secured somewhere in case the yubikey has to be reset (or in a backup yubikey).

set -euo pipefail

# ensure that only system paths are searched for all the utilities
export PATH="/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/sbin:/usr/local/bin"
umask 077

read_pass=false
if [ "$1" = "--read-pass" ]; then
  read_pass=true
  shift
fi

[ "$#" -ne 2 ] && echo "Usage: $(basename "$0") [--read-pass] <ID> <key file>" >&2 && exit 1

relying_party="$1"  # ID used to identify a matching non-resident credential
pgp_keyfile="$2"
user_name=sq-user  # does not matter for non-resident keys

fg_red='\033[31m'
fg_green='\033[32m'
fg_orange='\033[33m'
fg_cyan='\033[36m'
fg0='\033[00m'

# ykman might be in $HOME/.local/bin
YKMAN=ykman
if ! command -v ykman >/dev/null 2>&1; then
  YKMAN="$HOME/.local/bin/ykman"
  [ ! -x "$YKMAN" ] && echo -e "${fg_red}ykman not found$fg0" >&2 && exit 1
fi

# depends on yubikeys since it accesses PIV blobs at specific addresses, hence the grep
if ! yubikey_dev=$(fido2-token -L | grep -m1 "vendor=0x1050" | cut -d: -f1) \
    || [ -z "$yubikey_dev" ]; then
  echo -e "${fg_red}No yubikey found!$fg0" >&2 && exit 2
fi
tmp_dir=$(mktemp -d tmp-sq-yubikey.XXXXXXXXXX)

trap 'rm -rf "$tmp_dir"' EXIT
# also handle user interrupts
trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM

echo -en "${fg_orange}WARNING: This replaces any existing $relying_party non-resident" \
  "credential and overwrites all PIV blobs in the first yubikey. Continue (YES/no)?$fg0 "
read -r resp
[ "$resp" != "YES" ] && exit 2

function rand32() {
  openssl rand -base64 32
}

out_dir=$(mktemp -d sq-pgp-data.XXXXXX)
key_file=sq-key.pgp
enc_pwd="$out_dir/sq-key-passwd.pgp"
echo -e "${fg_cyan}Created $out_dir to store the new key, encrypted password and sha256 files$fg0"
if [ "$read_pass" = true ]; then
  echo -en "${fg_green}Enter the password to use for the key:$fg0 "
  read -rs key_passwd
  echo
  echo -en "${fg_green}Enter the path of the compressed key file:$fg0 "
  read -r gz_key_file
else
  key_passwd=$(rand32)
  gz_key_file="$out_dir/$key_file.gz"
  sq key password --cert-file "$pgp_keyfile" --new-password-file <(printf '%s' "$key_passwd") \
    --output "$out_dir/$key_file"
  sq packet dearmor "$out_dir/$key_file" | gzip -9n -c - > "$gz_key_file"
fi
# encrypt the password with the old key file and store in a temporary file for the user
sq encrypt --quiet --without-signature --compression zlib --for-file "$pgp_keyfile" \
  <<< "$key_passwd" | sq packet dearmor > "$enc_pwd"
echo -e "${fg_cyan}Password encrypted with $pgp_keyfile stored in $enc_pwd$fg0"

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

echo -e "${fg_green}Creating credential (requires PIN and touch)$fg0\n"
fido2_creds=$(printf '%s\n' "$(rand32)" "$relying_party" "$user_name" \
  "$(printf '%s' "$user_name" | base64)" | fido2-cred -M -h -v -c 3 "$yubikey_dev" | sed -n 5p)
salt=$(rand32)
echo -e "${fg_green}Deriving secret (requires PIN and touch)$fg0\n"
assert_output=$(printf '%s\n' "$(rand32)" "$relying_party" \
  "$fido2_creds" "$salt" | fido2-assert -G -h -v "$yubikey_dev")
[ "$(wc -l <<< "$assert_output")" -ne 5 ] && \
  echo -e "${fg_red}Unexpected assertion output$fg0" >&2 && exit 3
hmac_derived=$(xor32 "$key_passwd" "$(tail -n 1 <<< "$assert_output")")
unset key_passwd assert_output

# store the key as chunks as well as meta-data like number of chunks, so that the
# password can be retrieved without any external files as well as the key itself
# can be reconstructed (apart from sha256 that needs to be stored separately for
#   verification later)
split -b 3046 -d "$gz_key_file" "$tmp_dir/key-chunk."
key_chunks=("$tmp_dir"/key-chunk.*)
n_chunks=${#key_chunks[@]}
[ "$n_chunks" -gt 16 ] && echo -e "${fg_red}Key needs $n_chunks chunks; limit is 16" >&2 && exit 3

echo -en "${fg_green}Enter PIN for $yubikey_dev:$fg0 "
read -rs fido2_pin
echo
printf '%s\n' "$n_chunks" "$fido2_creds" "$salt" "$hmac_derived" > "$tmp_dir/meta"
for ((i = 0; i < n_chunks; i++)); do
  echo "Copying key chunk $i to the yubikey"
  "$YKMAN" piv objects import --pin "$fido2_pin" "$(printf '5f00%02x' "$i")" "${key_chunks[$i]}"
done
echo "Copying meta-data to the yubikey"
"$YKMAN" piv objects import --pin "$fido2_pin" 5f00ff "$tmp_dir/meta"

# Read back and verify
echo -e "${fg_green}Reading back and verifying the key$fg0"
for ((i = 0; i < n_chunks; i++)); do
  "$YKMAN" piv objects export --pin "$fido2_pin" "$(printf '5f00%02x' "$i")" "$tmp_dir/chunk"
  cat "$tmp_dir/chunk" >> "$tmp_dir/$key_file.new.gz"
  rm -f "$tmp_dir/chunk"
done
cmp "$gz_key_file" "$tmp_dir/$key_file.new.gz"
"$YKMAN" piv objects export --pin "$fido2_pin" 5f00ff "$tmp_dir/meta.read"
unset fido2_pin
cmp "$tmp_dir/meta" "$tmp_dir/meta.read"

sha256sum "$gz_key_file" | cut -d' ' -f1 > "$out_dir/$key_file.gz.sha256"

echo -e "\n${fg_green}Done. Backup key, sha256 file and encrypted password are in $out_dir$fg0"
