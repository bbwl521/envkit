#!/system/bin/sh
# prep.sh —— 检测前清场：只做「人手做不到」的那两件事
# 触发阶段：用户在总览页点「清日志 + 清寄生宿主」时手动触发（root 通道执行）
# 为什么只剩两件：关掉 root 工具（HMA / MT / 春秋 / Maple / Duck / Shizuku）用户自己在
#   最近任务里划掉就行，替用户杀既没必要也容易误伤（Shizuku 一死 rish 通道就断）。
#   但下面这两件没有界面入口，只能 root 做：
#     1) 清 logcat —— 检测器会把日志里的 LSPosed 关键字读进自己堆，报「Native heap residual」
#     2) kill 寄生宿主 —— am force-stop 对它无效，只有 kill -9 才能让侧信道证据消失
# 逐条命令说明：
#   logcat -b all -c              作用：清掉所有日志缓冲；读写：只清缓冲，不写文件、不改配置
#   pidof org.ifaa.aidl.manager   作用：取 LSPosed 寄生管理器宿主 pid；读写：只读 /proc
#   kill -9 <pid>                 作用：强杀该宿主；am force-stop 对它无效（pid 不变），
#                                 系统重建的干净进程不带寄生管理器
#                                 读写：只改进程状态，不动任何数据
#   echo PREP|名字|结果           作用：给前端一行可解析回执；读写：只写标准输出
#   echo HINT|...                 作用：提醒还得人工做的部分；读写：只写标准输出
#   (sleep 3; am force-stop me.weishu.kernelsu) &
#                                 作用：延迟 3 秒自停管理器（本面板就活在它进程里），
#                                 让回执先渲染完；读写：只改进程状态
# 实测依据：2026-12-12 23:42（q16）kill 寄生宿主后 maple 273/273 ALL CLEAR；
#          2026-12-12 23:55（q31）清 logcat 后 Duck「Native heap residual」归零。

# 1) 清日志缓冲
logcat -b all -c 2>/dev/null
echo "PREP|日志缓冲|已清空"

# 2) 寄生宿主：force-stop 无效，直接 kill -9
pid=$(pidof org.ifaa.aidl.manager 2>/dev/null)
if [ -n "$pid" ]; then
  kill -9 $pid 2>/dev/null
  echo "PREP|寄生宿主|已强杀(系统会重建干净进程)"
else
  echo "PREP|寄生宿主|未运行"
fi

echo "HINT|root 工具请自己划掉：HMA、MT 管理器、春秋、Maple、Duck、Shizuku…|"
echo "HINT|再点一次最近任务的全清（管理器自己也划掉），然后单独打开一个检测器。|"
echo "HINT|管理器 3 秒后自动关闭，这是清场的一部分，不是故障。|"

# 延迟自停：等前端把回执渲染完再停管理器
(sleep 3; /system/bin/am force-stop me.weishu.kernelsu) &