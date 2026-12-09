#!/bin/bash
# Quick Switch 目录清单与搜索。quick-switch 的全量扫描和增量更新都调用它。
#
# 用法：
#   quick-switch-search.sh "关键词1 关键词2 ..."       命令行搜索，输出最匹配的若干条路径
#   quick-switch-search.sh --roots                     输出扫描根目录
#   quick-switch-search.sh --list                      列出全部候选目录（全量索引）
#   quick-switch-search.sh --list-under 目录...        列出这些目录本身及其下的全部候选目录
#   quick-switch-search.sh --list-children 目录...     只列出这些目录的直接子目录（已应用排除规则）
#
# 搜索规则：每个关键词都要出现在路径里（不分大小写），最后一个关键词必须出现在目录名里。
# 排序：目录名完全等于 > 目录名以它开头 > 目录名包含；同档按路径长度从短到长。
#
# 扫描范围和排除规则：下面是默认值，在 ~/.config/quick-switch/config.sh 里覆盖（示例见 config.example.sh）。
# 改了本脚本或配置文件后，quick-switch 下次唤起会自动全量重建索引。

ROOTS=("$HOME/Desktop" "$HOME/Documents" "$HOME/Downloads")
EXCLUDE_PATHS=()
EXCLUDE_NAMES=(.git node_modules target build dist out .idea .venv venv __pycache__ '*.app' '.*')

CONFIG="${QS_CONFIG:-$HOME/.config/quick-switch/config.sh}"
# shellcheck source=/dev/null
[ -f "$CONFIG" ] && . "$CONFIG"

# 拼出 find 的剪枝条件：\( -path A -o -name B ... \) -prune
PRUNE=()
for p in "${EXCLUDE_PATHS[@]}"; do PRUNE+=(-o -path "$p"); done
for n in "${EXCLUDE_NAMES[@]}"; do PRUNE+=(-o -name "$n"); done
PRUNE=("${PRUNE[@]:1}")

# list_dirs [find 深度参数...] -- 目录...
list_dirs() {
  local depth=()
  while [ "$1" != "--" ]; do depth+=("$1"); shift; done
  shift
  if [ ${#PRUNE[@]} -gt 0 ]; then
    find "$@" "${depth[@]}" \( "${PRUNE[@]}" \) -prune -o -type d -print 2>/dev/null
  else
    find "$@" "${depth[@]}" -type d -print 2>/dev/null
  fi
}

case "$1" in
  --roots)         printf '%s\n' "${ROOTS[@]}"; exit 0 ;;
  --list)          list_dirs -- "${ROOTS[@]}"; exit 0 ;;
  --list-under)    shift; [ $# -gt 0 ] && list_dirs -- "$@"; exit 0 ;;
  --list-children) shift; [ $# -gt 0 ] && list_dirs -mindepth 1 -maxdepth 1 -- "$@"; exit 0 ;;
esac

query="$*"
[ -z "${query// /}" ] && exit 0
limit=${QS_LIMIT:-60}

list_dirs -- "${ROOTS[@]}" |
awk -v q="$query" -v limit="$limit" '
BEGIN {
  n = split(tolower(q), kw, /[ \t]+/)
  m = 0
  for (i = 1; i <= n; i++) if (kw[i] != "") k[++m] = kw[i]
}
{
  p = tolower($0)
  for (i = 1; i <= m; i++) if (index(p, k[i]) == 0) next
  base = p; sub(/.*\//, "", base)
  last = k[m]
  if (base == last) tier = 0
  else if (index(base, last) == 1) tier = 1
  else if (index(base, last) > 0) tier = 2
  else next
  printf "%d\t%06d\t%s\n", tier, length($0), $0
}' |
LC_ALL=C sort -t $'\t' -k1,1n -k2,2n | head -n "$limit" | cut -f3-
