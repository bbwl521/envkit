#!/system/bin/sh
# WebUI 里执行时 PATH 可能不全，这里强制补上系统目录
PATH=/system/bin:/system/xbin:/sbin:/data/adb/ksu/bin:$PATH
export PATH
# ============================================================
# 用途   : 接管 UID Filter（cq_uid_seccomp）配置：读状态 / 全量保存包名与开关 / 追加包名
# 语义   : 配置首行 enabled=1|0，其余每行一个包名；保存即 apply（自动 force-stop
#          受影响包，下次启动带 seccomp 过滤器）。Maple 不要加进来（它会交叉验证抓过滤器）
# 子命令 : status 只读状态 | set <0|1> <包名...> 全量覆盖 | add <包名...> 追加去重
#          | on / off 只切总开关（保留包名）
# 触发   : WebUI「UID」页按钮 / 恢复脚本 stage2
# 读写范围:
#   读   /data/adb/modules/cq_uid_seccomp/control.sh  官方配置脚本（status/save）
#   读   /data/adb/cq_uid_seccomp/config              当前配置（off/on 时保留包名）
#   写   由 control.sh save 写 /data/adb/cq_uid_seccomp/config 与模块目录 config
# 危险度 : 中。写错包名格式会被 control.sh validate 拒绝（原配置保留）
# 耗时   : status <0.1s；set 约 0.5s（含 force-stop）
# 依赖命令（逐条说明）:
#   sh control.sh status          输出 JSON：enabled/packages/version
#   head/tail                     取首行开关 / 其余包名行
#   printf | base64 | tr -d '\n'  拼配置并编码（control.sh save 收 base64）
#   sh control.sh save <b64> apply  校验+落盘+停受影响包
# ============================================================
C=/data/adb/modules/cq_uid_seccomp/control.sh
CFG=/data/adb/cq_uid_seccomp/config
[ -f "$C" ] || { echo "未安装 UID Filter 模块（cq_uid_seccomp）"; exit 1; }

cur_pkgs() { tail -n +2 "$CFG" 2>/dev/null | grep -v '^$'; }

case "$1" in
  status)
    sh "$C" status
    ;;
  set)
    # $2=1|0 开关；$3...=包名全量列表
    en=$2; shift 2
    case "$en" in 0|1) ;; *) echo "开关只能是 0 或 1"; exit 1 ;; esac
    cfg="enabled=$en"
    for p in "$@"; do
      case "$p" in
        [A-Za-z_]*) cfg="$cfg
$p" ;;
        *) echo "非法包名：$p"; exit 1 ;;
      esac
    done
    b64=$(printf '%s\n' "$cfg" | base64 | tr -d '\n')
    sh "$C" save "$b64" apply
    ;;
  on|off)
    en=1; [ "$1" = off ] && en=0
    b64=$( { echo "enabled=$en"; cur_pkgs; } | base64 | tr -d '\n' )
    sh "$C" save "$b64" apply
    ;;
  add)
    # 在现有名单后面追加包名（去重、保留原开关），用于「全机扫描后一键加入」
    shift
    [ $# -eq 0 ] && { echo "缺少包名"; exit 1; }
    en=1; head -n 1 "$CFG" 2>/dev/null | grep -q 'enabled=0' && en=0
    list=$( { cur_pkgs; for p in "$@"; do echo "$p"; done; } | awk 'NF && !seen[$0]++' )
    cfg="enabled=$en"
    for p in $list; do cfg="$cfg
$p"; done
    b64=$(printf '%s\n' "$cfg" | base64 | tr -d '\n')
    sh "$C" save "$b64" apply
    ;;
  *)
    echo "用法: uidfilter.sh status | set <0|1> <包名...> | add <包名...> | on | off"
    ;;
esac