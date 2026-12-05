#!/bin/bash

set -euo pipefail

# ensure that only system paths are searched for all the utilities
export PATH="/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/sbin:/usr/local/bin"

script_name=$(basename "$0")
default_for_arg="--for-email=sumwale@yahoo.com"
default_sig_arg="--without-signature"
default_compress_arg="--compression=bzip2"
skip_dearmor=false

output_arg="--output=-"
declare -a other_args
while [ "$#" -gt 0 ]; do
  case "$1" in
    --armor) skip_dearmor=true; shift ;;
    --output=*) output_arg="$1"; shift ;;
    --output)
      [ "$#" -le 1 ] && echo "$script_name: --output requires an argument" >&2 && exit 1
      output_arg="--output=$2"; shift; shift ;;
    --for*) default_for_arg=""; other_args+=("$1"); shift ;;
    --*sign*) default_sig_arg=""; other_args+=("$1"); shift ;;
    --compression*) default_compress_arg=""; other_args+=("$1"); shift ;;
    *) other_args+=("$1"); shift ;;
  esac
done

if [ "$skip_dearmor" = "true" ]; then
  sq encrypt $default_compress_arg $default_sig_arg $default_for_arg "$output_arg" "${other_args[@]}"
else
  sq encrypt $default_compress_arg $default_sig_arg $default_for_arg --output=- "${other_args[@]}" \
    | sq packet dearmor "$output_arg"
fi
