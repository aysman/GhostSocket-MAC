#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_YML="${PROJECT_DIR}/project.yml"
BUILD_DIR="${PROJECT_DIR}/build"
DIST_DIR="${PROJECT_DIR}/dist"
REPO_RELEASES="aysman/GhostSocket-MAC"
APPCAST_URL="https://raw.githubusercontent.com/${REPO_RELEASES}/main/appcast.xml"

DMG_STAGE=""
PUBLIC_STAGE=""
cleanup_temp() {
  [[ -n "${DMG_STAGE:-}" && -d "${DMG_STAGE}" ]] && rm -rf "${DMG_STAGE}" || true
  [[ -n "${PUBLIC_STAGE:-}" && -d "${PUBLIC_STAGE}" ]] && rm -rf "${PUBLIC_STAGE}" || true
}
trap cleanup_temp EXIT

FORCE_DIRTY="${FORCE_DIRTY:-0}"
NEW_VER_ARG=""
NEW_BUILD_ARG=""

for arg in "$@"; do
  case "$arg" in
    --force|-f)
      FORCE_DIRTY=1
      ;;
    *)
      if [[ -z "$NEW_VER_ARG" ]]; then
        NEW_VER_ARG="$arg"
      elif [[ -z "$NEW_BUILD_ARG" ]]; then
        NEW_BUILD_ARG="$arg"
      else
        echo "BŁĄD: Nieznany lub nadmiarowy argument: $arg"
        exit 1
      fi
      ;;
  esac
done

cd "$PROJECT_DIR"

# 0a. Ostrzeżenie / blokada przy niezatwierdzonych zmianach w repozytorium
if [[ -n "$(git status --porcelain 2>/dev/null)" ]]; then
  echo "UWAGA: W repozytorium ${PROJECT_DIR} są niezatwierdzone zmiany:"
  git status -s
  if [[ "$FORCE_DIRTY" != "1" ]]; then
    echo "BŁĄD: Przerwano wydanie z powodu niezatwierdzonych zmian. Użyj --force (lub FORCE_DIRTY=1), aby wymusić start."
    exit 1
  fi
  echo "==> Kontynuuję mimo niezatwierdzonych zmian (--force / FORCE_DIRTY=1)."
fi

# 0b. Pobranie najwyższego sparkle:version oraz shortVersionString z appcast.xml (lub nowego repo)
APPCAST_XML=$(curl -fsSL "$APPCAST_URL" 2>/dev/null || true)
if [[ -n "$APPCAST_XML" ]]; then
  APPCAST_BUILD=$(printf '%s\n' "$APPCAST_XML" \
    | sed -n 's/.*<sparkle:version[^>]*>[[:space:]]*\([0-9][0-9]*\)[[:space:]]*<\/sparkle:version>.*/\1/p' \
    | awk 'BEGIN { max=0 } { if ($1+0 > max) max=$1+0 } END { print max }')
  APPCAST_BUILD="${APPCAST_BUILD:-0}"
else
  echo "==> Brak istniejącego appcast.xml w ${REPO_RELEASES} (inicjalizacja nowego repozytorium)."
  APPCAST_BUILD=0
fi

APPCAST_VERSIONS=$(printf '%s\n' "$APPCAST_XML" \
  | sed -n 's/.*<sparkle:shortVersionString[^>]*>[[:space:]]*\([^<[:space:]]*\)[[:space:]]*<\/sparkle:shortVersionString>.*/\1/p')

GH_TAGS=""
if command -v gh >/dev/null 2>&1; then
  GH_TAGS=$(gh release list --repo "$REPO_RELEASES" --limit 50 --json tagName -q '.[].tagName' 2>/dev/null | sed 's/^v//' || true)
fi

CURRENT_VER=$(awk '/MARKETING_VERSION:/ {gsub(/"/, "", $2); print $2; exit}' "$PROJECT_YML")
CURRENT_BUILD=$(awk '/CURRENT_PROJECT_VERSION:/ {gsub(/"/, "", $2); if ($2+0 > max) max=$2+0} END {print max}' "$PROJECT_YML")

HIGHEST_VER=$(printf '%s\n%s\n%s\n' "$CURRENT_VER" "$APPCAST_VERSIONS" "$GH_TAGS" \
  | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' \
  | sort -t. -k1,1n -k2,2n -k3,3n \
  | tail -n 1)

if [[ -z "$HIGHEST_VER" ]]; then
  HIGHEST_VER="$CURRENT_VER"
fi

IS_HIGHEST_TAKEN=0
if printf '%s\n%s\n' "$APPCAST_VERSIONS" "$GH_TAGS" | grep -Fxq "$HIGHEST_VER"; then
  IS_HIGHEST_TAKEN=1
fi

SUGGESTED_VER="$CURRENT_VER"

echo "==> Najnowszy sparkle:version w appcast.xml: ${APPCAST_BUILD}"
echo "==> Najwyższa opublikowana wersja na GitHubie/appcast: ${HIGHEST_VER}"

# 1. Wybór wersji (argument CLI albo interaktywna propozycja)
if [[ -n "$NEW_VER_ARG" ]]; then
  NEW_VER="$NEW_VER_ARG"
else
  read -r -p "Podaj numer wersji (Enter = ${SUGGESTED_VER}): " INPUT_VER
  NEW_VER="${INPUT_VER:-$SUGGESTED_VER}"
fi

if ! [[ "$NEW_VER" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
  echo "BŁĄD: Nieprawidłowy format numeru wersji '${NEW_VER}' (oczekiwano np. 2.0.5)."
  exit 1
fi

if [[ -n "$NEW_BUILD_ARG" ]]; then
  NEW_BUILD="$NEW_BUILD_ARG"
elif [[ "$NEW_VER" != "$CURRENT_VER" ]]; then
  BASE_BUILD=$(( CURRENT_BUILD > APPCAST_BUILD ? CURRENT_BUILD : APPCAST_BUILD ))
  NEW_BUILD=$(( BASE_BUILD + 1 ))
else
  NEW_BUILD="$CURRENT_BUILD"
fi

if ! [[ "$NEW_BUILD" =~ ^[0-9]+$ ]]; then
  echo "BŁĄD: Nieprawidłowy docelowy numer buildu (${NEW_BUILD})."
  exit 1
fi

echo "==> Wersja: ${NEW_VER} (build ${NEW_BUILD}) [poprzednio w project.yml: ${CURRENT_VER} (${CURRENT_BUILD}), appcast: ${APPCAST_BUILD}]"

# 2. Aktualizacja wszystkich wystąpień w project.yml
sed -i '' -E "s/(MARKETING_VERSION:[[:space:]]*)\"?[^\"[:space:]]+\"?/\1${NEW_VER}/g" "$PROJECT_YML"
sed -i '' -E "s/(CURRENT_PROJECT_VERSION:[[:space:]]*)\"?[0-9]+\"?/\1${NEW_BUILD}/g" "$PROJECT_YML"

# 3. Generowanie projektu Xcode i kompilacja Release (ad-hoc sign)
echo "==> Generowanie projektu przez XcodeGen..."
xcodegen generate

echo "==> Kompilacja GhostSocket (Release)..."
rm -rf "$BUILD_DIR"
xcodebuild \
  -project GhostSocket.xcodeproj \
  -scheme GhostSocket \
  -configuration Release \
  -skipPackagePluginValidation \
  -derivedDataPath "$BUILD_DIR" \
  CODE_SIGN_IDENTITY="-" \
  clean build

APP_PATH="${BUILD_DIR}/Build/Products/Release/GhostSocket.app"
FRAMEWORKS_DIR="${APP_PATH}/Contents/Frameworks"
MAIN_BIN="${APP_PATH}/Contents/MacOS/GhostSocket"

if [[ ! -d "$APP_PATH" ]]; then
  echo "BŁĄD: Nie znaleziono zbudowanej aplikacji w ${APP_PATH}"
  exit 1
fi

# 4. Osadzanie bibliotek Homebrew (FreeRDP, OpenSSL, FFmpeg itp.) przez dylibbundler
echo "==> Osadzanie bibliotek dylib przez dylibbundler..."
mkdir -p "$FRAMEWORKS_DIR"
dylibbundler \
  -od -b \
  -x "$MAIN_BIN" \
  -d "$FRAMEWORKS_DIR" \
  -p "@rpath/" \
  -s /opt/homebrew/opt/freerdp/lib \
  -s /opt/homebrew/opt/openssl@3/lib \
  -s /opt/homebrew/lib

# Dodatkowe osadzenie modułu OpenSSL legacy.dylib (NTLM / MD4 dla RDP)
OSSL_LEGACY="/opt/homebrew/opt/openssl@3/lib/ossl-modules/legacy.dylib"
if [[ -f "$OSSL_LEGACY" ]]; then
  echo "==> Osadzanie modułu OpenSSL legacy.dylib..."
  cp -f "$OSSL_LEGACY" "${FRAMEWORKS_DIR}/legacy.dylib"
  chmod 644 "${FRAMEWORKS_DIR}/legacy.dylib"
  install_name_tool -id "@rpath/legacy.dylib" "${FRAMEWORKS_DIR}/legacy.dylib"
  OLD_CRYPTO=$(otool -L "${FRAMEWORKS_DIR}/legacy.dylib" | awk '/libcrypto\.3\.dylib/ {print $1; exit}')
  if [[ -n "$OLD_CRYPTO" && "$OLD_CRYPTO" != "@rpath/libcrypto.3.dylib" ]]; then
    install_name_tool -change "$OLD_CRYPTO" "@rpath/libcrypto.3.dylib" "${FRAMEWORKS_DIR}/legacy.dylib"
  fi
fi

# Czyszczenie duplikatów LC_RPATH (macOS dyld odrzuca zduplikowane wpisy przy starcie)
while otool -l "$MAIN_BIN" | grep -A2 LC_RPATH | grep -q "path @rpath/"; do
  install_name_tool -delete_rpath "@rpath/" "$MAIN_BIN"
done
while otool -l "$MAIN_BIN" | grep -A2 LC_RPATH | grep -q "path @executable_path/../Frameworks"; do
  install_name_tool -delete_rpath "@executable_path/../Frameworks" "$MAIN_BIN"
done
install_name_tool -add_rpath "@executable_path/../Frameworks" "$MAIN_BIN"

# 4b. Osadzenie Sparkle.framework z artefaktów SPM (macos-arm64) lub katalogu produktów
SPARKLE_SRC=$(find "${BUILD_DIR}/SourcePackages/artifacts" -path "*/macos-arm64*/Sparkle.framework" -type d 2>/dev/null | head -n 1)
if [[ -z "$SPARKLE_SRC" ]]; then
  SPARKLE_SRC=$(find "${BUILD_DIR}" -name "Sparkle.framework" -type d | head -n 1)
fi
if [[ -z "$SPARKLE_SRC" || ! -d "$SPARKLE_SRC" ]]; then
  echo "BŁĄD: Nie znaleziono Sparkle.framework w ${BUILD_DIR}"
  exit 1
fi
echo "==> Osadzanie Sparkle.framework..."
rm -rf "${FRAMEWORKS_DIR}/Sparkle.framework"
ditto "$SPARKLE_SRC" "${FRAMEWORKS_DIR}/Sparkle.framework"

# 5. Podpisywanie ad-hoc od środka na zewnątrz (spójny Team ID dla Hardened Runtime)
echo "==> Podpisywanie bibliotek, frameworków, rozszerzeń i aplikacji..."
find "$FRAMEWORKS_DIR" -maxdepth 1 -type f -name "*.dylib" -exec codesign --force --sign "-" {} +

if [[ -d "${FRAMEWORKS_DIR}/Sparkle.framework" ]]; then
  find "${FRAMEWORKS_DIR}/Sparkle.framework" -type f \( -perm +111 -o -name "*.dylib" \) \
    -exec codesign --force --sign "-" {} +
  codesign --force --sign "-" "${FRAMEWORKS_DIR}/Sparkle.framework"
fi

if [[ -d "${APP_PATH}/Contents/PlugIns" ]]; then
  find "${APP_PATH}/Contents/PlugIns" -maxdepth 1 -name "*.appex" -exec codesign --force --sign "-" --preserve-metadata=entitlements {} +
fi

codesign --force --sign "-" --preserve-metadata=entitlements "$APP_PATH"

echo "==> Weryfikacja podpisu i zależności binarki:"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
if otool -L "$MAIN_BIN" | grep -q "/opt/homebrew"; then
  echo "BŁĄD: Główna binarka nadal wskazuje na /opt/homebrew!"
  otool -L "$MAIN_BIN" | grep "/opt/homebrew"
  exit 1
fi

# 6. Weryfikacja Info.plist przed pakowaniem
BUILT_VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${APP_PATH}/Contents/Info.plist")
BUILT_BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "${APP_PATH}/Contents/Info.plist")
XPC_INSTALLER=$(/usr/libexec/PlistBuddy -c "Print :SUEnableInstallerLauncherService" "${APP_PATH}/Contents/Info.plist" 2>/dev/null || echo "BRAK")
XPC_DOWNLOADER=$(/usr/libexec/PlistBuddy -c "Print :SUEnableDownloaderService" "${APP_PATH}/Contents/Info.plist" 2>/dev/null || echo "BRAK")

echo "==> Weryfikacja Info.plist w paczce:"
echo "    CFBundleShortVersionString = ${BUILT_VER}"
echo "    CFBundleVersion            = ${BUILT_BUILD}"
echo "    SUEnableInstallerLauncher  = ${XPC_INSTALLER}"
echo "    SUEnableDownloaderService  = ${XPC_DOWNLOADER}"

if [[ "$BUILT_BUILD" != "$NEW_BUILD" ]]; then
  echo "BŁĄD: CFBundleVersion (${BUILT_BUILD}) nie zgadza się z oczekiwanym (${NEW_BUILD})!"
  exit 1
fi

if [[ "$XPC_INSTALLER" != "false" || "$XPC_DOWNLOADER" != "false" ]]; then
  echo "BŁĄD: Usługi XPC Sparkle nie są wyłączone w Info.plist! Sprawdź project.yml."
  exit 1
fi

# 7. Zatwierdzenie podbitej wersji w głównej gałęzi main oraz tagu v${NEW_VER}
CURRENT_BRANCH=$(git rev-parse --abbrev-ref HEAD)
if [[ -n "$(git status --porcelain project.yml GhostSocket.xcodeproj/project.pbxproj 2>/dev/null)" ]]; then
  echo "==> Zapisywanie wersji ${NEW_VER} (build ${NEW_BUILD}) w repozytorium źródłowym..."
  git add project.yml GhostSocket.xcodeproj/project.pbxproj
  git commit -m "Release ${NEW_VER} (build ${NEW_BUILD})"
fi

echo "==> Synchronizacja i wysyłanie kodu źródłowego do głównej gałęzi main..."
git fetch origin main
if [[ "$CURRENT_BRANCH" != "main" ]]; then
  git checkout main
  git pull --ff-only origin main || true
  git merge --no-edit "$CURRENT_BRANCH"
fi
git tag -f "v${NEW_VER}"
git push origin main
git push -f origin "v${NEW_VER}" 

# 8. Pakowanie ZIP (Sparkle), DMG (instalator) oraz czystego archiwum kodu źródłowego
mkdir -p "$DIST_DIR"
ZIP_NAME="GhostSocket-${NEW_VER}.zip"
ZIP_PATH="${DIST_DIR}/${ZIP_NAME}"
DMG_NAME="GhostSocket-${NEW_VER}.dmg"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"
SRC_NAME="GhostSocket-${NEW_VER}-source.zip"
SRC_PATH="${DIST_DIR}/${SRC_NAME}"

rm -f "$ZIP_PATH" "$DMG_PATH" "$SRC_PATH"

echo "==> Pakowanie ${ZIP_NAME}..."
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"

echo "==> Tworzenie instalatora ${DMG_NAME}..."
diskutil unmount force "/Volumes/GhostSocket ${NEW_VER}" >/dev/null 2>&1 || true
DMG_STAGE=$(mktemp -d)
touch "${DMG_STAGE}/.metadata_never_index"
ditto "$APP_PATH" "${DMG_STAGE}/GhostSocket.app"
ln -s /Applications "${DMG_STAGE}/Applications"
sleep 1
for attempt in 1 2 3; do
  if hdiutil create -volname "GhostSocket ${NEW_VER}" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null; then
    break
  fi
  if [[ "$attempt" -eq 3 ]]; then
    echo "BŁĄD: Nie udało się utworzyć obrazu ${DMG_NAME} po 3 próbach."
    rm -rf "$DMG_STAGE"
    exit 1
  fi
  echo "==> Zasób zajęty przy tworzeniu DMG, ponawiam próbę (${attempt}/3)..."
  sleep 2
done
rm -rf "$DMG_STAGE"

echo "==> Pakowanie aktualnego kodu źródłowego ${SRC_NAME}..."
git archive --format=zip --prefix="GhostSocket-${NEW_VER}/" -o "$SRC_PATH" HEAD

# 9. Podpisywanie EdDSA przez Sparkle sign_update (tylko wykonywalna binarka)
SIGN_UPDATE=$(find "$BUILD_DIR" -path "*/bin/sign_update" ! -path "*old_dsa_scripts*" -type f -perm +111 2>/dev/null | head -n 1)
if [[ -z "$SIGN_UPDATE" ]]; then
  echo "BŁĄD: Nie znaleziono wykonywalnej binarki sign_update w ${BUILD_DIR}"
  exit 1
fi

echo "==> Podpisywanie EdDSA przez Sparkle sign_update..."
SIGNATURE_ATTRS=$("$SIGN_UPDATE" "$ZIP_PATH")
PUB_DATE=$(LC_ALL=C date -u +"%a, %d %b %Y %H:%M:%S +0000")
DOWNLOAD_URL="https://github.com/${REPO_RELEASES}/releases/download/v${NEW_VER}/${ZIP_NAME}"

ITEM_XML=$(cat <<XML
        <item>
            <title>GhostSocket ${NEW_VER}</title>
            <pubDate>${PUB_DATE}</pubDate>
            <sparkle:version>${NEW_BUILD}</sparkle:version>
            <sparkle:shortVersionString>${NEW_VER}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
            <enclosure
                url="${DOWNLOAD_URL}"
                ${SIGNATURE_ATTRS}
                type="application/octet-stream" />
        </item>
XML
)

echo ""
echo "=================================================================="
echo "GOTOWE! Paczki:"
echo "  - Sparkle ZIP: ${ZIP_PATH}"
echo "  - Instalator:  ${DMG_PATH}"
echo "  - Kod źródł.:  ${SRC_PATH}"
echo "=================================================================="
echo ""
echo "$ITEM_XML"
echo ""

if command -v gh >/dev/null 2>&1; then
  read -r -p "Czy opublikować kod, release v${NEW_VER} (ZIP + DMG + źródła) i appcast.xml w ${REPO_RELEASES}? [t/N]: " RESP
  if [[ "$RESP" =~ ^[tTyY]$ ]]; then
    PUBLIC_STAGE="${PROJECT_DIR}/.public-repo-sha256"
    echo "==> Synchronizacja czystego drzewa kodu do publicznego repozytorium SHA-256 (${REPO_RELEASES})..."
    rm -rf "$PUBLIC_STAGE"
    mkdir -p "$PUBLIC_STAGE"
    (
      cd "$PUBLIC_STAGE"
      git init --object-format=sha256 -b main >/dev/null
      git remote add origin "https://github.com/${REPO_RELEASES}.git"
      git fetch origin main >/dev/null 2>&1 && git reset --soft origin/main >/dev/null 2>&1 || true
    )
    git archive HEAD | tar -x -C "$PUBLIC_STAGE"
    (
      cd "$PUBLIC_STAGE"
      git add -A
      git commit --allow-empty -m "Release ${NEW_VER} (build ${NEW_BUILD})" >/dev/null
      git tag -f "v${NEW_VER}"
      git push -f origin main
      git push -f origin "v${NEW_VER}"
    )
    rm -rf "$PUBLIC_STAGE"
    if gh release view "v${NEW_VER}" --repo "$REPO_RELEASES" >/dev/null 2>&1; then
      echo "==> Nadpisywanie istniejących plików w release v${NEW_VER}..."
      gh release upload "v${NEW_VER}" "$ZIP_PATH" "$DMG_PATH" "$SRC_PATH" \
        --repo "$REPO_RELEASES" \
        --clobber
    else
      NOTES_FILE="${PROJECT_DIR}/RELEASE_NOTES.md"
      if [[ -s "$NOTES_FILE" ]]; then
        gh release create "v${NEW_VER}" "$ZIP_PATH" "$DMG_PATH" "$SRC_PATH" \
          --repo "$REPO_RELEASES" \
          --title "GhostSocket ${NEW_VER}" \
          --notes-file "$NOTES_FILE"
      else
        gh release create "v${NEW_VER}" "$ZIP_PATH" "$DMG_PATH" "$SRC_PATH" \
          --repo "$REPO_RELEASES" \
          --title "GhostSocket ${NEW_VER}" \
          --notes "Release ${NEW_VER} (build ${NEW_BUILD})"
      fi
    fi

    echo "==> Aktualizowanie appcast.xml w ${REPO_RELEASES}..."
    NEW_ITEM_XML="$ITEM_XML" REPO_RELEASES="$REPO_RELEASES" NEW_VER="$NEW_VER" NEW_BUILD="$NEW_BUILD" python3 - <<'PY'
import base64, json, os, re, subprocess

repo = os.environ["REPO_RELEASES"]
new_item = os.environ["NEW_ITEM_XML"]
ver = os.environ["NEW_VER"]
build_num = os.environ["NEW_BUILD"]

try:
    api_res = json.loads(subprocess.check_output(["gh", "api", f"repos/{repo}/contents/appcast.xml"], stderr=subprocess.DEVNULL, text=True))
    sha = api_res["sha"]
    xml_text = base64.b64decode(api_res["content"]).decode("utf-8")
except subprocess.CalledProcessError:
    sha = None
    xml_text = """<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
    <channel>
        <title>GhostSocket Changelog</title>
        <link>https://raw.githubusercontent.com/aysman/GhostSocket-MAC/main/appcast.xml</link>
        <description>Most recent changes with links to updates.</description>
        <language>en</language>
    </channel>
</rss>
"""

items = re.findall(r"\s*<item>.*?</item>", xml_text, flags=re.DOTALL)
seen_builds = {build_num}
deduped = []
for it in items:
    m = re.search(r"<sparkle:version>(\d+)</sparkle:version>", it)
    b_key = m.group(1) if m else it
    if b_key not in seen_builds:
        seen_builds.add(b_key)
        deduped.append(it)

channel_head = (xml_text.split("<item>")[0] if "<item>" in xml_text else xml_text.split("</channel>")[0]).rstrip()
updated_xml = channel_head + "\n" + new_item + "".join(deduped) + "\n    </channel>\n</rss>\n"

body = {
    "message": f"Release {ver} (build {build_num})",
    "content": base64.b64encode(updated_xml.encode("utf-8")).decode("ascii"),
}
if sha:
    body["sha"] = sha
payload = json.dumps(body)
subprocess.run(["gh", "api", "-X", "PUT", f"repos/{repo}/contents/appcast.xml", "--input", "-"], input=payload, text=True, check=True)
PY
    echo "==> Wydanie v${NEW_VER} oraz appcast.xml zostały opublikowane!"
  fi
fi

# --- Aktualizacja Homebrew Tap (jeśli katalog ../homebrew-tap istnieje) ---
TAP_CASK="$(cd .. && pwd)/homebrew-tap/Casks/ghostsocket.rb"
if [[ -f "$TAP_CASK" && -f "$DMG_PATH" ]]; then
  DMG_SHA=$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')
  python3 - "$TAP_CASK" "$NEW_VER" "$DMG_SHA" <<'PYEOF'
import sys, re, pathlib
cask_path, ver, sha = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
c = cask_path.read_text(encoding="utf-8")
c = re.sub(r'version "[^"]+"', f'version "{ver}"', c, count=1)
c = re.sub(r'sha256 "[^"]+"', f'sha256 "{sha}"', c, count=1)
cask_path.write_text(c, encoding="utf-8")
PYEOF
  (
    cd "$(dirname "$TAP_CASK")/.."
    if [[ -n "$(git status --porcelain Casks/ghostsocket.rb)" ]]; then
      git add Casks/ghostsocket.rb
      git commit -m "Update ghostsocket cask to ${NEW_VER}"
      git push origin main
      echo "==> Zaktualizowano Homebrew Tap (aysman/homebrew-tap) do wersji ${NEW_VER}."
    fi
  )
fi
