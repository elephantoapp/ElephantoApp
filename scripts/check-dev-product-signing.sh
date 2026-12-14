#!/bin/sh
# Xcode and the Dev scheduler share the same Debug worker. Keep unsigned QA
# builds out of the ordinary Xcode product tree, even between signed builds.
set -eu
case "${PRODUCT_BUNDLE_IDENTIFIER:-}" in
    com.harishchandu.elephanto.debug|com.harishchandu.elephanto.worker.debug) ;;
    *) exit 0 ;;
esac
case "${CODE_SIGNING_ALLOWED:-YES}:${CODE_SIGN_IDENTITY:-}:${EXPANDED_CODE_SIGN_IDENTITY:--unset-}" in
    NO:*|*:-:*|*:-) ;;
    *) exit 0 ;;
esac
root="${HOME}/Library/Developer/Xcode/DerivedData"
# Xcode creates TARGET_BUILD_DIR before executing build phases. Resolve aliases
# so a symlink cannot accidentally send QA output back to the active product.
products=$(cd "${TARGET_BUILD_DIR:?}" && pwd -P)
[ -d "$root" ] || exit 0
root=$(cd "$root" && pwd -P)
case "$products/" in
    "$root/"*)
        echo "error: Unsigned builds cannot replace the signed Dev Elephanto products in Xcode DerivedData. Use Apple Development signing here, or set -derivedDataPath to a separate QA directory outside Xcode DerivedData." >&2
        exit 1 ;;
esac
