#!/usr/bin/env bash
# Request a CSR for the existing GitHub key. No Apple resources are changed.
set -euo pipefail
umask 077
if [[ $# != 1 || $1 != *.certSigningRequest || -e $1 || -L $1 ]]; then
  echo "Pass a new output path ending in .certSigningRequest" >&2
  exit 2
fi

repo=K9i-0/sozoro
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Artifacts on this repository are public. Use an ephemeral recipient for
# transport so the operator alone can recover the certificate request.
openssl req -new -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=Temporary CSR recipient' \
  -keyout "$work/recipient.key" -out "$work/recipient.pem"
recipient="$(openssl x509 -in "$work/recipient.pem" -outform DER | openssl base64 -A)"
url="$(gh workflow run inspect-store-state.yml --repo "$repo" --ref main \
  -f platform=ios-renewal -f renewal_recipient="$recipient")"
if [[ ! $url =~ ^https://github\.com/K9i-0/sozoro/actions/runs/([0-9]+)$ ]]; then
  echo "No run URL returned. Use a current GitHub CLI." >&2
  exit 1
fi
run_id="${BASH_REMATCH[1]}"
echo "$url"
gh run watch "$run_id" --repo "$repo" --exit-status --compact --interval 10
gh run download "$run_id" --repo "$repo" --name ios-renewal --dir "$work/download"
openssl smime -decrypt -binary -inform DER -in "$work/download/request.p7m" \
  -recip "$work/recipient.pem" -inkey "$work/recipient.key" -out "$work/request.pem"
openssl req -in "$work/request.pem" -verify -noout 2>&1 | grep -q 'verify OK'
set -o noclobber
openssl req -in "$work/request.pem" -outform PEM > "$1"
echo "Verified the shared certificate signing request at $1"
