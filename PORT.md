# PORT.md — what this port carries, and why

Go upstream does not support Mac OS X 10.9. This port carries changes to make it build and run
there. **This file is the authority for why each one exists.** Design specs are history; if a spec
and this file disagree, this file wins, and the change to it goes in the same commit as the code.

Before changing or dropping any carried change during a port to a new Go minor: read its entry.
"Upstream changed this area" is a reason to re-read, never a reason to drop.

## Trust invariants (crypto/x509 and crypto/tls on darwin)

From golang-port 2.0.0, Go trusts ca-certs' compiled trust. **golang-port's `PORT.md` is the authority** for these
invariants (its "Trust invariants" section, the same numbers); ca-certs' consumer contract (`tests/trust-cases/CONSUMER.md`
and `README`, installed at `/usr/local/mavergreen/ca-certs/share/ca-certs/trust-cases/`) is the specification, and its
consumer table is the acceptance test: golang-port's `tests/trust-static.sh` runs it in this line's Linux build job, and
check 2 of its `tests/on-target/run.sh` runs the installed one on 10.9. Tests named `TestCompiledTrust*`,
`TestDenyProbe*` and the `crypto/internal/mavergreentrust` tests pin the rest. These change only through a trust-policy
brainstorm, never inside a port.

1. **Go trusts exactly what ca-certs' trust compiler writes**: the anchors of
   `/usr/local/mavergreen/ca-certs/var/trust` (`uid/<uid>/current`, else `system/current`) are darwin's system roots,
   verified by Go's own verifier. Every verification resolves `current` again and reads one build start to finish, so a
   running program picks up a new ca-certs build at its next verification (golang-port 3.0.0).
2. **Deny vetoes.** A chain holding a denied certificate, or reaching a denied anchor, is dropped; a clean chain still
   verifies; with none left and a deny met (or found by the deny probe), the result is denied, never merely untrusted.
3. **A broken store trusts nothing**, caller-supplied `Roots`/`RootCAs` and pinned connections included, with one stderr
   line naming the file each time the process moves to a broken store; a repaired store is followed.
4. **No `var/trust` is upstream, and says so**: upstream's `systemPool` marker (Apple's verifier, on 10.9 through 0013),
   plus one stderr line saying ca-certs is not installed. Only `darwin && !ios`.
5. **Nothing displaces the store.** `SSL_CERT_FILE` and `SSL_CERT_DIR` are not honoured on darwin;
   `GODEBUG=x509usefallbackroots`, `GODEBUG=x509sslcertoverrideplatform` and `SetFallbackRoots` do not replace a ready or
   broken store (0017).
6. **crypto/tls checks what x509 cannot see, on both sides** (0022): an unparseable denied peer certificate fails denied,
   and a pinned connection gets the leaf veto and the broken-store failure first: a client with `InsecureSkipVerify` and a
   callback, or a server with `RequestClientCert` or `RequireAnyClientCert` and `VerifyPeerCertificate` or
   `VerifyConnection`. A server that verifies client certificates gets the x509 veto through `Verify`. A pinned session
   whose leaf is now denied, or whose store is now broken, is not resumed.
   x509 callers holding unparseable bytes get Go's parse error; the deny reason is reported on crypto/tls's path.
7. **Go has no DANE**; the pinned-key check is `TestCompiledTrustDANEAndPinLeaf`.
8. **Apple's verifier works on every macOS**: below 10.15 `systemVerify` uses `SecTrustEvaluate` and
   `SecTrustGetCertificateAtIndex` (0005/0006, 0013), so a missing store still verifies on 10.9. Go's verifier does no
   AIA fetching: a server that omits its intermediates fails, as with Go on Linux.

## Hook ↔ overlay interface

Overlay = files golang-port adds whole (line-independent): `crypto/internal/mavergreentrust`, crypto/x509's
`root_compiledtrust*.go` and `root_legacysectrust_darwin*.go` files and their testdata, and crypto/tls's compiled-trust
tests. **The overlay comes from golang-port** (pinned in `components/golang-port/version`; its `PORT.md` is the authority
for each overlay file, and its build chain applies the overlay after this line's hook patches). Hooks = edits to upstream
files (per-minor; Go churns them), carried here in `patches/`. A renamed function breaks the hook at compile time, which
goes red on the line.

| Hook patch (upstream file) | Uses from the overlay |
|---|---|
| 0010 `verify.go` (`Verify`) | `compiledTrustBeginVerify`, `compiledTrustAfterVerifyIn`, `compiledTrustFilterDeniedIn` |
| 0013 `root_darwin.go` (`systemVerify`) | `legacySecTrust`, `legacySecTrustEvaluate` |
| 0016 `root.go` (`loadSystemRoots`) | `compiledTrustPlatformRoots` (darwin: `root_compiledtrust_darwin.go`; elsewhere: `root_compiledtrust_other.go`) |
| 0017 `root.go` (`systemRootsPool`, `initSystemRoots`, `SetFallbackRoots`) | `compiledTrustFollowSystemRoots`, `compiledTrustOwnsSystemRoots` |
| 0018 `root_test.go`, `verify_test.go`, `hybrid_pool_test.go`, crypto/tls's `bogo_shim_test.go` | `compiledTrustOwnsSystemRoots` (`TestSSLCertEnvOverride`), `mavergreentrust.SetForTest` (`TestFallback`, the BoGo shim) |
| 0021 go/build's `deps_test.go` | — (places `crypto/internal/mavergreentrust` in the dependency graph) |
| 0022 crypto/tls's `common.go` (`anyValidVerifiedChain`), `handshake_client.go` (`verifyServerCertificate`, `loadSession`), `handshake_server.go` (`processCertsFromClient`, `checkForResumption`) and `handshake_server_tls13.go` (`checkForResumption`'s PSK loop) | `mavergreentrust.Current`, `mavergreentrust.Store.CheckRaw`, `mavergreentrust.Store.CheckLeaf`, `CheckRawForHost`, `CheckLeafForHost` |

| Overlay file (golang-port) | Uses from hooks |
|---|---|
| `root_legacysectrust_darwin.go` | 0005/0006's `internal/macos` wrappers (`SecTrustGetCssmResultCode`, `SecTrustResultType`) |
| crypto/tls's `*_test.go` | 0022's checks (`verifyServerCertificate`, `processCertsFromClient`, `loadSession`, `checkForResumption` and the TLS 1.3 PSK loop) |
| `crypto/internal/mavergreentrust` | 0021's place in `deps_test.go` |

### Upstream internals the overlay relies on

These are what break the overlay across Go minors — none of them are part of the hook/overlay
interface above, but the overlay reaches into upstream's own unexported state to do its job
(golang-port's `PORT.md` keeps the same list):

- `root_compiledtrust.go` uses `errNotParsed` and `CertPool.findPotentialParents`; `root_compiledtrust_darwin.go` returns
  `CertPool{systemPool: true}` for a missing store.
- The compiled-trust tests reset `once`, `systemRootsMu`, `systemRoots`, `systemRootsErr`, `fallbacksSet` and
  `useFallbackRoots`, and read `systemPool`; `root_legacysectrust_darwin_test.go` calls `Certificate.systemVerify`.
- 0016 relies on `loadSystemRoots` living in root.go, and 0017 on the fallback swap living there.

## Carried changes

### 0001-make-bash-bootstrap-ldflags.patch
Hook. Injects the Recaulk link flags into cmd/dist's bootstrap build, from
`GO_BOOTSTRAP_LDFLAGS`; inert when unset. *Why:* the bootstrap toolchain must link Recaulk.
*Reconsider:* if the build stops building a bootstrap that runs on 10.9.

### 0002-cmd-dist-buildtool-bootstrap-ldflags.patch
Hook. The same flags for the bootstrap-tools build; inert when unset. *Why/Reconsider:* as 0001.

### 0003-runtime-osinit-hack-version-guard.patch
Hook. Runs the osinit_hack fork+exec-hang workaround only on macOS ≥ 10.12, where
`notify_is_valid_token` exists. *Why:* on 10.9–10.11 the symbol is absent and binding it kills the
binary. *Reconsider:* never while 10.9 is a target.

### 0004-runtime-cgo-no-unknown-pragmas.patch
Hook. Appends `-Wno-unknown-pragmas` to runtime/cgo's flags. *Why:* 10.9's system clang (6.0) warns
on newer pragmas and runtime/cgo builds with `-Werror`, so on-box cgo builds fail. Diagnostic-only.
*Reconsider:* if runtime/cgo drops `-Werror` or its pragmas.

### 0005-macos-legacy-sectrust-wrappers.patch
Hook. Restores the older-macOS SecTrust calls upstream removed in 1.26 (Go 1.24 code: `SecTrustResultType`,
`SecTrustGetCertificateCount`, `SecTrustGetCertificateAtIndex`), plus `SecTrustGetCssmResultCode`, an original wrapper in the
same shape; `SecTrustEvaluate` is still upstream's. *Why:* invariant 8 — Apple's verifier below 10.15 needs the older calls
(0013 and golang-port's `root_legacysectrust_darwin.go`). The SecTrustSettings wrappers this patch restored for the keychain
union went with it in golang-port 2.0.0, and from golang-port 3.0.0 the file is named for what it restores. *Reconsider:* never while 10.9 is a target.

### 0006-macos-legacy-sectrust-trampolines.patch
Hook. The assembly trampolines for 0005's wrappers. *Why/Reconsider:* as 0005.

### 0010-verify-compiledtrust.patch
Hook. Names `Verify`'s results and calls golang-port's compiled-trust hooks: after the
`errNotParsed` checks, `compiledTrustBeginVerify` (a broken store fails everything; a ready store's
anchors are the roots when the caller gives none) returns the store the rest of `Verify` passes to a
deferred `compiledTrustAfterVerifyIn` (the deny probe: denied beats untrusted) and to
`compiledTrustFilterDeniedIn` where chains are built (drops every chain holding a denied cert or
anchor). With golang-port 4.0.0 both filter and probe use `VerifyOptions.DNSName` for format 3 host rows.
When the name is absent, any matching scoped digest denies. Formats 1 and 2 retain their global rules.
*Why:* anchors alone cannot reject a denied intermediate that also chains to a trusted root,
and ca-certs' contract reports denied over untrusted; one store per verification, so a build
ca-certs publishes mid-verification never mixes with the one it started on (needs golang-port 3.0.0).
*Reconsider:* never while Go reads ca-certs' compiled trust.

### 0011-cmd-dist-extlink-darwin-amd64.patch
Hook. Lets `GO_EXTLINK_ENABLED=darwin/amd64` be baked in at make.bash time. *Why/Reconsider:* 0012.

### 0012-cmd-link-extlink-darwin-amd64.patch
Hook. `GO_EXTLINK_ENABLED=darwin/amd64`: external-link every darwin/amd64 binary, keep the automatic
choice elsewhere. *Why:* Go internal-links cgo-free binaries, which never run the CC wrapper, so on
10.9 they lack the legacy shim, carry a modern minimum-OS stamp (12.0 in 1.26, 13.0 in 1.27) and die
with `_clock_gettime` unresolved. golang-port's on-target suite (`tests/on-target/run.sh`, its
pure-Go link check) is the gate. *Reconsider:* never while 10.9 is a target.

### 0013-root-darwin-legacy-sectrust.patch
Hook. Makes upstream's `systemVerify` work on 10.9: the SSL policy is passed as a single
`SecPolicyRef` (10.9's SecTrustEvaluate faults on a policies CFArray built by
`CFArrayCreateMutable`), and below 10.15 evaluation and chain extraction use `SecTrustEvaluate` /
`SecTrustGetCertificateAtIndex`, through golang-port's `legacySecTrust` and `legacySecTrustEvaluate`. *Why:* invariant 8 —
Apple's verifier must work on every macOS, and it is what runs when ca-certs is missing (invariant 4).
*Reconsider:* never while invariant 8 holds.

### 0016-root-loadsystemroots-compiledtrust-hook.patch
Hook. One statement at the top of `root.go`'s `loadSystemRoots` hands darwin to
`compiledTrustPlatformRoots`. *Why:* Go 1.27 moved darwin's `loadSystemRoots` there from
`root_darwin.go`. Keep it one statement so it survives future moves. *Reconsider:* only if upstream
moves `loadSystemRoots` again.

### 0017-root-fallback-compiledtrust-hook.patch
Hook. After `systemRootsPool`'s `once`, `compiledTrustFollowSystemRoots` moves the cached system roots
to the build ca-certs serves now, so `SystemCertPool` follows a new build as `Verify` does (needs
golang-port 3.0.0). One guard each in `root.go`'s `initSystemRoots` and `SetFallbackRoots` returns before the
fallback swap when `compiledTrustOwnsSystemRoots` is true (darwin, ready or broken store). *Why:* the
roots load once per process, but ca-certs publishes a new build whenever trust changes; and a
program's `SetFallbackRoots` pool, with `GODEBUG=x509usefallbackroots=1` or over an empty store, would
otherwise replace the store as `SystemCertPool`, and a broken store's error with a usable pool. A
missing store and other platforms keep upstream's fallback. *Reconsider:* only if upstream moves the
fallback swap out of `root.go`.

### 0018-root-test-darwin-compiledtrust.patch
Hook (tests). Upstream tests that assert upstream's darwin semantics skip on darwin: `TestEnvVars`
and `TestLoadSystemCertsLoadColonSeparatedDirs` (env-exclusive roots; `SSL_CERT_*` is not honoured here —
invariant 5), and `TestIssue51759` (verify_test.go) and `TestHybridPool` (hybrid_pool_test.go), which
assume Apple's verifier is the default (Apple's error strings; AIA-fetched intermediates — invariants 1, 8). The reasons
say "the compiled trust store serves" and "Go's verifier over the compiled trust store is the default", which golang-port's
`tests/on-target/run.sh` matches. `TestSSLCertEnvOverride` keeps running and asserts on darwin that
`x509sslcertoverrideplatform` has no effect: the roots are the store, or upstream's `systemPool` marker exactly when
`compiledTrustOwnsSystemRoots` is false (ca-certs missing). Upstream's `TestFallback` tests the fallback swap, which darwin
keeps only while ca-certs is missing (0017), so on darwin it runs with `mavergreentrust.SetForTest` holding a missing store,
whatever the host has installed; golang-port's `TestCompiledTrustFallbackDoesNotDisplaceStore` covers a ready or broken one.
crypto/tls's BoGo shim (`bogo_shim_test.go`) does the same on darwin, because BoGo's runner fails a shim that writes to
stderr, as a missing store's one line would. golang-port's `tests/on-target/run.sh` requires all four skips, each with its
reason, and `TestFallback` passing. *Reconsider:* when upstream's tests stop asserting upstream's darwin semantics; when the
reasons change, golang-port's suite changes its match with them.

### 0019-cmd-link-macos-default-10.9.patch
Hook. A darwin/amd64 link defaults to minimum OS 10.9 instead of Go's 13.0; `-ldflags=-macos=X` still
overrides, and other targets (the cross toolchain's own darwin_arm64 tools) keep 13.0. *Why:* the external
linker is lld (clang22), which warns on every link when Go's go.o claims 13.0 while the target minimum is
10.9; Apple's old ld64 was silent. The binary's floor was already 10.9. golang-port's on-target suite fails
on that warning. *Reconsider:* when Go's own default drops to 10.9 or below (never), or 10.9 stops being a target.

### 0021-deps-test-mavergreentrust.patch
Hook (tests). `go/build`'s `deps_test.go` gives `crypto/internal/mavergreentrust` a rule of its own, `CRYPTO,
encoding/hex, encoding/pem < crypto/internal/mavergreentrust`, and adds it to the head of the chain that ends in
`crypto/x509` and `crypto/tls`. Its imports (bytes, crypto/sha1, crypto/sha256, encoding/hex, encoding/pem, errors,
io, io/fs, os, path/filepath, strconv, strings, sync, sync/atomic) are all under those three (encoding/pem brings FMT,
and with it os and path/filepath), so it is allowed nothing of crypto/x509's chain. *Why:* `TestDependencies` fails
for any std import its graph does not allow, and the new internal package (golang-port overlay) is imported by
crypto/x509 and, through 0022, by crypto/tls. *Reconsider:* when upstream reorders that part of the graph, or the
package gains an import outside those three.

### 0022-tls-compiledtrust.patch
Hook. The client uses `CheckRawForHost` and `CheckLeafForHost` with `ServerName`, or the outer name
for a rejected ECH. A server checking a client has no peer DNS identity.
Both `verifyServerCertificate` and `processCertsFromClient` check raw bytes and pins in TLS 1.2 and 1.3. A peer
certificate x509 cannot parse is checked on its raw bytes (`CheckRaw`): if a ready store denies it, the handshake
fails `denied` (a `CertificateVerificationError` wrapping `ErrDenied`, with no `UnverifiedCertificates`) instead of
upstream's parse error. When x509 verification will not run but a callback that sees the peer's certificates will,
`CheckLeaf` runs before any callback: a broken store fails `store-broken`, a denied leaf `denied`, each with a
`bad_certificate` alert. On the client that is `InsecureSkipVerify` with `VerifyPeerCertificate` or
`VerifyConnection`, or a rejected ECH with `EncryptedClientHelloRejectionVerify`; on the server, a `ClientAuth` below
`VerifyClientCertIfGiven` with `VerifyPeerCertificate` or `VerifyConnection`. Plain `InsecureSkipVerify`, or a server
with neither callback that does not verify, is upstream, unchecked, except for the first check: the
unparseable-certificate deny reason applies there too (upstream fails that handshake on the parse error anyway; a denied
one fails denied instead). *Why:* invariant 6 — x509's veto (0010, overlay) never sees bytes it cannot parse, nor a
pinned connection that skips `Verify`; a pin is a verification on either side.
x509 callers holding unparseable bytes get Go's parse error; the deny reason is reported on crypto/tls's path.
Switching from certificate verification to a pin forces a fresh handshake so the callback cannot see stale verified chains.
A pinned session (the client's `InsecureSkipVerify` with either callback, in `loadSession`; the server's condition above,
for a session carrying client certificates, in TLS 1.2's `checkForResumption` and TLS 1.3's PSK loop) is not resumed when
`CheckLeaf` now fails on its leaf, so the full handshake that follows fails denied or store-broken. For a verified session,
`anyValidVerifiedChain` checks every cached certificate against one build before its usual verification.
A denial or broken store forces a new handshake so callbacks cannot receive stale denied chains.
The client supplies `ServerName` as `DNSName` for the cached check and for full chain verification.
A root-only check clears that field to avoid testing the root against the leaf's name.
*Reconsider:* when upstream reshapes `anyValidVerifiedChain`, `verifyServerCertificate`, `processCertsFromClient`, `loadSession`
(handshake_client.go), `checkForResumption` (handshake_server.go) or the PSK loop of handshake_server_tls13.go's
`checkForResumption`.

## Not carried here

- No CA bundle: Go programs read ca-certs' compiled trust, and from golang-port 3.0.0 the line vendors no Mozilla bundle and
  neither pkg ships one.
- ca-certs' compiled trust, its compiler and its consumer table are ca-certs' (`Mavergreen/ca-certs`), a declared require
  of both pkgs (golang-port's `build/package.sh`).
- The 10.9 back-fill archive is an ingredient (`Mavergreen/recaulk`, pinned in `components/recaulk/version`).
- The trust overlay and the build chain are golang-port's (`Mavergreen/golang-port`, pinned in
  `components/golang-port/version`); its `PORT.md` explains each overlay file and each build rule.

## Last verified

- 2026-12-14 (golang-port 2.0.0, compiled trust, unpinned): go1.27.5. On Linux (pet-power-plant), make.bash of the tree the port's
  fetch-go.sh and apply-patches.sh patched, then golang-port's `tests/trust-static.sh` (ca-certs' pinned table, 28 of 28 rows) and
  darwin amd64/arm64 builds, vets and internally linked test binaries of crypto/x509 and crypto/tls. On 10.9.5 with no ca-certs
  `var/trust`: the x509 CompiledTrust, DenyProbe, LegacySecTrust and Fallback tests, 0018's skips with their reasons, and crypto/tls's
  CompiledTrust tests (28 of 28 rows). Not yet: the on-target suite against an installed pkg with ca-certs' compiled trust.
- 2026-09-25: go1.27.1 on ultimate-hat (10.9.5) -- smoke, pure-go-link, acceptance-onbox (incl. SSL_CERT_FILE); Keychain "Never Trust" on ISRG Root X1 rejected valid-isrgrootx1.letsencrypt.org with and without SSL_CERT_FILE, and restoring Always Trust verified it; cross toolchain minos 13.0
