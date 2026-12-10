#!/bin/zsh
set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: zsh scripts/build-app.sh [debug|release] [--arch arm64|x86_64]

Build and locally sign SessioX using the committed AppIcon.icns.
Configuration defaults to release; architecture defaults to this Mac.

Without --arch: dist/SessioX.app
With --arch:    dist/<arch>/SessioX.app

Run zsh scripts/build-icon.sh separately after changing the icon source.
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

configuration="release"
configuration_was_set=false
requested_architecture=""
while (( $# > 0 )); do
    case "$1" in
        debug|release)
            [[ "$configuration_was_set" == false ]] || invalid_argument 'Specify the configuration only once.'
            configuration="$1"
            configuration_was_set=true
            ;;
        --arch)
            (( $# >= 2 )) || invalid_argument '--arch requires arm64 or x86_64.'
            [[ -z "$requested_architecture" ]] || invalid_argument 'Specify --arch only once.'
            requested_architecture="$2"
            case "$requested_architecture" in
                arm64|x86_64) ;;
                *) invalid_argument "Unsupported architecture: $requested_architecture" ;;
            esac
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *) invalid_argument "Unexpected argument: $1" ;;
    esac
    shift
done

[[ "$(uname -s)" == Darwin ]] || fail 'Building SessioX requires macOS and the Xcode Swift toolchain.'
command -v swift > /dev/null || fail 'Swift was not found. Install Xcode and select its toolchain.'

project_root="${0:A:h:h}"
architecture="${requested_architecture:-$(uname -m)}"
case "$architecture" in
    arm64|x86_64) ;;
    *) fail "Unsupported host architecture: $architecture. Use --arch arm64 or --arch x86_64." ;;
esac

distribution_directory="$project_root/dist"
output_directory="$distribution_directory"
if [[ -n "$requested_architecture" ]]; then
    output_directory="$distribution_directory/$architecture"
fi
application_path="$output_directory/SessioX.app"
scratch_directory="$project_root/.build/application-$architecture"
info_path="$project_root/Resources/Info.plist"
icon_path="$project_root/Resources/AppIcon.icns"
localizations=(en zh-Hans)

[[ -f "$info_path" ]] || fail "Missing resource: $info_path"
[[ -f "$icon_path" ]] || fail "Missing resource: $icon_path. Run zsh scripts/build-icon.sh to regenerate it."
for localization in "${localizations[@]}"; do
    [[ -f "$project_root/Resources/$localization.lproj/Localizable.strings" ]] || fail "Missing localization: Resources/$localization.lproj/Localizable.strings"
    [[ -f "$project_root/Resources/$localization.lproj/InfoPlist.strings" ]] || fail "Missing localized Info.plist strings: Resources/$localization.lproj/InfoPlist.strings"
done
plutil -lint "$info_path"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$info_path")" == CodexSessions ]] || fail 'Unexpected CFBundleExecutable.'
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$info_path")" == SessioX ]] || fail 'Unexpected CFBundleName.'
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$info_path")" == SessioX ]] || fail 'Unexpected CFBundleDisplayName.'
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info_path")" == local.codexsessions.app ]] || fail 'Unexpected CFBundleIdentifier.'
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$info_path")" == AppIcon.icns ]] || fail 'Unexpected CFBundleIconFile.'

ensure_output_is_safe() {
    [[ ! -L "$distribution_directory" && ! -L "$output_directory" && ! -L "$application_path" ]] || fail 'Refusing to write through a symlink in the application output path.'
    [[ ! -e "$application_path" || -d "$application_path" ]] || fail "The application output is not a directory: $application_path"
    local process_paths
    local process_path
    process_paths="$(/bin/ps -axww -o comm=)" || fail 'Cannot check whether the output application is running.'
    for process_path in "${(@f)process_paths}"; do
        [[ "$process_path" != "$application_path/Contents/MacOS/CodexSessions" ]] || fail "Quit the application before rebuilding it: $application_path"
    done
}

ensure_output_is_safe
cd "$project_root"
printf 'Building SessioX (%s, %s)...\n' "$configuration" "$architecture"
swift build -c "$configuration" --arch "$architecture" --scratch-path "$scratch_directory"
binary_directory="$(swift build -c "$configuration" --arch "$architecture" --scratch-path "$scratch_directory" --show-bin-path)"
binary_path="$binary_directory/CodexSessions"
[[ -x "$binary_path" ]] || fail "The build did not produce an executable: $binary_path"
[[ "$(lipo -archs "$binary_path")" == "$architecture" ]] || fail 'The built executable has an unexpected architecture.'

ensure_output_is_safe
mkdir -p "$output_directory"
staging_directory="$(mktemp -d "$output_directory/.sessiox-build.XXXXXX")"
staged_application="$staging_directory/SessioX.app"

cleanup() {
    if [[ -d "$staging_directory/previous.app" && ! -e "$application_path" ]]; then
        if ! mv "$staging_directory/previous.app" "$application_path"; then
            printf 'Could not restore the previous application; it remains at %s\n' "$staging_directory/previous.app" >&2
            return 0
        fi
    fi
    if [[ -d "$staging_directory" ]]; then
        /bin/rm -r -- "$staging_directory"
    fi
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$staged_application/Contents/MacOS" "$staged_application/Contents/Resources"
cp "$binary_path" "$staged_application/Contents/MacOS/CodexSessions"
cp "$info_path" "$staged_application/Contents/Info.plist"
cp "$icon_path" "$staged_application/Contents/Resources/AppIcon.icns"
for localization in "${localizations[@]}"; do
    cp -R "$project_root/Resources/$localization.lproj" "$staged_application/Contents/Resources/$localization.lproj"
done
chmod 755 "$staged_application/Contents/MacOS/CodexSessions"
codesign --force --sign - "$staged_application"
codesign --verify --deep --strict "$staged_application"
plutil -lint "$staged_application/Contents/Info.plist"
cmp "$info_path" "$staged_application/Contents/Info.plist"
cmp "$icon_path" "$staged_application/Contents/Resources/AppIcon.icns"
for localization in "${localizations[@]}"; do
    diff -r "$project_root/Resources/$localization.lproj" "$staged_application/Contents/Resources/$localization.lproj"
done

ensure_output_is_safe
if [[ -e "$application_path" ]]; then
    mv "$application_path" "$staging_directory/previous.app"
fi
mv "$staged_application" "$application_path"
printf '\nBuilt: %s\nArchitecture: %s\nSignature: local ad hoc (not notarized)\n' "$application_path" "$architecture"
