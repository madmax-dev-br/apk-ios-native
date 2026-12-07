#!/bin/zsh
# Compiles the selected OpenJDK java.base classes (tools/libcore-sources.txt) to APKNative/Runtime/libcore.dex.
# Needs a JDK with lib/src.zip (JAVA_HOME) and Android build-tools d8.
set -e
cd "$(dirname "$0")/.."
JH=${JAVA_HOME:-$(/usr/libexec/java_home)}
D8=${D8:-$(ls -d ~/Library/Android/sdk/build-tools/*/ | tail -1)d8}
W=$(mktemp -d)
trap "rm -rf $W" EXIT
patterns=("${(@f)$(grep -v '^#' tools/libcore-sources.txt | grep -v '^$')}")
(cd $W && unzip -q -o "$JH/lib/src.zip" "${patterns[@]}")
mkdir -p $W/classes $W/dex
# one javac per JDK module (java.base, java.logging...), each patched with its own sources
for mod in $(cd $W && ls -d java.*(N) jdk.*(N)); do
  javac --patch-module $mod=$W/$mod -d $W/classes -nowarn -XDignore.symbol.file $(find $W/$mod -name '*.java') 2>&1 | grep -E "error" || true
done
$D8 --min-api 33 --output $W/dex $(find $W/classes -name '*.class')
cp $W/dex/classes.dex APKNative/Runtime/libcore.dex
echo "libcore.dex: $(find $W/classes -name '*.class' | wc -l | tr -d ' ') classes, $(stat -f%z APKNative/Runtime/libcore.dex) bytes"
