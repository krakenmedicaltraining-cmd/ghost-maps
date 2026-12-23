// Author-side stable references for item puzzles and optional requirements.
window.CMHItemAuthor=(()=>{
 const node=(tag,t,cls)=>{const e=document.createElement(tag);if(t!==undefined)e.textContent=t;if(cls)e.className=cls;return e};
 function bypass(source,target,locations,timeline){
  if(!timeline?.enabled||source===target||source===locations[0]?.id)return false;
  const queue=[locations[0]?.id],seen=new Set();
  while(queue.length){const id=queue.shift();if(!id||id===source||seen.has(id))continue;if(id===target)return true;seen.add(id);for(const e of timeline.edges||[])if(e.from===id&&e.to!==source)queue.push(e.to)}
  return false;
 }
 function candidates(target,locations,timeline){
  const index=locations.findIndex(p=>p.id===target.id),out=[];if(index<0)return out;
  for(let i=0;i<=index;i++){
   const p=locations[i];if(bypass(p.id,target.id,locations,timeline))continue;
   if(i<index)out.push({id:'journal:'+p.id,title:p.name||'Checkpoint journal',kind:'clue',body:p.evidence||p.name||'',source:p.name,trigger:'After solving'});
   for(const ev of p.events||[]){
    if(!['evidence unlocked','image'].includes(ev.type)||ev.condition?.decisionId||ev.condition?.choiceId||!['arrival','correct answer'].includes(ev.trigger)||i===index&&ev.trigger!=='arrival')continue;
    if(!ev.itemId)ev.itemId=crypto.randomUUID();
    out.push({id:'event:'+p.id+':'+ev.itemId,title:ev.itemTitle||ev.sender||'Collectible item',kind:ev.itemKind||(ev.type==='image'?'photograph':'clue'),body:ev.body||'',source:p.name,trigger:(ev.trigger==='arrival'?'On arrival':'After solving')+(ev.collectMode==='search'?' · Search location':ev.collectMode==='character'?' · Accept from character':'')});
   }
  }
  return out;
 }
 function validate(p,locations,timeline){
  const type=p.puzzle.type,refs=Array.isArray(p.puzzle.itemRefs)?p.puzzle.itemRefs:[],all=candidates(p,locations,timeline);
  if(type==='use item'&&refs.length!==1)throw Error('Choose exactly one item to use.');
  if(type==='combine items'&&(refs.length<2||refs.length>4))throw Error('Choose 2–4 items to combine.');
  if(refs.length>6||new Set(refs).size!==refs.length)throw Error('Select up to six distinct items.');
  if(refs.some(id=>!all.some(x=>x.id===id)))throw Error('A required item cannot be guaranteed before this checkpoint. Remove it or fix its source and route.');
  return true;
 }
 function render(parent,p,locations,timeline){
  const host=node('section');parent.append(host);
  const type=p.puzzle.type,itemPuzzle=['use item','combine items'].includes(type),limit=type==='use item'?1:type==='combine items'?4:6;
  if(!Array.isArray(p.puzzle.itemRefs))p.puzzle.itemRefs=[];
  function draw(){
   host.replaceChildren(node('h3',itemPuzzle?'Puzzle solution items':'Required inventory (optional)'));
   host.append(node('p',itemPuzzle?'Select the correct item(s). They must be available before the puzzle is solved.':'Require collected items before this puzzle can be answered. Leave empty to allow normal play.','muted'));
   const list=node('div',undefined,'item-author-list'),all=candidates(p,locations,timeline),refs=p.puzzle.itemRefs;
   host.append(node('p',refs.length+' selected · maximum '+limit,'muted'),list);
   const add=(item,missing=false)=>{const label=node('label'),box=node('input');box.type='checkbox';box.checked=refs.includes(item.id);box.disabled=!box.checked&&refs.length>=limit;const info=node('span',item.title);if(item.source)info.append(node('small',item.source+' · '+item.trigger+' · '+item.kind));label.append(box,info);box.onchange=()=>{p.puzzle.itemRefs=box.checked?[...refs,item.id]:refs.filter(id=>id!==item.id);draw()};list.append(label)};
   for(const item of all)add(item);
   for(const id of refs)if(!all.some(x=>x.id===id))add({id,title:'⚠ Unavailable item — remove or repair the source'},true);
   if(!all.length)list.append(node('p','Add an unconditional arrival collectible here, or a collectible at an earlier checkpoint. Only guaranteed routes are listed.','muted'));
   if(refs.length&&refs.some(id=>!all.some(x=>x.id===id)))host.append(node('p','Publishing will be blocked until missing requirements are fixed.','muted'));
  }
  draw();
 }
 return {candidates,validate,render,bypass};
})();