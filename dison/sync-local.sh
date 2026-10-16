#!/usr/bin/env bash
# 本机：同步上游 → rebase dison/prod → 推 fork。只动 git，不碰任何服务。
#
#   git checkout dison/prod && bash dison/sync-local.sh
#
# 要加新定制：直接在 dison/prod 上改，commit，再跑本脚本。
#
# 全文包在 { } 里：bash 按字节偏移边读边执行，而本脚本自己就在 dison/prod
# 上、可能被 rebase 换掉。{ } 强制 bash 先把整块读完再执行；不包的话文件
# 一变，后半段会被静默跳过，而且退出码还是 0。
# `sh 脚本名` 会绕过 shebang 交给 dash，而下面用了 bash 专有语法（here-string、
# 数组）。这行必须在 set -euo pipefail 之前 —— dash 不认 pipefail。
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"

set -euo pipefail
{
cd "$(dirname "$0")/.."

# rebase 没收尾时 HEAD 是 detached，下面的分支检查会给出误导性建议，先拦掉
if [ -d "$(git rev-parse --git-path rebase-merge)" ] || [ -d "$(git rev-parse --git-path rebase-apply)" ]; then
  echo "✗ 上一次 rebase 还没做完。解完冲突后：" >&2
  echo "    git add <文件> && git rebase --continue" >&2
  echo "  放弃则： git rebase --abort" >&2
  exit 1
fi

if [ "$(git rev-parse --abbrev-ref HEAD)" != "dison/prod" ]; then
  echo "✗ 当前在 $(git rev-parse --abbrev-ref HEAD)，先 git checkout dison/prod" >&2
  exit 1
fi

if ! git diff --quiet || ! git diff --cached --quiet; then
  echo "✗ 工作区有未提交改动，先 commit 掉再同步：" >&2
  git status -s >&2
  exit 1
fi

git fetch origin
git fetch --prune fork

# 在 rebase 改写提交前，核对本次 fetch 得到的远端版本。允许已经手工
# rebase 完成的等价提交（例如解决冲突后重跑），但不能丢掉远端独有改动。
# 补丁在解冲突时被上游演进改写、已人工核对"意图已并入"的提交，把其远端
# SHA 逐行写进 dison/sync-reviewed-commits 放行；只影响本检查，push 租约
# 不变。固定 SHA 同时作为 push 的租约；后续 IDE/后台 fetch 不能放宽本次检查。
dison_expected_tip=$(git rev-parse --verify refs/remotes/fork/dison/prod 2>/dev/null || true)
if [ -n "$dison_expected_tip" ]; then
  dison_remote_only=$(git rev-list --left-only --cherry-pick "$dison_expected_tip...HEAD")
  if [ -n "$dison_remote_only" ]; then
    dison_reviewed=$(grep -E '^[0-9a-f]{40}$' dison/sync-reviewed-commits 2>/dev/null || true)
    if [ -n "$dison_reviewed" ]; then
      dison_skipped=$(printf '%s\n' "$dison_remote_only" | grep -c -x -F -f <(printf '%s\n' "$dison_reviewed") || true)
      dison_skipped=${dison_skipped:-0}
      dison_remote_only=$(printf '%s\n' "$dison_remote_only" | grep -v -x -F -f <(printf '%s\n' "$dison_reviewed") || true)
      if [ "$dison_skipped" -gt 0 ]; then
        echo "  已核对清单放行 $dison_skipped 个远端提交（dison/sync-reviewed-commits）"
      fi
    fi
    if [ -n "$dison_remote_only" ]; then
      echo "✗ fork/dison/prod 有本地尚未纳入的提交，已停止同步，未推送或 rebase。" >&2
      git --no-pager log --no-walk --oneline $dison_remote_only >&2
      echo "  先核对并合并远端改动，再重跑本脚本；不要直接强推覆盖。" >&2
      echo "  若个别提交属“解冲突时补丁被等价改写”，核对无误后把其 SHA 写入 dison/sync-reviewed-commits 再重跑。" >&2
      exit 1
    fi
  fi
fi

# 本地 main 快进到上游（不切分支）；fork/main 跟着走。两者都是纯快进。
git fetch origin main:main
git push fork origin/main:main

if ! git rebase origin/main; then
  echo >&2
  echo "✗ rebase 冲突（多半是 zh-CN.ts / Login.vue / index.html）。" >&2
  echo "  解完： git add <文件> && git rebase --continue，然后重跑本脚本" >&2
  echo "  放弃： git rebase --abort" >&2
  exit 1
fi

# rebase 把上游新迁移并进来后，可能和 dison 的企业微信迁移撞上同号。
# golang-migrate 拒绝加载含重复版本号的目录，部署后服务直接起不来，
# 所以在推送前拦下。发现重复就把企业微信迁移挪到该目录最大号 + 1。
for dison_dir in migrations/versioned migrations/sqlite; do
  dison_dups=$(ls "$dison_dir" 2>/dev/null | grep -E '^[0-9]+_.*\.up\.sql$' | cut -d_ -f1 | sort | uniq -d || true)
  if [ -n "$dison_dups" ]; then
    echo "✗ $dison_dir 存在重复迁移编号：$dison_dups" >&2
    echo "  多为上游新增迁移与企业微信迁移撞号；把企业微信迁移改到该目录最大号 + 1：" >&2
    echo "    git mv $dison_dir/<旧号>_wecom_login.up.sql $dison_dir/<新号>_wecom_login.up.sql" >&2
    echo "    （down 文件同样处理；同步更新 website-docs/06-development/06-wecom-login-integration.md 的编号）" >&2
    echo "  commit 后重跑本脚本。已部署库的版本号修复见该文档第 8 节。" >&2
    exit 1
  fi
done

if ! git push "--force-with-lease=refs/heads/dison/prod:$dison_expected_tip" fork HEAD:refs/heads/dison/prod; then
  echo "✗ 推送未完成。若远端已更新，请先 fetch 并核对远端改动；本地 rebase 结果已保留。" >&2
  exit 1
fi

echo
echo "✓ dison/prod = origin/main($(git rev-parse --short origin/main)) + $(git rev-list --count origin/main..dison/prod) 个定制提交"
git --no-pager log --oneline origin/main..dison/prod | sed 's/^/    /'
echo
echo "  线上接着跑： bash dison/sync-online.sh"
}
