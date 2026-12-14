#!/system/bin/sh
# WebUI 里执行时 PATH 可能不全，这里强制补上系统目录
PATH=/system/bin:/system/xbin:/sbin:/data/adb/ksu/bin:$PATH
export PATH
# ============================================================
# 用途   : 大框架源。按官方更新源查最新版，并一键下载安装/升级
# 触发   : 商店页「检查框架更新」/ 单个框架「更新」按钮 / 本地包「安装」
# 参数   : $1 = list | check | check-one <id> | install <id>
#          | pipeline（后台一键装全部）/ pshow（读一键安装进度）/ _pipe（后台工人，别手点）
# 读写范围:
#   读   /data/adb/modules/<id>/module.prop  取本机已装版本码
#   读   bin/catalog.tsv                     框架清单与官方源
#   读   envkit/assets/<zip>                 bundle 源：内置包随模块分发，unzip -p 读包内 module.prop 比版本
#   写   /data/adb/envkit/meta/<id>.json      更新源 JSON 缓存（源抖动兜底）
#   写   /data/adb/envkit/meta/.chk/<n>.res   并行检查的临时结果（每轮重建）
#   写   /data/adb/envkit/dl/<id>.zip         下载缓存（一键安装也下到这里）
#   写   /data/adb/envkit/pipe.prog           一键安装的逐行进度（界面轮询它）
#   写   /data/adb/envkit/pipe.done           一键安装的最终结论（时间 状态 说明）
#   写   /data/adb/envkit/pipe.pid            后台工人 pid，防重复启动
#   写   /data/adb/modules_update/<id>/       由 ksud 写入，重启后生效
# 危险度 : list/check/check-one/pshow 只读；install 与 pipeline 会真正安装模块，属设计内行为
# 耗时   : list 10ms；check 3~12 秒（并行，总耗时=最慢的那一个，不累加）
#          check-one 2~12 秒；install 视包大小 15~90 秒（bundle 源免下载，秒级）
#
# 依赖命令（逐条说明）：
#   cat/cut            读目录表、module.prop，按 | 切字段
#   grep -m1           从目录表里按 id 精确取一行
#   curl               拉更新信息与模块包；github 域名直接走 gh-proxy 镜像
#   sed/tr             把 JSON 压平后抠出版本、下载地址
#   unzip -l           确认下到的是合法 zip
#   unzip -p           bundle 源不解压落盘，直接读包内 module.prop 取版本
#   ksud module install  交给 root 管理器安装，等价于管理器里点安装
#   stat/du            校验下载体积、显示包大小
# 并发说明: check 走并行 —— 每个源一个后台子 shell，结果各写各的文件，
#           wait 后按目录表顺序拼起来。7 个源互不等待，总耗时只取决于最慢的一个。
# 源类型  : json=官方 updateJson；gh=GitHub releases；bundle=无公开在线源，
#           内置包随 envkit 模块分发（assets/），安装 envkit 时由 customize.sh 一起装。
# 镜像说明: github.com 直连实测只有十几 KB/s 且经常 6 秒超时，
#           gh-proxy.org 能在 10 秒内下完 2.6MB，故 github 源直接走镜像，省掉白等。
# ============================================================

K=/data/adb/modules/envkit
[ -d "$K" ] || K=/data/adb/modules_update/envkit
CAT=$K/bin/catalog.tsv
DL=/data/adb/envkit/dl
META=/data/adb/envkit/meta
PIPE=/data/adb/envkit/pipe.prog
PIPED=/data/adb/envkit/pipe.done
PIPEPID=/data/adb/envkit/pipe.pid

# 一键安装的固定顺序 —— 这不是随便排的，按依赖分层：
#   1) zygisksu       Zygisk Next：zygisk 提供者，下面所有 zygisk 模块都靠它注入
#   2) zygisk_lsposed LSPosed：Xposed 底座，HMA 必须有它
#   3) hma_oss_zygisk HMA：依赖 LSPosed
#   4) zygisk_fusehide FuseHide：双后端（zygisk 或 LSPosed），所以必须排在两者之后
#   5) oh_my_keymint  CustomMyKeymint：与 StrongBox Off 成对，先它后 StrongBox
#   6) strongbox_off  StrongBox Off
#   7) nomount        nomount：VFS 层，独立，放后面无所谓
#   8) cq_uid_seccomp UID 过滤：seccomp 层，独立；已装则跳过，避免覆盖名单
ORDER="zygisksu zygisk_lsposed hma_oss_zygisk zygisk_fusehide oh_my_keymint strongbox_off nomount cq_uid_seccomp"

# bundle 源里这些 id 的已装版本不覆盖（配置在模块目录里，重装会丢名单）
KEEP_CFG="cq_uid_seccomp"
KS=""
for c in /data/adb/ksud /data/adb/ksu/bin/ksud; do
  [ -x "$c" ] && KS="$c" && break
done

fetch_json() {  # $1=url $2=成功标记
  case "$1" in
    *github*|*githubusercontent*)
      # github 直连基本不通，先镜像：省掉两次各 8 秒的白等
      for m in https://gh-proxy.org/ https://gh-proxy.com/; do
        j=$(curl -sL --max-time 12 "$m$1" </dev/null 2>/dev/null)
        case "$j" in *"$2"*) printf '%s' "$j"; return 0 ;; esac
      done
      return 1
      ;;
  esac
  # 自有域名（非 github）没有镜像可走，直连两次
  tries=0
  while [ "$tries" -lt 2 ]; do
    tries=$((tries+1))
    j=$(curl -sL --max-time 8 "$1" </dev/null 2>/dev/null)
    case "$j" in *"$2"*) printf '%s' "$j"; return 0 ;; esac
  done
  return 1
}

jfield() {  # $1=json $2=字段名
  printf '%s' "$1" | tr -d '\n' | sed -n \
    "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\{0,1\}\([^\",}]*\).*/\1/p" | sed 's|\\/|/|g'
}

installed_code() {  # $1=id
  p=/data/adb/modules/$1/module.prop
  [ -f "$p" ] && grep -m1 '^versionCode=' "$p" 2>/dev/null | cut -d= -f2
}

installed_ver() {  # $1=id 取版本名（去掉空格后的括号说明）
  p=/data/adb/modules/$1/module.prop
  [ -f "$p" ] && grep -m1 '^version=' "$p" 2>/dev/null | cut -d= -f2 | sed 's/[ (].*//'
}

# 统一解析：输出 "最新版本|最新版本码|下载地址"，失败返回 1
# $3=id 用来落缓存：源抖动时回退到上次抓到的结果，避免误报"源不通"
resolve() {  # $1=类型 $2=源地址 $3=id
  # bundle：没有在线源，直接读模块内置包里的 module.prop，不联网不落缓存
  if [ "$1" = "bundle" ]; then
    f=$K/assets/$2
    [ -f "$f" ] || return 1
    p=$(unzip -p "$f" module.prop 2>/dev/null)
    nv=$(printf '%s' "$p" | grep -m1 '^version=' | cut -d= -f2)
    nc=$(printf '%s' "$p" | grep -m1 '^versionCode=' | cut -d= -f2)
    [ -z "$nv" ] && return 1
    printf '%s|%s|local:%s' "$nv" "$nc" "$f"
    return 0
  fi
  mkdir -p "$META" 2>/dev/null
  cf=$META/$3.json
  if [ "$1" = "gh" ]; then
    j=$(fetch_json "https://api.github.com/repos/$2/releases/latest" '"tag_name"')
  else
    j=$(fetch_json "$2" '"version"')
  fi
  if [ -n "$j" ]; then
    printf '%s' "$j" > "$cf" 2>/dev/null
  elif [ -f "$cf" ]; then
    echo "# $3 源暂时不通，用上次缓存的版本信息" >&2
    j=$(cat "$cf")
  else
    return 1
  fi

  if [ "$1" = "gh" ]; then
    nv=$(jfield "$j" tag_name | sed 's/^v//')
    zu=$(printf '%s' "$j" | tr -d '\n' | grep -o '"browser_download_url"[^,]*\.zip"' \
         | head -1 | sed 's/.*"\(https[^"]*\)".*/\1/')
    nc=$(basename "$zu" 2>/dev/null | sed -n 's/.*-\([0-9][0-9]*\)-[^-]*\.zip$/\1/p')
  else
    nv=$(jfield "$j" version)
    nc=$(jfield "$j" versionCode)
    zu=$(jfield "$j" zipUrl)
  fi
  [ -z "$zu" ] && return 1
  printf '%s|%s|%s' "$nv" "$nc" "$zu"
}

# 单个框架的完整判断，输出一行 PKG|...（check 与 check-one 共用）
row_line() {  # $1=id $2=名字 $3=源类型 $4=源地址 $5=说明
  rid=$1; rname=$2; rtype=$3; rsrc=$4; rdesc=$5
  cur=$(installed_code "$rid")
  r=$(resolve "$rtype" "$rsrc" "$rid")
  if [ -z "$r" ]; then
    if [ -n "$cur" ]; then echo "PKG|$rid|$rname|已装|$cur|-|-|neterr|$rdesc"
    else                    echo "PKG|$rid|$rname|未装|-|-|-|neterr|$rdesc"; fi
    return
  fi
  nv=$(printf '%s' "$r" | cut -d'|' -f1)
  nc=$(printf '%s' "$r" | cut -d'|' -f2)
  if [ -z "$cur" ]; then
    echo "PKG|$rid|$rname|未装|-|$nv|$nc|new|$rdesc"
  elif [ "$rtype" = "gh" ]; then
    # GitHub 源没有 versionCode，直接比版本名
    iv=$(installed_ver "$rid")
    if [ "$iv" = "$nv" ]; then echo "PKG|$rid|$rname|已装|$cur|$nv|$nc|ok|$rdesc"
    else                        echo "PKG|$rid|$rname|已装|$cur|$nv|$nc|new|$rdesc"; fi
  elif [ -n "$nc" ] && [ "$nc" -gt "$cur" ] 2>/dev/null; then
    echo "PKG|$rid|$rname|已装|$cur|$nv|$nc|new|$rdesc"
  else
    echo "PKG|$rid|$rname|已装|$cur|$nv|$nc|ok|$rdesc"
  fi
}

# ---------- 一键安装（后台两阶段：先全部下载，齐了再按顺序装） ----------
pp() { echo "PP|$1|$2|$3|$4|$5" >> "$PIPE"; }   # 阶段 序号 名字 状态 备注

pipe_worker() {
  rm -f "$PIPED"
  : > "$PIPE"
  mkdir -p "$DL" 2>/dev/null
  pp S 0 "准备" run "读目录表"
  [ -f "$CAT" ] || { echo "$(date +%s) fail 缺目录表" > "$PIPED"; rm -f "$PIPEPID"; return; }

  # 阶段一：全部下载到 $DL（bundle 源用内置包，不联网）
  total=0; got=0; bad=0
  for id in $ORDER; do
    row=$(grep -m1 "^$id|" "$CAT" 2>/dev/null)
    [ -z "$row" ] && continue
    name=$(printf '%s' "$row" | cut -d'|' -f2)
    type=$(printf '%s' "$row" | cut -d'|' -f3)
    src=$(printf '%s' "$row" | cut -d'|' -f4)
    total=$((total+1))
    if [ "$type" = "bundle" ]; then
      if [ -f "$K/assets/$src" ]; then
        got=$((got+1)); pp D "$total" "$name" ok "内置包"
      else
        bad=$((bad+1)); pp D "$total" "$name" fail "内置包不见了"
      fi
      continue
    fi
    r=$(resolve "$type" "$src" "$id")
    if [ -z "$r" ]; then bad=$((bad+1)); pp D "$total" "$name" fail "更新源打不通"; continue; fi
    nv=$(printf '%s' "$r" | cut -d'|' -f1)
    zu=$(printf '%s' "$r" | cut -d'|' -f3)
    out=$DL/$id.zip
    rm -f "$out"
    pp D "$total" "$name" dl "下 $nv"
    curl -sL --max-time 240 -o "$out" "https://gh-proxy.org/$zu" </dev/null 2>/dev/null
    sz=$(stat -c %s "$out" 2>/dev/null); [ -z "$sz" ] && sz=0
    if [ "$sz" -lt 10240 ]; then
      rm -f "$out"
      curl -sL --max-time 240 -o "$out" "https://gh-proxy.com/$zu" </dev/null 2>/dev/null
      sz=$(stat -c %s "$out" 2>/dev/null); [ -z "$sz" ] && sz=0
    fi
    if [ "$sz" -lt 10240 ] || ! unzip -l "$out" >/dev/null 2>&1; then
      bad=$((bad+1)); pp D "$total" "$name" fail "只拿到 ${sz}B"; rm -f "$out"
      continue
    fi
    got=$((got+1)); pp D "$total" "$name" ok "$nv"
  done
  pp K "$total" "下载阶段" "$([ "$bad" = 0 ] && echo ok || echo fail)" "$got/$total 就绪"

  # 一个没下来就整体不动：宁可重来，也别装一半
  if [ "$bad" != 0 ]; then
    echo "$(date +%s) fail $bad 个没下来，整轮已中止，一个都没装" > "$PIPED"
    rm -f "$PIPEPID"
    return
  fi
  if [ -z "$KS" ]; then
    echo "$(date +%s) fail 没找到 ksud" > "$PIPED"; rm -f "$PIPEPID"; return
  fi

  # 阶段二：按 ORDER 顺序装；已装同版或更新版的跳过（保护已有配置，例如 UID 名单）
  n=0; inst=0; skip=0; f=0
  for id in $ORDER; do
    row=$(grep -m1 "^$id|" "$CAT" 2>/dev/null)
    [ -z "$row" ] && continue
    name=$(printf '%s' "$row" | cut -d'|' -f2)
    type=$(printf '%s' "$row" | cut -d'|' -f3)
    src=$(printf '%s' "$row" | cut -d'|' -f4)
    n=$((n+1))
    if [ "$type" = "bundle" ]; then zf=$K/assets/$src; else zf=$DL/$id.zip; fi
    [ -f "$zf" ] || { f=$((f+1)); pp I "$n" "$name" fail "包不在了"; continue; }
    iv=$(installed_code "$id"); [ -z "$iv" ] && iv=0
    zv=$(unzip -p "$zf" module.prop 2>/dev/null | grep -m1 '^versionCode=' | cut -d= -f2)
    [ -z "$zv" ] && zv=0
    must=0
    case " $KEEP_CFG " in *" $id "*) [ "$iv" -gt 0 ] && must=1 ;; esac
    if [ -n "$iv" ] && [ "$iv" -gt 0 ] && [ "$zv" -gt 0 ] && [ "$zv" -le "$iv" ] 2>/dev/null; then
      skip=$((skip+1)); pp I "$n" "$name" skip "已是 v$iv"; continue
    fi
    if [ "$must" = 1 ]; then
      skip=$((skip+1)); pp I "$n" "$name" skip "已装，配置保留不动"; continue
    fi
    pp I "$n" "$name" run "安装中"
    if "$KS" module install "$zf" >/dev/null 2>&1; then
      inst=$((inst+1)); pp I "$n" "$name" ok "已写入 modules_update"
    else
      f=$((f+1)); pp I "$n" "$name" fail "ksud 报错"
    fi
  done
  st=ok; [ "$f" != 0 ] && st=fail
  echo "$(date +%s) $st 装 $inst 个 · 跳过 $skip 个 · 失败 $f 个，重启后生效" > "$PIPED"
  rm -f "$PIPEPID"
}

pipe_start() {
  mkdir -p /data/adb/envkit 2>/dev/null
  if [ -f "$PIPEPID" ]; then
    p=$(cat "$PIPEPID" 2>/dev/null)
    if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
      echo "PP|S|0|一键安装|run|已经在跑了，等它结束"; return
    fi
  fi
  [ -z "$KS" ] && { echo "PP|S|0|一键安装|fail|没找到 ksud，装不了"; return; }
  rm -f "$PIPED"; : > "$PIPE"
  setsid /system/bin/sh "$0" _pipe >/dev/null 2>&1 &
  echo $! > "$PIPEPID"
  echo "PP|S|0|一键安装|run|后台开始：先下载，齐了再装"
}

pipe_show() {
  [ -f "$PIPE" ] || { echo "PP|S|0|一键安装|info|还没有跑过"; return; }
  cat "$PIPE" 2>/dev/null
  if [ -f "$PIPED" ]; then
    st=$(cut -d' ' -f2 "$PIPED" 2>/dev/null)
    msg=$(cut -d' ' -f3- "$PIPED" 2>/dev/null)
    echo "PD|$st|$msg"
  elif [ -f "$PIPEPID" ] && kill -0 "$(cat "$PIPEPID" 2>/dev/null)" 2>/dev/null; then
    echo "PD|run|进行中"
  fi
}

case "$1" in

  list)
    # 纯本地读取，不联网，用来把列表先铺出来（前端骨架）
    while IFS='|' read -r id name type src desc <&3; do
      case "$id" in ''|\#*) continue ;; esac
      c=$(installed_code "$id"); [ -z "$c" ] && c="-"
      v=$(installed_ver "$id");  [ -z "$v" ] && v="-"
      echo "META|$id|$name|$c|$v|$desc"
    done 3< "$CAT"
    echo "SRC|${KS:-无 ksud}"
    ;;

  check)
    [ -f "$CAT" ] || { echo "缺少目录表：$CAT"; exit 1; }
    CHK=$META/.chk
    rm -rf "$CHK"; mkdir -p "$CHK" 2>/dev/null
    # 先把清单落成文件：并行子进程不能再抢 stdin
    grep -v '^#' "$CAT" | grep -v '^$' > "$CHK/list"
    total=$(wc -l < "$CHK/list" | tr -d ' ')
    [ -z "$total" ] && { echo "目录表是空的"; exit 1; }
    echo "# $total 个源并行请求（不逐个等待）"
    n=0
    while IFS='|' read -r id name type src desc <&3; do
      case "$id" in ''|\#*) continue ;; esac
      n=$((n+1))
      ( row_line "$id" "$name" "$type" "$src" "$desc" > "$CHK/$n.res" 2>&1 ) &
    done 3< "$CHK/list"
    wait
    i=0
    while [ "$i" -lt "$n" ]; do
      i=$((i+1))
      cat "$CHK/$i.res" 2>/dev/null
    done
    rm -rf "$CHK"
    echo "# 检查完毕（$n 个源并行）"
    ;;

  check-one)
    id=$2
    [ -z "$id" ] && { echo "缺少框架 id"; exit 1; }
    row=$(grep -m1 "^$id|" "$CAT" 2>/dev/null)
    [ -z "$row" ] && { echo "目录表里没有：$id"; exit 1; }
    echo "# 单独检查 $id"
    row_line "$(printf '%s' "$row" | cut -d'|' -f1)" \
             "$(printf '%s' "$row" | cut -d'|' -f2)" \
             "$(printf '%s' "$row" | cut -d'|' -f3)" \
             "$(printf '%s' "$row" | cut -d'|' -f4)" \
             "$(printf '%s' "$row" | cut -d'|' -f5)"
    ;;

  install)
    id=$2
    [ -z "$id" ] && { echo "缺少框架 id"; exit 1; }
    row=$(grep -m1 "^$id|" "$CAT" 2>/dev/null)
    [ -z "$row" ] && { echo "目录表里没有：$id"; exit 1; }
    name=$(printf '%s' "$row" | cut -d'|' -f2)
    type=$(printf '%s' "$row" | cut -d'|' -f3)
    src=$(printf '%s' "$row" | cut -d'|' -f4)

    # bundle：免下载，直接装模块内置包
    if [ "$type" = "bundle" ]; then
      out=$K/assets/$src
      [ -f "$out" ] || { echo "内置包不存在：$out（envkit 包损坏？重装 envkit）"; exit 1; }
      unzip -l "$out" >/dev/null 2>&1 || { echo "内置包不是合法 zip，已中止"; exit 1; }
      [ -z "$KS" ] && { echo "没找到 ksud，无法自动安装：$out"; exit 1; }
      echo "# 安装内置包 $src"
      "$KS" module install "$out" 2>&1 | sed 's/^/  /'
      echo "# 完成，重启后生效"
      exit 0
    fi

    echo "# 读取 $name 的更新信息"
    r=$(resolve "$type" "$src" "$id") || { echo "更新源不可达，检查网络后重试"; exit 1; }
    nv=$(printf '%s' "$r" | cut -d'|' -f1)
    zu=$(printf '%s' "$r" | cut -d'|' -f3)
    echo "# 目标版本 $nv"

    mkdir -p "$DL" 2>/dev/null
    out=$DL/$id.zip
    rm -f "$out"
    echo "# 下载中（gh-proxy.org）"
    curl -sL --max-time 240 -o "$out" "https://gh-proxy.org/$zu" </dev/null 2>/dev/null
    sz=$(stat -c %s "$out" 2>/dev/null); [ -z "$sz" ] && sz=0
    if [ "$sz" -lt 10240 ]; then
      echo "# 镜像慢，改走 gh-proxy.com"
      rm -f "$out"
      curl -sL --max-time 240 -o "$out" "https://gh-proxy.com/$zu" </dev/null 2>/dev/null
      sz=$(stat -c %s "$out" 2>/dev/null); [ -z "$sz" ] && sz=0
    fi
    if [ "$sz" -lt 10240 ]; then
      echo "下载失败：只拿到 $sz 字节，稍后重试"
      exit 1
    fi
    echo "# 下载完成 $(du -h "$out" 2>/dev/null | cut -f1)"
    if ! unzip -l "$out" >/dev/null 2>&1; then
      echo "下载到的不是合法 zip，已中止"
      exit 1
    fi

    [ -z "$KS" ] && { echo "没找到 ksud，无法自动安装：$out"; exit 1; }
    echo "# 交给 ksud 安装"
    "$KS" module install "$out" 2>&1 | sed 's/^/  /'
    echo "# 完成，重启后生效"
    ;;

  pipeline)  pipe_start ;;
  pshow)     pipe_show ;;
  _pipe)     pipe_worker ;;

  *)
    echo "用法：store.sh list | check | check-one <id> | install <id> | pipeline | pshow"
    ;;
esac