#!/system/bin/sh
PATH=/system/bin:/system/xbin:/sbin:/data/adb/ksu/bin:$PATH
export PATH
# ============================================================
# 用途   : 检测前预检。只看"检测器从侧信道能读到什么"，不做隐藏动作本身。
#          红色项 = 该去隐藏的方向，不是"已经失败"。
# 触发   : 总览页「检测前预检」卡片点「预检」；也可以在 Termux/rish 里手动跑
# 用法   : precheck.sh          跑六项预检（纯只读）
#          precheck.sh clean    只删 /data/local/tmp 里的残留副本（白名单外）
# 读写范围:
#   run  读出：/proc/<pid>/status、/proc/<pid>/maps、/proc/<pid>/cmdline、
#                /data/local/tmp 与 /sdcard 顶层的文件名、settings secure、
#                logcat 缓冲（最近 1500 行）、pm list packages
#   run  写入：无
#   clean 写入：删除 /data/local/tmp 下除 rish、rish_shizuku.dex 以外的条目
#   clean 不动 /sdcard（那是用户文件，只报告不删）
# 危险度 : run 无；clean 会删文件，白名单见 CLEAN 段
# 输出格式（给前端解析）:
#   PC|级别|键|标题|值|建议
#   PCS|bad|1 / PCS|warn|2 / PCS|ok|3
# maps 命中的分类口径（0.6.8 起）:
#   工具自身（kernelsu 管理器 / fusehide / hma_oss / 爱玩机 / termux / shizuku / MT / GKD）
#     → 它们本来就需要访问框架路径，只计数不算暴露
#   系统组件（com.android* / com.miui* / com.google* / com.xiaomi* / android）
#     → 同样只计数（系统应用看到路径不会去检测你）
#   已知检测器（maple / 春秋 / duck / 奇瑞）→ 判 bad，它读自己的 maps 就能拿到框架路径
#   其余第三方应用 → 判 warn，按需加进 FuseHide 名单
# 逐条命令说明:
#   grep '^Uid:' /proc/<pid>/status   取每个进程的真实 uid，用来区分应用与 root
#   grep -oE <关键字> /proc/<pid>/maps 找框架路径是否被映射进这个应用进程（maps 是检测器最爱）
#   tr '\0' '\n' < /proc/<pid>/cmdline 取进程名，给上面的命中配一个可读的包名
#   awk 取 uid 后按 userId 分组      uid = userId*100000 + appId：userId>=1 才是工作资料/分身；
#                                    90000~99999 是 isolated 沙箱进程，单独计数不算分身
#   ls /data/local/tmp /sdcard      只列名字，按字形匹配 magisk/ksu/shizuku/模块包
#   settings get secure ...         读无障碍与通知监听名单（自动化工具都挂在这两个列表上）
#   pm list packages                查 Shizuku 是否在册（Shizuku 本身就是强 root 信号）
#   logcat -d -b all -t 3000        数日志里还剩多少**注入框架**关键字（lspd/zygisk 等；
#                                   ksu 内核模块自己会持续刷日志，不计入，否则这条永远红）
# ============================================================

B=0; W=0; O=0
mark() {  # mark 级别 键 标题 值 建议
  echo "PC|$1|$2|$3|$4|$5"
  case "$1" in
    bad)  B=$((B+1)) ;;
    warn) W=$((W+1)) ;;
    ok)   O=$((O+1)) ;;
  esac
}
say() { echo "# $1"; }

# ---------------- CLEAN ----------------
CLEAN_KEEP='rish rish_shizuku.dex'
do_clean() {
  del=0
  for f in /data/local/tmp/*; do
    [ -e "$f" ] || continue
    b=${f##*/}
    case " $CLEAN_KEEP " in *" $b "*) continue ;; esac
    rm -rf "$f" 2>/dev/null && del=$((del+1))
  done
  echo "PC|ok|clean|清理 /data/local/tmp|已删 $del 项|保留 rish 与 rish_shizuku.dex"
  echo "PCS|bad|0"
  exit 0
}
[ "$1" = "clean" ] && do_clean

# ---------------- 1. maps 侧信道 ----------------
say "1/6 扫应用进程 maps（最耗时，约 5~15 秒）"
# 命中按"谁看到"分成四类：工具自身 / 系统组件 / 已知检测器 / 普通应用（详见头部注释）
TOOLN=0; TOOLL=""; SYSN=0; SYSL=""; DETN=0; DETL=""; APPN=0; APPL=""
for st in /proc/[0-9]*/status; do
  [ -r "$st" ] || continue
  pid=${st#/proc/}; pid=${pid%/status}
  uid=$(grep -m1 '^Uid:' "$st" 2>/dev/null | awk '{print $2}')
  case "$uid" in ''|*[!0-9]*) continue ;; esac
  [ "$uid" -lt 10000 ] && continue
  [ "$uid" -ge 90000 ] && continue
  mp=/proc/$pid/maps
  [ -r "$mp" ] || continue
  kw=$(grep -m1 -oE 'lspd|zygisk|kernelsu|fusehide|nomount|/data/adb/modules/[a-zA-Z0-9_.]+|/data/adb/ksu' "$mp" 2>/dev/null | head -1)
  [ -n "$kw" ] || continue
  kw=${kw##*/}
  pkg=$(tr '\0' '\n' < /proc/$pid/cmdline 2>/dev/null | head -1)
  [ -n "$pkg" ] || pkg="pid$pid"
  pkg=${pkg%%:*}          # 去掉 com.x:remote 这种子进程后缀
  case "$pkg" in
    me.weishu.kernelsu|io.github.xiaotong6666.fusehide|org.frknkrc44.hma_oss|com.byyoung.setting|com.termux|moe.shizuku*|bin.mt.plus|li.songe.gkd)
      TOOLN=$((TOOLN+1)); [ "$TOOLN" -le 2 ] && TOOLL="$TOOLL$pkg；" ;;
    com.maple.detect|com.chunqiu*|com.eltavine.duckdetector|com.digitalmall.chery)
      DETN=$((DETN+1)); [ "$DETN" -le 3 ] && DETL="$DETL$pkg→$kw；" ;;
    com.android*|com.miui*|com.google*|com.xiaomi*|android)
      SYSN=$((SYSN+1)); [ "$SYSN" -le 2 ] && SYSL="$SYSL$pkg；" ;;
    *)
      APPN=$((APPN+1)); [ "$APPN" -le 3 ] && APPL="$APPL$pkg→$kw；" ;;
  esac
done
# 已知检测器命中 = 真红：它 grep 自己的 maps 就能看见框架，FuseHide 没把它藏住
if [ "$DETN" -gt 0 ]; then
  mark bad maps_det "检测器自己看到框架路径" "$DETN 个" "${DETL}它读自己的 maps 就能拿到 → 必须列进 FuseHide 隐藏名单"
fi
# 普通第三方应用命中 = 黄：不一定在检测，但路径隐藏是白名单式的，需要才加
if [ "$APPN" -gt 0 ]; then
  mark warn maps_app "普通应用看到框架路径" "$APPN 个" "${APPL}不一定是检测器，按需加进 FuseHide 名单"
elif [ "$DETN" -eq 0 ]; then
  mark ok maps_app "普通应用看到框架路径" "0 个" "只有工具和系统自身命中，检测面是干净的"
fi
if [ "$TOOLN" -gt 0 ] || [ "$SYSN" -gt 0 ]; then
  mark ok maps_self "工具与系统自身命中" "$((TOOLN+SYSN)) 个" "已忽略：${TOOLL}${SYSL}它们本来就需要访问框架路径，不算暴露"
fi

# ---------------- 2. 多用户 / 分身 ----------------
say "2/6 查多用户与分身 uid"
# 判定口径（0.6.9 修正）：uid = userId*100000 + appId
#   主用户 userId=0     → uid 10000~19999
#   工作资料 userId=10  → 10xxxxx
#   小米分身 userId=999 → 999xxxx
#   90000~99999 是 Android 的 isolated 进程（WebView 渲染沙箱等），跟分身无关，
#   以前把它算进来，没双开也会报"分身 N 个"，属于误判
mul=$(awk '/^Uid:/{print $2}' /proc/[0-9]*/status 2>/dev/null | sort -u | awk '$1>=100000')
mnn=$(printf '%s' "$mul" | grep -c . )
iso=$(awk '/^Uid:/{print $2}' /proc/[0-9]*/status 2>/dev/null | sort -u \
      | awk '$1>=90000 && $1<100000' | wc -l | tr -d ' ')
if [ "$mnn" -eq 0 ]; then
  mark ok clone "多用户/分身 uid" "0 个" "只有主用户（userId=0），检测器没有第二个用户可比"
else
  ids=$(printf '%s' "$mul" | awk '{print "userId="int($1/100000)}' | sort -u | tr '\n' ' ')
  mark warn clone "多用户/分身 uid" "$mnn 个" "${ids}→ 非主用户的应用会被判为分身/工作环境"
fi
if [ "$iso" -gt 0 ]; then
  mark ok isolate "隔离进程" "$iso 个" "WebView/渲染沙箱用的 isolated uid，正常现象，不算分身"
fi

# ---------------- 3. 残留文件 ----------------
say "3/6 扫残留文件名"
CNT=0; EX=""
for d in /data/local/tmp /sdcard/Download /sdcard; do
  for f in "$d"/*; do
    [ -e "$f" ] || continue
    b=${f##*/}
    case " $CLEAN_KEEP " in *" $b "*) continue ;; esac
    case "$b" in
      *magisk*|*Magisk*|*ksu*|*KSU*|*KernelSU*|*shizuku*|*Shizuku*|*module*.zip|*nomount*|\
      *fusehide*|*FuseHide*|*lspd*|*zygisk*|*Zygisk*|*supersu*|*getpriority*|\
      *kpm*|*KPM*)
        # 注意：不再匹配 *envkit* —— 那是本模块自己的报告目录（action.sh 正在用），
        # 而且 "envkit" 不是任何检测器会认的 root 关键词，算进来纯属自扰
        if [ -d "$f" ]; then t=目录; else t=文件; fi
        CNT=$((CNT+1)); [ "$CNT" -le 4 ] && EX="$EX$f($t)；" ;;
    esac
  done
done
if [ "$CNT" -eq 0 ]; then
  mark ok residue "残留文件名" "0 项" "常见 root 文件名没留在外部可读目录"
else
  mark bad residue "残留文件名" "$CNT 项" "${EX}取证类检测按文件名匹配：目录改名或移到 /sdcard/Android/data 下，文件直接删"
fi

# ---------------- 4. Shizuku ----------------
say "4/6 查 Shizuku 痕迹"
sz=$(pm list packages 2>/dev/null | grep -c 'moe.shizuku')
if [ "$sz" -eq 0 ]; then
  mark ok shizuku "Shizuku" "未安装" "少一个强 root 信号"
else
  mark warn shizuku "Shizuku" "在册" "Shizuku 是强 root 信号，检测后记得划掉它自己的进程"
fi

# ---------------- 5. 无障碍 / 通知监听 ----------------
say "5/6 查无障碍与通知监听名单"
acc=$(settings get secure enabled_accessibility_services 2>/dev/null)
nl=$(settings get secure enabled_notification_listeners 2>/dev/null)
case "$acc" in ''|null) accn=0 ;; *) accn=$(echo "$acc" | tr ':' '\n' | grep -c .) ;; esac
case "$nl"  in ''|null) nln=0  ;; *) nln=$(echo "$nl"  | tr ':' '\n' | grep -c .)  ;; esac
HIT=$(printf '%s\n%s\n' "$acc" "$nl" | grep -cE 'byyoung|gkd|shizuku|termux|mt\.plus|hail|fusehide' )
if [ "$HIT" -gt 0 ]; then
  mark bad perms "无障碍/通知监听" "无障碍 $accn 个 · 通知 $nln 个" "名单里有 root 工具类应用，这两张表检测器一定会枚举"
elif [ "$accn" -gt 0 ] || [ "$nln" -gt 0 ]; then
  mark warn perms "无障碍/通知监听" "无障碍 $accn 个 · 通知 $nln 个" "非空表本身是可枚举信息，能关就关"
else
  mark ok perms "无障碍/通知监听" "都为空" "两张表都空，没有可读的授权痕迹"
fi

# ---------------- 6. logcat 关键字 ----------------
say "6/6 数日志里的注入框架关键字"
# 只认 lspd/lsposed/zygisk/fusehide/nomount：ksu 内核模块自己会持续刷日志（实测 1 分钟上百条），
# 把它算进来这条永远是红的，等于噪声。真要看的是"注入框架有没有在日志里留痕"。
lc=$(logcat -d -b all -t 3000 2>/dev/null \
     | grep -ciE 'lspd|lsposed|zygisk|fusehide|nomount' )
lc=${lc:-0}
if [ "$lc" -eq 0 ]; then
  mark ok logcat "日志注入框架关键字" "0 条" "lspd/zygisk 类关键字没出现在日志里（ksu 自身刷的日志不计）"
else
  mark warn logcat "日志注入框架关键字" "$lc 条" "框架自己在报错或打点 → 点「清日志缓存」，反复出现要查是哪个模块在刷"
fi

# ---------------- 汇总 ----------------
echo "PCS|bad|$B"
echo "PCS|warn|$W"
echo "PCS|ok|$O"
say "预检完成：脏 $B 项 / 待确认 $W 项 / 干净 $O 项"