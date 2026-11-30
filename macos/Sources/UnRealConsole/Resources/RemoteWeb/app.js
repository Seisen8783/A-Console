'use strict';
const $=id=>document.getElementById(id);
const fragment=location.hash.slice(1);if(fragment)sessionStorage.setItem('ac-token',fragment);history.replaceState(null,'',location.pathname);
const token=sessionStorage.getItem('ac-token')||'',clientId=sessionStorage.getItem('ac-client')||crypto.randomUUID();
sessionStorage.setItem('ac-client',clientId);
let authenticated=false;
let geometry=null,frame=false,acting=false,pointer=null,online=false,lastError='';
async function api(path,body){const r=await fetch(path,{method:body?'POST':'GET',headers:{Authorization:'Bearer '+token,...(body?{'Content-Type':'application/json'}:{})},body:body?JSON.stringify(body):undefined,cache:'no-store'});const d=await r.json();if(!r.ok){if(r.status===401&&!path.startsWith('/api/pair/'))showPairing();throw Error(d.error||'操作未执行，请刷新状态');}return d;}
async function action(path,body){if(acting)return;acting=true;try{await api(path,{...body,clientId,requestId:crypto.randomUUID()});lastError='';$('notice').textContent='指令已提交';}catch(e){lastError=e.message;$('notice').textContent=lastError;}finally{acting=false;await state();}}
async function state(){if(!authenticated)return;try{const s=await api('/api/state');online=true;$('route').textContent=s.route||'未选择轨迹';$('status').textContent=s.status||'—';$('distance').textContent=`${Math.round(s.meters||0)} / ${Math.round(s.totalMeters||0)} 米`;$('progress').value=s.duration>0?s.elapsed/s.duration:0;for(const b of document.querySelectorAll('[data-action]'))b.disabled=!s.allowed?.includes(b.dataset.action);if(!acting)$('notice').textContent=lastError||'Mac 已连接';}catch(e){online=false;$('notice').textContent=e.message;document.querySelectorAll('[data-action]').forEach(b=>b.disabled=true);}}
let videoCtrl=null,videoDecoder=null,videoStream='',videoBytes=0,videoAcked=0,videoRetry=0,videoDrawn=0,videoLast=performance.now(),videoRotation=0,videoNeedsKey=false;
function stopVideo(){const old=videoCtrl;videoCtrl=null;if(old)old.abort();if(videoDecoder&&videoDecoder.state!=='closed')videoDecoder.close();videoDecoder=null;videoStream='';videoBytes=0;videoAcked=0;videoNeedsKey=false;$('video').hidden=true;$('screen').hidden=false;}
async function snapshot(){const d=await api('/api/screen');if(d.jpeg&&d.geometry){geometry=d.geometry;$('screen').src='data:image/jpeg;base64,'+d.jpeg;}}
async function screen(){
 try{
  if(!authenticated||!$('watch').checked||document.visibilityState!=='visible'){stopVideo();return;}
  if(videoCtrl)return;
  if(frame)return;frame=true;
  try{await snapshot();}catch(e){geometry=null;$('video-stats').textContent=e.message;}finally{frame=false;}
  if('VideoDecoder' in window&&Date.now()>=videoRetry){videoRetry=Date.now()+30000;startVideo();}
  else $('video-stats').textContent='截图预览 · 此设备或浏览器暂不支持原生视频';
 }catch(e){geometry=null;$('video-stats').textContent=e.message;}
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
function point(e){if(!geometry||!online)return null;const r=($('video').hidden?$('screen'):$('video')).getBoundingClientRect(),scale=Math.min(r.width/geometry.width,r.height/geometry.height),w=geometry.width*scale,h=geometry.height*scale;const x=e.clientX-r.left-(r.width-w)/2,y=e.clientY-r.top-(r.height-h)/2;if(x<0||y<0||x>w||y>h)return null;return [geometry.region.x+x/scale/geometry.coordinate_scale,geometry.region.y+y/scale/geometry.coordinate_scale];}
for(const surface of [$('screen'),$('video')]){surface.onpointerdown=e=>{const p=point(e);if(p){pointer=p;surface.setPointerCapture(e.pointerId);}};
surface.onpointerup=e=>{const end=point(e),start=pointer;pointer=null;if(!start||!end)return;const distance=Math.hypot(end[0]-start[0],end[1]-start[1]);action('/api/phone',distance<8?{action:'tap',point:end}:{action:'swipe',from:start,to:end});};
surface.onpointercancel=()=>{pointer=null;};}$('home').onclick=()=>action('/api/phone',{action:'home'});
$('typing').onsubmit=e=>{e.preventDefault();const text=$('text').value;if(text){$('text').value='';action('/api/phone',{action:'type',text});}};
document.querySelectorAll('[data-action]').forEach(b=>b.onclick=()=>action('/api/replay',{action:b.dataset.action}));
function showPairing(){stopVideo();authenticated=false;online=false;geometry=null;$('screen').removeAttribute('src');$('pairing').hidden=false;$('controls').hidden=true;$('pair-button').disabled=false;}
function showControls(){authenticated=true;$('pairing').hidden=true;$('controls').hidden=false;state();}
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
