let secretToken=null,secretArchive=[],secretPending=false,secretLast=0;
async function scanSecrets(fix=null){
 if(!state?.token||secretPending||Date.now()-secretLast<4000)return;
 const token=state.token;secretPending=true;secretLast=Date.now();
 try{const cfg=window.GM_CONFIG;const res=await fetch(cfg.url.replace(/\/$/,'')+'/rest/v1/rpc/gm_secret_scan',{method:'POST',headers:await gameHeaders(),body:JSON.stringify({p_token:token,p_lat:fix?.latitude??null,p_lng:fix?.longitude??null,p_accuracy:fix?.accuracy??null})});if(!res.ok)return;const list=await res.json();if(state?.token!==token||!Array.isArray(list))return;secretToken=token;secretArchive=list;mergeSecretArchive();syncStory();presentStoryPopup();}catch(_){}finally{secretPending=false;}
}
function mergeSecretArchive(){if(!state||secretToken!==state.token)return;state.storyEvents=[...(state.storyEvents||[]).filter(e=>!e.id?.startsWith('secret:')),...secretArchive];state.inventory=[...(state.inventory||[]).filter(e=>!e.id?.startsWith('secret:')),...secretArchive.filter(e=>['image','evidence unlocked'].includes(e.type)).map(e=>({id:e.id,title:e.sender,kind:e.type==='image'?'photograph':'clue',body:e.body,url:e.url,mediaKind:e.mediaKind,checkpoint:e.checkpoint,eventId:e.id}))];}
const $=id=>document.getElementById(id), key='ghostmaps-v02-token';let state=null,busy=false,storyTimerHandle=null,storyTimerDeadline=null,storyTimerFetching=false;
const customerAuth=window.supabase?.createClient(window.GM_CONFIG.url,window.GM_CONFIG.key,{auth:{storageKey:'cmh-customer-auth'}});
async function gameHeaders(){const headers={apikey:window.GM_CONFIG.key,'Content-Type':'application/json'};if(customerAuth){const r=await customerAuth.auth.getSession();if(r.error)throw Error(r.error.message);if(r.data.session?.access_token)headers.Authorization='Bearer '+r.data.session.access_token}return headers}
function show(id){if(id!=='game'&&id!=='finish')cancelStoryTimer();if(id!=='game'){stopGPS();pauseStoryMedia();}if(id!=='game'&&id!=='finish'){closeStoryPopup();window.CMHInvestigation?.closeInspect?.()}for(const s of ['home','access','intro','game','finish']){const el=$(s);if(el)el.hidden=s!==id;}if(id!=='intro')for(const media of document.querySelectorAll('#introMedia audio,#introMedia video'))media.pause();const active=['intro','game','finish'].includes(id);document.documentElement.dataset.gameTheme=active&&state?validGameTheme(state.visualTheme):'classic';updateAccountSave(active);}
async function play(action,extra={}){if(busy)return;busy=true;try{const cfg=window.GM_CONFIG;const res=await fetch(cfg.url.replace(/\/$/,'')+'/rest/v1/rpc/gm_play',{method:'POST',headers:await gameHeaders(),body:JSON.stringify({p_action:action,...extra})});const data=await res.json();if(!res.ok)throw Error(data.message||'Connection failed');installStoryState(data);try{localStorage.setItem(key,data.token)}catch(_){}if($('intro')&&state.step===0&&(action==='start'||(action==='resume'&&!introSeen())))renderIntro();else render();}catch(e){const target=action==='start'?'error':'feedback';if(action==='resume'){show('access');$('error').textContent=e.message;}else $(target).textContent=e.message;}finally{busy=false;}}

function cancelStoryTimer(){if(storyTimerHandle!==null)clearTimeout(storyTimerHandle);storyTimerHandle=null}
function storyTimerActive(){return !!state?.token&&(!$('game').hidden||!$('finish').hidden)}
function installStoryState(data){state=data;try{if(data.accountSaved)localStorage.setItem('cmh-account-token',data.token);else if(localStorage.getItem('cmh-account-token')===data.token)localStorage.removeItem('cmh-account-token')}catch(_){}document.documentElement.dataset.gameTheme=validGameTheme(data.visualTheme);updateAccountSave(true);storyTimerDeadline=data.storyNextMs==null||!Number.isFinite(Number(data.storyNextMs))?null:Date.now()+Math.max(0,Number(data.storyNextMs))}
function updateStoryTimerNote(){const note=$('finishTimerNotice');if(note)note.hidden=storyTimerDeadline===null}
function scheduleStoryTimer(retryMs=null){
 cancelStoryTimer();updateStoryTimerNote();
 if(!storyTimerActive()||storyTimerDeadline===null)return;
 const wait=retryMs??Math.max(150,storyTimerDeadline-Date.now()+100);
 storyTimerHandle=setTimeout(pollStoryTimer,Math.min(2147483647,wait));
}
async function pollStoryTimer(){
 cancelStoryTimer();if(!storyTimerActive()||storyTimerDeadline===null)return;
 if(busy||storyTimerFetching){scheduleStoryTimer(700);return}
 const snapshot=state;storyTimerFetching=true;
 try{
  const cfg=window.GM_CONFIG,res=await fetch(cfg.url.replace(/\/$/,'')+'/rest/v1/rpc/gm_play',{method:'POST',headers:await gameHeaders(),body:JSON.stringify({p_action:'resume',p_token:snapshot.token})});
  const data=await res.json();
  if(!res.ok)throw Error(data.message||'Unable to retrieve story events');
  if(!storyTimerActive()||state!==snapshot||busy){if(state===snapshot&&storyTimerActive())scheduleStoryTimer(700);return}
  const changed=data.step!==snapshot.step||data.score!==snapshot.score||data.route?.awaitingChoice!==snapshot.route?.awaitingChoice||data.puzzle?.discovered!==snapshot.puzzle?.discovered||data.puzzle?.puzzleUI?.gateReady!==snapshot.puzzle?.puzzleUI?.gateReady||JSON.stringify(data.inventory||[])!==JSON.stringify(snapshot.inventory||[])||JSON.stringify(data.availableItems||[])!==JSON.stringify(snapshot.availableItems||[]);
  installStoryState(data);
  if(changed)render();else{syncStory();presentStoryPopup();scheduleStoryTimer()}
 }catch(e){
  if(state===snapshot&&storyTimerActive()){
   if(/access revoked|session not found|sign in to the account/i.test(e.message)){storyTimerDeadline=null;cancelStoryTimer();updateStoryTimerNote();if(!$('game').hidden)$('feedback').textContent='Game session unavailable. Resume from the portal.'}
   else scheduleStoryTimer(5000);
  }
 }finally{storyTimerFetching=false}
}
document.addEventListener('visibilitychange',()=>{if(!document.hidden&&storyTimerActive()&&storyTimerDeadline!==null)scheduleStoryTimer(storyTimerDeadline<=Date.now()?150:null)});


function validGameTheme(value){return typeof CMHGameThemes!=='undefined'&&Object.hasOwn(CMHGameThemes,value)?value:'classic'}
function updateAccountSave(active){const b=$('saveGame'),status=$('accountGameStatus');if(!b||!status)return;b.hidden=!active||!state||state.accountSaved===true;status.textContent=active&&state?.accountSaved?'Saved to your account':''}
async function saveGameToAccount(){
 if(!state||busy)return;
 try{
  const session=customerAuth?(await customerAuth.auth.getSession()).data.session:null;
  if(!session){try{localStorage.setItem(key,state.token)}catch(_){}location.href='account.html#saved-adventures';return}
  busy=true;$('saveGame').disabled=true;
  const r=await customerAuth.rpc('gm_account_games',{p_action:'claim',p_token:state.token});if(r.error)throw Error(r.error.message);state.accountSaved=true;try{localStorage.setItem('cmh-account-token',state.token)}catch(_){}updateAccountSave(true);
 }catch(e){$('accountGameStatus').textContent=e.message||'Unable to save game.'}finally{busy=false;$('saveGame').disabled=false}
}
if($('saveGame'))$('saveGame').onclick=saveGameToAccount;
const arrivalMemory=new Set();
function arrivalPopupEvent(){
 const p=state?.puzzle;if(!p||p.activation!=='gps'||p.discovered!==true||state.step>=state.total)return null;
 const seenKey='cmh-arrival-'+state.token+':'+state.step;let seen=arrivalMemory.has(seenKey);try{seen=seen||localStorage.getItem(seenKey)==='1'}catch(_){}if(seen)return null;
 return {id:'arrival:'+state.step,type:'location reached',trigger:'arrival',sender:p.title||'Location reached',checkpoint:p.location||'',body:'You have reached this location. Your mission is now unlocked.',seenKey}
}
function rememberArrival(ev){arrivalMemory.add(ev.seenKey);try{localStorage.setItem(ev.seenKey,'1')}catch(_){}}
function renderCertificate(){
 const panel=$('certificatePanel'),c=state?.certificate;if(!panel)return;panel.hidden=!c;if(!c)return;
 CMHCertificate.render($('certificatePaper'),{...c,team:c.team||state.team,adventure:c.adventure||state.adventure?.title||'Adventure'});
}
if($('printCertificate'))$('printCertificate').onclick=()=>{if(!state?.certificate)return;document.body.classList.add('print-certificate');try{window.print()}finally{document.body.classList.remove('print-certificate')}};

function introSeen(){try{return localStorage.getItem('cmh-intro-'+state.token)==='1'}catch(_){return false}}
function renderIntro(){const a=state.adventure||{},i=a.intro||{};show('intro');$('introTitle').textContent=a.title||state.title||'Your adventure awaits';$('introOrganisation').textContent=a.organisation||'CITY MYSTERY HUNT';$('introBriefing').textContent=i.briefing||a.briefing||a.description||'Your team is ready. Explore the locations, follow the clues and collect evidence to complete your adventure.';$('introTeam').textContent='Team: '+state.team;$('introMedia').replaceChildren();if(['audio','video'].includes(i.mediaType)&&typeof i.mediaUrl==='string'){try{const url=new URL(i.mediaUrl);if(url.protocol==='https:'){const media=document.createElement(i.mediaType);media.src=url.href;media.controls=true;media.preload='metadata';if(i.mediaType==='video')media.playsInline=true;$('introMedia').append(media)}}catch(_){}}}
if($('beginAdventure'))$('beginAdventure').onclick=()=>{if(!state)return;try{localStorage.setItem('cmh-intro-'+state.token,'1')}catch(_){}render()};
let hubMap=null,hubMarker=null,hubPanel='map',hubStep=null;let gpsWatch=null,gpsFix=null,gpsMarker=null,gpsAccuracy=null,gpsGeneration=0;
function gpsStatus(message){if($('gpsStatus'))$('gpsStatus').textContent=message}
function stopGPS(){gpsGeneration++;if(gpsWatch!==null){navigator.geolocation.clearWatch(gpsWatch);gpsWatch=null}gpsFix=null;if(gpsMarker){gpsMarker.remove();gpsMarker=null}if(gpsAccuracy){gpsAccuracy.remove();gpsAccuracy=null}if($('gpsToggle'))$('gpsToggle').textContent='Enable GPS';if($('gpsCentre'))$('gpsCentre').disabled=true;if($('gpsDistance'))$('gpsDistance').textContent='';gpsStatus('Location tracking off.');updateArrival();drawFog()}
function distanceMetres(a,b){const rad=n=>n*Math.PI/180,dlat=rad(b[0]-a[0]),dlon=rad(b[1]-a[1]);const h=Math.sin(dlat/2)**2+Math.cos(rad(a[0]))*Math.cos(rad(b[0]))*Math.sin(dlon/2)**2;return 12742000*Math.asin(Math.sqrt(Math.min(1,Math.max(0,h))))}
function drawGPS(){if(!gpsFix)return;scanSecrets(gpsFix);updateArrival();drawFog();const point=[gpsFix.latitude,gpsFix.longitude],accuracy=gpsFix.accuracy;if(hubMap){if(!gpsMarker){gpsMarker=L.circleMarker(point,{radius:8,color:'#fff',weight:3,fillColor:'#238aff',fillOpacity:1}).addTo(hubMap).bindTooltip('You');gpsAccuracy=L.circle(point,{radius:accuracy,color:'#238aff',weight:1,fillOpacity:.12,interactive:false}).addTo(hubMap)}else{gpsMarker.setLatLng(point);gpsAccuracy.setLatLng(point).setRadius(accuracy)}gpsMarker.bringToFront()}gpsStatus('GPS active · accuracy ±'+Math.round(accuracy)+' m'+(accuracy>50?' · weak signal':''));if($('gpsCentre'))$('gpsCentre').disabled=!hubMap;const p=state?.puzzle,lat=p?.lat??p?.latitude,lng=p?.long??p?.lng??p?.longitude;const valid=lat!=null&&lng!=null&&lat!==''&&lng!==''&&Number.isFinite(Number(lat))&&Number.isFinite(Number(lng))&&Math.abs(Number(lat))<=90&&Math.abs(Number(lng))<=180;if($('gpsDistance')){const d=valid?distanceMetres(point,[Number(lat),Number(lng)]):null;$('gpsDistance').textContent=d===null?'Objective distance unavailable: no saved coordinates.':'Objective: approximately '+(d>=1000?(d/1000).toFixed(1)+' km':Math.round(d)+' m')+' away (straight line).'}}
function startGPS(){if(!navigator.geolocation||!window.isSecureContext){gpsStatus('GPS requires a supported browser and HTTPS.');return}if(gpsWatch!==null)return;const generation=++gpsGeneration;gpsStatus('Waiting for location permission and GPS signal…');$('gpsToggle').textContent='Stop GPS';try{gpsWatch=navigator.geolocation.watchPosition(pos=>{if(generation!==gpsGeneration)return;const first=!gpsFix;gpsFix=pos.coords;drawGPS();if(first&&hubMap)hubMap.setView([gpsFix.latitude,gpsFix.longitude],16)},err=>{if(generation!==gpsGeneration)return;if(err.code===1){stopGPS();gpsStatus('Location permission denied. Enable it in browser settings to use GPS.')}else{gpsFix=null;if(gpsMarker){gpsMarker.remove();gpsMarker=null}if(gpsAccuracy){gpsAccuracy.remove();gpsAccuracy=null}$('gpsCentre').disabled=true;$('gpsDistance').textContent='';gpsStatus('GPS signal unavailable. Waiting for a new location fix…');drawFog()}},{enableHighAccuracy:true,maximumAge:5000,timeout:15000})}catch(e){stopGPS();gpsStatus('Unable to start GPS.')}} 
if($('gpsToggle'))$('gpsToggle').onclick=()=>gpsWatch===null?startGPS():stopGPS();
if($('gpsCentre'))$('gpsCentre').onclick=()=>{if(hubMap&&gpsFix)hubMap.setView([gpsFix.latitude,gpsFix.longitude],16)};
window.addEventListener('pagehide',stopGPS);
// Fog is presentation only. The existing server discovery guard still controls missions.
let fogCanvas=null,fogMarkers=[],fogMarkerKey='',fogClear=false;
function fogPoint(p){const a=p?.lat,b=p?.long;if(a==null||b==null||a===''||b==='')return null;const lat=Number(a),lng=Number(b);return Number.isFinite(lat)&&Number.isFinite(lng)&&Math.abs(lat)<=85&&Math.abs(lng)<=180?[lat,lng]:null}
function drawFog(){
 if(!hubMap)return;
 const fog=state?.fog,active=fog?.enabled===true;
 if(!fogCanvas){fogCanvas=document.createElement('canvas');fogCanvas.className='map-fog';fogCanvas.setAttribute('aria-hidden','true');const pane=hubMap.getPane('fogPane')||hubMap.createPane('fogPane');pane.style.zIndex='350';pane.style.pointerEvents='none';pane.append(fogCanvas)}
 fogCanvas.hidden=!active||fogClear;
 if(fogCanvas.hidden)return;
 const size=hubMap.getSize();if(!size.x||!size.y)return;L.DomUtil.setPosition(fogCanvas,hubMap.containerPointToLayerPoint([0,0]));
 const scale=Math.min(2,window.devicePixelRatio||1),w=size.x,h=size.y;
 fogCanvas.width=Math.round(w*scale);fogCanvas.height=Math.round(h*scale);fogCanvas.style.width=w+'px';fogCanvas.style.height=h+'px';
 const ctx=fogCanvas.getContext('2d');if(!ctx)return;
 ctx.scale(scale,scale);ctx.fillStyle='rgba(12,21,30,.63)';ctx.fillRect(0,0,w,h);ctx.globalCompositeOperation='destination-out';
 function reveal(point,metres){
  if(!point)return;
  const centre=hubMap.latLngToContainerPoint(point),east=hubMap.latLngToContainerPoint([point[0],point[1]+metres/(111320*Math.max(.087,Math.cos(point[0]*Math.PI/180)))]);
  const radius=Math.max(2,Math.min(100000,Math.abs(east.x-centre.x)));
  const gradient=ctx.createRadialGradient(centre.x,centre.y,radius*.78,centre.x,centre.y,radius);gradient.addColorStop(0,'rgba(0,0,0,1)');gradient.addColorStop(1,'rgba(0,0,0,0)');
  ctx.fillStyle=gradient;ctx.beginPath();ctx.arc(centre.x,centre.y,radius,0,Math.PI*2);ctx.fill();
 }
 for(const p of fog.revealed||[])reveal(fogPoint(p),Math.max(75,Number(p.radius)||30));
 // A temporary view around the player helps safe pedestrian navigation; never saved.
 if(gpsFix&&gpsFix.accuracy<=50)reveal(fogPoint({lat:gpsFix.latitude,long:gpsFix.longitude}),75);
 ctx.globalCompositeOperation='source-over';
}
let pickupMarkers=[],pickupMarkerKey='';
function syncPickupMarkers(){
 if(!hubMap||!window.L)return;
 const items=(state?.availableItems||[]).filter(x=>x.mode==='search'),revealed=state?.fog?.revealed||[];
 const current=state?.puzzle,locations=[...revealed];if(current?.discovered===true&&!locations.some(x=>x.step===state.step))locations.push({step:state.step,lat:current.lat??current.latitude,long:current.long??current.longitude});
 const k=JSON.stringify([state?.token,items,locations]);if(k===pickupMarkerKey)return;pickupMarkerKey=k;for(const m of pickupMarkers)m.remove();pickupMarkers=[];
 for(const loc of locations){const list=items.filter(x=>x.step===loc.step),pt=fogPoint(loc);if(!list.length||!pt)continue;const marker=L.marker(pt,{icon:L.divIcon({className:'cmh-pickup-marker',html:'<span>?</span>',iconSize:[30,30],iconAnchor:[15,-7]}),title:'Search discovered location'}).addTo(hubMap);
 const popup=document.createElement('div'),heading=document.createElement('strong');heading.textContent='Search this location';popup.append(heading);for(const item of list){const p=document.createElement('p');p.textContent=item.prompt||'A hidden digital item is nearby.';const b=document.createElement('button');b.type='button';b.textContent='Search and collect';const msg=document.createElement('p');msg.setAttribute('role','status');b.onclick=async()=>{b.disabled=true;try{await window.CMHCollectItem(item.id);hubMap.closePopup()}catch(e){msg.textContent=e.message;b.disabled=false}};popup.append(p,b,msg)}marker.bindPopup(popup);pickupMarkers.push(marker);
 }
}
function syncFog(){
 const fog=state?.fog,enabled=fog?.enabled===true,list=enabled&&Array.isArray(fog.revealed)?fog.revealed:[];
 if($('fogTools'))$('fogTools').hidden=!enabled;
 if($('fogStatus'))$('fogStatus').textContent=enabled?list.length+' revealed map locations · '+(state?.route?.enabled?'next destinations concealed':Number(fog.remaining||0)+' future objectives concealed'):'';
 if(hubMap){
  const k=JSON.stringify([state?.token,state?.step,list]);
  if(k!==fogMarkerKey){fogMarkerKey=k;for(const m of fogMarkers)m.remove();fogMarkers=[];
   for(const p of list){const pt=fogPoint(p);if(!pt||p.step===state.step)continue;
    const label=document.createElement('span');label.textContent='Visited: '+p.title;
    fogMarkers.push(L.circleMarker(pt,{radius:7,color:'#fff',weight:2,fillColor:'#398c70',fillOpacity:1}).addTo(hubMap).bindTooltip(label));
   }
  }
  drawFog();syncPickupMarkers();
 }
}
if($('fogToggle'))$('fogToggle').onclick=()=>{fogClear=!fogClear;$('fogToggle').textContent=fogClear?'Restore fog':'Show streets';$('fogToggle').setAttribute('aria-pressed',String(fogClear));drawFog()};
let arrivalCircle=null,arrivalKey='',arrivalUnlocked=false,discoveryPending=false,lastDiscoveryAttempt=0;
async function confirmDiscovery(k){if(discoveryPending||busy||Date.now()-lastDiscoveryAttempt<5000||!gpsFix)return;discoveryPending=true;lastDiscoveryAttempt=Date.now();const token=state.token,step=state.step,fix=gpsFix;try{const cfg=window.GM_CONFIG;const res=await fetch(cfg.url.replace(/\/$/,'')+'/rest/v1/rpc/gm_discover',{method:'POST',headers:await gameHeaders(),body:JSON.stringify({p_token:token,p_step:step,p_lat:fix.latitude,p_lng:fix.longitude,p_accuracy:fix.accuracy})});const result=await res.json();if(!res.ok)throw Error(result.message||'Discovery failed');if(result.discovered&&state?.token===token&&state.step===step&&!$('game').hidden){await play('resume',{p_token:token})}}catch(e){if(state?.token===token&&state.step===step)$('arrivalStatus').textContent='Discovery unavailable: '+e.message}finally{discoveryPending=false}}
function missionUnlocked(){return !state?.puzzle||state.puzzle.activation!=='gps'||arrivalUnlocked}
function updateArrival(){const p=state?.puzzle;if(!p||!$('arrivalStatus'))return;const k=state.token+':'+state.step;if(k!==arrivalKey){arrivalKey=k;lastDiscoveryAttempt=0}arrivalUnlocked=p.discovered===true;
const required=p.activation==='gps',lat=p.lat??p.latitude,lng=p.long??p.lng??p.longitude,r=Number(p.radius??30),valid=lat!=null&&lng!=null&&lat!==''&&lng!==''&&Number.isFinite(Number(lat))&&Number.isFinite(Number(lng))&&Math.abs(Number(lat))<=90&&Math.abs(Number(lng))<=180&&Number.isFinite(r)&&r>0;
if(arrivalCircle){arrivalCircle.remove();arrivalCircle=null}if(required&&valid&&hubMap)arrivalCircle=L.circle([Number(lat),Number(lng)],{radius:r,color:arrivalUnlocked?'#398c70':'#e5ba70',fillOpacity:.15,interactive:false}).addTo(hubMap);
if(required&&!arrivalUnlocked&&valid&&gpsFix&&gpsFix.accuracy<=Math.min(50,r)&&distanceMetres([gpsFix.latitude,gpsFix.longitude],[Number(lat),Number(lng)])<=r){if(!$('game').hidden)confirmDiscovery(k)}
$('arrivalStatus').textContent=state?.route?.awaitingChoice?'Checkpoint solved · choose your next route in communications':!required?'Manual checkpoint · ready to open':arrivalUnlocked?'Location discovered · mission unlocked':!valid?'Location configuration missing. Contact the adventure organiser.':!gpsFix?'Locked · enable GPS to discover this location':gpsFix.accuracy>Math.min(50,r)?'Locked · waiting for a more accurate GPS signal':'Locked · enter the '+Math.round(r)+' m arrival zone';
$('openMission').disabled=!missionUnlocked();for(const el of document.querySelectorAll('[data-panel="mission"]'))el.disabled=!missionUnlocked();if(!missionUnlocked()&&hubPanel==='mission')openPanel('map');}
function openPanel(name){if(window.CMHInvestigation&&state)CMHInvestigation.render(state);if(name==='mission'&&!missionUnlocked())name='map';if(name!==hubPanel)pauseStoryMedia();hubPanel=name;for(const el of document.querySelectorAll('.game-panel'))el.hidden=el.id!=='panel-'+name;for(const el of document.querySelectorAll('[data-panel]'))el.setAttribute('aria-pressed',String(el.dataset.panel===name));if(name==='map')requestAnimationFrame(()=>{if(hubMap)hubMap.invalidateSize()})}
function updateMap(p){if(!$('gameMap'))return;const status=$('mapStatus');const lat=p.lat??p.latitude,lng=p.long??p.lng??p.longitude;const valid=lat!=null&&lng!=null&&lat!==''&&lng!==''&&Number.isFinite(Number(lat))&&Number.isFinite(Number(lng))&&Math.abs(Number(lat))<=90&&Math.abs(Number(lng))<=180;if(!window.L){status.textContent='Interactive map unavailable. Use the external map link.';return}try{if(!hubMap){hubMap=L.map('gameMap').setView([54.5,-3],6);L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png',{maxZoom:19,attribution:'&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors'}).addTo(hubMap);hubMap.on('move zoom resize moveend zoomend',drawFog)}if(hubMarker){hubMarker.remove();hubMarker=null}if(valid){const point=[Number(lat),Number(lng)];hubMap.setView(point,16);hubMarker=L.marker(point).addTo(hubMap);const label=document.createElement('span');label.textContent=p.location||p.title;hubMarker.bindPopup(label);status.textContent='Current objective marked on map.'}else{hubMap.setView([54.5,-3],6);status.textContent='This mission has no saved map coordinates yet. Use the external map link to find its location.'}drawGPS();requestAnimationFrame(()=>hubMap.invalidateSize())}catch(e){status.textContent='Map unavailable. Use the external map link.'}}
for(const el of document.querySelectorAll('[data-panel]'))el.onclick=()=>openPanel(el.dataset.panel);
if($('openMission'))$('openMission').onclick=()=>openPanel('mission');if($('missionItems'))$('missionItems').onclick=()=>openPanel('evidence');

// Interactive story inbox. Event content comes only from the server's unlocked archive.
const storyLabels={'message':'Text message','simulated call':'Incoming call','audio':'Audio recording','image':'Photograph','video':'Video transmission','voicemail':'Voicemail','evidence unlocked':'Item collected','unknown contact':'New contact','warning':'Warning','decision':'Story decision','location reached':'Location reached'};
let storyToken='',storySignature='',storyRead=new Set(),storyPopupKey='';
function storyEvents(){return Array.isArray(state?.storyEvents)?state.storyEvents.filter(e=>e&&typeof e.id==='string'&&Object.hasOwn(storyLabels,e.type)):[]}
function storyNode(tag,txt,cls){const node=document.createElement(tag);if(txt!==undefined)node.textContent=txt;if(cls)node.className=cls;return node}
function storyURL(value){try{const u=new URL(value);return u.protocol==='https:'&&!u.username&&!u.password?u.href:null}catch(_){return null}}
function pauseStoryMedia(root=document){for(const m of root.querySelectorAll('.story-event audio,.story-event video'))m.pause();for(const f of root.querySelectorAll('.story-event iframe[data-drive-preview]'))f.src='about:blank'}
function storyReadKey(){return 'cmh-story-read-v2-'+storyToken}
function storyMediaKind(ev){if(ev.type==='simulated call')return ev.mediaKind==='video'?'video':'audio';if(['audio','voicemail'].includes(ev.type))return 'audio';if(['video','image'].includes(ev.type))return ev.type;return ['audio','video','image'].includes(ev.mediaKind)?ev.mediaKind:'link'}
function storyTypeLabel(ev){return ev.type==='simulated call'&&storyMediaKind(ev)==='video'?'Incoming video call':storyLabels[ev.type]}
function storyEventKey(ev){
 const raw=JSON.stringify([ev.id,ev.type,ev.trigger,ev.sender,ev.body,ev.url,ev.character,...((ev.type==='simulated call'&&storyMediaKind(ev)==='video'||!['simulated call','audio','voicemail','image','video'].includes(ev.type)&&storyMediaKind(ev)!=='link')?[storyMediaKind(ev)]:[])]);
 let hash=2166136261;for(let i=0;i<raw.length;i++){hash=Math.imul(hash^raw.charCodeAt(i),16777619)}
 return ev.id+':'+(hash>>>0).toString(36)
}
function storyIsRead(ev){return ev.type==='decision'?!!ev.selectedChoice:storyRead.has(storyEventKey(ev))}
function markStoryRead(id){const ev=storyEvents().find(e=>e.id===id);if(!ev)return;storyRead.add(storyEventKey(ev));try{localStorage.setItem(storyReadKey(),JSON.stringify([...storyRead]))}catch(_){}updateStoryNotice()}
function updateStoryNotice(){
 const events=storyEvents(),unread=events.filter(e=>!storyIsRead(e)),call=unread.find(e=>e.type==='simulated call');
 if($('storyNotice')){$('storyNotice').hidden=!unread.length;$('storyNoticeText').textContent=call?'Incoming fictional call from '+call.sender:unread.length+' new '+(unread.length===1?'transmission':'transmissions');$('storyNoticeOpen').textContent=call?'View call':'Open communications'}
 const label=$('storyCommsTab');if(label)label.textContent='Comms'+(unread.length?' ('+unread.length+')':'');
 if($('finishStoryTitle'))$('finishStoryTitle').textContent='Story archive'+(unread.length?' · '+unread.length+' unread':'');
 for(const card of document.querySelectorAll('[data-story-id]')){const read=events.some(e=>e.id===card.dataset.storyId&&storyIsRead(e));card.classList.toggle('story-unread',!read);const flag=card.querySelector('.story-flag');if(flag)flag.textContent=read?'Read':'New'}
}
function playStoryRecording(media,status){
 try{const playing=media.play();if(playing&&typeof playing.catch==='function')playing.catch(()=>{status.textContent='Tap Play to start the recording.'})}catch(_){status.textContent='Tap Play to start the recording.'}
}
function storyMedia(ev,parent,{autoplay=false}={}){
 const url=storyURL(ev.url);if(!url)return;
 const kind=storyMediaKind(ev),tag=kind==='image'?'img':kind==='link'?null:kind;
 const drive=StoryMediaLinks.driveFile(url);
 if(drive){parent.append(storyNode('p','Google Drive recording — tap Play in the preview. If it does not load, open the file below.','muted'));StoryMediaLinks.embed(parent,drive,kind)}
 else if(tag){
  const media=storyNode(tag),status=storyNode('p','','muted story-media-status');
  status.setAttribute('aria-live','polite');
  if(tag==='img'){media.alt='Evidence from '+ev.sender;media.loading='lazy'}else{media.preload='metadata';media.controls=true;if(tag==='video')media.playsInline=true;media.addEventListener('playing',()=>status.textContent='');}
  media.addEventListener('error',()=>status.textContent='Media could not be played. Try opening the file below or reading the transcript.');
  media.src=url;parent.append(media,status);
  if(autoplay&&tag!=='img')playStoryRecording(media,status);
 }
 const link=storyNode('a','Open media in new tab');link.href=drive?.view||url;link.target='_blank';link.rel='noopener noreferrer';parent.append(link);
}
async function chooseStoryOption(ev,choice,controls,status){
 if(busy){status.textContent='Please wait for the current game action to finish.';return}
 busy=true;const token=state?.token;const buttons=Array.from(controls.querySelectorAll('button'));buttons.forEach(b=>b.disabled=true);status.textContent='Saving your decision…';
 try{
  const cfg=window.GM_CONFIG,res=await fetch(cfg.url.replace(/\/$/,'')+'/rest/v1/rpc/gm_story_choose',{method:'POST',headers:await gameHeaders(),body:JSON.stringify({p_token:token,p_decision_id:ev.decisionId,p_choice_id:choice.id})});
  const data=await res.json();if(!res.ok)throw Error(data.message||'Unable to save decision');if(state?.token!==token)return;
  installStoryState(data);closeStoryPopup();render();
 }catch(e){status.textContent=e.message||'Connection failed. Try again.';buttons.forEach(b=>b.disabled=false)}finally{busy=false}
}
function storyDecisionControls(ev,parent){
 const wrap=storyNode('div',undefined,'story-choice-options'),status=storyNode('p','','muted');status.setAttribute('aria-live','polite');parent.append(wrap,status);
 if(ev.selectedChoice){wrap.append(storyNode('p','Your team chose: '+(ev.selectedLabel||ev.choices?.find(c=>c.id===ev.selectedChoice)?.label||'Saved choice'),'story-choice-selected'));return}
 wrap.append(storyNode('p','Choose carefully. Your team can only make this decision once.','muted'));
 const options=Array.isArray(ev.choices)?ev.choices:[];
 for(const c of options){const b=storyNode('button',c.label||'Choose','story-choice-button');b.type='button';b.onclick=()=>{if(confirm('Choose “'+c.label+'”? This decision cannot be changed.'))chooseStoryOption(ev,c,wrap,status)};wrap.append(b)}
 if(!options.length)status.textContent='No choices are available. Contact your organiser.';
}
function storyCard(ev){
 const card=storyNode('article',undefined,'story-event');card.dataset.storyId=ev.id;
 const tag=storyNode('div',storyTypeLabel(ev)+' · '+ev.checkpoint,'eyebrow');const flag=storyNode('span','New','story-flag');tag.append(' ',flag);
 const sender=storyNode('h3',ev.sender||'Unknown'),body=storyNode('div',undefined,'story-body');body.hidden=true;
 if(ev.type==='decision'){body.hidden=false;if(ev.body)body.append(storyNode('p',ev.body,'story-text'));storyDecisionControls(ev,body);card.append(tag,sender,body);return card}
 const actions=storyNode('div',undefined,'story-actions'),open=storyNode('button',ev.type==='simulated call'?(storyIsRead(ev)?'Replay call':'Answer call'):'Open transmission');
 open.type='button';let built=false;
 function reveal(){if(!built){if(ev.type==='simulated call')body.append(storyNode('p','Simulated call · fictional game content','muted'));if(ev.body)body.append(storyNode('p',ev.body,'story-text'));storyMedia(ev,body,{autoplay:ev.type==='simulated call'});built=true}else if(StoryMediaLinks.driveFile(ev.url)){const frame=body.querySelector('iframe[data-drive-preview]');if(frame)frame.src=frame.dataset.drivePreview}else if(ev.type==='simulated call'){const media=body.querySelector('audio,video'),status=body.querySelector('.story-media-status');if(media&&status){media.currentTime=0;playStoryRecording(media,status)}}body.hidden=false;open.textContent='Close';markStoryRead(ev.id)}
 open.onclick=()=>{if(body.hidden)reveal();else{pauseStoryMedia(card);body.hidden=true;open.textContent=ev.type==='simulated call'?'Replay call':'Open transmission'}};
 actions.append(open);
 if(ev.type==='simulated call'){const decline=storyNode('button','Decline','secondary');decline.type='button';decline.onclick=()=>{pauseStoryMedia(card);body.hidden=true;open.textContent='Replay call';markStoryRead(ev.id);decline.hidden=true};actions.append(decline)}
 card.append(tag,sender,actions,body);return card
}
function syncStory(){
 if(!state)return;
 if(storyToken!==state.token){closeStoryPopup();storyToken=state.token;storySignature='';storyRead=new Set();try{const saved=JSON.parse(localStorage.getItem(storyReadKey())||'[]');if(Array.isArray(saved))storyRead=new Set(saved.filter(x=>typeof x==='string'))}catch(_){}}
 const evs=storyEvents(),sig=JSON.stringify(evs);
 if(sig!==storySignature){
  storySignature=sig;
  for(const [id,list] of [['storyInbox',evs],['finishStoryInbox',evs],['storyEvidence',evs.filter(e=>e.type==='evidence unlocked'||e.type==='image')]]){
   const host=$(id);if(!host)continue;pauseStoryMedia(host);host.replaceChildren(...[...list].reverse().map(storyCard));
  }
  if($('storyEmpty')){$('storyEmpty').hidden=evs.length>0;$('storyEmpty').textContent=Array.isArray(state.storyEvents)?'No transmissions received yet.':'Story delivery unavailable. Contact the adventure organiser.';}
  if($('finishStory'))$('finishStory').hidden=!evs.length;
  const chars=new Map();for(const e of evs){const c=e.character;if(c&&c.id&&c.name)chars.set(c.id,c);else if(e.sender&&e.type==='unknown contact')chars.set('sender:'+e.sender,{name:e.sender})}
  const host=$('storyContacts');if(host){host.replaceChildren();for(const c of chars.values()){const tile=storyNode('article',undefined,'story-contact');const url=storyURL(c.avatar);if(url){const img=storyNode('img');img.src=url;img.alt='';img.loading='lazy';tile.append(img)}const info=storyNode('div');info.append(storyNode('h3',c.name));if(c.role)info.append(storyNode('p',c.role,'muted'));tile.append(info);host.append(tile)}}
  if($('storyContactsEmpty'))$('storyContactsEmpty').hidden=chars.size>0;
 }
 updateStoryNotice();
 if(window.CMHInvestigation)CMHInvestigation.render(state);
}
// Modal delivery queue, derived from the same server archive as the Comms tab.
function closeStoryPopup(){
 const d=$('storyPopup');if(!d)return;
 for(const m of d.querySelectorAll('audio,video'))m.pause();for(const f of d.querySelectorAll('iframe[data-drive-preview]'))f.src='about:blank';
 if(d.open){if(typeof d.close==='function')d.close();else d.removeAttribute('open')}
 $('storyPopupContent').replaceChildren();storyPopupKey='';
}
function presentStoryPopup(){
 const d=$('storyPopup');if(!d||!state||($('game').hidden&&$('finish').hidden))return;
 const unread=storyEvents().filter(e=>!storyIsRead(e)),arrival=arrivalPopupEvent();if(arrival)unread.unshift(arrival);const ev=unread.find(e=>storyEventKey(e)===storyPopupKey)||unread[0];
 if(!ev){closeStoryPopup();return}
 const eventKey=storyEventKey(ev);
 if(d.open&&storyPopupKey===eventKey){$('storyPopupQueue').textContent=unread.length>1?unread.length+' transmissions waiting':'';return}
 // Replace content only when the current event changes; GPS refreshes never restart media.
 closeStoryPopup();pauseStoryMedia();storyPopupKey=eventKey;
 $('storyPopupType').textContent=storyTypeLabel(ev);$('storyPopupQueue').textContent=unread.length>1?unread.length+' transmissions waiting':'';
 $('storyPopupSender').textContent=ev.sender||'Unknown';$('storyPopupCheckpoint').textContent=ev.checkpoint||'';
 const host=$('storyPopupContent'),actions=$('storyPopupActions');actions.replaceChildren();
 const isCall=ev.type==='simulated call';
 $('storyPopupNote').textContent=ev.type==='location reached'?'GPS location verified.':'Saved in your investigation’s communications history.';
 d.dataset.kind=isCall?'call':ev.type==='warning'?'warning':ev.type==='decision'?'decision':ev.type==='location reached'?'arrival':'transmission';
 const portrait=storyURL(ev.character?.avatar),img=$('storyPopupAvatar');img.hidden=!portrait;if(portrait)img.src=portrait;else img.removeAttribute('src');
 function finish(){if(ev.type==='location reached'){rememberArrival(ev);closeStoryPopup();if(!$('game').hidden)openPanel('mission')}else{markStoryRead(ev.id);closeStoryPopup()}presentStoryPopup()}
 function button(label,fn,secondary=false){const b=storyNode('button',label,secondary?'secondary':'');b.type='button';b.onclick=fn;actions.append(b);return b}
 function reveal(autoplay=false){host.replaceChildren();if(ev.body)host.append(storyNode('p',ev.body,'story-text'));if(['evidence unlocked','image'].includes(ev.type))host.append(storyNode('p','Added to inventory'+(ev.itemTitle?': '+ev.itemTitle:''),'muted'));storyMedia(ev,host,{autoplay});if(!ev.body&&!storyURL(ev.url))host.append(storyNode('p','No additional message.','muted'))}
 if(ev.type==='decision'){if(ev.body)host.append(storyNode('p',ev.body,'story-text'));storyDecisionControls(ev,host)}
 else if(isCall){host.append(storyNode('p',storyMediaKind(ev)==='video'?'Incoming simulated video call':'Incoming simulated call','story-incoming'),storyNode('p','Answer to hear or read the transmission.','muted'));button('Answer call',()=>{reveal(true);actions.replaceChildren();button('End call',finish).focus()});button('Decline',finish,true)}
 else{reveal();button(ev.type==='location reached'?'Open mission':unread.length>1?'Continue to next message':'Continue adventure',finish)}
 if(typeof d.showModal==='function')d.showModal();else d.setAttribute('open','');
 d.querySelector('button')?.focus();
}
if($('storyPopup'))$('storyPopup').addEventListener('cancel',e=>e.preventDefault());
if($('storyNoticeOpen'))$('storyNoticeOpen').onclick=()=>{presentStoryPopup();if(!$('storyPopup')?.open)openPanel('comms')};

let interactivePuzzleControl=null;
function render(){mergeSecretArchive();scanSecrets();syncStory();if(state.step>=state.total){show('finish');$('result').textContent=state.team+' completed the adventure'+(state.route?.enabled?' · '+state.route.completed+' checkpoints solved':'');$('score').textContent=`Score: ${state.score} / ${(state.route?.enabled?state.route.completed:state.total)*100}`;renderCertificate();if(window.CMHInvestigation)CMHInvestigation.render(state);presentStoryPopup();scheduleStoryTimer();return;}show('game');presentStoryPopup();const p=state.puzzle;const title=state.adventure?.title||state.title||'Adventure';document.title=title+' | City Mystery Hunt';$('status').textContent=state.route?.enabled?`${state.team} · ${state.route.completed} checkpoints solved`:`${state.team} · Investigation ${state.step+1} of ${state.total}`;$('progress').hidden=!!state.route?.enabled;$('progress').max=state.total;$('progress').value=state.step;for(const k of ['title','story','question'])$(k).textContent=p[k];$('location').textContent='Suggested location: '+p.location;$('map').href='https://www.openstreetmap.org/search?query='+encodeURIComponent([p.location,state.adventure?.town||state.town].filter(Boolean).join(', '));$('answer').value='';const pending=!!state.route?.awaitingChoice,visit=p.visitOnly===true,options=Array.isArray(p.answerOptions)?p.answerOptions:[],hasOptions=options.length>0;const choice=$('answerChoice'),inputLabel=$('answerTextLabel'),choiceLabel=$('answerChoiceLabel'),submit=$('answerForm').querySelector('button');inputLabel.hidden=visit||hasOptions;$('answer').required=!visit&&!hasOptions;$('answer').disabled=pending||visit||hasOptions;choiceLabel.hidden=!hasOptions;choice.replaceChildren(new Option('Select an answer',''),...options.map(o=>new Option(o,o)));choice.required=hasOptions;choice.disabled=pending||!hasOptions;submit.textContent=visit?'Confirm visit':hasOptions?'Submit selection':'Submit evidence';const gateBlocked=p.puzzleUI?.gateReady===false;const gateNote=$('itemGateNotice');gateNote.hidden=!p.puzzleUI?.gateCount;gateNote.textContent=gateBlocked?'Locked — collect the '+p.puzzleUI.gateCount+' required items before solving this mission.':'Required items collected — puzzle unlocked.';submit.disabled=pending||gateBlocked;interactivePuzzleControl=window.CMHPuzzles?.mount($('interactivePuzzle'),p.puzzleUI,options,pending||gateBlocked,state.inventory)||null;if(interactivePuzzleControl){inputLabel.hidden=true;$('answer').required=false;$('answer').disabled=true;choiceLabel.hidden=true;choice.required=false;choice.disabled=true;submit.textContent=p.puzzleUI.type==='suspect accusation'?'Submit accusation':p.puzzleUI.type==='use item'?'Use selected item':p.puzzleUI.type==='combine items'?'Combine selected items':['numeric lock','word lock','symbol lock'].includes(p.puzzleUI.type)?'Unlock':'Check solution';}if(gateBlocked){$('answer').disabled=true;choice.disabled=true;}$('hint').disabled=pending||visit||gateBlocked;$('hint').hidden=visit;$('feedback').textContent=pending?'Checkpoint solved. Make your route decision in Communications.':state.message;$('journal').replaceChildren(...state.journal.map(v=>{const li=document.createElement('li');li.textContent=v;return li;}));if($('gameTitle')){$('gameTitle').textContent=title;$('objectiveTitle').textContent=p.title;$('objectiveLocation').textContent=p.location;$('evidenceEmpty').hidden=state.journal.length>0;const step=state.token+':'+state.step;if(step!==hubStep){hubStep=step;openPanel('map');updateMap(p);updateArrival()}else {updateArrival();openPanel(hubPanel)}syncFog()}presentStoryPopup();scheduleStoryTimer()}
$('open').onclick=()=>show('access');$('resume').onclick=()=>{const token=localStorage.getItem(key);if(token)play('resume',{p_token:token});else show('access');};$('accessForm').onsubmit=e=>{e.preventDefault();play('start',{p_code:$('code').value,p_team:$('team').value});};$('hint').onclick=()=>!state?.route?.awaitingChoice&&state?.puzzle?.puzzleUI?.gateReady!==false&&missionUnlocked()&&play('hint',{p_token:state.token,p_step:state.step});$('answerForm').onsubmit=e=>{e.preventDefault();if(!missionUnlocked()||state?.route?.awaitingChoice||state?.puzzle?.puzzleUI?.gateReady===false)return;const answer=interactivePuzzleControl?interactivePuzzleControl.read():state.puzzle?.visitOnly?'visited':Array.isArray(state.puzzle?.answerOptions)&&state.puzzle.answerOptions.length?$('answerChoice').value:$('answer').value;if(answer==null||String(answer).trim()===''){$('feedback').textContent='Complete the puzzle before submitting.';return}play('answer',{p_token:state.token,p_step:state.step,p_answer:answer});};$('reset').onclick=()=>show('home');

const resumeToken=sessionStorage.getItem('cmh-resume-token');if(resumeToken){sessionStorage.removeItem('cmh-resume-token');play('resume',{p_token:resumeToken})}
const launchCode=sessionStorage.getItem('cmh-launch-code');if(launchCode&&!resumeToken){sessionStorage.removeItem('cmh-launch-code');$('code').value=launchCode;show('access');}


window.CMHCollectItem=async(id)=>{
 if(!state?.token||busy)throw Error('Please wait for the current game action.');
 const token=state.token;busy=true;
 try{const cfg=window.GM_CONFIG,res=await fetch(cfg.url.replace(/\/$/,'')+'/rest/v1/rpc/gm_play',{method:'POST',headers:await gameHeaders(),body:JSON.stringify({p_action:'collect',p_token:token,p_answer:id})});const data=await res.json();if(!res.ok)throw Error(data.message||'Unable to collect this item');if(state?.token!==token)return;installStoryState({...data,lastCollectedItem:id});render();if(state.step<state.total)openPanel('evidence');}
 finally{busy=false}
};

window.CMHInvestigationSave=async(token,kind,id,entry)=>{if(busy||!state||state.token!==token)throw Error('Please wait for the current game action or reopen your adventure.');busy=true;try{const res=await fetch(window.GM_CONFIG.url.replace(/\/$/,'')+'/rest/v1/rpc/gm_case_board',{method:'POST',headers:await gameHeaders(),body:JSON.stringify({p_token:token,p_kind:kind,p_id:id,p_note:entry.note,p_link:entry.link,p_status:entry.status})});const data=await res.json();if(!res.ok)throw Error(data.message||'Could not save your investigation');if(state?.token===token){state={...state,caseBoard:data};CMHInvestigation.render(state);scheduleStoryTimer()}}finally{busy=false}};
