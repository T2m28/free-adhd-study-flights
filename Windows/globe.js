'use strict';
class FlightGlobe {
  constructor(airports,onPick) {
    this.map=document.getElementById('map'); this.base=document.getElementById('earth'); this.top=document.getElementById('overlay');
    this.pen=this.top.getContext('2d'); this.airports=airports; this.pick=onPick;
    this.width=1; this.height=1; this.cam={lat:50,lon:1,zoom:1}; this.target={...this.cam}; this.hits=[]; this.dirty=true;
    this.reduced=matchMedia('(prefers-reduced-motion: reduce)'); this.image=document.getElementById('earth-source'); this.install();
    const imageReady=()=>{try{this.startGPU()}catch(e){this.startCPU()}this.ready=true;this.dirty=true};
    if(this.image.complete && this.image.naturalWidth)imageReady();else this.image.addEventListener('load',imageReady,{once:true});
    new ResizeObserver(()=>this.resize()).observe(this.map); this.resize();
  }
  startGPU() {
    const gl=this.base.getContext('webgl',{alpha:true,antialias:false,premultipliedAlpha:false});
    if(!gl)throw Error('Missing WebGL');
    const compile=(type,src)=>{const s=gl.createShader(type);gl.shaderSource(s,src);gl.compileShader(s);if(!gl.getShaderParameter(s,gl.COMPILE_STATUS))throw Error(gl.getShaderInfoLog(s));return s};
    const prog=gl.createProgram();
    gl.attachShader(prog,compile(gl.VERTEX_SHADER,'attribute vec2 p;void main(){gl_Position=vec4(p,0.,1.);}'));
    const precision=gl.getShaderPrecisionFormat(gl.FRAGMENT_SHADER,gl.HIGH_FLOAT).precision?'highp':'mediump';
    gl.attachShader(prog,compile(gl.FRAGMENT_SHADER,`precision ${precision} float;
      uniform vec2 size; uniform float radius; uniform vec3 forward, east, north; uniform sampler2D earth;
      void main(){vec2 p=(gl_FragCoord.xy-size*.5)/radius;float d=dot(p,p);if(d>1.){gl_FragColor=vec4(0.,0.,0.,0.);return;}
        float z=sqrt(max(0.,1.-d));vec3 q=p.x*east+p.y*north+z*forward;
        vec2 uv=vec2(atan(q.y,q.x)/6.28318530718+.5,.5-asin(clamp(q.z,-1.,1.))/3.14159265359);
        vec3 col=texture2D(earth,uv).rgb;float limb=pow(1.-z,2.4);
        col=col*(.86+.15*z)+vec3(.11,.20,.26)*limb;
        gl_FragColor=vec4(col,1.);}`));
    gl.linkProgram(prog);if(!gl.getProgramParameter(prog,gl.LINK_STATUS))throw Error('Cannot link map');
    gl.useProgram(prog);const buf=gl.createBuffer();gl.bindBuffer(gl.ARRAY_BUFFER,buf);
    gl.bufferData(gl.ARRAY_BUFFER,new Float32Array([-1,-1,1,-1,-1,1,-1,1,1,-1,1,1]),gl.STATIC_DRAW);
    const attr=gl.getAttribLocation(prog,'p');gl.enableVertexAttribArray(attr);gl.vertexAttribPointer(attr,2,gl.FLOAT,false,0,0);
    const texture=gl.createTexture();gl.bindTexture(gl.TEXTURE_2D,texture);
    gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR);gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE);gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE);
    const limit=gl.getParameter(gl.MAX_TEXTURE_SIZE);let img=this.image;
    if(limit<img.width){img=document.createElement('canvas');img.width=limit;img.height=Math.round(limit/2);img.getContext('2d').drawImage(this.image,0,0,img.width,img.height)}
    gl.texImage2D(gl.TEXTURE_2D,0,gl.RGB,gl.RGB,gl.UNSIGNED_BYTE,img);
    if(gl.getError()!==gl.NO_ERROR)throw Error('Map texture unavailable');
    const u={};for(const k of ['size','radius','forward','east','north'])u[k]=gl.getUniformLocation(prog,k);
    this.gpu={gl,u};this.base.addEventListener('webglcontextlost',event=>{event.preventDefault();this.startCPU();this.dirty=true},{once:true});
  }
  startCPU(){
    this.gpu=null;const old=this.base;this.base=document.createElement('canvas');this.base.id='earth';this.base.setAttribute('aria-hidden','true');old.replaceWith(this.base);
    this.cpu=this.base.getContext('2d');const atlas=document.createElement('canvas');atlas.width=2048;atlas.height=1024;
    const c=atlas.getContext('2d',{willReadFrequently:true});c.drawImage(this.image,0,0,atlas.width,atlas.height);this.pixels=c.getImageData(0,0,atlas.width,atlas.height).data;
    this.resize();
  }
  resize(){
    const box=this.map.getBoundingClientRect();this.width=Math.max(1,box.width);this.height=Math.max(1,box.height);
    const scale=Math.min(window.devicePixelRatio || 1,2), baseScale=this.cpu?Math.min(1,600/this.width,490/this.height):scale;
    for(const [canvas,k] of [[this.top,scale],[this.base,baseScale]]){canvas.width=Math.max(1,Math.round(this.width*k));canvas.height=Math.max(1,Math.round(this.height*k))}
    this.dirty=true;
  }
  get radius(){return Math.min(this.width,this.height)*.445*this.cam.zoom;}
  basis(){
    const lat=this.cam.lat*FlightMath.rad,lon=this.cam.lon*FlightMath.rad;
    return {f:[Math.cos(lat)*Math.cos(lon),Math.cos(lat)*Math.sin(lon),Math.sin(lat)],e:[-Math.sin(lon),Math.cos(lon),0],n:[-Math.sin(lat)*Math.cos(lon),-Math.sin(lat)*Math.sin(lon),Math.cos(lat)]};
  }
  earth(b){
    const c=this.base, r=this.radius*c.width/this.width;
    if(this.gpu){
      const {gl,u}=this.gpu;gl.viewport(0,0,c.width,c.height);gl.uniform2f(u.size,c.width,c.height);gl.uniform1f(u.radius,r);
      gl.uniform3fv(u.forward,b.f);gl.uniform3fv(u.east,b.e);gl.uniform3fv(u.north,b.n);gl.drawArrays(gl.TRIANGLES,0,6);return;
    }
    if(!this.cpu)return;
    const w=c.width,h=c.height, out=this.frame&&this.frame.width===w&&this.frame.height===h?this.frame:(this.frame=this.cpu.createImageData(w,h)),data=out.data;
    const pixels=this.pixels, pi=Math.PI;
    for(let y=0;y<h;y++){const ny=(h*.5-y-.5)/r;
      for(let x=0;x<w;x++){const i=4*(y*w+x),nx=(x+.5-w*.5)/r,z2=1-nx*nx-ny*ny;if(z2<0){data[i+3]=0;continue}const z=Math.sqrt(z2);
        const vx=nx*b.e[0]+ny*b.n[0]+z*b.f[0],vy=nx*b.e[1]+ny*b.n[1]+z*b.f[1],vz=ny*b.n[2]+z*b.f[2];
        const src=4*(FlightMath.clamp(Math.floor((.5-Math.asin(FlightMath.clamp(vz,-1,1))/pi)*1024),0,1023)*2048+ (Math.floor((Math.atan2(vy,vx)/(2*pi)+.5)*2048) & 2047));
        const limb=(1-z)*(1-z),bright=.86+.15*z;data[i]=pixels[src]*bright+28*limb;data[i+1]=pixels[src+1]*bright+51*limb;data[i+2]=pixels[src+2]*bright+66*limb;data[i+3]=255;
      }}
    this.cpu.putImageData(out,0,0);
  }
  project(v,b){return [this.width/2+this.radius*FlightMath.dot(v,b.e),this.height/2-this.radius*FlightMath.dot(v,b.n),FlightMath.dot(v,b.f)]}
  setRoute(from,to){
    this.from=from;this.to=to;this.route=FlightMath.path(from.coord,to.coord);
    this.points=Array.from({length:193},(_,i)=>FlightMath.vec(this.route.at(i/192)));this.dirty=true;
  }
  fit(immediate=false){
    if(!this.route)return;const [lat,lon]=this.route.at(.5);
    this.target={lat,lon,zoom:FlightMath.clamp(.82/Math.max(.001,Math.sin(Math.min(Math.PI/2,this.route.km/12742))),.88,12)};
    if(immediate)this.cam={...this.target};this.dirty=true;
  }
  zoom(f){this.target.zoom=FlightMath.clamp(this.target.zoom*f,.72,52);this.dirty=true}
  install(){
    const el=this.map,points=new Map();let moved=0,pinch=0;
    el.addEventListener('pointerdown',e=>{if(e.button!==0)return;el.focus({preventScroll:true});el.setPointerCapture(e.pointerId);points.set(e.pointerId,[e.clientX,e.clientY]);if(points.size===1){moved=0;pinch=0}});
    el.addEventListener('pointermove',e=>{const prev=points.get(e.pointerId);if(!prev)return;
      const dx=e.clientX-prev[0],dy=e.clientY-prev[1];moved+=Math.abs(dx)+Math.abs(dy);points.set(e.pointerId,[e.clientX,e.clientY]);
      if(points.size===2){const [a,b]=points.values(),n=Math.hypot(a[0]-b[0],a[1]-b[1]);if(pinch>0&&n>0)this.zoom(n/pinch);pinch=n;return}
      const angle=60/Math.max(1,this.radius);this.target.lon=FlightMath.wrap(this.target.lon-dx*angle/Math.max(.24,Math.cos(this.cam.lat*FlightMath.rad)));this.target.lat=FlightMath.clamp(this.target.lat+dy*angle,-88,88);this.dirty=true;
    });
    el.addEventListener('pointerup',e=>{if(!points.has(e.pointerId))return;points.delete(e.pointerId);pinch=0;
      if(moved>7||points.size)return;const box=el.getBoundingClientRect(),x=e.clientX-box.left,y=e.clientY-box.top;
      const hit=this.hits.find(p=>Math.hypot(x-p.x,y-p.y)<13);if(hit)this.pick(hit.airport);
    });
    el.addEventListener('pointercancel',e=>{points.delete(e.pointerId);pinch=0});
    el.addEventListener('wheel',e=>{e.preventDefault();const dy=e.deltaY*(e.deltaMode===1?16:e.deltaMode===2?el.clientHeight:1);this.zoom(Math.exp(-FlightMath.clamp(dy,-300,300)*.0018))},{passive:false});
    el.addEventListener('keydown',e=>{if(e.ctrlKey||e.metaKey||e.altKey)return;
      const d=12/Math.sqrt(this.target.zoom);
      switch(e.key){case '+':case '=':this.zoom(1.25);break;case '-':this.zoom(.8);break;
        case 'ArrowLeft':this.target.lon=FlightMath.wrap(this.target.lon-d);break;case 'ArrowRight':this.target.lon=FlightMath.wrap(this.target.lon+d);break;
        case 'ArrowDown':this.target.lat=FlightMath.clamp(this.target.lat-d,-88,88);break;case 'ArrowUp':this.target.lat=FlightMath.clamp(this.target.lat+d,-88,88);break;default:return}
      this.dirty=true;e.preventDefault();
    });
    document.getElementById('map-plus').onclick=()=>this.zoom(1.45);document.getElementById('map-minus').onclick=()=>this.zoom(1/1.45);
    document.getElementById('map-world').onclick=()=>{this.target.zoom=1;this.dirty=true};
    document.getElementById('map-fit').onclick=()=>this.fit();
  }
  update(fraction,moving,now){
    if(!this.ready||!this.route)return;
    const alpha=this.reduced.matches?1:1-Math.exp(-Math.min((now-(this.lastTime||now-32))/1000,.2)*15);this.lastTime=now;
    let changed=false;
    for(const k of ['lat','lon','zoom']){const d=k==='lon'?FlightMath.wrap(this.target[k]-this.cam[k]):this.target[k]-this.cam[k];if(Math.abs(d)>.0001){this.cam[k]+=d*alpha;changed=true}else this.cam[k]=this.target[k]}
    if(!changed&&!this.dirty&&this.prevF===fraction&&this.prevMoving===moving)return;
    const b=this.basis();if(changed||this.dirty)this.earth(b);this.dirty=false;this.prevF=fraction;this.prevMoving=moving;
    const w=this.width,h=this.height,c=this.pen;c.setTransform(this.top.width/w,0,0,this.top.height/h,0,0);c.clearRect(0,0,w,h);
    const rect={left:0,top:0,right:w,bottom:h}, project=v=>this.project(v,b), grid=this.cam.zoom<2.8;
    if(grid){c.strokeStyle='rgba(236,245,249,.13)';c.lineWidth=.6;c.setLineDash([]);
      for(let lat=-60;lat<=60;lat+=30){const vs=[];for(let lon=-180;lon<=180;lon+=4)vs.push(FlightMath.vec([lat,lon]));this.drawLine(vs,b)}
      for(let lon=-180;lon<180;lon+=30){const vs=[];for(let lat=-90;lat<=90;lat+=4)vs.push(FlightMath.vec([lat,lon]));this.drawLine(vs,b)}
    }
    c.lineCap='round';c.lineJoin='round';c.lineWidth=4;c.strokeStyle='#101416b0';this.drawLine(this.points,b);c.lineWidth=1.6;c.strokeStyle='#fff';c.setLineDash(moving?[5,5]:[]);this.drawLine(this.points,b);c.setLineDash([]);
    if(moving){const past=this.points.slice(0,Math.floor(fraction*192)+1);past.push(FlightMath.vec(this.route.at(fraction)));c.strokeStyle='#fff';c.lineWidth=2.7;this.drawLine(past,b)}
    let blocked=[],seen=new Set();this.hits=[];
    const visible=(p,pad=0)=>p[2]>.015&&p[0]>=rect.left+pad&&p[1]>=rect.top+pad&&p[0]<=rect.right-pad&&p[1]<=rect.bottom-pad;
    const textTag=(s,x,y,align,big)=>{
      c.font=big?'600 12px Consolas, monospace':'500 10px system-ui, sans-serif';const sw=c.measureText(s).width+11,sh=big?22:17;
      const box=[align==='left'?x:x-sw,y-sh/2,sw,sh];if(!big&&blocked.some(a=>box[0]<a[0]+a[2]+4&&box[0]+box[2]+4>a[0]&&box[1]<a[1]+a[3]+3&&box[1]+box[3]+3>a[1]))return false;
      if(box[0]<2||box[1]<2||box[0]+sw>w-2||box[1]+sh>h-2)return false;blocked.push(box);
      c.fillStyle=big?'rgba(15,18,20,.89)':'rgba(13,17,20,.55)';c.beginPath();c.roundRect(...box,3);c.fill();
      if(big){c.lineWidth=.7;c.strokeStyle='#f0f3f5a8';c.stroke()}
      c.fillStyle=big?'#fff':'#ebf2f2';c.textBaseline='middle';c.fillText(s,box[0]+5.5,y+.5);return true;
    };
    const f=project(this.from.vector),t=project(this.to.vector),fromLeft=f[0]<=t[0];
    for(const [a,p,left] of [[this.from,f,fromLeft],[this.to,t,!fromLeft]]){
      if(!visible(p))continue;this.hits.push({x:p[0],y:p[1],airport:a});
      c.fillStyle='#192025';c.strokeStyle='#fff';c.lineWidth=2;c.beginPath();c.arc(p[0],p[1],4.5,0,2*Math.PI);c.fill();c.stroke();
      textTag(a.code,p[0]+(left?-9:9),p[1],left?'right':'left',true);
    }
    for(const a of this.airports){if(a===this.from||a===this.to)continue;const p=project(a.vector);if(!visible(p,9))continue;
      const cell=Math.floor(p[0]/75)+','+Math.floor(p[1]/57);if(seen.has(cell)||[f,t].some(q=>q[2]>0&&Math.hypot(p[0]-q[0],p[1]-q[1])<19))continue;seen.add(cell);
      this.hits.push({x:p[0],y:p[1],airport:a});c.fillStyle='#fff';c.beginPath();c.arc(p[0],p[1],1.9,0,Math.PI*2);c.fill();
      if(this.hits.length<16 && p[1]>55 && p[1]<h-48)textTag(a.city||a.code,p[0]+5,p[1],'left',false);
    }
    if(moving){
      const here=project(FlightMath.vec(this.route.at(fraction))),there=project(FlightMath.vec(this.route.at(Math.min(1,fraction+.001))));if(visible(here)){
        c.save();c.translate(here[0],here[1]);c.rotate(Math.atan2(there[1]-here[1],there[0]-here[0])+Math.PI/2);
        c.shadowColor='#080c11';c.shadowBlur=4;c.fillStyle='white';c.strokeStyle='#1f282d';c.lineWidth=.7;
        c.beginPath();c.moveTo(0,-12);c.bezierCurveTo(2,-11,1.7,-6,1.9,-3);c.lineTo(11,3);c.lineTo(11,4.7);c.lineTo(2,.8);c.lineTo(1.5,7);c.lineTo(4.5,9.3);c.lineTo(4.5,10.3);c.lineTo(0,9);c.lineTo(-4.5,10.3);c.lineTo(-4.5,9.3);c.lineTo(-1.5,7);c.lineTo(-2,.8);c.lineTo(-11,4.7);c.lineTo(-11,3);c.lineTo(-1.9,-3);c.bezierCurveTo(-1.7,-6,-2,-11,0,-12);c.fill();c.stroke();c.restore();
      }}
  }
  drawLine(points,b){const c=this.pen;c.beginPath();let previous=false;for(const v of points){const p=this.project(v,b);if(p[2]<0){previous=false;continue}if(previous)c.lineTo(p[0],p[1]);else c.moveTo(p[0],p[1]);previous=true}c.stroke()}
}
