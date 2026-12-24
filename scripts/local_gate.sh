#!/usr/bin/env bash
# Local full quality gate: mirrors the CI `gate` job (backend, web, native macOS).
# Run from anywhere; all paths resolve relative to this script's repo root.
set -uo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"

FAST=0
STRICT_RUFF=0
SKIP_DESIGN_LINT=0
EMBEDDED=0
WITH_FLUTTER=0
INSTALL_DEPS=0

usage() {
  cat <<'EOF'
用法: ./scripts/local_gate.sh [选项]

本地全量质量门禁，对齐 .github/workflows/ci.yml 的 gate 聚合任务（Backend / Web / Native macOS 三腿）。
默认执行全部三腿；任何一条启用的腿失败则退出码为 1。

选项:
  --fast              快速预检模式：跳过全量 unittest discover，其余默认检查照常运行。
  --strict-ruff        严格模式：本地找不到 ruff 时 Backend 腿直接失败（默认仅警告并跳过）。
  --skip-design-lint   跳过 DESIGN.md lint（默认执行 npx -y @google/design.md lint）。
  --embedded           额外执行内嵌 Python 打包与冒烟测试（scripts/package_macos_embedded.sh + smoke_macos_embedded.sh，约 90 秒）。
  --with-flutter       额外执行 Flutter 腿（pub get --enforce-lockfile、gen-l10n、analyze、test）。CI 默认不跑 Flutter。
  --install-deps       当 apps/api/.venv 缺依赖时自动 pip install -r requirements.txt 到该虚拟环境。
  --help               显示本帮助。

退出码:
  0  所有启用的检查全部通过（可能含 SKIPPED 项，见汇总备注）
  1  至少一条启用的检查失败
  2  参数错误

与 CI gate 的对应关系:
  Backend 腿  = CI backend（ruff check . / dependency_guard.py / unittest discover / compileall）
  Web 腿      = CI web（css_usage_lint.py / DESIGN.md lint / npm test / npm run build）
  Native 腿   = CI native 快速部分（swift test + Release xcodebuild）；--embedded 补齐内嵌打包与冒烟测试
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --help) usage; exit 0 ;;
    --fast) FAST=1 ;;
    --strict-ruff) STRICT_RUFF=1 ;;
    --skip-design-lint) SKIP_DESIGN_LINT=1 ;;
    --embedded) EMBEDDED=1 ;;
    --with-flutter) WITH_FLUTTER=1 ;;
    --install-deps) INSTALL_DEPS=1 ;;
    *) echo "错误: 未知参数 $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

declare -a LEG_NAMES=() LEG_STATUS=() LEG_NOTES=() LEG_SECONDS=()
TOTAL_START=$(date +%s)

record_leg() {
  LEG_NAMES+=("$1")
  LEG_STATUS+=("$2")
  LEG_NOTES+=("$3")
  LEG_SECONDS+=("$4")
}

run_leg() {
  local cwd="$1" name="$2"; shift 2
  echo ""
  echo "============================================================"
  echo "开始: $name"
  echo "============================================================"
  local start
  start=$(date +%s)
  local rc=0
  if [[ -n "$cwd" ]]; then
    ( set -e; cd "$cwd" && "$@" ) || rc=$?
  else
    ( set -e; "$@" ) || rc=$?
  fi
  local end
  end=$(date +%s)
  local elapsed=$((end - start))
  if [[ $rc -eq 0 ]]; then
    record_leg "$name" "PASS" "" "$elapsed"
    echo "结果: PASS (${elapsed}s)"
  else
    record_leg "$name" "FAIL" "退出码 $rc" "$elapsed"
    echo "结果: FAIL (${elapsed}s, 退出码 $rc)"
  fi
}

# ---------- Backend 腿 ----------
BACKEND_NOTE=""
PY=""
if [[ -n "${FIREWATCH_PYTHON:-}" ]]; then
  PY="$FIREWATCH_PYTHON"
elif [[ -x "$repo_root/apps/api/.venv/bin/python" ]]; then
  PY="$repo_root/apps/api/.venv/bin/python"
elif command -v python3.13 >/dev/null 2>&1; then
  PY="python3.13"
elif command -v python3 >/dev/null 2>&1; then
  PY="python3"
else
  echo "错误: 找不到可用的 Python 解释器（尝试了 FIREWATCH_PYTHON、apps/api/.venv、python3.13、python3）" >&2
  record_leg "Backend" "FAIL" "无可用 Python" 0
fi

if [[ -n "$PY" ]]; then
  if ! "$PY" -c "import fastapi, uvicorn, httpx" >/dev/null 2>&1; then
    if [[ $INSTALL_DEPS -eq 1 ]]; then
      echo "依赖缺失，执行 pip install -r requirements.txt 到当前解释器环境…"
      "$PY" -m pip install -r "$repo_root/apps/api/requirements.txt" || true
      if ! "$PY" -c "import fastapi, uvicorn, httpx" >/dev/null 2>&1; then
        echo "错误: 安装后依赖仍不可 import，Backend 腿失败" >&2
        record_leg "Backend" "FAIL" "依赖安装后仍不可用" 0
        PY=""
      fi
    else
      echo "后端依赖未就绪：请先运行 ./dev.sh backend 初始化 apps/api/.venv，或设置 FIREWATCH_PYTHON" >&2
      record_leg "Backend" "FAIL" "依赖未就绪（可用 --install-deps 自动安装）" 0
      PY=""
    fi
  fi
fi

if [[ -n "$PY" ]]; then
  RUFF_CMD=()
  if [[ -x "$repo_root/apps/api/.venv/bin/ruff" ]]; then
    RUFF_CMD=("$repo_root/apps/api/.venv/bin/ruff")
  elif command -v ruff >/dev/null 2>&1; then
    RUFF_CMD=(ruff)
  elif "$PY" -m ruff --version >/dev/null 2>&1; then
    RUFF_CMD=("$PY" -m ruff)
  fi

  if [[ ${#RUFF_CMD[@]} -eq 0 ]]; then
    if [[ $STRICT_RUFF -eq 1 ]]; then
      echo "错误: --strict-ruff 模式下本地未安装 ruff，Backend 腿失败" >&2
      record_leg "Backend" "FAIL" "ruff 未安装（--strict-ruff）" 0
    else
      echo "WARN: 本地未安装 ruff（requirements-dev.txt 包含它；CI 会强制运行 ruff），本次跳过 ruff 检查"
      BACKEND_NOTE="ruff: SKIPPED (not installed)"
    fi
  else
    run_leg "$repo_root/apps/api" "Backend — ruff check ." "${RUFF_CMD[@]}" check .
  fi

  run_leg "$repo_root/apps/api" "Backend — dependency guard" "$PY" "$repo_root/scripts/dependency_guard.py"

  if [[ $FAST -eq 1 ]]; then
    echo "fast 模式：跳过全量 unittest discover（仅本地快速预检用）"
    BACKEND_NOTE="${BACKEND_NOTE:+$BACKEND_NOTE; }unittest discover: SKIPPED (--fast)"
  else
    run_leg "$repo_root/apps/api" "Backend — unittest discover" env FIREWATCH_TRACKING_DB=':memory:' "$PY" -m unittest discover
  fi

  run_leg "$repo_root/apps/api" "Backend — compileall" "$PY" -m compileall -q .
fi

# ---------- Web 腿 ----------
WEB_DIR="$repo_root/apps/web"
if [[ ! -e "$WEB_DIR/node_modules" ]]; then
  echo "错误: apps/web/node_modules 不存在，请先在 apps/web 下运行 npm ci" >&2
  record_leg "Web" "FAIL" "node_modules 缺失" 0
else
  run_leg "$WEB_DIR" "Web — CSS usage lint" python3 "$repo_root/scripts/css_usage_lint.py"
  run_leg "$WEB_DIR" "Web — npm test" npm test
  run_leg "$WEB_DIR" "Web — npm run build" npm run build

  if [[ $SKIP_DESIGN_LINT -eq 1 ]]; then
    echo "已跳过 DESIGN.md lint（--skip-design-lint）"
    record_leg "Web — DESIGN.md lint" "SKIPPED" "--skip-design-lint" 0
  else
    run_leg "$WEB_DIR" "Web — DESIGN.md lint" npx -y @google/design.md lint ../../DESIGN.md
  fi
fi

# ---------- Native macOS 腿 ----------
MACOS_DIR="$repo_root/apps/macos"
if [[ ! -d "$MACOS_DIR" ]]; then
  echo "错误: apps/macos 目录不存在" >&2
  record_leg "Native macOS" "FAIL" "apps/macos 缺失" 0
else
  run_leg "$MACOS_DIR" "Native macOS — swift test" swift test
  run_leg "$MACOS_DIR" "Native macOS — Release xcodebuild" xcodebuild -project FireWatch.xcodeproj -scheme FireWatch -configuration Release -destination platform=macOS -derivedDataPath "$repo_root/apps/macos/build/local-gate-derived" CODE_SIGNING_ALLOWED=NO build

  if [[ $EMBEDDED -eq 1 ]]; then
    run_leg "$repo_root" "Native macOS — embedded packaging" "$repo_root/scripts/package_macos_embedded.sh"
    run_leg "$repo_root" "Native macOS — embedded smoke test" "$repo_root/scripts/smoke_macos_embedded.sh"
  fi
fi

# ---------- Flutter 可选腿 ----------
if [[ $WITH_FLUTTER -eq 1 ]]; then
  FLUTTER_DIR="$repo_root/apps/flutter"
  if ! command -v flutter >/dev/null 2>&1; then
    echo "错误: 本机未安装 flutter 命令，Flutter 腿失败" >&2
    record_leg "Flutter" "FAIL" "flutter 命令不存在" 0
  else
    run_leg "$FLUTTER_DIR" "Flutter — pub get" flutter pub get --enforce-lockfile
    run_leg "$FLUTTER_DIR" "Flutter — gen-l10n" flutter gen-l10n
    run_leg "$FLUTTER_DIR" "Flutter — analyze" flutter analyze --no-pub
    run_leg "$FLUTTER_DIR" "Flutter — test" flutter test --no-pub
  fi
fi

# ---------- 汇总 ----------
TOTAL_END=$(date +%s)
TOTAL_SECONDS=$((TOTAL_END - TOTAL_START))

echo ""
echo "============================================================"
echo "本地质量门禁汇总（总耗时 ${TOTAL_SECONDS}s）"
echo "============================================================"
printf "%-42s %-8s %-6s %s\n" "检查项" "状态" "耗时" "备注"
for i in "${!LEG_NAMES[@]}"; do
  printf "%-42s %-8s %-6s %s\n" "${LEG_NAMES[$i]}" "${LEG_STATUS[$i]}" "${LEG_SECONDS[$i]}s" "${LEG_NOTES[$i]}"
done

if [[ -n "$BACKEND_NOTE" ]]; then
  echo "备注: $BACKEND_NOTE"
fi

FAILED=0
for s in "${LEG_STATUS[@]}"; do
  [[ "$s" == "FAIL" ]] && FAILED=1
done

if [[ $FAILED -eq 1 ]]; then
  echo "结论: FAIL — 至少一条检查失败，请修复后重跑。"
  exit 1
fi
echo "结论: PASS — 所有启用的检查通过。"
exit 0