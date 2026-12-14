#!/system/bin/sh
# ============================================================
# 用途     : 安装 envkit 时把内置的 StrongBox Off 一起装上（缺才补，不动已装/已暂存）
# 触发     : ksud 安装器解包完 envkit 后 source 本脚本（customize 阶段，root）
# 读写范围 :
#   读   $MODPATH/assets/strongbox_off-v2.5.1.zip   内置包（随 envkit zip 分发）
#   读   /data/adb/modules/strongbox_off            判断是否已装
#   读   /data/adb/modules_update/strongbox_off     判断是否已暂存
#   写   /data/adb/modules_update/strongbox_off/    暂存目录，与 envkit 同一次重启生效
#   写   /data/adb/strongbox_off/mode               缺失时补 hide 默认（沿用旧隐藏工具箱行为）
# 危险度   : 仅在 strongbox 缺失时写暂存目录；已装则完全跳过，不覆盖用户配置
#
# 依赖命令（逐条说明）：
#   unzip -q -o   把内置包解到暂存目录（安装器为 busybox ash，自带 unzip）
#   mkdir         建暂存目录与 mode 状态目录
#   chmod         脚本 755 / module.prop 644 / META-INF 755，对齐 ksud 默认权限
#   ui_print      安装日志里显示进度（customize 里不用 echo）
# ============================================================
SB_ID=strongbox_off
SB_ZIP="$MODPATH/assets/strongbox_off-v2.5.1.zip"
if [ -f "$SB_ZIP" ]; then
  if [ -d "/data/adb/modules/$SB_ID" ] || [ -d "/data/adb/modules_update/$SB_ID" ]; then
    ui_print "- StrongBox Off 已装或已暂存，跳过内置安装"
  else
    ui_print "- 随 envkit 一起安装内置 StrongBox Off（重启后生效）"
    mkdir -p "/data/adb/modules_update/$SB_ID"
    unzip -q -o "$SB_ZIP" -d "/data/adb/modules_update/$SB_ID"
    chmod 755 "/data/adb/modules_update/$SB_ID"/*.sh
    chmod 644 "/data/adb/modules_update/$SB_ID/module.prop"
    chmod -R 755 "/data/adb/modules_update/$SB_ID/META-INF"
    ui_print "- StrongBox Off 已暂存：modules_update/$SB_ID"
  fi
else
  ui_print "- 未找到内置包，跳过 StrongBox Off（可事后单独装）"
fi
if [ ! -f /data/adb/strongbox_off/mode ]; then
  mkdir -p /data/adb/strongbox_off
  echo hide > /data/adb/strongbox_off/mode
fi

# ============================================================
# 用途     : 刷机一键恢复 stage1 —— 铺内置 8 模块 + 3 管理器 apk + 配置快照
# 触发     : 同上 customize 阶段（root）；同版本模块自动跳过，不覆盖用户现有不同版本
# 读写范围 : 读 $MODPATH/assets/restore/*；写 modules_update / pm / lspd(仅全新) /
#            keybox / service.d / fusehide 私有目录；落 restore.pending 标记给 stage2
# 危险度   : 中。设计内恢复行为；lspd 数据库已存在则不碰
# ============================================================
if [ -f "$MODPATH/bin/restore.sh" ] && [ -d "$MODPATH/assets/restore" ]; then
  ui_print "- 检测到内置恢复资产，执行刷机恢复 stage1"
  sh "$MODPATH/bin/restore.sh" stage1 2>&1 | while IFS= read -r l; do ui_print "$l"; done
else
  ui_print "- 无内置恢复资产，跳过刷机恢复"
fi