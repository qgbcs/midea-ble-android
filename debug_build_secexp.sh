#!/usr/bin/env bash
# 独立 SECEXP 调试构建：仿照 /root/build_xime_home/xime/debug_build_secexp.sh，
# 流程 = 清理旧产物 -> assembleDebug -> ZIP 归一化(apk_pack.py) -> 对齐 + NIST256p
# 确定性签名(apk_sign.py --mode secexp) -> out/<包名>-<versionCode>.apk。
# 只依赖本目录 scripts/ 下的 py 工具（toolchain.py / apk/apk_pack.py / apk/apk_sign.py），
# 不依赖 xime 仓库；构建环境（Gradle/Android 用户目录）全部隔离到外层工作区。
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"
WORKSPACE_DIR="$(dirname "$PROJECT_DIR")"

if (($#)); then
    echo "错误: 本脚本不使用命令行参数，请修改文件开头的“构建参数”配置区。" >&2
    exit 2
fi

# ============================================================
# 构建参数：需要调整时只修改本段。
# ============================================================
# 注：VERSION_CODE / VERSION_NAME / APPLICATION_ID 可用环境变量覆盖。
# 默认包名加 com.qgb. 前缀，避免和官方 com.sorinyang.mideable.demo 签名冲突
# （两者证书不同，同包名无法覆盖安装，加前缀后可共存）。
unset APPLICATION_ID VERSION_CODE VERSION_NAME APP_NAME
VERSION_CODE="${VERSION_CODE:-1}"
VERSION_NAME="${VERSION_NAME:-0.1.0}"
APPLICATION_ID="${APPLICATION_ID:-com.qgb.midea_ble_android}"
APP_CHINESE_NAME="${APP_CHINESE_NAME:-美的}"
APP_NAME="${APP_NAME:-${APP_CHINESE_NAME} BLE}"

# SECEXP 是派生 NIST256p 私钥的整数指数，签名结果可复现；任何改动都要显式传入。
SECEXP="${SECEXP:-1}"
APK_BASENAME="${APPLICATION_ID}"

OUT_DIR="${OUT_DIR:-$PROJECT_DIR/out}"
GRADLE_USER_HOME="$WORKSPACE_DIR/.gradle"
ANDROID_USER_HOME="$WORKSPACE_DIR/.android"
# ============================================================

PYTHON_BIN="${PYTHON_BIN:-/usr/bin/python3}"
if [[ ! -x "$PYTHON_BIN" ]]; then
    echo "错误: 找不到 Python 解释器: $PYTHON_BIN" >&2
    exit 1
fi

# ============================================================
# JDK：app/build.gradle.kts 的 compileOptions/jvmTarget 是 22，
# 系统默认 JDK 21 无法产出 22 字节码，这里挑可用版本里最高的 >= 22 的 JDK。
# ============================================================
java_major() {
    "$1/bin/java" -version 2>&1 | sed -n '1s/.*version "\([0-9][0-9]*\).*/\1/p'
}

select_java_home() {
    local candidate major best="" best_major=0
    for candidate in "${JAVA_HOME:-}" /root/.cache/jdk/* /usr/lib/jvm/*; do
        [[ -n "$candidate" && -x "$candidate/bin/java" && -x "$candidate/bin/javac" ]] || continue
        major="$(java_major "$candidate")"
        [[ -n "$major" ]] || continue
        if (( major >= 22 && major > best_major )); then
            best="$candidate"
            best_major=$major
        fi
    done
    [[ -n "$best" ]] && printf '%s\n' "$best"
    return 0
}

SELECTED_JAVA_HOME="$(select_java_home)"
if [[ -z "$SELECTED_JAVA_HOME" ]]; then
    echo "错误: 需要 JDK 22 或更高版本（Gradle 的 jvmTarget=22），未在本机找到。" >&2
    exit 1
fi
export JAVA_HOME="$SELECTED_JAVA_HOME"
export PATH="$JAVA_HOME/bin:$PATH"
printf 'JDK: %s (%s)\n' "$JAVA_HOME" "$(java_major "$JAVA_HOME")"

# 1) 定位 Android SDK：local.properties 优先，其次 ANDROID_HOME，最后 toolchain.py 查找。
LOCAL_SDK="$(sed -n 's/^sdk\.dir=//p' "$PROJECT_DIR/local.properties" 2>/dev/null | head -n 1)"
if [[ -n "$LOCAL_SDK" && -d "$LOCAL_SDK" ]]; then
    export ANDROID_HOME="$LOCAL_SDK"
fi
ANDROID_HOME_DEFAULT="$("$PYTHON_BIN" "$PROJECT_DIR/scripts/toolchain.py" sdk --project-dir "$PROJECT_DIR")" || {
    echo "错误: 未找到 Android SDK，请先设置 ANDROID_HOME 或确保存在 android-35 平台。" >&2
    exit 1
}
export ANDROID_HOME="$ANDROID_HOME_DEFAULT"
export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$ANDROID_HOME_DEFAULT}"
printf 'SDK: %s\n' "$ANDROID_HOME"

# v3 签名块声明的 minSdk 必须与应用实际 minSdk 一致，直接从 Gradle 配置读取；
# 注意：本签名器不生成 v1（JAR）签名，apk_sign.py 内部会把低于 24 的 minSdk
# 兜底成 24（v2 自 API 24 起有效），所以最终包只能在 Android 7.0+ 安装。
MIN_SDK="$(sed -n 's/^[[:space:]]*minSdk[[:space:]]*=[[:space:]]*\([0-9]\+\).*/\1/p' "$PROJECT_DIR/app/build.gradle.kts" 2>/dev/null | head -n 1)"
MIN_SDK="${MIN_SDK:-24}"

# ============================================================
# 环境隔离：Gradle 与 Android 工具依赖外层工作区目录，显式 mkdir 防止 AGP 崩溃。
# ============================================================
export GRADLE_USER_HOME ANDROID_USER_HOME
mkdir -p "$GRADLE_USER_HOME" "$ANDROID_USER_HOME" "$OUT_DIR"
# ============================================================

# ============================================================
# 可重复构建：工具链指纹检测（只告警，永不阻断构建）
# ============================================================
"$PYTHON_BIN" "$PROJECT_DIR/scripts/toolchain.py" fingerprint \
    --project-dir "$PROJECT_DIR" \
    --sdk "$ANDROID_HOME_DEFAULT" \
    --python "$PYTHON_BIN" \
    || echo "警告: 工具链指纹检测失败，继续构建。" >&2

# 2) 清理旧产物，确保输出是这个 secexp 对应的新包
find "$OUT_DIR" -maxdepth 1 -type f -name "${APK_BASENAME}-*.apk*" -delete 2>/dev/null || true
rm -rf "$PROJECT_DIR/app/build/outputs/apk/debug"

# 3) 编译 debug APK
./gradlew --no-daemon --console=plain --quiet assembleDebug \
  -PappName="$APP_NAME" \
  -PapplicationId="$APPLICATION_ID" \
  -PversionCode="$VERSION_CODE" \
  -PversionName="$VERSION_NAME"

# 4) 找到编译出的 APK
APK_PATH="$(find "$PROJECT_DIR/app/build/outputs/apk/debug" -maxdepth 1 -type f -name "${APK_BASENAME}-${VERSION_CODE}-*.apk" -print -quit 2>/dev/null)"
if [[ -z "$APK_PATH" ]]; then
    APK_PATH="$(find "$PROJECT_DIR/app/build/outputs/apk/debug" -maxdepth 1 -type f -name '*.apk' -print -quit 2>/dev/null)"
fi
if [[ -z "$APK_PATH" ]]; then
    echo "错误: 未找到 debug APK，编译失败或输出命名和预期不一致。" >&2
    exit 1
fi

# 5) 先把 ZIP 元数据归一化（条目排序 + 固定时间戳），再对齐并签名。
REPACKED_APK="$PROJECT_DIR/app/build/outputs/apk/debug/repacked-${VERSION_CODE}.apk"
"$PYTHON_BIN" "$PROJECT_DIR/scripts/apk/apk_pack.py" "$APK_PATH" "$REPACKED_APK"
rm -f "$APK_PATH"
APK_PATH="$REPACKED_APK"

# 6) 对齐 + 签名 + 导出一步完成（zipalign 必须在写签名块之前）。
#    --out 内部先写 .tmp，apksigner verify 通过后才原子改名。
#    构建时间与 git 短哈希写进签名块内的自定义 pair（不在 v2/v3 摘要范围）。
#    BUILD_TIME_VALUE 可固定时间（可重复性测试），缺省取当前构建机本地时间。
SIGN_TIME_ARGS=()
if [[ -n "${BUILD_TIME_VALUE:-}" ]]; then
    SIGN_TIME_ARGS+=(--build-time "$BUILD_TIME_VALUE")
fi
GIT_HASH_VALUE="$(git -C "$PROJECT_DIR" rev-parse --short HEAD 2>/dev/null || printf 'unknown')"
OUT_APK="$OUT_DIR/${APK_BASENAME}-${VERSION_CODE}.apk"
"$PYTHON_BIN" "$PROJECT_DIR/scripts/apk/apk_sign.py" "$APK_PATH" \
  --out "$OUT_APK" \
  --align \
  --mode secexp \
  --secexp "$SECEXP" \
  --sdk "$ANDROID_HOME_DEFAULT" \
  --min-sdk "$MIN_SDK" \
  --git-hash "$GIT_HASH_VALUE" \
  ${SIGN_TIME_ARGS[@]+"${SIGN_TIME_ARGS[@]}"}
rm -f "$APK_PATH"

echo
echo "SECEXP=$SECEXP"
echo "APPLICATION_ID=$APPLICATION_ID"
echo "VERSION_CODE=$VERSION_CODE"
echo "VERSION_NAME=$VERSION_NAME"
echo "APK=$OUT_APK"

# 构建后自检：输出 APK 实际生效的包名/版本/签名证书
AAPT_BIN="$(find "$ANDROID_HOME_DEFAULT/build-tools" -maxdepth 2 -type f -name aapt -print 2>/dev/null | sort -V | tail -n 1)"
if [[ -n "$AAPT_BIN" ]]; then
    "$AAPT_BIN" dump badging "$OUT_APK" 2>/dev/null | sed -n '1p' || true
fi

# 可选安装：INSTALL_APK=1 且本机有 adb 时直接覆盖安装
if [[ "${INSTALL_APK:-0}" == "1" ]]; then
    if command -v adb >/dev/null 2>&1; then
        adb install -r "$OUT_APK"
    else
        echo "警告: 未找到 adb，跳过安装（在带 adb 的机器上用 INSTALL_APK=1 可自动安装）" >&2
    fi
fi
