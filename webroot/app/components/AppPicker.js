/* app/components/AppPicker.js —— 已装应用选择器（底部弹层）
   作用：替代手输包名。从 apps.sh list 拉已装第三方应用（中文名+包名），搜索后点选。
   用法：<app-picker :show="pk.show" :multi="pk.multi" :title="pk.title"
            :done="pk.done" :banned="pk.banned" @close="pk.show=false" @confirm="onPick"/>
   props：show 开关 / multi 多选(确认按钮)或单选(点行即确认) / title 弹层标题
          done 已在目标名单里的包（置灰标「已加」） / banned 禁选包（置灰标「交叉验证」）
   emits：close / confirm(包名数组)
   数据：bin/apps.sh list（只读，约 0.4s），不写任何配置 */

(function(){
  EK.AppPicker = {
    props: {
      show: Boolean, multi: Boolean, title: { type: String, default: '选择应用' },
      done: { type: Array, default: () => [] },
      banned: { type: Array, default: () => [] }
    },
    emits: ['close', 'confirm'],
    template: `
    <div v-if="show" class="pk-mask" @click.self="$emit('close')">
      <div class="pk-sheet">
        <div class="pk-head"><span>{{ title }}</span><span class="px" @click="$emit('close')">×</span></div>
        <div class="search"><span class="ico">⌕</span><input v-model.trim="q" placeholder="搜中文名或包名"></div>
        <div class="pk-list">
          <div v-if="loading" class="empty">正在读取已装应用…</div>
          <div v-else-if="err" class="empty">读取失败：{{ err }}</div>
          <div v-else-if="!rows.length" class="empty">没有匹配的应用</div>
          <div v-else class="pk-row" v-for="a in rows" :key="a.pkg" :class="{ dis: a.dis }" @click="tap(a)">
            <div class="av">{{ (a.label || a.pkg).slice(0,1).toUpperCase() }}</div>
            <div class="info"><div class="nm">{{ a.label || a.pkg.split('.').pop() }}</div><div class="pk">{{ a.pkg }}</div></div>
            <span v-if="a.dis" class="tag">{{ a.tag }}</span>
            <span v-else class="pk-check" :class="{ on: !!sel[a.pkg] }">✓</span>
          </div>
        </div>
        <div class="pk-foot" v-if="multi">
          <ek-btn k="pk.ok" pri @click="ok">加入所选（{{ n }}）</ek-btn>
        </div>
      </div>
    </div>`,
    setup(props, { emit }){
      const { ref, reactive, computed, watch } = Vue;
      const q = ref('');
      const loading = ref(false);
      const err = ref('');
      const list = reactive([]);
      const sel = reactive({});

      async function load(){
        loading.value = true; err.value = '';
        try{
          const raw = await Core.sh('/system/bin/sh "$K/bin/apps.sh" list');
          const got = raw.split('\n')
            .filter(l => l.indexOf('\t') > 0 && l.charAt(0) !== '#')
            .map(l => { const f = l.split('\t'); return { pkg: f[0], label: f[2] }; });
          list.splice(0, list.length, ...got);
        }catch(e){ err.value = (e && e.message) || String(e); }
        loading.value = false;
      }

      watch(() => props.show, v => {
        if (v){ q.value = ''; Object.keys(sel).forEach(k => delete sel[k]); load(); }
      });

      const rows = computed(() => {
        const k = q.value.toLowerCase();
        let r = list;
        if (k) r = r.filter(a => (a.label || '').toLowerCase().includes(k) || a.pkg.toLowerCase().includes(k));
        return r.map(a => {
          const dis = props.banned.includes(a.pkg) || props.done.includes(a.pkg);
          return Object.assign({}, a, {
            dis,
            tag: props.banned.includes(a.pkg) ? '交叉验证' : (dis ? '已加' : '')
          });
        }).sort((a, b) => (a.dis - b.dis) || (a.label || a.pkg).localeCompare(b.label || b.pkg));
      });

      const n = computed(() => Object.keys(sel).filter(k => sel[k]).length);

      function tap(a){
        if (a.dis) return;
        if (!props.multi){ emit('confirm', [a.pkg]); emit('close'); return; }
        sel[a.pkg] = !sel[a.pkg];
      }
      function ok(){
        const ps = Object.keys(sel).filter(k => sel[k]);
        if (!ps.length){ EK.toast('先点选应用'); return; }
        emit('confirm', ps); emit('close');
      }
      return { q, loading, err, rows, sel, n, tap, ok };
    }
  };
})();