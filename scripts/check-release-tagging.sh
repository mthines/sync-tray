#!/usr/bin/env bash
set -euo pipefail

# Run the workflow step itself, with every push directed to a disposable remote.
scratch=$(mktemp -d "${TMPDIR:-/tmp}/release-tagging.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
awk '/^      - name: Create tag$/{ found=1 } found && /^        run: \|$/{ run=1; next } run && NF && !/^          /{ exit } run { sub(/^          /, ""); print }' \
  .github/workflows/ci.yml > "$scratch/tag.sh"
test -s "$scratch/tag.sh"

for scenario in recovery bump rejection beta; do (
  git init -q --bare --initial-branch=main "$scratch/$scenario.git"
  git init -q --initial-branch=main "$scratch/$scenario"
  cd "$scratch/$scenario"
  git config core.hooksPath "$scratch/$scenario.git/hooks"
  git config user.name 'Release test'
  git config user.email 'release-test@example.invalid'
  git config commit.gpgSign false
  git config tag.gpgSign false
  mkdir SyncTray
  printf '<key>CFBundleShortVersionString</key>\n<string>0.140.0</string>\n' > SyncTray/Info.plist
  git add SyncTray/Info.plist
  git commit -qm fixture
  before=$(git rev-parse HEAD)
  remote="$scratch/$scenario.git"
  git --git-dir="$remote" config core.hooksPath "$remote/hooks"
  git remote add origin "$remote"
  git push -q origin main

  export IS_BETA=false VERSION=0.140.1 TAG=v0.140.1 GITHUB_OUTPUT="$scratch/$scenario.out"
  case "$scenario" in
    recovery) VERSION=0.140.0; TAG=v0.140.0 ;;
    beta) IS_BETA=true; TAG=v0.140.1-beta.1.1; git checkout -q --detach ;;
    rejection)
      printf '%s\n' '#!/bin/sh' 'case "$1" in refs/tags/*) exit 1;; esac' > "$remote/hooks/update"
      chmod +x "$remote/hooks/update"
      if bash -eo pipefail "$scratch/tag.sh"; then exit 1; fi
      test "$(git --git-dir="$remote" rev-parse main)" = "$before"
      test -z "$(git --git-dir="$remote" tag -l "$TAG")"
      test ! -e "$GITHUB_OUTPUT"
      exit 0 ;;
  esac

  bash -eo pipefail "$scratch/tag.sh"
  test "$(cat "$GITHUB_OUTPUT")" = created=true
  tagged=$(git --git-dir="$remote" rev-parse "refs/tags/$TAG^{}")
  test "$tagged" = "$(git --git-dir="$remote" rev-parse main)"
  if [[ "$scenario" == bump ]]; then
    test "$(git rev-parse HEAD^)" = "$before"
    grep -Fx '<string>0.140.1</string>' SyncTray/Info.plist
  else
    test "$tagged" = "$before"
  fi

  # A fresh runner sees the tag after fetching and does not start a second release.
  git tag -d "$TAG" >/dev/null
  git fetch -q --tags origin
  : > "$GITHUB_OUTPUT"
  bash -eo pipefail "$scratch/tag.sh"
  test "$(cat "$GITHUB_OUTPUT")" = created=false
); done
