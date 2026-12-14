/* app/views/StoreView.js —— 框架源页
   用途：装/升级过检测相关的大框架（NoMount、FuseHide、HMA、Keymint、LSPosed、Zygisk Next、StrongBox Off）。
        版本来自各框架官方更新源，下载走 gh-proxy 镜像，安装交给 ksud。
        StrongBox Off 无公开在线源（作者 srlihg 无公开仓库），走 bundle 源：
        版本读本地内置包 envkit-store/strongbox_off-v2.5.1.zip 的 module.prop。
        只收过环境检测用得上的框架；无关模块（如爱玩机拓展）与 envkit 自身都不入商店。
   数据：bin/store.sh list | check | check-one <id> | install <id>
   性能：list 纯本地，先把 7 行列表铺出来；check 在脚本里并行跑，7 个源互不等待。
   注意：安装写入 modules_update，重启后生效。StrongBox Off 内置在 envkit 包里，
        装 envkit 时由 customize.sh 一起装；商店行只用于查版本/补装。

   每行的状态：
     idle     还没检查          new    有新版本可装
     checking 正在问源          ok     已是最新
     neterr   源不通            installing 正在下载安装

   0.6.2：页签从 6 个减到 5 个，「模块」并进来 —— 底部 <mods-panel/> 就是原来的模块页内容
          （已装模块的运行状态）。商店管「装什么」，模块状态管「装的在不在跑」，同一页看着顺。 */

(function(){
  const S = '/system/bin/sh "$K/bin/store.sh" ';

  EK.StoreView = {
    template: `
    <div>
      <div class="card">
        <div class="hint">
          版本来自各框架的官方更新源，下载走 gh-proxy 镜像（直连 github 只有十几 KB/s）。<br>
          <b>检查是并行的</b>：8 个源同时请求，不用等前一个回来。<br>
          StrongBox Off 内置在 envkit 包里：装 envkit 会一起装它，这里只查版本/补装。<br>
          只收过检测用得上的框架；无关模块与 envkit 自身不在商店。<br>
          安装交给 ksud 完成，写入 modules_update，<b>重启后生效</b>。
        </div>
        <div class="btnrow"><ek-btn k="chk" pri @click="check">检查框架更新</ek-btn></div>
        <div class="fw-list">
          <div v-if="!rows.length" class="empty">还没有框架清单</div>
          <div v-else class="mod" v-for="r in rows" :key="r.id">
            <div class="st" :class="stCls(r)"></div>
            <div class="info">
              <div class="nm">{{ r.name }}</div>
              <div class="sub2">{{ verText(r) }}</div>
              <div class="sub2 desc">{{ r.desc }}</div>
            </div>
            <div class="ops">
              <template v-if="r.state === 'checking'"><span class="chip w">检查中</span></template>
              <template v-else-if="r.state === 'installing'"><span class="chip w">安装中…</span></template>
              <template v-else-if="r.state === 'new'">
                <ek-btn sm k="fw" @click="fwInstall(r)">{{ r.curCode && r.curCode !== '-' ? '更新' : '安装' }}</ek-btn>
              </template>
              <template v-else-if="r.state === 'ok'"><span class="chip g">已最新</span></template>
              <template v-else-if="r.state === 'neterr'">
                <span class="chip w">源不通</span>
                <ek-btn sm k="re" @click="recheckOne(r)">重查</ek-btn>
              </template>
              <template v-else><span class="chip w">未检查</span></template>
            </div>
          </div>
        </div>
        <pre v-if="out">{{ out }}</pre>
      </div>

      <!-- 一键装全部：只在「有缺的」或「有进度」时出现；装齐了整块收掉（0.6.3 / 0.6.5） -->
      <template v-if="showPipe || pipes.length || canReboot">
        <div class="sec-title"><span>一键装全部 · 按依赖顺序</span></div>
        <div class="card">
          <div class="hint">
            顺序：<b>Zygisk Next</b> 底座 → <b>LSPosed</b> 框架 → HMA / FuseHide / Keymint + StrongBox / nomount / UID 过滤。<br>
            先全部下载，<b>有一个没下来就整轮不动</b>，不下装一半的场子。<br>
            已装同版本或更新的会跳过；UID 过滤已装则一律不动（怕覆盖名单）。<br>
            装完自己点重启，那个按钮才会真正重启。
          </div>
          <div class="btnrow" v-if="showPipe">
            <ek-btn k="pipe" pri @click="pipeAll">一键装全部</ek-btn>
          </div>
          <div v-else class="hint-mini">已有缺的补完，按钮会自己消失。</div>
          <div v-if="pipes.length" class="fw-list">
            <div class="mod" v-for="p in pipes" :key="p.key">
              <div class="st" :class="clsOf(p.state)"></div>
              <div class="info">
                <div class="nm">{{ p.name }}</div>
                <div class="sub2">{{ p.phaseText }}<template v-if="p.note"> · {{ p.note }}</template></div>
              </div>
              <span class="chip" :class="chipOf(p.state)">{{ txtOf(p.state) }}</span>
            </div>
          </div>
          <div v-if="pipeMsg" class="hint-mini">{{ pipeMsg }}</div>
          <div v-if="canReboot" class="btnrow">
            <ek-btn k="reboot" pri @click="doReboot">立即重启，让模块生效</ek-btn>
          </div>
        </div>
      </template>

      <!-- 已装模块状态挪到这里，不再单独占一个页签（0.6.2） -->
      <mods-panel/>
    </div>`,

    setup(){
      const { ref, reactive, computed } = Vue;
      const rows = reactive([]);
      const out = ref('');

      const installed = r => !!r.curCode && r.curCode !== '-';

      function verText(r){
        const has = installed(r);
        switch (r.state){
          case 'checking':    return has ? ('已装 · 版本号 ' + r.curCode + '，正在问源…') : '正在问源…';
          case 'installing':  return '正在下载并安装 ' + (r.nv || '') + '…';
          case 'new':         return has ? ('当前 版本号 ' + r.curCode + ' → ' + r.nv + '（版本号 ' + r.nc + '）')
                                         : ('未安装 · 可装 ' + r.nv + '（版本号 ' + r.nc + '）');
          case 'ok':          return '已装 ' + r.nv + ' · 版本号 ' + r.curCode + '（最新）';
          case 'neterr':      return has ? ('已装 · 版本号 ' + r.curCode + '，本次没取到最新版') : '未安装，本次没取到版本信息';
          default:            return has ? ('已装 ' + (r.curVer || '') + ' · 版本号 ' + r.curCode) : '未安装';
        }
      }

      function stCls(r){
        if (r.state === 'checking' || r.state === 'installing') return 'chk';
        if (r.state === 'neterr') return 'err';
        if (r.state === 'new' || r.state === 'idle') return 'off';
        return '';
      }

      // 脚本的一行（去掉开头的 PKG）是：
      //   [0]编号 [1]名称 [2]已装/未装 [3]已装版本号 [4]最新版本名 [5]最新版本号 [6]状态 [7]说明
      function applyCheck(id, f){
        const r = rows.find(x => x.id === id);
        if (!r) return;
        r.curCode = f[3]; r.nv = f[4]; r.nc = f[5]; r.state = f[6];
        if (f[7]) r.desc = f[7];
      }

      /* ---------- 本地清单：不联网，先把 7 行铺出来 ---------- */
      async function loadList(){
        try{
          const got = Core.parse(await Core.sh(S + 'list'), 'META')
            .map(f => ({ id: f[0], name: f[1], curCode: f[2], curVer: f[3], desc: f[4] || '',
                         nv: '', nc: '', state: 'idle' }));
          if (got.length) rows.splice(0, rows.length, ...got);
        }catch(e){ /* 清单读不到时先显示空，点「检查」会再试一次 */ }
      }

      /* ---------- 并行检查 ---------- */
      async function check(){
        await EK.run('chk', async () => {
          if (!rows.length) await loadList();
          rows.forEach(r => { r.state = 'checking'; });
          try{
            const got = Core.parse(await EK.Jobs.run('检查框架更新', S + 'check'), 'PKG');
            if (!got.length){
              rows.forEach(r => { r.state = 'neterr'; });
              EK.toast('没有拿到任何结果，看下方日志');
              return;
            }
            // 这里 f 是去掉 "PKG" 之后的字段
            got.forEach(f => applyCheck(f[0], f));
            const n = rows.filter(r => r.state === 'new').length;
            EK.toast(n ? ('有 ' + n + ' 个框架可更新') : '全部已是最新');
          }catch(e){
            rows.forEach(r => { if (r.state === 'checking') r.state = 'neterr'; });
            EK.toast('检查失败：' + ((e && e.message) || e));
          }
        });
      }

      /* ---------- 单条重查（源抖动时用，只打一个源，2~12 秒） ---------- */
      async function recheckOne(r){
        await EK.run('re', async () => {
          r.state = 'checking';
          try{
            const f = Core.parse(await Core.sh(S + 'check-one ' + r.id), 'PKG')[0];
            if (!f){ r.state = 'neterr'; EK.toast('还是没拿到'); return; }
            applyCheck(r.id, f);
          }catch(e){ r.state = 'neterr'; EK.toast('重查失败：' + ((e && e.message) || e)); }
        });
      }

      /* ---------- 装/升级框架 ---------- */
      async function fwInstall(r){
        await EK.run('fw', async () => {
          r.state = 'installing';
          EK.Panel.open('安装 · ' + r.name);
          EK.Panel.log('正在取版本信息并下载（最长 3 分钟）…');
          try{
            // 下载是重活，单独给长超时，不走后台任务（避免兜底逻辑重复下载）
            const res = await Core.sh(S + 'install ' + r.id, false, 180000);
            out.value = res;
            const ok = res.indexOf('# 完成') >= 0;
            EK.Panel.done(ok, ok ? '完成' : '未完成');
            EK.toast(ok ? '已安装，重启后生效' : '未完成，看日志');
            if (ok){
              try{
                const f = Core.parse(await Core.sh(S + 'check-one ' + r.id), 'PKG')[0];
                if (f) applyCheck(r.id, f); else r.state = 'neterr';
              }catch(e){ r.state = 'neterr'; }
            }else r.state = 'new';
          }catch(e){
            r.state = 'new';
            EK.Panel.done(false, '失败');
            EK.toast('失败：' + ((e && e.message) || e));
          }
        });
      }

      /* ---------- 一键装全部：起后台活儿 → 轮询进度 → 给重启入口 ---------- */
      // 只在「有缺的」时候露按钮：全装齐了就没它的事（rows 还没读到时先露，别闪空）
      const missing = computed(() => rows.filter(r => !installed(r)).length);
      const showPipe = computed(() => !rows.length || missing.value > 0);

      const pipes = ref([]);        // 进度行（下载阶段 D / 安装阶段 I / 汇总 K）
      const pipeMsg = ref('');
      const canReboot = ref(false);
      let polling = null;

      const PHASE = { D: '下载', I: '安装', K: '汇总', S: '启动' };
      const clsOf = s => (s === 'ok' ? '' : s === 'fail' ? 'err'
                        : s === 'skip' ? 'off' : 'chk');
      const chipOf = s => (s === 'ok' ? 'g' : s === 'fail' ? 'b'
                        : s === 'skip' ? '' : 'w');
      const txtOf = s => ({ ok: '完成', fail: '失败', skip: '跳过',
                            dl: '下载中', run: '进行中', info: '待办' }[s] || s);

      // 把脚本的 PP 行转成页面对象：PP|阶段|序号|名字|状态|备注
      // 同一步会写多条（dl → ok），用 阶段+序号 去重，只留最后一条
      function applyProgress(raw){
        const map = new Map();
        Core.parse(raw, 'PP').forEach(f => {
          const kk = f[0] + '|' + f[1];
          map.set(kk, { key: kk, phase: f[0], name: f[2] || '', state: f[3] || 'info',
                        note: f[4] || '', phaseText: PHASE[f[0]] || '进度' });
        });
        pipes.value = Array.from(map.values())
          // 「还没有跑过」是脚本的占位行，不是真进度，别在页面上留一条假的
          .filter(p => !(p.state === 'info' && p.note === '还没有跑过'));
        const d = Core.parse(raw, 'PD')[0];
        if (!d){ pipeMsg.value = ''; return false; }
        pipeMsg.value = d[1] || '';
        const st = d[0];
        if (st === 'run'){ canReboot.value = false; pipeMsg.value = '进行中：' + (d[1] || ''); return true; }
        canReboot.value = (st === 'ok');
        return false;
      }

      async function pollOnce(){
        try{
          return applyProgress(await Core.sh(S + 'pshow', false, 15000));
        }catch(e){ return true; }   // 读不到就当前面还在跑，下一轮再试
      }

      async function pipeAll(){
        await EK.run('pipe', async () => {
          pipes.value = []; pipeMsg.value = ''; canReboot.value = false;
          try{
            const start = await Core.sh(S + 'pipeline', false, 15000);
            if (start.indexOf('fail') > 0){
              pipeMsg.value = start.split('|').pop() || '起不来';
              EK.toast('起不来：' + pipeMsg.value);
              return;
            }
          }catch(e){ EK.toast('起不来：' + ((e && e.message) || e)); return; }
          // 下载可能好几分钟，2 秒一轮、最多 5 分钟
          if (polling) clearInterval(polling);
          let n = 0;
          polling = setInterval(async () => {
            n++;
            const running = await pollOnce();
            if (!running || n >= 150){
              clearInterval(polling); polling = null;
              // 装过一轮就重读已装版本，好让「一键装全部」按钮自己收起来
              if (canReboot.value) loadList();
              if (n >= 150) pipeMsg.value = '时间有点长，回头点进来的进度还在，可以稍后再看';
              else if (canReboot.value) EK.toast('全部装好了，点重启生效');
              else EK.toast('没装完，看下面哪一行红了');
            }
          }, 2000);
        });
      }

      async function doReboot(){
        await EK.run('reboot', async () => {
          try{
            await Core.sh('svc power reboot', true, 5000);
          }catch(e){
            try{ await Core.sh('reboot', true, 5000); }
            catch(e2){ EK.toast('重启命令没回来，手动重启一下'); }
          }
        });
      }

      loadList();
      // 进页面就把上一轮的进度读回来（重启前跑过、切页签回来也能看）
      pollOnce();
      return { rows, out, pipes, pipeMsg, canReboot, missing, showPipe,
               verText, stCls, check, recheckOne, fwInstall,
               pipeAll, doReboot, clsOf, chipOf, txtOf };
    }
  };
})();
