import Foundation

/// 注入到页面里的两段脚本。
/// 原则：只在同源范围内读响应；不发任何跨域请求；不覆盖页面全局事件默认行为（不劫持 Event.prototype）。
enum InjectJS {

    /// documentStart 注入：解除「禁止选中/复制」
    static let textSelect = #"""
    (function () {
      if (window.__museTextSelect) return;
      window.__museTextSelect = true;

      function apply() {
        try {
          if (document.getElementById('__musebox_sel_style')) return;
          var style = document.createElement('style');
          style.id = '__musebox_sel_style';
          style.textContent = '*{-webkit-user-select:text!important;user-select:text!important;-webkit-touch-callout:default!important}' +
            '::selection{background:rgba(56,132,255,.35)!important}';
          var host = document.documentElement || document.head || document.body;
          if (host) host.appendChild(style);
        } catch (e) {}
      }

      ['selectstart', 'contextmenu'].forEach(function (type) {
        window.addEventListener(type, function (e) { e.stopPropagation(); }, true);
        document.addEventListener(type, function (e) { e.stopPropagation(); }, true);
      });

      apply();
      window.__museEnableTextSelect = apply;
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
        var m = text.match(/"percentUsed"\s*:\s*(\d+(?:\.\d+)?)/);
        if (!m) return null;
        var v = parseFloat(m[1]);
        return (v >= 0 && v <= 100) ? v : null;
      }

      function scanText(text) {
        if (!text) return;
        var v = parsePercent(text);
        if (v !== null) { send(v, 'dom'); return; }
        var pats = [
          /(?:used|已用|已使用|用量)\D{0,16}?(\d{1,3}(?:\.\d+)?)\s*%/i,
          /(\d{1,3}(?:\.\d+)?)\s*%\s*(?:used|已用|已使用)/i
        ];
        for (var i = 0; i < pats.length; i++) {
          var m = text.match(pats[i]);
          if (m) {
            var x = parseFloat(m[1]);
            if (x >= 0 && x <= 100) { send(x, 'dom'); return; }
          }
        }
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

      function scanAll() {
        if (window.__musePaused || document.hidden || isTyping()) return;
        try { scanText(document.body ? document.body.innerText : ''); } catch (e) {}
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
            var interesting = (method === 'POST' && u.pathname === '/') ||
              /usage|subscription|quota|billing|percent/i.test(path);
            if (!interesting) return promise;

            var action = headerVal(init.headers, 'next-action') || headerVal(input && input.headers, 'next-action');
            var bodyPromise;
            if (init.body != null) {
              bodyPromise = Promise.resolve(typeof init.body === 'string' ? init.body : null);
            } else if (input && typeof input.clone === 'function') {
              bodyPromise = input.clone().text().catch(function () { return null; });
            } else {
              bodyPromise = Promise.resolve(null);
            }

            promise.then(function (resp) {
              try {
                if (!resp || typeof resp.clone !== 'function') return;
                var clen = parseInt(resp.headers.get('content-length') || '0', 10);
                if (clen > 600000) return;
                resp.clone().text().then(function (t) {
                  if (!t || t.length > 600000) return;
                  var pv = parsePercent(t);
                  if (pv !== null) send(pv, 'fetch'); else scanText(t);
                  if (method === 'POST' && action && t.indexOf('percentUsed') >= 0) {
                    bodyPromise.then(function (b) {
                      if (b == null) return;
                      try {
                        localStorage.setItem('__museUsageAction', action);
                        localStorage.setItem('__museUsageBody', b);
                      } catch (e) {}
                    });
                  }
                }).catch(function () {});
              } catch (e) {}
            }).catch(function () {});
          } catch (e) {}
          return promise;
        };
      }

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
          var media = document.querySelectorAll('video,audio');
          for (var i = 0; i < media.length; i++) { if (on) media[i].pause(); }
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
                  ta.value = joined;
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

      setInterval(scanAll, 5000);
      document.addEventListener('visibilitychange', function () {
        if (!document.hidden) scanAll();
      });
      setTimeout(scanAll, 1500);
    })();
    """#
}
