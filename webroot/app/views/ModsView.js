/* app/views/ModsView.js —— 已装模块状态（不是独立页面，是商店页里的一块）
   内容：模块运行状态（正常 / 未执行 / 版本 / 说明）
   数据：遍历 /data/adb/modules；被 disable 的再去 /proc 下各进程的 maps 找注入痕迹，
         判断它是不是换了个后端还在跑（典型：FuseHide 让位给 LSPosed 侧）
   0.6.1：删掉「隐藏归属汇总」—— 它只是 grep 各模块目录里的文本配置，
          真正生效的规则在 FuseHide 的 app 私有目录和 LSPosed 的数据库里，读不到，
          读到的又多是模块自身包名与 README 示例，噪声大于结论。
   0.6.2：不再单独占一个页签，改成 <mods-panel/> 嵌进商店页（少一个页面）。
          busy 键也从 mods 改成 modspanel，避免与旧页签键冲突。 */

(function(){
  // zygisk_ 前缀只是打包壳名字，真正的代码关键词要去掉它
  const kw = id => id.replace(/^zygisk[_-]/, '').replace(/^magisk[_-]/, '');

  EK.ModsPanel = {
    template: `
    <div>
      <div class="sec-title"><span>已装模块 · 共 {{ mods.length }} 个 · 正常 {{ liveCount }} 个</span>
        <ek-btn k="modspanel" sm @click="reload">刷新</ek-btn></div>
      <div class="card">
        <div v-if="loading" class="empty">正在读取…</div>
        <div v-else-if="err" class="empty">读取失败：{{ err }}</div>
        <div v-else class="mod" v-for="m in mods" :key="m.id">
          <div class="st" :class="{ off: !m.live }"></div>
          <div class="info">
            <div class="nm">{{ m.name }}</div>
            <div class="sub2">{{ m.id }} · v{{ m.ver }}</div>
            <div v-if="m.note" class="sub2">{{ m.note }}</div>
          </div>
          <span v-if="m.live" class="tag">正常</span>
          <span v-else class="tag off">未执行</span>
        </div>
      </div>
    </div>`,

    setup(){
      const { ref, reactive, computed, onMounted } = Vue;
      const mods = reactive([]);
      const loading = ref(true);
      const err = ref('');
      const liveCount = computed(() => mods.filter(m => m.live).length);

      async function reload(){
        loading.value = true; err.value = '';
        await EK.run('modspanel', async () => {
          try{
            const raw = await Core.sh(
              'for d in /data/adb/modules/*/; do [ -d "$d" ] || continue; id=$(basename "$d"); ' +
              'nm=$(grep -m1 "^name=" "$d/module.prop" 2>/dev/null | cut -d= -f2-); ' +
              'vr=$(grep -m1 "^version=" "$d/module.prop" 2>/dev/null | cut -d= -f2-); ' +
              'st=on; [ -f "$d/disable" ] && st=off; [ -f "$d/remove" ] && st=off; ' +
              'echo "$id|$nm|$vr|$st"; done');
            const got = raw.split('\n').filter(l => l.indexOf('|') > 0).map(l => {
              const f = l.split('|');
              return { id: f[0], name: f[1] || f[0], ver: f[2] || '?',
                       on: f[3] !== 'off', live: f[3] !== 'off', note: '' };
            });
            mods.splice(0, mods.length, ...got);

            // 启用的算在干活；被停用的再查一次：有没有另一种后端替它在跑
            const off = got.filter(m => !m.on);
            if (!off.length) return;
            const cmd = off.map(m => {
              const k = kw(m.id);
              return 'k=' + k + '; n=0; for p in $(grep -l -m1 -i "$k" /proc/*/maps 2>/dev/null); do ' +
                     'pid=${p#/proc/}; pid=${pid%/maps}; ' +
                     'tr -d "\\000" < /proc/$pid/cmdline 2>/dev/null | grep -qi "$k" && continue; ' +
                     'n=$((n+1)); done; echo "LIVE|' + m.id + '|$n"';
            }).join('; ');
            const raw2 = await Core.sh(cmd, false, 30000);
            raw2.split('\n').filter(l => l.indexOf('LIVE|') === 0).forEach(l => {
              const f = l.split('|');
              const m = mods.find(x => x.id === f[1]);
              const n = parseInt(f[2], 10) || 0;
              if (!m) return;
              if (n > 0){ m.live = true; m.note = '本体已停用，但注入了 ' + n + ' 个进程：另一条后端在跑'; }
              else { m.live = false; m.note = ''; }
            });
          }catch(e){ err.value = (e && e.message) || String(e); }
          loading.value = false;
        });
      }

      onMounted(reload);
      return { mods, loading, err, liveCount, reload };
    }
  };
})();