(()=>{
const still=matchMedia('(prefers-reduced-motion: reduce)');
const $=(s,e=document)=>e.querySelector(s),$$=(s,e=document)=>[...e.querySelectorAll(s)];
const clamp=x=>Math.max(0,Math.min(1,x)),c=(t,a,b)=>clamp((t-a)/(b-a)),io=x=>x*x*x*(x*(x*6-15)+10),out=x=>1-(1-x)**3,mix=(a,b,k)=>a+(b-a)*k;
const press=(l,on)=>l.forEach(b=>b.setAttribute('aria-pressed',b===on));
const tr=(e,v)=>e.style.transform=v,op=(e,v)=>e.style.opacity=v;
const txt=(e,v)=>{if(e.textContent!==v)e.textContent=v};
document.documentElement.classList.add('js');
const S={};
/* S[name]: el, dur (seconds), still (finished moment), draw(t), hand (set while someone is trying it) */
function scene(name,dur,draw,o={}){
  const el=$(`[data-s="${name}"]`);
  S[name]=Object.assign({name,el,dur,draw,anim:$('.anim',el),still:dur,hold:2.4,seen:false,t0:0,hand:0,frames:0},o);
  return S[name];
}
/* someone is trying it: the loop waits */
const take=s=>{s.hand=performance.now();if(s.anim)op(s.anim,1)};

/* first screen */
{const el=$('[data-s=hero]'),ink=$$('.ink',el),run=$('.run',el),plug=$('.hplug',el),dac=$('.hdac',el),cv=$$('.cv',el),bars=$$('.hb',el),hk=$('.hk',el);
const dash=(p,k)=>{p.style.strokeDasharray=k>=1?'none':`${k} 2`;p.style.opacity=k>.002?1:0};
scene('hero',5,t=>{
  const z=io(c(t,1,3.05)),P=mix(132,794,z),xs=[170,310,396,528,676];
  ink.forEach(p=>{const g=+p.classList[1].slice(1);dash(p,g===0?io(c(t,.1,1)):out(g<5?c(P,xs[g-1]+20,xs[g-1]+190):c(z,.8,1)))});
  run.setAttribute('d',`M${mix(132,786,io(c(z,.35,1)))} 110H${P}`);op(run,c(t,1,1.1));
  plug.setAttribute('transform',`translate(${P+(t<1?4:0)} 110)`);
  op(plug,c(t,.7,1));
  tr(dac,`translateX(${260*(1-out(c(t,.3,1.5)))}px)`);op(dac,c(t,.3,.8));
  const on=c(t,3.05,3.4),n=t<3.05?0:t<5?Math.min(4,Math.floor((t-3.05)/.4)):4+Math.floor((t-5)/2.2);
  const mixk=t<5?c((t-3.05)%.4,0,.18):c((t-5)%2.2,0,.5);
  cv.forEach((g,i)=>op(g,i===n%5?(n?mixk:on):(n&&i===(n-1)%5&&mixk<1?1:0)));
  bars.forEach((b,i)=>{const h=on?.35+.65*Math.abs(Math.sin(t*(3+i*.5)+i*1.7)):.2;b.style.transformOrigin='0 117px';tr(b,`scaleY(${still.matches?.7:h})`)});
  hk.setAttribute('transform',`rotate(${mix(-135,70,io(c(t,3.05,4)))} 1000 53)`);
},{once:true});}

{const el=$('[data-s=strip]'),q=s=>$(s,el),dot=q('.m-dot'),w1=q('.m-w1'),w2=q('.m-w2'),vu=q('.m-vu'),sp=$$('.m-sp rect',el),yr=q('.m-yr'),rm=$$('.m-rm',el),sc=q('.m-scan');
scene('strip',8,t=>{
  const u=(t%4)/4;tr(dot,`translateX(${134*io(c(u,.05,.85))}px)`);
  const k=io(c(Math.sin(t*1.1),-.5,.5));op(w1,.2+.8*k);op(w2,.2+.8*(1-k));
  tr(vu,`rotate(${24*Math.sin(t*2.1)+9*Math.sin(t*4.7)}deg)`);
  const a=Math.floor(t/1.6)%8;sp.forEach((r,i)=>{const p=(t%1.6)/1.6;tr(r,`translateY(${i===a?-8*Math.sin(Math.PI*io(p)):0}px)`)});
  yr.style.strokeDashoffset=1-io(c(t,0,4));
  rm.forEach((r,i)=>op(r,.15+.85*Math.max(0,Math.sin(t*1.6-i*1.2))));
  tr(sc,`translateX(${96*io(c(t%3.6,.2,2.8))}px)`);
},{loop:true,still:2.3});}

/* 1 */
{const el=$('[data-s=path]'),song=$('.song',el),dots=$$('.stops i b',el),rail=$('.rail',el);
scene('path',6,t=>{
  const u=c(t,.4,5.2),seg=Math.min(2,Math.floor(u*3)),x=u>=1?3:seg+io(u*3-seg);
  tr(song,`translateX(${x*100}%)`);op(song,c(t,0,.4));
  dots.forEach((d,i)=>{const k=c(x,i-.18,i);tr(d,`scale(${.25+.75*io(k)})`);op(d,.25+.75*k)});
});}

/* 2 */
{const el=$('[data-s=karaoke]'),v=$('.voice',el),m=$('.music',el),sc=$$('.scroll',el),words=$$('.words span',el),knob=$('.knob',el),btn=$$('.seg button',el);
const show=(pos,vo,mo,sel)=>{tr(knob,`translateX(${pos*100}%)`);op(v,vo);op(m,mo);press(btn,btn[sel])};
const s=scene('karaoke',8,t=>{
  const apart=io(c(t,.4,1.5));tr(v,`translateY(${52*(1-apart)}px)`);tr(m,`translateY(${52+52*apart}px)`);
  sc.forEach((g,i)=>tr(g,`translateX(${-(t*(22+i*6))%600}px)`));
  words.forEach((w,i)=>w.style.setProperty('--f',(100*c(t,1.6+i*2.6,4+i*2.6)).toFixed(1)+'%'));
  const a=io(c(t,3.8,4.5)),b=io(c(t,5.9,6.6));
  show(a+b,mix(mix(.16,1,a),1,b),mix(1,.16,b),t<4.15?0:t<6.25?1:2);
},{still:8});
btn.forEach((x,i)=>x.onclick=()=>{take(s);tr(v,'translateY(0px)');tr(m,'translateY(104px)');show(i,i?1:.16,i<2?1:.16,i)});}

/* 3 */
{const el=$('[data-s=hires]'),hide=$('.hide',el),beam=$('.beam',el),cut=$('.cut',el),o=$('output',el),path=$('path',el),btn=$$('.files button',el);
let cur=btn[1];
const s=scene('hires',5.5,t=>{
  const at=+cur.dataset.cut/400,k=io(c(t,.5,3.3)),x=at*k;
  const done=t>=3.6;
  tr(hide,`scaleX(${done?0:1-x})`);
  beam.style.left=`calc(${x*100}% - 3px)`;op(beam,done||t<.4?0:1);
  cut.style.left=`${at*100}%`;op(cut,at<1?c(t,3.3,3.7):0);
  op(o,c(t,3.8,4.3));txt(o,cur.dataset.r);
});
btn.forEach(b=>b.onclick=()=>{cur=b;press(btn,b);path.setAttribute('d',b.dataset.d);s.t0=performance.now();s.once1=true;s.hand=0});}

/* 4 */
{const el=$('[data-s=abx]'),q=$('.q',el),rv=$('.rv',el),bars=$('.q svg',el),btn=$$('.pick button',el),o=$('output',el),mk=$$('.marks li',el);
const s=scene('abx',7,t=>{
  const r=io(c(t,3.1,3.7));op(q,1-r);op(rv,r);
  tr(bars,`scaleY(${t<2.3?.55+.45*Math.abs(Math.sin(t*4)):1})`);
  btn.forEach((b,i)=>b.setAttribute('aria-pressed',i===0&&t>=2.3));
  op(o,c(t,3.4,3.9));txt(o,'You were right.');
  mk.forEach((m,i)=>{const k=out(c(t,4+i*.42,4.4+i*.42));op(m,k);tr(m,`scale(${.6+.4*k})`)});
});
btn.forEach((b,i)=>b.onclick=()=>{take(s);press(btn,b);op(q,0);op(rv,1);op(o,1);txt(o,i?'Not this time. X was A.':'You were right.');mk.forEach((m,j)=>{op(m,1);tr(m,'none');if(j===5){m.className=i?'no':'ok';m.firstElementChild.textContent=i?'Wrong':'Right'}})});}

/* 5 */
{const el=$('[data-s=shelf]'),box=$('.case',el),bk=$$('.bk',box),now=$('.now',el);
box.classList.add('live');
let W,H,sw,gap,ow,open=bk.map(()=>0),last=[];
const size=()=>{box.style.removeProperty('--h');const cs=getComputedStyle(box);H=parseFloat(cs.getPropertyValue('--h'));sw=parseFloat(cs.getPropertyValue('--sw'));gap=innerWidth<=700?2:4;
  const info=innerWidth<=700?0:innerWidth<=1100?190:230;W=box.clientWidth;H=Math.min(H,W-info-(bk.length-1)*(sw+gap));box.style.setProperty('--h',H+'px');ow=H+info;box.style.setProperty('--ow',ow+'px')};
const place=(o,inK=1)=>{
  last=o;const total=o.reduce((a,v)=>a+mix(sw,ow,v)+gap,-gap);let x=(W-total)/2;
  bk.forEach((b,i)=>{const v=o[i],w=mix(sw,ow,v),btn=b.firstElementChild,pull=b.lastElementChild;
    const late=out(c(inK,i*.06,.55+i*.06));
    tr(b,`translateX(${x+(1-late)*(W*.5)}px)`);op(b,late);
    pull.style.visibility=v>0?'visible':'hidden';pull.style.clipPath=`inset(0 ${Math.max(0,ow-w)}px 0 0 round 4px)`;
    op(btn,1-c(v,0,.25));btn.style.visibility=v>.3?'hidden':'visible';
    pull.style.pointerEvents=v>.5?'auto':'none';btn.setAttribute('aria-expanded',v>.5);
    x+=w+gap;
  });
  const i=o.findIndex(v=>v>.5);
  txt(now,i<0?'':`${$('b',bk[i]).textContent}, ${$('small',bk[i]).textContent}. ${$$('li',bk[i]).slice(0,3).map(l=>l.textContent).join(', ')}.`);
};
const s=scene('shelf',7,t=>{
  if(!W)size();
  const o=bk.map(()=>0);o[3]=io(c(t,1.7,2.7))*(1-io(c(t,4,4.9)));o[4]=io(c(t,4.9,5.9));place(o,c(t,0,1.4));
});
let anim;
bk.forEach((b,i)=>b.firstElementChild.onclick=()=>{take(s);const from=last.slice(),t0=performance.now();cancelAnimationFrame(anim);
  const step=n=>{const k=still.matches?1:io(c(n-t0,0,600));place(from.map((v,j)=>mix(v,j===i?1:0,k)));if(k<1)anim=requestAnimationFrame(step)};step(t0)});
new ResizeObserver(()=>requestAnimationFrame(()=>{if(box.clientWidth===W)return;size();if(last.length)place(last)})).observe(box);
size();}

/* 6 */
{const el=$('[data-s=credits]'),g=k=>$$('.'+k,el),me=g('me'),l1=g('l1'),c1=g('c1'),l2=g('l2'),p1=g('p1');
const fade=(l,t,a,step=0)=>l.forEach((e,i)=>op(e,io(c(t,a+i*step,a+.6+i*step))));
const draw=(l,t,a,step=0)=>l.forEach((e,i)=>{const k=io(c(t,a+i*step,a+1+i*step));e.style.strokeDashoffset=1-k;op(e,k>0?1:0)});
scene('credits',5.5,t=>{fade(me,t,0);draw(l1,t,.6,.2);fade(c1,t,1.5,.35);draw(l2,t,2.6,.25);fade(p1,t,3.8,.45)});}

/* 7 */
{const el=$('[data-s=hifi]'),scale=$('.scale',el),r=$('.scale input',el),vol=$('.kn input',el),kn=$('.dialk i',el),vu=$$('[data-needle]',el),key=$('.key',el);
let play=true,mp=.4,mv=.7;
const set=(p,v,t,amp)=>{scale.style.setProperty('--p',p);r.value=p*1000;vol.value=Math.round(v*100);tr(kn,`rotate(${-135+270*v}deg)`);
  vu.forEach((n,i)=>{const q=i*1.3,a=amp?-18+v*amp*(16*Math.sin(t*2.1+q)+9*Math.sin(t*3.7+2*q)+5*Math.sin(t*6.3+q*3))+v*14:-40;n.setAttribute('transform',`rotate(${a.toFixed(2)} 52 84)`)})};
const s=scene('hifi',7,t=>{const p=mix(.12,.78,io(c(t,.8,5.6))),v=mix(.15,.78,io(c(t,.3,3)))-.18*io(c(t,4.6,6));set(p,v,t,play?1:0)});
/* by hand: the needles keep time */
s.free=t=>{mp=r.value/1000;mv=vol.value/100;set(mp,mv,t,play?1:0)};
[r,vol].forEach(x=>x.addEventListener('input',()=>{take(s);s.free(performance.now()/1000)}));
key.onclick=()=>{take(s);play=!play;key.setAttribute('aria-pressed',play);key.textContent=play?'Pause':'Play';s.free(performance.now()/1000)};}

/* 8 */
{const el=$('[data-s=notch]'),isl=$('.isl',el),shut=$('.shut',el),glow=$('.glow',el),eq=$$('.eq i',el),bar=$('.bar i',el),t_=$$('.now .t>*',el),btn=$$('.ctl button',el);
const songs=[['Low Sun','Paper Lanterns','and the light comes in slow','keep it turning low'],['Night Drive','The Quiet Harbour','keep the window down a while','the road goes on tonight'],['Kitchen Radio','Marlow and June','we sang it twice through','and nobody minded']];
let n=0,hand=false;
const beat=t=>{const b=Math.pow(.5+.5*Math.cos(t*Math.PI*2.2),2);op(glow,.4+.45*b);eq.forEach((e,i)=>tr(e,`scaleY(${.3+.7*Math.abs(Math.sin(t*(3.4+i)+i*1.9))})`))};
const open=k=>{tr(isl,`scale(${mix(.39,1,k)},${mix(.2,1,k)})`);op(isl,c(k,0,.12));op(shut,1-c(k,0,.12));[...isl.children].forEach(x=>{if(x!==glow)op(x,c(k,.55,1))})};
const show=line=>{txt(t_[0],songs[n][0]);txt(t_[1],songs[n][1]);txt(t_[2],songs[n][line])};
const s=scene('notch',7,t=>{open(io(c(t,.6,1.6))*(1-io(c(t,5.9,6.8))));if(!hand){show(t<3.6?2:3)}beat(t);tr(bar,`scaleX(${mix(.4,.72,c(t,0,7))})`)},{still:4});
s.free=t=>{open(1);beat(t)};
const skip=d=>{take(s);hand=true;n=(n+d+3)%3;show(2);open(1)};
btn[0].onclick=()=>skip(-1);btn[2].onclick=()=>skip(1);
btn[1].onclick=()=>{take(s);open(1);const p=btn[1].getAttribute('aria-label')==='Pause';btn[1].setAttribute('aria-label',p?'Play':'Pause');$('path',btn[1]).setAttribute('d',p?'M7 4l13 8-13 8z':'M6 4h4v16H6zM14 4h4v16h-4z');s.free=t=>{open(1);if(!p)beat(t)}};}

/* 9 */
{const el=$('[data-s=dj]'),wa=$('.dA svg',el),wb=$('.dB svg',el),loop=$$('.loop',el),x=$('.slot i',el),inp=$('.slot input',el),tl=$('.t-loop',el),rec=$('.t-rec',el);
const s=scene('dj',7,t=>{
  const run=-(t*2.4)%24,off=2.9*(1-io(c(t,.8,2.8)));
  tr(wa,`translateX(${run}%)`);tr(wb,`translateX(${run+off}%)`);
  loop.forEach(l=>op(l,io(c(t,3,3.4))));op(tl,io(c(t,3,3.4)));op(rec,io(c(t,3.4,3.9)));
  const k=mix(.12,.82,io(c(t,3.6,6.2)));tr(x,`translateX(${k*100}%)`);inp.value=k*100;
  op(wa.parentNode,1-.6*c(k,.5,1));op(wb.parentNode,.4+.6*c(k,0,.5));
});
inp.oninput=()=>{take(s);const k=inp.value/100;tr(x,`translateX(${k*100}%)`);op(wa.parentNode,1-.6*c(k,.5,1));op(wb.parentNode,.4+.6*c(k,0,.5))};}

/* 10 */
{const el=$('[data-s=copies]'),li=$$('li',el),win=$('li.win',el),em=$('em',el);
scene('copies',5.5,t=>{
  li.forEach((l,i)=>$$('u',l).forEach((u,j)=>tr(u,`scaleX(${u.style.getPropertyValue('--v')*io(c(t,.3+i*1+j*.18,1.2+i*1+j*.18))})`)));
  const k=io(c(t,4,4.6));win.style.setProperty('--w',k);op(em,k);tr(win,`translateX(${-8*k}px)`);
});}

/* 11 */
{const el=$('[data-s=year]'),line=$('.yl',el),pk=$$('.pk',el);
scene('year',6,t=>{
  const k=c(t,.3,4.6);line.style.strokeDashoffset=1-k;op(line,k>0?1:0);
  pk.forEach(p=>{const v=out(c(k,+p.dataset.x,+p.dataset.x+.12));op(p,v);tr(p,`translateY(${24*(1-v)}px)`)});
});}

/* 12 */
{const el=$('[data-s=rooms]'),room=$$('.room',el),order=[0,1,2,3],lit=room.map(r=>$('.lit',r)),snd=room.map(r=>$('.snd',r));
const off=new Set();
const paint=(t,i)=>{const at=.7+order[i]*1.05,k=off.has(i)?0:io(c(t,at,at+.6));op(lit[i],.85*k);const u=((t-at)*.75)%1;
  if(k>0&&!still.matches&&t<5.9){tr(snd[i],`scale(${.8+.3*io(u<0?0:u)})`);op(snd[i],k*(1-c(u,.6,1)))}else{tr(snd[i],'none');op(snd[i],k)}};
const s=scene('rooms',6,t=>room.forEach((r,i)=>{paint(t,i);r.setAttribute('aria-pressed',true)}));
const toggle=i=>{take(s);off.has(i)?off.delete(i):off.add(i);room.forEach((r,j)=>{const on=!off.has(j);r.setAttribute('aria-pressed',on);op(lit[j],on?.85:0);op(snd[j],on?1:0);tr(snd[j],'none')})};
room.forEach((r,i)=>{r.onclick=()=>toggle(i);r.onkeydown=e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();toggle(i)}}});
s.reset=()=>off.clear();}

/* ---------- the clock: only scenes on screen run ---------- */
const list=Object.values(S);
let raf=0,manual=false;
function frame(now){
  raf=0;
  for(const s of list){
    if(!s.seen)continue;
    const t=(now-s.t0)/1000;
    if(s.hand){
      if(now-s.hand>9000){s.hand=0;s.t0=now;s.reset&&s.reset()}
      else{s.free&&(s.free(now/1000),s.frames++);continue}
    }
    s.frames++;
    if(s.once||s.loop){s.draw(t);continue}
    const fade=.45,cycle=s.dur+s.hold+fade,u=t%cycle;
    s.draw(Math.min(u,s.dur));
    op(s.anim,Math.min(t>cycle?c(u,0,fade):1,1-c(u,s.dur+s.hold,cycle)));
  }
  if(!manual&&!still.matches&&list.some(s=>s.seen))raf=requestAnimationFrame(frame);
}
const wake=()=>{if(!raf&&!manual&&!still.matches)raf=requestAnimationFrame(frame)};
const finish=()=>list.forEach(s=>{s.draw(s.still);s.anim&&op(s.anim,1)});
const vis=new IntersectionObserver(es=>{
  if(manual)return;
  es.forEach(e=>{const s=S[e.target.dataset.s];
    const on=e.isIntersecting&&(e.intersectionRatio>=.3||s.seen);
    if(on&&!s.seen){s.seen=true;s.t0=performance.now();s.hand=0;s.reset&&s.reset()}
    else if(!e.isIntersecting&&s.seen){s.seen=false;s.hand=0}
  });
  wake();
},{threshold:[0,.3]});
if(still.matches)finish();else{list.forEach(s=>s.draw(0));list.forEach(s=>vis.observe(s.el))}
still.addEventListener('change',()=>{cancelAnimationFrame(raf);raf=0;vis.disconnect();list.forEach(s=>s.seen=false);if(still.matches)finish();else list.forEach(s=>vis.observe(s.el))});

/* ---------- the cable ---------- */
const svg=$('#cable'),end=$('.end'),sock=$('.sock',end);
const NS='http://www.w3.org/2000/svg';
const mk=(tag,at)=>{const e=document.createElementNS(NS,tag);for(const k in at)e.setAttribute(k,at[k]);svg.append(e);return e};
const phone=()=>innerWidth<=700;
let paths=[],plug,total=0,knots=[];
const box=e=>{const r=e.getBoundingClientRect();return{x:r.left+scrollX,y:r.top+scrollY,w:r.width,h:r.height}};
function build(){
  svg.replaceChildren();svg.setAttribute('height',0);
  const W=document.documentElement.clientWidth,H=document.body.scrollHeight;
  svg.setAttribute('height',H);svg.setAttribute('viewBox',`0 0 ${W} ${H}`);
  const ref=$('.end .in'),inner=box(ref),gut=parseFloat(getComputedStyle(ref).paddingLeft);
  const L=inner.x+gut*(phone()?.46:.5),Rx=inner.x+inner.w-gut*(phone()?.46:.5),rad=phone()?12:28;
  const lanes=$$('.lane').map(e=>{const b=box(e);return b.y+b.h/2});
  const s=box(sock),sy=s.y+s.h/2,sx=s.x-(phone()?2:4);
  let side=L,pts=`M${-40} ${lanes[0]}`,len=0;knots=[[0,0]];
  const probe=mk('path',{fill:'none'});
  const add=d=>{pts+=d;probe.setAttribute('d',pts);len=probe.getTotalLength()};
  add('');
  lanes.forEach((y,i)=>{
    const to=i%2===0?Rx:L,dir=to>side||i===0?1:-1;
    if(i>0){add(`V${y-rad}`);knots.push([y-140,len]);add(`Q${side} ${y} ${side+dir*rad} ${y}`)}
    add(`H${to-dir*rad}Q${to} ${y} ${to} ${y+rad}`);knots.push([y+(i===0?50:100),len]);
    side=to;
  });
  if(side!==L){const y=box(end).y+30;add(`V${y-rad}Q${side} ${y} ${side-rad} ${y}H${L+rad}Q${L} ${y} ${L} ${y+rad}`)}
  add(`V${sy-rad}`);knots.push([sy-140,len]);add(`Q${L} ${sy} ${L+rad} ${sy}H${Math.max(L+rad,sx-(phone()?14:40))}`);knots.push([sy+40,len]);
  total=len;probe.remove();
  const w=phone()?8:12;
  paths=[[w+6,'#F5F1E8'],[w,'#1B1B22']].map(([sw,col])=>mk('path',{d:pts,fill:'none',stroke:col,'stroke-width':sw,'stroke-linecap':'round','stroke-linejoin':'round','stroke-dasharray':`${total} ${total}`}));
  plug=mk('g',{});
  const k=phone()?.45:.92;
  plug.innerHTML=`<g transform="scale(${k})"><path d="M20 -9H38V9H20ZM41 -9H47V9H41ZM50 -9H56Q66 -7 66 0T56 9H50Z" fill="#DFA21E"/><rect x="-12" y="-19" width="34" height="38" rx="8" fill="#FF5A36" stroke="#F5F1E8" stroke-width="2"/></g>`;
  plug.reach=66*k;plug.sock=sx;
  drawCable();
}
function drawCable(all){
  if(!total)return;
  let n=total;
  if(!still.matches&&all!==true){
    const max=document.documentElement.scrollHeight-innerHeight;
    let y=scrollY+innerHeight*.8;if(scrollY>=max-4)y=1e9;
    n=knots[knots.length-1][1];
    for(let i=1;i<knots.length;i++){const[a,la]=knots[i-1],[b,lb]=knots[i];if(y<b){n=la+(lb-la)*Math.max(0,(y-a)/(b-a||1));break}}
    n=Math.max(n,knots[1][1]*.35);
  }
  const done=n>=total-1;
  paths.forEach(p=>p.style.strokeDashoffset=total-n);
  const p=paths[0].getPointAtLength(n),q=paths[0].getPointAtLength(Math.max(0,n-3));
  const x=done?plug.sock-plug.reach+14:p.x;
  plug.setAttribute('transform',`translate(${x} ${p.y}) rotate(${done?0:Math.atan2(p.y-q.y,p.x-q.x)*180/Math.PI})`);
  end.classList.toggle('plugged',done);
}
let cr=0;const req=()=>{cancelAnimationFrame(cr);cr=requestAnimationFrame(()=>drawCable())};
addEventListener('scroll',req,{passive:true});
let bt;new ResizeObserver(()=>{clearTimeout(bt);bt=setTimeout(build,60)}).observe($('main'));
document.fonts.ready.then(build);
})();
