#!/system/bin/sh
# WebUI 里执行时 PATH 可能不全，这里强制补上系统目录
PATH=/system/bin:/system/xbin:/sbin:/data/adb/ksu/bin:$PATH
export PATH
# 用途     : 环境体检。只读地列出"检测方可能看到的暴露面"，并给出风险标注
# 触发     : action.sh（点执行）/ WebUI 按钮
# 读写范围 : 纯只读。输出到 stdout，由调用方重定向
# 危险度   : 无
# 耗时     : 约 1 秒
#
# 依赖命令（逐条说明）：
#   getprop      读属性真实值（本脚本以 root 身份运行，看到的是伪装后结果）
#   getenforce   读 SELinux 模式
#   ls/cat       列目录、读 module.prop 判断模块身份
#   grep -c      maps 里匹配注入库的条数
#   pidof        取 zygote 进程号
#   awk          从 maps 行里切出库路径并去重
#   settings get 读 adb / 开发者选项开关
#   wm size      读分辨率（伪装机型常与分辨率矛盾，是最容易露的破绽）
MODDIR=${0%/*}
MODDIR=${MODDIR%/bin}

hr() { echo "------------------------------------------------------------"; }
sec() { hr; echo "【$1】"; }

sec "身份"
echo "whoami : $(id -u 2>/dev/null) ($(id 2>/dev/null | cut -d' ' -f1))"
echo "kernel : $(uname -r 2>/dev/null)"
echo "build  : $(getprop ro.build.display.id)"

sec "启动链属性（决定解锁痕迹是否暴露）"
for k in ro.boot.flash.locked ro.boot.verifiedbootstate ro.boot.vbmeta.device_state \
         ro.boot.veritymode ro.boot.warranty_bit ro.debuggable ro.secure \
         ro.build.type ro.build.tags sys.oem_unlock_allowed ro.secureboot.lockstate; do
  v=$(getprop "$k" 2>/dev/null)
  flag=""
  case "$k" in
    ro.boot.flash.locked)      [ "$v" = "1" ] || flag="  <-- 暴露：应为 1" ;;
    ro.boot.verifiedbootstate) [ "$v" = "green" ] || flag="  <-- 暴露：应为 green" ;;
    ro.boot.vbmeta.device_state) [ "$v" = "locked" ] || flag="  <-- 暴露：应为 locked" ;;
    ro.boot.veritymode)        [ "$v" = "enforcing" ] || flag="  <-- 暴露：应为 enforcing" ;;
    ro.debuggable)             [ "$v" = "0" ] || flag="  <-- 暴露：应为 0" ;;
    ro.build.type)             [ "$v" = "user" ] || flag="  <-- 暴露：应为 user" ;;
    ro.build.tags)             [ "$v" = "release-keys" ] || flag="  <-- 暴露：应为 release-keys" ;;
  esac
  echo "$k = [$v]$flag"
done

sec "注入痕迹（zygote 内存里的库，检测方可以直接读自己的 maps 对比）"
INJ=0
for pn in $(pidof zygote64 zygote 2>/dev/null); do
  echo "zygote pid=$pn"
  # 用较长的特征串，避免 ksu 误匹配 libvndksupport 这类正常库
  hits=$(awk '{print $6}' /proc/$pn/maps 2>/dev/null | grep -iE 'zygisk|lsposed|liblspd|magisk|libksu|ksud|riru|/data/adb' | sort -u)
  if [ -n "$hits" ]; then
    echo "$hits" | sed 's/^/  /'
    INJ=1
  else
    echo "  （无匹配）"
  fi
done

sec "文件可见性（root 视角）"
for d in /data/adb /data/adb/modules /data/adb/ksu /data/adb/lspd; do
  [ -e "$d" ] && echo "$d 存在  权限=$(ls -ld "$d" 2>/dev/null | awk '{print $1, $3}')"
done
echo "提示：此处是 root 视角。App 视角是否可见由 NoMount/FuseHide 决定，需在 App 内实测。"

sec "调试开关"
echo "adb_enabled        = $(settings get global adb_enabled 2>/dev/null)"
echo "dev_settings       = $(settings get global development_settings_enabled 2>/dev/null)"
echo "http_proxy         = $(settings get global http_proxy 2>/dev/null)"

sec "SELinux"
echo "$(getenforce 2>/dev/null)"

sec "已装模块"
for d in /data/adb/modules/*; do
  [ -d "$d" ] || continue
  id=$(basename "$d")
  name=$(grep -m1 '^name=' "$d/module.prop" 2>/dev/null | cut -d= -f2-)
  ver=$(grep -m1 '^version=' "$d/module.prop" 2>/dev/null | cut -d= -f2-)
  st="启用"
  [ -f "$d/disable" ] && st="停用"
  echo "$id | $st | ${ver:-?} | ${name:-?}"
done

sec "结论"
echo "以上为可控项。任何标了 <-- 暴露 的，都是检测方最常查的点。"
echo "注意：TEE/KeyStore 证明与服务端历史指纹比对不在本工具能力内。"