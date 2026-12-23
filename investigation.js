// v0.12. Inventory is a projection of unlocked server evidence, never the creator draft.
window.CMHInvestigation=(()=>{
 const $=id=>document.getElementById(id),labels={clue:'Clue',object:'Object',document:'Document',photograph:'Photograph',recording:'Recording',key:'Key',artefact:'Artefact',tool:'Tool',equipment:'Equipment',ingredient:'Ingredient',charm:'Charm',token:'Token',map:'Map'};
 let current=null,signature='',activeToken='',saving=false;const drafts=new Map();
 const own=(o,k)=>o&&Object.hasOwn(o,k)?o[k]:null;
 function node(tag,text,cls){const n=document.createElement(tag);if(text!==undefined)n.textContent=text;if(cls)n.className=cls;return n}
 function contacts(g){const map=new Map();for(const e of g.storyEvents||[]){const c=e.character;if(c?.id&&c.name)map.set(c.id,c);else if(e.type==='unknown contact'&&e.sender)map.set('sender:'+e.sender,{name:e.sender,category:'contact'})}return [...map.values()]}
 function itemList(g){return Array.isArray(g.inventory)?g.inventory:[]}
 function titleFor(c){return c.name||'Unknown contact'}
 function url(v){try{const u=new URL(v);return u.protocol==='https:'&&!u.username&&!u.password?u.href:null}catch(_){return null}}
 function noteField(parent,label,value,onInput){const l=node('label',label),n=node('textarea');n.rows=3;n.maxLength=2000;n.value=value||'';n.oninput=()=>onInput(n.value);l.append(n);parent.append(l);return n}
 function selectField(parent,label,opts,value,onChange){const l=node('label',label),s=node('select');for(const [v,t] of opts)s.add(new Option(t,v));s.value=value||'';s.onchange=()=>onChange(s.value);l.append(s);parent.append(l);return s}

 const symbols={clue:'🔎',object:'📦',document:'📜',photograph:'📷',recording:'🎙️',key:'🗝️',artefact:'🏺',tool:'🛠️',equipment:'🎒',ingredient:'🧪',charm:'🔮',token:'🪙',map:'🗺️'};
 let galleryFilters={},inspectId=null;
 function sourceText(item){return [item.collectMode==='character'&&item.sender?'Given by '+item.sender:'',item.checkpoint?'Found at '+item.checkpoint:''].filter(Boolean).join(' · ')}
 function itemArt(item){
  const art=node('div',undefined,'item-art'),fallback=node('span',symbols[item.kind]||'◈','item-fallback');fallback.setAttribute('aria-hidden','true');art.append(fallback);
  const src=url(item.thumbnail)||(item.mediaKind==='image'?url(item.url):null);
  if(src){const img=node('img');img.alt='';img.loading='lazy';img.referrerPolicy='no-referrer';img.onload=()=>{fallback.hidden=true};img.onerror=()=>{img.remove();fallback.hidden=false};img.src=src;art.append(img)}return art;
 }
 function closeInspect(){const d=$('itemInspectDialog');inspectId=null;if(d?.open)d.close()}
 function openInspect(item){
  const d=$('itemInspectDialog'),host=$('itemInspectContent');if(!d||!host)return;inspectId=item.id;$('itemInspectTitle').textContent=item.title||'Collected item';host.replaceChildren(itemArt(item),node('p',labels[item.kind]||'Item','inv-type'));if(sourceText(item))host.append(node('p',sourceText(item),'muted'));
  const body=node('div',undefined,'item-secret');body.append(node('h3','Item contents'));if(item.body)body.append(node('p',item.body,'inv-copy'));const u=url(item.url);if(u){const a=node('a','Open attached media');a.href=u;a.target='_blank';a.rel='noopener noreferrer';body.append(a);if(item.mediaKind==='image'&&u!==url(item.thumbnail)){const img=node('img');img.src=u;img.alt=item.title||'Attached clue';img.loading='lazy';img.referrerPolicy='no-referrer';img.className='item-photo';body.append(img)}}if(!item.body&&!u)body.append(node('p','No additional clue details.','muted'));host.append(body);
  if(!d.open)d.showModal();
 }
 const inspector=$('itemInspectDialog');if(inspector){$('closeItemInspect').onclick=closeInspect;inspector.addEventListener('close',()=>{inspectId=null;$('itemInspectContent').replaceChildren()})}
 function inventoryCard(item){const card=node('article',undefined,'inv-card item-note-card');const art=itemArt(item);card.append(art,node('span',labels[item.kind]||'Item','inv-type'),node('h4',item.title||'Collected item'));if(sourceText(item))card.append(node('p',sourceText(item),'muted'));const b=node('button','Inspect item');b.type='button';b.onclick=()=>openInspect(item);card.append(b);return card}
 function gallery(host,g,items){
  if(!host)return;host.replaceChildren();const key=host.id,filters=galleryFilters[key]||{q:'',kind:''};galleryFilters[key]=filters;
  if(!items.length){host.append(node('p','No items collected yet. Explore locations and accept items from characters.','muted'));return}
  const tools=node('div',undefined,'item-gallery-tools'),search=node('input');search.type='search';search.placeholder='Search collected items';search.setAttribute('aria-label','Search collected items');search.value=filters.q;const type=node('select');type.setAttribute('aria-label','Filter item type');type.append(new Option('All item types',''));for(const kind of new Set(items.map(x=>x.kind||'clue')))type.append(new Option(labels[kind]||kind,kind));type.value=filters.kind;if(type.value!==filters.kind)filters.kind='';tools.append(search,type);const count=node('p','','muted'),grid=node('div',undefined,'item-gallery');host.append(tools,count,grid);
  function draw(){const q=filters.q.trim().toLowerCase(),rows=items.filter(x=>(!filters.kind||(x.kind||'clue')===filters.kind)&&(!q||[x.title,x.checkpoint,x.sender,labels[x.kind]].filter(Boolean).join(' ').toLowerCase().includes(q)));count.textContent=rows.length+' of '+items.length+' items collected';grid.replaceChildren();for(const item of rows){const b=node('button',undefined,'item-tile');b.type='button';b.append(itemArt(item));const meta=node('div',undefined,'item-tile-meta');meta.append(node('small',labels[item.kind]||'Item'),node('strong',item.title||'Collected item'));if(item.checkpoint)meta.append(node('span',item.checkpoint));if(item.id===g.lastCollectedItem){b.classList.add('item-new');meta.append(node('small','Just collected','item-new-label'))}b.append(meta);b.onclick=()=>openInspect(item);grid.append(b)}if(!rows.length)grid.append(node('p','No items match your search.','muted'))}
  search.oninput=()=>{filters.q=search.value;draw()};type.onchange=()=>{filters.kind=type.value;draw()};draw();
 }

 function pickupCard(item){const card=node('article',undefined,'pickup-card');const portrait=item.mode==='character'&&url(item.avatar);if(portrait){const img=node('img');img.src=portrait;img.alt='';img.className='inv-portrait';img.referrerPolicy='no-referrer';card.append(img)}card.append(node('span',item.mode==='character'?'CHARACTER HANDOVER':'SEARCH LOCATION','inv-type'),node('h4',item.mode==='character'?(item.sender||'Contact'):'Search '+(item.checkpoint||'location')));if(item.mode==='character')card.append(node('p',item.checkpoint||'','muted'));card.append(node('p',item.prompt||(item.mode==='character'?'This character has something for you.':'Something is hidden at this location. Look for a digital clue.')));const b=node('button',item.mode==='character'?'Accept item':'Search and collect');b.type='button';const status=node('p','','muted');status.setAttribute('role','status');b.onclick=async()=>{b.disabled=true;status.textContent='Collecting…';try{await window.CMHCollectItem(item.id)}catch(e){status.textContent=e.message||'Unable to collect. Try again.';b.disabled=false}};card.append(b,status);return card}
 function renderPickups(g){const all=Array.isArray(g.availableItems)?g.availableItems:[];for(const [id,items,title] of [['mapPickups',all.filter(x=>x.mode==='search'),'Search discovered locations'],['missionPickups',all,'Available items'],['contactPickups',all.filter(x=>x.mode==='character'),'Character handovers'],['finishPickups',all,'Uncollected items']]){const host=$(id);if(!host)continue;host.hidden=!items.length;host.replaceChildren();if(items.length){host.append(node('h3',title));const grid=node('div',undefined,'inv-grid');for(const item of items)grid.append(pickupCard(item));host.append(grid)}}}

 function contactCard(c){const card=node('article',undefined,'inv-card');const pic=url(c.avatar);if(pic){const img=node('img');img.src=pic;img.loading='lazy';img.alt='';img.className='inv-portrait';card.append(img)}card.append(node('span',c.category==='suspect'?'Suspect':c.category==='witness'?'Witness':'Contact','inv-type'),node('h4',titleFor(c)));if(c.role)card.append(node('p',c.role,'muted'));if(c.dossier)card.append(node('p',c.dossier,'inv-copy'));if(c.alibi)card.append(node('h5','Statement / alibi'),node('p',c.alibi,'inv-copy'));return card}
 function status(text){if($('caseBoardStatus'))$('caseBoardStatus').textContent=text}
 function form(card,kind,id,entry,people){
  const key=kind+':'+id;const value=drafts.get(key)||{...entry};const changed=(k,v)=>{value[k]=v;drafts.set(key,value)};
  if(kind==='item'){selectField(card,'Link evidence to a contact',[['','No connection'],...people.filter(c=>c.id).map(c=>[c.id,titleFor(c)])],value.link||'',v=>changed('link',v));}
  else selectField(card,'Your assessment',[['unreviewed','Not reviewed'],['person of interest','Person of interest'],['cleared','Cleared']],value.status||'unreviewed',v=>changed('status',v));
  noteField(card,'Your notes',value.note,v=>changed('note',v));
  const b=node('button','Save to case board');b.type='button';b.onclick=async()=>{
   if(saving)return;const token=current?.token;saving=true;b.disabled=true;status('Saving…');
   try{await window.CMHInvestigationSave(token,kind,id,{note:value.note||'',link:value.link||'',status:value.status||'unreviewed'});if(current?.token===token){drafts.delete(key);signature='';render(current);status('Saved to your adventure.')}}
   catch(e){if(current?.token===token)status(e.message||'Unable to save. Please try again.')}finally{saving=false;b.disabled=false}
  };card.append(b)
 }
 function render(g){
  if(!g)return;current=g;
  if(activeToken!==g.token){activeToken=g.token;drafts.clear();galleryFilters={};closeInspect();signature='';status('')}
  const available=Array.isArray(g.inventory),items=itemList(g),people=contacts(g),board=g.caseBoard||{},finished=g.step>=g.total;
  if($('inventoryTab'))$('inventoryTab').textContent=available?'Items ('+items.length+')':'Evidence';
  if($('legacyJournal'))$('legacyJournal').hidden=available;
  if($('storyContacts'))$('storyContacts').hidden=available;if($('storyContactsEmpty'))$('storyContactsEmpty').hidden=available?people.length>0:!(!$('storyContacts').children.length);
  const sig=JSON.stringify([g.token,g.step,g.score,g.total,g.route,items,people,board,g.ending,g.availableItems]);if(sig===signature)return;signature=sig;renderPickups(g);
  const inv=$('inventoryHost'),dossier=$('dossierHost'),caseHost=$('caseBoardHost');
  if(inv){inv.replaceChildren();if(available)gallery(inv,g,items)}const finishedGallery=$('finishInventory');if(finishedGallery){finishedGallery.hidden=!(finished&&available);if(!finishedGallery.hidden)gallery($('finishInventoryHost'),g,items)}if(inspectId&&!items.some(x=>x.id===inspectId))closeInspect();
  if(dossier){dossier.replaceChildren();if(available){const grid=node('div',undefined,'inv-grid');for(const c of people)grid.append(contactCard(c));dossier.append(grid)}}
  if(caseHost){caseHost.replaceChildren();if(!available){caseHost.append(node('p','The investigation update requires the v0.12 database migration.'));}else{
   const grid=node('div',undefined,'inv-grid');for(const item of items){const card=inventoryCard(item);form(card,'item',item.id,own(board.items,item.id)||{},people);grid.append(card)}
   for(const c of people.filter(c=>c.id)){const card=contactCard(c);form(card,'contact',c.id,own(board.contacts,c.id)||{},people);grid.append(card)}
   caseHost.append(grid);if(!grid.children.length)caseHost.append(node('p','Collect evidence or discover a contact to start your investigation.','muted'));
  }}
  const ending=$('endingHost');if(ending){ending.hidden=!(finished&&g.ending);ending.replaceChildren();if(!ending.hidden){ending.append(node('h3',g.ending.title||'Adventure complete'));if(g.ending.body)ending.append(node('p',g.ending.body,'inv-copy'))}}
  const achievements=$('achievementHost');if(achievements){achievements.replaceChildren();if(finished&&available){const completed=g.route?.enabled?g.route.completed:g.total;achievements.append(node('h3','Adventure statistics'),node('p',completed+' checkpoints solved · '+items.length+' items · '+people.length+' contacts · '+g.score+' points'));const badges=node('div',undefined,'inv-badges');for(const [earned,label] of [[true,'Adventure complete'],[items.length>=3,'Evidence collector'],[people.length>=2,'Network builder'],[completed>0&&g.score===100*completed,'Perfect score']])if(earned)badges.append(node('span',label,'inv-type'));achievements.append(badges)}}
  const summary=$('finishInvestigation');if(summary){summary.replaceChildren();if(finished&&available){for(const item of items){const card=inventoryCard(item),v=own(board.items,item.id);if(v?.link){const c=people.find(x=>x.id===v.link);if(c)card.append(node('p','Linked to '+titleFor(c)))}if(v?.note)card.append(node('p',v.note,'inv-copy'));summary.append(card)}for(const c of people){const card=contactCard(c),v=own(board.contacts,c.id);if(v?.status)card.append(node('p','Assessment: '+v.status));if(v?.note)card.append(node('p',v.note,'inv-copy'));summary.append(card)}}}
 }
 function refresh(g){signature='';render(g)}
 return {render,refresh,closeInspect};
})();
