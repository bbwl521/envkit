/* app/views/UidView.js —— UID 过滤接管页（简版布局）
   作用：不开 UID Filter 自己的 WebUI，在这里直接管它的开关与包名名单
   数据：bin/uidfilter.sh status / set（底层走模块官方 control.sh，保存即 apply）
   语义：名单里的包启动时会被装 seccomp 过滤器，getpriority(PRIO_USER) 应答「不存在」
   红线：com.maple.detect 不要加进来——Maple 会交叉验证自身 getpriority，装了反而被抓
   布局：说明折成一行+展开；添加走已装应用选择器（不手输包名）；每次操作即保存，无冗余保存按钮 */

(function(){
  const REC = ['com.chunqiu.appvisibilitydemo', 'com.chunqiunativecheck', 'com.eltavine.duckdetector'];

  EK.UidView = {
    template: `
    <div>
      <div class="card">
        <div class="row">
          <div class="info">
            <div class="nm">UID 过滤</div>
            <div class="pk">{{ st.version ? 'v' + st.version + ' · ' : '' }}挡存在性探针（getpriority）</div>
          </div>
          <div class="sw" :class="{ on: st.enabled, busy: EK.is('uid.sw') }" @click="toggle"></div>
        </div>
        <div class="hint-mini">
          只加用存在性探针的检测器；<b>Maple 禁加</b>（交叉验证会反抓）。改动即保存并自动重启受影响应用，不清数据。
          <span class="link" @click="help = !help">{{ help ? '收起' : '原理详情' }}</span>
        </div>
        <div v-show="help" class="hint">
          名单内的应用进程启动时自动装 seccomp 过滤器，把 getpriority「该 UID 有进程吗」的应答改成「不存在」，
          挡春秋 4.6.6 一类「花名册 vs 进程存在」交叉验证。过滤器自身在 /proc/自身/status 留 Seccomp:2 痕迹，
          所以会自检或交叉验证的应用（Maple 实测）加了反而多一条危险项；不用该探针的应用加了没收益。
          判断方法：先只 HMA 复测，仍报存在性项再加 UID 复测——项消失=加对，冒新项=立即移除。
        </div>
      </div>
      <div class="sec-title"><span>过滤名单（{{ st.packages.length }}）</span>
        <span>
          <ek-btn k="uid.rec" sm @click="rec">恢复推荐</ek-btn>
          <ek-btn k="uid.reload" sm @click="reload">刷新</ek-btn>
        </span>
      </div>
      <div class="card">
        <div v-if="loading" class="empty">正在读取…</div>
        <div v-else-if="err" class="empty">读取失败：{{ err }}</div>
        <div v-else-if="!st.packages.length" class="empty">名单为空</div>
        <div v-else class="app" v-for="p in st.packages" :key="p">
          <div class="av">{{ (labels[p] || p).slice(0,1).toUpperCase() }}</div>
          <div class="info"><div class="nm">{{ labels[p] || p.split('.').pop() }}</div><div class="pk">{{ p }}</div></div>
          <ek-btn k="uid.del" sm @click="del(p)">移除</ek-btn>
        </div>
      </div>
      <div class="card">
        <ek-btn k="uid.add" pri @click="pk.show = true">＋ 添加应用（从已装里选）</ek-btn>
      </div>
      <app-picker :show="pk.show" :multi="true" title="加入 UID 过滤名单"
        :done="st.packages" :banned="['com.maple.detect']"
        @close="pk.show = false" @confirm="addMany"/>
    </div>`,

    setup(){
      const { reactive, ref, onMounted } = Vue;
      const st = reactive({ enabled: false, packages: [], version: '' });
      const labels = reactive({});
      const pk = reactive({ show: false });
      const help = ref(false);
      const loading = ref(true);
      const err = ref('');

      async function reload(){
        loading.value = true; err.value = '';
        await EK.run('uid.reload', async () => {
          try{
            const raw = await EK.Jobs.run('读取 UID Filter 状态', '/system/bin/sh "$K/bin/uidfilter.sh" status');
            const j = JSON.parse(raw.trim());
            st.enabled = !!j.enabled;
            st.packages = j.packages || [];
            st.version = j.version || '';
            const al = await Core.sh('/system/bin/sh "$K/bin/apps.sh" list');
            al.split('\n').forEach(l => {
              const f = l.split('\t');
              if (f.length > 2 && f[0]) labels[f[0]] = f[2];
            });
          }catch(e){ err.value = (e && e.message) || String(e); }
          loading.value = false;
        });
      }

      async function commit(title){
        const args = st.packages.join(' ');
        await EK.Jobs.run(title, '/system/bin/sh "$K/bin/uidfilter.sh" set ' + (st.enabled ? 1 : 0) + ' ' + args);
        await reload();
      }

      async function toggle(){
        st.enabled = !st.enabled;
        await EK.run('uid.sw', () => commit('切换 UID 过滤开关'));
      }
      async function addMany(ps){
        const add = ps.filter(p => p !== 'com.maple.detect' && !st.packages.includes(p));
        if (!add.length){ EK.toast('没有可加的新包'); return; }
        st.packages.push(...add);
        await EK.run('uid.add', () => commit('添加过滤包名 ' + add.length + ' 个'));
        EK.toast('已加入并生效：' + add.length + ' 个');
      }
      async function del(p){
        st.packages = st.packages.filter(x => x !== p);
        await EK.run('uid.del', () => commit('移除过滤包名'));
      }
      async function rec(){
        st.packages = REC.slice();
        await EK.run('uid.rec', () => commit('恢复推荐名单'));
        EK.toast('已恢复推荐三包并生效');
      }

      onMounted(reload);
      return { st, labels, pk, help, loading, err, reload, toggle, addMany, del, rec, EK };
    }
  };
})();