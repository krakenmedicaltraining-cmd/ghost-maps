/* Shared certificate appearance for Creator Studio, gameplay and account library. */
(function(){
'use strict';
const defaults={heading:'Certificate of completion',issuer:'CITY MYSTERY HUNT',presented:'Presented to',completion:'For successfully completing',footer:'Adventure achievement · not an accredited qualification',background:'#fffdf5',ink:'#24323a',accent:'#987136',font:'classic',border:'double',logo:'brand',logoUrl:'',showScore:true};
const presets={
classic:{...defaults},
paranormal:{heading:'Paranormal investigator certificate',issuer:'PARANORMAL INVESTIGATION',background:'#edeef5',ink:'#302b42',accent:'#69588c',font:'classic',border:'double'},
military:{heading:'Mission accomplished',issuer:'FIELD OPERATIONS',background:'#eef0e4',ink:'#253a2b',accent:'#526344',font:'modern',border:'solid'},
treasure:{heading:'Certificate of discovery',issuer:'TREASURE EXPLORERS',background:'#f5e8cd',ink:'#573d23',accent:'#a47638',font:'classic',border:'double'},
escape:{heading:'Escape accomplished',issuer:'CITY MYSTERY HUNT',background:'#eef2f5',ink:'#193042',accent:'#467b91',font:'modern',border:'minimal'},
nature:{heading:'Certificate of exploration',issuer:'CITY MYSTERY HUNT',background:'#f2f4e8',ink:'#2d493c',accent:'#567b4c',font:'modern',border:'solid'},
noir:{heading:'Case closed',issuer:'INVESTIGATION BUREAU',background:'#f3eee6',ink:'#292929',accent:'#7b3f33',font:'classic',border:'double'},
corporate:{heading:'Achievement certificate',issuer:'CITY MYSTERY HUNT',background:'#f7f8fb',ink:'#153650',accent:'#356798',font:'modern',border:'minimal'}
};
const limits={heading:100,issuer:100,presented:80,completion:150,footer:180,logoUrl:1000};
function safeUrl(v){try{const u=new URL(v);return u.protocol==='https:'&&!u.username&&!u.password?u.href:''}catch{return ''}}
function normalize(raw){const d={...defaults};if(!raw||typeof raw!=='object')return d;for(const [key,max] of Object.entries(limits))if(typeof raw[key]==='string')d[key]=raw[key].slice(0,max);for(const k of ['background','ink','accent'])if(/^#[0-9a-f]{6}$/i.test(raw[k]||''))d[k]=raw[k];if(['classic','modern'].includes(raw.font))d.font=raw.font;if(['double','solid','minimal'].includes(raw.border))d.border=raw.border;if(['brand','none','custom'].includes(raw.logo))d.logo=raw.logo;d.logoUrl=safeUrl(d.logoUrl);if(raw.showScore===false)d.showScore=false;return d}
function make(tag,text,className){const e=document.createElement(tag);if(text!=null)e.textContent=text;if(className)e.className=className;return e}
function date(v){const d=new Date(v);return v&&!Number.isNaN(d.valueOf())?d.toLocaleDateString('en-GB',{day:'numeric',month:'long',year:'numeric'}):'On completion'}
function render(host,c){const d=normalize(c?.design);host.classList.add('cmh-cert');host.dataset.certFont=d.font;host.dataset.certBorder=d.border;host.style.setProperty('--cert-bg',d.background);host.style.setProperty('--cert-ink',d.ink);host.style.setProperty('--cert-accent',d.accent);
const brand=make('div',null,'cmh-cert-identity');if(d.logo!=='none'){const url=d.logo==='custom'?d.logoUrl:'city-mystery-hunt-logo.webp';if(url){const img=make('img');img.src=url;img.alt='';img.referrerPolicy='no-referrer';img.onerror=()=>img.remove();brand.append(img)}}if(d.issuer)brand.append(make('p',d.issuer,'cmh-cert-issuer'));
const title=make('h2',d.heading||defaults.heading,'cmh-cert-heading');const who=make('h3',c?.team||'Your team','cmh-cert-team');const adventure=make('h3',c?.adventure||'Adventure title','cmh-cert-adventure');const details=make('div',null,'cmh-cert-details');if(d.showScore)details.append(make('p','Score: '+(c?.score??0)+(c?.maxScore!=null?' / '+c.maxScore:'')+' points'));details.append(make('p','Issued: '+date(c?.issuedAt)),make('p','Certificate reference: '+(c?.code||'SAMPLE'),'cmh-cert-ref'));
host.replaceChildren(brand,title,make('p',d.presented,'cmh-cert-label'),who,make('p',d.completion,'cmh-cert-label'),adventure,details);if(d.footer)host.append(make('p',d.footer,'cmh-cert-footer'));if(d.footer!==defaults.footer)host.append(make('p',defaults.footer,'cmh-cert-disclaimer'))}
window.CMHCertificate={defaults,presets,normalize,render};
})();
