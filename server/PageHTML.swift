//
//  PageHTML.swift — the root-page document (HTML/CSS/JS) served at `/` and
//  for browser navigations to `/stream`.
//
//  Kept in its own file so the server logic in PSEyeServer.swift stays
//  readable. The content itself is the user-iterated UI (dark theme, view
//  toggles, stats overlay, footer) — change with care and re-run the test
//  suite. Served verbatim; the multiline literal strips the closing
//  delimiter's indentation exactly like the original inline literal.
//
import Foundation

/// The root page, served verbatim at `GET /`.
enum PageHTML {
    static let value = """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>PS3 Eye Camera</title>
        <style>
          :root { color-scheme: dark; }
          * { box-sizing: border-box; }
          body { margin:0; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;
                 background:#0d1117; color:#e6edf3; padding:1.5rem; }
          .wrap { max-width:880px; margin:0 auto; }
          h1 { font-size:1.4rem; margin:0 0 1rem; display:flex; align-items:center; gap:.5rem; }
          .badge { font-size:.75rem; padding:.15rem .6rem; border-radius:999px; background:#1f2937;
                   color:#9ca3af; border:1px solid #374151; }
          .badge.live { background:#065f46; color:#6ee7b7; border-color:#059669; }
          .badge.warn { background:#7c2d12; color:#fdba74; border-color:#c2410c; }
          .stage { position:relative; background:#000; border:1px solid #30363d; border-radius:.75rem; overflow:hidden;
                   aspect-ratio:4/3; display:flex; align-items:center; justify-content:center; }
          .stage img { max-width:100%; max-height:100%; height:auto; object-fit:contain; display:block; }
          .stage .ph { position:absolute; inset:0; display:none; align-items:center; justify-content:center;
                       background:#111418; color:#8b949e; font-size:.95rem; z-index:2; }
          .stage .ph.on { display:flex; }
          .controls { display:flex; gap:1rem; flex-wrap:wrap; margin-top:1rem; }
          .card { background:#161b22; border:1px solid #30363d; border-radius:.6rem; padding:1rem; flex:1; min-width:240px; }
          .card h2 { font-size:.8rem; text-transform:uppercase; letter-spacing:.08em; color:#8b949e; margin:0 0 .75rem; }
          .stat { font-size:1.05rem; }
          .stat small { color:#8b949e; font-size:.8rem; }
          select, button { background:#21262d; color:#e6edf3; border:1px solid #30363d; border-radius:.4rem;
                           padding:.45rem .75rem; font-size:.95rem; }
          button:hover, select:hover { border-color:#58a6ff; }
          .row { display:flex; gap:.75rem; flex-wrap:wrap; }
          .row .stat { flex:1; min-width:120px; }
          .links { margin-top:1rem; font-size:.85rem; color:#8b949e; }
          .links code { background:#21262d; padding:.1rem .4rem; border-radius:.3rem; color:#e6edf3; }
          .links a { color:#58a6ff; }
          .footer { margin-top:1.5rem; padding-top:.75rem; border-top:1px solid #21262d;
                    font-size:.8rem; color:#8b949e; display:flex; flex-wrap:wrap; }
          .footer .fc { flex:1 1 100%; display:flex; }
          .footer .fc.right { justify-content:flex-start; }
          .footer a { color:#58a6ff; text-decoration:none; }
          .footer a:hover { text-decoration:underline; }
          @media (min-width:700px) {
            .footer .fc { flex:1 1 50%; }
            .footer .fc.right { justify-content:flex-end; }
          }
          .switchrow { display:flex; align-items:center; gap:.8rem; }
          .switchlabel { font-size:.85rem; color:#8b949e; }
          .viewtoggles { margin-left:auto; display:flex; gap:.5rem; }
          .togglebtn { background:#21262d; color:#9ca3af; border:1px solid #374151; border-radius:.5rem;
                       width:2.1rem; height:2.1rem; padding:0; display:inline-flex; align-items:center;
                       justify-content:center; font-size:1.1rem; line-height:1; cursor:pointer;
                       transition:background .15s,color .15s; }
          .togglebtn:hover { border-color:#58a6ff; }
          .togglebtn.on { background:#1f6feb; color:#fff; border-color:#388bfd; }
          .togglebtn .glyph { display:block; line-height:1; }
          .togglebtn .glyph.fill { transform:translate(1px,-1px); }
          .togglebtn .glyph.flip { transform:translateY(-1px); }
          .stats-panel { display:none; position:absolute; right:.6rem; bottom:.6rem; z-index:3;
                         background:rgba(2,6,12,.5); border:1px solid #30363d; border-radius:.4rem;
                         padding:.5rem .7rem; font-family:ui-monospace,SFMono-Regular,Menlo,monospace;
                         font-size:.72rem; line-height:1.55; color:#c9d1d9; min-width:220px;
                         box-shadow:0 2px 8px rgba(0,0,0,.5); }
          .stats-panel.show { display:block; }
          .stats-panel .sr { display:flex; justify-content:space-between; gap:1.2rem; }
          .stats-panel .sr span { color:#8b949e; }
          .stats-panel .sr b { color:#e6edf3; font-weight:600; text-align:right; white-space:nowrap; }
          .switch { position:relative; display:inline-block; width:44px; height:24px; flex:0 0 auto; }
          .switch input { opacity:0; width:0; height:0; }
          .slider { position:absolute; cursor:pointer; inset:0; background:#30363d;
                    border-radius:12px; transition:.2s; }
          .slider:before { content:""; position:absolute; height:18px; width:18px; left:3px;
                           bottom:3px; background:#e6edf3; border-radius:50%; transition:.2s; }
          .switch input:checked + .slider { background:#238636; }
          .switch input:checked + .slider:before { transform:translateX(20px); }
        </style></head>
        <body>
        <div class="wrap">
          <h1>
            <span style="display:flex;align-items:center;gap:.5rem">🅿️ PS3 Eye Camera <span class="badge" id="statusBadge">connecting…</span></span>
            <span class="viewtoggles">
              <button type="button" id="btnFill" class="togglebtn" title="Fill the frame (stretch to stage)" aria-label="Fill the frame"><span class="glyph fill">⛶</span></button>
              <button type="button" id="btnFlip" class="togglebtn" title="Mirror (flip horizontally)" aria-label="Mirror"><span class="glyph flip">⬌</span></button>
              <button type="button" id="btnStats" class="togglebtn" title="Stats for nerds" aria-label="Stats for nerds"><span class="glyph stats">%</span></button>
            </span>
          </h1>
          <div class="stage">
            <img id="stream" src="/stream?outfps=capture" alt="live stream">
            <div class="ph" id="ph">Reconnecting…</div>
            <div class="stats-panel" id="statsPanel">
              <div class="sr"><span>Mode</span><b id="stMode">—</b></div>
              <div class="sr"><span>Resolution</span><b id="stRes">—</b></div>
              <div class="sr"><span>Capture FPS</span><b id="stCapFPS">—</b></div>
              <div class="sr"><span>Output rate</span><b id="stOut">—</b></div>
              <div class="sr"><span>Measured FPS</span><b id="stMeas">—</b></div>
              <div class="sr"><span>Frame gen</span><b id="stGen">—</b></div>
              <div class="sr"><span>Camera epoch</span><b id="stEpoch">—</b></div>
              <div class="sr"><span>Fill / Mirror</span><b id="stView">—</b></div>
              <div class="sr"><span>Rendered</span><b id="stRendered">—</b></div>
            </div>
          </div>
          <div class="controls">
            <div class="card">
              <h2>Output rate</h2>
              <div class="switchrow">
                <span class="switchlabel" id="fpsLabel">Turn on FPS cap</span>
                <label class="switch">
                  <input type="checkbox" id="fpsCap" onchange="setFps(this.checked ? '30' : 'capture')">
                  <span class="slider"></span>
                </label>
              </div>
              <p style="margin:.6rem 0 0;font-size:.7rem;color:#8b949e">By default the stream runs at the camera's full capture rate. Turning on the cap limits output to 30 fps for clients that can't keep up.</p>
            </div>
            <div class="card">
              <h2>Camera</h2>
              <div class="row">
                <div class="stat"><small>Mode</small><br><span id="statMode">—</span></div>
                <div class="stat"><small>Capture</small><br><span id="statCapture">—</span></div>
              </div>
            </div>
            <div class="card">
              <h2>Actions</h2>
              <div class="row">
                <a id="snapLink" href="/snapshot.jpg" download><button type="button">📷 Snapshot</button></a>
                <button type="button" id="copyStream">🔗 Copy stream URL</button>
              </div>
            </div>
          </div>
          <div class="links">
            Use <code>/stream</code> in OBS (Media Source) or VLC (Open Network Stream). Direct URLs:
            <code>/stream?outfps=30</code>, <code>/stream?outfps=capture</code>.
          </div>
          <footer class="footer">
            <div class="fc left"><a href="https://github.com/kentwait/pseye-osx-arm64" target="_blank" rel="noopener">github.com/kentwait/pseye-osx-arm64</a></div>
            <div class="fc right">Licensed under&nbsp;<a href="https://github.com/kentwait/pseye-osx-arm64/blob/main/LICENSE" target="_blank" rel="noopener">GPL-2.0</a></div>
          </footer>
        </div>
        <script>
        var stream = document.getElementById('stream');
        var currentFPS = 'capture';
        var lastEpoch = -1;
        var rearmTimer = null;
        var lastGen = -1;
        var lastGenAt = 0;
        var measuredFPS = 0;

        function setBadge(text, cls) {
          var badge = document.getElementById('statusBadge');
          badge.textContent = text;
          badge.className = 'badge' + (cls ? ' ' + cls : '');
        }

        function showReconnecting(msg) {
          document.getElementById('ph').textContent = msg || 'Reconnecting…';
          document.getElementById('ph').className = 'ph on';
          setBadge(msg || 'reconnecting…', 'warn');
        }

        function hideReconnecting() {
          document.getElementById('ph').className = 'ph';
        }

        // Re-arm the <img> with a fresh connection (cache-buster forces the
        // browser to open a new TCP connection rather than reuse a dead one).
        function armStream() {
          showReconnecting();
          stream.src = '/stream?outfps=' + currentFPS + '&t=' + Date.now();
        }

        stream.onload = function() {
          hideReconnecting();
          setBadge('LIVE', 'live');
        };
        stream.onerror = function() {
          // Stream connection died (camera restart, server blip) — poll
          // status; armStream() from refresh() will bring it back.
          showReconnecting();
        };

        // View toggles: Fill stretches the stream to the stage (the original
        // behavior); Mirror flips it horizontally. Both default off.
        function applyView() {
          var fill = document.getElementById('btnFill').classList.contains('on');
          var flip = document.getElementById('btnFlip').classList.contains('on');
          if (fill) {
            stream.style.width = '100%';
            stream.style.height = '100%';
            stream.style.objectFit = 'contain';
            stream.style.maxWidth = 'none';
            stream.style.maxHeight = 'none';
          } else {
            stream.style.width = '';
            stream.style.height = '';
            stream.style.objectFit = '';
            stream.style.maxWidth = '';
            stream.style.maxHeight = '';
          }
          stream.style.transform = flip ? 'scaleX(-1)' : '';
          // Snapshot follows the Mirror toggle: ask the server for a flipped frame.
          var snap = document.getElementById('snapLink');
          if (snap) { snap.href = flip ? '/snapshot.jpg?flip=1' : '/snapshot.jpg'; }
        }
        document.getElementById('btnFill').addEventListener('click', function() {
          this.classList.toggle('on');
          applyView();
        });
        document.getElementById('btnFlip').addEventListener('click', function() {
          this.classList.toggle('on');
          applyView();
        });
        document.getElementById('btnStats').addEventListener('click', function() {
          this.classList.toggle('on');
          document.getElementById('statsPanel').classList.toggle('show');
          if (this.classList.contains('on')) { updateStats(); }
        });

        function updateStats() {
          var panel = document.getElementById('statsPanel');
          if (!panel.classList.contains('show')) return;
          document.getElementById('stMode').textContent = lastStatus ? lastStatus.mode : '—';
          document.getElementById('stRes').textContent = lastStatus ? lastStatus.w + '×' + lastStatus.h : '—';
          document.getElementById('stCapFPS').textContent = lastStatus ? lastStatus.captureFPS + ' fps' : '—';
          document.getElementById('stOut').textContent = (currentFPS === '30') ? '30 fps (cap)' : 'capture';
          document.getElementById('stMeas').textContent = measuredFPS > 0 ? measuredFPS + ' fps' : '—';
          document.getElementById('stGen').textContent = lastStatus ? String(lastStatus.generation) : '—';
          document.getElementById('stEpoch').textContent = lastStatus ? String(lastStatus.epoch) : '—';
          var fill = document.getElementById('btnFill').classList.contains('on') ? '⛶' : '·';
          var flip = document.getElementById('btnFlip').classList.contains('on') ? '⬌' : '·';
          document.getElementById('stView').textContent = fill + ' / ' + flip;
          var w = stream.naturalWidth || (lastStatus ? lastStatus.w : 0);
          var h = stream.naturalHeight || (lastStatus ? lastStatus.h : 0);
          document.getElementById('stRendered').textContent = w + '×' + h;
        }

        function setFps(v) {
          currentFPS = v;
          armStream();
        }
        function copyStream() {
          var url = 'http://' + location.host + '/stream';
          if (navigator.clipboard && navigator.clipboard.writeText) {
            navigator.clipboard.writeText(url).then(function() {
              setBadge('copied ✓', 'live');
              setTimeout(refresh, 1200);
            });
          } else {
            setBadge(url, '');
          }
        }
        var lastStatus = null;
        function refresh() {
          fetch('/status.json').then(function(r) { return r.json(); }).then(function(s) {
            lastStatus = s;
            document.getElementById('statMode').textContent = s.mode;
            document.getElementById('statCapture').textContent = s.captureFPS + ' fps';
            // Measured FPS from generation deltas between polls (~2s window).
            var now = Date.now();
            if (lastGen >= 0 && lastGenAt > 0 && s.generation >= lastGen && now > lastGenAt) {
              measuredFPS = Math.round((s.generation - lastGen) * 1000 / (now - lastGenAt));
            }
            lastGen = s.generation;
            lastGenAt = now;
            updateStats();
            // The <img> renders at its native pixel size (640x480 or 320x240),
            // centered in the fixed .stage; it only shrinks if the stage is
            // smaller than the stream. The outer div (border) never resizes.
            if (s.epoch !== lastEpoch) {
              // Camera (re)started — our stream connection is stale. Re-arm.
              lastEpoch = s.epoch;
              if (s.running && s.hasFrame) { armStream(); }
              else if (s.running) { showReconnecting('starting…'); }
              else { setBadge('stopped', ''); }
              return;
            }
            if (s.running && s.hasFrame) {
              if (stream.complete && stream.naturalWidth === 0) { armStream(); }
              else { hideReconnecting(); setBadge('LIVE', 'live'); }
            } else if (s.running) {
              showReconnecting('starting…');
            } else {
              setBadge('stopped', '');
            }
          }).catch(function() {
            setBadge('offline', '');
            showReconnecting('offline — retrying…');
            // Keep polling quickly while the server is down.
            clearTimeout(rearmTimer);
            rearmTimer = setTimeout(refresh, 1000);
          });
        }
        document.getElementById('copyStream').addEventListener('click', copyStream);
        refresh();
        setInterval(refresh, 2000);
        </script>
        </body></html>
        """
}
