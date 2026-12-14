#!/system/bin/sh
# WebUI 里执行时 PATH 可能不全，这里强制补上系统目录
PATH=/system/bin:/system/xbin:/sbin:/data/adb/ksu/bin:$PATH
export PATH
# ============================================================
# 用途   : 刷机恢复。把「已验证过检测」的整套状态（8 模块 + 3 管理器 apk + 配置快照）
#          一键铺回设备。stage1 在安装期跑（customize 调用），stage2 在首次开机跑
#          （service.sh 调用，等 HMA 配置目录生成后写配置）
# 触发   : stage1 = customize.sh（ksud 安装 envkit 时，root）
#          stage2 = service.sh（开机 service 阶段，见 /data/adb/envkit/restore.pending）
# 读写范围:
#   读   $MODDIR/assets/restore/modules/*.zip   内置模块包（版本与快照一致）
#   读   $MODDIR/assets/restore/apk/*.apk       HMA release 管理器 / FuseHide / Shizuku
#   读   $MODDIR/assets/restore/config/*        配置快照（hma/uid/nomount/fusehide/lspd/keybox/nyahide）
#   写   /data/adb/modules_update/<id>/         由 ksud module install 写入，重启生效
#   写   pm 安装三个 apk（-r 覆盖，签名一致）
#   写   /data/adb/lspd/config/                 仅当数据库不存在（全新设备）才解快照
#   写   /data/misc/keystore/omk/keybox.xml     keybox 快照（注意有效期）
#   写   /data/adb/service.d/envkit-nyahide.sh  nyazygisk 白_out 持久化脚本
#   写   /data/data/io.github.xiaotong6666.fusehide/shared_prefs/hide_config.xml（stage1，pm 装完后）
#   写   /data/misc/hide_my_applist_*/config.json（stage2，cat 覆盖保留 inode）
#   写   /data/adb/cq_uid_seccomp/config         （stage2，control.sh save apply）
#   写   /data/adb/nomount/.exclusion_list.json  （stage2，UID 按新机 pm 重映射）
#   写   /data/adb/envkit/restore.*.done         阶段完成标记
# 危险度 : 中。只铺快照不动用户已有不同版本模块（同版本跳过）；lspd 数据库存在则不碰
# 耗时   : stage1 约 30-90s（8 次 ksud install + 3 次 pm install）；stage2 约 5-30s
# 依赖命令（逐条说明）:
#   unzip -p <zip> module.prop   读包内版本码，与已装比对决定是否跳过
#   ksud module install          交给 root 安装器（保留各模块 customize/metainstall 逻辑）
#   pm install -r                覆盖装管理器 apk（签名与模块配套）
#   pm list packages -U <pkg>    取新机 UID，重映射 nomount 排除名单
#   tar -xzf                     解 lspd 配置快照（仅全新设备）
#   base64 / tr                  拼 UID Filter 配置编码
#   chown/chmod/chcon            修 app 私有目录属主与 SELinux 上下文
# ============================================================
MODDIR=${0%/*}
MODDIR=${MODDIR%/bin}
R=$MODDIR/assets/restore
STATE=/data/adb/envkit
KS=""
for c in /data/adb/ksud /data/adb/ksu/bin/ksud; do [ -x "$c" ] && KS="$c" && break; done
mkdir -p "$STATE" 2>/dev/null

zip_code() { unzip -p "$1" module.prop 2>/dev/null | grep -m1 '^versionCode=' | cut -d= -f2; }
inst_code() { grep -m1 '^versionCode=' "/data/adb/modules/$1/module.prop" 2>/dev/null | cut -d= -f2; }

stage1() {
  echo "# [restore stage1] 铺模块与 apk"
  [ -n "$KS" ] || { echo "缺少 ksud，无法恢复模块"; return 1; }
  # 顺序有依赖：Zygisk 提供者 → 挂载 metamodule → Xposed → 隐藏/密钥/过滤
  for id in zygisksu nomount zygisk_lsposed hma_oss_zygisk zygisk_fusehide oh_my_keymint cq_uid_seccomp strongbox_off; do
    z=$(ls "$R/modules/$id-"*.zip 2>/dev/null | head -1)
    [ -n "$z" ] || { echo "跳过 $id（包缺失）"; continue; }
    want=$(zip_code "$z"); have=$(inst_code "$id")
    if [ -n "$have" ] && [ "$have" = "$want" ]; then echo "跳过 $id（已装同版本 $have）"; continue; fi
    echo "# 安装 $id (versionCode $want)"
    "$KS" module install "$z" 2>&1 | sed 's/^/  /'
  done
  for a in "$R"/apk/*.apk; do
    [ -f "$a" ] || continue
    echo "# pm install $(basename "$a")"
    pm install -r "$a" 2>&1 | sed 's/^/  /'
  done
  # lspd 配置：仅全新设备（数据库不存在）才铺，避免覆盖运行中的数据库
  if [ ! -f /data/adb/lspd/config/modules_config.db ] && [ -f "$R/config/lspd_config.tar.gz" ]; then
    mkdir -p /data/adb/lspd
    tar -xzf "$R/config/lspd_config.tar.gz" -C /data/adb/lspd 2>/dev/null
    echo "# lspd 配置快照已铺（全新设备）"
  fi
  # keybox（注意快照有效期，过期需续期替换）
  if [ -f "$R/config/keybox.xml" ]; then
    mkdir -p /data/misc/keystore/omk
    cat "$R/config/keybox.xml" > /data/misc/keystore/omk/keybox.xml
    chmod 600 /data/misc/keystore/omk/keybox.xml
    echo "# keybox 已铺（有效期见 devlog）"
  fi
  # nyazygisk 白_out 持久化
  if [ -f "$R/config/envkit-nyahide.sh" ]; then
    mkdir -p /data/adb/service.d
    cp -f "$R/config/envkit-nyahide.sh" /data/adb/service.d/envkit-nyahide.sh
    chmod 755 /data/adb/service.d/envkit-nyahide.sh
  fi
  # FuseHide 规则：pm 装完后写回 app 私有目录（属主按新机 UID）
  fu=io.github.xiaotong6666.fusehide
  uid=$(pm list packages -U "$fu" 2>/dev/null | sed -n 's/.*uid:\([0-9]*\).*/\1/p' | head -1)
  if [ -n "$uid" ] && [ -f "$R/config/fusehide_config.xml" ]; then
    sp=/data/data/$fu/shared_prefs
    mkdir -p "$sp"
    cat "$R/config/fusehide_config.xml" > "$sp/hide_config.xml"
    chown "$uid:$uid" "$sp" "$sp/hide_config.xml" 2>/dev/null
    chmod 771 "$sp" 2>/dev/null; chmod 660 "$sp/hide_config.xml" 2>/dev/null
    chcon u:object_r:app_data_file:s0 "$sp/hide_config.xml" 2>/dev/null
    echo "# FuseHide 规则已写回（uid $uid）"
  fi
  touch "$STATE/restore.stage1.done"
  touch "$STATE/restore.pending"
  echo "# [restore stage1] 完成，重启后进入 stage2"
}

stage2() {
  echo "# [restore stage2] 写配置快照"
  # HMA 配置目录由 system_server 内服务首启生成，等它出现（最多 60s）
  i=0; D=""
  while [ "$i" -lt 60 ]; do
    D=$(ls -d /data/misc/hide_my_applist_* 2>/dev/null | head -1)
    [ -n "$D" ] && break
    sleep 1; i=$((i+1))
  done
  if [ -n "$D" ] && [ -f "$R/config/hma_config.json" ]; then
    cp -f "$D/config.json" "$D/config.json.envkit.bak" 2>/dev/null
    cat "$R/config/hma_config.json" > "$D/config.json"
    echo "# HMA 配置已恢复（root 黑名单模板，系统应用全可见）"
  else
    echo "# HMA 配置目录未出现，跳过（下次开机重试）"
  fi
  # UID Filter 配置
  if [ -f /data/adb/modules/cq_uid_seccomp/control.sh ] && [ -f "$R/config/uid_config" ]; then
    b64=$(base64 "$R/config/uid_config" 2>/dev/null | tr -d '\n')
    sh /data/adb/modules/cq_uid_seccomp/control.sh save "$b64" apply >/dev/null 2>&1
    echo "# UID Filter 配置已恢复"
  fi
  # NoMount 排除名单：UID 按新机重映射（包名不变，UID 刷机后会变）
  NMJ=/data/adb/nomount/.exclusion_list.json
  if [ -f "$R/config/nomount_exclusion.json" ] && [ -d /data/adb/modules/nomount ]; then
    out="["; sep=""
    sed 's/},{/}\
{/g' "$R/config/nomount_exclusion.json" | tr -d '[]' | while IFS= read -r obj; do
      pkg=$(echo "$obj" | sed -n 's/.*"pkg":"\([^"]*\)".*/\1/p')
      lab=$(echo "$obj" | sed -n 's/.*"label":"\([^"]*\)".*/\1/p')
      [ -n "$pkg" ] || continue
      uid=$(pm list packages -U "$pkg" 2>/dev/null | sed -n 's/.*uid:\([0-9]*\).*/\1/p' | head -1)
      [ -n "$uid" ] || continue
      printf '%s{"uid":"%s","label":"%s","pkg":"%s"}' "$sep" "$uid" "$lab" "$pkg"
      sep=,
    done > "$STATE/nm_remapped.body"
    { printf '['; cat "$STATE/nm_remapped.body"; printf ']'; } > "$NMJ"
    chmod 644 "$NMJ"
    echo "# NoMount 排除名单已重映射写入"
  fi
  rm -f "$STATE/restore.pending"
  touch "$STATE/restore.done"
  echo "# [restore stage2] 完成"
}

case "$1" in
  stage1) stage1 ;;
  stage2) stage2 ;;
  *) echo "用法: restore.sh stage1 | stage2" ;;
esac