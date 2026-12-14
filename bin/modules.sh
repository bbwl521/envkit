#!/system/bin/sh
# WebUI 里执行时 PATH 可能不全，这里强制补上系统目录
PATH=/system/bin:/system/xbin:/sbin:/data/adb/ksu/bin:$PATH
export PATH
# 用途     : 列出全部模块的身份、启停状态、能力（有无执行按钮 / WebUI），
#            并判断「被停用的模块是不是换了个后端还在跑」
# 触发     : WebUI 模块页 / action.sh
# 读写范围 : 只读 /data/adb/modules 与 /data/adb/modules_update
#            只读 /proc/<pid>/maps、/proc/<pid>/cmdline（找注入痕迹）；不写任何文件
# 危险度   : 无（纯只读）
# 耗时     : 约 0.2 秒；有被停用模块时每个再加约 0.3 秒（扫 maps）
#
# 依赖命令（逐条说明）：
#   ls / basename  遍历模块目录
#   grep           从 module.prop 取 name / version / description
#   [ -f ... ]     判断 disable / remove / action.sh / webroot 是否存在
#   du -sh         统计模块占用，用来发现异常大的模块
#   sed            去掉 zygisk_/magisk_ 前缀，得到代码关键词
#   grep -l -m1    在 /proc/*/maps 里找该关键词（哪个进程加载了它的代码）
#   tr -d '\000'   清掉 cmdline 里的 NUL 再比对，排除模块自己的 APK 进程
echo "模块状态（共 $(ls -d /data/adb/modules/*/ 2>/dev/null | wc -l) 个）"
echo "ID | 状态 | 版本 | 执行按钮 | WebUI | 占用 | 名称"
echo "------------------------------------------------------------"
LIVE=0
for d in /data/adb/modules/*; do
  [ -d "$d" ] || continue
  id=$(basename "$d")
  name=$(grep -m1 '^name=' "$d/module.prop" 2>/dev/null | cut -d= -f2-)
  ver=$(grep -m1 '^version=' "$d/module.prop" 2>/dev/null | cut -d= -f2-)

  st="正常"
  # 被 disable/remove 的，再去 /proc/*/maps 找它的代码有没有被别的后端加载着
  # （典型：zygisk_fusehide 让位给 LSPosed 侧的 APK，本身 disable 但仍在工作）
  if [ -f "$d/disable" ] || [ -f "$d/remove" ]; then
    kw=$(echo "$id" | sed 's/^zygisk[_-]//; s/^magisk[_-]//')
    inj=0
    for p in $(grep -l -m1 -i "$kw" /proc/*/maps 2>/dev/null); do
      pid=${p#/proc/}; pid=${pid%/maps}
      tr -d '\000' < /proc/$pid/cmdline 2>/dev/null | grep -qi "$kw" && continue
      inj=$((inj+1))
    done
    if [ "$inj" -gt 0 ]; then
      st="正常(换后端运行 $inj 进程)"
    elif [ -f "$d/remove" ]; then
      st="待移除"
    else
      st="未执行"
    fi
  fi
  [ "$st" != "未执行" ] && [ "$st" != "待移除" ] && LIVE=$((LIVE+1))

  act="无"
  [ -f "$d/action.sh" ] && act="有"

  web="无"
  [ -f "$d/webroot/index.html" ] && web="有"

  sz=$(du -sh "$d" 2>/dev/null | awk '{print $1}')

  echo "$id | $st | ${ver:-?} | $act | $web | ${sz:-?} | ${name:-?}"
done

echo "------------------------------------------------------------"
echo "在工作的模块：$LIVE 个"
if [ -d /data/adb/modules_update ] && [ -n "$(ls -A /data/adb/modules_update 2>/dev/null)" ]; then
  echo "注意：/data/adb/modules_update 里有待合并的新版本，重启后才生效："
  ls /data/adb/modules_update 2>/dev/null | sed 's/^/  /'
fi