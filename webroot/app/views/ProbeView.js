/* app/views/ProbeView.js —— 外部视角页（两个子页签）
   页签一「应用视角」：选一个 App，用它的 uid 看这台机器，回答它能看见哪些 root 痕迹
   页签二「getpriority 扫描」：全机静态扫描，列出 dex 里带 getpriority 的应用，
                              每行可单独加入 UID 过滤名单
   数据：bin/probe.sh list | run <包名> | target <包名>
        bin/gprio.sh live <包名> | sweep | cap <包名> | open <包名>
        bin/gprio.sh scanall | scanall show
        bin/uidfilter.sh add <包名...>
   结论口径：ok = 该视角读不到（好事）；warn = 能读到但模块改不了；bad = 该挡住没挡住
   局限：su <uid> 只降 uid，SELinux 域仍是 ksu；maps/mounts 需要 App 在跑。 */

(function(){
  const S = '/system/bin/sh "$K/bin/probe.sh" ';
  const SG = '/system/bin/sh "$K/bin/gprio.sh" ';
  const UF = '/system/bin/sh "$K/bin/uidfilter.sh" ';
  const CFG = '/data/adb/cq_uid_seccomp/config';

  // 把 PB|key|标题|状态|详情 行转成页面用的对象
  function rows(raw){
    return Core.parse(raw, 'PB').map(r => ({ key: r[0], title: r[1], state: r[2], detail: r[3] }));
  }

  EK.ProbeView = {
    template: `
    <div>
      <div class="subtabs">
        <div class="subtab" :class="{on: tab==='app'}" @click="switchTab('app')">应用视角</div>
        <div class="subtab" :class="{on: tab==='gp'}" @click="switchTab('gp')">getpriority 扫描</div>
      </div>

      <template v-if="tab==='app'">
        <div v-if="!cur" class="card">
          <div class="hint">
            选一个 App，用<b>它自己的 uid</b> 去读这台机器，看它实际能拿到什么。<br>
            读得到 = 这个 App 有检测素材；读不到 = 这一层对它有效。
          </div>
          <div class="search" style="margin-top:10px">
            <span class="ico">⌕</span>
            <input v-model.trim="q" placeholder="搜包名，如 chery / shizuku">
          </div>
          <div v-if="appsErr" class="empty">读取失败：{{ appsErr }}</div>
          <div v-else-if="!shown.length" class="empty">{{ apps.length ? '没有匹配的应用' : '读取应用列表…' }}</div>
          <div v-else>
            <div class="mod tap" v-for="a in shown" :key="a.pkg" @click="run(a.pkg)">
              <div class="info">
                <div class="nm">{{ a.pkg }}</div>
                <div class="sub2">uid {{ a.uid }}</div>
              </div>
            </div>
            <div v-if="more" class="empty">还有 {{ more }} 个，继续输入缩小范围</div>
          </div>
        </div>

        <template v-else>
          <div class="card">
            <div class="rowhead">
              <div class="info">
                <div class="nm">{{ cur }}</div>
                <div class="sub2">{{ sub }}</div>
              </div>
              <ek-btn sm @click="back">返回</ek-btn>
            </div>
            <div class="chips">
              <span v-if="resBad" class="chip b">{{ resBad }} 项能在该视角读到</span>
              <span v-else-if="items.length" class="chip g">没有暴露项</span>
              <span v-if="resWarn" class="chip w">{{ resWarn }} 项需注意</span>
              <span v-if="items.length" class="chip">{{ items.length }} 项已测</span>
            </div>
            <div v-if="!items.length" class="empty">{{ resHint }}</div>
            <div v-else class="item" v-for="i in items" :key="i.key">
              <div class="dot" :class="i.state"></div>
              <div class="k">
                <div class="n">{{ i.title }}</div>
                <div class="v">{{ i.detail }}</div>
              </div>
            </div>
            <div class="btnrow"><ek-btn k="probe" @click="run(cur)">重新检测</ek-btn></div>
          </div>

          <div class="sec-title">
            <span>getpriority 侧信道</span>
            <span><ek-btn k="gcap" sm @click="runCap">能力扫描</ek-btn></span>
          </div>
          <div class="card">
            <div v-if="!gp.length" class="empty">正在读名单与过滤器装载…</div>
            <div v-else class="item" v-for="g in gp" :key="g.key">
              <div class="dot" :class="g.state"></div>
              <div class="k">
                <div class="n">{{ g.title }}</div>
                <div class="v">{{ g.detail }}</div>
              </div>
            </div>
            <div class="hint-mini">
              层数 2 = 看到 UID 过滤加的第二层；还是 1 = 没看到（也可能这个版本不增计数，
              以检测器复测为准）。静态扫描里 <b>dex 命中</b>才算强信号。
            </div>
            <div v-if="notRun" class="btnrow"><ek-btn k="gopen" sm @click="openApp">拉起 App 再测</ek-btn></div>
            <div v-if="notInList" class="btnrow"><ek-btn k="gaddone" sm @click="addCur">把 {{ cur }} 加入 UID 过滤名单</ek-btn></div>
          </div>
        </template>
      </template>

      <template v-else>
        <div class="card">
          <div class="hint">
            把全机第三方应用的 dex 过一遍，找出代码里带 <b>getpriority</b> 的。
            后台并行跑，不用等在这里；每行右边可以单独加进 UID 过滤名单。
          </div>
          <div class="btnrow">
            <ek-btn k="gscan" @click="scanAll">开始全机扫描</ek-btn>
            <ek-btn k="grefresh" sm @click="loadResult">取上次结果</ek-btn>
          </div>
          <div v-if="scanMsg" class="hint-mini">{{ scanMsg }}</div>
        </div>

        <div class="sec-title"><span>命中清单 · {{ scan.length }} 个</span></div>
        <div class="card">
          <div v-if="!scan.length" class="empty">还没有结果，点上面的「开始全机扫描」</div>
          <div v-else class="mod" v-for="s in scan" :key="s.pkg">
            <div class="info">
              <div class="nm">{{ s.pkg }}</div>
              <div class="sub2">dex 里 getpriority 出现 {{ s.hits }} 处</div>
            </div>
            <span v-if="names.includes(s.pkg)" class="tag">已在名单</span>
            <ek-btn v-else sm :k="'add-' + s.pkg" @click="addOne(s.pkg)">加入名单</ek-btn>
          </div>
          <div class="hint-mini">
            com.maple.detect 是检测器本身，别加——它进名单后会多出交叉验证的危险项。
            银行 / 支付类也建议先不加。
          </div>
        </div>
      </template>
    </div>`,

    setup(){
      const { ref, reactive, computed } = Vue;
      const tab = ref('app');            // app = 应用视角；gp = getpriority 扫描
      const q = ref('');
      const apps = reactive([]);
      const appsErr = ref('');
      const cur = ref('');               // 当前正在查看的包名；空 = 停在列表
      const items = ref([]);
      const gp = ref([]);                // getpriority 侧信道行
      const scan = ref([]);              // 全机扫描命中的应用
      const names = ref([]);             // UID 过滤名单里的包名
      const scanMsg = ref('');
      const sub = ref('');
      const resHint = ref('');

      const matched = computed(() => {
        const k = q.value.toLowerCase();
        return apps.filter(a => !k || a.pkg.toLowerCase().includes(k));
      });
      const shown = computed(() => matched.value.slice(0, 40));
      const more = computed(() => Math.max(0, matched.value.length - 40));
      const resBad = computed(() => items.value.filter(i => i.state === 'bad').length);
      const resWarn = computed(() => items.value.filter(i => i.state === 'warn').length);
      const notRun = computed(() => gp.value.some(g => g.key === 'gpsec' && g.state === 'info'));
      const notInList = computed(() =>
        !!cur.value && gp.value.some(g => g.key === 'gplist' && /不在名单/.test(g.detail)));

      async function loadApps(){
        try{
          const raw = await Core.sh(S + 'list');
          const got = Core.parse(raw, 'APP').map(r => ({ pkg: r[0], uid: r[1] }))
                                 .sort((a, b) => a.pkg.localeCompare(b.pkg));
          apps.splice(0, apps.length, ...got);
        }catch(e){ appsErr.value = (e && e.message) || String(e); }
      }

      async function loadNames(){
        try{
          const raw = await Core.sh('tail -n +2 ' + CFG);
          names.value = raw.split('\n').map(s => s.trim()).filter(Boolean);
        }catch(e){ names.value = []; }
      }

      async function loadResult(){
        try{
          const got = rows(await Core.sh(SG + 'scanall show', false, 15000));
          const sum = got.find(r => r.key === 'gpsum');
          if (sum){
            scan.value = got.filter(r => r.key === 'gpscan').map(r => ({ pkg: r.title, hits: r.detail }));
            scanMsg.value = sum.detail;
          }else{
            scanMsg.value = (got[0] && got[0].detail) || '没有结果';
          }
        }catch(e){ scanMsg.value = '读取失败'; }
      }

      async function switchTab(t){
        tab.value = t;
        if (t === 'gp'){ await loadNames(); await loadResult(); }
      }

      // 侧信道：名单 + 过滤器装载（随检测自动读）+ 全机应声者普查；失败不打扰主流程
      async function loadGP(pkg){
        gp.value = [];
        try{
          const a = rows(await Core.sh(SG + 'live ' + pkg, false, 20000));
          gp.value = a;
          const b = rows(await Core.sh(SG + 'sweep', false, 20000));
          gp.value = a.concat(b);
        }catch(e){ /* 读不到就留空，卡片显示提示 */ }
      }

      async function openApp(){
        const pkg = cur.value;
        if (!pkg) return;
        await EK.run('gopen', async () => {
          try{
            await Core.sh(SG + 'open ' + pkg, false, 30000);
            await loadGP(pkg);
            EK.toast('已拉起，装载层数重新读过了');
          }catch(e){ EK.toast('拉起失败'); }
        });
      }

      async function addToList(pkgs){
        await Core.sh(UF + 'add ' + pkgs.join(' '), false, 30000);
      }

      async function addOne(pkg){
        await EK.run('add-' + pkg, async () => {
          try{
            await addToList([pkg]);
            await loadNames();
            EK.toast(pkg.split('.').pop() + ' 已加入名单');
          }catch(e){ EK.toast('加入失败'); }
        });
      }

      async function addCur(){
        const pkg = cur.value;
        if (!pkg) return;
        await EK.run('gaddone', async () => {
          try{
            await addToList([pkg]);
            EK.toast('已加入名单，下次启动该 App 时生效');
            await loadGP(pkg);
          }catch(e){ EK.toast('加入失败'); }
        });
      }

      async function scanAll(){
        await EK.run('gscan', async () => {
          EK.Panel.open('全机静态扫描');
          EK.Panel.log('后台并行扫描中，界面不用等，可以切页签…');
          try{ await Core.sh(SG + 'scanall', false, 15000); }catch(e){
            EK.Panel.done(false, '起不来');
            return;
          }
          for (let i = 0; i < 30; i++){
            await new Promise(r => setTimeout(r, 2000));
            let got;
            try{ got = rows(await Core.sh(SG + 'scanall show', false, 15000)); }
            catch(e){ continue; }
            const sum = got.find(r => r.key === 'gpsum');
            if (sum){
              scan.value = got.filter(r => r.key === 'gpscan')
                               .map(r => ({ pkg: r.title, hits: r.detail }));
              scanMsg.value = sum.detail;
              EK.Panel.done(true, sum.detail);
              return;
            }
          }
          EK.Panel.done(false, '还在跑，过会儿点「取上次结果」');
        });
      }

      async function runCap(){
        const pkg = cur.value;
        if (!pkg) return;
        await EK.run('gcap', async () => {
          EK.Panel.open('getpriority 静态能力 · ' + pkg.split('.').pop());
          EK.Panel.log('解压 APK 里的 dex 与 so，找 getpriority 字样…');
          try{
            const got = rows(await Core.sh(SG + 'cap ' + pkg, false, 60000));
            gp.value = got.concat(gp.value.filter(g => g.key !== 'gcap'));
            EK.Panel.done(true, got.length ? '完成' : '无结果');
          }catch(e){
            EK.Panel.done(false, '失败');
          }
        });
      }

      async function run(pkg){
        cur.value = pkg;
        items.value = []; gp.value = []; resHint.value = '探测中（2~4 秒）…';
        sub.value = '正在以该 App 的 uid 探测…';
        EK.Panel.open('外部视角 · ' + pkg.split('.').pop());
        EK.Panel.log('以该 App 的 uid 逐项读文件、读设置、查进程…');
        await EK.run('probe', async () => {
          try{
            const raw = await Core.sh(S + 'run ' + pkg, false, 40000);
            const uidRow = Core.parse(raw, 'UID')[0];
            const got = Core.parse(raw, 'PB').map(r => ({ key: r[0], title: r[1], state: r[2], detail: r[3] }));
            if (!got.length){
              resHint.value = '没有拿到结果，看底部面板日志';
              EK.Panel.done(false, '无结果');
              return;
            }
            items.value = got;
            const u = apps.find(a => a.pkg === pkg);
            sub.value = 'uid ' + ((uidRow && uidRow[0]) || (u ? u.uid : '')) + ' · ' + got.length + ' 项探测';
            // 记成体检目标：总览页会自动用这个 App 做外部视角实测
            try{ await Core.sh(S + 'target ' + pkg); }catch(e){ /* 记不上不影响结果 */ }
            EK.Panel.done(true, resBad.value ? (resBad.value + ' 项暴露') : '干净');
          }catch(e){
            resHint.value = '探测失败：' + ((e && e.message) || e);
            EK.Panel.done(false, '失败');
          }
        });
        // 侧信道不阻塞主结果：主面板收起后继续读，读完自动刷新卡片
        loadGP(pkg);
      }

      function back(){ cur.value = ''; }

      loadApps();
      return { tab, q, apps, appsErr, cur, items, gp, scan, names, scanMsg, sub, resHint,
               shown, more, resBad, resWarn, notRun, notInList,
               run, back, runCap, openApp, addCur, addOne, scanAll, loadResult, switchTab };
    }
  };
})();