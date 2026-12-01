'use strict';
const $=id=>document.getElementById(id);
const systemAppearance=matchMedia('(prefers-color-scheme: dark)');
let appearance='system';
try{appearance=localStorage.getItem('ac-appearance')||'system';}catch{}
if(!['system','light','dark','black'].includes(appearance))appearance='system';
function applyAppearance(){document.documentElement.dataset.theme=appearance==='system'?(systemAppearance.matches?'dark':'light'):appearance;}
$('appearance').value=appearance;
$('appearance').onchange=()=>{appearance=$('appearance').value;try{localStorage.setItem('ac-appearance',appearance);}catch{}applyAppearance();};
systemAppearance.addEventListener('change',applyAppearance);applyAppearance();
const fragment=location.hash.slice(1);if(fragment)sessionStorage.setItem('ac-token',fragment);history.replaceState(null,'',location.pathname);
const token=sessionStorage.getItem('ac-token')||'',clientId=sessionStorage.getItem('ac-client')||crypto.randomUUID();
sessionStorage.setItem('ac-client',clientId);
let authenticated=false;
let geometry=null,frame=false,acting=false,pointer=null,online=false,lastError='',latest=null,scrubbing=false,stateSequence=0;
async function api(path,body){const r=await fetch(path,{method:body?'POST':'GET',headers:{Authorization:'Bearer '+token,...(body?{'Content-Type':'application/json'}:{})},body:body?JSON.stringify(body):undefined,cache:'no-store'});const d=await r.json();if(!r.ok){if(r.status===401&&!path.startsWith('/api/pair/'))showPairing();throw Error(d.error||'操作未执行，请刷新状态');}return d;}
async function action(path,body){
 if(acting){$('notice').textContent='上一条指令正在处理，请稍后再试';return false;}
 acting=true;updateAvailability();
 try{await api(path,{...body,clientId,requestId:crypto.randomUUID()});lastError='';$('notice').textContent='指令已提交';return true;}
 catch(e){lastError=e.message;$('notice').textContent=lastError;return false;}
 finally{acting=false;await state();updateAvailability();}
}
const clock=seconds=>{const n=Math.max(0,Math.floor(seconds||0));return String(Math.floor(n/60)).padStart(2,'0')+':'+String(n%60).padStart(2,'0');};
function updateAvailability(){
 document.body.dataset.online=String(online);
 const s=latest||{},allowed=online&&!acting?s.allowed||[]:[];
 for(const b of document.querySelectorAll('[data-action]')){b.disabled=!allowed.includes(b.dataset.action);if(['start','pause','resume'].includes(b.dataset.action))b.hidden=!s.playing?b.dataset.action!=='start':b.dataset.action!==(s.paused?'resume':'pause');}
 $('progress').disabled=!allowed.includes('seek');
 for(const el of document.querySelectorAll('[data-setting]')){
  const editable=el.id==='pace'||(el.id==='length'&&s.settings?.lengthMode==='laps');
  el.disabled=!allowed.includes('setting')||(!editable&&s.busy)||(el.id==='coordinateSystem'&&s.settings?.trackSource==='bundled');
 }
 $('track-source').disabled=!allowed.includes('bundled');$('track-file').disabled=!allowed.includes('import');
 const phone=online&&s.bound!==false&&!acting;
 for(const id of ['home','send-text'])$(id).disabled=!phone;
 for(const id of ['swipe-left','swipe-right'])$(id).disabled=!phone||!geometry;
}
function renderPreview(s){
 const raw=s.preview||[];$('empty-route').hidden=raw.length>0;
 if(!raw.length){$('route-path').setAttribute('d','');for(const id of ['route-dot','route-start','route-direction'])$(id).setAttribute('visibility','hidden');return;}
 const cosine=Math.cos(raw[0][1]*Math.PI/180),xs=raw.map(p=>p[0]*cosine),ys=raw.map(p=>-p[1]);
 const xmin=Math.min(...xs),xmax=Math.max(...xs),ymin=Math.min(...ys),ymax=Math.max(...ys),scale=Math.min(880/Math.max(xmax-xmin,1e-9),530/Math.max(ymax-ymin,1e-9));
 const points=raw.map((p,i)=>[500+(xs[i]-(xmin+xmax)/2)*scale,325+(ys[i]-(ymin+ymax)/2)*scale]);
 $('route-path').setAttribute('d',points.map((p,i)=>(!i||raw[i][3]?'M':'L')+p[0].toFixed(2)+','+p[1].toFixed(2)).join(' '));
 let nearest=0;for(let i=1;i<raw.length;i++)if(Math.abs(raw[i][2]-s.previewIndex)<Math.abs(raw[nearest][2]-s.previewIndex))nearest=i;
 $('route-dot').setAttribute('cx',points[nearest][0]);$('route-dot').setAttribute('cy',points[nearest][1]);$('route-dot').setAttribute('visibility','visible');
 $('route-start').setAttribute('transform',`translate(${points[0][0]},${points[0][1]})`);$('route-start').setAttribute('visibility','visible');
 const ahead=Math.min(nearest+8,points.length-1),before=Math.max(ahead-1,0),a=points[before],b=points[ahead];
 const direction=$('route-direction'),valid=!raw[ahead][3]&&Math.hypot(b[0]-a[0],b[1]-a[1])>0.1;
 direction.setAttribute('visibility',valid?'visible':'hidden');
 if(valid)direction.setAttribute('transform',`translate(${b[0]},${b[1]}) rotate(${Math.atan2(b[1]-a[1],b[0]-a[0])*180/Math.PI})`);
}
function renderState(s){
 latest=s;$('route').textContent=s.route||'未选择轨迹';$('status').textContent=s.status||'—';
 $('metric-distance').textContent=(s.meters||0).toFixed(1)+' m';
 $('metric-pace').textContent=s.settings?.hasPace&&s.settings?.pace?s.settings.pace+' /km':'—';
 $('metric-duration').textContent=clock(s.duration);
 $('metric-points').textContent=(s.pointIndex||0)+' / '+(s.pointCount||0);
 $('device').textContent=s.device||'iPhone';$('phone-title').textContent=s.device||'iPhone';$('device-detail').textContent=s.deviceDetail?'iOS '+s.deviceDetail+' · USB 连接':'';
 $('distance').textContent=`${(s.meters||0).toFixed(1)} / ${(s.totalMeters||0).toFixed(1)} 米`;
 if(!scrubbing){$('progress').max=Math.max(s.duration||0,.1);$('progress').value=s.elapsed||0;$('time').textContent=clock(s.elapsed)+' / '+clock(s.duration);}
 $('summary').textContent=(s.showsLap?`第 ${s.currentLap} / ${s.totalLaps} 圈 · `:'')+`${s.pointIndex||0} / ${s.pointCount||0} 点`;
 const t=s.settings||{};
 for(const key of ['coordinateSystem','reportAlignment','east','north','pace','lengthMode'])if(document.activeElement!==$(key))$(key).value=t[key]??'';
 if(document.activeElement!==$('track-source'))$('track-source').value=t.trackSource||'bundled';
 $('centerline').checked=!!t.centerline;$('centerline-row').hidden=!t.hasLoop;$('loop-detail').textContent=t.centerline?t.loopDetail||'':'';$('pace-row').hidden=!t.hasPace;
 const km=t.lengthMode==='kilometers',length=$('length');length.min=km?.001:1;length.max=km?1000:99;length.step=km?.01:1;
 if(document.activeElement!==length)length.value=km?t.kilometers||'':t.laps||'1';$('length-unit').textContent=km?'公里':'圈';
 $('setting-error').textContent=s.error||'';$('pending').textContent=s.pending?'⚠ 设备 …'+s.pending+' 待重置':'';$('dismiss-pending').hidden=!s.pending;
 renderPreview(s);updateAvailability();
}
async function state(){if(!authenticated)return;const sequence=++stateSequence;try{const s=await api('/api/state');if(sequence!==stateSequence||!authenticated)return;online=true;renderState(s);if(!acting)$('notice').textContent=lastError||'Mac 已连接';}catch(e){if(sequence!==stateSequence)return;online=false;$('notice').textContent=e.message;updateAvailability();}}
let videoCtrl=null,videoDecoder=null,videoStream='',videoBytes=0,videoAcked=0,videoRetry=0,videoDrawn=0,videoLast=performance.now(),videoRotation=0,videoNeedsKey=false;
function stopVideo(){const old=videoCtrl;videoCtrl=null;if(old)old.abort();if(videoDecoder&&videoDecoder.state!=='closed')videoDecoder.close();videoDecoder=null;videoStream='';videoBytes=0;videoAcked=0;videoNeedsKey=false;$('video').hidden=true;$('screen').hidden=!$('screen').hasAttribute('src');}
async function snapshot(){const d=await api('/api/screen');if(d.jpeg&&d.geometry){geometry=d.geometry;updateAvailability();$('screen').src='data:image/jpeg;base64,'+d.jpeg;$('screen').hidden=false;}}
async function screen(){
 try{
  if(!authenticated||!$('watch').checked||document.visibilityState!=='visible'){stopVideo();return;}
  if(videoCtrl)return;
  if(frame)return;frame=true;
  try{await snapshot();}catch(e){geometry=null;updateAvailability();$('video-stats').textContent=e.message;}finally{frame=false;}
  if('VideoDecoder' in window&&Date.now()>=videoRetry){videoRetry=Date.now()+30000;startVideo();}
  else $('video-stats').textContent='截图预览 · 此设备或浏览器暂不支持原生视频';
 }catch(e){geometry=null;updateAvailability();$('video-stats').textContent=e.message;}
 finally{setTimeout(screen,1000);}
}
async function startVideo(){
 const ctrl=new AbortController();videoCtrl=ctrl;videoDrawn=0;videoLast=performance.now();let reader,timestamp=0;
 try{
  const response=await fetch('/api/video',{headers:{Authorization:'Bearer '+token},signal:ctrl.signal,cache:'no-store'});
  if(!response.ok||!response.body)throw Error('原生视频暂不可用，已回退截图预览');
  reader=response.body.getReader();let buffer=new Uint8Array(0);
  const draw=f=>{
   try{
    if(videoCtrl!==ctrl)return;
    const canvas=$('video'),ctx=canvas.getContext('2d',{alpha:false});
    let sw=f.displayWidth,sh=f.displayHeight;
    if(geometry){const pw=Math.min(geometry.region.width,geometry.region.height),ph=Math.max(geometry.region.width,geometry.region.height),scale=Math.max(1,Math.round(sw/pw));sw=Math.min(sw,pw*scale);sh=Math.min(sh,ph*scale);}
    const rotated=videoRotation===90||videoRotation===270,w=rotated?sh:sw,h=rotated?sw:sh;
    if(canvas.width!==w||canvas.height!==h){canvas.width=w;canvas.height=h;}
    ctx.save();ctx.translate(w/2,h/2);ctx.rotate(videoRotation*Math.PI/180);ctx.drawImage(f,0,0,sw,sh,-sw/2,-sh/2,sw,sh);ctx.restore();
    canvas.hidden=false;$('screen').hidden=true;videoDrawn++;
    const now=performance.now();if(now-videoLast>=1000){$('video-stats').textContent='实时视频 · '+Math.round(videoDrawn*1000/(now-videoLast))+' fps · 目标 60fps';videoDrawn=0;videoLast=now;}
   }finally{f.close();}
  };
  while(videoCtrl===ctrl){
   const part=await reader.read();if(part.done)throw Error('视频连接中断，正在重连');
   if(buffer.length+part.value.length>8*1024*1024)throw Error('视频数据超过缓冲上限');
   const next=new Uint8Array(buffer.length+part.value.length);next.set(buffer);next.set(part.value,buffer.length);buffer=next;
   while(buffer.length>=5){
    const length=new DataView(buffer.buffer,buffer.byteOffset+1,4).getUint32(0);
    if(length>4*1024*1024)throw Error('视频帧过大');if(buffer.length<5+length)break;
    const kind=buffer[0],body=buffer.slice(5,5+length);buffer=buffer.slice(5+length);videoBytes+=5+length;
    if(kind===4){videoStream=JSON.parse(new TextDecoder().decode(body)).stream;}
    else if(kind===0){
     const conf=JSON.parse(new TextDecoder().decode(body));const config={codec:conf.codec,optimizeForLatency:true,hardwareAcceleration:'prefer-hardware'};
     if(!(await VideoDecoder.isConfigSupported(config)).supported)throw Error('此浏览器不支持 HEVC，已回退截图预览');
     if(videoCtrl!==ctrl)return;
     if(videoDecoder&&videoDecoder.state!=='closed')videoDecoder.close();
     videoDecoder=new VideoDecoder({output:draw,error:()=>ctrl.abort()});videoDecoder.configure(config);
    }else if(kind===3){
     const rotation=JSON.parse(new TextDecoder().decode(body)).rotation;
     if([0,90,180,270].includes(rotation)&&rotation!==videoRotation){videoRotation=rotation;geometry=null;snapshot().catch(()=>{});}
    }else if((kind===1||kind===2)&&videoDecoder?.state==='configured'){
     if(videoDecoder.decodeQueueSize>8)videoNeedsKey=true;
     if(videoNeedsKey&&kind!==1)continue;
     if(kind===1)videoNeedsKey=false;
     videoDecoder.decode(new EncodedVideoChunk({type:kind===1?'key':'delta',timestamp:timestamp+=16667,data:body}));
    }
   }
  }
 }catch(e){if(videoCtrl===ctrl){$('video-stats').textContent=e.message||'视频连接中断，已回退截图预览';videoRetry=Date.now()+5000;}}
 finally{if(reader)try{await reader.cancel();}catch{}if(videoCtrl===ctrl)stopVideo();}
}
let ackPending=false;
setInterval(async()=>{if(!videoCtrl||!videoStream||ackPending||(videoBytes===videoAcked&&!videoNeedsKey))return;ackPending=true;const stream=videoStream,count=videoBytes;try{await api('/api/video/ack',{stream,bytes:count,keyframe:videoNeedsKey});if(videoStream===stream)videoAcked=count;}catch{if(videoStream===stream)stopVideo();}finally{ackPending=false;}},250);
document.addEventListener('visibilitychange',()=>{if(document.visibilityState!=='visible')stopVideo();});
$('watch').onchange=()=>{if(!$('watch').checked)stopVideo();};
function point(e){
 if(!geometry||!online)return null;
 const r=($('video').hidden?$('screen'):$('video')).getBoundingClientRect(),rotated=document.documentElement.dataset.rotated==='true';
 const width=rotated?r.height:r.width,height=rotated?r.width:r.height;
 const px=rotated?e.clientY-r.top:e.clientX-r.left,py=rotated?r.right-e.clientX:e.clientY-r.top;
 const scale=Math.min(width/geometry.width,height/geometry.height),w=geometry.width*scale,h=geometry.height*scale;
 const x=px-(width-w)/2,y=py-(height-h)/2;
 if(x<0||y<0||x>w||y>h)return null;
 return [geometry.region.x+x/scale/geometry.coordinate_scale,geometry.region.y+y/scale/geometry.coordinate_scale];
}
for(const surface of [$('screen'),$('video')]){
 surface.oncontextmenu=e=>e.preventDefault();
 surface.onpointerdown=e=>{if(!e.isPrimary||e.button!==0||acting||latest?.bound===false)return;const p=point(e);if(p){e.preventDefault();pointer={point:p,id:e.pointerId,time:performance.now()};surface.setPointerCapture(e.pointerId);}};
 surface.onpointerup=e=>{if(pointer?.id!==e.pointerId)return;const end=point(e),start=pointer;pointer=null;if(!start||!end)return;e.preventDefault();const distance=Math.hypot(end[0]-start.point[0],end[1]-start.point[1]);action('/api/phone',distance<8?{action:performance.now()-start.time>=550?'longPress':'tap',point:end}:{action:'swipe',from:start.point,to:end});};
 surface.onpointercancel=surface.onlostpointercapture=()=>{pointer=null;};
}
function swipe(direction){
 if(!geometry||!online||latest?.bound===false)return;
 const r=geometry.region,y=r.y+r.height*.5;
 const left=[r.x+r.width*.2,y],right=[r.x+r.width*.8,y];
 action('/api/phone',{action:'swipe',from:direction==='left'?right:left,to:direction==='left'?left:right});
}
$('swipe-left').onclick=()=>swipe('left');$('swipe-right').onclick=()=>swipe('right');
$('home').onclick=()=>action('/api/phone',{action:'home'});
$('typing').onsubmit=async e=>{e.preventDefault();const text=$('text').value;if(text&&await action('/api/phone',{action:'type',text})&&$('text').value===text)$('text').value='';};
$('progress').oninput=()=>{scrubbing=true;$('time').textContent=clock(Number($('progress').value))+' / '+clock(latest?.duration);};
$('progress').onchange=async()=>{const seconds=Number($('progress').value);try{await action('/api/replay',{action:'seek',seconds});}finally{scrubbing=false;if(latest)renderState(latest);}};
$('progress').onpointercancel=()=>{scrubbing=false;if(latest)renderState(latest);};
for(const el of document.querySelectorAll('[data-setting]'))el.onchange=async()=>{
 let key=el.id,value=el.type==='checkbox'?el.checked:el.value;
 if(key==='length'){key=latest?.settings?.lengthMode==='kilometers'?'kilometers':'laps';value=Number(value);}else if(['east','north'].includes(key))value=Number(value);
 if(el.type==='number'&&(!el.value.trim()||!el.checkValidity())){lastError='请输入有效的数值';$('notice').textContent=lastError;return;}
 await action('/api/replay',{action:'setting',key,value});
};
$('track-source').onchange=()=>{if($('track-source').value==='bundled')action('/api/replay',{action:'bundled'});else{$('track-file').click();$('track-source').value=latest?.settings?.trackSource||'bundled';}};
$('track-file').onchange=async()=>{
 const file=$('track-file').files[0];if(!file)return;
 try{
  if(file.size>4*1024*1024)throw Error('轨迹文件不能超过 4 MB');
  const data=await new Promise((resolve,reject)=>{const r=new FileReader();r.onload=()=>resolve(r.result.split(',')[1]);r.onerror=()=>reject(Error('无法读取轨迹文件'));r.readAsDataURL(file);});
  await action('/api/replay',{action:'import',name:file.name,data});
 }catch(e){lastError=e.message;$('notice').textContent=lastError;}finally{$('track-file').value='';}
};
document.querySelectorAll('[data-action]').forEach(b=>b.onclick=()=>action('/api/replay',{action:b.dataset.action}));
function showPairing(){document.dispatchEvent(new Event('ac:unpaired'));stopVideo();authenticated=false;online=false;geometry=null;latest=null;pointer=null;updateAvailability();$('screen').removeAttribute('src');$('screen').hidden=true;$('pairing').hidden=false;$('controls').hidden=true;$('pair-button').disabled=false;}
function showControls(){authenticated=true;$('pairing').hidden=true;$('controls').hidden=false;document.dispatchEvent(new Event('ac:paired'));state();}
function b64(data){return btoa(String.fromCharCode(...new Uint8Array(data))).replaceAll('+','-').replaceAll('/','_').replaceAll('=','');}
async function browserKeys(){
 const db=await new Promise((resolve,reject)=>{const r=indexedDB.open('aconsole-browser-pairing',1);r.onupgradeneeded=()=>r.result.createObjectStore('keys');r.onsuccess=()=>resolve(r.result);r.onerror=()=>reject(Error('请允许此站点保存浏览器配对信息'));});
 try{
  const existing=await new Promise((resolve,reject)=>{const r=db.transaction('keys').objectStore('keys').get('identity');r.onsuccess=()=>resolve(r.result);r.onerror=()=>reject(Error('无法读取浏览器密钥'));});
  if(existing)return existing;
  const keys=await crypto.subtle.generateKey({name:'ECDSA',namedCurve:'P-256'},false,['sign','verify']);
  await new Promise((resolve,reject)=>{const t=db.transaction('keys','readwrite');t.objectStore('keys').put(keys,'identity');t.oncomplete=resolve;t.onerror=()=>reject(Error('无法保存浏览器密钥'));});return keys;
 }finally{db.close();}
}
async function browserSign(keys,text){return b64(await crypto.subtle.sign({name:'ECDSA',hash:'SHA-256'},keys.privateKey,new TextEncoder().encode(text)));}
$('pair-form').onsubmit=async e=>{
 e.preventDefault();$('pair-button').disabled=true;
 try{
  const keys=await browserKeys(),c=await api('/api/pair/challenge'),publicKey=await crypto.subtle.exportKey('jwk',keys.publicKey);
  const result=await api('/api/pair/request',{challengeId:c.id,publicKey,signature:await browserSign(keys,'aconsole.browser-pair.v1\n'+c.origin+'\n'+c.nonce),name:$('browser-name').value.trim()||'浏览器'});
  if(result.state==='approved'){showControls();return;}
  $('pair-status').textContent='配对码：'+result.code+'。无需输入，请回到 Mac 核对并点击“允许此浏览器”。若看不到弹窗，打开“远程连接配置”查看待配对请求；旧版本可先点击“完成”关闭配置窗口。';
  const expires=Date.now()+120000;
  while(Date.now()<expires){
   await new Promise(resolve=>setTimeout(resolve,2000));
   const status=await api('/api/pair/status',{id:result.id,signature:await browserSign(keys,'aconsole.browser-status.v1\n'+result.id)});
   if(status.state==='approved'){showControls();return;}
   if(status.state==='denied')throw Error('Mac 已拒绝此次配对');
  }
  throw Error('配对请求已过期，请重新连接');
 }catch(e){$('pair-status').textContent=e.message;$('pair-button').disabled=false;}
};
(async()=>{try{if(token){showControls();}else{const s=await api('/api/pair/session');if(s.paired)showControls();else showPairing();}}catch(e){$('notice').textContent=e.message;}})();
setInterval(state,2000);screen();

// Keep idle cleanup tied to browser use, including a page left open for a long session.
// Video and control polling stay on the Tunnel and do not consume Worker requests.
function recordPublicVisit() {
  if (location.protocol === 'https:' && document.visibilityState === 'visible') {
    fetch('/api/public-visit', {method: 'POST', cache: 'no-store', keepalive: true}).catch(() => {});
  }
}
recordPublicVisit();
setInterval(recordPublicVisit, 60 * 60 * 1000);
document.addEventListener('visibilitychange', recordPublicVisit);
