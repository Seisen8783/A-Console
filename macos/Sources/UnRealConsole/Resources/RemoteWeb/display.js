'use strict';
// Native fullscreen/orientation are optional. A rotated layout keeps portrait-only
// browsers usable; app.js converts pointer positions back into screen coordinates.
(()=>{
 const root=document.documentElement,toggle=document.getElementById('orientation-toggle'),full=document.getElementById('fullscreen-toggle');
 let paired=false,landscape=true,busy=false;
 const fullscreen=()=>!!(document.fullscreenElement||document.webkitFullscreenElement);
 const request=root.requestFullscreen||root.webkitRequestFullscreen;
 function layout(){
  const rotated=paired&&landscape&&innerHeight>innerWidth;
  if(paired)root.dataset.display=landscape?'landscape':'portrait';else delete root.dataset.display;
  root.dataset.rotated=String(rotated);
  root.style.setProperty('--display-width',(rotated?innerHeight:innerWidth)+'px');
  root.style.setProperty('--display-height',(rotated?innerWidth:innerHeight)+'px');
  toggle.textContent=landscape?'纵向':'横向全屏';
  toggle.setAttribute('aria-label',landscape?'切换为纵向':'切换为横向全屏');
  full.textContent=fullscreen()?'退出全屏':'全屏';
  full.setAttribute('aria-label',fullscreen()?'退出全屏':'进入全屏');
  full.disabled=!request&&!fullscreen();
  full.title=full.disabled?'此浏览器不支持网页全屏':'';
 }
 async function lock(direction){
  try{if(screen.orientation?.lock&&fullscreen())await screen.orientation.lock(direction);}catch{}
  layout();
 }
 async function enter(){
  if(busy)return;
  busy=true;
  try{
   if(!fullscreen()&&request)await request.call(root);
   if(paired&&landscape)await lock('landscape');else await exit();
  }catch{}finally{busy=false;layout();}
 }
 async function exit(){
  try{screen.orientation?.unlock?.();}catch{}
  try{const close=document.exitFullscreen||document.webkitExitFullscreen;if(fullscreen()&&close)await close.call(document);}catch{}
  layout();
 }
 toggle.addEventListener('click',()=>{
  landscape=!landscape;layout();
  if(landscape)void enter();else void exit();
 });
 full.addEventListener('click',()=>{if(fullscreen())void exit();else void enter();});
 document.addEventListener('ac:paired',()=>{paired=true;landscape=true;toggle.hidden=false;full.hidden=false;layout();void enter();});
 document.addEventListener('ac:unpaired',()=>{paired=false;toggle.hidden=true;full.hidden=true;void exit();layout();});
 for(const event of ['fullscreenchange','webkitfullscreenchange'])document.addEventListener(event,()=>{layout();if(fullscreen()&&paired&&landscape)void lock('landscape');});
 window.addEventListener('resize',layout);
 screen.orientation?.addEventListener?.('change',layout);
 layout();
})();
