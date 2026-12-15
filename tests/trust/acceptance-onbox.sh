#!/bin/sh
# platform: macOS-only -- runs on the 10.9 box, verifying TLS against ca-certs' compiled trust
# On-box trust acceptance -- run ON a 10.9 box with ca-certs installed (its compiled trust at
# /usr/local/mavergreen/ca-certs/var/trust) whose keychains trust ISRG Root X1 (as ultimate-hat's
# do). Go's verifier over ca-certs' compiled trust against real endpoints; SSL_CERT_FILE and
# SSL_CERT_DIR not honoured; and a program that calls SetFallbackRoots with
# GODEBUG=x509usefallbackroots=1, which must not displace the store. Keychain Access steps that
# need a human are in smoke-trust.sh.
#   usage: GOROOT=/path/to/goroot sh tests/trust/acceptance-onbox.sh   (e.g. /usr/local/mavergreen/go127)
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
goroot="${GOROOT:?set GOROOT to the installed toolchain to test, e.g. /usr/local/mavergreen/go127}"
trust=/usr/local/mavergreen/ca-certs/var/trust
[ -d "$trust" ] || { echo "FAIL: no $trust -- install ca-certs (which the pkg requires) first; without it Go uses Apple's verifier, which this does not test"; exit 1; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/accept.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
unset HTTPS_PROXY HTTP_PROXY ALL_PROXY GODEBUG SSL_CERT_FILE SSL_CERT_DIR
export GOROOT="$goroot" PATH="$goroot/bin:$PATH" GOCACHE="$tmp/gocache" GOPATH="$tmp/gopath" GOFLAGS=
mkdir -p "$tmp/vt" && cp "$here/verify_tls.go" "$tmp/vt/" && printf 'module vt\n\ngo 1.26\n' > "$tmp/vt/go.mod"
( cd "$tmp/vt" && go build -o "$tmp/verify_tls" . )
( cd "$here/setfallback" && go build -o "$tmp/setfallback" . )
( cd "$here/capture" && go build -o "$tmp/capture" . )

fail=0
check() { # label want(VERIFIED|REJECTED) substring command...
  label="$1" want="$2" sub="$3"; shift 3
  out="$("$@" 2>&1)" || true
  case "$out" in
    "$want"*"$sub"*) echo "ok   [$label]: $out" ;;
    *) echo "FAIL [$label]: want $want${sub:+ containing '$sub'}, got: $out"; fail=1 ;;
  esac
}
expect() { check "$1" "$2" "${3:-}" "$tmp/verify_tls" "$1"; }
expect https://valid-isrgrootx1.letsencrypt.org/ VERIFIED
expect https://valid-isrgrootx2.letsencrypt.org/ VERIFIED
expect https://expired.badssl.com/ REJECTED "expired"
expect https://wrong.host.badssl.com/ REJECTED "is valid for"
expect https://untrusted-root.badssl.com/ REJECTED "unknown authority"
# Go's verifier does no AIA fetching: a server that omits its intermediate fails (PORT.md invariant 8).
expect https://incomplete-chain.badssl.com/ REJECTED "unknown authority"

# SSL_CERT_FILE and SSL_CERT_DIR are not honoured on darwin (PORT.md invariant 5): capture untrusted-root.badssl.com's
# own root (as smoke-trust.sh's capture program does) and hand it in as the CA file and directory; the store still
# decides. verify_tls's go.mod says go 1.26, so this is also the x509sslcertoverrideplatform=0-by-default case.
mkdir -p "$tmp/cadir"
badssl_root="$tmp/cadir/badssl-root.pem"
"$tmp/capture" untrusted-root.badssl.com | awk '/BEGIN/{n++} n==2' > "$badssl_root"
if [ -s "$badssl_root" ]; then
  check "SSL_CERT_FILE ignored" REJECTED "unknown authority" env SSL_CERT_FILE="$badssl_root" "$tmp/verify_tls" https://untrusted-root.badssl.com/
  check "SSL_CERT_DIR ignored" REJECTED "unknown authority" env SSL_CERT_DIR="$tmp/cadir" "$tmp/verify_tls" https://untrusted-root.badssl.com/
else
  echo "FAIL [SSL_CERT_FILE ignored] could not capture untrusted-root.badssl.com's root"; fail=1
fi

# A program's SetFallbackRoots (an empty pool here), forced with x509usefallbackroots=1, does not displace the store
# (PORT.md invariant 5, patch 0017): upstream would verify against the empty pool and reject.
check "SetFallbackRoots, x509usefallbackroots=1" VERIFIED "" env GODEBUG=x509usefallbackroots=1 "$tmp/setfallback"
exit "$fail"
