#!/system/bin/sh
# WebUI 里执行时 PATH 可能不全，这里强制补上系统目录
PATH=/system/bin:/system/xbin:/sbin:/data/adb/ksu/bin:$PATH
export PATH
# ============================================================
# 用途   : 应用隐藏管理。列出第三方应用，维护 NoMount 的「排除名单」
# 语义   : NoMount 默认对所有 App 做挂载重定向（=隐藏）；
#          「排除名单」里的 App 不做重定向（=看到真实环境，等于不隐藏）。
#          本工具里打开某 App 的「隐藏」开关 = 把它从排除名单里拿掉。
# 触发   : WebUI 应用页按钮 / 命令行手动调用
# 读写范围:
#   读  /data/adb/modules/nomount/bin/nm            NoMount CLI（内核层增删 UID）
#   读  /data/adb/nomount/.exclusion_list.json      NoMount 持久化排除名单（开机恢复）
#   读写 /data/adb/envkit/apps.tsv                  本地镜像（uid / pkg / label，TAB 分隔）
#   读写 /data/adb/envkit/labels.tsv                应用中文名缓存（pkg / label）
#   写  /data/adb/nomount/.exclusion_list.json      add/del 时重写
# 危险度 : 中。写的是隐藏模块的配置，写坏会让重启后隐藏失效（可重新 add 修复）
# 耗时   : list 约 0.3 秒；add/del 约 0.5 秒
# 依赖命令（逐条说明）:
#   pm list packages -U -3   取第三方应用与 UID（-U 带 uid，-3 只第三方）
#   sed/awk/grep             解析 pm 输出、按 TAB 匹配、拆分单行 JSON
#   /data/adb/modules/nomount/bin/nm uid add|del|list
#                            实时改内核层的排除 UID 集合
#   printf                   拼回 NoMount 的 JSON（uid 必须是字符串）
# ============================================================

ADB=${ADB:-/data/adb}
STATE=$ADB/envkit
TSV=$STATE/apps.tsv
LABELS=$STATE/labels.tsv
NM=/data/adb/modules/nomount/bin/nm
NMJSON=/data/adb/nomount/.exclusion_list.json
TAB=$(printf '\t')

mkdir -p "$STATE" 2>/dev/null
[ -f "$TSV" ] || : > "$TSV"
[ -f "$LABELS" ] || : > "$LABELS"

# 从 NoMount 的 JSON 同步到本地镜像（JSON 是单行，先按 },{ 拆行）
sync_from_json() {
  [ -f "$NMJSON" ] || return 0
  # 末尾补一个换行：JSON 是单行没有行尾换行，read 会丢掉最后一条
  { sed 's/},{/}\
{/g' "$NMJSON" 2>/dev/null | tr -d '[]'; echo; } | while IFS= read -r obj; do
    uid=$(echo "$obj" | sed -n 's/.*"uid":"\([0-9]*\)".*/\1/p')
    [ -n "$uid" ] || continue
    pkg=$(echo "$obj" | sed -n 's/.*"pkg":"\([^"]*\)".*/\1/p')
    lab=$(echo "$obj" | sed -n 's/.*"label":"\([^"]*\)".*/\1/p')
    printf '%s\t%s\t%s\n' "$uid" "$pkg" "$lab"
  done > "$TSV"
}

# 把本地镜像写回 NoMount 的 JSON（uid 必须是字符串，NoMount 开机用 grep 恢复）
write_json() {
  tmp=$NMJSON.tmp
  n=$(grep -c . "$TSV" 2>/dev/null)
  # 镜像为空时不覆盖原文件，避免一次解析失败把开机恢复名单清空
  if [ "${n:-0}" -eq 0 ] && [ -s "$NMJSON" ]; then
    echo "镜像为空，已跳过写入（保护原有名单）"
    return 1
  fi
  printf '[' > "$tmp" || return 1
  sep=""
  while IFS="$TAB" read -r uid pkg lab; do
    [ -n "$uid" ] || continue
    printf '%s{"uid":"%s","label":"%s","pkg":"%s"}' "$sep" "$uid" "$lab" "$pkg" >> "$tmp"
    sep=,
  done < "$TSV"
  printf ']' >> "$tmp"
  # 写前备份，出问题可以直接 mv 回来
  [ -f "$NMJSON" ] && cp -f "$NMJSON" "$NMJSON.bak" 2>/dev/null
  mv -f "$tmp" "$NMJSON" 2>/dev/null && chmod 644 "$NMJSON" 2>/dev/null
  echo "排除名单已写入：$n 条"
}

uid_of() {
  pm list packages -U "$1" 2>/dev/null | sed -n 's/.*uid:\([0-9]*\).*/\1/p' | head -1
}

label_of() {
  l=$(grep -m1 "^$1$TAB" "$LABELS" 2>/dev/null | cut -f2)
  [ -n "$l" ] || l=$(grep -m1 "$TAB$1$TAB" "$TSV" 2>/dev/null | cut -f3)
  echo "$l"
}

cmd_list() {
  sync_from_json
  echo "# 读取 NoMount 排除名单…"
  # 排除名单的 UID 一次性读进变量，避免对每个应用都 grep 一遍（原来要 7 秒）
  EX=" $(cut -f1 "$TSV" 2>/dev/null | tr '\n' ' ') "
  echo "# 拉取第三方应用列表（可能 3-4 秒）…"
  pm list packages -U -3 2>/dev/null | while IFS= read -r line; do
    pkg=$(echo "$line" | sed -n 's/^package:\([^ ]*\).*/\1/p')
    uid=$(echo "$line" | sed -n 's/.*uid:\([0-9]*\).*/\1/p')
    [ -n "$pkg" ] && [ -n "$uid" ] || continue
    ex=0
    case "$EX" in *" $uid "*) ex=1 ;; esac
    lab=""
    # 只有被放行的（在排除名单里的）才去查中文名，其余显示包名就够
    [ "$ex" = "1" ] && lab=$(label_of "$pkg")
    printf '%s\t%s\t%s\t%s\n' "$pkg" "$uid" "$lab" "$ex"
  done
}

cmd_add() {
  [ -x "$NM" ] || { echo "未检测到 NoMount：$NM"; return 1; }
  sync_from_json
  for pkg in "$@"; do
    uid=$(uid_of "$pkg")
    if [ -z "$uid" ]; then echo "跳过（取不到 UID）：$pkg"; continue; fi
    if grep -q "^$uid$TAB" "$TSV" 2>/dev/null; then echo "已在排除名单：$pkg"; continue; fi
    lab=$(label_of "$pkg")
    printf '%s\t%s\t%s\n' "$uid" "$pkg" "$lab" >> "$TSV"
    "$NM" uid add "$uid" >/dev/null 2>&1
    echo "已加入排除名单（=不再隐藏）：$pkg ($uid)"
  done
  write_json
}

cmd_del() {
  [ -x "$NM" ] || { echo "未检测到 NoMount：$NM"; return 1; }
  sync_from_json
  for pkg in "$@"; do
    uid=$(uid_of "$pkg")
    [ -n "$uid" ] || uid=$(grep -m1 "$TAB$pkg$TAB" "$TSV" 2>/dev/null | cut -f1)
    if [ -z "$uid" ]; then echo "找不到：$pkg"; continue; fi
    if ! grep -q "^$uid$TAB" "$TSV" 2>/dev/null; then echo "不在排除名单：$pkg"; continue; fi
    grep -v "^$uid$TAB" "$TSV" > "$TSV.new" 2>/dev/null
    mv -f "$TSV.new" "$TSV"
    "$NM" uid del "$uid" >/dev/null 2>&1
    echo "已移出排除名单（=恢复隐藏）：$pkg ($uid)"
  done
  write_json
}

cmd_label() {
  pkg=$1; shift
  lab="$*"
  [ -n "$pkg" ] && [ -n "$lab" ] || { echo "用法: apps.sh label <包名> <显示名>"; return 1; }
  grep -v "^$pkg$TAB" "$LABELS" > "$LABELS.new" 2>/dev/null
  mv -f "$LABELS.new" "$LABELS"
  printf '%s\t%s\n' "$pkg" "$lab" >> "$LABELS"
  echo "已命名：$pkg = $lab"
}

case "$1" in
  list)  cmd_list ;;
  add)   shift; cmd_add "$@" ;;
  del)   shift; cmd_del "$@" ;;
  label) shift; cmd_label "$@" ;;
  *)
    echo "用法:"
    echo "  apps.sh list                 列出第三方应用与隐藏状态"
    echo "  apps.sh add <包名...>        加入排除名单（=不再隐藏这个 App）"
    echo "  apps.sh del <包名...>        移出排除名单（=恢复隐藏）"
    echo "  apps.sh label <包名> <名称>  给应用设中文名"
    ;;
esac