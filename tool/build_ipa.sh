#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
flutter build ipa --release --tree-shake-icons "$@"

# Çökme raporları ancak bu sürümün sembolleri Firebase'e yüklenirse okunur.
# Yükleme başarısız olursa IPA yine hazırdır; yalnızca uyarı verilir.
DSYMS="build/ios/archive/Runner.xcarchive/dSYMs"
if [[ -d "$DSYMS" ]]; then
  ios/Pods/FirebaseCrashlytics/upload-symbols \
    -gsp ios/Runner/GoogleService-Info.plist -p ios \
    "$DSYMS/Runner.app.dSYM" "$DSYMS/App.framework.dSYM" \
    "$DSYMS/Flutter.framework.dSYM" "$DSYMS/ArinWidgetsExtension.appex.dSYM" ||
    echo "UYARI: Crashlytics sembolleri yüklenemedi; çökme kayıtları okunamaz." >&2
fi
