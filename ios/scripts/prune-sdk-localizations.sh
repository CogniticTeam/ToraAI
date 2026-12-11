#!/bin/sh
set -eu

# Google Sign-In ships an independent resource bundle. Keep its Chinese and
# English resources aligned with the app's supported interface languages.
bundle="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/GoogleSignIn_GoogleSignIn.bundle"
[ -d "$bundle" ] || exit 0

for localization in "$bundle"/*.lproj; do
    [ -d "$localization" ] || continue
    case "${localization##*/}" in
        en.lproj|en-*.lproj|en_*.lproj|zh.lproj|zh-*.lproj|zh_*.lproj|Base.lproj) ;;
        *) /bin/rm -rf -- "$localization" ;;
    esac
done
