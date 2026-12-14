/* app/views/AppsView.js —— 应用页
   作用：列出第三方应用，逐个控制它是否被 NoMount 隐藏
   数据：bin/apps.sh list / add / del
   语义：开关开 = 不在排除名单 = 被隐藏；开关关 = 进了排除名单 = 看到真实环境 */

(function(){
  EK.AppsView = {
    template: `
    <div>
      <div class="card">
        <div class="hint">
          NoMount 默认对<b>所有</b>应用做挂载重定向（=隐藏）。开关关掉会把该应用放进「排除名单」，
          它就能看到真实环境 —— 那正是检测类 App 想要的东西。<br>
          所以：<b>想让某个 App 看不见 root，开关要保持打开。</b>
        </div>
      </div>
      <div class="search">
        <span class="ico">🔍</span>
        <input v-model.trim="q" placeholder="搜索应用名或包名">
      </div>
      <div class="sec-title"><span>{{ summary }}</span>
        <ek-btn k="apps" sm @click="reload">刷新</ek-btn></div>
      <div class="card">
        <div v-if="loading" class="empty">正在读取…</div>
        <div v-else-if="err" class="empty">读取失败：{{ err }}</div>
        <div v-else-if="!rows.length" class="empty">没有匹配的应用</div>
        <div v-else class="app" v-for="a in rows" :key="a.pkg">
          <div class="av">{{ (a.label || a.pkg).slice(0, 1).toUpperCase() }}</div>
          <div class="info">
            <div class="nm">{{ a.label || a.pkg.split('.').pop() }}</div>
            <div class="pk">{{ a.pkg }} · uid {{ a.uid }}</div>
          </div>
          <div class="sw" :class="{ on: !a.ex, busy: EK.is('sw.' + a.pkg) }" @click="toggle(a)"></div>
        </div>
      </div>
    </div>`,

    setup(){
      const { ref, reactive, computed, onMounted } = Vue;
      const q = ref('');
      const list = reactive([]);
      const loading = ref(true);
      const err = ref('');

      const summary = computed(() => {
        const hid = list.filter(a => !a.ex).length;
        return '已隐藏 ' + hid + ' / ' + list.length + ' 个 · 排除名单 ' + (list.length - hid) + ' 个';
      });

      // 顺序在"读取/刷新"时排好并固定下来，拨动开关不会让这一行跳走。
      // （如果每次都重排，关掉的行会立刻跳到末尾，连点两下很容易点到别的应用。）
      const rows = computed(() => {
        const k = q.value.toLowerCase();
        let r = list;
        if (k) r = r.filter(a => (a.label || '').toLowerCase().includes(k) || a.pkg.toLowerCase().includes(k));
        return r.slice().sort((a, b) => a.ord - b.ord);
      });

      // 排序规则：被放行的排后面，其余按名称
      function sortAndNumber(){
        list.slice().sort((a, b) => {
          if (a.ex !== b.ex) return a.ex ? 1 : -1;
          return (a.label || a.pkg).localeCompare(b.label || b.pkg);
        }).forEach((a, i) => { a.ord = i; });
      }

      async function reload(){
        loading.value = true; err.value = '';
        await EK.run('apps', async () => {
          try{
            const raw = await EK.Jobs.run('读取应用列表', '/system/bin/sh "$K/bin/apps.sh" list');
            const got = raw.split('\n')
              .filter(l => l.indexOf('\t') > 0 && l.charAt(0) !== '#')
              .map(l => { const f = l.split('\t');
                          return { pkg: f[0], uid: f[1], label: f[2], ex: f[3] === '1' }; });
            list.splice(0, list.length, ...got);
            sortAndNumber();
          }catch(e){ err.value = (e && e.message) || String(e); }
          loading.value = false;
        });
      }

      async function toggle(a){
        const was = a.ex;                 // 当前是否在排除名单
        const key = 'sw.' + a.pkg;
        a.ex = !was;                      // 先改界面，让人马上看到变化
        await EK.run(key, async () => {
          try{
            // a.ex=false → 已隐藏 → 从排除名单删掉；true → 放行 → 加进排除名单
            await Core.sh('/system/bin/sh "$K/bin/apps.sh" ' + (a.ex ? 'add ' : 'del ') + a.pkg);
            EK.toast((a.ex ? '已放行（能看到真实环境）：' : '已隐藏：') + a.pkg);
          }catch(e){
            a.ex = was;                   // 失败就改回去
            EK.toast('操作失败：' + ((e && e.message) || e));
          }
        });
      }

      onMounted(reload);
      return { EK, q, rows, summary, loading, err, reload, toggle };
    }
  };
})();
