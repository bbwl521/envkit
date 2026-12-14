#!/system/bin/sh
# WebUI 里执行时 PATH 可能不全，这里强制补上系统目录
PATH=/system/bin:/system/xbin:/sbin:/data/adb/ksu/bin:$PATH
export PATH
# 用途     : 一键体检。把扫描结果同时打到屏幕和文件，方便在电脑上用 adb 取回
# 触发     : action.sh，在管理器模块卡片上点「执行」
# 读写范围 : 只读系统；只写 /sdcard/Download/envkit/ 下的报告文件
# 危险度   : 无
# 耗时     : 约 2 秒
#
# 依赖命令（逐条说明）：
#   umask     把新建文件权限设为 644，让非 root 的 adb 也能读报告
#   mkdir -p  建报告目录
#   DATE      用时间戳命名，避免覆盖历史报告
#   tee       同时显示到屏幕与写入文件，不需要跑两遍
#   sh        显式执行子脚本，不依赖可执行位
MODDIR=${0%/*}
OUT=/sdcard/Download/envkit
umask 022
mkdir -p "$OUT" 2>/dev/null

STAMP=$(date '+%Y%m%d_%H%M%S' 2>/dev/null)
REPORT="$OUT/体检_$STAMP.txt"

{
  echo "环境体检报告  $(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)"
  echo "模块版本 $(grep -m1 '^version=' "$MODDIR/module.prop" 2>/dev/null | cut -d= -f2-)"
  echo ""
  sh "$MODDIR/bin/scan.sh"
  echo ""
  echo "================ 模块状态 ================"
  sh "$MODDIR/bin/modules.sh"
} 2>&1 | tee "$REPORT"

echo ""
echo "报告已保存：$REPORT"