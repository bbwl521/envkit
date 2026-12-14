#!/system/bin/sh
# WebUI 里执行时 PATH 可能不全，这里强制补上系统目录
PATH=/system/bin:/system/xbin:/sbin:/data/adb/ksu/bin:$PATH
export PATH
# ============================================================
# 用途   : getpriority 侧信道监测（只读）。回答三个问题：
#            1) UID 过滤的 seccomp 过滤器有没有真的装在这个 App 的进程上
#            2) 这个 App 自己有没有 getpriority 探针能力（静态指纹）
#            3) 全机现在有多少 uid 能被「问话」——有进程、但查不到包名
# 触发   : 视角页 getpriority 区块 / 手动 sh gprio.sh <子命令>
# 参数   : $1 = live <包名> | sweep | cap <包名>
# 读写范围:
#   读  pm list packages -U                 包名↔uid 映射
#   读  ps -A -o PID,UID                    该 uid 有哪些 pid
#   读  /proc/<pid>/status 的 Seccomp_filters
#                                           这个 App 每个进程装了几层 seccomp
#   读  /data/adb/cq_uid_seccomp/config     UID 过滤的开关与名单（首行 enabled=）
#   读  APK 里的 classes*.dex / lib/*/*.so  静态找 getpriority 字样
#   写  /data/local/tmp/ek_gprio/           解压临时目录，跑完即删
#   写  /data/local/tmp/ek_gprio_*.txt      普查中间文件，每次覆盖
#   改  无（不碰任何模块配置、不 attach 任何进程）
# 危险度 : 无。纯只读探测
# 耗时   : live <0.5s；sweep 1~2s；cap 3~10s（要解压 APK）
#
# 依赖命令（逐条说明）:
#   pm list packages -U          取包名对应的 uid
#   ps -A -o PID,UID             列进程，按 uid 筛出该 App 的全部 pid
#   sed 读 Seccomp_filters       1 = 只有系统那层；2 = 多装了一层（模块生效）
#   grep -H 扫 /proc/*/status    一次性收集全机进程的 uid
#   awk 做集合差                「有进程」减去「查得到包名」= 能被问话的 uid
#   unzip -o                   把 APK 里的 dex 与 so 解到临时目录
#   grep -a -l getpriority       在二进制里找符号名/字符串
#
# 局限（结论必须一起看）:
#   1) Seccomp_filters=2 只证明「装了第二层过滤器」，不证明它拦的就是
#      getpriority；反过来 =1 说明这一层压根没装上，是最硬的证据。
#   2) 同一 App 的多个进程可能只有一部分装上（后 fork 的子进程会漏）。
#   3) 静态指纹看不到「直接发 syscall 141」的写法，也看不进加固壳；
#      命中只代表「有这个能力」，不代表它真的在用。
#   4) 本机改不了「监听别的 App 发起的系统调用」——那只能 ptrace，会留
#      TracerPid，对检测类 App 绝对不能用。
# ============================================================
K=/data/adb/modules/envkit
[ -d "$K" ] || K=/data/adb/modules_update/envkit
CFG=/data/adb/cq_uid_seccomp/config
TMPD=/data/local/tmp/ek_gprio
MAP=/data/local/tmp/ek_gprio_map.txt
LIVE=/data/local/tmp/ek_gprio_live.txt
HIT=/data/local/tmp/ek_gprio_hit.txt
SCAND=/data/adb/envkit

p() { echo "PB|$1|$2|$3|$4"; }   # key 标题 状态 详情

uid_of() { pm list packages -U "$1" 2>/dev/null | sed -n 's/.*uid:\([0-9]*\).*/\1/p' | head -1; }
# 按 uid 找进程：ps 的输出字段在 WebUI 那套环境里不稳，pidof 只认 15 字符 comm，
# 所以直接扫 /proc/<pid>/status 的 Uid 行（和 sweep 用同一套判据）
pids_of_uid() {  # $1=uid
  grep -H '^Uid:' /proc/[0-9]*/status 2>/dev/null \
    | awk -v u="$1" '{ if ($2==u){ n=split($1,a,"/"); print a[n-1] } }' | sort -u
}

# ---------- 单 App：名单 + 过滤器实际装载 ----------
cmd_live() {
  PKG=$2
  [ -z "$PKG" ] && { echo "缺少包名"; exit 1; }
  U=$(uid_of "$PKG")
  [ -z "$U" ] && { echo "取不到 $PKG 的 uid"; exit 1; }
  echo "UID|$U"

  # 1) 名单状态：首行是总开关，其余每行一个包名
  INLIST=0
  EN=$(head -n 1 "$CFG" 2>/dev/null)
  if [ -z "$EN" ]; then
    p gplist "UID 过滤名单" info "读不到模块配置（未安装或未初始化）"
  elif tail -n +2 "$CFG" 2>/dev/null | grep -qx "$PKG"; then
    INLIST=1
    if [ "$EN" = "enabled=1" ]; then
      p gplist "UID 过滤名单" ok "在名单里，总开关开着：进程启动时先装过滤器"
    else
      p gplist "UID 过滤名单" warn "在名单里，但总开关是 enabled=0：现在不起作用"
    fi
  else
    p gplist "UID 过滤名单" info "不在名单里：getpriority 问它照常应声，本该 1 层"
  fi

  # 2) 过滤器层数：1=只有系统那层，2=模块又加了一层
  #    结论要看上下文：在名单里却没 2 层是问题；不在名单里而 2 层也别有原因
  PIDS=$(pids_of_uid "$U")
  if [ -z "$PIDS" ]; then
    p gpsec "过滤器装载" info "App 没在运行：先打开它再测（过滤器只在进程启动时装）"
    return
  fi
  NP=$(printf '%s\n' "$PIDS" | grep -c .)
  PRE=""
  TOT=0; TWO=0; MISS=""
  for one in $PIDS; do
    n=$(sed -n 's/^Seccomp_filters:[[:space:]]*//p' /proc/$one/status 2>/dev/null)
    [ -z "$n" ] && continue
    TOT=$((TOT+1))
    if [ "$n" -ge 2 ] 2>/dev/null; then TWO=$((TWO+1)); else MISS="$MISS$one "; fi
  done
  if [ "$TOT" = "0" ]; then
    p gpsec "过滤器装载" info "读不到进程状态"
  elif [ "$INLIST" = "1" ]; then
    if [ "$TWO" = "$TOT" ]; then
      p gpsec "过滤器装载" ok "$PRE$TWO/$TOT 个进程看到第二层：过滤器大概率已生效"
    elif [ "$TWO" -gt 0 ]; then
      p gpsec "过滤器装载" warn "$PRE只有 $TWO/$TOT 看到第二层，漏的 pid：$MISS"
    else
      p gpsec "过滤器装载" warn "${PRE}0/$TOT 看到第二层（$NP 个进程）：可能没生效，也可能本版本不增计数——用检测器复测确认"
    fi
  else
    if [ "$TWO" = "0" ]; then
      p gpsec "过滤器装载" ok "$PRE$TOT 个进程都只有系统那层，符合「不在名单」"
    else
      p gpsec "过滤器装载" warn "$PRE$TWO/$TOT 个进程多了一层过滤器——不是 UID 过滤加的，查别的模块"
    fi
  fi
}

# ---------- 全机普查：有进程但查不到包名的 uid ----------
cmd_sweep() {
  pm list packages -U 2>/dev/null | sed -n 's/^package:\([^ ]*\) uid:\([0-9]*\).*/\2\t\1/p' > "$MAP"
  grep -H '^Uid:' /proc/[0-9]*/status 2>/dev/null \
    | sed 's/.*Uid:[[:space:]]*//' | awk '{print $1}' | sort -u \
    | awk '$1>=10000 && $1<=19999' > "$LIVE"
  awk -F'\t' 'NR==FNR{k[$1]=1;next} !($1 in k){print $1}' "$MAP" "$LIVE" > "$HIT"

  NU=$(wc -l < "$HIT" | tr -d ' ')
  NT=$(wc -l < "$LIVE" | tr -d ' ')
  if [ "$NU" = "0" ]; then
    p gpswp "全机应声者" ok "0 个：$NT 个有进程的 uid 都查得到包名，没有被问话的缺口"
  else
    UIDS=$(head -6 "$HIT" | tr '\n' ' ')
    p gpswp "全机应声者" bad "$NU 个 uid 有进程但查不到包名：$UIDS（getpriority 一问就应声，包名对不上即命中）"
  fi
  rm -f "$MAP" "$LIVE" "$HIT"
}

# ---------- 静态指纹：APK 里有没有 getpriority ----------
cmd_cap() {
  PKG=$2
  [ -z "$PKG" ] && { echo "缺少包名"; exit 1; }
  APK=$(pm path "$PKG" 2>/dev/null | head -1 | sed 's/^package://')
  [ -z "$APK" ] && { p gcap "getpriority 能力（静态）" info "找不到 APK 路径（系统应用或已卸载）"; return; }
  rm -rf "$TMPD"; mkdir -p "$TMPD" 2>/dev/null
  unzip -o -q "$APK" 'classes*.dex' 'lib/*/*.so' -d "$TMPD" 2>/dev/null
  LIST=$(grep -ral 'getpriority' "$TMPD" 2>/dev/null)
  DEXF=$(printf '%s\n' "$LIST" | grep '\.dex$' | sed "s#$TMPD/##")
  SOF=$(printf '%s\n' "$LIST" | grep '\.so$' | sed "s#$TMPD/##")
  DN=$(printf '%s' "$DEXF" | grep -c . 2>/dev/null)
  SN=$(printf '%s' "$SOF" | grep -c . 2>/dev/null)
  # dex 命中才算强信号（Java 侧自己写探针）；只有 so 命中多半是三方 SDK 自带的符号
  if [ "${DN:-0}" -gt 0 ]; then
    D1=$(printf '%s\n' "$DEXF" | head -2 | tr '\n' ' ')
    p gcap "getpriority 能力" warn "dex 命中 $DN 个、so 命中 ${SN:-0} 个：$D1（Java 侧有探针写法）"
  elif [ "${SN:-0}" -gt 0 ]; then
    S1=$(printf '%s\n' "$SOF" | head -3 | tr '\n' ' ')
    p gcap "getpriority 能力" info "只有 $SN 个 so 命中：$S1（三方 SDK 常见，参考价值低）"
  else
    p gcap "getpriority 能力" ok "dex 与 so 里都没有 getpriority 字样"
  fi
  rm -rf "$TMPD"
}

# ---------- 显式拉起目标 App（只在用户点按钮时跑，绝不自动拉起） ----------
cmd_open() {
  PKG=$2
  [ -z "$PKG" ] && { echo "缺少包名"; exit 1; }
  monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  i=0
  while [ "$i" -lt 8 ]; do
    U=$(uid_of "$PKG")
    [ -n "$(pids_of_uid "$U")" ] && { p gpose "拉起" ok "$PKG 已启动"; return; }
    sleep 1
    i=$((i+1))
  done
  p gpose "拉起" warn "8 秒内没起来，手动打开一下"
}

# ---------- 全机静态扫描：后台开跑 + 多路并行 + 轮询取结果 ----------
# 为什么拆三步：WebUI 的 ksu.exec 是一次性阻塞调用，串行扫 80 多个 APK 要 50 秒以上，
# 界面就得干等。改成「起一个后台活儿 → 立刻返回 → 界面每 2 秒问一次进度」，
# 干活的那层再按 CPU 核数（最多 4 路）切片跑，墙钟时间压到 1/3 左右。
scan_part() {  # $1=包名清单 $2=输出文件
  : > "$2"
  while IFS= read -r pk; do
    [ -z "$pk" ] && continue
    a=$(pm path "$pk" 2>/dev/null | head -1 | sed 's/^package://')
    [ -z "$a" ] && continue
    # 单个 APK 最多 20 秒，防止某个巨型包把整轮拖死
    n=$(timeout 20 sh -c "unzip -p '$a' 'classes*.dex' 2>/dev/null | grep -c getpriority")
    [ -z "$n" ] && n=0
    [ "$n" -gt 0 ] && echo "$pk|$n" >> "$2"
  done < "$1"
}

cmd_scan_worker() {
  W=$(nproc 2>/dev/null)
  case "$W" in ''|*[!0-9]*) W=4 ;; esac
  [ "$W" -gt 4 ] && W=4
  [ "$W" -lt 2 ] && W=2
  rm -rf "$TMPD"; mkdir -p "$TMPD"
  pm list packages -3 2>/dev/null | sed 's/^package://' | sort > "$TMPD/list"
  T=$(wc -l < "$TMPD/list" | tr -d ' ')
  i=0
  while [ "$i" -lt "$W" ]; do
    awk -v w="$W" -v i="$i" 'NR%w==i' "$TMPD/list" > "$TMPD/p$i"
    i=$((i+1))
  done
  i=0
  while [ "$i" -lt "$W" ]; do
    scan_part "$TMPD/p$i" "$TMPD/o$i" &
    i=$((i+1))
  done
  wait
  mkdir -p "$SCAND"
  cat "$TMPD"/o* 2>/dev/null | sort > "$SCAND/scan.out"
  echo "$T $W $(wc -l < "$SCAND/scan.out" | tr -d ' ')" > "$SCAND/scan.done"
  rm -rf "$TMPD"
  rm -f "$SCAND/scan.pid"
}

cmd_scan_start() {
  mkdir -p "$SCAND"
  if [ -f "$SCAND/scan.pid" ]; then
    P=$(cat "$SCAND/scan.pid" 2>/dev/null)
    if [ -n "$P" ] && kill -0 "$P" 2>/dev/null; then
      p gpscan "全机静态扫描" info "已经在跑了，等它出结果就行"
      return
    fi
  fi
  rm -f "$SCAND/scan.out" "$SCAND/scan.done"
  setsid /system/bin/sh "$0" _scan >/dev/null 2>&1 &
  echo $! > "$SCAND/scan.pid"
  p gpscan "全机静态扫描" info "已在后台并行开跑，可以离开这页"
}

cmd_scan_show() {
  if [ -f "$SCAND/scan.done" ]; then
    read -r T W H < "$SCAND/scan.done"
    while IFS='|' read -r pk n; do
      [ -n "$pk" ] && p gpscan "$pk" warn "$n"
    done < "$SCAND/scan.out"
    p gpsum "全机静态扫描" ok "扫了 $T 个第三方应用，$H 个 dex 命中（$W 路并行）"
    return
  fi
  if [ -f "$SCAND/scan.pid" ] && kill -0 "$(cat "$SCAND/scan.pid" 2>/dev/null)" 2>/dev/null; then
    p gpscan "全机静态扫描" info "并行扫描中…"
  else
    p gpscan "全机静态扫描" info "没有正在跑的扫描，点按钮开始"
  fi
}

case "$1" in
  live)    cmd_live "$@" ;;
  sweep)   cmd_sweep ;;
  cap)     cmd_cap "$@" ;;
  open)    cmd_open "$@" ;;
  _scan)   cmd_scan_worker ;;
  scanall)
    case "$2" in
      show) cmd_scan_show ;;
      *)    cmd_scan_start ;;
    esac
    ;;
  *)
    echo "用法:"
    echo "  gprio.sh live <包名>   UID 过滤名单状态 + 过滤器实际装载层数"
    echo "  gprio.sh sweep         全机「有进程但查不到包名」普查"
    echo "  gprio.sh cap <包名>    APK 内 getpriority 静态指纹"
    echo "  gprio.sh open <包名>   拉起该 App（只在界面点按钮时调用）"
    echo "  gprio.sh scanall       后台并行扫描全机 dex，立刻返回"
    echo "  gprio.sh scanall show  取扫描结果（未完成时返回进行中）"
    ;;
esac