/* app/views/DashView.js —— 总览页
   内容：分数环 + 结论 + 三个指标 + 检测前预检 + 检查项清单 + 检测前清场
   数据：bin/score.sh（属性与实测评分）、bin/precheck.sh（六条侧信道预检）

   体检分两轮：第一轮只看属性先出分；若「视角」页选过目标 App，
   第二轮以它的 uid 实测再覆盖结果（目标存在 /data/adb/envkit/probe.target）。 */

(function(){
  const { sh } = window.Core;
  const S = EK.S;

  EK.DashView = {
    template: `
    <div>
      <div class="scorecard">
        <div class="ring">
          <svg width="96" height="96">
            <circle cx="48" cy="48" r="41" fill="none" stroke="rgba(255,255,255,.07)" stroke-width="8"/>
            <circle class="ringbar" cx="48" cy="48" r="41" fill="none" stroke="url(#g1)" stroke-width="8"
                    stroke-linecap="round" :stroke-dasharray="circ" :stroke-dashoffset="ringOff"/>
            <defs><linearGradient id="g1" x1="0" y1="0" x2="1" y2="1">
              <stop offset="0" stop-color="#3b6bf6"/><stop offset="1" stop-color="#8b5cf6"/>
            </linearGradient></defs>
          </svg>
          <div class="val"><b>{{ score }}</b><i>暴露面评分</i></div>
        </div>
        <div class="verdict">
          <div class="t">{{ verdict }}</div>
          <div class="d">{{ verdictD }}</div>
          <div class="chips">
            <span class="chip b">暴露 {{ cnt.bad }}</span>
            <span class="chip w">待确认 {{ cnt.warn }}</span>
            <span class="chip g">正常 {{ cnt.ok }}</span>
          </div>
        </div>
      </div>

      <div class="kpis">
        <div class="kpi"><b>{{ kpi.apps }}</b><span>第三方应用</span></div>
        <div class="kpi"><b>{{ kpi.mods }}</b><span>已装模块</span></div>
        <div class="kpi"><b>{{ kpi.hid }}</b><span>隐藏类模块</span></div>
      </div>

      <div class="sec-title"><span>检测前预检</span>
        <ek-btn k="pc" sm @click="precheck">预检</ek-btn></div>
      <div class="card">
        <div class="hint">
          查的是<b>检测器能读到什么</b>：框架路径进没进应用进程的 maps、有没有分身 uid、
          外部目录的残留文件名、Shizuku 痕迹、无障碍与通知监听名单、日志关键字。<br>
          红色项 = 该去隐藏的方向，不是"已经失败"；工具和系统自身命中会被折叠忽略。<br>
          动过工具（推文件、跑命令）之后日志必然变脏，先点「清日志缓存」再预检。约 20 秒。
        </div>
        <div v-if="!pc.length" class="empty">{{ pcHint }}</div>
        <div v-else>
          <div class="item" v-for="i in pc" :key="i.k">
            <div class="dot" :class="i.lv"></div>
            <div class="k">
              <div class="n">{{ i.t }}</div>
              <div class="v">{{ i.v }}</div>
              <div class="s" :class="{ b: i.lv === 'bad', w: i.lv === 'warn' }">{{ i.s }}</div>
            </div>
          </div>
          <div class="btnrow">
            <ek-btn k="pcprep" sm @click="prep">清日志缓存</ek-btn>
            <ek-btn k="pccln" sm @click="cleanResidue">清 /data/local/tmp 残留</ek-btn>
          </div>
        </div>
        <pre v-if="pcOut">{{ pcOut }}</pre>
      </div>

      <div class="sec-title"><span>检查项</span>
        <ek-btn k="scan" sm @click="fullScan">重新体检</ek-btn></div>
      <div class="card">
        <div v-if="!items.length" class="empty">{{ itemsHint }}</div>
        <div v-else class="item" v-for="i in items" :key="i.n">
          <div class="dot" :class="i.lv"></div>
          <div class="k">
            <div class="n">{{ i.n }}</div>
            <div class="v">{{ i.v }}</div>
            <div class="s" :class="{ b: i.lv === 'bad', w: i.lv === 'warn' }">{{ i.s }}</div>
          </div>
        </div>
      </div>

      <div class="sec-title"><span>检测前清场</span></div>
      <div class="card">
        <div class="hint">
          这里只做<b>手动做不到</b>的两件：清日志缓冲、kill LSPosed 寄生宿主。<br>
          root 工具（HMA、MT、春秋、Maple、Duck、Shizuku）请自己划掉，别指望这个按钮。<br>
          做完再点一次最近任务全清（管理器自己也划掉），然后单独开一个检测器。
        </div>
        <div class="btnrow"><ek-btn k="prep" @click="prep">清日志 + 清寄生宿主</ek-btn></div>
        <pre v-if="prepOut">{{ prepOut }}</pre>
      </div>
    </div>`,

    setup(){
      const { ref, reactive, computed, onMounted } = Vue;

      const score = ref('--');
      const verdict = ref('正在体检…');
      const verdictD = ref('读属性、调试开关、启动链、模块层数');
      const items = ref([]);
      const itemsHint = ref('正在读取…');
      const target = ref('');
      const prepOut = ref('');
      const pc = ref([]);
      const pcHint = ref('还没跑过，点右上角「预检」');
      const pcOut = ref('');
      const kpi = reactive({ apps: '–', mods: '–', hid: '–' });
      const cnt = reactive({ bad: 0, warn: 0, ok: 0 });

      const C = 2 * Math.PI * 41;
      const circ = C.toFixed(1);
      const ringOff = computed(() => (C * (1 - (parseInt(score.value, 10) || 0) / 100)).toFixed(1));

      /* ---------- 体检 ---------- */
      // 第 target 参数为空 = 只看属性；给了包名 = 以该 App 的 uid 实测
      async function refresh(pkg){
        const who = pkg ? pkg.split('.').pop() : '';
        verdict.value = pkg ? ('正在以 ' + who + ' 的 uid 实测…') : '正在执行脚本…';
        const raw = await EK.Jobs.run(pkg ? ('外部视角实测 · ' + who) : '环境体检',
                                     '/system/bin/sh "$K/bin/score.sh"' + (pkg ? ' ' + pkg : ''));
        renderScore(raw, pkg);
      }

      function renderScore(raw, pkg){
        const rows = Core.parse(raw, 'ITEM');
        const sc = Core.parse(raw, 'META').find(r => r[0] === 'score');
        cnt.bad = cnt.warn = cnt.ok = 0;
        Core.parse(raw, 'COUNT').forEach(r => { cnt[r[0]] = parseInt(r[1] || '0', 10); });

        if (!rows.length){
          verdict.value = '体检没有出结果';
          verdictD.value = '脚本没有返回任何检查项，命令通道可能不通。';
          itemsHint.value = '脚本没有返回结果，原始输出：\n' + (String(raw).slice(0, 600) || '（空）');
          items.value = [];
          return;
        }

        const order = { bad: 0, warn: 1, ok: 2, info: 3 };
        items.value = rows.map(r => ({ lv: r[0], n: r[1], v: r[2], s: r[3] }))
                         .sort((a, b) => (order[a.lv] ?? 9) - (order[b.lv] ?? 9));
        score.value = sc ? (parseInt(sc[1], 10) || 0) : 0;
        target.value = pkg || target.value;

        if (cnt.bad > 0){ verdict.value = '还露着 ' + cnt.bad + ' 项'; verdictD.value = '有明确可查的暴露点，先处理红色的。'; }
        else if (cnt.warn > 0){ verdict.value = '基本干净，' + cnt.warn + ' 项待确认'; verdictD.value = '黄色多是“可解释但不像原厂”的差异。'; }
        else { verdict.value = '当前视角干净'; verdictD.value = '可控项都对得上。检测方仍可从 TEE / 服务端比对判断。'; }
        if (target.value) verdictD.value += '（含 ' + target.value + ' 视角实测）';
        EK.toast('体检完成 · ' + score.value + ' 分');
      }

      async function targetOf(){
        try{
          const t = String(await sh('cat /data/adb/envkit/probe.target 2>/dev/null')).trim();
          return (t && !/[\s|]/.test(t)) ? t : '';
        }catch(e){ return ''; }
      }

      async function fullScan(){
        // 串行：先出分，再实测。第二轮失败时保留第一轮的分数
        await EK.run('scan', async () => {
          try{ await refresh(''); }
          catch(e){
            verdict.value = '体检失败';
            verdictD.value = (e && e.message) || String(e);
            itemsHint.value = '体检失败：' + ((e && e.message) || e);
            items.value = [];
            return;
          }
          const t = await targetOf();
          if (t){ try{ await refresh(t); }catch(e){ EK.toast('实测失败，保留属性层结果'); } }
        });
      }

      /* ---------- 指标 ---------- */
      async function loadKpi(){
        try{
          const raw = await sh(
            'n=$(ls -1d /data/adb/modules/*/ 2>/dev/null | wc -l); ' +
            'h=$(ls -1d /data/adb/modules/*/ 2>/dev/null | grep -icE "nomount|fusehide|hma|keymint|lsposed"); ' +
            'a=$(pm list packages -3 2>/dev/null | wc -l); ' +
            'm=$(getprop ro.product.model); d=$(getprop ro.build.display.id); ' +
            'echo "$n|$h|$a|$m|$d"');
          const p = Core.cols(raw.trim());
          kpi.mods = p[0] || '–'; kpi.hid = p[1] || '–'; kpi.apps = p[2] || '–';
          if (p[3]) S.devinfo = p[3] + ' · ' + (p[4] || '') + ' · 界面 v' + S.version;
        }catch(e){ /* 指标失败不打扰用户 */ }
      }

      /* ---------- 检测前清场：只有清日志缓冲 + kill 寄生宿主两件 ---------- */
      async function prep(){
        await EK.run('prep', async () => {
          try{
            const raw = await EK.Jobs.run('检测前清场', '/system/bin/sh "$K/bin/prep.sh"');
            prepOut.value = Core.parse(raw, 'PREP').map(r => r[0] + ' → ' + r[1]).join('\n')
                          + '\n' + Core.parse(raw, 'HINT').map(r => r[0]).join('\n');
            EK.toast('清完了，root 工具和最近任务还得你自己划');
          }catch(e){ EK.toast('失败：' + ((e && e.message) || e)); }
        });
      }

      /* ---------- 检测前预检：六条侧信道 ---------- */
      async function precheck(){
        await EK.run('pc', async () => {
          pcHint.value = '正在扫应用进程的 maps（最慢的一项，约 20 秒）…';
          try{
            const raw = await EK.Jobs.run('检测前预检', '/system/bin/sh "$K/bin/precheck.sh"');
            const order = { bad: 0, warn: 1, ok: 2 };
            const rows = Core.parse(raw, 'PC')
              .map(r => ({ lv: r[0], k: r[1], t: r[2], v: r[3], s: r[4] }))
              .filter(r => r.k !== 'clean')
              .sort((a, b) => (order[a.lv] ?? 9) - (order[b.lv] ?? 9));
            pc.value = rows;
            if (!rows.length) pcHint.value = '预检没有出结果，原始输出：\n' + (String(raw).slice(0, 400) || '（空）');
            const c = {};
            Core.parse(raw, 'PCS').forEach(r => { c[r[0]] = r[1]; });
            EK.toast('预检完成 · 脏 ' + (c.bad || 0) + ' 项 / 待确认 ' + (c.warn || 0) + ' 项');
          }catch(e){
            pcHint.value = '预检失败：' + ((e && e.message) || e);
          }
        });
      }

      async function cleanResidue(){
        await EK.run('pccln', async () => {
          try{
            const raw = await EK.Jobs.run('清理 /data/local/tmp', '/system/bin/sh "$K/bin/precheck.sh" clean');
            pcOut.value = Core.parse(raw, 'PC').map(r => r[2] + ' → ' + r[3]).join('\n');
            EK.toast('清完了，/sdcard 里的只报告不删');
            await precheck();
          }catch(e){ EK.toast('失败：' + ((e && e.message) || e)); }
        });
      }

      onMounted(() => { fullScan(); loadKpi(); });

      return { S, score, verdict, verdictD, items, itemsHint, target, prepOut, kpi, cnt,
               circ, ringOff, fullScan, prep, pc, pcHint, pcOut, precheck, cleanResidue };
    }
  };
})();
