import Foundation

/// 注入到页面里的两段脚本。
/// 原则：只在同源范围内读响应；不发任何跨域请求；不覆盖页面全局事件默认行为（不劫持 Event.prototype）。
enum InjectJS {

    /// documentStart 注入：解除「禁止选中/复制」
    static let textSelect = #"""
    (function () {
      if (window.__museTextSelect) return;
      window.__museTextSelect = true;
      window.__museTextSelectOn = true;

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
        window.addEventListener(type, function (e) { e.stopPropagation(); }, true);
        document.addEventListener(type, function (e) { e.stopPropagation(); }, true);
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

      apply();
      setInterval(function () { if (!document.hidden) apply(); }, 8000);
    })();
    """#

    /// documentStart 注入：网页外观（跟随系统 / 浅色 / 深色）
    static let appearance = #"""
    (function () {
      if (window.__museAppearance) return;
      window.__museAppearance = true;
      var mode = 'system';
      try {
        var saved = localStorage.getItem('__museAppearanceMode');
        if (saved) mode = saved;
      } catch (e) {}
      window.__museAppearanceMode = mode;
      var origMatchMedia = window.matchMedia ? window.matchMedia.bind(window) : null;
      function isDark() {
        if (window.__museAppearanceMode === 'dark') return true;
        if (window.__museAppearanceMode === 'light') return false;
        return origMatchMedia ? origMatchMedia('(prefers-color-scheme: dark)').matches : false;
      }
      if (origMatchMedia) {
        window.matchMedia = function (query) {
          var q = String(query);
          if (/prefers-color-scheme/.test(q)) {
            var wantDark = /dark/.test(q);
            var matches = wantDark ? isDark() : !isDark();
            return {
              matches: matches, media: q, onchange: null,
              addListener: function () {}, removeListener: function () {},
              addEventListener: function () {}, removeEventListener: function () {},
              dispatchEvent: function () { return false; }
            };
          }
          return origMatchMedia(query);
        };
      }
      function apply() {
        try {
          var dark = isDark();
          var root = document.documentElement;
          if (root) {
            root.style.colorScheme = dark ? 'dark' : 'light';
            root.setAttribute('data-muse-appearance', dark ? 'dark' : 'light');
          }
          var meta = document.querySelector('meta[name="color-scheme"]');
          if (!meta && document.head) {
            meta = document.createElement('meta');
            meta.setAttribute('name', 'color-scheme');
            document.head.appendChild(meta);
          }
          if (meta) meta.setAttribute('content', dark ? 'dark' : 'light');
        } catch (e) {}
      }
      window.__museSetAppearance = function (m) {
        window.__museAppearanceMode = (m === 'dark' || m === 'light') ? m : 'system';
        try { localStorage.setItem('__museAppearanceMode', window.__museAppearanceMode); } catch (e) {}
        apply();
      };
      apply();
      document.addEventListener('DOMContentLoaded', apply);
    })();
    """#

    /// documentEnd 注入：用量读取 + 文本注入 + 文件注入 + 暂停
    static let pageBridge = #"""
    (function () {
      if (window.__museBridge) return;
      window.__museBridge = true;

      var lastSent = -1;
      var lastRefresh = 0;
      var lastInputAt = 0;
      var editableFocused = false;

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

      var lastProbeAt = 0;
      function probe(text, where) {
        try {
          var m = /percent|usage|quota|remaining|credit|额度|用量/i.exec(text);
          if (!m) return;
          var now = Date.now();
          if (now - lastProbeAt < 1500) return;
          lastProbeAt = now;
          var start = Math.max(0, m.index - 90);
          post({ type: 'probe', text: where + ' :: ' + text.slice(start, start + 260) });
        } catch (e) {}
      }

      function isEditable(el) {
        return !!el && (el.tagName === 'TEXTAREA' || el.tagName === 'INPUT' || el.isContentEditable === true);
      }

      function isTyping() {
        return editableFocused || (Date.now() - lastInputAt < 3000);
      }

      document.addEventListener('input', function () { lastInputAt = Date.now(); }, true);
      document.addEventListener('focusin', function (e) { editableFocused = isEditable(e.target); }, true);
      document.addEventListener('focusout', function () { editableFocused = false; }, true);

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
          var bars = document.querySelectorAll('[role="progressbar"], progress, [aria-valuenow]');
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
        var found = false;
        try {
          var body = document.body ? (document.body.textContent || '') : '';
          if (body.length > 60000) body = body.slice(-60000);
          if (scanText(body)) found = true;
        } catch (e) {}
        if (scanBars()) found = true;
        if (scanStorage()) found = true;
        return found;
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
                  if (pv !== null) send(pv, 'fetch'); else { scanText(t); probe(t, path); }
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
                if (this.__museUrl && /usage|percent|quota|limit|credit|settings|subscription/i.test(this.__museUrl)) {
                  probe(t, 'xhr ' + this.__museUrl);
                }
              } catch (e) {}
            });
          } catch (e) {}
          return xhrSend.apply(this, arguments);
        };
      } catch (e) {}

      window.__museScanNow = function () {
        return scanAll(true);
      };

      window.__museReplayUsage = function () {
        if (window.__musePaused || !rawFetch) return false;
        var action = null, body = null;
        try {
          action = localStorage.getItem('__museUsageAction');
          body = localStorage.getItem('__museUsageBody');
        } catch (e) {}
        if (!action || body == null) return false;
        var now = Date.now();
        // 与 v1.8 一致：10 分钟一次；打字中延后，等下一轮 tick 再补
        if (now - lastRefresh < 600000) return false;
        if (isTyping()) return false;
        lastRefresh = now;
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
          return true;
        } catch (e) { return false; }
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

      window.__museInject = function (items) {
        try {
          var inputs = Array.prototype.slice.call(document.querySelectorAll('input[type="file"]'));
          if (inputs.length === 0) {
            var texts = items.filter(function (i) { return i.text != null; });
            if (texts.length === items.length && texts.length > 0) {
              var ta = document.querySelector('textarea') || document.querySelector('[contenteditable="true"]');
              if (ta) {
                var joined = texts.map(function (i) { return i.text; }).join('\n');
                ta.focus();
                if (ta.tagName === 'TEXTAREA' || ta.tagName === 'INPUT') {
                  try {
                    var proto = ta.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
                    var desc = Object.getOwnPropertyDescriptor(proto, 'value');
                    if (desc && desc.set) desc.set.call(ta, joined);
                    else ta.value = joined;
                  } catch (e) { try { ta.value = joined; } catch (e2) {} }
                  ta.dispatchEvent(new Event('input', { bubbles: true }));
                } else {
                  document.execCommand('insertText', false, joined);
                }
                return { ok: true, mode: 'text' };
              }
            }
            return { ok: false, mode: 'no-input' };
          }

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

      setInterval(scanAll, 15000);
      document.addEventListener('visibilitychange', function () {
        if (!document.hidden) scanAll();
      });
      setTimeout(scanAll, 2000);
    })();
    """#
}
