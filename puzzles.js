// Shared interactive puzzle controls for live games and creator preview.
window.CMHPuzzles=(()=>{
 const symbolNames=['sun','moon','star','key','eye','crown','heart','diamond'];
 const glyphs=['☀','☾','★','⚿','◉','♛','♥','◆'];
 const lines=v=>String(v||'').split(/\r?\n/).map(v=>v.trim()).filter(Boolean);
 const distinct=a=>new Set(a.map(x=>x.toLowerCase())).size===a.length;
 const validLabels=(a,min,max)=>a.length>=min&&a.length<=max&&distinct(a)&&a.every(x=>x.length<=160);
 const TYPES=['text','numeric lock','word lock','symbol lock','cipher','observation','multiple choice','sequence','matching pairs','suspect accusation','use item','combine items','visit'];
 function compileDraft(p){
  const typ=p.type||'text',raw=lines(p.answer),options=lines(p.options),answers=raw.map(x=>x.toLowerCase());let ui={};
  const refs=Array.isArray(p.itemRefs)?p.itemRefs:[];if(refs.length>6||new Set(refs).size!==refs.length)throw Error('Select up to six distinct items.');
  if(['use item','combine items'].includes(typ)){if(typ==='use item'&&refs.length!==1||typ==='combine items'&&(refs.length<2||refs.length>4))throw Error(typ==='use item'?'Select exactly one item.':'Select 2–4 items to combine.');return {ui:{type:typ,count:refs.length},answers:['cmh-items:'+refs.slice().sort().join('|')],options:[]}}
  if(typ==='numeric lock'&&answers.length&&answers.every(x=>/^[0-9]{1,10}$/.test(x)&&x.length===answers[0].length))ui={type:typ,length:answers[0].length};
  if(typ==='word lock'){if(!answers.length||!answers.every(x=>/^[a-z]{2,16}$/.test(x)&&x.length===answers[0].length))throw Error('Word lock: use 2–16 letters, all words the same length.');ui={type:typ,length:answers[0].length}}
  if(typ==='symbol lock'){const seq=raw.length===1?raw[0].toLowerCase().split(/\s+/):[];if(seq.length<2||seq.length>8||!seq.every(x=>symbolNames.includes(x)))throw Error('Symbol lock: enter 2–8 valid symbol names separated by spaces.');return {ui:{type:typ,length:seq.length},answers:[seq.join(' ')],options:[]}}
  if(typ==='cipher'&&p.cipherText?.trim()){if(p.cipherText.trim().length>2000)throw Error('Cipher text is too long.');ui={type:typ,text:p.cipherText.trim()}}
  if(typ==='sequence'){if(!validLabels(raw,3,8))throw Error('Sequence: enter 3–8 distinct steps in correct order.');const labels=[...raw].sort();return {ui:{type:typ,labels},answers:['cmh-order:'+raw.map(x=>labels.indexOf(x)+1).join(',')],options:[]}}
  if(typ==='matching pairs'){const pairs=raw.map(x=>x.split('|').map(y=>y.trim()));if(pairs.length<2||pairs.length>8||pairs.some(x=>x.length!==2||!x[0]||!x[1])||!validLabels(pairs.map(x=>x[0]),2,8)||!validLabels(pairs.map(x=>x[1]),2,8))throw Error('Matching pairs: enter 2–8 distinct left | right pairs.');const left=pairs.map(x=>x[0]).sort(),right=pairs.map(x=>x[1]).sort();return {ui:{type:typ,left,right},answers:['cmh-match:'+left.map(x=>right.indexOf(pairs.find(z=>z[0]===x)[1])+1).join(',')],options:[]}}
  if(['multiple choice','suspect accusation'].includes(typ)){if(!validLabels(options,2,8)||new Set(answers).size!==1||!options.some(x=>x.toLowerCase()===answers[0]))throw Error('Provide 2–8 distinct options and one matching answer.');if(typ==='suspect accusation')ui={type:typ};}
  return {ui,answers,options:['multiple choice','suspect accusation'].includes(typ)?options:[]};
 }
 const node=(tag,t,cls)=>{const e=document.createElement(tag);if(t!==undefined)e.textContent=t;if(cls)e.className=cls;return e};
 function button(parent,t,fn,label){const b=node('button',t);b.type='button';if(label)b.setAttribute('aria-label',label);b.onclick=fn;parent.append(b);return b}
 function rotate(text,n){return text.replace(/[A-Za-z]/g,c=>{const base=c<='Z'?65:97;return String.fromCharCode(base+(c.charCodeAt(0)-base+n+26)%26)})}
 function mount(host,ui,options=[],disabled=false,inventory=[]){
  host.replaceChildren();const typ=ui?.type;if(!['numeric lock','word lock','symbol lock','cipher','sequence','matching pairs','suspect accusation','use item','combine items'].includes(typ))return null;
  const shell=node('div',undefined,'puzzle-interactive');host.append(shell);let read=()=>null;
  const length=Number(ui.length);
  if(typ==='use item'||typ==='combine items'){
   const count=Number(ui.count),items=Array.isArray(inventory)?inventory.filter(x=>x&&typeof x.id==='string'):[],selected=new Set();
   shell.append(node('p',typ==='use item'?'Choose an item from your inventory to use.':'Choose '+count+' items to combine.'));const counter=node('p','','muted');counter.setAttribute('aria-live','polite');shell.append(counter);const pool=node('div',undefined,'puzzle-list');shell.append(pool);const buttons=[];
   function update(){counter.textContent=selected.size+' / '+count+' selected';for(const [item,b] of buttons){b.setAttribute('aria-pressed',String(selected.has(item.id)));b.disabled=disabled||selected.size>=count&&!selected.has(item.id)}}
   for(const item of items){const b=button(pool,(item.title||'Item')+' · '+(item.kind||'object'),()=>{if(selected.has(item.id))selected.delete(item.id);else if(selected.size<count)selected.add(item.id);update()});buttons.push([item,b])}
   if(!items.length)shell.append(node('p','Your inventory is empty. Explore the available locations and collect items.','muted'));button(shell,'Clear selection',()=>{selected.clear();update()});update();read=()=>selected.size===count?'cmh-items:'+[...selected].sort().join('|'):null;
  }else if(typ==='numeric lock'||typ==='word lock'){
   const numeric=typ==='numeric lock',chars=numeric?'1234567890':'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
   const label=node('label',numeric?'Enter the combination':'Enter the password'),input=node('input');input.type='text';input.inputMode=numeric?'numeric':'text';input.autocomplete='off';input.maxLength=length;input.placeholder='•'.repeat(length);input.className='puzzle-code';input.setAttribute('aria-label',numeric?'Lock combination':'Lock password');
   const clean=()=>{input.value=(numeric?input.value.replace(/\D/g,''):input.value.toUpperCase().replace(/[^A-Z]/g,'')).slice(0,length)};input.oninput=clean;label.append(input);shell.append(label,node('p',length+(numeric?' digits':' letters'),'muted'));const pad=node('div',undefined,numeric?'puzzle-pad numeric':'puzzle-pad letters');shell.append(pad);for(const c of chars)button(pad,c,()=>{input.value+=c;clean()});button(pad,'⌫',()=>{input.value=input.value.slice(0,-1)},'Delete last character');button(pad,'Clear',()=>{input.value=''});read=()=>input.value.length===length?input.value:null;
  }else if(typ==='symbol lock'){
   let selected=[];const display=node('div','','puzzle-symbol-display');display.setAttribute('aria-live','polite');const draw=()=>display.textContent=Array.from({length},(_,i)=>selected[i]?glyphs[symbolNames.indexOf(selected[i])]:'□').join(' ');shell.append(node('p','Choose '+length+' symbols in order.'),display);const pad=node('div',undefined,'puzzle-pad symbols');shell.append(pad);symbolNames.forEach((s,i)=>{const b=button(pad,glyphs[i]+' '+s,()=>{if(selected.length<length)selected.push(s);draw()},s)});button(pad,'⌫',()=>{selected.pop();draw()},'Delete last symbol');button(pad,'Clear',()=>{selected=[];draw()});draw();read=()=>selected.length===length?selected.join(' '):null;
  }else if(typ==='cipher'){
   let shift=0;const code=node('p',ui.text,'puzzle-cipher'),decoded=node('p',ui.text,'puzzle-cipher'),caption=node('span','Shift 0');code.setAttribute('aria-label','Encoded text');decoded.setAttribute('aria-live','polite');const change=n=>{shift=(shift+n+26)%26;caption.textContent='Shift '+shift;decoded.textContent=rotate(ui.text,shift)};shell.append(node('h4','Intercepted message'),code);const controls=node('div',undefined,'puzzle-cipher-controls');button(controls,'−',()=>change(-1),'Shift back');controls.append(caption);button(controls,'+',()=>change(1),'Shift forward');shell.append(controls,decoded);const l=node('label','Your decoded answer'),input=node('input');input.type='text';input.maxLength=4000;input.autocomplete='off';l.append(input);shell.append(l);read=()=>input.value.trim()||null;
  }else if(typ==='sequence'){
   const labels=ui.labels||[];let selected=[];shell.append(node('p','Tap each step in the correct order.'));const chosen=node('ol'),pool=node('div',undefined,'puzzle-list');shell.append(chosen,pool);const draw=()=>{chosen.replaceChildren(...selected.map(i=>node('li',labels[i])));pool.replaceChildren();for(let i=0;i<labels.length;i++){const b=button(pool,labels[i],()=>{selected.push(i);draw()});b.disabled=disabled||selected.includes(i)}undo.disabled=disabled||!selected.length;clear.disabled=disabled||!selected.length};const tools=node('div',undefined,'puzzle-cipher-controls'),undo=button(tools,'Undo',()=>{selected.pop();draw()}),clear=button(tools,'Reset',()=>{selected=[];draw()});shell.append(tools);draw();read=()=>selected.length===labels.length?'cmh-order:'+selected.map(i=>i+1).join(','):null;
  }else if(typ==='matching pairs'){
   const left=ui.left||[],right=ui.right||[],inputs=[];shell.append(node('p','Match each clue to the correct partner.'));for(const text of left){const l=node('label',text),s=node('select');s.add(new Option('Choose a match',''));right.forEach((v,i)=>s.add(new Option(v,String(i+1))));l.append(s);shell.append(l);inputs.push(s)}read=()=>{const values=inputs.map(s=>s.value);return values.every(Boolean)&&new Set(values).size===values.length?'cmh-match:'+values.join(','):null};
  }else{
   let selected='';shell.append(node('p','Review your evidence and choose a suspect.'));const pool=node('div',undefined,'puzzle-list');shell.append(pool);const buttons=[];for(const name of options){const b=button(pool,name,()=>{selected=name;for(const x of buttons)x.setAttribute('aria-pressed',String(x===b))});b.setAttribute('aria-pressed','false');buttons.push(b)}read=()=>selected||null;
  }
  if(disabled)for(const e of shell.querySelectorAll('input,button,select'))e.disabled=true;
  return {read};
 }
 return {TYPES,compileDraft,mount,rotate};
})();
