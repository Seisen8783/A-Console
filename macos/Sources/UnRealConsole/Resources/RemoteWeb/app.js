'use strict';
const $=id=>document.getElementById(id);
const fragment=location.hash.slice(1);if(fragment)sessionStorage.setItem('ac-token',fragment);history.replaceState(null,'',location.pathname);
const token=sessionStorage.getItem('ac-token')||'',clientId=sessionStorage.getItem('ac-client')||crypto.randomUUID();
sessionStorage.setItem('ac-client',clientId);
let geometry=null,frame=false,acting=false,pointer=null,online=false,lastError='';
async function api(path,body){const r=await fetch(path,{method:body?'POST':'GET',headers:{Authorization:'Bearer '+token,...(body?{'Content-Type':'application/json'}:{})},body:body?JSON.stringify(body):undefined,cache:'no-store'});const d=await r.json();if(!r.ok)throw Error(d.error||'操作未执行，请刷新状态');return d;}
async function action(path,body){if(acting)return;acting=true;try{await api(path,{...body,clientId,requestId:crypto.randomUUID()});lastError='';$('notice').textContent='指令已提交';}catch(e){lastError=e.message;$('notice').textContent=lastError;}finally{acting=false;await state();}}
async function state(){try{const s=await api('/api/state');online=true;$('route').textContent=s.route||'未选择轨迹';$('status').textContent=s.status||'—';$('distance').textContent=`${Math.round(s.meters||0)} / ${Math.round(s.totalMeters||0)} 米`;$('progress').value=s.duration>0?s.elapsed/s.duration:0;for(const b of document.querySelectorAll('[data-action]'))b.disabled=!s.allowed?.includes(b.dataset.action);if(!acting)$('notice').textContent=lastError||'Mac 已连接';}catch(e){online=false;$('notice').textContent=e.message;document.querySelectorAll('[data-action]').forEach(b=>b.disabled=true);}}
async function screen(){if(!frame&&$('watch').checked&&document.visibilityState==='visible'){frame=true;try{const d=await api('/api/screen');if(d.jpeg&&d.geometry){geometry=d.geometry;$('screen').src='data:image/jpeg;base64,'+d.jpeg;}}catch(e){geometry=null;$('notice').textContent=e.message;}finally{frame=false;}}setTimeout(screen,1000);}
function point(e){if(!geometry||!online)return null;const r=$('screen').getBoundingClientRect(),scale=Math.min(r.width/geometry.width,r.height/geometry.height),w=geometry.width*scale,h=geometry.height*scale;const x=e.clientX-r.left-(r.width-w)/2,y=e.clientY-r.top-(r.height-h)/2;if(x<0||y<0||x>w||y>h)return null;return [geometry.region.x+x/scale/geometry.coordinate_scale,geometry.region.y+y/scale/geometry.coordinate_scale];}
$('screen').onpointerdown=e=>{const p=point(e);if(p){pointer=p;$('screen').setPointerCapture(e.pointerId);}};
$('screen').onpointerup=e=>{const end=point(e),start=pointer;pointer=null;if(!start||!end)return;const distance=Math.hypot(end[0]-start[0],end[1]-start[1]);action('/api/phone',distance<8?{action:'tap',point:end}:{action:'swipe',from:start,to:end});};
$('screen').onpointercancel=()=>{pointer=null;};$('home').onclick=()=>action('/api/phone',{action:'home'});
$('typing').onsubmit=e=>{e.preventDefault();const text=$('text').value;if(text){$('text').value='';action('/api/phone',{action:'type',text});}};
document.querySelectorAll('[data-action]').forEach(b=>b.onclick=()=>action('/api/replay',{action:b.dataset.action}));
state();setInterval(state,2000);screen();
