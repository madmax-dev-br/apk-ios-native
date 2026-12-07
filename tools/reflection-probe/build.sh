#!/bin/zsh
# Builds the reflection probe APK (generic types, Proxy, class-loader resources) into build/reflection-probe.apk.
set -euo pipefail
cd "$(dirname "$0")"
SDK=${ANDROID_HOME:-$HOME/Library/Android/sdk}
TOOLS=$SDK/build-tools/${BUILD_TOOLS_VERSION:-36.1.0}
JAR=$SDK/platforms/${ANDROID_PLATFORM:-android-36}/android.jar
OUT=../../build/reflection-probe
rm -rf $OUT && mkdir -p $OUT/classes $OUT/dex
javac --release 8 -Xlint:-options -classpath $JAR -d $OUT/classes src/dev/apknative/probe/*.java
jar --create --file $OUT/classes.jar -C $OUT/classes .
$TOOLS/d8 --release --min-api 24 --lib $JAR --output $OUT/dex $OUT/classes.jar
$TOOLS/aapt2 link -I $JAR --manifest AndroidManifest.xml -o $OUT/unsigned.apk
(cd $OUT/dex && zip -q ../unsigned.apk classes.dex)
$TOOLS/zipalign -f 4 $OUT/unsigned.apk $OUT/aligned.apk
[[ -f $OUT/../probe.keystore ]] || keytool -genkeypair -keystore $OUT/../probe.keystore -storepass android -keypass android \
  -alias probe -dname 'CN=APK Native probe' -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1
$TOOLS/apksigner sign --ks $OUT/../probe.keystore --ks-pass pass:android --key-pass pass:android --out $OUT/../reflection-probe.apk $OUT/aligned.apk
echo "$(cd $OUT/.. && pwd)/reflection-probe.apk"
