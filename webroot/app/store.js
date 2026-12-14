/* app/store.js —— 全局状态（所有页面共用的一份）
   为什么要它：以前每个页面自己 getElementById 改 DOM，页面之间要互相同步输出时
   只能互相调用（dash 调 base 的 fill）。现在改成"状态只有一份，谁用谁读"，
   页面之间不互相依赖。

   目录：
     EK.S        全局响应式状态
     EK.toast    弹提示
     EK.go       切换底部导航
     EK.run      给按钮加忙碌态：EK.run('键', async () => {...}) */

(function(){
  const S = Vue.reactive({
    version: '0.6.8',
    view: 'dash',                 // 当前页面：dash/apps/uid/mods/probe/store
    devinfo: '界面 v0.6.8',
    busy: {},                     // 按钮忙碌态，键由各页面自己起
    toast: { msg: '', show: false },
    errbar: '',                   // 页面脚本报错横幅，点一下关闭
    lastclick: '上次点击：—'
  });

  window.EK = { S };

  /* ---------- 提示条 ---------- */
  let toastTimer = null;
  EK.toast = function(msg){
    S.toast.msg = String(msg == null ? '' : msg);
    S.toast.show = true;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { S.toast.show = false; }, 2200);
  };

  /* ---------- 导航 ---------- */
  EK.TABS = [
    { k: 'dash',  n: '总览', ic: '◎', c: 'DashView'  },
    { k: 'apps',  n: '应用', ic: '▤', c: 'AppsView'  },
    { k: 'uid',   n: 'UID', ic: '⛨', c: 'UidView'   },
    { k: 'probe', n: '视角', ic: '◐', c: 'ProbeView' },
    { k: 'store', n: '商店', ic: '▣', c: 'StoreView' }
  ];
  EK.go = function(k){
    if (EK.TABS.some(t => t.k === k)) S.view = k;
    window.scrollTo({ top: 0 });
  };

  /* ---------- 忙碌态 ---------- */
  // fn 跑的期间 S.busy[key] 为 true，对应按钮显示转圈并禁用；
  // 无论成功失败都会复原，不会出现按钮一直转圈
  EK.run = async function(key, fn){
    S.busy[key] = true;
    try{ return await fn(); }
    finally{ S.busy[key] = false; }
  };
  EK.is = function(key){ return !!S.busy[key]; };
})();
