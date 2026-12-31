#!/usr/bin/env bash
# Preview 3 with existing Renegade signing identity and Google TV OAuth.
# Private local build only: no GitHub upload and no service containers stopped.
set -Eeuo pipefail
umask 077
ROOT=/mnt/nvme/renegade-android-build
IMAGE=eclipse-temurin:17-jdk-jammy
VERSION=1.0.0-renegade-preview.3-drive.1
VERSION_CODE=108802
RELEASE=https://github.com/Fudmonk95/Renegade-Media/releases/download/preview3-test-1-1
SOURCE_NAME=Renegade-Media-Preview3-test-source.zip
ARCHIVE_ROOT=Renegade-Media-Android-1.0-Preview3-Test
fail(){ echo "[FAIL] $*" >&2; exit 1; }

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
STAMP="$(date +%Y%m%d-%H%M%S)-$$"
LOG="$ROOT/logs/preview3-drive-$STAMP.log"
touch "$LOG"; chmod 600 "$LOG"
exec > >(tee -a "$LOG") 2>&1
trap 'rc=$?; if ((rc)); then echo "[FAIL] Build stopped. See $LOG. Previous APKs and services untouched."; fi' EXIT
echo "========== RENEGADE MEDIA PREVIEW 3 — GOOGLE DRIVE =========="
SDK="$ROOT/cache/android-sdk"
[[ -d "$SDK/platforms/android-36" && -d "$SDK/ndk/29.0.14206865" ]] || fail "Previous SDK/NDK missing."
[[ -x "$SDK/cmake/3.22.1/bin/cmake" && -x "$SDK/build-tools/36.0.0/apksigner" ]] || fail "Previous CMake/build tools missing."
[[ -x "$ROOT/cache/toolchains/go/bin/go" && -d "$ROOT/cache/gradle" ]] || fail "Previous Go/Gradle cache missing."
[[ -s "$ROOT/private/renegade-release.p12" && -s "$ROOT/private/renegade-release.password" ]] || fail "Original private signing files missing. Do not generate another key."
[[ -s "$ROOT/private/google-drive-oauth.properties" ]] || fail "Existing Google OAuth file missing: $ROOT/private/google-drive-oauth.properties"
[[ -s "$ROOT/output/Renegade-Media-1.0-Preview-FireTV-universal.apk" ]] || fail "Original signed Preview 1 APK missing; cannot verify signing identity."
# Validate without showing credentials.
python3 - "$ROOT/private/google-drive-oauth.properties" <<'PY'
import re,sys
from pathlib import Path
p={}
for l in Path(sys.argv[1]).read_text().splitlines():
    if '=' in l and not l.lstrip().startswith('#'):
        k,v=l.split('=',1)
        if k.strip() in p: raise SystemExit('[FAIL] Duplicate OAuth property')
        p[k.strip()]=v.strip()
if not re.fullmatch(r'[A-Za-z0-9._-]+\.apps\.googleusercontent\.com',p.get('GOOGLE_DRIVE_CLIENT_ID','')) or not re.fullmatch(r'[A-Za-z0-9_-]+',p.get('GOOGLE_DRIVE_CLIENT_SECRET','')):
    raise SystemExit('[FAIL] Google OAuth properties absent or malformed. No values displayed.')
print('[PASS] Existing Google TV OAuth configuration is present.')
PY
avail=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)
if (( avail >= 16*1024*1024 )); then LIMIT=14; HEAP=10
elif (( avail >= 14*1024*1024 )); then LIMIT=12; HEAP=8
elif (( avail >= 13*1024*1024 )); then LIMIT=11; HEAP=8
else free -h; fail "Less than 13 GiB available. Temporarily stop nonessential workloads manually and retry. No services were stopped."; fi
free -h
echo "[PASS] Build memory limit ${LIMIT}GiB; Gradle heap ${HEAP}GiB."
# Allow enough room for new native source, Gradle and all output archives.
free_bytes=$(df -PB1 "$ROOT" | awk 'NR==2{print $4}')
[[ "$free_bytes" =~ ^[0-9]+$ ]] && (( free_bytes >= 25*1024*1024*1024 )) || fail "At least 25 GiB free storage is required."
WORK="$ROOT/sources/preview3-drive-$STAMP"
OUT="$ROOT/output/preview3-drive-$STAMP"
mkdir -p "$WORK" "$OUT"
echo "========== DOWNLOAD THE EXACT PREVIEW 3 SOURCE =========="
curl -fsSL --retry 3 "$RELEASE/$SOURCE_NAME" -o "$WORK/$SOURCE_NAME"
curl -fsSL --retry 3 "$RELEASE/SHA256SUMS" -o "$WORK/SHA256SUMS"
(
  cd "$WORK"
  awk -v f="$SOURCE_NAME" '$2==f || $2=="*"f {print; n++} END{if(n!=1)exit 1}' SHA256SUMS > source.sha256
  sha256sum -c source.sha256
)
# Extract only regular files under the expected root, not links. Patch just the
# distinct app label and split setting; leave the working GitHub build intact.
python3 - "$WORK" "$SOURCE_NAME" "$ARCHIVE_ROOT" "$OUT" <<'PY'
import pathlib, stat, sys, zipfile
work=pathlib.Path(sys.argv[1]); ar=sys.argv[3]; dest=work/ar; out=pathlib.Path(sys.argv[4])
with zipfile.ZipFile(work/sys.argv[2]) as z:
    for m in z.infolist():
        path=pathlib.PurePosixPath(m.filename)
        if not path.parts or path.parts[0]!=ar or path.is_absolute() or '..' in path.parts or '\\' in m.filename or stat.S_ISLNK(m.external_attr>>16):
            raise SystemExit('[FAIL] Unexpected ZIP entry')
        if m.is_dir(): continue
        target=work.joinpath(*path.parts); target.parent.mkdir(parents=True,exist_ok=True)
        target.write_bytes(z.read(m)); target.chmod((m.external_attr>>16)&0o777 or 0o644)
gradle=dest/'app/build.gradle.kts'
s=gradle.read_text()
old='isUniversalApk = (findProperty("livetvTestBuild") as String?)?.toBoolean() != true'
if s.count(old)!=1 or 'com.renegademedia.tv.test' not in s: raise SystemExit('[FAIL] Unexpected Preview 3 Gradle source')
gradle.write_text(s.replace(old,'isUniversalApk = false'))
labels=list((dest/'app/src/full/res').glob('values*/livetv_app_name.xml'))
if not labels: raise SystemExit('[FAIL] Missing launcher labels')
for f in labels:
    t=f.read_text()
    if 'Renegade Media Test' not in t: raise SystemExit('[FAIL] Unexpected launcher label')
    f.write_text(t.replace('Renegade Media Test','Renegade Media'))
for required in ['RENEGADE-PREVIEW3.md','app/src/main/java/com/nuvio/tv/livetv/model/RenegadeGuideCategories.kt','app/src/main/java/com/nuvio/tv/livetv/crash/VpnPhoneImportServer.java']:
    if not (dest/required).is_file(): raise SystemExit('[FAIL] Missing Preview 3 feature: '+required)
# Package clean corresponding source BEFORE adding local build configuration.
with zipfile.ZipFile(out/'Renegade-Media-Preview3-Drive-source.zip','w',zipfile.ZIP_DEFLATED,strict_timestamps=False) as z:
    for f in sorted(dest.rglob('*')):
        if f.is_file():
            rel=f.relative_to(dest)
            if f.name in {'local.properties','local.dev.properties','keys.properties','google-drive-oauth.properties','renegade-release.password'} or (f.suffix in {'.p12','.jks','.keystore'} and rel.as_posix()!='app/src/test/resources/subtitle-redirect-test.p12'):
                raise SystemExit('[FAIL] Unexpected credential file in source')
            z.write(f,'Renegade-Media-Preview3-Drive/'+rel.as_posix())
with zipfile.ZipFile(out/'Renegade-Media-Preview3-Drive-source.zip') as z:
    if z.testzip() is not None: raise SystemExit('[FAIL] Source ZIP validation failed')
print('[PASS] Preview 3 source and clean corresponding source verified.')
PY
SRC="$WORK/$ARCHIVE_ROOT"
echo "========== BUILD USING THE ORIGINAL SIGNING KEY =========="
docker run --rm -i --cpus=4 --memory="${LIMIT}g" --memory-swap="${LIMIT}g" \
  --mount "type=bind,source=$SRC,target=/project" \
  --mount "type=bind,source=$ROOT/cache,target=/cache" \
  --mount "type=bind,source=$ROOT/private,target=/signing,readonly" \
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
# Never source or print this private file.
export GOOGLE_DRIVE_CLIENT_ID="$(sed -n 's/^GOOGLE_DRIVE_CLIENT_ID=//p' /signing/google-drive-oauth.properties | tr -d '\r')"
export GOOGLE_DRIVE_CLIENT_SECRET="$(sed -n 's/^GOOGLE_DRIVE_CLIENT_SECRET=//p' /signing/google-drive-oauth.properties | tr -d '\r')"
[[ "$GOOGLE_DRIVE_CLIENT_ID" =~ ^[A-Za-z0-9._-]+[.]apps[.]googleusercontent[.]com$ && "$GOOGLE_DRIVE_CLIENT_SECRET" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "[FAIL] OAuth file invalid."; exit 1; }
export NUVIO_RELEASE_STORE_FILE=/signing/renegade-release.p12 NUVIO_RELEASE_KEY_ALIAS=renegade
export NUVIO_RELEASE_STORE_PASSWORD="$(cat /signing/renegade-release.password)"
export NUVIO_RELEASE_KEY_PASSWORD="$NUVIO_RELEASE_STORE_PASSWORD" CI_USE_DEBUG_SIGNING=false
keytool -list -keystore "$NUVIO_RELEASE_STORE_FILE" -storepass:env NUVIO_RELEASE_STORE_PASSWORD -alias renegade >/dev/null
echo "[PASS] Google OAuth and original signing key loaded. Credentials not printed."
cat > local.properties <<EOF
sdk.dir=$ANDROID_HOME
DOVI_NATIVE_ENABLED=true
DOVI_EXTRACTOR_HOOK_READY=true
DOVI_ENABLE_REAL_LINK=true
DOVI_LIBDOVI_PREBUILT_ROOT=DV7/libdovi
EOF
echo "[INFO] Nuvio account backend remains unconfigured; Google Drive is independent."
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
echo "========== CHECK GENERATED DRIVE CONFIGURATION =========="
python3 - <<'PY'
import os,pathlib,re
found=False
for p in pathlib.Path('app/build/generated').rglob('BuildConfig.java'):
    if not {'full','release'}.issubset(p.parts) and 'fullrelease' not in str(p).lower(): continue
    txt=p.read_text()
    if all(re.search(r'\b'+name+r'\s*=\s*"'+re.escape(os.environ[name])+r'"\s*;',txt) for name in ('GOOGLE_DRIVE_CLIENT_ID','GOOGLE_DRIVE_CLIENT_SECRET')):
        found=True; break
if not found: raise SystemExit('[FAIL] Google Drive credentials not verified in generated release configuration.')
print('[PASS] Both Google OAuth credentials compiled into full release configuration (values hidden).')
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
  grep -F "application-label:'Renegade Media'" "/output/$abi-badging.txt"
  grep -Fx "native-code: '$abi'" "/output/$abi-badging.txt"
  unzip -Z1 "$apk" > "/tmp/$abi-contents"
  grep -Fx "lib/$abi/libnuvio-openvpn.so" "/tmp/$abi-contents"
  grep -Fx "lib/$abi/libnuvio-http-vpn.so" "/tmp/$abi-contents"
  case "$abi" in
    armeabi-v7a) name=Renegade-Media-Preview3-Drive-FireTV.apk ;;
    arm64-v8a) name=Renegade-Media-Preview3-Drive-Android64.apk ;;
  esac
  cp "$apk" "/output/$name.pending"
done
echo "========== PACKAGE OPENVPN CORRESPONDING SOURCE =========="
python3 vpn-android/ci/package-openvpn2-sources.py --output /output/openvpn2-corresponding-source.tar.gz
for f in /output/*.apk.pending; do mv "$f" "${f%.pending}"; done
(cd /output; sha256sum *.apk *.zip *.tar.gz > SHA256SUMS; ls -lh *.apk *.zip *.tar.gz)
echo "[PASS] Both APKs verified against original certificate, app identity, ABI and VPN libraries."
BUILD
echo "========== BUILD COMPLETE =========="
echo "Fire TV: $OUT/Renegade-Media-Preview3-Drive-FireTV.apk"
echo "ARM64:   $OUT/Renegade-Media-Preview3-Drive-Android64.apk"
echo "Log: $LOG"
echo "Install regular Renegade Media alongside GitHub Renegade Media Test. Do not uninstall Test."
echo "Google OAuth is embedded in these APKs; keep private unless you intend to distribute your TV OAuth client."
echo "No GitHub assets changed. Runtime Google authorisation and cross-device sync still need testing."
