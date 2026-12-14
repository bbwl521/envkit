/* app/main.js —— 入口
   只做四件事：注册通用按钮、拼出整体骨架（标题 / 页面 / 导航 / 提示 / 任务面板）、
   接住脚本报错、留下点击痕迹（用来区分"点没点上"和"点了但命令没回来"）。

   页面切换用 keep-alive：每个页面第一次进入才加载，切走再切回不重载，
   和旧版"第一次进入才 mount"的行为一致。 */

(function(){
  const { createApp, computed } = Vue;
  const S = EK.S;

  const app = createApp({
    setup(){
      const viewComp = computed(() => {
        const t = EK.TABS.find(x => x.k === S.view) || EK.TABS[0];
        return t.c;
      });
      return { S, tabs: EK.TABS, viewComp, panel: S.panel, go: EK.go };
    },
    template: `
    <div>
      <div v-if="S.errbar" id="errbar" class="on" @click="S.errbar = ''">{{ S.errbar }}（点一下关闭）</div>

      <header class="head">
        <div class="logo">e</div>
        <div>
          <h1>envkit 环境工具箱</h1>
          <div class="dev">{{ S.devinfo }}</div>
        </div>
      </header>

      <main>
        <keep-alive>
          <component :is="viewComp"></component>
        </keep-alive>
      </main>

      <nav class="nav">
        <div v-for="t in tabs" :key="t.k" :class="{ on: S.view === t.k }" @click="go(t.k)">
          <span class="ic">{{ t.ic }}</span>{{ t.n }}
        </div>
      </nav>

      <div class="toast" :class="{ show: S.toast.show }">{{ S.toast.msg }}</div>

      <div class="panel" v-show="panel.show">
        <div class="ph">
          <span v-if="panel.running" class="spinner"></span>
          <span v-else class="pmark" :class="{ ok: panel.ok, bad: !panel.ok }">{{ panel.ok ? '✓' : '✕' }}</span>
          <span class="pt">{{ panel.title }}</span>
          <span class="ps">{{ panel.msg }}<template v-if="panel.running"> {{ panel.sec }}s</template></span>
          <span class="px" @click="closePanel">×</span>
        </div>
        <div class="plog">{{ panel.log }}</div>
      </div>
    </div>`,
    methods: { closePanel(){ EK.Panel.close(); } }
  });

  /* ---------- 通用按钮：带忙碌态 ----------
     用法：<ek-btn k="键" pri sm @click="...">文字</ek-btn>
     k 对应 S.busy 里的键，为 true 时按钮转圈并禁用 */
  app.component('ek-btn', {
    props: { k: { type: String, required: true }, pri: Boolean, sm: Boolean },
    setup(props, { slots }){
      return () => Vue.h('button', {
        class: { pri: props.pri, sm: props.sm, loading: !!S.busy[props.k] },
        disabled: !!S.busy[props.k]
      }, slots.default ? slots.default() : []);
    }
  });

  // 各页面组件（ModsView 不再是一个页签，是商店页里的 <mods-panel/>）
  ['DashView', 'AppsView', 'UidView', 'ProbeView', 'StoreView']
    .forEach(n => app.component(n, EK[n]));
  app.component('mods-panel', EK.ModsPanel);
  app.component('app-picker', EK.AppPicker);

  /* ---------- 报错兜底：任何一处脚本报错都显示在最上方，而不是整页没反应 ---------- */
  function report(where, e){
    S.errbar = '页面脚本报错（' + where + '）：' + ((e && e.message) || String(e));
  }
  app.config.errorHandler = (e, vm, info) => report(info || '渲染', e);
  window.addEventListener('error', ev => report(ev.lineno ? '第 ' + ev.lineno + ' 行' : '脚本', ev.message || ev.error));
  window.addEventListener('unhandledrejection', ev => report('异步', (ev.reason && ev.reason.message) || ev.reason));

  // 任何点击都留痕
  document.addEventListener('click', function(ev){
    const el = ev.target;
    const txt = ((el && el.textContent) || '').trim().slice(0, 14) || (el && el.tagName) || '?';
    const d = new Date(), p = n => String(n).padStart(2, '0');
    S.lastclick = '上次点击：' + txt + '  ' + p(d.getHours()) + ':' + p(d.getMinutes()) + ':' + p(d.getSeconds());
  }, true);

  app.mount('#app');
})();
