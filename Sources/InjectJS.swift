import Foundation

/// 注入到页面里的两段脚本。
/// 原则：只在同源范围内读响应；不发任何跨域请求；不覆盖页面全局事件默认行为（不劫持 Event.prototype）。
enum InjectJS {

    /// documentStart 注入：解除「禁止选中/复制」
    static let textSelect = #"""
    (function () {
      if (window.__museTextSelect) return;
      window.__museTextSelect = true;
      var boot = window.__museBoot || {};
      // 只对目标站点（含子域）生效；登录跳转页/外链页面保持原样，不注入
      if (boot.host) {
        var h = location.hostname || '';
        if (h !== boot.host && h.slice(-(boot.host.length + 1)) !== '.' + boot.host) return;
      }
      window.__museTextSelectOn = boot.textSelect !== false;

      function apply() {
        if (window.__museTextSelectOn === false) return;
        try {
          if (!document.getElementById('__musebox_sel_style')) {
            var style = document.createElement('style');
            style.id = '__musebox_sel_style';
            style.textContent = '*{-webkit-user-select:text!important;user-select:text!important;-webkit-touch-callout:default!important}' +
              '::selection{background:rgba(56,132,255,.35)!important}';
            var host = document.documentElement || document.head || document.body;
            if (host) host.appendChild(style);
          }
          var blocked = document.querySelectorAll('[oncontextmenu],[onselectstart]');
          for (var i = 0; i < blocked.length; i++) {
            blocked[i].removeAttribute('oncontextmenu');
            blocked[i].removeAttribute('onselectstart');
          }
        } catch (e) {}
      }

      ['selectstart', 'contextmenu'].forEach(function (type) {
        window.addEventListener(type, function (e) {
          // 关闭文本选中时不要再拦页面自己的事件
          if (window.__museTextSelectOn === false) return;
          e.stopPropagation();
        }, true);
        document.addEventListener(type, function (e) {
          if (window.__museTextSelectOn === false) return;
          e.stopPropagation();
        }, true);
      });

      window.__museEnableTextSelect = function () {
        window.__museTextSelectOn = true;
        apply();
      };
      window.__museDisableTextSelect = function () {
        window.__museTextSelectOn = false;
        try {
          var s = document.getElementById('__musebox_sel_style');
          if (s) s.remove();
        } catch (e) {}
      };

      if (window.__museTextSelectOn) apply();
      setInterval(function () { if (!document.hidden) apply(); }, 8000);
    })();
    """#


    /// documentEnd 注入：用量读取 + 文本注入 + 文件注入 + 暂停
    static let pageBridge = #"""
    (function () {
      if (window.__museBridge) return;
      window.__museBridge = true;
      var boot = window.__museBoot || {};
      // 只对目标站点（含子域）生效；登录跳转页/外链页面不做任何 hook
      if (boot.host) {
        var bh = location.hostname || '';
        if (bh !== boot.host && bh.slice(-(boot.host.length + 1)) !== '.' + boot.host) return;
      }
      window.__musePaused = !!boot.paused;
      window.__museReplayEnabled = !!boot.replay;

      var lastSent = -1;
      var lastRefresh = 0;
      var lastInputAt = 0;

      function post(obj) {
        try { window.webkit.messageHandlers.muse.postMessage(obj); } catch (e) {}
      }

      function send(v, src) {
        var key = Math.round(v);
        if (key === lastSent) return;
        lastSent = key;
        post({ type: 'usage', value: v, source: src || 'dom' });
      }

      function parsePercent(text) {
        if (!text) return null;
        var m = text.match(/\\{0,2}"?([a-zA-Z_]*percent[a-zA-Z_]*)\\?"?\s*:\s*\\?"?(-?\d{1,3}(?:\.\d+)?)/i);
        if (!m) return null;
        var v = parseFloat(m[2]);
        return (v >= 0 && v <= 100) ? v : null;
      }

      function scanText(text) {
        if (!text) return false;
        var v = parsePercent(text);
        if (v !== null) { send(v, 'dom'); return true; }
        var pats = [
          /(?:已用|已使用|用量|利用|额度|本[周週]|used|usage|limit)\D{0,16}?(\d{1,3}(?:\.\d+)?)\s*%/i,
          /(\d{1,3}(?:\.\d+)?)\s*%\D{0,16}?(?:used|已用|已使用|of (?:your )?(?:free )?weekly|of free|剩余)/i
        ];
        for (var i = 0; i < pats.length; i++) {
          var m = text.match(pats[i]);
          if (m) {
            var x = parseFloat(m[1]);
            if (x >= 0 && x <= 100) { send(x, 'dom'); return true; }
          }
        }
        return false;
      }

      // 只按「最近几秒有输入」判断打字中；输入框获得焦点但没在打字不算（否则聊天页会永远跳过定时扫描）
      function isTyping() {
        return Date.now() - lastInputAt < 2500;
      }

      document.addEventListener('input', function () { lastInputAt = Date.now(); }, true);

      function scanStorage() {
        try {
          for (var i = 0; i < localStorage.length; i++) {
            var k = localStorage.key(i);
            if (!k || k.indexOf('__muse') === 0) continue;
            var v = localStorage.getItem(k);
            if (!v || v.length > 200000 || v.indexOf('percent') < 0) continue;
            var pv = parsePercent(v);
            if (pv !== null) { send(pv, 'storage'); return true; }
          }
        } catch (e) {}
        return false;
      }

      function scanBars() {
        try {
          // 只认进度条语义，不认任意 aria-valuenow（滑块/音量条会被误判成用量）
          var bars = document.querySelectorAll('[role="progressbar"], progress');
          for (var i = 0; i < bars.length; i++) {
            var el = bars[i];
            var now = el.getAttribute ? el.getAttribute('aria-valuenow') : null;
            if (now == null && el.tagName === 'PROGRESS') now = el.value;
            if (now == null) continue;
            var n = parseFloat(now);
            if (n >= 0 && n <= 100) { send(n, 'bar'); return true; }
          }
        } catch (e) {}
        return false;
      }

      function scanAll(force) {
        if (window.__musePaused || document.hidden) return false;
        if (!force && isTyping()) return false;
        // 按优先级命中一个就返回：以前会继续扫进度条/存储，后扫到的值把文字里读到的正确用量覆盖掉
        try {
          var body = document.body ? (document.body.textContent || '') : '';
          if (body.length > 60000) body = body.slice(-60000);
          if (scanText(body)) return true;
        } catch (e) {}
        if (scanBars()) return true;
        if (scanStorage()) return true;
        return false;
      }

      function peekText(resp, cb) {
        try {
          var r = typeof resp.clone === 'function' ? resp.clone() : resp;
          if (r.body && typeof r.body.getReader === 'function' && typeof TextDecoder === 'function') {
            var reader = r.body.getReader();
            var chunks = [];
            var total = 0;
            var done = false;
            var finish = function () {
              if (done) return;
              done = true;
              var text = '';
              try {
                var len = 0, i;
                for (i = 0; i < chunks.length; i++) len += chunks[i].byteLength || chunks[i].length || 0;
                var out = new Uint8Array(len), off = 0;
                for (i = 0; i < chunks.length; i++) {
                  out.set(chunks[i], off);
                  off += chunks[i].byteLength || chunks[i].length || 0;
                }
                text = new TextDecoder('utf-8').decode(out.subarray(0, 262144));
              } catch (e) {}
              cb(text);
            };
            var pump = function () {
              reader.read().then(function (res) {
                if (res.done) { finish(); return; }
                var v = res.value;
                if (v) {
                  total += v.byteLength || v.length || 0;
                  chunks.push(v);
                }
                if (total >= 262144) {
                  try { reader.cancel(); } catch (e) {}
                  finish();
                  return;
                }
                pump();
              }).catch(function () { finish(); });
            };
            pump();
          } else {
            r.text().then(function (t) { cb(t || ''); }).catch(function () {});
          }
        } catch (e) {}
      }

      function headerVal(headers, name) {
        if (!headers) return null;
        try {
          if (typeof headers.get === 'function') return headers.get(name);
          if (Array.isArray(headers)) {
            for (var i = 0; i < headers.length; i++) {
              if (headers[i] && String(headers[i][0]).toLowerCase() === name) return headers[i][1];
            }
            return null;
          }
          for (var k in headers) {
            if (String(k).toLowerCase() === name) return headers[k];
          }
        } catch (e) {}
        return null;
      }

      var rawFetch = window.fetch;
      if (rawFetch) {
        window.fetch = function (input, init) {
          init = init || {};
          var promise = rawFetch.apply(this, arguments);
          try {
            var reqUrl = (input && input.url) ? input.url : String(input);
            var method = String(init.method || (input && input.method) || 'GET').toUpperCase();
            var u = new URL(reqUrl, location.href);
            if (u.origin !== location.origin) return promise;
            var path = u.pathname + u.search;
            if (u.pathname.indexOf('/_next/static/') === 0 || u.pathname.indexOf('/images/') === 0 || u.pathname.indexOf('/favicon') === 0) return promise;
            if (/\.(js|css|png|jpe?g|webp|gif|svg|ico|woff2?|ttf|mp4|webm|m3u8)(\?|$)/i.test(u.pathname)) return promise;
            var isRsc = false;
            try { isRsc = u.searchParams.has('_rsc') || headerVal(init.headers, 'rsc') === '1'; } catch (e) {}
            var interesting = isRsc || method === 'POST' ||
              /api|usage|subscription|quota|billing|settings|account|credit|plan|limit|percent/i.test(path);
            if (!interesting) return promise;

            var action = headerVal(init.headers, 'next-action') || headerVal(input && input.headers, 'next-action');

            promise.then(function (resp) {
              try {
                if (!resp || typeof resp.clone !== 'function') return;
                var ctype = '';
                try { ctype = String(resp.headers.get('content-type') || '').toLowerCase(); } catch (e) {}
                if (ctype.indexOf('image/') === 0 || ctype.indexOf('video/') === 0 || ctype.indexOf('audio/') === 0 || ctype.indexOf('font/') === 0) return;
                // 只读响应流前 256KB 就取消，避免把长聊天流整段缓存导致页面卡顿
                peekText(resp, function (t) {
                  if (!t || window.__musePaused) return;
                  var pv = parsePercent(t);
                  if (pv !== null) send(pv, 'fetch'); else scanText(t);
                  if (method === 'POST' && action && /percentUsed|percent_used|usagePercent|usage_percent/i.test(t)) {
                    try {
                      var bp;
                      if (init.body != null) {
                        bp = Promise.resolve(typeof init.body === 'string' ? init.body : null);
                      } else if (input && typeof input.clone === 'function') {
                        bp = input.clone().text().catch(function () { return null; });
                      } else {
                        bp = Promise.resolve(null);
                      }
                      bp.then(function (b) {
                        if (b == null) return;
                        try {
                          localStorage.setItem('__museUsageAction', action);
                          localStorage.setItem('__museUsageBody', b);
                        } catch (e) {}
                      });
                    } catch (e) {}
                  }
                });
              } catch (e) {}
            }).catch(function () {});
          } catch (e) {}
          return promise;
        };
      }

      try {
        var xhrOpen = XMLHttpRequest.prototype.open;
        var xhrSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (m, url) {
          try {
            this.__museMethod = String(m || 'GET').toUpperCase();
            this.__museUrl = String(url || '');
          } catch (e) {}
          return xhrOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function () {
          try {
            // 同一个 XHR 多次 send 时不要重复挂 load 监听
            if (!this.__museLoadHooked) {
              this.__museLoadHooked = true;
              this.addEventListener('load', function () {
                try {
                  if (window.__musePaused) return;
                  if (this.__museUrl) {
                    var xu = new URL(this.__museUrl, location.href);
                    if (xu.origin !== location.origin) return;
                  }
                  var rt = this.responseType;
                  var t = '';
                  if (rt === '' || rt === 'text') t = this.responseText || '';
                  else if (rt === 'json' && this.response) t = JSON.stringify(this.response);
                  if (!t || t.length > 400000) return;
                  var xv = parsePercent(t);
                  if (xv !== null) send(xv, 'xhr');
                  else scanText(t);
                } catch (e) {}
              });
            }
          } catch (e) {}
          return xhrSend.apply(this, arguments);
        };
      } catch (e) {}

      window.__museScanNow = function () {
        return scanAll(true);
      };

      // 返回字符串状态：'sent' / 'throttled' / 'no-action' / 'typing' / 'paused'
      window.__museReplayUsage = function () {
        if (window.__musePaused || !rawFetch) return 'paused';
        var action = null, body = null, savedAt = 0;
        try {
          action = localStorage.getItem('__museUsageAction');
          body = localStorage.getItem('__museUsageBody');
          savedAt = parseInt(localStorage.getItem('__museLastReplay') || '0', 10) || 0;
        } catch (e) {}
        if (!action || body == null) return 'no-action';
        var now = Date.now();
        // 10 分钟一次；时间戳也存 localStorage，刷新页面不会把节流清零
        if (now - Math.max(lastRefresh, savedAt) < 600000) return 'throttled';
        if (isTyping()) return 'typing';
        lastRefresh = now;
        try { localStorage.setItem('__museLastReplay', String(now)); } catch (e) {}
        try {
          rawFetch('/', {
            method: 'POST',
            headers: { 'next-action': action, 'content-type': 'text/plain;charset=UTF-8' },
            credentials: 'include',
            body: body
          }).then(function (r) { return r.text(); }).then(function (t) {
            var pv = parsePercent(t);
            if (pv !== null) { send(pv, 'replay'); return; }
            try {
              localStorage.removeItem('__museUsageAction');
              localStorage.removeItem('__museUsageBody');
            } catch (e) {}
          }).catch(function () {});
          return 'sent';
        } catch (e) { return 'no-action'; }
      };

      window.__museSetPaused = function (on) {
        window.__musePaused = !!on;
        try {
          if (on) {
            if (!document.getElementById('__muse_pause_style')) {
              var ps = document.createElement('style');
              ps.id = '__muse_pause_style';
              ps.textContent = '*{animation-play-state:paused!important;transition:none!important}';
              (document.head || document.documentElement).appendChild(ps);
            }
            var media = document.querySelectorAll('video,audio');
            for (var i = 0; i < media.length; i++) { try { media[i].pause(); } catch (e) {} }
          } else {
            var el = document.getElementById('__muse_pause_style');
            if (el) el.remove();
          }
        } catch (e) {}
      };

      window.__museSetReplay = function (on) {
        window.__museReplayEnabled = !!on;
      };

      function isVisible(el) {
        try {
          if (!el || el.disabled || el.readOnly) return false;
          var r = el.getBoundingClientRect();
          return r.width > 2 && r.height > 2;
        } catch (e) { return false; }
      }

      function pickTextTarget() {
        // 先找多行输入框/富文本框（聊天框），再退回单行输入框（避免把搜索框当聊天框填进去）
        var multi = document.querySelectorAll('textarea, [contenteditable="true"]');
        for (var i = 0; i < multi.length; i++) {
          var m = multi[i];
          if (m.type === 'file' || m.type === 'hidden') continue;
          if (isVisible(m)) return m;
        }
        var single = document.querySelectorAll('input[type="text"], input[type="search"], input:not([type])');
        for (var j = 0; j < single.length; j++) {
          var s = single[j];
          if (s.type === 'file' || s.type === 'hidden') continue;
          if (isVisible(s)) return s;
        }
        return null;
      }

      function fillText(el, text) {
        try { el.focus(); } catch (e) {}
        if (el.tagName === 'TEXTAREA' || el.tagName === 'INPUT') {
          try {
            var proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
            var desc = Object.getOwnPropertyDescriptor(proto, 'value');
            if (desc && desc.set) desc.set.call(el, text);
            else el.value = text;
          } catch (e) { try { el.value = text; } catch (e2) {} }
          el.dispatchEvent(new Event('input', { bubbles: true }));
          return true;
        }
        try {
          if (!document.execCommand('insertText', false, text)) throw new Error('execCommand');
        } catch (e) {
          try {
            el.textContent = text;
            el.dispatchEvent(new Event('input', { bubbles: true }));
          } catch (e2) { return false; }
        }
        return true;
      }

      window.__museInject = function (items) {
        try {
          items = items || [];
          var inputs = Array.prototype.slice.call(document.querySelectorAll('input[type="file"]'));
          var allText = items.length > 0 && items.every(function (i) { return i.text != null; });
          // 纯文本优先填页面文本框；页面有上传控件但没文本框时再退回成 text.txt 走上传
          if (allText) {
            var target = pickTextTarget();
            if (target && fillText(target, items.map(function (i) { return i.text; }).join('\n'))) {
              return { ok: true, mode: 'text' };
            }
            if (inputs.length === 0) return { ok: false, mode: 'no-input' };
          }
          if (inputs.length === 0) return { ok: false, mode: 'no-input' };

          var dt = new DataTransfer();
          for (var k = 0; k < items.length; k++) {
            var it = items[k];
            if (it.text != null) {
              dt.items.add(new File([it.text], 'text.txt', { type: 'text/plain' }));
              continue;
            }
            var bin = atob(it.b64 || '');
            var bytes = new Uint8Array(bin.length);
            for (var j = 0; j < bin.length; j++) bytes[j] = bin.charCodeAt(j);
            dt.items.add(new File([bytes], it.name || 'file.bin', { type: it.mime || 'application/octet-stream' }));
          }

          var input = inputs[inputs.length - 1];
          input.files = dt.files;
          input.dispatchEvent(new Event('input', { bubbles: true }));
          input.dispatchEvent(new Event('change', { bubbles: true }));
          return { ok: true, mode: 'file', count: dt.files.length };
        } catch (e) {
          return { ok: false, mode: 'error', error: String(e) };
        }
      };

      setInterval(function () { scanAll(false); }, 15000);
      document.addEventListener('visibilitychange', function () {
        if (!document.hidden) scanAll(false);
      });
      setTimeout(function () { scanAll(false); }, 2000);
      // 起始就是暂停状态时，把暂停样式和媒体暂停也立即套上（之前只在切开关时才做）
      if (window.__musePaused) {
        try { window.__museSetPaused(true); } catch (e) {}
      }
    })();
    """#
}
