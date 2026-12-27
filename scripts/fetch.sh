#!/bin/bash
# 克隆上游内核树 + BakaSU 到 kernel/（幂等）
# 版本参数从 UPSTREAM 文件读，环境变量可覆盖。
set -euo pipefail
P="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
K="$P/kernel"

# 环境变量 KSU_REF 优先于 UPSTREAM（. UPSTREAM 会把它覆盖成 main，先记下来）
_ENV_KSU_REF="${KSU_REF:-}"
# UPSTREAM 是版本参数的单一口径（CI 的「设置构建参数」步骤也读它）
# shellcheck disable=SC1091
[ -f "$P/UPSTREAM" ] && . "$P/UPSTREAM"
[ -n "$_ENV_KSU_REF" ] && KSU_REF="$_ENV_KSU_REF"

UPSTREAM_REPO="${UPSTREAM_REPO:-https://github.com/Xiaomi-Redmi-Pad-SE-Resources/android_kernel_xiaomi_sm6225.git}"
UPSTREAM_BRANCH="${UPSTREAM_BRANCH:-lineage-23.0}"
UPSTREAM_COMMIT="${UPSTREAM_COMMIT:-676f5fa0e5617e95d5c5d10ac605206536376845}"

KSU_REPO="${KSU_REPO:-https://github.com/Baka-SU/BakaSU.git}"
# KSU_REF：分支 / tag / 提交号；UPSTREAM 默认 main（每次构建拉取上游最新）。
# 兼容旧变量 KSU_COMMIT；CI 的 bakasu_ref 输入（环境变量 BAKASU_REF）优先级最高。
KSU_REF="${KSU_REF:-${KSU_COMMIT:-main}}"
if [ -n "${BAKASU_REF:-}" ]; then
  KSU_REF="$BAKASU_REF"
fi

echo "== 上游内核树 =="
# 浅克隆：我们要的只是 UPSTREAM_COMMIT 这一个状态，全量历史在 CI 上纯属浪费。
# 实测浅克隆不影响版本串形态 —— 本地 kernel/ 本来就是浅的，照样出 -g<12位sha>。
if [ ! -d "$K/.git" ]; then
  git clone --depth=1 --branch "$UPSTREAM_BRANCH" "$UPSTREAM_REPO" "$K"
fi
# 上面拿的是分支 tip；UPSTREAM_COMMIT 未必等于 tip，所以显式再取一次。
# 取不到不致命（tip 就是目标时本来也不需要），但下面必须核对 HEAD。
git -C "$K" fetch --depth=1 origin "$UPSTREAM_COMMIT" 2>/dev/null || true
git -C "$K" checkout -q "$UPSTREAM_COMMIT"
HEAD=$(git -C "$K" rev-parse HEAD)
echo "  HEAD = $HEAD"
# ★ 必须核对：上面那句 fetch 带了 `|| true`，按 sha 取失败时会静默留在分支 tip 上，
#   于是「钉了提交」就是假的 —— 编出来的东西跟 UPSTREAM 里写的不是一回事。
[ "$HEAD" = "$UPSTREAM_COMMIT" ] || {
  echo "::error::kernel/ HEAD=$HEAD 不等于 UPSTREAM_COMMIT=$UPSTREAM_COMMIT（按 sha fetch 失败？）"
  exit 1
}

echo "== BakaSU =="
if [ ! -d "$K/KernelSU/.git" ]; then
  rm -rf "$K/KernelSU"
  # ★ 必须全量克隆（不能 --depth=1）：KernelSU/kernel/Kbuild 用
  #   `git rev-list --count HEAD` 当版本号，浅克隆会算成 1，版本串就废了。
  git clone "$KSU_REPO" "$K/KernelSU"
fi
# 每次都 fetch 所有分支 + tag，保证 KSU_REF=main 时拿到的是上游最新 tip
git -C "$K/KernelSU" fetch -q --prune --tags origin '+refs/heads/*:refs/remotes/origin/*' 2>/dev/null || true
TARGET=""
if git -C "$K/KernelSU" rev-parse --verify -q "origin/${KSU_REF}^{commit}" >/dev/null 2>&1; then
  TARGET="origin/${KSU_REF}"
elif git -C "$K/KernelSU" rev-parse --verify -q "${KSU_REF}^{commit}" >/dev/null 2>&1; then
  TARGET="${KSU_REF}"
else
  # 可能是未在 refs 里的提交号：直接按 ref 拉一次
  git -C "$K/KernelSU" fetch -q origin "$KSU_REF" 2>/dev/null || true
  if git -C "$K/KernelSU" rev-parse --verify -q "FETCH_HEAD^{commit}" >/dev/null 2>&1; then
    TARGET="FETCH_HEAD"
  fi
fi
[ -n "$TARGET" ] || {
  echo "::error::无法解析 BakaSU 版本 '$KSU_REF'（仓库 $KSU_REPO）"
  exit 1
}
git -C "$K/KernelSU" checkout -q --detach "$TARGET"
KSU_SHA=$(git -C "$K/KernelSU" rev-parse HEAD)
echo "  ref   = $KSU_REF"
echo "  HEAD  = $KSU_SHA"
REV=$(git -C "$K/KernelSU" rev-list --count HEAD)
echo "  rev-count = $REV  (KSU 版本号 = 30000+该值+700 = $((30000+REV+700)))"
# 浅克隆的兜底断言：真被浅克隆了上面那个数会掉到个位数，而版本串照编不误。
[ "$REV" -gt 1000 ] || {
  echo "::error::BakaSU rev-count=$REV 太小，几乎肯定是浅克隆 —— KSU 版本号会算错"
  exit 1
}
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "ksu_commit=$KSU_SHA" >> "$GITHUB_OUTPUT"
  echo "ksu_ref=$KSU_REF" >> "$GITHUB_OUTPUT"
fi
