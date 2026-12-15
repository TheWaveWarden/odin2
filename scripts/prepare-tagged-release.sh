#!/bin/bash
#
# Prepares a GitHub release for a version tag (used by the TaggedRelease job in azure-pipelines.yml).
#
#   prepare-tagged-release.sh <tag> <asset-dir> <notes-file>
#
#   <tag>         the pushed git tag, must look like vX.Y.Z (e.g. v2.4.2)
#   <asset-dir>   folder holding the downloaded build artifacts
#   <notes-file>  where to write the release notes (markdown)
#
# Fails (exit 1) without writing anything usable if
#   - the tag is not of the form vX.Y.Z
#   - any version in CMakeLists.txt, the Mac .pkgproj or the Windows .iss differs from the tag
#   - change_log.md has no non-empty "# X.Y.Z" section
#   - one of the four expected installers is missing or empty in <asset-dir>
#
# On success it prints Azure Pipelines logging commands that set ODIN_TAG (vX.Y.Z),
# ODIN_VERSION (X.Y.Z) and ODIN_DEB_VERSION (X.Y-Z) for the following steps.

set -Eeuo pipefail

fail() {
    echo "##vso[task.logissue type=error]$*"
    echo "ERROR: $*" >&2
    exit 1
}
# Any other failing command: say where, instead of stopping silently
trap 'fail "Unexpected error (exit code $?) in $0 at line $LINENO."' ERR

if [ "$#" -ne 3 ]; then
    echo "usage: $0 <tag> <asset-dir> <notes-file>" >&2
    exit 2
fi

TAG="$1"
ASSET_DIR="$2"
NOTES_FILE="$3"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# ---------------------------------------------------------------- tag format
if ! [[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    fail "Tag '$TAG' is not of the form vX.Y.Z, refusing to create a release."
fi
VERSION="${TAG#v}"
IFS='.' read -r V_MAJOR V_MINOR V_PATCH <<< "$VERSION"
# Same scheme as the Linux packaging step in azure-pipelines.yml
DEB_VERSION="${V_MAJOR}.${V_MINOR}-${V_PATCH}"

echo "Tag: $TAG  ->  version $VERSION (deb $DEB_VERSION)" >&2

# ---------------------------------------------------------------- version consistency
# Prints every value of a version field, one per line, with CR stripped (some files are stored CRLF).
versions_cmake_project() { tr -d '\r' < "$ROOT/CMakeLists.txt" | awk '$1 ~ /^project\(Odin2$/ && $2 == "VERSION" { print $3 }'; }
# Same lines and field as the build steps' `grep "VERSION \"" | awk '{print $2}'` that name the installers
versions_cmake_quoted() { tr -d '\r' < "$ROOT/CMakeLists.txt" | awk '/VERSION "/ { v = $2; gsub(/"/, "", v); print v }'; }
# The package versions are the <string> values after <key>VERSION</key>;
# the same key with an <integer> value is the Packages file-format version and is ignored.
versions_pkgproj() {
    tr -d '\r' < "$ROOT/installers/mac/Odin2MacInstaller.pkgproj" | awk '
        want && /^[ \t]*<string>.*<\/string>[ \t]*$/ { line = $0; sub(/^[ \t]*<string>/, "", line); sub(/<\/string>[ \t]*$/, "", line); print line }
        { want = 0 }
        /^[ \t]*<key>VERSION<\/key>[ \t]*$/ { want = 1 }'
}
versions_iss() { tr -d '\r' < "$ROOT/installers/windows/win_installer.iss" | awk -F= '$1 == "AppVersion" { print $2 }'; }

check_versions() {
    local label="$1" values="$2"
    if [ -z "$values" ]; then
        fail "No version found in $label."
    fi
    local v
    while IFS= read -r v; do
        if [ "$v" != "$VERSION" ]; then
            fail "$label has version '$v', but the tag says '$VERSION'."
        fi
    done <<< "$values"
    echo "  ok: $label ($(printf '%s\n' "$values" | wc -l | tr -d ' ')x $VERSION)" >&2
}

for f in CMakeLists.txt installers/mac/Odin2MacInstaller.pkgproj installers/windows/win_installer.iss change_log.md; do
    [ -f "$ROOT/$f" ] || fail "$f not found in $ROOT."
done

echo "Checking versions:" >&2
check_versions "CMakeLists.txt project()" "$(versions_cmake_project)"
check_versions "CMakeLists.txt VERSION \"...\"" "$(versions_cmake_quoted)"
check_versions "installers/mac/Odin2MacInstaller.pkgproj" "$(versions_pkgproj)"
check_versions "installers/windows/win_installer.iss AppVersion" "$(versions_iss)"

# ---------------------------------------------------------------- release notes from change_log.md
# Section starts at "# X.Y.Z" (optionally followed by a suffix like "beta") and ends before the next "# " heading.
# Leading and trailing blank lines are dropped.
# awk must read its whole input: an early "exit" would kill tr with SIGPIPE and fail the pipeline.
SECTION="$(tr -d '\r' < "$ROOT/change_log.md" | awk -v ver="$VERSION" '
    done { next }
    $1 == "#" && found { done = 1; next }
    $1 == "#" && $2 == ver { found = 1; next }
    found { lines[++n] = $0 }
    END {
        first = 1; while (first <= n && lines[first] ~ /^[ \t]*$/) first++
        last = n;  while (last >= first && lines[last] ~ /^[ \t]*$/) last--
        for (i = first; i <= last; i++) print lines[i]
    }')"

if [ -z "$SECTION" ]; then
    fail "change_log.md has no entries under '# $VERSION'. Add them before tagging."
fi
echo "  ok: change_log.md section '# $VERSION' ($(printf '%s\n' "$SECTION" | wc -l | tr -d ' ') lines)" >&2

# ---------------------------------------------------------------- build artifacts
# The asset upload in GitHubRelease@1 silently skips paths that do not exist, so check them here.
EXPECTED_ASSETS=(
    "Odin${VERSION}WinInstaller.exe"
    "Odin${VERSION}MacInstaller.pkg"
    "Odin${VERSION}Linux.zip"
    "Odin2-synth_${DEB_VERSION}.deb"
)
echo "Checking installers in $ASSET_DIR:" >&2
[ -d "$ASSET_DIR" ] || fail "Asset folder '$ASSET_DIR' does not exist."
for asset in "${EXPECTED_ASSETS[@]}"; do
    [ -f "$ASSET_DIR/$asset" ] || fail "Installer '$asset' is missing in '$ASSET_DIR'."
    [ -s "$ASSET_DIR/$asset" ] || fail "Installer '$asset' is empty."
    echo "  ok: $asset ($(wc -c < "$ASSET_DIR/$asset" | tr -d ' ') bytes)" >&2
done
for f in "$ASSET_DIR"/*; do
    [ -e "$f" ] || continue
    name="$(basename "$f")"
    known=0
    for asset in "${EXPECTED_ASSETS[@]}"; do
        if [ "$name" = "$asset" ]; then known=1; fi
    done
    if [ "$known" -eq 0 ]; then
        echo "##vso[task.logissue type=warning]Not uploading unexpected file '$name' from the build artifacts."
    fi
done

# ---------------------------------------------------------------- write notes, export variables
{
    printf '%s\n' "$SECTION"
    printf '\n---\n\n'
    printf 'These installers are built automatically and are not code-signed. Signed installers are available at https://thewavewarden.com/odin2\n'
} > "$NOTES_FILE"
echo "Release notes written to $NOTES_FILE" >&2

echo "##vso[task.setvariable variable=ODIN_TAG]$TAG"
echo "##vso[task.setvariable variable=ODIN_VERSION]$VERSION"
echo "##vso[task.setvariable variable=ODIN_DEB_VERSION]$DEB_VERSION"
