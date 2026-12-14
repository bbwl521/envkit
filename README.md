# 环境体检工具箱 (envkit)

一个跑在 KernelSU 上的模块，用来回答三个问题：

1. **检测方从这台手机能读到什么**（不是"我藏了没有"，是"它到底看得见什么"）
2. **这个 App 有没有能力做那种检测**（getpriority 侧信道，看它的 dex 里有没有这段代码）
3. **这些痕迹该交给哪一层去藏**（HMA 藏包 / FuseHide 藏路径 / UID 过滤拦 syscall / 干脆杀人）

体检本身只读；会写东西的只有四件事，都在下面「会写什么」里逐条列了。

当前版本 **0.6.9 / versionCode 37**。

---

## 它能干什么

### 总览：暴露面评分 + 检测前预检

**暴露面评分**（0-100）：读启动链属性、调试开关、SELinux、vbmeta 大小与分区一致性、`/data/adb` 权限边界、隐藏模块层数，出一个分数和红黄绿清单。选了目标 App 之后会再以它的 uid 实测一遍，把实测结果并进同一份评分。

**检测前预检**（`bin/precheck.sh`，约 13 秒）：只看侧信道，六项——

| 项 | 查什么 | 怎么判 |
|---|---|---|
| maps | 哪个进程的 maps 里出现了框架路径 | 按 **工具自身 / 系统组件 / 已知检测器 / 普通应用** 四类分开计数，只有「已知检测器自己看到」才判红 |
| 分身 | 非主用户的进程（`uid = userId*100000 + appId`，userId ≥ 1 才是工作资料/分身） | 有就是多用户环境。`90000~99999` 是 isolated 沙箱进程（WebView 等），单独计数、不算分身 |
| 残留 | `/data/local/tmp` 与 `/sdcard` 顶层的文件名 | 按 magisk / ksu / shizuku / 模块包等字形匹配，报完整路径，区分目录（改名/移走）和文件（删） |
| Shizuku | 包是否在册 | Shizuku 是强 root 信号 |
| 权限名单 | 无障碍服务与通知监听 | 名单里有 root 工具类应用必红 |
| 日志 | logcat 里的**注入框架**关键字 | 只认 lspd / lsposed / zygisk / fusehide / nomount；ksu 内核模块自己刷的日志不算（否则这条永远红） |

maps 这一项的分层是这版的重点：KernelSU 管理器、系统相册、系统天气这类进程"看到框架路径"是它们存在的理由，抓出来报红只会让人对红色脱敏。真正有意义的是**检测器自己 grep 自己的 maps**——那种情况下它一定能发现你，说明 FuseHide 没把它列进隐藏名单。

**检测前清场**（`bin/prep.sh`）：只做手动做不到的两件事——

- `logcat -b all -c`：清日志缓冲。部分检测会把日志里的 LSPosed 关键字读进自己的堆，报 native heap 残留
- `kill -9 org.ifaa.aidl.manager`：这个宿主 `am force-stop` 无效（pid 不变），只有 kill 才能让"有 uid 无包名"的侧证据消失

root 工具、最近任务这类，按钮不管，得你自己划。按钮会延迟 3 秒把管理器自身也停掉，让回执先渲染完。

### 应用：谁被藏了

列出所有第三方应用及其 uid，一个开关控制它在 NoMount 排除名单里的状态。

**语义容易搞反，这里说清楚**：NoMount 默认对**所有** App 做挂载重定向（=隐藏），它维护的反而是"排除名单"——

- 开关**打开** = 不在排除名单 = 被隐藏
- 开关**关闭** = 进了排除名单 = 检测类 App 能看到真实的 `/data/adb`

隐藏工具箱里勾"挂载"会把它写进排除名单，语义正好相反，这就是"越藏越露"的根源。

### UID：列表级拦截

管理 `cq_uid_seccomp` 的名单（`bin/uidfilter.sh`）。被加进名单的 App，它自己发出的 `getpriority(2)` 会被 seccomp 拦掉——这是唯一能对付 getpriority 侧信道的手段，因为这条 syscall 问的是"这个 uid 下有没有进程"，跟包可见性完全无关，HMA 藏得再干净也堵不住。

**名单里不要放做交叉验证的检测器。** 实测把 Maple 加进名单后它立刻报「隐藏 uid 风险」——因为它同时查包名和 uid，你拦了 uid，它反而确定你在藏。

### 视角：以检测器的身份看自己

两个子页签：

**应用视角**：选一个 App，用**它自己的 uid** 去读这台机器——能不能看见 `/data/adb`、能不能看见模块目录、`/proc` 下各进程的 maps/mounts 是否可读、SELinux 域是什么。读得到就是暴露，读不到就是这一层真的挡住了。这是本模块的核心：以前只能靠逆向检测器才知道它看什么，现在它看什么你就看什么。

**getpriority 扫描**：全机扫第三方应用的 APK，`unzip -p <apk> 'classes*.dex' | grep -c getpriority`，只认 dex（so 里的命中全是 libunity / libvolcenginertc 这类三方 SDK 噪声，不算）。命中清单里每行可以单独「加入名单」。

扫描是后台 + 4 路并行（按 `nproc` 切片，单个 APK 20 秒超时），83 个应用从 54 秒压到 17 秒。

### 商店：按依赖顺序装一套

8 个过检测相关模块，一键装全部：

顺序固定在 `bin/store.sh` 的 `ORDER` 里，因为 Zygisk 底座必须在前面——它们是按层挂的：

```
zygisksu → zygisk_lsposed → hma_oss_zygisk → zygisk_fusehide
→ oh_my_keymint → strongbox_off → nomount → cq_uid_seccomp
```

流程是两阶段的：先把 8 个全部下载到 `dl/`，**任何一个没下来整轮中止，一个都不装**；齐了才按顺序 `ksud module install`。已装同版或更新版会跳过，`cq_uid_seccomp` 只要已装就一律跳过（防止覆盖你手写的名单）。

装完不会自动重启，界面才露出「立即重启」按钮。8 个全齐时「一键装全部」会自己收起来。

模块状态是**三态**判定，不是简单看 `disable` 文件：

- 启用 = 正常
- 有 `disable` 文件，但 `/proc` 里有进程加载了它的代码（排除它自己 APK 的进程）= **正常，换后端运行**
- 两种都没有 = 未执行

第三种情况是真实存在的：FuseHide 会自己写 `disable` 让位，然后在 MediaProvider 进程里干活。只看 `disable` 文件会误报"已停用"。

---

## 会写什么（只读以外的全部动作）

| 脚本 | 触发 | 写入 |
|---|---|---|
| `bin/precheck.sh run` | 总览点「预检」 | 不写（只读 `/proc`、`settings`、`logcat`、目录名） |
| `bin/precheck.sh clean` | 总览点「清残留」 | 删 `/data/local/tmp` 下除 `rish`、`rish_shizuku.dex` 外的条目；不碰 `/sdcard` |
| `bin/prep.sh` | 总览点「清日志缓存」 | 清 logcat 缓冲；kill 一个宿主进程；延迟停掉自身管理器 |
| `bin/uidfilter.sh` | UID 页 | 写 `cq_uid_seccomp` 的配置（名单 + 生效） |
| `bin/store.sh install/pipeline` | 商店 | 下载 zip 到 `dl/`，`ksud module install` |
| `bin/restore.sh` | 总览「刷机恢复」 | 把 `assets/restore/` 里的配置/模块写回设备 |
| `bin/gprio.sh open <包名>` | 视角页点「打开」 | 拉一次 App（只由按钮触发，不自动） |

脚本都是 `sh script` 调用，不依赖可执行位。

---

## 前提与边界

**前提**

- **KernelSU**（Zygisk Next + LSPosed 那套），Magisk 没测
- 只在一台机器上验证过：Redmi M098FE / HyperOS 4 / Android 17 / 内核 6.12.69；**其他机型、其他 ROM 不保证可用**，尤其 boot 与内核版本对不上的，别硬刷
- 装模块要重启；加 UID 名单会 force-stop 一次对应应用

**做不到**

- 不碰 TEE / KeyStore 证明链。这类是原理性限制，隐藏层解决不了
- 不管服务端历史指纹
- 用户态抹不掉"某个 uid 存在"这件事。想彻底看不见某个进程只有 KPM 级内核 hook 一条路，代价是模块崩了整机开不了机，本模块不提供
- 银行、支付、金融类 App 不要加进任何名单，也别指望它

---

## 安装

```
把 envkit-x.y.z.zip 丢进 KernelSU → 模块 → 从本地安装 → 重启
```

WebUI 从模块卡片的「打开」进入。注意：要在管理器里打开，普通浏览器打开会是空白（拿不到 `ksu` 对象）。

WebUI 里的 webroot 与 bin 是单文件读取的，改完直接覆盖对应文件即可生效，不用重启；只有 `module.prop` 和 `service.sh` 这类开机阶段的东西要重启。

---

## 目录结构

```
action.sh / customize.sh / service.sh / module.prop
bin/
├── precheck.sh   检测前预检（六项侧信道，run / clean）
├── score.sh      仪表盘评分（属性层 + 可选的目标 uid 实测）
├── probe.sh      以指定 uid 实测能读到什么
├── gprio.sh      getpriority：live / sweep / cap / open / scanall
├── uidfilter.sh  cq_uid_seccomp 名单管理
├── store.sh      商店：list / check / install / pipeline
├── prep.sh       清场：清日志 + 清寄生宿主
├── restore.sh    刷机一键恢复
├── modules.sh    模块三态状态
├── apps.sh       第三方应用列表与隐藏开关
├── scan.sh       暴露面扫描
└── catalog.tsv   商店清单（id | 名称 | 类型 | 源）
webroot/
├── index.html    骨架：头部、导航、一个 <view/>
├── css/          theme.css / components.css / app.css
├── js/core.js    exec 串行队列 + 超时 + base64 输出还原
├── lib/          vue.global.prod.js（本地，不连 CDN）
└── app/
    ├── store.js      全局状态 + TABS + 忙碌态
    ├── main.js       注册 5 个页面与 <mods-panel/>
    ├── jobs.js       后台任务 + 实时日志
    ├── components/   AppPicker.js
    └── views/        DashView / AppsView / UidView / ProbeView / StoreView / ModsView
assets/
├── strongbox_off-v2.5.1.zip
└── restore/        刷机恢复用的 apk / modules / config（config 里是个人配置快照，不进 git）
_devlog/            按日期记录每一步改动的动机与实测数据
```

设备侧状态目录：`/data/adb/envkit/`（`jobs/` 日志、`scan.out` 扫描结果、`pipe.*` 安装进度、`probe.target` 当前实测目标）。

---

## 前端约定

- 所有 shell 调用走 `Core.sh()`，**不要直接 `ksu.exec`**：管理器通道同一时间只能跑一条命令，并发会互相卡死
- 输出用 `标记|字段…` 单行格式，前端 `Core.parse(raw, '标记')` 解析；多行输出会被管理器截断，所以 `core.js` 会整体压成单行 base64 再还原
- 长任务走 `EK.Jobs.run()`：脚本丢后台，输出写 `jobs/<id>.log`，前端每 400ms 读一次，读到 `__DONE` 算结束。脚本用 `# 说明` 开头写进度行，面板只显示这些行
- 新增页面：`views/XxxView.js` 里导出 `EK.XxxView`，`main.js` 注册，`store.js` 的 `TABS` 加一项

---

## 版本记录（摘要）

| 版本 | 变化 |
|---|---|
| 0.6.9 | 修「没双开也报分身」：9xxxx 是 isolated 沙箱进程，不是双开；改按 userId 判定。残留项报完整路径，不再匹配本模块自己的报告目录 |
| 0.6.8 | maps 命中分四类归属（工具/系统/检测器/普通应用）；残留项区分目录与文件；logcat 只认注入框架关键字 |
| 0.6.7 | 新增检测前预检：maps / 分身 / 残留 / Shizuku / 权限名单 / 日志，六项 |
| 0.6.5 | 修「装齐了还显示还没跑过又点不动」；确认不是 busy 卡死 |
| 0.6.4 | 8 个模块装齐后「一键装全部」自动收起 |
| 0.6.3 | 商店一键按依赖顺序装（两阶段：全下齐才装），修 catalog 里 UID 过滤 bundle 路径 |
| 0.6.2 | 模块页并进商店页，页签 6 → 5 |
| 0.6.1 | 删「隐藏归属汇总」：它 grep 的是模块自身包名，不是真正生效的规则 |
| 0.6.0 | 视角页拆两段子页签，getpriority 命中清单逐行加入名单 |
| 0.5.9 | 全机扫描改后台 + 4 路并行，83 个应用 54 秒 → 17 秒 |
| 0.5.8 | 新增 scanall（dex 静态命中）与批量加入名单 |
| 0.5.7 | 视角列表只留包名 + uid，溢出 UI 全删 |
| 0.5.6 | 撤掉"没进程就自动拉起"（它导致点列表会随机跳到别的 App） |
| 0.5.4 | 模块状态从"看 disable 文件"改成"看有没有真的在干活"（三态） |
| 0.5.3 | 修 `pidof 包名` 永不匹配（comm 被截 15 字符）与 `ps -A -o` 输出不稳 |

完整过程见 `_devlog/`。

---

## 第三方资源

`assets/restore/` 里的 APK 与模块 zip 都是**别人写的**，版权归各自作者（FuseHide / HMA-OSS / Shizuku / Zygisk Next / LSPosed / Keymint / NoMount / cq_uid_seccomp），这里只作为刷机恢复的离线副本。用之前请先看原作者的许可；如果要公开发布本仓库，建议把 `assets/restore/apk|modules` 换成下载链接，别把别人的成品打进来。

---

## 免责

这是给**自己的手机**做环境体检的工具。它不保证你能过任何特定检测，也不保证刷了不出事。用它去骗过别人的风控、破解他人服务，与作者无关。刷机有风险，请先确认你知道怎么把 boot 刷回来。