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
async function screen(){if(authenticated&&!frame&&$('watch').checked&&document.visibilityState==='visible'){frame=true;try{const d=await api('/api/screen');if(d.jpeg&&d.geometry){geometry=d.geometry;$('screen').src='data:image/jpeg;base64,'+d.jpeg;}}catch(e){geometry=null;$('notice').textContent=e.message;}finally{frame=false;}}setTimeout(screen,1000);}
function point(e){if(!geometry||!online)return null;const r=$('screen').getBoundingClientRect(),scale=Math.min(r.width/geometry.width,r.height/geometry.height),w=geometry.width*scale,h=geometry.height*scale;const x=e.clientX-r.left-(r.width-w)/2,y=e.clientY-r.top-(r.height-h)/2;if(x<0||y<0||x>w||y>h)return null;return [geometry.region.x+x/scale/geometry.coordinate_scale,geometry.region.y+y/scale/geometry.coordinate_scale];}
$('screen').onpointerdown=e=>{const p=point(e);if(p){pointer=p;$('screen').setPointerCapture(e.pointerId);}};
$('screen').onpointerup=e=>{const end=point(e),start=pointer;pointer=null;if(!start||!end)return;const distance=Math.hypot(end[0]-start[0],end[1]-start[1]);action('/api/phone',distance<8?{action:'tap',point:end}:{action:'swipe',from:start,to:end});};
$('screen').onpointercancel=()=>{pointer=null;};$('home').onclick=()=>action('/api/phone',{action:'home'});
$('typing').onsubmit=e=>{e.preventDefault();const text=$('text').value;if(text){$('text').value='';action('/api/phone',{action:'type',text});}};
document.querySelectorAll('[data-action]').forEach(b=>b.onclick=()=>action('/api/replay',{action:b.dataset.action}));
function showPairing(){authenticated=false;online=false;geometry=null;$('screen').removeAttribute('src');$('pairing').hidden=false;$('controls').hidden=true;$('pair-button').disabled=false;}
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
  $('pair-status').textContent='配对码：'+result.code+'。请在 Mac 上核对并允许此请求。';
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
