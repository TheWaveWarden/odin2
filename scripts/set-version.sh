#!/bin/bash
#
# Sets the Odin2 version everywhere it is stored, and adds a heading for it to change_log.md.
#
#   scripts/set-version.sh X.Y.Z        e.g. scripts/set-version.sh 2.4.2
#
# Updates
#   CMakeLists.txt                             project(Odin2 VERSION X.Y.Z ...)  and  VERSION "X.Y.Z"
#   installers/mac/Odin2MacInstaller.pkgproj   the 3 package versions (<key>VERSION</key> <string>X.Y.Z</string>)
#   installers/windows/win_installer.iss       AppVersion=X.Y.Z
#   change_log.md                              adds "# X.Y.Z" at the top if that section does not exist yet
#
# Nothing is written unless every place was found exactly as often as expected.
# Line endings (LF or CRLF) of each file are kept. Needs bash and perl (Linux, macOS, Git Bash).
# The changelog entries are yours to write: the release job refuses a tag whose section is empty.

set -Eeuo pipefail

TMP_SUFFIX=".set-version.tmp"
fail() { echo "ERROR: $*" >&2; exit 1; }
trap 'fail "Unexpected error (exit code $?) at line $LINENO."' ERR

[ "$#" -eq 1 ] || { echo "usage: $0 X.Y.Z" >&2; exit 2; }
NEW="$1"
[[ "$NEW" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "'$NEW' is not of the form X.Y.Z (no leading 'v')."
command -v perl > /dev/null || fail "perl is required."

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CMAKE="$ROOT/CMakeLists.txt"
PKGPROJ="$ROOT/installers/mac/Odin2MacInstaller.pkgproj"
ISS="$ROOT/installers/windows/win_installer.iss"
CHANGELOG="$ROOT/change_log.md"
FILES=("$CMAKE" "$PKGPROJ" "$ISS" "$CHANGELOG")
for f in "${FILES[@]}"; do [ -f "$f" ] || fail "$f not found."; done
# Temp files are removed whatever happens
trap 'for f in "${FILES[@]}"; do rm -f "$f$TMP_SUFFIX"; done' EXIT

OLD="$(perl -ne 'if (/^project\(Odin2 VERSION ([0-9]+\.[0-9]+\.[0-9]+)\s/) { print $1; exit }' "$CMAKE")"
[ -n "$OLD" ] || fail "Could not read the current version from CMakeLists.txt."

# Refuse to go backwards by accident (the same version is fine: it only fills in what is missing)
IFS='.' read -r o1 o2 o3 <<< "$OLD"
IFS='.' read -r n1 n2 n3 <<< "$NEW"
if (( 10#$n1 < 10#$o1 || (10#$n1 == 10#$o1 && (10#$n2 < 10#$o2 || (10#$n2 == 10#$o2 && 10#$n3 < 10#$o3))) )); then
    fail "$NEW is lower than the current version $OLD."
fi
echo "Setting version $OLD -> $NEW"

# replace <file> <expected counts, comma separated> <perl substitution>...
# Applies the substitutions in order ($v is the new version), writes the result to <file>$TMP_SUFFIX
# and compares the number of replacements of each substitution with the expected counts.
replace() {
    local file="$1" expected="$2"; shift 2
    local counts
    counts="$(V="$NEW" perl -e '
        binmode STDIN; binmode STDOUT;
        our $v = $ENV{V};
        local $/; local $_ = <STDIN>; $_ = "" unless defined;
        my @n;
        for my $code (@ARGV) { my $n = eval $code; die $@ if $@; push @n, ($n || 0); }
        print;
        print STDERR join(",", @n), "\n";' "$@" < "$file" 2>&1 > "$file$TMP_SUFFIX")"
    [ "$counts" = "$expected" ] || fail "${file#"$ROOT"/}: expected $expected replacement(s), got '$counts'. Nothing was changed."
    echo "  ${file#"$ROOT"/}: ok ($counts)"
}

replace "$CMAKE"   "1,1" \
    's/^(project\(Odin2 VERSION )[0-9]+\.[0-9]+\.[0-9]+(?=\s)/${1}$v/mg' \
    's/(VERSION ")[0-9]+\.[0-9]+\.[0-9]+(")/${1}$v${2}/g'
replace "$PKGPROJ" "3" \
    's/(<key>VERSION<\/key>\r?\n[ \t]*<string>)[0-9]+\.[0-9]+\.[0-9]+(<\/string>)/${1}$v${2}/g'
replace "$ISS"     "1" \
    's/^(AppVersion=)[0-9]+\.[0-9]+\.[0-9]+(?=\r?$)/${1}$v/mg'

# Changelog: add "# X.Y.Z" + empty line on top (with the file's own line ending), unless the section exists
if V="$NEW" perl -e 'local $/; my $c = <STDIN> // ""; exit($c =~ /^# \Q$ENV{V}\E(?:[ \t][^\r\n]*)?\r?$/m ? 0 : 1)' < "$CHANGELOG"; then
    cp "$CHANGELOG" "$CHANGELOG$TMP_SUFFIX"
    CHANGELOG_NOTE="change_log.md already has a '# $NEW' section."
else
    V="$NEW" perl -e '
        binmode STDIN; binmode STDOUT;
        local $/; my $c = <STDIN> // "";
        my $eol = $c =~ /\r\n/ ? "\r\n" : "\n";
        print "# $ENV{V}$eol$eol", $c;' < "$CHANGELOG" > "$CHANGELOG$TMP_SUFFIX"
    CHANGELOG_NOTE="Added '# $NEW' to the top of change_log.md: write the entries below it before tagging."
fi

# Everything checked: write back in place (cat keeps the files' permissions)
for f in "${FILES[@]}"; do cat "$f$TMP_SUFFIX" > "$f"; done

echo "$CHANGELOG_NOTE"
echo "When merged to master, release with:  git tag v$NEW && git push origin v$NEW"
