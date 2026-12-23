#!/usr/bin/env bash
set -euo pipefail

# Offline independent Java probe; no Gradle, Flutter, dependency resolution,
# JUnit substitute, Android framework stubs, or network download is invoked.
project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
rules_classes="${ANDROID_RULES_CLASSES_DIR:-$project_root/build/app/tmp/kotlin-classes/release}"
rules_jdk="${ANDROID_RULES_JAVA_HOME:-${JAVA_HOME:-}}"
if [[ -n "$rules_jdk" ]]; then
  rules_java="$rules_jdk/bin/java"
  rules_javac="$rules_jdk/bin/javac"
else
  rules_java="$(command -v java || true)"
  rules_javac="$(command -v javac || true)"
fi
if [[ -z "$rules_java" || -z "$rules_javac" || ! -x "$rules_java" || ! -x "$rules_javac" ]]; then
  printf '%s\n' 'An existing JDK is required. Set ANDROID_RULES_JAVA_HOME; this script downloads nothing.' >&2
  exit 2
fi
if [[ -z "${KOTLIN_STDLIB_JAR:-}" || ! -f "$KOTLIN_STDLIB_JAR" ]]; then
  printf '%s\n' 'Set KOTLIN_STDLIB_JAR to an already-cached kotlin-stdlib JAR. No dependency download is attempted.' >&2
  exit 2
fi
class_file="$rules_classes/com/donglan/dongrannote/IncomingFileRules.class"
if [[ ! -f "$class_file" ]]; then
  printf '%s\n' "The already-compiled production class is missing: $class_file" >&2
  exit 2
fi

probe_output="$project_root/build/android-rules-probe"
evidence="$project_root/docs/evidence"
mkdir -p "$probe_output/classes" "$probe_output/tmp" "$evidence"
probe_classpath="$rules_classes:$KOTLIN_STDLIB_JAR"
{
  printf '%s\n' 'Verification kind: independent Java regression probe WITHOUT JUnit.'
  printf '%s\n' 'Uses existing production class + cached Kotlin runtime only; invokes no Gradle/Flutter/network operation.'
  "$rules_javac" -version
  "$rules_java" -version
  "$rules_javac" -encoding UTF-8 --release 17 -proc:none \
    -classpath "$probe_classpath" \
    -d "$probe_output/classes" \
    "$project_root/tool/android/IncomingFileRulesProbe.java"
  "$rules_java" -Djava.io.tmpdir="$probe_output/tmp" \
    -classpath "$probe_output/classes:$probe_classpath" \
    com.donglan.dongrannote.probe.IncomingFileRulesProbe \
    "$evidence/android-rules-probe.json" \
    "$class_file" \
    "$project_root/android/app/src/main/kotlin/com/donglan/dongrannote/IncomingFileRules.kt" \
    "$project_root/android/app/src/test/kotlin/com/donglan/dongrannote/IncomingFileRulesTest.kt" \
    "$KOTLIN_STDLIB_JAR"
} 2>&1 | tee "$evidence/android-rules-probe.log"
