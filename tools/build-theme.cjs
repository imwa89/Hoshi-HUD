// Regenerate only Hoshi HUD theme resources. No npm dependencies.
const fs=require('node:fs'),z=require('node:zlib'),path=require('node:path');
const dir=path.resolve(__dirname,'../AllodsPartyHUD/Widgets')+'/', skin=dir+'Hoshi/';
fs.mkdirSync(skin,{recursive:true});
const write=(p,s)=>fs.writeFileSync(p,s.replace(/\r?\n/g,'\r\n'));
const rgb=h=>[0,2,4].map(i=>parseInt(h.slice(i,i+2),16));
function mix(a,b,t){return a.map((v,k)=>Math.round(v+(b[k]-v)*t))}
const dist=(a,b)=>a.reduce((s,v,i)=>s+(v-b[i])**2,0);
// Client single-mip format: reserved field, byte count and DXT5 blocks, all zlib compressed.
function dxt5(px,W,H){
 const buf=Buffer.alloc(W*H+8);buf.writeUInt32LE(W*H,4);let off=8;
 function pack([r,g,b]){return (Math.round(r*31/255)<<11)+(Math.round(g*63/255)<<5)+Math.round(b*31/255)}
 function unpack(c){return [(c>>11)*255/31,((c>>5)&63)*255/63,(c&31)*255/31]}
 function nearest(p,palette){let n=0,d=Infinity;palette.forEach((v,i)=>{const dd=dist(v,p);if(dd<d){n=i;d=dd}});return n}
 for(let by=0;by<H;by+=4)for(let bx=0;bx<W;bx+=4){
   const ps=Array.from({length:16},(_,i)=>px[(by+(i>>2))*W+bx+(i&3)]),alpha=ps.map(p=>p[3]);
   const hi=Math.max(...alpha),lo=Math.min(...alpha),ap=[[hi],[lo],...Array.from({length:6},(_,i)=>[Math.round((hi*(6-i)+lo*(i+1))/7)])];
   buf[off]=hi;buf[off+1]=lo;
   let a=0,c=0;alpha.forEach((v,i)=>a+=nearest([v],ap)*2**(i*3));buf.writeUIntLE(a,off+2,6);
   const colors=ps.map(p=>p.slice(0,3));let x=0,y=0,m=-1;
   for(let i=0;i<16;i++)for(let j=i;j<16;j++){
     let d=dist(colors[i],colors[j]);if(d>m){m=d;x=pack(colors[i]);y=pack(colors[j])}
   }
   if(x<y)[x,y]=[y,x];
   const p=unpack(x),q=unpack(y),pal=[p,q,mix(p,q,1/3),mix(p,q,2/3)];
   colors.forEach((v,i)=>c+=nearest(v,pal)*2**(i*2));
   buf.writeUInt16LE(x,off+8);buf.writeUInt16LE(y,off+10);buf.writeUInt32LE(c,off+12);off+=16;
 }
 return z.deflateSync(buf,{level:9})
}
function box(x,y,w,h,r){const dx=Math.max(0,Math.abs(x)-w/2+r),dy=Math.max(0,Math.abs(y)-h/2+r);return Math.hypot(dx,dy)<=r}
function line(x,y,a,b,c,d,w){let dx=c-a,dy=d-b,t=Math.max(0,Math.min(1,((x-a)*dx+(y-b)*dy)/(dx*dx+dy*dy)));return Math.hypot(x-a-dx*t,y-b-dy*t)<=w/2}
function shape(name,x,y){
 const l=(...a)=>line(x,y,...a),r=Math.hypot(x,y);
 switch(name){
 case 'Check':return l(-7,0,-2.5,5,3.4)||l(-2.5,5,7,-6,3.4);
 case 'Gear':return r>3.7&&(r<8.9||(r<11.6&&Math.cos(8*Math.atan2(x,y))>0));
 case 'Lock':case 'Open':{
   const a=x-(name==='Open'?5:0),b=y+5,R=Math.hypot(a,b);
   const arch=b<=0?R<=6.6&&R>=3.8:(Math.abs(a)<=6.6&&Math.abs(a)>=3.8&&b<(name==='Open'&&a>0?3:6));
   return arch||(box(x,y-4.8,17.4,12.5,2.4)&&Math.hypot(x,y-4)>2&&!(Math.abs(x)<1.1&&y>4&&y<8));
 }
 case 'Menu':return [-6,0,6].some((h,i)=>l(-9,h,9,h,2.1)||Math.hypot(x-[-4,4,-2][i],y-h)<3);
 case 'Close':return l(-6,-6,6,6,3)||l(6,-6,-6,6,3);
 case 'Up':return l(-7,3,0,-4,3.0)||l(7,3,0,-4,3.0);
 case 'Fold':return l(-7,-3,0,4,3.0)||l(7,-3,0,4,3.0);
 case 'Expand':return l(-3,-7,4,0,3.0)||l(-3,7,4,0,3.0);
 }
 return false
}
const base={
 Normal:['283746','1c2936','455968'],Hover:['314b5d','243e51','70b9bf'],Pressed:['112433','172d3a','539094'],
 Active:['164854','143743','50beaf'],ActiveHot:['1d5963','173f4c','83e5d1'],
 Danger:['392931','2b2029','83505a'],DangerHot:['65333d','482631','f58487'],
 Nav:['1c2936','1a2633','263746'],Entry:['0d1722','101d29','385366'],Disabled:['19222d','151f29','273746']
};
// Supersample the edges and glyphs at 4x before compressing the texture.
const texture=(name,colors,icon,hot=false)=>{
 const W=icon?32:128,H=32,px=[],[top,bt,edge]=colors.map(rgb);
 const glyph=rgb(icon==='Check'?'10282e':icon==='Open'?'ffcf7e':hot?'fcffff':icon==='Lock'?'8ef3db':'d8edf8');
 for(let y=0;y<H;y++)for(let x=0;x<W;x++){
   let c=mix(top,bt,y/(H-1)),hits=0,inside=0,ink=0;
   for(let sy=0;sy<4;sy++)for(let sx=0;sx<4;sx++){
     const a=x+(sx+.5)/4-W/2,b=y+(sy+.5)/4-H/2;
     if(box(a,b,W-0.8,H-0.8,icon?6:5))hits++;
     if(box(a,b,W-(icon?4:3),H-(icon?4:3),4))inside++;
     if(icon&&shape(icon,a,b))ink++;
   }
   c=mix(edge,c,inside/16);
   if(name.startsWith('Active')&&x>=3&&x<6&&y>=6&&y<26)c=rgb('6fedd4');
   if(ink)c=mix(c,glyph,ink/16);
   px.push([...c,Math.round(hits/16*255)]);
 }
 const target=skin+name,bin=dxt5(px,W,H);
 fs.writeFileSync(target+'.(UITexture).bin',bin);
 for(const type of ['UITexture','UISingleTexture','WidgetLayerTiledTexture']){
    let xml=fs.readFileSync(dir+'kit/BtnBrown2N.('+type+').xdb','utf8').replaceAll('BtnBrown2N',name)
       .replaceAll('>256<','>'+W+'<').replace(/<binaryFileSize>\d+/, '<binaryFileSize>'+bin.length)
       .replace(/<Layout>.*<\/Layout>/,icon?'<Layout><LeftX>0</LeftX><MiddleX>32</MiddleX><RightX>0</RightX><TopY>0</TopY><MiddleY>32</MiddleY><BottomY>0</BottomY></Layout>':'<Layout><LeftX>8</LeftX><MiddleX>112</MiddleX><RightX>8</RightX><TopY>6</TopY><MiddleY>20</MiddleY><BottomY>6</BottomY></Layout>');
    write(target+'.('+type+').xdb',xml)
 }
};
for(let [n,c] of Object.entries(base))texture(n,c);
for(let n of ['Empty','Check','Lock','Open','Gear','Menu','Close','Fold','Expand','Up']){
 for(let hot of [false,true]){
   const t=n==='Empty'?(hot?['183444','102a39','6ae0cf']:['121f2b','0e1a25','567083']):n==='Check'?(hot?['98f6dd','64d9c2','c8fff3']:['65e1c4','42bfae','8bf4d9']):n==='Close'&&hot?base.DangerHot:hot?base.Hover:base.Normal;
   texture(n+(hot?'Hot':''),t,n,hot)
 }
}
texture('Thumb',['6cdacc','3d9d97','91ebdb'],'Block');
texture('ThumbHot',['96f3df','51cbb7','caf9ed'],'Block');
function slider(file,normal,hot){
 const f=dir+'T/'+file+'.(WidgetButton).xdb';
 const states=['Normal','Highlighted','Pushed'].map((state,i)=>'<State'+state+'><LayerMain href="../Hoshi/'+(i?hot:normal)+'.(WidgetLayerTiledTexture).xdb"/></State'+state+'>');
 write(f,fs.readFileSync(f,'utf8').replace(/<Variants>[\s\S]*?<\/Variants>/,'<Variants><Item>\n\t\t'+states.join('\n\t\t')+'\n\t</Item></Variants>'))
}
slider("APHCDThumb","Thumb","ThumbHot");
slider("ScrThumb","Thumb","ThumbHot");
slider("ScrDec","Up","UpHot");
slider("ScrInc","Fold","FoldHot");
const scroll=dir+'T/ScrBar.(WidgetGlideScrollBar).xdb';
write(scroll,fs.readFileSync(scroll,'utf8').replace(/<BackLayer href="[^"]+"/,'<BackLayer href="../Hoshi/Entry.(WidgetLayerTiledTexture).xdb"'));
const texts={FmtBtnTan:['dce8f1',12],FmtBtnGold:['a1ffeb',12],FmtLaunchBB:['86f2d5',15],HoshiDanger:['ffb6b9',12],HoshiDim:['849aaa',12]};
for(const [n,[c,f]] of Object.entries(texts)){
 const p=dir+'T/tex/'+n+'.txt';
 fs.writeFileSync(p,Buffer.from('\ufeff<html fontname="AllodsWest" fontsize="'+f+'" alignx="center" aligny="middle" color="0xff'+c+'"><r name="button_label"/></html>','utf16le'));
}
const button=(name,variants,icon)=>{
 const state=(kind,layer,fmt)=>'\t\t\t<State'+kind+'><LayerMain href="../Hoshi/'+layer+'.(WidgetLayerTiledTexture).xdb" />'+(fmt?'<FormatFileRef href="tex/'+fmt+'.txt" />':'')+'</State'+kind+'>';
 const lines=['<?xml version="1.0" encoding="UTF-8"?>','<WidgetButton>','\t<Name>'+name+'</Name>','\t<IgnoreDblClick>true</IgnoreDblClick>','\t<reactionOnPointing>TM_BtnHover</reactionOnPointing>',...(icon?[]:['\t<TextTag>button_label</TextTag>']),'\t<Placement><X><Size>'+(icon?24:120)+'</Size></X><Y><Size>'+(icon?24:28)+'</Size></Y></Placement>','\t<Variants>'];
 for(const [normal,highlight,pressed,fmt] of variants)lines.push('\t\t<Item>','\t\t\t<PushedOffset x="0" y="1" />',state('Normal',normal,fmt),state('Highlighted',highlight,fmt),state('Pushed',pressed,fmt),state('Disabled','Disabled',icon?null:'HoshiDim'),'\t\t\t<Reaction>button_click</Reaction>','\t\t\t<ReactionRightClick>executeRightClick</ReactionRightClick>','\t\t\t<ReactionOnUp>true</ReactionOnUp>','\t\t</Item>');
 lines.push('\t</Variants>','\t<TextStyle><Align>ALIGNY_MIDDLE</Align></TextStyle>','</WidgetButton>','');
 write(dir+'T/'+name+'.(WidgetButton).xdb',lines.join('\n'))
};
const active=['Active','ActiveHot','Pressed','FmtBtnGold'];
button('BtnBrown',[['Normal','Hover','Pressed','FmtBtnTan'],active]);
button('HoshiNav',[['Nav','Hover','Pressed','FmtBtnTan'],active]);
button('BtnBlood',[['Danger','DangerHot','Pressed','HoshiDanger']]);
button('APHLaunchButton',[['Active','ActiveHot','Pressed','FmtLaunchBB']]);
let templates=fs.readFileSync(dir+'Templates.(WidgetPanel).xdb','utf8');
const icons={TM_Chk:['Empty','Check'],HoshiGear:['Gear'],HoshiLock:['Lock','Open'],HoshiFold:['Fold','Expand'],HoshiMenu:['Menu','Close'],HoshiClose:['Close']};
for(let [name,v] of Object.entries(icons))button(name,v.map(x=>[x,x+'Hot',x]),true);
for(const name of [...Object.keys(icons),'HoshiNav'])if(!templates.includes('T/'+name+'.'))templates=templates.replace('</Children>','\t<Item href="T/'+name+'.(WidgetButton).xdb#xpointer(/WidgetButton)"/>\n\t</Children>');
write(dir+'Templates.(WidgetPanel).xdb',templates);
write(dir+'T/tex/LEdt.(WidgetLayerTiledTexture).xdb',fs.readFileSync(skin+'Entry.(WidgetLayerTiledTexture).xdb','utf8').replace('href="Entry.', 'href="../../Hoshi/Entry.'));
