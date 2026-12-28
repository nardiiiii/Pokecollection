#!/bin/bash
# Prepara e pubblica una versione installabile da SideInstaller.
#   tools/pubblica.sh prepara  "Novità della versione"   → solo sul Mac: compila, controlla, crea ipa e sorgente
#   tools/pubblica.sh pubblica                           → mette online la versione preparata
# L'app esce senza firma: la firma SideInstaller sul telefono.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="${REPO:-nardiiiii/Pokecollection}"
# Identificativo dell'app pubblica, uguale a quello in project.yml.
PUBLIC_ID=app.pokecollection
WORK="$HOME/Library/Caches/pokecollection-release"
stop() { echo "STOP: $*" >&2; exit 1; }
mkdir -p "$WORK"
JSON="$ROOT/pokecollection.json"; PENDING="$WORK/pending"

controlla() { # cartella: nessun dato personale, in nessun file
  local dir="$1" found=0 p
  local patterns=("/Users/" "privaterelay" "BEGIN PRIVATE KEY")
  # Presi dal Mac al momento, così non restano scritti nel codice.
  for p in "$(git config --global user.email || true)" "$(id -F 2>/dev/null || true)" "$(id -un)"; do
    [ ${#p} -ge 5 ] && patterns+=("$p")
  done
  for p in "${patterns[@]}"; do
    local rc=0; LC_ALL=C grep -railF --exclude-dir=.git -e "$p" "$dir" || rc=$?
    case $rc in 0) echo "  ^ contiene un dato personale"; found=1 ;; 1) ;; *) stop "controllo privacy non eseguito" ;; esac
  done
  if find "$dir" \( -name '*.store*' -o -name '*.sqlite*' -o -name '*.mobileprovision' -o -name '*.p12' \
       -o -name '.cardtrader_token' -o -name 'IMG_*' -o -name '*backup*.json' \) | grep .; then found=1; fi
  [ $found = 0 ] || stop "controllo privacy non superato"
  echo "Controllo privacy superato: $(basename "$dir")"
}

prepara() {
  local notes="${1:?scrivi le novità della versione}" version build app
  rm -rf "$PENDING"
  read -r version build < <(python3 -I - "$JSON" <<'P'
import json, os, sys
v, b = "1.0.0", 1
if os.path.exists(sys.argv[1]):
    a = json.load(open(sys.argv[1]))["apps"][0]["versions"][0]
    v, b = a["version"], int(a["buildVersion"])
x = v.split("."); x[-1] = str(int(x[-1]) + 1)
print(".".join(x), b + 1)
P
)
  echo "Versione $version ($build)"
  rm -rf "$WORK/dd/Build/Products"
  xcodebuild -project "$ROOT"/Pok*.xcodeproj -scheme Pokècollection -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$WORK/dd" \
    PRODUCT_BUNDLE_IDENTIFIER="$PUBLIC_ID" MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= build >"$WORK/build.log" 2>&1 ||
    { grep -E 'error:' "$WORK/build.log" | sort -u | head -20; stop "build fallita: $WORK/build.log"; }
  mkdir -p "$PENDING/ipa/Payload"
  app="$PENDING/ipa/Payload/Pokecollection.app"
  ditto --norsrc --noextattr "$WORK"/dd/Build/Products/Release-iphoneos/Pok*.app "$app"
  strip -S -x "$app/Pokecollection" 2>/dev/null
  [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Info.plist")" = "$version" ] ||
    stop "la versione dentro l'app non è $version"
  controlla "$PENDING/ipa"
  (cd "$PENDING/ipa" && zip -qryX ../Pokecollection.ipa Payload)
  printf '%s' "$version" >"$PENDING/version"
  sips -Z 512 "$ROOT/App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" --out "$PENDING/icon.png" >/dev/null
  python3 -I - "$JSON" "$PENDING" "$REPO" "$version" "$build" "$notes" "$app/Info.plist" <<'P'
import datetime, hashlib, json, os, plistlib, sys
old, out, repo, version, build, notes, plist = sys.argv[1:]
info = plistlib.load(open(plist, "rb"))
ipa = os.path.join(out, "Pokecollection.ipa")
raw = f"https://raw.githubusercontent.com/{repo}/main"
entry = {
    "version": version, "buildVersion": build, "marketingVersion": version,
    "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "localizedDescription": notes,
    "downloadURL": f"https://github.com/{repo}/releases/download/v{version}/Pokecollection.ipa",
    "size": os.path.getsize(ipa), "sha256": hashlib.sha256(open(ipa, "rb").read()).hexdigest(),
    "minOSVersion": info["MinimumOSVersion"],
}
versions = json.load(open(old))["apps"][0]["versions"] if os.path.exists(old) else []
versions = [entry] + versions[:9]
app = {
    "name": "Pokècollection", "bundleIdentifier": info["CFBundleIdentifier"],
    "developerName": repo.split("/")[0], "subtitle": "Il valore della tua collezione Pokémon",
    "localizedDescription": "Tieni traccia delle tue carte e del loro valore. I dati restano sul tuo dispositivo.",
    "category": "utilities", "iconURL": f"{raw}/icon.png", "tintColor": "6C5CE7", "screenshotURLs": [],
    "version": version, "versionDate": entry["date"], "versionDescription": notes,
    "downloadURL": entry["downloadURL"], "size": entry["size"],
    "appPermissions": {"entitlements": [], "privacy": {k: v for k, v in info.items() if k.endswith("UsageDescription")}},
    "versions": versions,
}
src = {
    "name": "Pokècollection", "identifier": "app.pokecollection.source", "apiVersion": "v2",
    "subtitle": "Aggiornamenti di Pokècollection", "iconURL": f"{raw}/icon.png",
    "website": f"https://github.com/{repo}", "sourceURL": f"{raw}/pokecollection.json",
    "apps": [app], "news": [],
}
json.dump(src, open(os.path.join(out, "pokecollection.json"), "w"), ensure_ascii=False, indent=2)
P
  mkdir "$PENDING/web"; cp "$PENDING/pokecollection.json" "$PENDING/icon.png" "$PENDING/web/"
  controlla "$PENDING/web"
  echo "Pronta, non ancora pubblicata: $PENDING"
}

pubblica() {
  [ -f "$PENDING/version" ] || stop "prima esegui: tools/pubblica.sh prepara \"novità\""
  local version; version="$(cat "$PENDING/version")"
  # La release deve corrispondere al codice già online.
  git -C "$ROOT" fetch -q origin main
  [ "$(git -C "$ROOT" branch --show-current)" = main ] || stop "non sei sul ramo main"
  [ -z "$(git -C "$ROOT" status --porcelain)" ] || stop "ci sono modifiche senza commit"
  [ "$(git -C "$ROOT" rev-parse HEAD)" = "$(git -C "$ROOT" rev-parse origin/main)" ] || stop "il ramo main non coincide con GitHub"
  controlla "$PENDING/ipa"; controlla "$PENDING/web"
  # Prima l'app, poi la sorgente: così la sorgente non punta mai a un file che non c'è.
  gh release create "v$version" "$PENDING/Pokecollection.ipa" --repo "$REPO" --title "$version" \
    --notes "$(python3 -I -c 'import json,sys;print(json.load(open(sys.argv[1]))["apps"][0]["versionDescription"])' "$PENDING/pokecollection.json")"
  cp "$PENDING/web/"* "$ROOT/"
  git -C "$ROOT" add pokecollection.json icon.png
  git -C "$ROOT" commit -qm "Versione $version"
  git -C "$ROOT" push -q origin main
  rm -rf "$PENDING"
  echo "Pubblicata la $version"
}
case "${1:-}" in prepara) prepara "${2:-}" ;; pubblica) pubblica ;; *) stop "uso: prepara \"novità\" | pubblica" ;; esac
