#!/bin/sh
set -eu

# Flutter 3.41 embeds native-asset frameworks without collecting their dSYMs.
# Generate symbols while the native hook's object files still exist.
if [ "${ACTION:-}" != "install" ] || [ "${PLATFORM_NAME:-}" != "iphoneos" ]; then
  exit 0
fi

case "${FLUTTER_BUILD_DIR:-build}" in
  /*) KIB_NATIVE_BUILD_DIR="${FLUTTER_BUILD_DIR}" ;;
  *) KIB_NATIVE_BUILD_DIR="${FLUTTER_APPLICATION_PATH:?}/${FLUTTER_BUILD_DIR:-build}" ;;
esac

"${FLUTTER_ROOT:?}/bin/dart" "${SRCROOT:?}/../tool/ios_archive_symbols.dart" collect \
  --native-assets "$KIB_NATIVE_BUILD_DIR/native_assets/ios" \
  --app "${TARGET_BUILD_DIR:?}/${WRAPPER_NAME:?}" \
  --symbols-dir "${DWARF_DSYM_FOLDER_PATH:?}"
