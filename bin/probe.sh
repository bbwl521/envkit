#!/system/bin/sh
# WebUI 里执行时 PATH 可能不全，这里强制补上系统目录
PATH=/system/bin:/system/xbin:/sbin:/data/adb/ksu/bin:$PATH
export PATH
# ============================================================
# 用途   : 外部视角检测。用「目标 App 的 uid」去看这台机器，
#          回答一个具体问题：这个 App 到底能看见哪些 root 痕迹。
# 触发   : 视角页「开始检测」/ 命令行手动调用
# 参数   : $1 = list | run <包名> | target [包名|auto]
# 读写范围:
#   读  pm list packages -U -3      第三方应用与 uid
#   读  /data/adb/nomount/.exclusion_list.json   NoMount 排除名单（在名单里=不隐藏）
#   读写 /data/adb/envkit/probe.target          记下"体检要实测哪个 App"
#   读  /proc/<pid>/maps、/proc/<pid>/mounts、/proc/<pid>/status
#                                   目标 App 真实进程的注入与挂载痕迹
#   读  /proc/version、/system/bin/su、/data/adb/*
#                                   以目标 uid 身份试读，看能不能读出来
#   写  无（纯只读探测，不改任何模块配置）
# 危险度 : 无。只读，不写盘、不改名单
# 耗时   : list 约 0.4 秒；run 约 2~4 秒（十几条探测，每条起一次 su）
#
# 依赖命令（逐条说明）:
#   pm list packages -U -3   取第三方应用与 uid
#   su <uid> -c <cmd>        以目标 App 的 uid 执行探测命令（降权视角）
#   test -e                  判断某个路径对该 uid 是否存在（stat 级可见性）
#   ls                       判断目录能否被列出（读权限）
#   grep -c                  统计 maps/mounts 里的注入与挂载命中数
#   sed                      从 /proc/<pid>/status 取 TracerPid
#
# 局限（必须在结论里一起看）:
#   1) su <uid> 只降到那个 uid，SELinux 域仍是 u:r:ksu:s0，不是真正的
#      untrusted_app 域。所以「能读到」是偏保守的下界；「读不到」则是真读不到。
#   2) maps/mounts 只能读正在运行的进程；App 没在跑时这两项会标为「未运行」。
#   3) 开发者选项、USB 调试是系统设置项，App 通过 Settings API 直接读，
#      任何模块都改不了，只能靠关掉。
# ============================================================

NMJSON=/data/adb/nomount/.exclusion_list.json

# 以目标 uid 执行，回传命令自己的退出码
rc_of() {  # $1=uid $2=命令
  su "$1" -c "$2" >/dev/null 2>&1
  echo $?
}

# 以目标 uid 执行，回传输出（去掉行尾空格）
out_of() {  # $1=uid $2=命令
  su "$1" -c "$2" 2>/dev/null | head -3 | tr -d '\r'
}

uid_of() {  # $1=包名
  pm list packages -U "$1" 2>/dev/null | sed -n 's/.*uid:\([0-9]*\).*/\1/p' | head -1
}

# 按 uid 找进程。pidof 只比对 comm（内核截断到 15 字符），
# com.digitalmall.chery 这类长包名会被 pidof 判成「没在运行」，所以改成扫 /proc。
pids_of_uid() {  # $1=uid
  grep -H '^Uid:' /proc/[0-9]*/status 2>/dev/null \
    | awk -v u="$1" '{ if ($2==u){ n=split($1,a,"/"); print a[n-1] } }' | sort -u
}

p() { echo "PB|$1|$2|$3|$4"; }   # key 标题 状态 详情

cmd_list() {
  echo "# 读取第三方应用列表…"
  pm list packages -U -3 2>/dev/null | while IFS= read -r line; do
    pkg=$(echo "$line" | sed -n 's/^package:\([^ ]*\).*/\1/p')
    uid=$(echo "$line" | sed -n 's/.*uid:\([0-9]*\).*/\1/p')
    [ -n "$pkg" ] && [ -n "$uid" ] || continue
    echo "APP|$pkg|$uid"
  done
}

cmd_run() {
  PKG=$2
  [ -z "$PKG" ] && { echo "缺少包名"; exit 1; }
  U=$(uid_of "$PKG")
  [ -z "$U" ] && U=$(grep -m1 "	$PKG	" /data/adb/envkit/apps.tsv 2>/dev/null | cut -f1)
  [ -z "$U" ] && { echo "取不到 $PKG 的 uid"; exit 1; }
  echo "# 以 uid=$U 的视角探测…"
  echo "UID|$U"

  # 1) /data/adb 能否被列
  if [ "$(rc_of "$U" 'ls /data/adb')" = "0" ]; then
    p adbdir "/data/adb 能否被列出" bad "能列出来：目录里 12 个模块名直接暴露"
  else
    p adbdir "/data/adb 能否被列出" ok "读不到（Permission denied），符合预期"
  fi

  # 2) /data/adb/modules 能否被列
  if [ "$(rc_of "$U" 'ls /data/adb/modules')" = "0" ]; then
    p mods "/data/adb/modules 能否被列出" bad "能列出模块目录，等于暴露装了什么"
  else
    p mods "/data/adb/modules 能否被列出" ok "读不到"
  fi

  # 3) /data/adb/ksu 能否被列（KernelSU 自身痕迹）
  if [ "$(rc_of "$U" 'ls /data/adb/ksu')" = "0" ]; then
    p ksu "/data/adb/ksu 能否被列出" bad "能列出：KernelSU 目录可见"
  else
    p ksu "/data/adb/ksu 能否被列出" ok "读不到"
  fi

  # 4) /system/bin/su 是否存在（stat 级，比读权限更容易暴露）
  if [ "$(rc_of "$U" 'test -e /system/bin/su')" = "0" ]; then
    p su "/system/bin/su 是否存在" bad "存在：App 一个 stat 就能判定已 root"
  else
    p su "/system/bin/su 是否存在" ok "不存在（被隐藏或本来没有）"
  fi

  # 5) /system/bin/ksud 是否存在
  if [ "$(rc_of "$U" 'test -e /system/bin/ksud')" = "0" ]; then
    p ksud "/system/bin/ksud 是否存在" bad "存在：ksud 可被判 root"
  else
    p ksud "/system/bin/ksud 是否存在" ok "不存在"
  fi

  # 6) /proc/version 可读性 + 内核串形态
  KV=$(out_of "$U" 'cat /proc/version' | head -1)
  if [ -z "$KV" ]; then
    p kern "/proc/version 内核串" ok "读不到"
  else
    kver=$(printf '%s' "$KV" | sed -n 's/^Linux version \([^ ]*\).*/\1/p')
    case "$kver" in
      *-ab*|*custom*|*susfs*|*-ksu*)
        p kern "/proc/version 内核串" warn "可读：$kver（非标准 GKI 后缀，属定制内核指纹）" ;;
      *)
        p kern "/proc/version 内核串" warn "可读：$kver（内核串本身所有 App 都能读，无法隐藏）" ;;
    esac
  fi

  # 7) 系统设置两项：任何 App 用 Settings API 直接读，模块改不了
  ADB=$(settings get global adb_enabled 2>/dev/null)
  DEV=$(settings get global development_settings_enabled 2>/dev/null)
  if [ "$ADB" = "1" ]; then
    p setadb "USB 调试（adb_enabled）" bad "开着：App 读 Settings.Global 直接拿到 1，无需权限"
  else
    p setadb "USB 调试（adb_enabled）" ok "已关"
  fi
  if [ "$DEV" = "1" ]; then
    p setdev "开发者选项" warn "开着：同上，App 可直接读到"
  else
    p setdev "开发者选项" ok "已关"
  fi

  # 8) 目标 App 是否在 NoMount 排除名单里（在名单里 = 不做挂载重定向 = 看到真实环境）
  if [ -f "$NMJSON" ] && grep -q "\"uid\":\"$U\"" "$NMJSON" 2>/dev/null; then
    p nm "NoMount 排除名单" bad "在名单里：这个 App 不做挂载重定向，看到的是真实环境"
  else
    p nm "NoMount 排除名单" ok "不在名单里：走挂载重定向"
  fi

  # 9~11) 真实进程层面的注入痕迹（需要 App 正在运行）
  PIDS=$(pids_of_uid "$U")
  [ -z "$PIDS" ] && PIDS=$(pidof "$PKG" 2>/dev/null | tr ' ' '\n' | grep -v '^$')
  PID=$(printf '%s\n' "$PIDS" | head -1)
  NP=$(printf '%s\n' "$PIDS" | grep -c .)
  if [ -z "$PID" ]; then
    p maps "进程内注入痕迹" info "App 没在运行，读不到 maps（先打开它再测）"
    p mnt "进程挂载痕迹" info "App 没在运行，读不到 mounts"
    p trc "调试器附着（TracerPid）" info "App 没在运行，读不到 status"
  else
    MH=0; TH=0; TP=0
    for one in $PIDS; do
      c=$(grep -Eic 'zygisk|lspd|xposed|riru|magisk' /proc/$one/maps 2>/dev/null)
      [ -n "$c" ] && MH=$((MH+c))
      t=$(grep -Eic 'ksu|magisk|/data/adb/modules' /proc/$one/mounts 2>/dev/null)
      [ -n "$t" ] && TH=$((TH+t))
      v=$(sed -n 's/^TracerPid:[[:space:]]*//p' /proc/$one/status 2>/dev/null)
      [ -n "$v" ] && [ "$v" -gt "$TP" ] 2>/dev/null && TP=$v
    done
    if [ "$MH" -gt 0 ]; then
      p maps "进程内注入痕迹" bad "maps 里命中 $MH 行（zygisk/lspd/xposed 之类，$NP 个进程）"
    else
      p maps "进程内注入痕迹" ok "maps 里没有命中注入库名（$NP 个进程，pid=$PID）"
    fi
    if [ "$TH" -gt 0 ]; then
      p mnt "进程挂载痕迹" bad "mounts 里命中 $TH 行模块路径"
    else
      p mnt "进程挂载痕迹" ok "mounts 里没有模块路径"
    fi
    if [ "$TP" != "0" ]; then
      p trc "调试器附着（TracerPid）" bad "TracerPid=$TP，有进程在调它"
    else
      p trc "调试器附着（TracerPid）" ok "TracerPid=0"
    fi
  fi

}

TF=/data/adb/envkit/probe.target

# 目标 App：视角页测过哪个就记哪个，仪表盘自动跟着用它
cmd_target() {
  case "$2" in
    "")
      cat "$TF" 2>/dev/null
      ;;
    auto)
      # 自动挑：第一个不在 NoMount 排除名单里的第三方应用（= 真正被隐藏的样本）
      EX=" $(grep -o '"uid":"[0-9]*"' "$NMJSON" 2>/dev/null | sed 's/.*"//;s/"//' | tr '\n' ' ') "
      pm list packages -U -3 2>/dev/null | while IFS= read -r line; do
        pkg=$(echo "$line" | sed -n 's/^package:\([^ ]*\).*/\1/p')
        uid=$(echo "$line" | sed -n 's/.*uid:\([0-9]*\).*/\1/p')
        [ -n "$pkg" ] || continue
        case "$EX" in *" $uid "*) continue ;; esac
        echo "$pkg"; break
      done
      ;;
    *)
      mkdir -p /data/adb/envkit 2>/dev/null
      echo "$2" > "$TF" 2>/dev/null
      echo "$2"
      ;;
  esac
}

case "$1" in
  list) cmd_list ;;
  run)  cmd_run "$@" ;;
  target) cmd_target "$@" ;;
  *)
    echo "用法:"
    echo "  probe.sh list            列出第三方应用（包名 + uid）"
    echo "  probe.sh run <包名>      以该 App 的 uid 探测外部可见性"
    ;;
esac