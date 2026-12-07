#!/bin/zsh
# Builds the release artifacts of APK Native into dist/:
#   APKNative-<versão>-unsigned.ipa      app para iPhone/iPad, sem assinatura (assine com seu Apple ID:
#                                         AltStore, Sideloadly, Xcode ou `codesign`)
#   APKNative-<versão>-simulator.ipa     app para o iOS Simulator (`xcrun simctl install booted <arquivo>.ipa`)
#   SHA256SUMS.txt
# usage: tools/build-release.sh [versão]   (padrão: MARKETING_VERSION do projeto; uma tag "v1.2.3" vira "1.2.3")
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${1:-$(xcodebuild -project APKNative.xcodeproj -target APKNative -showBuildSettings 2>/dev/null | awk '/ MARKETING_VERSION =/{print $3; exit}')}
VERSION=${VERSION#v}
BUILD=${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}
OUT=dist; WORK=build/release
rm -rf $OUT $WORK; mkdir -p $OUT $WORK

common=(-project APKNative.xcodeproj -target APKNative -configuration Release
        MARKETING_VERSION=$VERSION CURRENT_PROJECT_VERSION=$BUILD
        CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM="")

build() {   # sdk, symroot
  echo "==> $1"
  xcodebuild "${common[@]}" -sdk $1 SYMROOT=$PWD/$2 OBJROOT=$PWD/$2/obj build > $2.log 2>&1 || {
    grep -E "error:" $2.log | head -30; tail -20 $2.log; exit 1; }
}

# iPhone / iPad (arm64), sem assinatura
build iphoneos $WORK/device
mkdir -p $WORK/ipa/Payload
cp -R $WORK/device/Release-iphoneos/APKNative.app $WORK/ipa/Payload/
(cd $WORK/ipa && zip -qry -X ../../../$OUT/APKNative-$VERSION-unsigned.ipa Payload)

# iOS Simulator (arm64 + x86_64): também como .ipa, que o `simctl install` aceita direto
build iphonesimulator $WORK/sim
mkdir -p $WORK/simipa/Payload
cp -R $WORK/sim/Release-iphonesimulator/APKNative.app $WORK/simipa/Payload/
(cd $WORK/simipa && zip -qry -X ../../../$OUT/APKNative-$VERSION-simulator.ipa Payload)

(cd $OUT && shasum -a 256 *.ipa > SHA256SUMS.txt)
echo "==> APK Native $VERSION (build $BUILD)"
ls -lh $OUT
