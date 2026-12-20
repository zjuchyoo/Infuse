#!/usr/bin/env bash
# 给安卓版 Nyx 的正式包签名。签名文件和密码不在仓库里（见 android/README.md）。
# 用法：tools/sign-apk.sh <没签名.apk> <输出.apk> <签名文件.p12> <密码文件>
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
JAR="${APKSIG_JAR:-$HOME/.cache/nyx/apksig-2.3.0.jar}"
if [ ! -f "$JAR" ]; then
  mkdir -p "$(dirname "$JAR")"
  curl -fsSL -o "$JAR" https://repo1.maven.org/maven2/com/android/tools/build/apksig/2.3.0/apksig-2.3.0.jar
fi
java --add-exports java.base/sun.security.x509=ALL-UNNAMED --add-exports java.base/sun.security.pkcs=ALL-UNNAMED -cp "$JAR" "$HERE/SignApk.java" "$1" "$2" "$3" "$4"
python3 "$HERE/check-apk-align.py" "$2"
