#!/usr/bin/env bash
# Provision a self-signed certificate only for the local OpenSSL demos.
set -euo pipefail
case "${1:-}" in http|postgres|redis) demo=$1 ;; *) exit 2 ;; esac
kubectl_bin=${KUBECTL:-kubectl}
name="openssl-$demo"
ns=nefi-demo
if [[ -z $("$kubectl_bin" get namespace "$ns" --ignore-not-found -o name) ]]; then
    "$kubectl_bin" create namespace "$ns"
fi
if [[ -n $("$kubectl_bin" -n "$ns" get secret "$name-tls" --ignore-not-found -o name) ]]; then
    exit 0
fi
umask 077
dir=$(mktemp -d)
trap 'rm -f "$dir/tls.crt" "$dir/tls.key"; rmdir "$dir"' EXIT
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=$name-target" \
    -addext "subjectAltName=DNS:$name-target,DNS:$name-control,DNS:localhost" \
    -keyout "$dir/tls.key" -out "$dir/tls.crt"
"$kubectl_bin" -n "$ns" create secret generic "$name-tls" \
    --from-file="tls.crt=$dir/tls.crt" --from-file="tls.key=$dir/tls.key"
