#!/system/bin/sh
# WebUI 里执行时 PATH 可能不全，这里强制补上系统目录
PATH=/system/bin:/system/xbin:/sbin:/data/adb/ksu/bin:$PATH
export PATH
# 用途     : 兜底补装内置 StrongBox Off（覆盖不走 customize 的热更新场景）
# 触发     : service 阶段（Zygote 之后，后台并行，不阻塞开机）
# 读写范围 : strongbox 缺失时写 /data/adb/modules_update/strongbox_off/（暂存，下次重启生效）
# 危险度   : 极低
# 耗时     : 小于 1 秒
#
# 依赖命令（逐条说明）：
#   MODDIR=${0%/*}  取脚本所在目录，兼容任意安装路径
#   [ -d ... ]      已装或已暂存则不动，避免重复解包
#   unzip           把 assets 内置 StrongBox 解到暂存目录（仅缺失时）
#   chmod           修权限：脚本 755 / module.prop 644 / META-INF 755
MODDIR=${0%/*}
SB=/data/adb/modules_update/strongbox_off
if [ ! -d /data/adb/modules/strongbox_off ] && [ ! -d "$SB" ] && [ -f "$MODDIR/assets/strongbox_off-v2.5.1.zip" ]; then
  mkdir -p "$SB"
  unzip -q -o "$MODDIR/assets/strongbox_off-v2.5.1.zip" -d "$SB"
  chmod 755 "$SB"/*.sh
  chmod 644 "$SB/module.prop"
  chmod -R 755 "$SB/META-INF"
fi

# 用途     : 刷机恢复 stage2 —— 等 HMA 配置目录生成后写配置快照 + UID 配置 + NoMount UID 重映射
# 触发     : service 阶段，仅当 restore.pending 存在（stage1 落标记）；完成后删标记
# 读写范围 : 读 assets/restore/config/*；写 HMA config.json / cq_uid_seccomp config /
#            nomount 排除名单 / restore.done；日志 /data/adb/envkit/restore.log
# 危险度   : 中。HMA 写前自动备份；目录 60s 未出现则留标记下次开机重试
if [ -f /data/adb/envkit/restore.pending ]; then
  sh "$MODDIR/bin/restore.sh" stage2 >> /data/adb/envkit/restore.log 2>&1
fi
exit 0