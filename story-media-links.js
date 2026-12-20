/* Shared, strict Google Drive file URL handling for studio and player. */
const StoryMediaLinks=(()=>{
 function driveFile(value){
  try{
   const u=new URL(String(value||'').trim());
   if(u.origin!=='https://drive.google.com'||u.username||u.password)return null;
   let id=u.pathname.match(/^\/file\/d\/([A-Za-z0-9_-]+)(?:\/(?:view|preview))?\/?$/)?.[1];
   if(!id&&/^\/(?:open|uc)\/?$/.test(u.pathname))id=u.searchParams.get('id');
   if(!id||!/^[-_A-Za-z0-9]+$/.test(id))return null;
   const preview=new URL('https://drive.google.com/file/d/'+id+'/preview'),view=new URL('https://drive.google.com/file/d/'+id+'/view');
   const key=u.searchParams.get('resourcekey');
   if(key&&/^[-_A-Za-z0-9]+$/.test(key)){preview.searchParams.set('resourcekey',key);view.searchParams.set('resourcekey',key)}
   return {id,preview:preview.href,view:view.href};
  }catch(_){return null}
 }
 function driveHost(value){try{const u=new URL(String(value||'').trim());return ['drive.google.com','docs.google.com'].includes(u.hostname)}catch(_){return false}}
 function embed(parent,file,kind='video'){
  const wrap=document.createElement('div');wrap.className='drive-media';
  const frame=document.createElement('iframe');frame.title='Google Drive '+(kind==='link'?'file':kind)+' preview';frame.dataset.drivePreview=file.preview;
  frame.src=file.preview;frame.allowFullscreen=true;frame.referrerPolicy='no-referrer';frame.style.cssText='display:block;width:100%;height:clamp(210px,42vh,420px);border:0;border-radius:8px;background:#17242d';
  const retry=document.createElement('button');retry.type='button';retry.className='secondary';retry.textContent='Reload Drive player';retry.onclick=()=>{frame.src=file.preview};
  wrap.append(frame,retry);parent.append(wrap);return frame;
 }
 return {driveFile,driveHost,embed};
})();
