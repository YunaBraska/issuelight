#!/bin/sh

set -eu

script_directory=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repository_root=$(CDPATH='' cd -- "$script_directory/.." && pwd)
environment_file="$repository_root/integration/icinga2/.env.local"
review_bundle_identifier=berlin.yuna.issuelight.review
review_product_name='IssueLight Review'
review_derived_data=${TMPDIR:-/tmp}/issuelight-review-derived
review_seed_binary=${TMPDIR:-/tmp}/issuelight-review-source-seed
user_name=$(id -un)
user_directory=$(dscl . -read "/Users/$user_name" NFSHomeDirectory | awk '{print $2}')
review_app_directory="$user_directory/Applications"
review_app="$review_app_directory/$review_product_name.app"
review_sources_directory="$user_directory/Library/Application Support/$review_bundle_identifier"
review_sources_file="$review_sources_directory/sources.json"

review_signer=${APPLE_LOCAL_TEST_IDENTITY_SHA1:-${APPLE_DEVELOPMENT_IDENTITY_SHA1:-}}
if [ -z "$review_signer" ]; then
    review_signer=$(security find-identity -v -p codesigning | awk '
        /"Apple Development:/ { identity = $2; count++ }
        END { if (count == 1) print identity }
    ')
fi
if ! printf '%s\n' "$review_signer" | grep -Eq '^[0-9A-Fa-f]{40}$'; then
    printf '%s\n' 'Select an Apple Development signing identity via APPLE_DEVELOPMENT_IDENTITY_SHA1.' >&2
    exit 2
fi

xcodebuild build -quiet \
    -project "$repository_root/IssueLight/IssueLight.xcodeproj" \
    -scheme IssueLight \
    -configuration Debug \
    -destination 'platform=macOS' \
    -derivedDataPath "$review_derived_data" \
    PRODUCT_BUNDLE_IDENTIFIER="$review_bundle_identifier" \
    PRODUCT_NAME="$review_product_name" \
    INFOPLIST_KEY_CFBundleDisplayName="$review_product_name" \
    CODE_SIGN_IDENTITY="$review_signer" \
    CODE_SIGN_STYLE=Manual \
    DEVELOPMENT_TEAM=

built_app="$review_derived_data/Build/Products/Debug/$review_product_name.app"
codesign --verify --deep --strict "$built_app"
designated_requirement() {
    codesign -d -r- "$1" 2>&1 | sed -n -e 's/^designated => //p' -e 's/^# designated => //p'
}
case "$(designated_requirement "$built_app")" in
    ''|*cdhash*)
        printf '%s\n' 'The review build needs a stable signing requirement.' >&2
        exit 1
        ;;
esac
if [ -d "$review_app" ]; then
    installed_requirement=$(designated_requirement "$review_app")
    case "$installed_requirement" in
        *cdhash*)
            printf '%s\n' 'Switching from ad hoc signing. macOS may ask for access once on this build.'
            ;;
        '')
            printf '%s\n' 'Could not verify the installed review app identity.' >&2
            exit 1
            ;;
        *)
            if ! codesign --verify --strict -R="$installed_requirement" "$built_app" 2>/dev/null; then
                printf '%s\n' 'The new review build does not match the installed signing identity.' >&2
                exit 1
            fi
            ;;
    esac
fi

seed_lab=false
if [ ! -e "$review_sources_file" ]; then
    if [ ! -f "$environment_file" ]; then
        printf 'Missing %s. Configure the local Icinga review lab first.\n' "$environment_file" >&2
        exit 2
    fi
    set -a
    # shellcheck source=/dev/null
    . "$environment_file"
    set +a
    : "${ISSUELIGHT_ICINGA_BASIC_PASSWORD:?missing in .env.local}"
    : "${ISSUELIGHT_ICINGA_PORT:=5665}"
    : "${ISSUELIGHT_ICINGAWEB_PORT:=8080}"
    "$repository_root/scripts/icinga2_lab.sh" start
    seed_lab=true
fi

mkdir -p "$review_app_directory"
review_stage=$(mktemp -d "$review_app_directory/.issuelight-review.XXXXXX")
previous_app="$review_stage/Previous.app"
installed=false
cleanup() {
    if [ "$installed" = false ] && [ -d "$previous_app" ]; then
        if [ -e "$review_app" ]; then mv "$review_app" "$review_stage/Failed.app"; fi
        mv "$previous_app" "$review_app"
        open -a "$review_app" || true
    fi
    rm -r "$review_stage"
}
trap cleanup EXIT
ditto "$built_app" "$review_stage/$review_product_name.app"
codesign --verify --deep --strict "$review_stage/$review_product_name.app"

review_pids() {
    ps -axo pid=,comm= | awk -v executable="$review_app/Contents/MacOS/$review_product_name" '
        { pid = $1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, ""); if ($0 == executable) print pid }
    '
}
for pid in $(review_pids); do
    kill "$pid" 2>/dev/null || true
done
attempt=0
while [ -n "$(review_pids)" ]; do
    if [ "$attempt" -ge 10 ]; then
        printf '%s\n' 'The installed review app did not quit.' >&2
        exit 1
    fi
    sleep 1
    attempt=$((attempt + 1))
done
if [ -d "$review_app" ]; then mv "$review_app" "$previous_app"; fi
mv "$review_stage/$review_product_name.app" "$review_app"

if [ "$seed_lab" = true ]; then
    xcrun swiftc -parse-as-library "$repository_root/scripts/seed_review_source.swift" -o "$review_seed_binary"
    printf '%s\n' "$ISSUELIGHT_ICINGA_BASIC_PASSWORD" | \
        "$review_app/Contents/MacOS/$review_product_name" \
            --seed-review-password "https://localhost:$ISSUELIGHT_ICINGA_PORT"
    "$review_seed_binary" "$review_sources_file" "$ISSUELIGHT_ICINGA_PORT" "$ISSUELIGHT_ICINGAWEB_PORT"
fi

open -a "$review_app"
installed=true

printf 'Review app opened: %s\n' "$review_app"
