#!/usr/bin/env bash
# Static checks and CLI smoke tests for getcsound.sh.
# Designed to run on a Linux CI runner (no installs are performed).

cd "$(dirname "$0")/.." || exit 1

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# write_uname OS -> prints a directory holding a fake uname reporting OS
write_uname() {
    local dir="$WORK/uname-$RANDOM"
    mkdir -p "$dir"
    printf '#!/usr/bin/env bash\necho %s\n' "$1" > "$dir/uname"
    chmod +x "$dir/uname"
    printf '%s\n' "$dir"
}

echo "== syntax (bash -n) =="
bash -n getcsound.sh || fail "getcsound.sh has a syntax error"
for f in tests/*.sh; do
    bash -n "$f" || fail "$f has a syntax error"
done

if command -v shellcheck >/dev/null 2>&1; then
    echo "== shellcheck =="
    shellcheck getcsound.sh tests/*.sh || fail "shellcheck reported issues"
else
    echo "== shellcheck skipped (not installed) =="
fi

echo "== --help =="
out=$(bash getcsound.sh --help 2>&1)
rc=$?
[[ $rc -eq 0 ]] || fail "--help exited with $rc"
grep -q 'Usage:' <<<"$out" || fail "--help does not print usage"
grep -q -- '--release' <<<"$out" || fail "--help does not mention --release"

echo "== --help documents the Linux installation options =="
out=$(bash getcsound.sh --help 2>&1)
rc=$?
[[ $rc -eq 0 ]] || fail "--help exited with $rc"
grep -q -- '--user' <<<"$out" || fail "--help does not mention --user"
grep -q -- '--quiet' <<<"$out" || fail "--help does not mention --quiet"

echo "== unknown option is rejected =="
out=$(bash getcsound.sh --bogus 2>&1)
rc=$?
[[ $rc -ne 0 ]] || fail "unknown option should exit non-zero"
grep -q 'Unknown option' <<<"$out" || fail "unknown option message not printed"

echo "== macOS path refuses to run without a terminal and without passwordless sudo =="
if command -v setsid >/dev/null 2>&1; then
    dir=$(write_uname Darwin)
    nosudo="$WORK/nosudo-$RANDOM"
    mkdir -p "$nosudo"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$nosudo/sudo"
    chmod +x "$nosudo/sudo"
    out=$(PATH="$nosudo:$dir:$PATH" setsid bash getcsound.sh </dev/null 2>&1)
    rc=$?
    [[ $rc -ne 0 ]] || fail "macOS path should refuse to run without a terminal"
    grep -qi 'must be run from a terminal' <<<"$out" || fail "macOS refusal message not printed"
else
    echo "   skipped: setsid not available to detach from the terminal"
fi

echo "== macOS path proceeds without a terminal when sudo is passwordless =="
if command -v setsid >/dev/null 2>&1; then
    dir=$(write_uname Darwin)
    yessudo="$WORK/yessudo-$RANDOM"
    mkdir -p "$yessudo"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$yessudo/sudo"
    chmod +x "$yessudo/sudo"
    # A failing curl stops the script at the API query, before downloading or
    # installing anything, but after the terminal/sudo check.
    nocurl="$WORK/nocurl-$RANDOM"
    mkdir -p "$nocurl"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$nocurl/curl"
    chmod +x "$nocurl/curl"
    out=$(PATH="$yessudo:$nocurl:$dir:$PATH" setsid bash getcsound.sh </dev/null 2>&1)
    if grep -qi 'must be run from a terminal' <<<"$out"; then
        fail "macOS path should not refuse when sudo is passwordless"
    fi
    grep -q 'Looking for the latest successful' <<<"$out" || fail "macOS path did not proceed past the terminal check"
else
    echo "   skipped: setsid not available to detach from the terminal"
fi

# write_curl -> prints a directory holding a fake curl that records its
# arguments (one line per invocation) to the file named by the RECORD env var
# and then fails, so the script stops at the first API query.
write_curl() {
    local dir="$WORK/curl-$RANDOM"
    mkdir -p "$dir"
    cat > "$dir/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RECORD"
exit 1
EOF
    chmod +x "$dir/curl"
    printf '%s\n' "$dir"
}

# write_gh -> prints a directory holding a fake gh that answers
# `gh auth token` with GH_FAKE_TOKEN (empty simulates an unauthenticated gh).
write_gh() {
    local dir="$WORK/gh-$RANDOM"
    mkdir -p "$dir"
    cat > "$dir/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "auth" && "${2:-}" == "token" && -n "${GH_FAKE_TOKEN:-}" ]]; then
    printf '%s\n' "$GH_FAKE_TOKEN"
    exit 0
fi
exit 1
EOF
    chmod +x "$dir/gh"
    printf '%s\n' "$dir"
}

# run_macos_api_probe RECORD [ENVNAME ENVVAL] -> runs the macOS path with a
# fake sudo/curl/gh. All API queries fail, so only the authentication attempt
# is observable (recorded by the fake curl). ENVNAME is a token variable to
# expose to the script under test.
run_macos_api_probe() {
    local record=$1
    local envname=${2:-} envval=${3:-}
    local dir yessudo curldir ghdir
    local -a extra=()
    dir=$(write_uname Darwin)
    yessudo="$WORK/yessudo-$RANDOM"
    mkdir -p "$yessudo"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$yessudo/sudo"
    chmod +x "$yessudo/sudo"
    curldir=$(write_curl)
    ghdir=$(write_gh)
    [[ -n "$envname" ]] && extra+=("$envname=$envval")
    env RECORD="$record" "${extra[@]}" PATH="$yessudo:$ghdir:$curldir:$dir:$PATH" \
        setsid bash getcsound.sh </dev/null >/dev/null 2>&1 || true
}

echo "== macOS API queries use GH_TOKEN from the environment =="
if command -v setsid >/dev/null 2>&1; then
    record="$WORK/record-envtoken-$RANDOM"
    run_macos_api_probe "$record" GH_TOKEN envtok
    grep -q 'Authorization: Bearer envtok' "$record" \
        || fail "API query did not authenticate with GH_TOKEN"
else
    echo "   skipped: setsid not available to detach from the terminal"
fi

echo "== macOS API queries fall back to 'gh auth token' =="
if command -v setsid >/dev/null 2>&1; then
    record="$WORK/record-ghtoken-$RANDOM"
    run_macos_api_probe "$record" GH_FAKE_TOKEN ghtok
    grep -q 'Authorization: Bearer ghtok' "$record" \
        || fail "API query did not use the 'gh auth token' fallback"
else
    echo "   skipped: setsid not available to detach from the terminal"
fi

echo "== macOS API queries stay anonymous without a token =="
if command -v setsid >/dev/null 2>&1; then
    record="$WORK/record-anon-$RANDOM"
    run_macos_api_probe "$record"
    if grep -q 'Authorization' "$record"; then
        fail "anonymous API query must not send an Authorization header"
    fi
else
    echo "   skipped: setsid not available to detach from the terminal"
fi

echo "== unsupported OS is rejected =="
dir=$(write_uname Plan9)
out=$(PATH="$dir:$PATH" bash getcsound.sh 2>&1)
rc=$?
[[ $rc -ne 0 ]] || fail "unsupported OS should exit non-zero"
grep -q 'Unsupported operating system' <<<"$out" || fail "unsupported OS message not printed"

# run_linux_install_smoke -> builds a fake portable archive and stubs curl and
# uname, then runs a user-local, non-interactive install into a temporary HOME
# and checks the result. No network access and no system files are touched.
run_linux_install_smoke() {
    local root="$WORK/linux-$RANDOM"
    local src="$root/src" fake="$root/fake" home="$root/home" zipdir="$root/zip"
    mkdir -p "$src/plugins" "$fake" "$zipdir"

    printf '#!/bin/sh\necho csound\n' > "$src/csound"
    chmod +x "$src/csound"
    printf 'x' > "$src/libcsound64.so.7.0"
    printf 'x' > "$src/plugins/portable.so"
    ( cd "$src" && zip -qr "$zipdir/asset.zip" . )
    sha256sum "$zipdir/asset.zip" | awk '{print $1"  csound7-linux-x86_64.zip"}' > "$zipdir/asset.zip.sha256"

    cat > "$fake/uname" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    -s) echo Linux ;;
    -m) echo x86_64 ;;
    *)  echo Linux ;;
esac
EOF
    # Fake curl: serves the pre-built archive/checksum regardless of URL.
    cat > "$fake/curl" <<'EOF'
#!/usr/bin/env bash
out=""; url=""
while (($#)); do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        -*) shift ;;
        *)  url="$1"; shift ;;
    esac
done
case "$url" in
    *.sha256) cp "$FAKE_SHA" "$out" ;;
    *.zip)    cp "$FAKE_ZIP" "$out" ;;
    *) echo "unexpected curl URL: $url" >&2; exit 1 ;;
esac
EOF
    chmod +x "$fake/uname" "$fake/curl"

    if ! env -i HOME="$home" PATH="$fake:/usr/bin:/bin" \
        FAKE_ZIP="$zipdir/asset.zip" FAKE_SHA="$zipdir/asset.zip.sha256" \
        SHELL=/bin/bash TERM=dumb \
        bash getcsound.sh --user -y > "$root/out" 2>&1; then
        cat "$root/out" >&2
        fail "Linux install smoke test failed"
    fi

    [[ -x "$home/.local/csound/csound" ]] || fail "csound was not installed"
    [[ -f "$home/.local/csound/libcsound64.so.7.0" ]] || fail "libcsound64.so.7.0 was not installed"
    [[ -f "$home/.local/lib/csound/7.0/plugins64/portable.so" ]] || fail "plugins were not installed"
    grep -q '# Added by Csound 7 installer' "$home/.bashrc" || fail "PATH was not added to the shell config"

    # Re-running the installer must not pile up duplicate notices or PATH lines.
    if ! env -i HOME="$home" PATH="$fake:/usr/bin:/bin" \
        FAKE_ZIP="$zipdir/asset.zip" FAKE_SHA="$zipdir/asset.zip.sha256" \
        SHELL=/bin/bash TERM=dumb \
        bash getcsound.sh --user -y > "$root/out-again" 2>&1; then
        cat "$root/out-again" >&2
        fail "Linux repeated install smoke test failed"
    fi
    [[ $(grep -c '# Added by Csound 7 installer' "$home/.bashrc") -eq 1 ]] \
        || fail "repeated install duplicated the shell config notice"
    expected_path="export PATH=\"$home/.local/csound:\$PATH\""
    [[ $(grep -Fxc -- "$expected_path" "$home/.bashrc") -eq 1 ]] \
        || fail "repeated install duplicated the PATH entry"

    # Existing legacy duplicate notices in fish config are cleaned up.
    fish_home="$root/home-fish"
    mkdir -p "$fish_home/.config/fish"
    printf 'set -gx EDITOR vim\n' > "$fish_home/.config/fish/config.fish"
    for _ in 1 2 3; do
        printf '\n# Added by Csound 7 installer\n' >> "$fish_home/.config/fish/config.fish"
    done
    printf 'fish_add_path --global %s/.local/csound\n' "$fish_home" \
        >> "$fish_home/.config/fish/config.fish"
    if ! env -i HOME="$fish_home" PATH="$fake:/usr/bin:/bin" \
        FAKE_ZIP="$zipdir/asset.zip" FAKE_SHA="$zipdir/asset.zip.sha256" \
        SHELL=/usr/bin/fish TERM=dumb \
        bash getcsound.sh --user -y > "$root/out-fish" 2>&1; then
        cat "$root/out-fish" >&2
        fail "Linux fish install smoke test failed"
    fi
    [[ $(grep -c '# Added by Csound 7 installer' "$fish_home/.config/fish/config.fish") -eq 1 ]] \
        || fail "legacy duplicate notices were not cleaned up in fish config"
    [[ $(grep -c 'fish_add_path --global' "$fish_home/.config/fish/config.fish") -eq 1 ]] \
        || fail "fish PATH entry was duplicated"
    grep -q 'set -gx EDITOR vim' "$fish_home/.config/fish/config.fish" \
        || fail "unrelated shell config lines were removed"

    # If the PATH entry is already present without an installer notice, do not
    # add a duplicate notice.
    manual_home="$root/home-manual"
    mkdir -p "$manual_home"
    printf "export PATH=\"%s/.local/csound:\$PATH\"\n" "$manual_home" > "$manual_home/.bashrc"
    if ! env -i HOME="$manual_home" PATH="$fake:/usr/bin:/bin" \
        FAKE_ZIP="$zipdir/asset.zip" FAKE_SHA="$zipdir/asset.zip.sha256" \
        SHELL=/bin/bash TERM=dumb \
        bash getcsound.sh --user -y > "$root/out-manual" 2>&1; then
        cat "$root/out-manual" >&2
        fail "Linux manual-PATH install smoke test failed"
    fi
    if grep -q '# Added by Csound 7 installer' "$manual_home/.bashrc"; then
        fail "installer added a notice when the PATH entry was already present"
    fi
    expected_path="export PATH=\"$manual_home/.local/csound:\$PATH\""
    [[ $(grep -Fxc -- "$expected_path" "$manual_home/.bashrc") -eq 1 ]] \
        || fail "installer duplicated an existing manual PATH entry"

    # A symlinked shell config must be updated through the link, not replaced.
    symlink_home="$root/home-symlink"
    mkdir -p "$symlink_home/dotfiles"
    printf '# dotfiles bashrc\n' > "$symlink_home/dotfiles/bashrc"
    ln -s "$symlink_home/dotfiles/bashrc" "$symlink_home/.bashrc"
    if ! env -i HOME="$symlink_home" PATH="$fake:/usr/bin:/bin" \
        FAKE_ZIP="$zipdir/asset.zip" FAKE_SHA="$zipdir/asset.zip.sha256" \
        SHELL=/bin/bash TERM=dumb \
        bash getcsound.sh --user -y > "$root/out-symlink" 2>&1; then
        cat "$root/out-symlink" >&2
        fail "Linux symlinked config install smoke test failed"
    fi
    [[ -L "$symlink_home/.bashrc" ]] \
        || fail "installer replaced a symlinked shell config with a regular file"
    grep -q '# dotfiles bashrc' "$symlink_home/dotfiles/bashrc" \
        || fail "symlinked shell config target was not preserved"
    grep -Fxq '# Added by Csound 7 installer' "$symlink_home/dotfiles/bashrc" \
        || fail "symlinked shell config target was not updated"

    # The quiet mode must suppress the install chatter but keep one completion line.
    if ! env -i HOME="$root/home-quiet" PATH="$fake:/usr/bin:/bin" \
        FAKE_ZIP="$zipdir/asset.zip" FAKE_SHA="$zipdir/asset.zip.sha256" \
        SHELL=/bin/bash TERM=dumb \
        bash getcsound.sh --user -y --quiet > "$root/quiet.out" 2>&1; then
        cat "$root/quiet.out" >&2
        fail "Linux quiet install smoke test failed"
    fi
    if grep -q 'Portable Installer' "$root/quiet.out"; then
        fail "quiet mode still prints the installer banner"
    fi
    grep -q 'Csound 7 installed to' "$root/quiet.out" || fail "quiet mode did not print the completion line"

    # --release is accepted on Linux with a note and uses the normal portable path.
    if ! env -i HOME="$root/home-release" PATH="$fake:/usr/bin:/bin" \
        FAKE_ZIP="$zipdir/asset.zip" FAKE_SHA="$zipdir/asset.zip.sha256" \
        SHELL=/bin/bash TERM=dumb \
        bash getcsound.sh --user -y --release > "$root/release.out" 2>&1; then
        cat "$root/release.out" >&2
        fail "Linux --release install smoke test failed"
    fi
    grep -q 'Note: --release has no effect on Linux; the portable release is always used.' "$root/release.out" \
        || fail "Linux --release did not print the no-effect note"
    [[ -x "$root/home-release/.local/csound/csound" ]] \
        || fail "Linux --release did not install csound"
}

# run_macos_release_smoke -> exercises the macOS --release path on Linux using
# fake uname/sudo/curl/ditto. Checks both the default latest release lookup and
# a pinned CSOUND7_RELEASE_TAG, and verifies that the workflow run API is not
# queried when --release is given.
run_macos_release_smoke() {
    local root="$WORK/macos-release-$RANDOM"
    local fake="$root/fake" home="$root/home" fixtures="$root/fixtures"
    local record latest_out pinned_home pinned_record pinned_out
    mkdir -p "$fake" "$home" "$fixtures/pkg-latest" "$fixtures/pkg-pinned"

    printf 'pkg\n' > "$fixtures/pkg-latest/Csound7-7.1.0-universal.pkg"
    ( cd "$fixtures/pkg-latest" && zip -qr "$fixtures/latest.zip" Csound7-7.1.0-universal.pkg )
    printf 'pkg\n' > "$fixtures/pkg-pinned/Csound7-7.2.0-universal.pkg"
    ( cd "$fixtures/pkg-pinned" && zip -qr "$fixtures/pinned.zip" Csound7-7.2.0-universal.pkg )

    cat > "$fixtures/release-latest.json" <<'EOF'
{
  "tag_name": "v7.1.0",
  "name": "Csound 7.1.0"
}
EOF
    cat > "$fixtures/release-pinned.json" <<'EOF'
{
  "tag_name": "v7.2.0",
  "name": "Csound 7.2.0"
}
EOF

    cat > "$fake/uname" <<'EOF'
#!/usr/bin/env bash
echo Darwin
EOF
    cat > "$fake/sudo" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    # Fake ditto: `ditto -x -k SRC DEST` extracts with unzip.
    cat > "$fake/ditto" <<'EOF'
#!/usr/bin/env bash
while (($#)); do
    case "$1" in
        -x|-k) shift ;;
        *) break ;;
    esac
done
unzip -q "$1" -d "$2"
EOF
    cat > "$fake/curl" <<'EOF'
#!/usr/bin/env bash
out=""; url=""; auth=""
while (($#)); do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        -H) auth="$2"; shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
printf '%s %s\n' "$auth" "$url" >> "$RECORD"
case "$url" in
    'https://api.github.com/repos/csound/csound/releases/latest')
        cp "$FIXTURES/release-latest.json" "$out" ;;
    'https://api.github.com/repos/csound/csound/releases/tags/v7.2.0')
        cp "$FIXTURES/release-pinned.json" "$out" ;;
    'https://github.com/csound/csound/releases/download/v7.1.0/csound-macos-v7.1.0.zip')
        cp "$FIXTURES/latest.zip" "$out" ;;
    'https://github.com/csound/csound/releases/download/v7.2.0/csound-macos-v7.2.0.zip')
        cp "$FIXTURES/pinned.zip" "$out" ;;
    *) echo "unexpected curl URL: $url" >&2; exit 1 ;;
esac
EOF
    chmod +x "$fake/uname" "$fake/sudo" "$fake/ditto" "$fake/curl"

    record="$root/curl-latest.log"
    latest_out="$root/latest.out"
    if ! env -i HOME="$home" PATH="$fake:/usr/bin:/bin" \
        RECORD="$record" FIXTURES="$fixtures" GH_TOKEN=releasetoken \
        SHELL=/bin/bash TERM=dumb \
        setsid bash getcsound.sh --release > "$latest_out" 2>&1 </dev/null; then
        cat "$latest_out" >&2
        fail "macOS --release smoke test failed"
    fi

    grep -q 'Looking for the latest release of csound/csound...' "$latest_out" \
        || fail "macOS --release did not query the latest release"
    grep -q 'Using release: v7.1.0' "$latest_out" \
        || fail "macOS --release did not use the release tag"
    grep -q 'Using artifact: csound-macos-v7.1.0.zip' "$latest_out" \
        || fail "macOS --release did not select csound-macos-<tag>.zip"
    grep -q 'Package: Csound7-7.1.0-universal.pkg' "$latest_out" \
        || fail "macOS --release did not locate the .pkg in the release asset"
    grep -q 'Csound installed successfully.' "$latest_out" \
        || fail "macOS --release install did not complete"
    grep -q 'Bearer releasetoken https://api.github.com/repos/csound/csound/releases/latest' "$record" \
        || fail "macOS --release did not authenticate the release API query"
    grep -q '^ https://github.com/csound/csound/releases/download/v7.1.0/csound-macos-v7.1.0.zip$' "$record" \
        || fail "macOS --release did not download the release asset"
    if grep -q '/actions/' "$record"; then
        fail "macOS --release must not query workflow runs or artifacts"
    fi

    pinned_home="$root/home-pinned"
    pinned_record="$root/curl-pinned.log"
    pinned_out="$root/pinned.out"
    mkdir -p "$pinned_home"
    if ! env -i HOME="$pinned_home" PATH="$fake:/usr/bin:/bin" \
        RECORD="$pinned_record" FIXTURES="$fixtures" GH_TOKEN=releasetoken \
        CSOUND7_RELEASE_TAG=v7.2.0 \
        SHELL=/bin/bash TERM=dumb \
        setsid bash getcsound.sh --release > "$pinned_out" 2>&1 </dev/null; then
        cat "$pinned_out" >&2
        fail "macOS --release with CSOUND7_RELEASE_TAG failed"
    fi

    grep -q 'Looking for release v7.2.0 of csound/csound...' "$pinned_out" \
        || fail "macOS --release did not query the pinned release tag"
    grep -q 'Using release: v7.2.0' "$pinned_out" \
        || fail "macOS --release did not use the pinned release tag"
    grep -q 'Using artifact: csound-macos-v7.2.0.zip' "$pinned_out" \
        || fail "macOS --release did not select the pinned release asset"
    grep -q 'Package: Csound7-7.2.0-universal.pkg' "$pinned_out" \
        || fail "macOS --release did not locate the .pkg in the pinned release asset"
    grep -q 'Csound installed successfully.' "$pinned_out" \
        || fail "macOS --release with CSOUND7_RELEASE_TAG did not complete"
    grep -q 'Bearer releasetoken https://api.github.com/repos/csound/csound/releases/tags/v7.2.0' "$pinned_record" \
        || fail "macOS --release did not query the pinned release API URL"
    grep -q '^ https://github.com/csound/csound/releases/download/v7.2.0/csound-macos-v7.2.0.zip$' "$pinned_record" \
        || fail "macOS --release did not download the pinned release asset"
    if grep -q '/actions/' "$pinned_record"; then
        fail "macOS --release with CSOUND7_RELEASE_TAG must not query workflow runs"
    fi
}

# run_macos_artifact_fallback_smoke -> exercises macOS artifact selection and
# validation on Linux using fake uname/sudo/curl/ditto. The first run has a
# matching artifact whose archive contains no .pkg; the installer must reject
# it, ignore the *-bundle artifact, and fall back to the next successful run.
run_macos_artifact_fallback_smoke() {
    local root="$WORK/macos-fallback-$RANDOM"
    local fake="$root/fake" home="$root/home" fixtures="$root/fixtures"
    local record="$root/curl.log" out="$root/out"
    mkdir -p "$fake" "$home" "$fixtures/pkg-src" "$fixtures/empty-src/framework"

    # Fixture archives: one without a .pkg, one with a .pkg.
    printf 'library\n' > "$fixtures/empty-src/framework/lib.dylib"
    ( cd "$fixtures/empty-src" && zip -qr "$fixtures/empty-pkg.zip" . )
    printf 'pkg\n' > "$fixtures/pkg-src/Fake.pkg"
    ( cd "$fixtures/pkg-src" && zip -qr "$fixtures/good.zip" Fake.pkg )

    cat > "$fixtures/runs.json" <<'EOF'
{
  "total_count": 2,
  "workflow_runs": [
    {
      "id": 111,
      "conclusion": "success",
    },
    {
      "id": 222,
      "conclusion": "success",
    }
  ]
}
EOF
    cat > "$fixtures/artifacts-111.json" <<'EOF'
{
  "total_count": 2,
  "artifacts": [
    {
      "id": 1,
      "name": "csound-7.0.0-macosx-bundle",
      "expired": false
    },
    {
      "id": 2,
      "name": "csound-7.0.0-macosx",
      "expired": false
    }
  ]
}
EOF
    cat > "$fixtures/artifacts-222.json" <<'EOF'
{
  "total_count": 2,
  "artifacts": [
    {
      "id": 3,
      "name": "csound-7.0.0-macosx-bundle",
      "expired": false
    },
    {
      "id": 4,
      "name": "csound-7.0.0-macosx",
      "expired": false
    }
  ]
}
EOF

    cat > "$fake/uname" <<'EOF'
#!/usr/bin/env bash
echo Darwin
EOF
    cat > "$fake/sudo" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    # Fake ditto: `ditto -x -k SRC DEST` extracts with unzip.
    cat > "$fake/ditto" <<'EOF'
#!/usr/bin/env bash
while (($#)); do
    case "$1" in
        -x|-k) shift ;;
        *) break ;;
    esac
done
unzip -q "$1" -d "$2"
EOF
    cat > "$fake/curl" <<'EOF'
#!/usr/bin/env bash
out=""; url=""; auth=""
while (($#)); do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        -H) auth="$2"; shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
printf '%s %s\n' "$auth" "$url" >> "$RECORD"
case "$url" in
    *'/actions/workflows/'*'/runs?'*) cp "$FIXTURES/runs.json" "$out" ;;
    *'/actions/runs/111/artifacts'*) cp "$FIXTURES/artifacts-111.json" "$out" ;;
    *'/actions/runs/222/artifacts'*) cp "$FIXTURES/artifacts-222.json" "$out" ;;
    *'/actions/artifacts/2/zip') cp "$FIXTURES/empty-pkg.zip" "$out" ;;
    *'/actions/artifacts/4/zip') exit 22 ;;
    *'/runs/111/csound-7.0.0-macosx.zip') cp "$FIXTURES/empty-pkg.zip" "$out" ;;
    *'/runs/222/csound-7.0.0-macosx.zip') cp "$FIXTURES/good.zip" "$out" ;;
    *) echo "unexpected curl URL: $url" >&2; exit 1 ;;
esac
EOF
    cat > "$fake/sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$fake/uname" "$fake/sudo" "$fake/ditto" "$fake/curl" "$fake/sleep"

    if ! env -i HOME="$home" PATH="$fake:/usr/bin:/bin" \
        RECORD="$record" FIXTURES="$fixtures" GH_TOKEN=testtoken \
        SHELL=/bin/bash TERM=dumb \
        setsid bash getcsound.sh > "$out" 2>&1 </dev/null; then
        cat "$out" >&2
        fail "macOS artifact fallback smoke test failed"
    fi

    grep -q 'Using workflow run: 111' "$out" || fail "did not try the latest successful run"
    grep -q 'Using workflow run: 222' "$out" || fail "did not fall back to the older successful run"
    grep -q 'No .pkg was found inside csound-7.0.0-macosx' "$out" \
        || fail "empty/no-pkg artifact was not rejected"
    grep -q 'GitHub API download failed for csound-7.0.0-macosx; trying nightly.link' "$out" \
        || fail "did not fall back to nightly.link after a GitHub API download failure"
    grep -q 'Package: Fake.pkg' "$out" || fail "did not locate the .pkg in the fallback artifact"
    grep -q 'Csound installed successfully.' "$out" || fail "install did not complete"
    grep -q 'Bearer testtoken.*actions/artifacts/2/zip' "$record" \
        || fail "artifact was not downloaded from the GitHub API with the token"
    grep -q 'runs/222/csound-7.0.0-macosx.zip' "$record" \
        || fail "nightly.link fallback was not used"
    if grep -q 'csound-7.0.0-macosx-bundle' "$record"; then
        fail "the *-bundle artifact must not be downloaded"
    fi
}

if command -v setsid >/dev/null 2>&1; then
    echo "== macOS artifact validation and fallback =="
    run_macos_artifact_fallback_smoke
    echo "== macOS --release (latest and pinned tag) =="
    run_macos_release_smoke
else
    echo "   skipped: setsid not available to detach from the terminal"
fi

# run_linux_existing_prompt_test -> runs the Linux installer interactively
# under a pseudo-terminal with a fake existing Csound installation. It checks
# that the installer reports the existing path/version, compares it with the
# downloaded version, and requires confirmation.
run_linux_existing_prompt_test() {
    local root="$WORK/linux-prompt-$RANDOM"
    local src="$root/src" fake="$root/fake" zipdir="$root/zip"
    local installed="$root/installed" home="$root/home"
    mkdir -p "$src/plugins" "$fake" "$zipdir" "$installed/bin" "$home"

    # Downloaded portable archive reports version 7.1.0.
    cat > "$src/csound" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "--version" ]; then
    echo '--Csound version 7.1.0 (double samples) Jan  1 2026'
else
    echo csound
fi
EOF
    chmod +x "$src/csound"
    printf 'x' > "$src/libcsound64.so.7.0"
    printf 'x' > "$src/plugins/portable.so"
    ( cd "$src" && zip -qr "$zipdir/asset.zip" . )
    sha256sum "$zipdir/asset.zip" | awk '{print $1"  csound7-linux-x86_64.zip"}' > "$zipdir/asset.zip.sha256"

    # Existing Csound in PATH reports an older version 7.0.0.
    cat > "$installed/bin/csound" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "--version" ]; then
    echo '--Csound version 7.0.0 (double samples) Jan  1 2026'
else
    echo csound
fi
EOF
    chmod +x "$installed/bin/csound"

    cat > "$fake/uname" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    -s) echo Linux ;;
    -m) echo x86_64 ;;
    *)  echo Linux ;;
esac
EOF
    cat > "$fake/curl" <<'EOF'
#!/usr/bin/env bash
out=""; url=""
while (($#)); do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        -*) shift ;;
        *)  url="$1"; shift ;;
    esac
done
case "$url" in
    *.sha256) cp "$FAKE_SHA" "$out" ;;
    *.zip)    cp "$FAKE_ZIP" "$out" ;;
    *) echo "unexpected curl URL: $url" >&2; exit 1 ;;
esac
EOF
    chmod +x "$fake/uname" "$fake/curl"

    # Decline without passing --user/--system: the existing-installation
    # confirmation must appear before the installation-mode question.
    local out
    out=$(printf 'n\n' | env -i HOME="$home" \
        PATH="$installed/bin:$fake:/usr/bin:/bin" \
        FAKE_ZIP="$zipdir/asset.zip" FAKE_SHA="$zipdir/asset.zip.sha256" \
        SHELL=/bin/bash TERM=dumb \
        script -qec "bash getcsound.sh" /dev/null 2>&1)

    grep -q "Csound is already installed at $installed/bin/csound (version 7.0.0)" <<<"$out" \
        || fail "existing Csound path/version was not reported"
    grep -q 'The installed version (7.0.0) differs from the downloaded version (7.1.0)' <<<"$out" \
        || fail "installed and downloaded versions were not compared"
    grep -q 'Continue and overwrite it?' <<<"$out" \
        || fail "confirmation prompt was not shown"
    if grep -q 'Installation mode' <<<"$out"; then
        fail "installation mode was asked before the existing-installation check"
    fi
    [[ ! -e "$home/.local/csound/csound" ]] \
        || fail "install continued after the user declined"

    # Confirming lets the installation proceed.
    home="$root/home-yes"
    mkdir -p "$home"
    out=$(printf 'y\n' | env -i HOME="$home" \
        PATH="$installed/bin:$fake:/usr/bin:/bin" \
        FAKE_ZIP="$zipdir/asset.zip" FAKE_SHA="$zipdir/asset.zip.sha256" \
        SHELL=/bin/bash TERM=dumb \
        script -qec "bash getcsound.sh --user" /dev/null 2>&1)
    [[ -x "$home/.local/csound/csound" ]] \
        || fail "install did not proceed after confirmation"
}

echo "== Linux install (user-local, non-interactive) =="
run_linux_install_smoke

if command -v script >/dev/null 2>&1; then
    echo "== Linux interactive existing-Csound prompt =="
    run_linux_existing_prompt_test
else
    echo "   skipped: script not available to provide a pseudo-terminal"
fi

echo "lint tests OK"
