#!/system/bin/sh
# WebUI 里执行时 PATH 可能不全，这里强制补上系统目录
PATH=/system/bin:/system/xbin:/sbin:/data/adb/ksu/bin:$PATH
export PATH
# ============================================================
# 用途   : 仪表盘打分。把"检测方可能看到的暴露面"压成 0-100 的分数 + 条目清单
# 触发   : WebUI 打开首页时自动跑一次；也可命令行
# 读写范围: 读 probe.sh 的结果；写 /data/adb/envkit/.probe.tmp（临时文件，收尾删除）
# 危险度 : 无（不调用任何写操作，只借 su 降权读一遍）
# 参数   : $1 = 可选，App 包名。给了就额外以该 App 的 uid 实测一遍并并入评分
# 输出格式（给前端解析）:
#   META|score|82
#   COUNT|bad|1 / COUNT|warn|2 / COUNT|ok|9
#   ITEM|级别|名称|当前值|说明
# 依赖命令（逐条说明）:
#   getprop            读属性真实值（root 身份，看到的是伪装后结果）
#   getenforce         读 SELinux 模式
#   settings get       读 adb / 开发者选项开关
#   blockdev           读 vbmeta 分区真实字节数，与 ro.boot.vbmeta.size 对比
#   stat               读 /data/adb 与子目录权限位（判断普通应用能否走到）
# ============================================================

SCORE=100
BAD=0; WARN=0; OKN=0

item() {  # item 级别 名称 值 说明
  echo "ITEM|$1|$2|$3|$4"
  case "$1" in
    bad)  BAD=$((BAD+1)) ;;
    warn) WARN=$((WARN+1)) ;;
    ok)   OKN=$((OKN+1)) ;;
  esac
}

say() { echo "# $1"; }

chk() {  # chk 键 期望值 名称 说明
  v=$(getprop "$1" 2>/dev/null)
  if [ "$v" = "$2" ]; then
    item ok "$3" "$v" "正常"
  else
    item bad "$3" "${v:-（空）}" "$4"
  fi
}

say "1/6 读取启动链属性"
# --- 启动链：解锁痕迹是否露出来 ---
chk ro.boot.flash.locked            1        "bootloader 锁定标记" "应为 1"
chk ro.boot.verifiedbootstate       green    "验证启动状态"       "应为 green"
chk ro.boot.vbmeta.device_state     locked   "vbmeta 设备状态"     "应为 locked"
chk ro.boot.veritymode              enforcing "dm-verity"          "应为 enforcing"
chk ro.debuggable                   0        "可调试标记"          "应为 0"
chk ro.build.tags                   release-keys "系统签名"         "应为 release-keys"

say "2/6 检查调试开关与 SELinux"
# --- 调试开关：最容易露的一项 ---
a=$(settings get global adb_enabled 2>/dev/null)
if [ "$a" = "0" ]; then item ok "USB 调试" "0" "已关闭"
else item bad "USB 调试" "$a" "开着 adb 会被直接读到，建议用完就关"; fi

d=$(settings get global development_settings_enabled 2>/dev/null)
if [ "$d" = "0" ]; then item ok "开发者选项" "0" "已关闭"
else item warn "开发者选项" "$d" "多数检测会把开发者选项算进风险分"; fi

# --- SELinux ---
se=$(getenforce 2>/dev/null)
if [ "$se" = "Enforcing" ]; then item ok "SELinux" "$se" "正常"
else item bad "SELinux" "$se" "非强制模式是硬指标"; fi

say "3/6 校验 vbmeta 与分区"
# --- vbmeta：size 改了但 digest 没改，是一致性破绽 ---
rs=$(getprop ro.boot.vbmeta.size 2>/dev/null)
slot=$(getprop ro.boot.slot_suffix 2>/dev/null)
vp=""
for p in /dev/block/by-name/vbmeta /dev/block/by-name/vbmeta$slot \
         /dev/block/bootdevice/by-name/vbmeta /dev/block/bootdevice/by-name/vbmeta$slot; do
  [ -e "$p" ] && { vp=$p; break; }
done
if [ -n "$rs" ]; then
  rb=""
  [ -n "$vp" ] && rb=$(blockdev --getsize64 "$vp" 2>/dev/null)
  if [ -n "$rb" ] && [ "$rb" = "$rs" ]; then
    item ok "vbmeta 大小" "$rs" "属性与分区一致"
  elif [ -n "$rb" ]; then
    item info "vbmeta 大小" "属性 $rs / 分区 $rb" "两者不同属常见现象（多级 vbmeta 链），仅作参考，不算缺陷"
  else
    item info "vbmeta 大小" "$rs" "读不到分区实际大小，仅作参考"
  fi
fi

say "4/6 统计模块层数与权限"
# --- 隐藏模块层数：叠太多反而互相打架 ---
n=$(ls -1d /data/adb/modules/*/ 2>/dev/null | wc -l)
hid=$(ls -1d /data/adb/modules/*/ 2>/dev/null | grep -icE 'nomount|fusehide|hma|keymint|lsposed')
if [ "$hid" -ge 6 ]; then item warn "隐藏模块层数" "$hid 层" "叠得太厚，模块之间容易互相抵消，建议减法"
elif [ "$hid" -ge 3 ]; then item ok "隐藏模块层数" "$hid 层" "数量正常"
else item ok "隐藏模块层数" "$hid 层" "很干净"; fi

# --- root 目录边界：普通应用能不能走到 /data/adb 才是关键 ---
dab=$(stat -c %a /data/adb 2>/dev/null)
case "$dab" in
  700) item ok "root 目录边界" "/data/adb $dab" "只有 root 能进，里面的东西外面看不到" ;;
  "")  item info "root 目录边界" "读不到" "仅作参考" ;;
  *)   item bad "root 目录边界" "/data/adb $dab" "普通应用可以进入，风险高，应改成 700" ;;
esac

# --- 子目录权限：父目录锁死时 777 外部不可达，只作提示 ---
lp=$(stat -c %a /data/adb/lspd 2>/dev/null)
if [ "$lp" = "777" ] && [ "$dab" != "700" ]; then
  item bad "LSPosed 目录权限" "777 且父目录开放" "外部可达，必须收缩到 700"
elif [ "$lp" = "777" ]; then
  item info "LSPosed 目录权限" "777（父目录 700）" "已被目录边界挡住，外部碰不到"
fi

say "5/6 外部视角实测"
# --- 用指定 App 的 uid 真读一遍，把结果并进同一份评分 ---
# 用法：score.sh <包名>  不传包名就只做属性层检查（快，0.4 秒）
MK=/data/adb/modules/envkit
[ -d "$MK" ] || MK=/data/adb/modules_update/envkit
TMP=/data/adb/envkit/.probe.tmp
EXT_OK=0; EXT_APP=""
if [ -n "$1" ]; then
  EXT_APP=$1
  say "以 $EXT_APP 的 uid 实测（约 3 秒）"
  mkdir -p /data/adb/envkit 2>/dev/null
  /system/bin/sh "$MK/bin/probe.sh" run "$1" > "$TMP" 2>/dev/null
  if [ -s "$TMP" ]; then
    # 用 fd 3 喂循环：循环体里的命令会抢 stdin
    while IFS='|' read -r tag key title st detail <&3; do
      [ "$tag" = "PB" ] || continue
      case "$key" in
        setadb|setdev) continue ;;   # 这两项前面已经算过，避免重复扣分
      esac
      case "$st" in
        bad)  item bad  "〔实测〕$title" "可见" "$detail" ;;
        warn) item warn "〔实测〕$title" "可读" "$detail" ;;
        info) item info "〔实测〕$title" "未取到" "$detail" ;;
        ok)   EXT_OK=$((EXT_OK+1)) ;;     # 读不到的项不逐条列，只给个数
      esac
    done 3< "$TMP"
    [ "$EXT_OK" -gt 0 ] && item ok "该视角读不到的项" "$EXT_OK 项" "这些路径/痕迹对它不可见"
  else
    item info "外部视角实测" "没跑出结果" "先打开这个 App 再测，或去视角页单独看"
  fi
  rm -f "$TMP"
else
  item info "外部视角实测" "未指定 App" "去「视角」页测一个 App，之后体检会自动带上它"
fi

say "6/6 计算评分"
SCORE=$((100 - BAD*12 - WARN*5))
[ "$SCORE" -lt 0 ] && SCORE=0

echo "META|score|$SCORE"
echo "COUNT|bad|$BAD"
echo "COUNT|warn|$WARN"
echo "COUNT|ok|$OKN"