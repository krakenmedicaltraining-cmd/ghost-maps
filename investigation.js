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
 function inventoryCard(item){const card=node('article',undefined,'inv-card');card.append(node('span',labels[item.kind]||'Evidence','inv-type'),node('h4',item.title||'Evidence'));if(item.checkpoint)card.append(node('p',(item.collectMode==='character'?'Received at ':'Found at ')+item.checkpoint,'muted'));if(item.collectMode==='character'&&item.sender)card.append(node('p','Given by '+item.sender,'muted'));const details=node('details');details.className='item-inspect';details.append(node('summary','Inspect item'));if(item.body)details.append(node('p',item.body,'inv-copy'));const u=url(item.url);if(u){if(item.mediaKind==='image'){const img=node('img');img.src=u;img.alt=item.title||'Item image';img.loading='lazy';img.referrerPolicy='no-referrer';img.className='item-photo';details.append(img)}const a=node('a','Open item media');a.href=u;a.target='_blank';a.rel='noopener noreferrer';details.append(a)}if(!item.body&&!u)details.append(node('p','No additional details.','muted'));card.append(details);return card}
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
  if(activeToken!==g.token){activeToken=g.token;drafts.clear();signature='';status('')}
  const available=Array.isArray(g.inventory),items=itemList(g),people=contacts(g),board=g.caseBoard||{},finished=g.step>=g.total;
  if($('inventoryTab'))$('inventoryTab').textContent=available?'Inventory ('+items.length+')':'Evidence';
  if($('legacyJournal'))$('legacyJournal').hidden=available;
  if($('storyContacts'))$('storyContacts').hidden=available;if($('storyContactsEmpty'))$('storyContactsEmpty').hidden=available?people.length>0:!(!$('storyContacts').children.length);
  const sig=JSON.stringify([g.token,g.step,g.score,g.total,g.route,items,people,board,g.ending,g.availableItems]);if(sig===signature)return;signature=sig;renderPickups(g);
  const inv=$('inventoryHost'),dossier=$('dossierHost'),caseHost=$('caseBoardHost');
  if(inv){inv.replaceChildren();if(available){inv.append(node('p',items.length+' collected','muted'));const grid=node('div',undefined,'inv-grid');for(const item of items){const card=inventoryCard(item);if(item.id===g.lastCollectedItem)card.querySelector('details').open=true;grid.append(card)}inv.append(grid);if(!items.length)inv.append(node('p','Explore checkpoints and collect evidence.','muted'))}}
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
 return {render,refresh};
})();
