#!/usr/bin/env bash
# Preview 3 with original Nuvio account configuration; reuse the successful local build.
# Public-release build without Google OAuth; no service containers stopped unless --pause-media is explicitly supplied.
set -Eeuo pipefail
umask 077
ROOT=/mnt/nvme/renegade-android-build
IMAGE=eclipse-temurin:17-jdk-jammy
VERSION=1.0.0
VERSION_CODE=108805
PREVIOUS=preview3-drive-20261231-192843-567417
ARCHIVE_ROOT=Renegade-Media-Android-1.0-Preview3-Test
fail(){ echo "[FAIL] $*" >&2; exit 1; }

PAUSE_MEDIA=false
case "${1:-}" in
  "") ;;
  --pause-media) PAUSE_MEDIA=true ;;
  *) fail "Usage: $0 [--pause-media]" ;;
esac
(( $# <= 1 )) || fail "Too many arguments."
mountpoint -q /mnt/nvme || fail "NVMe not mounted."
[[ $(uname -m) == x86_64 ]] || fail "x86_64 host required."
for cmd in docker flock curl sha256sum python3 realpath; do
  command -v "$cmd" >/dev/null || fail "Missing command: $cmd"
done
docker info >/dev/null || fail "Docker is unavailable."
[[ -d "$ROOT/cache" && -d "$ROOT/private" ]] || fail "Previous build directory not found."
mkdir -p "$ROOT/logs" "$ROOT/output" "$ROOT/sources"
exec 9>"$ROOT/build.lock"
flock -n 9 || fail "Another Renegade build is running."
[[ -z "$(docker ps -q --filter ancestor=$IMAGE)" ]] || fail "Another Android builder is still running."
STAMP="$(date +%Y%m%d-%H%M%S)-$$"
LOG="$ROOT/logs/renegade-media-iptv-$STAMP.log"
touch "$LOG"; chmod 600 "$LOG"
exec > >(tee -a "$LOG") 2>&1
paused=()
LABELS_PATCHED=false
restore() {
  rc=$?
  trap - EXIT
  if $LABELS_PATCHED; then
    # Restore just the verified original launcher resources so older build scripts
    # can still reuse their original working source.
    python3 - "$PREV/Renegade-Media-Preview3-Drive-source.zip" "$SRC" <<'PY' || rc=1
import pathlib,sys,zipfile
source=pathlib.Path(sys.argv[2])
with zipfile.ZipFile(sys.argv[1]) as z:
    for entry in z.infolist():
        p=pathlib.PurePosixPath(entry.filename)
        if not entry.is_dir() and p.parts[1:5]==('app','src','full','res') and len(p.parts)==7 and p.parts[5].startswith('values') and p.parts[6]=='livetv_app_name.xml':
            f=source.joinpath(*p.parts[1:])
            f.write_bytes(z.read(entry))
print('[PASS] Original working-source launcher resources restored; published source retains IPTV name.')
PY
  fi
  if (( ${#paused[@]} )); then
    echo "========== RESTORING PREVIOUSLY RUNNING MEDIA SERVICES =========="
    for container in "${paused[@]}"; do
      docker start "$container" || { echo "[WARN] Failed to restart $container; start it manually."; rc=1; }
    done
  fi
  if ((rc)); then echo "[FAIL] Build stopped. See $LOG. Previous APKs untouched."; fi
  exit "$rc"
}
trap restore EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
echo "========== RENEGADE MEDIA IPTV — PUBLIC NUVIO ACCOUNT =========="
SDK="$ROOT/cache/android-sdk"
[[ -d "$SDK/platforms/android-36" && -d "$SDK/ndk/29.0.14206865" ]] || fail "Previous SDK/NDK missing."
[[ -x "$SDK/cmake/3.22.1/bin/cmake" && -x "$SDK/build-tools/36.0.0/apksigner" ]] || fail "Previous CMake/build tools missing."
[[ -x "$ROOT/cache/toolchains/go/bin/go" && -d "$ROOT/cache/gradle" ]] || fail "Previous Go/Gradle cache missing."
[[ -s "$ROOT/private/renegade-release.p12" && -s "$ROOT/private/renegade-release.password" ]] || fail "Original private signing files missing. Do not generate another key."
[[ -s "$ROOT/output/Renegade-Media-1.0-Preview-FireTV-universal.apk" ]] || fail "Original signed Preview 1 APK missing; cannot verify signing identity."
# Reuse the completed source and native/Gradle build from the successful Drive APK.
# Verify original artifacts and every corresponding-source file before modifying
# local build configuration. No prior APK or corresponding source is overwritten.
PREV="$ROOT/output/$PREVIOUS"
SRC="$ROOT/sources/$PREVIOUS/$ARCHIVE_ROOT"
OUT="$ROOT/output/renegade-media-iptv-$STAMP"
[[ -d "$SRC" && -f "$SRC/app/build.gradle.kts" && -x "$SRC/gradlew" ]] || fail "Successful previous build directory missing; restore it first."
[[ -s "$PREV/SHA256SUMS" && -s "$PREV/Renegade-Media-Preview3-Drive-source.zip" ]] || fail "Previous source/checksum archive missing."
(cd "$PREV"; sha256sum -c SHA256SUMS)
python3 - "$PREV/Renegade-Media-Preview3-Drive-source.zip" "$SRC" <<'PY'
import sys, pathlib, zipfile, hashlib, re
source=pathlib.Path(sys.argv[2])
with zipfile.ZipFile(sys.argv[1]) as z:
    for entry in z.infolist():
        if entry.is_dir(): continue
        p=pathlib.PurePosixPath(entry.filename)
        if p.is_absolute() or '..' in p.parts or p.parts[0]!='Renegade-Media-Preview3-Drive':
            raise SystemExit('[FAIL] Unexpected corresponding source entry')
        f=source.joinpath(*p.parts[1:])
        original=z.read(entry)
        allowed=[original]
        # Permit only the exact known branding edit from an interrupted IPTV build.
        if p.parts[1:5]==('app','src','full','res') and len(p.parts)==7 and p.parts[5].startswith('values') and p.parts[6]=='livetv_app_name.xml':
            allowed.append(re.sub(rb'(>\s*)Renegade Media(?: Test)?(\s*</string>)',rb'\g<1>Renegade Media IPTV\g<2>',original))
        if not f.is_file() or f.is_symlink() or f.read_bytes() not in allowed:
            raise SystemExit('[FAIL] Working source differs from verified Preview 3: '+str(p))
print('[PASS] Previous Preview 3 source matches verified corresponding-source archive.')
PY
free_bytes=$(df -PB1 "$ROOT" | awk 'NR==2{print $4}')
[[ "$free_bytes" =~ ^[0-9]+$ ]] && (( free_bytes >= 10*1024*1024*1024 )) || fail "At least 10 GiB free storage required."
echo "========== CHECK OFFICIAL NUVIO AUTH SERVICE =========="
# No personal sign-in, account data or write requests are made here.
status=$(curl --silent --show-error --max-time 25 --output /dev/null --write-out '%{http_code}' \
  -H 'apikey: sb_publishable_1Clq8rlTVACkdcZuqr6_AD__xUUC_EN' \
  'https://api.nuvio.tv/auth/v1/settings') || fail "Cannot reach Nuvio authentication service from Unraid."
case "$status" in
  200) echo "[PASS] Official auth settings endpoint reachable using public client key." ;;
  401|403) fail "Nuvio rejected public client access (HTTP $status). Check current official configuration before building." ;;
  *) echo "[WARN] Auth settings returned HTTP $status; QR/device login still needs a real-device test." ;;
esac
avail=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)
if (( avail < 13*1024*1024 )) && $PAUSE_MEDIA; then
  echo "========== TEMPORARILY PAUSE MEDIA SERVICES =========="
  for container in rex Plex-Media-Server prowlarr radarr sonarr Seerr; do
    if [[ "$(docker inspect --format '{{.State.Running}}' "$container" 2>/dev/null || true)" == true ]]; then
      paused+=("$container")
      docker stop "$container"
    fi
  done
  sleep 5
  avail=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)
fi
if (( avail >= 16*1024*1024 )); then LIMIT=14; HEAP=10
elif (( avail >= 14*1024*1024 )); then LIMIT=12; HEAP=8
elif (( avail >= 13*1024*1024 )); then LIMIT=11; HEAP=8
else free -h; fail "Less than 13 GiB available. Temporarily stop nonessential workloads manually and retry. Any services paused by this script will be restarted."; fi
free -h
echo "[PASS] Build memory limit ${LIMIT}GiB; Gradle heap ${HEAP}GiB."
mkdir -p "$OUT"
echo "========== APPLY RENEGADE MEDIA IPTV BRANDING =========="
LABELS_PATCHED=true
python3 - "$PREV/Renegade-Media-Preview3-Drive-source.zip" "$SRC" "$OUT/Renegade-Media-IPTV-source.zip" <<'PY'
import copy,pathlib,re,sys,zipfile
source=pathlib.Path(sys.argv[2])
count=0
with zipfile.ZipFile(sys.argv[1]) as old, zipfile.ZipFile(sys.argv[3],'w',zipfile.ZIP_DEFLATED,strict_timestamps=False) as new:
    for entry in old.infolist():
        p=pathlib.PurePosixPath(entry.filename)
        if p.is_absolute() or '..' in p.parts or p.parts[0]!='Renegade-Media-Preview3-Drive':
            raise SystemExit('[FAIL] Unexpected corresponding source entry')
        if entry.is_dir(): continue
        data=old.read(entry)
        if p.parts[1:5]==('app','src','full','res') and len(p.parts)==7 and p.parts[5].startswith('values') and p.parts[6]=='livetv_app_name.xml':
            data,n=re.subn(rb'(>\s*)Renegade Media(?: Test)?(\s*</string>)',rb'\g<1>Renegade Media IPTV\g<2>',data)
            if n<1: raise SystemExit('[FAIL] Expected app label missing: '+str(p))
            source.joinpath(*p.parts[1:]).write_bytes(data)
            count+=1
        target=copy.copy(entry)
        target.filename='Renegade-Media-IPTV/'+ '/'.join(p.parts[1:])
        new.writestr(target,data)
if count<1: raise SystemExit('[FAIL] No launcher resources found')
with zipfile.ZipFile(sys.argv[3]) as z:
    if z.testzip() is not None: raise SystemExit('[FAIL] Updated source ZIP failed integrity check')
print('[PASS] Renegade Media IPTV launcher name set in '+str(count)+' resource files; matching source ZIP created.')
PY
# Only launcher resources, public build configuration and version change.
if [[ -f "$SRC/local.properties" ]]; then
    cp -p "$SRC/local.properties" "$ROOT/private/local.properties.before-account-$STAMP"
fi
echo "[PASS] Using previously compiled Preview 3 source and caches."
echo "========== BUILD USING THE ORIGINAL SIGNING KEY =========="
docker run --rm -i --name renegade-renegade-media-iptv-builder --cpus=4 --memory="${LIMIT}g" --memory-swap="${LIMIT}g" \
  --mount "type=bind,source=$SRC,target=/project" \
  --mount "type=bind,source=$ROOT/cache,target=/cache" \
  --mount "type=bind,source=$ROOT/private/renegade-release.p12,target=/signing/renegade-release.p12,readonly" \
  --mount "type=bind,source=$ROOT/private/renegade-release.password,target=/signing/renegade-release.password,readonly" \
  --mount "type=bind,source=$ROOT/output/Renegade-Media-1.0-Preview-FireTV-universal.apk,target=/original.apk,readonly" \
  --mount "type=bind,source=$OUT,target=/output" \
  -e "RENEGADE_VERSION=$VERSION" -e "RENEGADE_VERSION_CODE=$VERSION_CODE" -e "RENEGADE_HEAP=$HEAP" \
  -w /project "$IMAGE" bash -s <<'BUILD'
set -Eeuo pipefail
umask 077
export DEBIAN_FRONTEND=noninteractive
export ANDROID_HOME=/cache/android-sdk ANDROID_SDK_ROOT=/cache/android-sdk GRADLE_USER_HOME=/cache/gradle
export GOCACHE=/cache/go-build GOMODCACHE=/cache/go-modules GOTOOLCHAIN=go1.27.3
export CMAKE_BUILD_PARALLEL_LEVEL=2 MALLOC_ARENA_MAX=2
export PATH="/cache/toolchains/go/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"
apt-get update -qq
apt-get install -y --no-install-recommends ca-certificates curl git unzip zip python3 make gcc g++ pkg-config perl autoconf automake libtool patch openssl file xz-utils libncurses5 libstdc++6
apt-get clean
java -version
go version
# Explicitly disable optional Google Drive OAuth in both supported config sources.
export GOOGLE_DRIVE_CLIENT_ID=""
export GOOGLE_DRIVE_CLIENT_SECRET=""
export NUVIO_RELEASE_STORE_FILE=/signing/renegade-release.p12 NUVIO_RELEASE_KEY_ALIAS=renegade
export NUVIO_RELEASE_STORE_PASSWORD="$(cat /signing/renegade-release.password)"
export NUVIO_RELEASE_KEY_PASSWORD="$NUVIO_RELEASE_STORE_PASSWORD" CI_USE_DEBUG_SIGNING=false
keytool -list -keystore "$NUVIO_RELEASE_STORE_FILE" -storepass:env NUVIO_RELEASE_STORE_PASSWORD -alias renegade >/dev/null
echo "[PASS] Original signing key loaded; Google OAuth disabled."
cat > local.properties <<EOF
sdk.dir=$ANDROID_HOME
DOVI_NATIVE_ENABLED=true
DOVI_EXTRACTOR_HOOK_READY=true
DOVI_ENABLE_REAL_LINK=true
DOVI_LIBDOVI_PREBUILT_ROOT=DV7/libdovi
# Official public-client configuration documented at https://nuvio.tv/docs/server-api
NUVIO_SUPABASE_URL=https://api.nuvio.tv
NUVIO_SUPABASE_ANON_KEY=sb_publishable_1Clq8rlTVACkdcZuqr6_AD__xUUC_EN
SUPABASE_URL=https://api.nuvio.tv
SUPABASE_ANON_KEY=sb_publishable_1Clq8rlTVACkdcZuqr6_AD__xUUC_EN
TV_LOGIN_WEB_BASE_URL=https://nuvio.tv/tv-login
DEVICE_LOGIN_WEB_BASE_URL=https://nuvio.tv/link
GOOGLE_DRIVE_CLIENT_ID=
GOOGLE_DRIVE_CLIENT_SECRET=
EOF
echo "[INFO] Official Nuvio public client configuration installed. No Nuvio account token or password is embedded."
chmod +x gradlew
FLAGS=(--no-daemon --max-workers=1 --console=plain --stacktrace
  "-Dorg.gradle.jvmargs=-Xmx${RENEGADE_HEAP}g -XX:MaxMetaspaceSize=1536m -Dfile.encoding=UTF-8 -XX:+UseG1GC"
  -Pkotlin.compiler.execution.strategy=in-process -Pkotlin.incremental=false
  "-PlivetvVersionName=$RENEGADE_VERSION" "-PlivetvVersionCode=$RENEGADE_VERSION_CODE")
echo "========== RUN TARGETED TESTS =========="
./gradlew "${FLAGS[@]}" :app:testFullReleaseUnitTest \
  --tests 'com.nuvio.tv.livetv.model.UkLineupTest' \
  --tests 'com.nuvio.tv.livetv.ui.ChannelSortingReuseTest' \
  --tests 'com.nuvio.tv.livetv.crash.VpnPhoneImportServerTest' \
  --tests 'com.nuvio.tv.livetv.sync.DriveVpnPrivacyTest' \
  --tests 'com.nuvio.tv.livetv.sync.DriveBackupReadTest'
echo "========== CHECK NUVIO CONFIGURATION AND EMPTY GOOGLE OAUTH =========="
python3 - <<'PY'
import os,pathlib,re
found=False
for p in pathlib.Path('app/build/generated').rglob('BuildConfig.java'):
    if not {'full','release'}.issubset(p.parts) and 'fullrelease' not in str(p).lower(): continue
    txt=p.read_text()
    if all(re.search(r'\b'+name+r'\s*=\s*""\s*;',txt) for name in ('GOOGLE_DRIVE_CLIENT_ID','GOOGLE_DRIVE_CLIENT_SECRET')):
        expected={'SUPABASE_URL':'https://api.nuvio.tv','SUPABASE_ANON_KEY':'sb_publishable_1Clq8rlTVACkdcZuqr6_AD__xUUC_EN','TV_LOGIN_WEB_BASE_URL':'https://nuvio.tv/tv-login','DEVICE_LOGIN_WEB_BASE_URL':'https://nuvio.tv/link'}
        if all(re.search(r'\b'+name+r'\s*=\s*"'+re.escape(value)+r'"\s*;',txt) for name,value in expected.items()):
            found=True; break
if not found: raise SystemExit('[FAIL] Official Nuvio configuration or disabled Google OAuth not verified in generated full release.')
print('[PASS] Official Nuvio endpoint, publishable key and QR URLs compiled into release. Google OAuth fields verified empty.')
PY
echo "========== BUILD ARM32 AND ARM64 APKs =========="
./gradlew "${FLAGS[@]}" :app:assembleFullRelease
tools="$ANDROID_HOME/build-tools/36.0.0"
oldcert="$("$tools/apksigner" verify --print-certs /original.apk | grep -F 'certificate SHA-256 digest:')"
for abi in armeabi-v7a arm64-v8a; do
  mapfile -t candidates < <(find app/build/outputs/apk/full/release -type f -name "*$abi*.apk")
  [[ ${#candidates[@]} == 1 ]] || { echo "[FAIL] Expected one APK for $abi."; exit 1; }
  apk="${candidates[0]}"
  "$tools/apksigner" verify --verbose "$apk"
  cert="$("$tools/apksigner" verify --print-certs "$apk" | grep -F 'certificate SHA-256 digest:')"
  [[ -n "$cert" && "$cert" == "$oldcert" ]] || { echo "[FAIL] Signing key mismatch."; exit 1; }
  "$tools/aapt" dump badging "$apk" > "/output/$abi-badging.txt"
  grep -F "package: name='com.renegademedia.tv' versionCode='$RENEGADE_VERSION_CODE' versionName='$RENEGADE_VERSION'" "/output/$abi-badging.txt"
  grep -Fx "application-label:'Renegade Media IPTV'" "/output/$abi-badging.txt"
  if grep -E "^application-label(-[^:]+)?:.*(Renegade Media Test|Renegade Media')" "/output/$abi-badging.txt"; then
    echo "[FAIL] Old launcher label found."; exit 1
  fi
  grep -Fx "native-code: '$abi'" "/output/$abi-badging.txt"
  unzip -Z1 "$apk" > "/tmp/$abi-contents"
  grep -Fx "lib/$abi/libnuvio-openvpn.so" "/tmp/$abi-contents"
  grep -Fx "lib/$abi/libnuvio-http-vpn.so" "/tmp/$abi-contents"
  case "$abi" in
    armeabi-v7a) name=Renegade-Media-IPTV-FireTV.apk ;;
    arm64-v8a) name=Renegade-Media-IPTV-Android64.apk ;;
  esac
  cp "$apk" "/output/$name.pending"
done
echo "========== PACKAGE OPENVPN CORRESPONDING SOURCE =========="
python3 vpn-android/ci/package-openvpn2-sources.py --output /output/openvpn2-corresponding-source.tar.gz
echo "[PASS] APK signing and ABI verification complete; pending privacy scan on host."
BUILD
echo "========== CHECK PUBLIC ARTIFACTS FOR OLD GOOGLE CREDENTIALS =========="
# Read old values locally if available, never print them or mount them in the builder.
python3 - "$ROOT/private/google-drive-oauth.properties" "$OUT" <<'PY'
import pathlib,re,sys,zipfile
old=pathlib.Path(sys.argv[1]); out=pathlib.Path(sys.argv[2])
values=[]
if old.is_file():
    for line in old.read_text().splitlines():
        key,sep,value=line.partition('=')
        if sep and key.strip() in ('GOOGLE_DRIVE_CLIENT_ID','GOOGLE_DRIVE_CLIENT_SECRET') and value.strip():
            values.append(value.strip())
if len(list(out.glob('*.apk.pending')))!=2:
    raise SystemExit('[FAIL] Expected two pending APKs')
for f in sorted(out.glob('*.apk.pending'))+sorted(out.glob('*.zip')):
    with zipfile.ZipFile(f) as z:
        for n in z.namelist():
            data=z.read(n)
            if any(v.encode() in data or v.encode('utf-16le') in data for v in values):
                raise SystemExit('[FAIL] Previous Google OAuth value detected in '+f.name+'; do not publish')
            if f.name.endswith('.apk.pending') and re.fullmatch(r'classes\d*\.dex',n) and re.search(rb'[A-Za-z0-9_-]+\.apps\.googleusercontent\.com',data):
                raise SystemExit('[FAIL] Google OAuth client ID detected in '+f.name+'; do not publish')
print('[PASS] No previous Google OAuth values detected in APKs and source archive; no Google client ID found in DEX.')
PY
for f in "$OUT"/*.apk.pending; do mv "$f" "${f%.pending}"; done
(cd "$OUT"; sha256sum *.apk *.zip *.tar.gz > SHA256SUMS; sha256sum -c SHA256SUMS; ls -lh *.apk *.zip *.tar.gz)
echo "[PASS] Both APKs verified against original certificate, app identity, ABI and VPN libraries."
echo "========== BUILD COMPLETE =========="
echo "Fire TV: $OUT/Renegade-Media-IPTV-FireTV.apk"
echo "ARM64:   $OUT/Renegade-Media-IPTV-Android64.apk"
echo "Log: $LOG"
echo "Updates regular Renegade Media IPTV signed with your original certificate; the separate Test package is unchanged."
echo "Google OAuth disabled; checked generated config and public APKs. Signing credentials remain private."
echo "No GitHub assets changed. Actual Nuvio account sign-in and upstream IPTV sync still need a real-device test."

