#!/bin/zsh
set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: zsh scripts/package-app.sh <arm64|x86_64> [--overwrite]

Build a release App and create a ZIP for the selected architecture.
The version comes from Resources/Info.plist.

App: dist/<arch>/SessioX.app
ZIP: dist/SessioX-<version>-<arch>.zip

Existing ZIPs are preserved unless --overwrite is explicitly supplied.
The App uses a local ad hoc signature and is not notarized.
USAGE
}

fail() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

invalid_argument() {
    printf 'Error: %s\n\n' "$*" >&2
    usage >&2
    exit 2
}

architecture=""
overwrite=false
while (( $# > 0 )); do
    case "$1" in
        arm64|x86_64)
            [[ -z "$architecture" ]] || invalid_argument 'Specify the architecture only once.'
            architecture="$1"
            ;;
        --overwrite)
            [[ "$overwrite" == false ]] || invalid_argument 'Specify --overwrite only once.'
            overwrite=true
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *) invalid_argument "Unexpected argument: $1" ;;
    esac
    shift
done
[[ -n "$architecture" ]] || invalid_argument 'An explicit arm64 or x86_64 architecture is required.'
[[ "$(uname -s)" == Darwin ]] || fail 'Packaging SessioX requires macOS and the Xcode Swift toolchain.'

project_root="${0:A:h:h}"
info_path="$project_root/Resources/Info.plist"
[[ -f "$info_path" ]] || fail "Missing resource: $info_path"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info_path")"
[[ "$version" =~ '^[0-9]+(\.[0-9]+){0,2}$' ]] || fail 'CFBundleShortVersionString must contain one to three numeric components.'
distribution_directory="$project_root/dist"
application_path="$distribution_directory/$architecture/SessioX.app"
archive_path="$distribution_directory/SessioX-$version-$architecture.zip"

ensure_archive_is_safe() {
    [[ ! -L "$distribution_directory" && ! -L "$archive_path" ]] || fail 'Refusing to write through a symlink in the ZIP output path.'
    [[ ! -e "$archive_path" || -f "$archive_path" ]] || fail "The ZIP output is not a regular file: $archive_path"
    [[ ! -e "$archive_path" || "$overwrite" == true ]] || fail "ZIP already exists: $archive_path. Use --overwrite to replace this version explicitly."
}

ensure_archive_is_safe
zsh "$project_root/scripts/build-app.sh" release --arch "$architecture"
codesign --verify --deep --strict "$application_path"
staging_directory="$(mktemp -d "$distribution_directory/.sessiox-package.XXXXXX")"
staged_archive="$staging_directory/SessioX-$version-$architecture.zip"
verification_directory="$staging_directory/verification"

cleanup() {
    if [[ -d "$staging_directory" ]]; then
        /bin/rm -r -- "$staging_directory"
    fi
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

ditto -c -k --sequesterRsrc --keepParent "$application_path" "$staged_archive"
unzip -tq "$staged_archive"
ditto -x -k "$staged_archive" "$verification_directory"
verified_application="$verification_directory/SessioX.app"
[[ -x "$verified_application/Contents/MacOS/CodexSessions" ]] || fail 'The ZIP did not preserve executable permissions.'
[[ "$(stat -f '%Lp' "$verified_application/Contents/MacOS/CodexSessions")" == 755 ]] || fail 'The ZIP has unexpected executable permissions.'
[[ "$(lipo -archs "$verified_application/Contents/MacOS/CodexSessions")" == "$architecture" ]] || fail 'The ZIP contains an unexpected architecture.'
diff -qr "$application_path" "$verified_application"
codesign --verify --deep --strict "$verified_application"
ensure_archive_is_safe
mv -f "$staged_archive" "$archive_path"
printf '\nPackaged: %s\nVersion: %s\nArchitecture: %s\n' "$archive_path" "$version" "$architecture"
stat -f 'Size: %z bytes' "$archive_path"
shasum -a 256 "$archive_path"
