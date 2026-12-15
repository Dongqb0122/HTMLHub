import Foundation

enum WebStudioAssets {
    static let studioHTML = """
    <!DOCTYPE html>
    <html lang="zh-CN">
    <head>
      <meta charset="UTF-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1.0" />
      <title>HTMLHub 局域网工作台</title>
      <style>
        :root {
          --bg: #0b1120;
          --panel: #111827;
          --panel2: #1e293b;
          --border: rgba(148, 163, 184, 0.18);
          --accent: #38bdf8;
          --accent2: #818cf8;
          --text: #f1f5f9;
          --muted: #94a3b8;
          --danger: #f87171;
          --ok: #34d399;
        }
        * { box-sizing: border-box; }
        body {
          margin: 0;
          font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
          background: var(--bg);
          color: var(--text);
          height: 100vh;
          display: flex;
          flex-direction: column;
        }
        header {
          display: flex;
          align-items: center;
          justify-content: space-between;
          gap: 12px;
          padding: 10px 16px;
          background: var(--panel);
          border-bottom: 1px solid var(--border);
          flex-wrap: wrap;
        }
        .brand { display: flex; align-items: center; gap: 10px; font-weight: 700; font-size: 16px; }
        .badge { font-size: 11px; padding: 2px 8px; border-radius: 999px; background: rgba(56,189,248,0.16); color: var(--accent); }
        .toolbar { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
        input, select, button, textarea {
          font-family: inherit;
          border-radius: 8px;
          border: 1px solid var(--border);
          background: var(--panel2);
          color: var(--text);
          padding: 7px 11px;
          font-size: 13px;
        }
        button { cursor: pointer; font-weight: 600; }
        button.primary { background: linear-gradient(135deg, var(--accent), var(--accent2)); color: #0b1120; border: none; }
        button.danger { color: var(--danger); border-color: rgba(248,113,113,0.35); }
        button:hover { opacity: 0.92; }
        main {
          flex: 1;
          display: grid;
          grid-template-columns: 260px 220px 1fr;
          min-height: 0;
        }
        @media (max-width: 900px) {
          main { grid-template-columns: 1fr; overflow: auto; }
        }
        .col {
          border-right: 1px solid var(--border);
          display: flex;
          flex-direction: column;
          min-height: 0;
        }
        .col-head {
          padding: 10px 12px;
          border-bottom: 1px solid var(--border);
          display: flex;
          align-items: center;
          justify-content: space-between;
          font-size: 12px;
          font-weight: 700;
          color: var(--muted);
          text-transform: uppercase;
        }
        .scroll { flex: 1; overflow-y: auto; padding: 8px; }
        .item {
          padding: 9px 10px;
          border-radius: 10px;
          cursor: pointer;
          margin-bottom: 6px;
          border: 1px solid transparent;
        }
        .item:hover { background: rgba(255,255,255,0.04); }
        .item.active { background: rgba(56,189,248,0.14); border-color: rgba(56,189,248,0.4); }
        .item-title { font-weight: 600; font-size: 14px; display: flex; justify-content: space-between; gap: 6px; }
        .item-sub { font-size: 11px; color: var(--muted); margin-top: 3px; }
        .dropzone {
          margin: 8px;
          padding: 12px;
          border: 1.5px dashed rgba(56,189,248,0.45);
          border-radius: 10px;
          text-align: center;
          font-size: 12px;
          color: var(--muted);
          cursor: pointer;
        }
        .dropzone.drag { background: rgba(56,189,248,0.12); color: var(--text); }
        .editor-wrap { display: flex; flex-direction: column; min-height: 0; }
        .editor-bar {
          padding: 8px 12px;
          border-bottom: 1px solid var(--border);
          display: flex;
          align-items: center;
          justify-content: space-between;
          gap: 8px;
          flex-wrap: wrap;
        }
        #editor {
          flex: 1;
          width: 100%;
          border: none;
          border-radius: 0;
          resize: none;
          background: #090e1a;
          color: #e2e8f0;
          padding: 14px;
          font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
          font-size: 13px;
          line-height: 1.55;
          outline: none;
        }
        .console-panel {
          height: 150px;
          border-top: 1px solid var(--border);
          background: #070b14;
          display: flex;
          flex-direction: column;
        }
        .console-body {
          flex: 1;
          overflow-y: auto;
          padding: 6px 12px;
          font-family: ui-monospace, Menlo, monospace;
          font-size: 12px;
        }
        .log-error { color: #f87171; }
        .log-warn { color: #fbbf24; }
        .log-log, .log-info { color: #cbd5e1; }
        .toast {
          position: fixed;
          right: 16px;
          bottom: 16px;
          background: #1e293b;
          border: 1px solid var(--accent);
          padding: 10px 14px;
          border-radius: 10px;
          font-size: 13px;
          display: none;
        }
      </style>
    </head>
    <body>
      <header>
        <div class="brand">
          <span>HTMLHub 局域网工作台</span>
          <span class="badge" id="deviceBadge">连接中...</span>
        </div>
        <div class="toolbar">
          <input id="tokenInput" type="password" placeholder="输入 iPhone Token" style="width:170px" />
          <button onclick="saveToken()">连接</button>
          <button onclick="openAgentGuide()">Agent API 指南</button>
          <button class="primary" onclick="createNewProject()">+ 新建项目</button>
        </div>
      </header>
      <main>
        <section class="col">
          <div class="col-head">
            <span>HTML 项目</span>
            <button onclick="loadProjects()" style="padding:3px 8px;font-size:11px">刷新</button>
          </div>
          <div class="dropzone" id="dropzone" onclick="document.getElementById('fileUpload').click()">
            拖拽或点击上传 .html / .zip
            <input id="fileUpload" type="file" accept=".html,.htm,.zip" style="display:none" onchange="uploadSelectedFile(this.files[0])" />
          </div>
          <div class="scroll" id="projectList"></div>
        </section>

        <section class="col">
          <div class="col-head">
            <span>项目文件</span>
            <button onclick="createNewFile()" style="padding:3px 8px;font-size:11px">+ 文件</button>
          </div>
          <div class="scroll" id="fileList"></div>
        </section>

        <section class="editor-wrap">
          <div class="editor-bar">
            <span id="currentPath" style="font-size:13px;color:var(--muted)">选择一个项目与文件开始在线编辑</span>
            <div class="toolbar">
              <button onclick="openOnPhone()">在手机上打开</button>
              <button onclick="previewInBrowser()">桌面实时预览</button>
              <button onclick="exportZip()">导出 ZIP</button>
              <button class="primary" onclick="saveCurrentFile()">保存并热重载 (Ctrl+S)</button>
            </div>
          </div>
          <textarea id="editor" spellcheck="false" placeholder="在此在线修改 HTML / CSS / JS 代码..."></textarea>
          <div class="console-panel">
            <div class="col-head">
              <span>iPhone WebView 实时控制台</span>
              <div>
                <button onclick="loadConsole()" style="padding:2px 8px;font-size:11px">刷新日志</button>
                <button onclick="clearConsole()" style="padding:2px 8px;font-size:11px">清空</button>
              </div>
            </div>
            <div class="console-body" id="consoleBody"></div>
          </div>
        </section>
      </main>
      <div class="toast" id="toast"></div>

      <script>
        let token = localStorage.getItem('htmlhub_token') || '';
        document.getElementById('tokenInput').value = token;
        let projects = [];
        let activeProjectId = null;
        let activeFilePath = null;

        function toast(msg) {
          const el = document.getElementById('toast');
          el.textContent = msg;
          el.style.display = 'block';
          clearTimeout(window.__t);
          window.__t = setTimeout(() => el.style.display = 'none', 2600);
        }

        function authHeaders(extra = {}) {
          const h = { ...extra };
          if (token) h['Authorization'] = 'Bearer ' + token;
          return h;
        }

        async function api(path, opts = {}) {
          const res = await fetch(path, { ...opts, headers: authHeaders(opts.headers || {}) });
          if (res.status === 401) {
            toast('Token 无效或未填写，请在右上角输入 iPhone 上的 Token');
            throw new Error('Unauthorized');
          }
          return res;
        }

        function saveToken() {
          token = document.getElementById('tokenInput').value.trim();
          localStorage.setItem('htmlhub_token', token);
          init();
        }

        async function init() {
          try {
            const infoRes = await api('/api/v1/info');
            const info = await infoRes.json();
            document.getElementById('deviceBadge').textContent = info.deviceName + ' · ' + info.projectCount + ' 个项目';
            await loadProjects();
            await loadConsole();
          } catch (e) {
            document.getElementById('deviceBadge').textContent = '需要鉴权 Token';
          }
        }

        async function loadProjects() {
          const res = await api('/api/v1/projects');
          const data = await res.json();
          projects = data.projects || [];
          const box = document.getElementById('projectList');
          box.innerHTML = projects.map(p => `
            <div class="item ${p.id === activeProjectId ? 'active' : ''}" onclick="selectProject('${p.id}')">
              <div class="item-title">
                <span>${esc(p.name)}</span>
                <span class="badge">${p.mode === 'reader' ? '阅读' : '软件'}</span>
              </div>
              <div class="item-sub">${p.id} · ${p.fileCount} 文件</div>
            </div>
          `).join('');
          if (!activeProjectId && projects.length > 0) {
            selectProject(projects[0].id);
          }
        }

        async function selectProject(id) {
          activeProjectId = id;
          activeFilePath = null;
          loadProjectsUIOnly();
          const res = await api('/api/v1/projects/' + encodeURIComponent(id));
          const data = await res.json();
          const files = data.files || [];
          const box = document.getElementById('fileList');
          box.innerHTML = files.map(f => `
            <div class="item ${f.relativePath === activeFilePath ? 'active' : ''}" onclick="openFile('${escAttr(f.relativePath)}')">
              <div class="item-title"><span>${esc(f.relativePath)}</span></div>
              <div class="item-sub">${f.size} B</div>
            </div>
          `).join('');
          const entry = data.project.entryFile || (files[0] && files[0].relativePath);
          if (entry) openFile(entry);
        }

        function loadProjectsUIOnly() {
          document.querySelectorAll('#projectList .item').forEach(el => {
            el.classList.toggle('active', el.getAttribute('onclick').includes("'" + activeProjectId + "'"));
          });
        }

        async function openFile(path) {
          if (!activeProjectId) return;
          activeFilePath = path;
          document.getElementById('currentPath').textContent = activeProjectId + ' / ' + path;
          const res = await api('/api/v1/projects/' + encodeURIComponent(activeProjectId) + '/files/' + encodePath(path));
          document.getElementById('editor').value = await res.text();
        }

        async function saveCurrentFile() {
          if (!activeProjectId || !activeFilePath) return toast('请先选择文件');
          const content = document.getElementById('editor').value;
          const res = await api('/api/v1/projects/' + encodeURIComponent(activeProjectId) + '/files/' + encodePath(activeFilePath), {
            method: 'PUT',
            body: content
          });
          if (res.ok) {
            toast('已保存并触发 iPhone 实时热重载');
            loadProjects();
          } else {
            const err = await res.json();
            toast('保存失败: ' + (err.error || res.status));
          }
        }

        async function createNewProject() {
          const name = prompt('输入新项目名称:', '我的 HTML 应用');
          if (!name) return;
          const mode = confirm('点击“确定”创建 HTML 软件模式，点击“取消”创建 HTML 阅读模式') ? 'app' : 'reader';
          const res = await api('/api/v1/projects', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ name, mode })
          });
          const data = await res.json();
          if (data.project) {
            await loadProjects();
            selectProject(data.project.id);
            toast('项目已创建');
          }
        }

        async function createNewFile() {
          if (!activeProjectId) return toast('请先选择项目');
          const path = prompt('输入相对文件路径 (例如 style.css 或 js/app.js):');
          if (!path) return;
          await api('/api/v1/projects/' + encodeURIComponent(activeProjectId) + '/files/' + encodePath(path), {
            method: 'PUT',
            body: ''
          });
          await selectProject(activeProjectId);
          openFile(path);
        }

        async function uploadSelectedFile(file) {
          if (!file) return;
          const fd = new FormData();
          fd.append('file', file);
          const res = await api('/api/v1/projects', { method: 'POST', body: fd });
          const data = await res.json();
          if (res.ok && data.project) {
            toast('上传成功: ' + data.project.name);
            await loadProjects();
            selectProject(data.project.id);
          } else {
            toast('上传失败: ' + (data.error || res.status));
          }
        }

        async function openOnPhone() {
          if (!activeProjectId) return;
          await api('/api/v1/projects/' + encodeURIComponent(activeProjectId) + '/open', { method: 'POST' });
          toast('已通知 iPhone 打开此项目');
        }

        function previewInBrowser() {
          if (!activeProjectId) return;
          window.open('/apps/' + encodeURIComponent(activeProjectId) + '/?live=1', '_blank');
        }

        function exportZip() {
          if (!activeProjectId) return;
          const url = '/api/v1/projects/' + encodeURIComponent(activeProjectId) + '/export-zip' + (token ? '?token=' + encodeURIComponent(token) : '');
          window.open(url, '_blank');
        }

        async function loadConsole() {
          try {
            const res = await api('/api/v1/runtime/console?limit=80');
            const data = await res.json();
            const logs = data.logs || [];
            document.getElementById('consoleBody').innerHTML = logs.map(l =>
              `<div class="log-${esc(l.level)}">[${l.level.toUpperCase()}] ${esc(l.message)}</div>`
            ).join('') || '<div style="color:#64748b">暂无控制台日志</div>';
          } catch (_) {}
        }

        async function clearConsole() {
          await api('/api/v1/runtime/console', { method: 'DELETE' });
          loadConsole();
        }

        async function openAgentGuide() {
          const url = '/api/v1/agent-guide' + (token ? '?token=' + encodeURIComponent(token) : '');
          window.open(url, '_blank');
        }

        function encodePath(p) { return p.split('/').map(encodeURIComponent).join('/'); }
        function esc(s) { return String(s || '').replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;'); }
        function escAttr(s) { return String(s || '').replace(/'/g, "\\\\'"); }

        document.addEventListener('keydown', e => {
          if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 's') {
            e.preventDefault();
            saveCurrentFile();
          }
        });

        const dz = document.getElementById('dropzone');
        dz.addEventListener('dragover', e => { e.preventDefault(); dz.classList.add('drag'); });
        dz.addEventListener('dragleave', () => dz.classList.remove('drag'));
        dz.addEventListener('drop', e => {
          e.preventDefault();
          dz.classList.remove('drag');
          if (e.dataTransfer.files && e.dataTransfer.files[0]) uploadSelectedFile(e.dataTransfer.files[0]);
        });

        init();
        setInterval(loadConsole, 5000);
      </script>
    </body>
    </html>
    """
}
