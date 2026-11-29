'use strict';
// Read-only reference checkout. Only loopback synthetic HTTP is reachable.
const fs = require('node:fs'), path = require('node:path'), cp = require('node:child_process');
const root = path.resolve(__dirname, '..');
const desktopTools = path.resolve(root, '../codex-mobile-bridge');
const desktop = path.resolve(process.env.BRIDGE_DESKTOP_ROOT || desktopTools);
const fixturePath = 'test/fixtures/mobile_parity.json';
const fixture = JSON.parse(fs.readFileSync(path.join(root, fixturePath)));
const baseline = JSON.parse(fs.readFileSync(path.join(root, 'toolchains.json')));
const head = cp.execFileSync('git', ['-C', desktop, 'rev-parse', 'HEAD'], {encoding:'utf8'}).trim();
if (head !== fixture.commit || head !== baseline.gateway_commit) throw Error(`Reference commit mismatch: ${head}; expected ${baseline.gateway_commit}. Set BRIDGE_DESKTOP_ROOT to the pinned checkout.`);
process.env.PLAYWRIGHT_BROWSERS_PATH ||= path.join(desktopTools, '.local/tools/playwright');
const {webkit} = require(path.join(process.env.BRIDGE_PLAYWRIGHT_ROOT || desktopTools, 'node_modules/playwright'));
const {PNG} = require(path.join(desktopTools,'node_modules/pngjs'));
const port = 18381, origin = `http://127.0.0.1:${port}`;
const output = path.join(root, '.tmp/mobile-reference-' + head.slice(0,8));
fs.mkdirSync(output, {recursive:true});
const offlineAssets=path.join(root,'.tmp/reference-offline-assets-'+head.slice(0,8));
cp.execFileSync(process.env.PYTHON || 'python3',['-B','scripts/build-offline-shell.py',offlineAssets],{cwd:desktop});
const offlineManifest=JSON.parse(fs.readFileSync(path.join(offlineAssets,'manifest.json')));

const server = cp.spawn(process.env.PYTHON || 'python3', ['-B', 'tests/browser/bootstrap-fixture.py', '--port', String(port)], {cwd:desktop, stdio:['ignore','pipe','pipe']});
let browser;
(async () => {
  for(let n=0;n<100;n++) {try{if((await fetch(origin+'/__fixture_health')).ok)break;}catch{} await new Promise(r=>setTimeout(r,100));}
  browser = await webkit.launch({headless:true});
  const evidence = {commit:head, release:fixture.release, host:'BridgeMobile iOS synthetic WebKit', interaction:'trusted touch taps', typography:'shared appearance font sizes; actual OS Dynamic Type checked in WKWebView separately', fixture:fixturePath, cases:[]};
  const cases = process.env.PARITY_QUICK ? [[390,844,'zh','light',1]] : [[320,740,'zh','light',1],[390,844,'zh','light',1],[390,844,'en','dark',1],[844,390,'zh','light',1],[1024,768,'en','light',1],[390,844,'zh','dark',1.5]];
  for(const [width,height,locale,theme,scale] of cases) {
    const context=await browser.newContext({viewport:{width,height},deviceScaleFactor:1,isMobile:true,hasTouch:true,userAgent:'Mozilla/5.0 (iPhone) AppleWebKit/605.1.15 BridgeMobile/1.0-iOS',locale:locale==='zh'?'zh-CN':'en-US',colorScheme:theme});
    const page=await context.newPage(), calls=[], errors=[], missing=[], geometry={};
    let showQuota=false, coldOffline=false;
    let activeCatalog=fixture.catalog;
    let queueState=null, notificationState=null, preparingTransfer=false, terminalEvidence;
    let bridgeOrganization=false,deletionRetry=false,cliNetworkMode=false;
    let currentTimeline=fixture.timeline;
    const styleNonce=require('node:crypto').randomBytes(24).toString('base64url');
    let syncState='default';
    page.setDefaultTimeout(8000);
    page.on('pageerror', e=>errors.push(e.message));
    await page.addInitScript(({locale,theme,scale})=>{localStorage.setItem('bridge-language',locale);localStorage.setItem('bridge-appearance',JSON.stringify({theme,fontSize:Math.round(16*scale),codeSize:Math.round(13*scale)}));window.prompt=()=>null;},{locale,theme,scale});
    await page.routeWebSocket('**/*', socket => socket.close());
    await context.route('**/*', async route=>{
      const request=route.request(), url=new URL(request.url()), p=url.pathname;
      if(url.origin!==origin&&!(coldOffline&&url.origin===`http://localhost:${port}`))return route.abort();
      if(coldOffline&&offlineManifest[p]){
        const file=path.join(offlineAssets,offlineManifest[p]),ext=path.extname(file);
        return route.fulfill({path:file,contentType:({'.html':'text/html; charset=utf-8','.js':'text/javascript; charset=utf-8','.css':'text/css; charset=utf-8','.svg':'image/svg+xml','.png':'image/png','.woff2':'font/woff2'})[ext]||'application/octet-stream'});
      }
      if(p==='/'||p==='/index.html') {
        // Match Handler.static_output: xterm's runtime styles require the same
        // nonce in the response policy and document, which bootstrap tests omit.
        const response=await route.fetch();
        const headers=response.headers();
        headers['content-security-policy']=(headers['content-security-policy']||"default-src 'self'; style-src 'self'").replace("style-src 'self'","style-src 'self' 'nonce-"+styleNonce+"'");
        return route.fulfill({response,headers,body:(await response.text()).replace('<head>','<head><meta name="bridge-style-nonce" content="'+styleNonce+'">')});
      }
      if(!p.startsWith('/api/'))return route.continue();
      calls.push({method:request.method(),path:p,query:url.search,body:request.postData()});
      let value;
      if(p==='/api/auth')value={...fixture.auth,uiLanguage:locale};
      else if(p==='/api/clients')value=fixture.clients;
      else if(p==='/api/sessions'||p.endsWith('/list'))value=fixture.list;
      else if(p.endsWith('/timeline'))value=currentTimeline;
      else if(p.endsWith('/sync')){
        const current=fixture.sync[syncState], mode=url.searchParams.get('mode')||'recent';
        if(mode==='watch'){
          await new Promise(r=>setTimeout(r,100));
          const version=fixture.sync[syncState].recent.sourceVersion+(cliNetworkMode?'-cli':'');
          value={version,notModified:url.searchParams.get('ifVersion')===version,waitSupported:false};
        }else if(mode==='process'){
          const cursor=url.searchParams.has('before')?'before:'+url.searchParams.get('before'):url.searchParams.get('after')==='latest'?'latest':url.searchParams.has('after')?'after:'+url.searchParams.get('after'):'';
          value=current.processes[url.searchParams.get('key')]?.[cursor];
        }else value=cliNetworkMode?{...current.recent,sourceVersion:current.recent.sourceVersion+'-cli',meta:{...current.recent.meta,access:{...current.recent.meta.access,source:'cli'}}}:current.recent;
        if(!value){missing.push(p+url.search);return route.fulfill({status:404,json:{error:'Missing sync fixture'}});}
      }
      else if(p.endsWith('/changes')){
        const changed=Number(url.searchParams.get('after'))<currentTimeline.sequence;
        value={...currentTimeline,rows:changed?currentTimeline.rows:[],reset:changed};
      }
      else if(p==='/api/history-transfer/catalog')value=fixture.historyCatalog;
      else if(p==='/api/history-transfer/manifest')value=preparingTransfer&&url.searchParams.get('id')==='fixture-preparing'
        ? {id:'fixture-preparing',status:'preparing',sessionCount:2,summary:{processed:1,currentTitle:'检查连接流程'}}
        : fixture.historyPrepared;
      else if(p==='/api/session-transfers')value=fixture.historyUsage;
      else if(p==='/api/projects')value=fixture.projects;
      else if(p.endsWith('/catalog'))value=activeCatalog;
      else if(p==='/api/file-transfer')value={transfers:[]};
      else if(p.endsWith('/models'))value=activeCatalog;
      else if(p.endsWith('/skills'))value={skills:fixture.catalog.skills,total:fixture.catalog.skills.length};
      else if(p.endsWith('/message-management')) {
        if(queueState==='read-error')return route.fulfill({status:400,json:{error:'消息队列已变化，请刷新后重试'}});
        value=queueState?fixture.queueStates[queueState]:fixture.queue;
      }
      else if(p.endsWith('/terminal')){
        const body=request.postDataJSON?.();
        if(body?.action==='complete')value=fixture.terminalCompletion;
        else if(body?.action==='close')value={status:'closed'};
        else if(body?.action==='resize')value={status:'resized'};
        else if(body?.action==='open'){await new Promise(r=>setTimeout(r,80));value={...fixture.terminalState,id:body.id};}
        else if(url.searchParams.has('id')){await new Promise(r=>setTimeout(r,100));value={...fixture.terminalState,id:url.searchParams.get('id'),output:''};}
        else value=fixture.terminalInfo;
      }
      else if(p.endsWith('/side-chat'))value=fixture.sideChats;
      else if(p.endsWith('/subagents'))value=url.searchParams.has('id')?fixture.subagentDetail:fixture.subagents;
      else if(p.endsWith('/workspace/download')) {
        const entry=fixture.previewFiles[(url.searchParams.get('path')||'').split('/').pop()];
        if(url.searchParams.get('info')==='1')value=entry;
        else {
          const bytes=Buffer.from(entry.data,'base64');
          const range=request.headers()['range']?.match(/bytes=(\d+)-(\d+)/);
          const start=range?Number(range[1]):0,end=range?Math.min(Number(range[2]),bytes.length-1):bytes.length-1;
          return route.fulfill({status:range?206:200,body:bytes.subarray(start,end+1),contentType:'application/pdf',headers:{'Accept-Ranges':'bytes','Content-Length':String(end-start+1),...(range?{'Content-Range':`bytes ${start}-${end}/${bytes.length}`}:{})}});
        }
      }
      else if(p.endsWith('/workspace/preview'))value=fixture.previewFiles?.[(url.searchParams.get('path')||'').split('/').pop()]||fixture.filePreview;
      else if(p.endsWith('/workspace/git-history'))value=fixture.gitHistory;
      else if(p.endsWith('/workspace/git-status')){
        const section=url.searchParams.get('section')||'all',offset=Number(url.searchParams.get('offset')||0);
        const rows=fixture.gitStatus.entries.filter(row=>section!=='staged'||!row.conflict&&!row.untracked&&row.index!=='.');
        value={...fixture.gitStatus,section,offset,total:rows.length,entries:rows.slice(offset,offset+200),nextOffset:rows.length>offset+200?offset+200:null};
      }
      else if(p.endsWith('/workspace/git-branches'))value=fixture.gitBranches;
      else if(p.endsWith('/workspace/git-commit'))value=fixture.gitCommit;
      else if(p.endsWith('/workspace/git-history-diff'))value=fixture.gitHistoryDiff[url.searchParams.get('path')];
      else if(p.endsWith('/workspace')){
        const sort=url.searchParams.get('sort')||'name-asc', rows=fixture.files.entries;
        value={...fixture.files,sort,entries:sort==='size-desc'?[rows[0],rows[2],rows[1]]:rows};
        if((url.searchParams.get('path')||'').endsWith('/notes')){
          const entries=Object.values(fixture.previewFiles).map(preview=>({name:preview.name,path:'/synthetic/mobile-bridge/notes/'+preview.name,projectPath:preview.projectPath,kind:'file',size:preview.size}));
          value={...value,path:'/synthetic/mobile-bridge/notes',parentPath:'/synthetic/mobile-bridge',entries,total:entries.length};
        }
      }
      else if(p.endsWith('/organization'))value=bridgeOrganization?fixture.organizationBridge:fixture.organization;
      else if(p.endsWith('/delete'))value=deletionRetry?fixture.deletePreviewRetry:fixture.deletePreview;
      else if(p.endsWith('/cli-network'))value=request.postDataJSON()?.action==='forcePreview'?fixture.cliForcePreview:fixture.cliNetwork;
      else if(p.endsWith('/notifications')){if(notificationState==='read-error')return route.fulfill({status:400,json:{error:'请求失败'}});value={...fixture.notifications,available:notificationState!=='no-channel'};}
      else if(p==='/api/notifications/defaults')value={requests:false,completion:false};
      else if(p==='/api/accounts')value={accounts:[],activeIds:[],resetDynamicEnabled:false};
      else if(p==='/api/account')value=showQuota?fixture.quota:{visible:false};
      else if(p==='/api/mobile/events')value={enabled:true,events:[],scope:'fixture'};
      else if(p.includes('/activity'))value={sessions:[]};
      else {missing.push(p);return route.fulfill({status:404,json:{error:'Unsupported synthetic resource'}});}
      return route.fulfill({json:value});
    });
    const name=`${width}x${height}-${locale}-${theme}-${scale}`;
    await page.goto(origin+'/?case=success');
    await page.waitForFunction(()=>document.getElementById('bootstrap-status')?.hidden);
    await page.evaluate(fs.readFileSync(path.join(desktop,'mobile/shared/web/mobile-ui.js'),'utf8').replaceAll('__BRIDGE_CONNECTION_NAME__','Studio'));
    await page.evaluate(({locale,scale})=>{BridgeI18n.setLanguage(locale);BridgeI18n.apply();},{locale,scale});
    await page.locator('#sessions .session').first().waitFor();
    const capture = async state => {
      const imagePath=path.join(output,`${name}-${state}.png`);
      let painted=false;
      for(let attempt=0;attempt<30;attempt++) {
        const shot=await page.screenshot({path:imagePath,animations:'disabled'});
        if(!state.startsWith('pdf-preview')) { painted=true; break; }
        const point=await page.locator('.wb-pdf-sheet canvas').first().evaluate(canvas=>{
          const box=canvas.getBoundingClientRect();
          return {x:box.x+box.width*.8,y:box.y+box.height*.1};
        });
        const png=PNG.sync.read(shot),x=Math.floor(point.x*png.width/width),y=Math.floor(point.y*png.height/height);
        const offset=(y*png.width+x)*4,[r,g,b]=png.data.subarray(offset,offset+3);
        if(r<245&&g>r&&b>g&&b>248) { painted=true; break; }
        await page.waitForTimeout(50);
      }
      if(!painted)throw Error('PDF screenshot did not contain its rendered first page: '+state);
      geometry[state] = await page.evaluate(() => {
        const selectors = [
          '#appearance-font', '#appearance-code', '#appearance-density', '#appearance-reset', '#appearance-dialog .appearance-actions', '#appearance-theme', '#appearance-language', '#appearance-dialog .range-label',
          '#chat .wb-preview-content>img', '.wb-pdf-toolbar', '.wb-pdf-page', '.wb-pdf-zoom', '.wb-pdf-sheet', '#image-preview-dialog[open]', '.image-preview-toolbar', '.image-preview-controls', '#image-preview-status', '#chat .wb-preview-content .markdown-body', '#chat .markdown-body h1', '#chat .markdown-body p', '#chat .markdown-body li', '#chat .markdown-body a', '#chat .code-copy', '#chat .wb-preview-head', '#chat .wb-preview-title', '#chat .wb-preview-actions', '#chat .wb-source', '.wb-preview-fullscreen',
          '#chat .wb-terminal-head', '#chat .wb-terminal-screen', '#chat .wb-terminal-keys', '#chat .wb-terminal-input', '#chat .wb-terminal-footer', '#chat .wb-terminal-completions',
          '#messages .activity', '#messages .activity summary',
          '#chat .workbench-tabs', '#chat .wb-toolbar', '#chat .wb-filters', '#chat .wb-file-summary', '#chat .wb-file', '#chat .wb-float', '#chat .wb-float-bar', '#chat .wb-commit-info', '#chat .wb-history-file', '#chat .wb-git-diff-head', '#chat .wb-git-diff',
          '#chat .wb-git>.wb-status', '#chat .wb-git-actions', '#chat .wb-git-group h3', '#chat .wb-git-row', '#chat .wb-branch-card', '.wb-git-dialog[open]', '.wb-git-dialog[open] .picker-head', '.wb-git-dialog[open] textarea', '.wb-git-dialog[open] input',
          '.local-transfer-dialog[open]', '.local-transfer-tabs', '.local-transfer-count', '.local-transfer-sessions', '.local-transfer-actions', '.local-transfer-progress:not([hidden])', '.transfer-usage-scroll', '.download-head', '.download-name', '.download-state', '.download-metrics', '.download-note', '.download-actions',
          '#new-chat-dialog', '.toolbar-menu', '.toolbar-menu-tool', '.toolbar-menu-tool span', '.toolbar-menu-tool small', '.toolbar-menu-tool[data-menu-tool=sendMode] small', '#transfer-clear-dialog h4', '#transfer-clear-dialog label', '#transfer-clear-dialog [data-confirm]', '.toolbar-editor',
          '.toolbar-editor-canvas', '.toolbar-editor-toolbox', '.toolbar-editor-inspector',
          '#composer', '#messages', '.message.user', '.message.assistant', '.turn-completion',
          '.phone-header', '.session', '.client-dock', '.chat-head', '#back', '.timeline', '.message.user .text', '.message.user .message-text', '.message.user .message-actions', '.message.user .message-actions button', '.message.user .message-time', '.message.assistant .who',
          '.chat-head .client-icon', '#chat-details-button', '#status',
          '.session-menu[open]', '.message-management[open]', '.wb-new-tab[open]',
          'dialog.picker[open]', 'dialog.picker[open] ul', 'dialog.picker[open] p', '.quota-pool', '.quota-pool-heading', '.quota-details', '.quota-detail', '.quota-members', 'dialog.picker[open] .picker-head', 'dialog.picker[open] .picker-head .icon-button', '#appearance-dialog[open]', '#quota-button', '.quota-details-dialog[open]',
          '#new-chat-type', '#new-chat-project', '#new-chat-title', '.project-picker-workspace', '.project-picker-actions', '.project-picker-title>span', '.project-picker-environment label>span', '.message-management-content', '.message-management section', '.message-management h3', '.message-management h2', '.message-management .picker-head', '.message-management-status', '.message-management-row', '.message-management-copy', '.message-management-actions', '.message-management .muted',
          '#model-dialog[open]', '#model-options', '#effort-options', '#model-save',
          '#skills-dialog[open]', '#skill-search', '#skill-list', 'dialog.picker[open]:has(.permission-option)',
          '#approvals .approval', '#approvals .approval h3', '#approvals .approval p', '#approvals .approval label', '#approvals .approval select', '#approvals .approval input', '#approvals .approval .actions', '.plan-approval h3', '.plan-approval summary', '.plan-approval label', '.plan-approval textarea', '.plan-approval .primary', '.chat-turn-completion', '.chat-turn-outcome',
          'dialog.picker[open][aria-label="上下文使用量"]', 'dialog.picker[open][aria-label="Context usage"]',
        ];
        return Object.fromEntries(selectors.map(selector => {
          const element = document.querySelector(selector);
          if (!element) return [selector, null];
          const {x, y, width, height} = element.getBoundingClientRect();
          const {padding, fontSize, fontFamily, fontWeight, lineHeight, margin, color} = getComputedStyle(element);
          return [selector, {x, y, width, height, padding, fontSize, fontFamily, fontWeight, lineHeight, margin, color, text:width>0?element.innerText?.trim().slice(0,400):undefined}];
        }));
      });
      if(state.startsWith('message-management')) geometry[state].queueFields=await page.evaluate(()=>[...document.querySelectorAll('.message-management section h3,.message-management-text,.message-management small,.message-management .muted,.message-management section button')].map(e=>({text:e.textContent,rect:e.getBoundingClientRect().toJSON(),margin:getComputedStyle(e).margin,lineHeight:getComputedStyle(e).lineHeight})));
      if(state.startsWith('notifications-')) geometry[state].notificationFields=await page.evaluate(()=>[...document.querySelectorAll('#notify-dialog label,#notify-dialog select,#notify-dialog p,#notify-save')].map(e=>({text:e.textContent,rect:e.getBoundingClientRect().toJSON(),fontSize:getComputedStyle(e).fontSize,lineHeight:getComputedStyle(e).lineHeight,margin:getComputedStyle(e).margin,padding:getComputedStyle(e).padding})));
      if(state==='chat') geometry[state].composerPlaceholder=await page.evaluate(()=>{const node=document.querySelector('#message');const style=getComputedStyle(node,'::placeholder');return {color:style.color,fontSize:style.fontSize,fontWeight:style.fontWeight,opacity:style.opacity,lineHeight:style.lineHeight};});
      if(state==='chat') geometry[state].messageRows=await page.evaluate(()=>[...document.querySelectorAll('#messages .message')].map(m=>({role:m.className,html:m.innerHTML.slice(0,1000),children:[...m.children].map(e=>({tag:e.tagName,cls:e.className,text:e.innerText,rect:e.getBoundingClientRect().toJSON(),font:getComputedStyle(e).fontSize,lineHeight:getComputedStyle(e).lineHeight}))})));
    };
    await capture('list');
    const swipe = async (phase, dx) => page.evaluate(({phase, dx}) => {
      const target = document.getElementById('sessions'), box = target.getBoundingClientRect();
      const touch = {identifier:71, target, clientX:box.x + box.width / 2 + dx, clientY:box.y + 60};
      const touches = phase === 'end' ? [] : [touch];
      const event = new Event('touch' + phase, {bubbles:true,cancelable:true});
      Object.defineProperties(event, {touches:{value:touches},targetTouches:{value:touches},changedTouches:{value:[touch]}});
      target.dispatchEvent(event);
    }, {phase, dx});
    await swipe('start', 0);
    await swipe('move', -45);
    await page.locator('.client-swipe-preview').waitFor();
    await capture('list-swipe');
    await swipe('end', -45);
    await page.locator('.client-swipe-preview').waitFor({state:'detached'});
    // The reference suppresses synthetic clicks for 400ms after a list swipe.
    await page.waitForTimeout(420);
    await page.locator('#new-chat').tap();
    await page.locator('#new-chat-dialog[open] #new-chat-project option').first().waitFor({state:'attached'});
    await capture('new-chat');
    await page.locator('#new-chat-dialog [data-close]').first().tap();
    await page.locator('#sessions .session').first().tap();
    await page.locator('#messages .message.assistant').last().waitFor();
    if(await page.locator('#status').innerText()==='连接中')throw Error('Snapshot did not connect');
    await capture('chat');
    const contextUsage=page.getByRole('dialog',{name:locale==='zh'?'上下文使用量':'Context usage',exact:true});
    await page.locator('#composer .context-usage:visible').tap();
    await contextUsage.getByText(locale==='zh'?'使用占比 · 24.0%':'Context used · 24.0%',{exact:true}).waitFor();
    await capture('context-usage');
    await contextUsage.locator('.picker-head button').tap();
    await page.locator('#model-button').tap();
    await page.locator('#model-dialog[open] .model-choice-name').getByText('GPT-6.2 Sol',{exact:true}).waitFor();
    await capture('model-settings');
    await page.locator('#model-dialog [data-close="model-dialog"]').tap();
    activeCatalog=fixture.catalogFast;
    await page.locator('#model-button').tap();
    await page.locator('#model-refresh').tap();
    await page.locator('#fast-mode-control:visible').waitFor();
    await capture('model-fast');
    await page.locator('#model-dialog [data-close="model-dialog"]').tap();
    activeCatalog=fixture.catalog;
    await page.locator('#permissions-button').tap();
    const permissions=page.locator('dialog.picker[open]:has(.permission-option)');
    await permissions.locator('.permission-option[aria-pressed=true]').waitFor();
    await capture('permissions');
    await permissions.locator('.picker-head .icon-button').tap();
    await page.locator('#composer .toolbar-more').tap();
    await page.locator('.toolbar-menu[open] [data-menu-tool="skills"]').tap();
    await page.locator('#skills-dialog[open] .skill-option').first().waitFor();
    await capture('skills');
    await page.locator('#skills-dialog .picker-head [data-close]').tap();
    await page.locator('#chat-details-button').tap();
    await page.locator('.session-menu[open]').waitFor();
    await capture('session-menu');
    for(const [name,zh,en] of [
      ['rename','修改聊天名称','Rename chat'],['project','项目','Projects'],
      ['section','分区','Section'],['details','会话详情','Chat details'],
      ['archive','停止任务并归档…','Stop and archive…'],['delete','永久删除…','Delete permanently…'],
    ]) {
      const menu=page.locator('.session-menu[open]');
      await menu.getByRole('button',{name:locale==='zh'?zh:en,exact:true}).tap();
      if(name==='project'||name==='section')await menu.locator('.sm-row').filter({hasText:locale==='zh'?(name==='project'?'移出项目':'移出分区'):(name==='project'?'Remove from project':'Remove from section')}).waitFor();
      if(name==='delete')await menu.getByRole('button',{name:locale==='zh'?'确认永久删除':'Delete permanently',exact:true}).waitFor();
      await capture('session-menu-'+name);
      await menu.getByRole('button',{name:locale==='zh'?'返回会话菜单':'Back to chat menu',exact:true}).tap();
    }

    for(const [name,zh,en] of [['project','项目','Projects'],['section','分区','Section'],['delete','永久删除…','Delete permanently…']]) {
      bridgeOrganization=name!=='delete';deletionRetry=name==='delete';
      const menu=page.locator('.session-menu[open]');
      await menu.getByRole('button',{name:locale==='zh'?zh:en,exact:true}).tap();
      if(name==='delete')await menu.locator('input[type=checkbox]').waitFor();
      else await menu.locator('.sm-form button[type=submit]').waitFor();
      await capture('session-menu-'+name+(name==='delete'?'-retry':'-bridge'));
      await menu.getByRole('button',{name:locale==='zh'?'返回会话菜单':'Back to chat menu',exact:true}).tap();
    }
    bridgeOrganization=false;deletionRetry=false;

    for(const state of ['available','no-channel','read-error']) {
      notificationState=state;
      await page.locator('.session-menu[open]').getByRole('button',{name:locale==='zh'?'聊天通知设置':'Chat notification settings',exact:true}).tap();
      const notify=page.locator('#notify-dialog[open]');await notify.waitFor();
      if(state==='read-error')await notify.locator('#notify-error').filter({hasText:/请求失败|Request failed/}).waitFor();
      else await page.waitForFunction(()=>!document.querySelector('#notify-save').disabled);
      await capture('notifications-'+state);
      await notify.locator('[data-close]').tap();
      await page.locator('#chat-details-button').tap();
    }
    notificationState=null;

    await page.locator('.session-menu').getByRole('button',{name:locale==='zh'?'发送管理':'Send management',exact:true}).tap();
    await page.locator('.message-management[open]').waitFor();
    await page.waitForFunction(()=>document.querySelector('.message-management h3'));
    await capture('message-management');
    await page.locator('.message-management').getByRole('button',{name:locale==='zh'?'关闭':'Close',exact:true}).tap();
    for(const state of ['populated','native-error','read-error']) {
      queueState=state;
      await page.locator('#chat-details-button').tap();
      await page.locator('.session-menu').getByRole('button',{name:locale==='zh'?'发送管理':'Send management',exact:true}).tap();
      const manager=page.locator('.message-management[open]');
      await manager.waitFor();
      // Reopening preserves scroll; its asynchronous reset can invalidate the initial read.
      await manager.locator('.message-management-content').evaluate(element=>element.scrollTop=0);
      await page.waitForTimeout(60);
      await manager.getByRole('button',{name:locale==='zh'?'刷新':'Refresh',exact:true}).tap();
      if(state==='read-error')await manager.locator('.message-management-status').filter({hasText:/消息队列已变化|The queue changed/}).waitFor();
      else await manager.locator('h3').first().waitFor();
      await capture('message-management-'+state);
      if(state==='populated') {
        await manager.getByRole('button',{name:locale==='zh'?'编辑':'Edit',exact:true}).first().tap();
        await manager.locator('textarea').fill('Fixture edited follow-up.');
        await manager.locator('textarea').scrollIntoViewIfNeeded();
        await capture('message-management-editor');
        await manager.getByRole('button',{name:locale==='zh'?'放弃编辑':'Discard edit',exact:true}).tap();
      }
      await manager.getByRole('button',{name:locale==='zh'?'关闭':'Close',exact:true}).tap();
    }
    queueState=null;

    cliNetworkMode=true;
    await page.waitForResponse(response=>response.url().includes('/sync?')&&new URL(response.url()).searchParams.get('mode')==='recent');
    await page.locator('#chat-details-button').tap();
    const cliMenu=page.locator('.session-menu[open]');
    await cliMenu.getByRole('button',{name:locale==='zh'?'检查 CLI 网络':'Check CLI network',exact:true}).tap();
    const recoverLabel=locale==='zh'?'等待任务结束后恢复…':'Recover after tasks finish…';
    await cliMenu.getByRole('button',{name:recoverLabel,exact:true}).waitFor();
    await capture('cli-network');
    await cliMenu.getByRole('button',{name:recoverLabel,exact:true}).tap();
    await capture('cli-network-recover-confirm');
    await cliMenu.getByRole('button',{name:locale==='zh'?'返回检查结果':'Back to results',exact:true}).tap();
    await cliMenu.getByRole('button',{name:locale==='zh'?'检查强制恢复范围…':'Review force recovery scope…',exact:true}).tap();
    await cliMenu.getByText('Synthetic CLI configuration',{exact:true}).waitFor();
    await capture('cli-network-force-confirm');
    await cliMenu.getByRole('button',{name:locale==='zh'?'返回检查结果':'Back to results',exact:true}).tap();
    await cliMenu.locator('[data-cli-network-close]').tap();
    cliNetworkMode=false;
    await page.waitForResponse(response=>response.url().includes('/sync?')&&new URL(response.url()).searchParams.get('mode')==='recent');
    await page.locator('#chat .wb-add').tap();
    await page.locator('.wb-new-tab[open]').waitFor();
    await capture('new-tab');
    await page.locator('.wb-new-tab .wb-tab-choices button').first().tap();
    await page.locator('#chat .wb-file-list .wb-file').first().waitFor();
    await page.locator('#chat .wb-file-sort').selectOption('size-desc');
    await page.waitForFunction(()=>Array.from(document.querySelectorAll('#chat .wb-file-name')).some((e,i,a)=>e.textContent==='sample.txt'&&a[i+1]?.textContent==='hello.txt'));
    await capture('files-sorted');
    await page.locator('#chat .wb-file').filter({hasText:'hello.txt'}).tap();
    await page.locator('#chat .wb-source-line').first().waitFor();
    await capture('file-preview');
    await page.locator('#chat .wb-preview-expand').tap();
    await page.locator('.wb-preview-fullscreen').waitFor();
    await capture('file-preview-full');
    await page.locator('.wb-preview-fullscreen .wb-preview-expand').tap();
    await page.locator('#chat .wb-tab[data-tab="file:/synthetic/mobile-bridge/hello.txt"] button').last().tap();
    await page.locator('#chat .wb-file').filter({hasText:'notes'}).tap();
    for(const [name,states] of [['readme.md',['markdown-reading','markdown-source']],['sample.py',['source-syntax','source-wrapped']]]){
      await page.locator('#chat .wb-file').filter({hasText:name}).tap();
      await page.locator('#chat .wb-preview-title').waitFor();
      await capture(states[0]);
      await page.locator(name==='readme.md'?'#chat .wb-preview-mode':'#chat .wb-source-wrap').filter({hasText:name==='readme.md'?(locale==='zh'?'源代码':'Source code'):(locale==='zh'?'自动换行':'Wrap lines')}).tap();
      await capture(states[1]);
      await page.locator(`#chat .wb-tab[data-tab="file:/synthetic/mobile-bridge/notes/${name}"] button`).last().tap();
    }
    await page.locator('#chat .wb-file').filter({hasText:'sample.png'}).locator('.wb-file-name').tap();
    await page.locator('#chat .wb-preview-content>img').waitFor();
    await page.waitForFunction(()=>Array.from(document.images).some(image=>image.alt==='sample.png'&&image.complete&&image.naturalWidth>0));
    await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
    await capture('image-preview');
    await page.locator('#chat .wb-preview-content>img').tap();
    await page.waitForFunction(()=>document.querySelector('#image-preview-dialog img')?.naturalWidth>0 && !document.querySelector('#image-preview-zoom-in').disabled);
    await capture('image-viewer');
    await page.locator('#image-preview-zoom-in').tap();
    await capture('image-viewer-zoom');
    await page.locator('#image-preview-close').tap();
    await page.locator('#chat .wb-tab[data-tab="file:/synthetic/mobile-bridge/notes/sample.png"] button').last().tap();
    await page.locator('#chat .wb-file').filter({hasText:'sample.pdf'}).locator('.wb-file-name').tap();
    const waitForPdfPaint = () => page.waitForFunction(() => {
      const canvas = document.querySelector('.wb-pdf-sheet canvas');
      if (!canvas?.width) return false;
      const [r,g,b] = canvas.getContext('2d').getImageData(Math.floor(canvas.width/2), Math.floor(canvas.height/2), 1, 1).data;
      return r < 245 && g > r && b > g && b > 248;
    });
    await waitForPdfPaint();
    await capture('pdf-preview');
    await page.locator('#chat .wb-preview-actions button').last().tap();
    await waitForPdfPaint();
    await capture('pdf-preview-full');
    await page.locator('.wb-preview-fullscreen .wb-preview-actions button').last().tap();
    await page.locator('#chat .wb-tab[data-tab="file:/synthetic/mobile-bridge/notes/sample.pdf"] button').last().tap();
    await page.locator('#chat .wb-add').tap();
    await page.locator('.wb-new-tab .wb-tab-choices button').nth(1).tap();
    await page.locator('#chat .wb-history-row').first().waitFor();
    await capture('git-history');
    await page.locator('#chat .wb-history-row').first().tap();
    await page.locator('#chat .wb-diff-line.added').first().waitFor();
    await capture('git-detail');
    await page.locator('#chat .wb-commit-info summary').tap();
    await capture('git-detail-expanded');
    await page.locator('#chat .wb-float-bar button').nth(2).tap();
    await capture('git-detail-full');
    await page.locator('#chat .wb-float-close').tap();
    await page.locator('#chat .wb-git-modes button').nth(0).tap();
    await page.locator('#chat .wb-git-row').first().waitFor();
    await capture('git-changes');
    await page.locator('#chat .wb-git-actions .primary').tap();
    await page.locator('.wb-git-dialog .wb-commit-files li').first().waitFor();
    await capture('git-commit-confirm');
    await page.locator('.wb-git-dialog .picker-head button').tap();
    await page.locator('#chat .wb-git-modes button').nth(2).tap();
    await page.locator('#chat .wb-branch-card').first().waitFor();
    await capture('git-branches');
    await page.locator('#chat .wb-git>.wb-git-actions button').tap();
    await capture('git-branch-create');
    await page.locator('.wb-git-dialog .picker-head button').tap();
    await page.locator('#chat .wb-branch-card').nth(1).locator('button').nth(0).tap();
    await capture('git-branch-switch');
    await page.locator('.wb-git-dialog .picker-head button').tap();
    await page.locator('#chat .wb-branch-card').nth(1).locator('button').nth(1).tap();
    await capture('git-branch-merge');
    await page.locator('.wb-git-dialog .picker-head button').tap();
    await page.locator('#chat .wb-add').tap();
    await page.locator('.wb-new-tab .wb-tab-choices button').nth(2).tap();
    await page.locator('#chat .wb-terminal-footer .wb-status').filter({hasText:locale==='zh'?'连续会话':'Persistent'}).waitFor().catch(async()=>{await page.waitForFunction(()=>document.querySelector('#chat .wb-terminal-footer .wb-status')?.textContent.length>0);});
    await page.evaluate(()=>new Promise(resolve=>{
      const panel=workbench.current.files.find(tab=>tab.id==='terminal').terminal;
      panel.term.write('',()=>{
        const rendered=panel.term.onRender(()=>{rendered.dispose();requestAnimationFrame(()=>requestAnimationFrame(resolve));});
        panel.term.refresh(0,panel.term.rows-1);
      });
    }));
    terminalEvidence=await page.evaluate(()=>{
      const terminal=workbench.current.files.find(tab=>tab.id==='terminal').terminal.term;
      const span=document.querySelector('.xterm-rows span'); const style=span&&getComputedStyle(span);
      const range=document.createRange();range.selectNodeContents(span);const textRects=[...range.getClientRects()].map(r=>({x:r.x,y:r.y,width:r.width,height:r.height}));
      return {textRects,font:style&&{whiteSpace:style.whiteSpace,options:terminal.options.fontFamily,family:style.fontFamily,size:style.fontSize,spacing:style.letterSpacing,transform:style.transform,zoom:style.zoom,width:span.getBoundingClientRect().width,scrollWidth:span.scrollWidth},rowsHtml:document.querySelector('.xterm-rows')?.innerHTML.slice(0,1000),canvases:[...document.querySelectorAll('.xterm-screen canvas')].map(c=>({width:c.width,height:c.height,style:c.getAttribute('style')})),cols:terminal.cols,rows:terminal.rows,lines:Array.from({length:3},(_,i)=>terminal.buffer.active.getLine(i)?.translateToString(true))};
    });
    if(terminalEvidence.font.whiteSpace!=='pre'||terminalEvidence.textRects.length!==1)throw Error('Terminal runtime CSS did not load under the production nonce policy');
    await capture('terminal-direct');
    await page.locator('#chat .wb-terminal-head>button').first().tap();
    await capture('terminal-draft');
    await page.locator('#chat .wb-terminal-input textarea').fill('cd no');
    await page.locator('#chat .wb-terminal-keys button').filter({hasText:/^Tab$/}).tap();
    await page.locator('#chat .wb-terminal-completions button').first().waitFor();
    await capture('terminal-completion');
    await page.locator('#chat .wb-tab[data-tab=terminal] button').last().tap();
    await page.locator('#chat .wb-add').tap();
    await page.locator('.wb-new-tab .wb-tab-choices button').nth(3).tap();
    await page.locator('#chat .wb-side-chat-row').first().waitFor();
    await capture('side-chats');
    await page.locator('#chat .wb-add').tap();
    await page.locator('.wb-new-tab .wb-tab-choices button').nth(4).tap();
    await page.locator('#chat .wb-agent-card[data-agent=agent-a]').waitFor();
    await capture('subagents');
    await page.locator('#chat .wb-agent-card[data-agent=agent-a]').tap();
    await page.locator('#chat .wb-agent-message').first().waitFor();
    await capture('subagent-detail');
    await page.locator('#chat .wb-float-bar button').nth(2).tap();
    await capture('subagent-detail-full');
    await page.locator('#chat .wb-float-close').tap();
    await page.locator('#chat .wb-tab[data-tab=chat] button').first().tap();
    await page.locator('#composer .toolbar-more').tap();
    await capture('tools');
    await page.locator('.toolbar-menu[open] .toolbar-edit-button').tap();
    await page.locator('.toolbar-editor[open]').waitFor();
    await capture('customize');
    await page.locator('.toolbar-editor-close').tap();
    await page.evaluate(()=>document.getElementById('appearance-dialog').showModal());
    await capture('appearance');
    await page.locator('#appearance-dialog .conversation-options').evaluate(element => element.scrollIntoView({block:'start'}));
    await capture('appearance-conversation');
    await page.locator('#appearance-reset').evaluate(element => element.scrollIntoView({block:'end'}));
    await capture('appearance-reading');
    await page.evaluate(()=>document.getElementById('appearance-dialog').close());
    showQuota=true;
    await page.evaluate(()=>codexQuota.refresh(true));
    await page.locator('#quota-button').tap();
    const quota=page.locator('.quota-details-dialog[open]');
    await quota.getByText('0%',{exact:true}).waitFor();
    await quota.getByText('—',{exact:true}).waitFor();
    await capture('quota');
    await quota.getByText('Fixture Codex quota',{exact:true}).tap();
    await quota.getByText(locale==='zh'?'已用 100%':'Used 100%',{exact:true}).waitFor();
    await capture('quota-expanded');
    await quota.getByRole('button',{name:locale==='zh'?'关闭':'Close',exact:true}).tap();
    await page.evaluate(async groups => {
      window.parityCleanupInventory = window.BridgeChatSyncCache.inventory;
      window.BridgeChatSyncCache.inventory = async () => groups.map(group => ({id:group.scope,name:group.name,dates:new Set(group.dates)}));
      await window.BridgeTransferSettings.cleanup();
    },fixture.historyCleanup);
    await capture('history-cleanup');
    const cleanup=page.locator('#transfer-clear-dialog');
    await cleanup.getByLabel('Studio',{exact:true}).check();
    await capture('history-cleanup-dates');
    await cleanup.getByLabel('2026-11-25',{exact:true}).check();
    await cleanup.getByLabel('2026-11-22',{exact:true}).check();
    await cleanup.locator('[data-confirm]').tap();
    await capture('history-cleanup-confirm');
    await cleanup.locator('[data-close]').tap();
    await page.evaluate(()=>{window.BridgeChatSyncCache.inventory=window.parityCleanupInventory;});
    await page.evaluate(async () => {await window.BridgeTransferSettings.usage(api);});
    await page.locator('.transfer-usage-scroll').waitFor();
    await capture('history-usage');
    await page.locator('#transfer-usage-dialog [data-close]').tap();
    await page.evaluate(async () => {
      window.BridgeChatSyncCache.owner = {gatewayId:'fixture-gateway', identity:'fixture-account'};
      window.parityTransferState = {task:null, metered:false};
      window.CodexBridgeNativeOffline = {request:async message => {
        if(message.type==='transferTaskLoad')return {task:window.parityTransferState.task};
        if(message.type==='transferTaskSave'){window.parityTransferState.task=message.task;return {};}
        if(message.type==='transferStats')return {allowTransfer:!window.parityTransferState.metered,networkAvailable:true,networkEpoch:'fixture-network',freeBytes:10485760,recordBatch:1};
        return {};
      }};
      await window.BridgeHistoryTransfer.connect(api);
      await window.BridgeHistoryTransfer.open();
    });
    await page.locator('.local-transfer-choice').first().waitFor();
    await capture('history-selection');
    await page.locator('.local-transfer-dialog').getByRole('button',{name:locale==='zh'?'全选当前 Agent':'Select all in this Agent',exact:true}).tap();
    await capture('history-selected');
    await page.locator('.local-transfer-actions .primary').tap();
    await page.locator('.local-transfer-sizes').waitFor();
    await capture('history-ready');
    await page.locator('.local-transfer-dialog .picker-head .icon-button').tap();
    await page.evaluate(async()=>{window.parityTransferState.metered=true;await window.BridgeHistoryTransfer.open();});
    await page.locator('.local-transfer-sizes').waitFor();
    await capture('history-metered');
    await page.locator('.local-transfer-dialog .picker-head .icon-button').tap();
    await page.evaluate(async()=>{
      window.BridgeChatSyncCache.owner={gatewayId:'fixture-gateway',identity:'fixture-paused'};
      window.parityTransferState.task={state:'paused',reason:'manual',title:'检查连接流程',expectedBytes:3145728,fullBytes:3145728,processedBytes:1572864,downloadedBytes:1048576};
      await window.BridgeHistoryTransfer.connect(api);
    });
    await capture('history-paused');
    await page.locator('.local-transfer-progress .download-toggle').tap();
    await capture('history-compact');
    await page.evaluate(async()=>{await window.BridgeHistoryTransfer.open();});
    for (const reason of ['space','error']) {
      await page.evaluate(async reason=>{
        window.BridgeChatSyncCache.owner={gatewayId:'fixture-gateway',identity:'fixture-'+reason};
        window.parityTransferState.task={state:'paused',reason,title:'检查连接流程',expectedBytes:3145728,fullBytes:3145728,processedBytes:1572864,downloadedBytes:1048576};
        await window.BridgeHistoryTransfer.connect(api);
      },reason);
      await capture('history-paused-'+reason);
    }
    for (const state of ['preparing','completed','prepare-error']) {
      preparingTransfer=state==='preparing';
      await page.evaluate(async state=>{
        window.BridgeChatSyncCache.owner={gatewayId:'fixture-gateway',identity:'fixture-'+state};
        window.parityTransferState.task={state,selection:{ids:['one','two']},manifestId:state==='preparing'?'fixture-preparing':'fixture-history-manifest',preparingSessions:state==='preparing'?1:2,sessionCount:2,dismissed:false,title:'检查连接流程',error:state==='prepare-error'?'Synthetic preparation failed':'',expectedBytes:3145728,fullBytes:3145728,processedBytes:state==='preparing'?0:state==='completed'?3145728:1572864,downloadedBytes:1048576};
        await window.BridgeHistoryTransfer.connect(api);
      },state);
      if(state==='preparing')await page.locator('.local-transfer-progress').getByText(locale==='zh'?'正在准备会话':'Preparing chats',{exact:true}).waitFor();
      await capture('history-'+state);
      if(preparingTransfer){
        preparingTransfer=false;
        await page.waitForFunction(()=>window.parityTransferState.task.state==='ready');
      }
    }
    await page.evaluate(()=>{document.querySelector('.local-transfer-progress').hidden=true;});
    syncState='long-process';
    await page.waitForResponse(response=>response.url().includes('/sync?')&&new URL(response.url()).searchParams.get('mode')==='recent');
    await capture('long-process-collapsed');
    await page.locator('#messages .chat-turn-completion').first().tap();
    await page.locator(`#messages [data-key="${fixture.sync[syncState].keys['long-step-44']}"]`).waitFor();
    await page.locator('#messages .chat-turn-completion').first().scrollIntoViewIfNeeded();
    await capture('long-process-expanded');
    await page.locator('#messages .chat-turn-completion').first().tap();
    syncState='default';
    if(await page.locator('#newer').isVisible())await page.locator('#newer').tap();
    for(const [state,overlay] of Object.entries(fixture.chatStates)){
      syncState=state;
      currentTimeline={...fixture.timeline,sequence:currentTimeline.sequence+1,meta:{...fixture.timeline.meta,...overlay.meta},rows:[...fixture.timeline.rows,...(overlay.row?[overlay.row]:[])]};
      if(await page.locator('#newer').isVisible())await page.locator('#newer').tap();
      if(state.startsWith('approval-')){
        const approval=page.locator(`#approvals .approval[data-request="${overlay.meta.requests[0].id}"]`);
        await approval.waitFor();
      }else{
        const key=fixture.sync[state].keys[overlay.row.key];
        await page.locator(`#messages [data-key="${key}"]`).waitFor();
      }
      await capture(state);
    }
    syncState='default';
    currentTimeline=fixture.timeline;
    await page.goto(origin+'/?case=success');
    await page.waitForFunction(()=>document.getElementById('bootstrap-status')?.hidden);
    await page.evaluate(fs.readFileSync(path.join(desktop,'mobile/shared/web/mobile-ui.js'),'utf8').replaceAll('__BRIDGE_CONNECTION_NAME__','Studio'));
    await page.evaluate(({locale,scale})=>{BridgeI18n.setLanguage(locale);BridgeI18n.apply();},{locale,scale});
    await page.locator('#sessions .session').first().tap();
    await page.locator('#messages .message.assistant').waitFor();
    await page.evaluate(async ({fixture,locale})=>{
      const id=JSON.stringify(['codex','local',fixture.sessionId]);
      const recent=fixture.sync.default.recent;
      window.parityOfflineWritable=true;
      window.BridgeChatSyncCache.owner={...fixture.auth.sessionSync};
      window.CodexBridgeNativeOffline={request:async message=>{
        if(message.type==='list')return {name:'Studio',lang:locale,composerWritable:window.parityOfflineWritable,sessions:[{id,title:fixture.timeline.meta.title,syncedAt:1795564925000}]};
        if(message.type==='session')return {...recent,id,title:fixture.timeline.meta.title,recordPage:1,syncedAt:1795564925000,before:null,hasMore:false};
        if(message.type==='composerRead')return {revision:1,value:message.sessionId===id?{account:fixture.timeline.meta.draftAccountIdentity,context:fixture.inspectionReadings}:null};
        if(message.type==='transferTaskLoad')return {task:null};
        return {};
      }};
      window.OfflineChatReader.enableHot((action,fields)=>window.CodexBridgeNativeOffline.request({type:action,...fields}));
      await window.OfflineChatReader.refreshList();
      window.OfflineChatReader.showStatus(1795564925000);
      document.getElementById('notice').classList.add('offline-readonly-notice');
      document.getElementById('reconnect').hidden=false;
      document.dispatchEvent(new CustomEvent('bridge-hot-offline',{detail:{active:true,syncedAt:1795564925000}}));
    },{fixture,locale});
    await page.waitForFunction(()=>document.documentElement.dataset.offlineReader==='true'&&document.getElementById('composer').hasAttribute('data-offline-composer'));
    await page.evaluate(()=>window.OfflineChatReader.showStatus(1795564925000));
    await capture('offline-hot-reader');
    for(const tool of ['model','quota','context']){
      await page.locator(tool==='context'?'#composer .context-usage:visible':`#${tool}-button`).tap();
      await page.waitForFunction(()=>document.querySelector('dialog[open]')?.textContent.includes('2026'));
      await capture('offline-hot-'+tool);
      await page.locator('dialog[open] .picker-head button').last().tap();
    }
    coldOffline=true;
    await page.addInitScript(({fixture,locale,theme,scale})=>{
      if(!location.search.includes('offline-fixture'))return;
      const archiveId=JSON.stringify(['codex','local',fixture.sessionId]);
      window.OfflineChatHost={postMessage:raw=>{
        const message=JSON.parse(raw);
        let result={};
        if(message.action==='list')result={name:'Studio',lang:locale,appearance:{theme,fontSize:Math.round(16*scale),codeSize:Math.round(13*scale)},composerWritable:false,sessions:[{id:archiveId,title:fixture.timeline.meta.title,syncedAt:1795564925000}]};
        else if(message.action==='session')result={...fixture.sync.default.recent,id:archiveId,title:fixture.timeline.meta.title,recordPage:1,syncedAt:1795564925000,before:null,hasMore:false};
        else if(message.action==='composerRead')result={revision:1,value:window.paritySavedInspections&&message.sessionId===archiveId?{account:fixture.timeline.meta.draftAccountIdentity,context:fixture.inspectionReadings}:null};
        else if(message.action==='transferTaskLoad')result={task:null};
        queueMicrotask(()=>window.OfflineChatReader.receive(message.id,result));
      }};
    },{fixture,locale,theme,scale});
    await page.goto(`http://localhost:${port}/?offline-fixture`);
    await page.locator('#sessions .session').first().waitFor();
    await page.waitForFunction(()=>document.querySelector('.offline-list-status')?.textContent.includes(BridgeI18n.t('只读')));
    await capture('offline-list');
    await page.locator('#sessions .session').first().tap();
    await page.waitForFunction(()=>document.getElementById('status').textContent===BridgeI18n.t('离线')&&document.getElementById('notice-text').textContent.includes(BridgeI18n.t('只读')));
    await page.waitForFunction(()=>document.querySelector('#messages .message.assistant'));
    await capture('offline-reader');
    await page.locator('#chat .chat-head [data-open-appearance]').tap();
    await capture('offline-appearance');
    await page.locator('#appearance-dialog [data-close="appearance-dialog"]').first().tap();
    await page.locator('#composer .context-usage:visible').tap();
    await capture('offline-context');
    await page.locator('dialog[open] .picker-head button').last().tap();
    await page.locator('#model-button').tap();
    await page.getByRole('dialog',{name:locale==='zh'?'可用模型':'Available models',exact:true}).waitFor();
    await capture('offline-model');
    await page.locator('dialog[open] .picker-head button').last().tap();
    await page.locator('#quota-button').tap();
    await capture('offline-quota');
    await page.locator('dialog[open] .picker-head button').last().tap();
    await page.evaluate(()=>{window.paritySavedInspections=true;});
    for(const tool of ['model','quota','context']){
      await page.locator(tool==='context'?'#composer .context-usage:visible':`#${tool}-button`).tap();
      await page.waitForFunction(()=>document.querySelector('dialog[open]')?.textContent.includes('2026'));
      await capture('offline-saved-'+tool);
      await page.locator('dialog[open] .picker-head button').last().tap();
    }
    await page.locator('#composer .toolbar-more').tap();
    await capture('offline-tools');
    await page.locator('.toolbar-menu[open] .toolbar-edit-button').tap();
    await page.locator('.toolbar-editor[open]').waitFor();
    await capture('offline-customize');
    await page.locator('.toolbar-editor-close').tap();
    evidence.cases.push({name,calls,errors,missing,geometry,terminalEvidence,viewport:{width,height},locale,theme,scale});
    await context.close();
  }
  fs.writeFileSync(path.join(output,process.env.PARITY_QUICK?'report-quick.json':'report.json'),JSON.stringify(evidence,null,2));
  console.log(JSON.stringify({output,cases:evidence.cases.length,errors:evidence.cases.flatMap(c=>c.errors),missing:[...new Set(evidence.cases.flatMap(c=>c.missing))]},null,2));
})().catch(e=>{console.error(e);process.exitCode=1;}).finally(async()=>{await browser?.close();server.kill();});
