#!/bin/sh
# Xcode's script sandbox grants literal paths, not a directory's descendants.
# Run before build planning so the metadata phase can declare every Git input.
set -eu

INPUTS="${PROJECT_TEMP_DIR}/SyncTray-GitMetadataInputs.xcfilelist"
mkdir -p "${PROJECT_TEMP_DIR}"
# A failed pre-action must not leave an earlier build's declarations usable.
rm -f "$INPUTS"
TEMP_INPUTS=$(mktemp "${INPUTS}.XXXXXX")
trap 'rm -f "$TEMP_INPUTS"' EXIT HUP INT TERM

GIT_DIR=$(git -C "${SRCROOT}" rev-parse --absolute-git-dir)
COMMON_DIR=$(git -C "${SRCROOT}" rev-parse --git-common-dir)
case "$COMMON_DIR" in
    /*) ;;
    *) COMMON_DIR="${SRCROOT}/$COMMON_DIR" ;;
esac

# Include directories too: Git enumerates object packs to abbreviate the SHA.
# In a linked worktree, HEAD and the shared refs/config/objects live separately.
declare_git_inputs() {
    printf '%s\n' "$1"
    for name in HEAD config config.worktree commondir packed-refs shallow refs objects; do
        if [ -e "$1/$name" ]; then
            find "$1/$name" -print
        fi
    done
}

{
    printf '%s\n' "${SRCROOT}/.git"
    declare_git_inputs "$GIT_DIR"
    if [ "$COMMON_DIR" != "$GIT_DIR" ]; then
        declare_git_inputs "$COMMON_DIR"
    fi
} > "$TEMP_INPUTS"
LC_ALL=C sort -u -o "$TEMP_INPUTS" "$TEMP_INPUTS"
mv "$TEMP_INPUTS" "$INPUTS"
