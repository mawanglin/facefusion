#!/bin/bash
set -eu
user="$1"
IFS= read -r password || [ -n "${password}" ]

hash="$(printf '%s\n' "${password}" | "$(dirname "$0")/launch.sh" exec openssl passwd -6 -stdin)"
[ -n "${hash}" ] || { echo "openssl passwd failed" >&2; exit 1; }

file="${TRIM_PKGVAR:?}/home/.htpasswd"
umask 077
printf '%s:%s\n' "${user}" "${hash}" > "${file}.tmp"
mv -f "${file}.tmp" "${file}"
