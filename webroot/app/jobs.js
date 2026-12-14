/* app/jobs.js —— 后台任务运行器（实时日志的关键）
   为什么这么写：WebUI 的 exec 是"一次性返回"，命令跑的时候通道被占住，
   没法一边跑一边吐字。所以改成：
     1) 脚本丢到后台跑，输出重定向到 /data/adb/envkit/jobs/<id>.log
     2) 前台立刻返回，再每 400ms 读一次日志文件
   这样才是真正的实时，而不是等命令结束才一次性刷出来。

   约定：脚本用 "# 说明" 开头写进度行，面板只显示这些行，数据行不刷屏

   面板状态存在 EK.S.panel 里，由入口的底部面板组件负责显示。 */

(function(){
  const { sh, shRaw, PREFIX } = window.Core;
  const DIR = '/data/adb/envkit/jobs';
  const POLL_MS = 400;
  const MAX_POLL = 300;          // 最长等 120 秒
  const sleep = ms => new Promise(r => setTimeout(r, ms));

  /* ---------- 面板 ---------- */
  const P = EK.S.panel = Vue.reactive({
    show: false, title: '任务', running: false, ok: false, msg: '', log: '', sec: '0.0'
  });
  let t0 = 0, timer = null, hideTimer = null, closed = false;

  function stopTimers(){ clearInterval(timer); timer = null; clearTimeout(hideTimer); hideTimer = null; }

  EK.Panel = {
    open(title){
      stopTimers();
      closed = false;
      t0 = Date.now();
      P.title = title || '任务';
      P.running = true; P.ok = false; P.msg = '运行中'; P.log = ''; P.sec = '0.0';
      P.show = true;
      timer = setInterval(() => { if (P.running) P.sec = ((Date.now() - t0) / 1000).toFixed(1); }, 200);
    },
    log(txt){ P.log = txt || ''; },
    done(ok, msg){
      if (!P.show) return;
      stopTimers();
      P.running = false; P.ok = !!ok; P.msg = msg || (ok ? '完成' : '失败');
      // 完成后停一会儿自动收起，不挡视线
      hideTimer = setTimeout(() => { if (!closed) this.close(); }, ok ? 1600 : 4000);
    },
    close(){ closed = true; stopTimers(); P.show = false; }
  };

  /* ---------- 任务 ---------- */
  // 日志里只挑进度行；没有进度行就回退成显示全文末尾
  function pick(text){
    const lines = text.split('\n');
    const marks = lines.filter(l => l.charAt(0) === '#').map(l => l.slice(1).trim());
    return marks.length ? marks.join('\n') : lines.slice(-12).join('\n');
  }

  async function cleanup(){
    // 只留最近 10 份日志，别把 /data 堆满
    try{
      await sh('ls -t ' + DIR + '/*.log 2>/dev/null | tail -n +11 | while read f; do rm -f "$f"; done', true);
    }catch(e){ /* 清理失败不影响主流程 */ }
  }

  // 调试用：上一次任务的内部状态（Jobs.last()）
  let last = {};

  /**
   * 跑一个后台任务
   * @param {string} title 面板标题
   * @param {string} cmd   要执行的命令（会自动加 PATH/K 前缀）
   * @returns {Promise<string>} 去掉 __DONE 标记后的完整输出
   */
  EK.Jobs = {
    async run(title, cmd){
      const id = 'j' + Date.now().toString(36);
      const file = DIR + '/' + id + '.log';
      const start = Date.now();
      last = { id, polls: 0, len: 0, rc: null };

      EK.Panel.open(title);

      // 关键：整个任务放到子 shell 里加 & 后台跑，父 shell 立刻返回。
      // 子 shell 自身的 0/1/2 必须全部改成 /dev/null 或文件，否则它会一直握着
      // exec 的 stdout 管道，exec 要等后台任务跑完才返回 —— 表现就是"一直转圈"。
      const bg = PREFIX +
        'mkdir -p ' + DIR + '; : > ' + file + '; ' +
        '( ' + cmd + ' > ' + file + ' 2>&1; echo "__DONE rc=$?" >> ' + file + ' ) ' +
        '> /dev/null 2>&1 < /dev/null &';

      try{
        await shRaw(bg);            // 只负责把任务丢到后台，不关心输出
        last.startMs = Date.now() - start;
      }catch(e){
        EK.Panel.done(false, '启动失败');
        throw e;
      }

      let text = '';
      for (let i = 0; i < MAX_POLL; i++){
        await sleep(POLL_MS);
        try{
          text = await sh('/system/bin/cat ' + file + ' 2>/dev/null', true);
          last.polls++; last.len = text.length;
        }catch(e){ last.err = 'poll:' + ((e && e.message) || e); }
        EK.Panel.log(pick(text));
        if (text.indexOf('__DONE') >= 0) break;
      }

      const m = text.match(/__DONE rc=(\d+)/);
      const rc = m ? m[1] : '?';
      last.rc = rc; last.ms = Date.now() - start;
      let body = text.replace(/__DONE rc=\d+\s*$/, '').trim();

      // 兜底：日志里只有结束标记、没有任何输出时，说明后台重定向这条路在
      // 当前管理器版本上不可靠（实测会丢输出），改用同步执行拿真实结果。
      if (!body){
        last.fallback = true;
        try{ body = String(await sh(cmd) || '').trim(); }
        catch(e){ last.err = 'fallback:' + ((e && e.message) || e); }
      }

      if (rc === '0' || body) EK.Panel.done(true, '完成');
      else if (rc === '?')   EK.Panel.done(false, '没有收到结束标记');
      else                   EK.Panel.done(false, '退出码 ' + rc);

      cleanup();
      return body;
    },
    last(){ return last; }
  };
})();
