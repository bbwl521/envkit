/* core.js —— 命令通道（与界面无关，Vue 版继续沿用）
   1) 命令执行：串行队列 + 超时 + 强制 PATH
   2) 输出压成单行 base64 再还原（管理器 exec 只回最后一行，多行会被截断）

   为什么要串行：管理器 WebUI 的 exec 通道同一时间只能跑一条，
   并发会互相卡死（v0.2.0 首屏就踩过这个坑）。

   本文件不碰任何 DOM，界面相关的提示与忙碌态都在 app/store.js 里。 */

window.Core = (function(){

  // WebUI 里 PATH 往往不全，先补上系统目录，否则 getprop/sh 都找不到
  const PREFIX =
    'export PATH=/system/bin:/system/xbin:/sbin:/data/adb/ksu/bin:$PATH; ' +
    'K=/data/adb/modules/envkit; ' +
    '[ -d "$K" ] || K=/data/adb/modules_update/envkit; ';

  const TIMEOUT_MS = 20000;

  async function rawExec(cmd){
    if (typeof ksu === 'undefined' || !ksu || !ksu.exec){
      throw new Error('没有拿到 ksu 对象：请从模块卡片点「打开」进入，不要在普通浏览器里打开');
    }
    const r = await ksu.exec(cmd);
    let o = r;
    if (typeof o === 'string'){
      try{ o = JSON.parse(o); }catch(e){ return o; }   // 老版本直接返回纯文本
    }
    return (o.stdout || '') + (o.stderr ? '\n' + o.stderr : '');
  }

  function b64decode(s){
    try{
      const bin = atob(String(s).replace(/\s+/g, ''));
      const bytes = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
      return new TextDecoder('utf-8').decode(bytes);
    }catch(e){ return null; }
  }

  let chain = Promise.resolve();

  // 底层：带串行队列和超时的执行器，原样返回（不加工输出）
  function shRaw(cmd, timeout){
    const ms = timeout || TIMEOUT_MS;
    const run = () => rawExec(cmd);
    const p = chain.then(run, run);
    const guarded = Promise.race([
      p,
      new Promise((_, rej) =>
        setTimeout(() => rej(new Error('执行超时（' + (ms/1000) + ' 秒无返回）')), ms))
    ]);
    // 队列等的是"带超时的那条"，超时后立刻放行，后面不会一起卡死
    chain = guarded.then(() => {}, () => {});
    return guarded;
  }

  // 对外主入口：自动补 PATH/K 前缀，并把输出压成单行 base64 再还原
  // sh('脚本名 参数') / sh('任意命令', true) 表示不加 K 前缀；第三个参数是超时毫秒
  async function sh(cmd, raw, timeout){
    const full = raw ? cmd : (PREFIX + cmd);
    const wrapped = '{ ' + full + '\n} 2>&1 | /system/bin/base64 -w0';
    const t = await shRaw(wrapped, timeout);
    const d = b64decode(t);
    return d === null ? t : d;
  }

  // 把 "a|b|c" 拆成数组，去首尾空白；解析脚本输出用
  function cols(line){ return line.split('|').map(s => s.trim()); }

  // 按"标记|字段…"的约定解析整段输出，只收指定标记的行
  function parse(raw, tag){
    return String(raw || '').split('\n')
      .map(s => s.trim())
      .filter(s => s.indexOf(tag + '|') === 0)
      .map(s => cols(s).slice(1));
  }

  return { sh, shRaw, b64decode, cols, parse, PREFIX, TIMEOUT_MS };
})();
