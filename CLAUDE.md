# mavericks-golang

Cross-builds a **patched Go 1.27.1 toolchain that installs and runs on Mac OS X 10.9
(Mavericks)** — with out-of-the-box cgo, TLS verified against ca-certs' compiled trust, and a Sparkle
auto-updater — entirely on modern hardware. No 10.9 build runner anywhere.

**Status:** The Go 1.27 line, from its sibling `golang-126`, with the same trust semantics (ca-certs'
compiled trust, from golang-port 2.0.0; hook patches 0005, 0006, 0010, 0013, 0016, 0017 and 0020, and test patches 0018 and 0021, tracked in `PORT.md`, plus golang-port's
overlay). Built and proven end to
end on real 10.9.5 hardware (`ultimate-hat`) on 2026-09-26, installed side by side with
golang-126: separate trees, updaters and feeds, the selection untouched, the trust
acceptance and the pure-Go link gate all passing, and a clean uninstall. The first release,
`1.27.1-mavericks.1`, is auto-cut by the first push to `main`. Ships as
`golang-<gover>-native-mavericks.<rev>.pkg` and `golang-<gover>-cross-mavericks.<rev>.pkg`,
which install `/usr/local/mavergreen/go127` and `/usr/local/mavergreen/go127-cross`.

## Build / release

- **The build chain is golang-port's** (`Mavergreen/golang-port`, pinned in
  `components/golang-port/version`). This repo holds only the line's inputs: `UPSTREAM_VERSION`,
  `components/{recaulk,clang22,golang-port}/version`, `line.env` (`CROSS_MIN_OS`, `CA_SHA256`), the hook
  `patches/`, `vendor/cacert.pem` and the release notes (the updater's icon and public key, and the pkgs'
  Welcome text, are golang-port's). `build/port.sh` resolves the port:
  `GOLANG_PORT_DIR` on a dev box (announced `UNPINNED`; refused when `MAVERGREEN_RELEASE=yes`), else the
  pinned release tarball verified against its `SHA256SUMS`. Every step is
  `LINE_ROOT=$PWD sh "$PORT_DIR/build/<step>.sh"`; the port's `PORT.md` "Build chain" is the authority for
  the build rules.
- `sh build/build.sh [native] [cross] [linux-cross] [updaters] [packages]` — the whole local build, in order,
  through the port (default: native and cross, plus linux-cross on Linux). Rosetta-free, the same bytes on
  Linux and on the 10.9 box.
- `GO_LINE=<line> sh tests/on-target/run.sh` (from the port) — the on-target suite, in the 10.9 guest against
  the installed pkg.
- `GOROOT=<installed go> sh tests/trust/acceptance-onbox.sh` (on a 10.9 box with ca-certs installed) — TLS-trust acceptance against
  ca-certs' compiled trust; `sh tests/trust/smoke-trust.sh` adds the semi-manual Keychain Access steps (pinned LE endpoints).
- `.github/workflows/release.yml` — CI build → EdDSA-sign → appcast → Release. Three triggers: push
  to `main` (auto-cuts `<upstream>-mavericks.1` if unreleased), a `*-mavericks.*` tag, or
  `workflow_dispatch local_release=true`. Jobs:
  - `build` (`ubuntu-latest`): install@v1 `products:` installs clang22 and Recaulk at their pins
    (`components/*/version`); `MAVERGREEN_RELEASE=yes` makes `build/port.sh` refuse `GOLANG_PORT_DIR`. It runs
    the repo tests, the port's `cross-vet.sh`, `build-native`, then the port's `tests/trust-static.sh` (the trust
    checks that need no Mac, ca-certs' consumer table at the port's pin included, fetched with `$SHIPYARD_SCRIPTS`; the darwin
    ones are on-target's), `build-cross` and `build-linux-cross`, the compat
    guard (clang22's `llvm-*` as `LIPO`/`OTOOL`/`NM`), both updaters and both pkgs (a missing updater fails the
    step). The archive smoke installs `go127-cross-<version>-linux-x86_64.tar.gz` with shipyard's
    `install-products.sh`, as install@v1 does, from a `file://` copy of the release, and runs `tests/cross-smoke.sh`. It also collects the two standalone Mac archives package.sh writes beside the pkgs
    (`go127-<version>-macos-x86_64.tar.gz`, `go127-cross-<version>-macos-arm64.tar.gz`), and asserts that
    `release-assets.sh` selects each of the three archives exactly once, so publish's `SHA256SUMS` lists each once. Then sign, appcast and conformance.
  - `on-target` (`ubuntu-latest`, `Mavergreen/mavericks-vm@v1`, PRs too): on a fresh 10.9 guest the native
    pkg must first refuse without clang22 (and without sdk10-9 and ca-certs), with shipyard's exact missing-require sentences.
    Then Longboat's sdk10-9, clang22, ca-certs (at its CI pin, `components/ca-certs/version`) and the pkg go in, the port's `tests/on-target/run.sh` runs, and the port's `tests/standalone-smoke.sh` runs against the
    native standalone archive.
  - `modern-smoke` (`macos-26`, `timeout-minutes: 15`, PRs too; fork PRs skip it, as they skip on-target): installs clang22-cross and ca-certs (its CI pin; the cross pkg requires it) by install@v1 `products:`, and runs the port's
    `tests/standalone-smoke.sh` against the cross standalone archive, then installs the cross pkg. `go` must run natively on
    arm64, and `tests/cross-smoke.sh` must pass.
  - `publish` needs `build`, `scan`, `on-target` and `modern-smoke`.
- **This repo ships ONE Go minor line (1.27) from the repo root.** `UPSTREAM_VERSION` and `patches/`
  live at the top level, not under a per-line directory; everything else derives from the line number
  (the products `go127` and `go127-cross` in `/usr/local/mavergreen/`, group `go`,
  `dev.mavergreen.golang.go127`, the product title, and, through shipyard's registry, each updater's
  bundle id, LaunchAgent label and feed `<short>.xml` at `/releases/latest/download/`; there is no
  separate feed release). The line number is itself **derived** from `UPSTREAM_VERSION`
  (`build/version.sh line`; 1.27.1 → 127), never configured separately.
  - **A new Go minor line is a NEW REPO**, forked from this one (`Mavergreen/golang-126` is this
    line's own sibling, forked the same way) — not a second directory here. It inherits this repo's
    `patches/` as its starting point. `docs/` is gitignored here (tracked out-of-band, not present in
    a clone). This repo's Renovate cap (`allowedVersions` on `go-127`, capped just below the next Go
    minor) is what keeps this repo on 1.27.x so it can never drift onto the next line by itself. A new
    line gets noticed the ordinary way: a consumer's routine Renovate bump needing the next Go minor
    fails its build.
  - The gates are what keep a line safe to ship, not fuzzy patch application: the hook patches and
    golang-port's overlay are ca-certs' compiled trust in `src/crypto/x509` and `src/crypto/tls`, exactly where Go churns between
    minors. A fuzzy apply (`patch -p0 -F 3`) can succeed and be wrong — that is what `tests/trust/`,
    `tests/port-md-test.sh` and the compat guard are for. **Never relax those to make a build green.**
    `PORT.md` is the authority for why each carried patch exists; a spec disagreeing with it loses.
- Upstream Go version lives in `UPSTREAM_VERSION` (bare `x.y.z`, Renovate-managed) at the repo root.
  The version is INGREDIENTS.md's declared `port` scheme, derived once in release.yml's `version-check` by shipyard's
  `release-version.sh` (`build/version.sh <auto|local>` gives the same answer locally); it is the full `<upstream>-mavericks.N`,
  and whether it publishes follows from the existing `*-mavericks.*` tags: `auto` is `N=1`/`RELEASE=yes` for a new upstream (no
  tag yet), else current `N`/`RELEASE=no`; `local` (via `workflow_dispatch local_release`) is always
  `N=maxN+1`/`RELEASE=yes`. A publishing release needs committed notes under `release-notes/<version>/changes/`
  unless only pins moved. `VERSION` (the full string) is workflow-written and **gitignored** — never committed.
- Renovate auto-bumps `UPSTREAM_VERSION` (capped to this repo's line) and automerges the PR **once the
  build is green** — patch, minor and major alike, per the family's ship-if-green policy. This repo
  needs no extra `packageRules` beyond the cap: a Go minor bump past the cap never opens a PR at all,
  and within the cap a bad bump just fails the build. The bootstrap Go (`actions/setup-go`) is capped
  the same way (`1.27.x`, capped just below the next Go minor): it is self-hosting and so an
  ingredient, not CI trivia — a golang-126 incident showed a mergeable bump to the next minor's
  bootstrap compiler with nothing but a green build standing in the way. `ignoreTests: false` comes
  from the **shared preset** — don't restate it here, or this repo silently stops tracking the preset.
- A push to `main` whose upstream has no release yet auto-cuts `<upstream>-mavericks.1` via
  `gh release create` in `release.yml` (no PAT — `gh` mints the tag itself). Don't also push a
  manual tag for that release; that re-triggers CI and rebuilds/republishes the same version.

## Non-obvious invariants (details in `memory/`)

- **Repo is on NFS — build on local disk** (`WORK` defaults under `$MAVERICKS_BUILD_ROOT`, `${TMPDIR:-/tmp}/mm-build`). [[mavericks-golang-nfs-build-location]]
- **Every darwin/amd64 link goes through the CC wrapper, pure Go included.** The toolchains are built
  with `GO_EXTLINK_ENABLED=darwin/amd64` baked in (patches 0011/0012): Go internal-links cgo-free
  binaries otherwise, and those die on 10.9 (`_clock_gettime`). Other GOOS targets keep the automatic
  choice. golang-port's on-target suite (`tests/on-target/run.sh`) is the gate.
- **The amd64 toolchain is cross-linked `-linkmode=external`** so the toolchain's own binaries (go/gofmt/tools)
  route through the min-10.9 CC wrapper — Go 1.27 internal-links pure-Go darwin binaries to a 13.0
  floor otherwise (golang-126's Go internal-linked to a 12.0 floor), which the CC wrapper avoids for
  darwin/amd64. `link-recipe.sh` (the old `-extldflags`/`GO_EXTLINK_ENABLED` plumbing) is gone; the CC
  wrappers inject the shim directly. [[mavericks-golang-downstream-linking]]
- **The cross toolchain needs macOS 13+.** `CROSS_MIN_OS` in `line.env` sets the cross
  archive's install floor and the appcast `--min-os`; its own binaries carry Go's own 13.0 stamp
  (Go 1.27's linker defaults `LC_BUILD_VERSION` to macOS 13.0), declared as `sdk-pin`/`floor`
  deviations in `INGREDIENTS.md`. The native toolchain's own floor is unchanged: every darwin/amd64
  link still goes through the min-10.9 CC wrapper, so native output stays 10.9.
- **The trust model:** Go programs on darwin trust ca-certs' compiled trust (golang-port 2.0.0): the anchors in
  `/usr/local/mavergreen/ca-certs/var/trust` are the system roots, its `deny` list vetoes any chain holding a denied
  certificate (crypto/tls also checks a certificate x509 cannot parse, and a pinned connection), and a broken store
  trusts nothing. With no `var/trust` (ca-certs missing), Go uses Apple's verifier (on 10.9 through 0013) and says so
  on stderr once. `SSL_CERT_FILE`/`SSL_CERT_DIR` are not honoured on darwin, and `GODEBUG=x509usefallbackroots`,
  `x509sslcertoverrideplatform` and `SetFallbackRoots` do not displace the store. Both pkgs require ca-certs, so
  install ca-certs first, alongside clang22. The hook patches are here (`PORT.md` the authority for each one,
  enforced by `tests/port-md-test.sh`); the overlay and the invariants are golang-port's (its `PORT.md`).
  Removing a root is Never Trust in Keychain Access; ca-certs recompiles within about a second, and a Go program started after that sees it (a running one keeps the trust it read at its first verification).
  Acceptance: golang-port's on-target suite (check 2), `tests/trust/acceptance-onbox.sh` + the semi-manual steps in
  `smoke-trust.sh`.
- **Sparkle updater + EdDSA keys** (private key = `SPARKLE_PRIVATE_KEY` secret). [[mavericks-golang-sparkle-updater]]
- **Renovate's Go patch auto-release trusts go.dev's feed-verified sha256** (golang-port's
  `build/fetch-go.sh` and `build/go-src-sha256.sh`), not a pinned checksum, and requires no PAT/App token — deliberately,
  so don't add one.
- **clang22 compiles and links everything, on every host** (`/usr/local/mavergreen/clang22`, pinned in
  `components/clang22/version`); no Apple `/usr/bin/clang` or Command Line Tools anywhere, and both pkgs
  require clang22 (and ca-certs; `go127-cross` requires clang22-cross). Reuse `../mavergreen-shipyard`; don't duplicate.

## Design docs

`docs/superpowers/specs/2026-09-25-*.md` (spec) and `docs/superpowers/plans/2026-09-25-*.md`
(implementation plan) — `docs/` is gitignored here (tracked out-of-band, not present in a clone).
