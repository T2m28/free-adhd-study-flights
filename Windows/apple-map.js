'use strict';
// Apple owns and draws every basemap. Our overlays contain only bundled airport
// coordinates and the simulated route. No Apple map tiles are cached by the app.
const AppleFlightMap = (() => {
  const config = JSON.parse(document.getElementById('map-config').textContent);
  const channel = 'locked-in-flight.map.v1';
  const tokenKey = 'locked-in-flight.mapkit-browser-token';
  const sdkURL = 'https://cdn.apple-mapkit.com/mk/6/mapkit.core.js';
  const coord = p => new mapkit.Coordinate(p[0],p[1]);
  const wrap = lon => ((lon+540)%360)-180;
  const closeTo = (a,b) => Math.abs(a-b) < 1e-12;
  let runtimeToken='', sdkPromise=null, sdkToken='', corePromise=null;
  function token() {
    try {return runtimeToken || localStorage.getItem(tokenKey) || config.token || '';}
    catch {return runtimeToken || config.token || '';}
  }
  function sdk() {
    const current=token();
    if(!current)return Promise.reject(Error('No browser token is configured.'));
    if(sdkPromise && sdkToken===current)return sdkPromise;
    sdkToken=current;
    if(!corePromise)corePromise=new Promise((ok,no)=>{
      const s=document.createElement('script');s.async=true;s.crossOrigin='anonymous';s.src=sdkURL;
      const timer=setTimeout(()=>failed(),16000);
      function failed(){clearTimeout(timer);corePromise=null;s.remove();no(Error('Apple Maps could not be reached.'));}
      s.onload=()=>{clearTimeout(timer);window.mapkit?ok(window.mapkit):failed();};s.onerror=failed;document.head.append(s);
    });
    const initializing=corePromise.then(mk => new Promise((ok,no)=>{
      let connected=false, loaded=false, finished=false;
      const timeout=setTimeout(()=>stop(Error('Apple Maps did not finish connecting. Check your connection and token.')),18000);
      function stop(error){
        if(finished)return;finished=true;clearTimeout(timeout);
        mk.removeEventListener('configuration-change',onConfig);mk.removeEventListener('error',onError);
        error?no(error):ok(mk);
      }
      function onConfig(e){if(e.status==='Initialized'||e.status==='Refreshed'){connected=true;if(loaded)stop();}}
      function onError(e){stop(Error('Apple Maps could not connect ('+(e.status||'authorization error')+'). Check your browser token and its allowed domain.'));}
      mk.addEventListener('configuration-change',onConfig);mk.addEventListener('error',onError);
      try {
        mk.init({language:'en',authorizationCallback:done=>done(current)});
        Promise.resolve(mk.load('full-map')).then(()=>{loaded=true;if(connected)stop();},()=>stop(Error('The Apple Maps libraries could not load.')));
      } catch {stop(Error('Apple Maps could not initialize in this browser.'));}
    }));
    sdkPromise=initializing;
    initializing.catch(()=>{if(sdkPromise===initializing)sdkPromise=null;});
    return initializing;
  }
  function publicToken(value){
    try {
      if(value.length>16000||!/^[-_A-Za-z0-9]+\.[-_A-Za-z0-9]+\.[-_A-Za-z0-9]+$/.test(value))return false;
      const decode=s=>JSON.parse(atob(s.replace(/-/g,'+').replace(/_/g,'/')));
      const [h,b]=value.split('.'),claims=decode(b);
      return decode(h).alg==='ES256'&&claims&&typeof claims==='object'&&Object.keys(claims).length&&
        (!('scope' in claims)||(Array.isArray(claims.scope)?claims.scope:String(claims.scope).split(/\s+/)).includes('mapkit_js'));
    }catch{return false;}
  }
  const linkFor = ([lat,lon]) => 'https://maps.apple.com/frame?center='+encodeURIComponent(lat.toFixed(5)+','+lon.toFixed(5))+'&map=hybrid';
  function bounds(points) {
    // Drop the largest gap in the longitude ring, so e.g. Fiji–Samoa fits over the Pacific.
    const lons=points.map(p=>(p[1]+360)%360).sort((a,b)=>a-b);
    let largest=-1,i0=0;
    for(let i=0;i<lons.length;i++){let gap=(i+1===lons.length?lons[0]+360:lons[i+1])-lons[i];if(gap>largest){largest=gap;i0=(i+1)%lons.length;}}
    const width=360-largest, ys=points.map(p=>p[0]), south=Math.min(...ys),north=Math.max(...ys);
    return new mapkit.CoordinateRegion(coord([(north+south)/2,wrap(lons[i0]+width/2)]),
      new mapkit.CoordinateSpan(Math.min(170,Math.max(.4,(north-south)*1.45)),Math.min(359,Math.max(.55,width*1.45))));
  }
  function segments(points) {
    const result=[[points[0]]];
    for(let i=1;i<points.length;i++){
      const a=points[i-1],b=points[i],d=b[1]-a[1],part=result.at(-1);
      if(Math.abs(d)>180){
        const edge=d>0?-180:180,unwrapped=b[1]+(d>0?-360:360);
        const t=(edge-a[1])/(unwrapped-a[1]||1),lat=a[0]+(b[0]-a[0])*t;
        part.push([lat,edge]);result.push([[lat,-edge],b]);
      }else part.push(b);
    }
    return result;
  }

  class MapSurface {
    constructor(host,airports,onPick,insideBridge=false) {
      this.host=host;this.airports=airports;this.onPick=onPick;this.reduced=matchMedia('(prefers-reduced-motion: reduce)');
      this.dead=false;this.generation=0;this.label='ROUTE PREVIEW';this.fraction=0;this.active=false;this.focusPlane=false;this.lastCamera=0;
      this.el=document.createElement('div');this.el.className='apple-surface';host.replaceChildren(this.el);
      this.el.innerHTML=`<div class="apple-canvas" aria-label="Apple Maps"></div>
        <div class="map-top"><div class="map-kicker"><span class="ring"></span><span class="apple-label">ROUTE PREVIEW</span></div></div>
        <div class="apple-notice"><div class="apple-card"><span class="eyebrow">APPLE MAPS</span><h2 class="notice-title"></h2>
        <p class="notice-text" role="status"></p><div class="notice-links"><a class="primary apple-link" target="_blank" rel="noopener noreferrer">Open in Apple Maps ↗</a><a class="dest-link" target="_blank" rel="noopener noreferrer">Destination ↗</a>
        <button type="button" class="outline token-open">Connect Apple Maps</button><button type="button" class="outline map-retry" hidden>Retry</button></div>
        <form class="token-form" hidden><label>Public MapKit JS token<input class="search token-input" type="password" autocomplete="off" spellcheck="false"></label>
        <small>Use an <a href="https://developer.apple.com/documentation/mapkitjs/creating-a-maps-token" target="_blank" rel="noopener noreferrer">Apple Maps browser token</a> for <b class="token-domain"></b>. Never enter a signing key.</small><button class="outline" type="submit">Apply token</button></form></div></div>
        <div class="apple-controls" hidden><button type="button" class="fit" title="Show the entire route">Fit route</button><button type="button" class="follow" title="Follow the aircraft">Follow</button><button type="button" class="style" title="Change map style">Satellite</button></div>`;
      this.$=s=>this.el.querySelector(s);this.link=this.$('.apple-link');this.notice=this.$('.apple-notice');
      this.$('.token-domain').textContent=location.hostname||'the hosted map page';
      this.$('.fit').onclick=()=>this.fit();this.$('.follow').onclick=()=>this.follow();this.$('.style').onclick=()=>this.changeStyle();
      this.$('.token-open').onclick=()=>{const f=this.$('.token-form');f.hidden=!f.hidden;if(!f.hidden)this.$('.token-input').focus();};
      this.$('.token-form').onsubmit=e=>{
        e.preventDefault();const field=this.$('.token-input'),v=field.value.trim();
        if(!publicToken(v)){this.$('.notice-text').textContent='Enter a public Apple Maps browser token. Private keys cannot be used here.';return;}
        runtimeToken=v;try{localStorage.setItem(tokenKey,v);}catch{}
        field.value='';this.$('.token-form').hidden=true;this.connect();
      };
      this.$('.map-retry').onclick=()=>this.remote?this.embed():this.connect();
      this.offline=()=>{if(!this.remote)this.message('Apple Maps is offline','Your flight timer and log still work. Reconnect to load the map.','retry');};
      this.online=()=>{if(!this.remote){if(this.map){this.notice.hidden=true;this.$('.apple-controls').hidden=false;}else this.connect();}};
      window.addEventListener('offline',this.offline);window.addEventListener('online',this.online);
      this.remote=location.protocol==='file:'&&!insideBridge;
      if(this.remote)this.embed();else this.connect();
    }
    message(title,text,kind='setup'){
      this.notice.hidden=false;this.$('.notice-title').textContent=title;this.$('.notice-text').textContent=text;
      this.$('.apple-controls').hidden=true;this.$('.token-open').hidden=this.remote||kind==='loading';
      this.$('.map-retry').hidden=kind!=='retry';this.$('.token-form').hidden=true;
    }
    async connect(){
      const generation=++this.generation;
      if(!token()){this.message('Connect your map','Apple Maps needs a browser token for the live map. You can still start a flight or open the selected location in Apple Maps.');return;}
      this.message('Loading Apple Maps','Connecting to Apple for the area in view.','loading');
      try{
        const mk=await sdk();if(this.dead||generation!==this.generation)return;
        if(!this.map){
          this.map=new mk.Map(this.$('.apple-canvas'),{colorScheme:mk.Map.ColorSchemes.Dark,mapType:mk.Map.MapTypes.Standard,showsZoomControl:true,showsMapTypeControl:false});
          this.runtimeError=e=>{sdkPromise=null;this.message('Apple Maps is unavailable',e.status==='Too Many Requests'?'The Apple Maps request limit has been reached. Try again later.':'MapKit could not connect. Check your token and internet connection.','retry');};
          mk.addEventListener('error',this.runtimeError);
          this.move=()=>this.extraPins();
          this.map.addEventListener('region-change-end',this.move);
          this.map.addEventListener('select',e=>{if(!this.active && this.onPick && e.annotation?.data?.airport)this.onPick(e.annotation.data.airport);});
          this.$('.apple-canvas').addEventListener('pointerdown',()=>{this.focusPlane=false;});
          this.draw();
        }
        this.notice.hidden=true;this.$('.apple-controls').hidden=false;this.fit(true);
        this.$('.follow').hidden=!this.active;this.lastFraction=undefined;this.update(this.fraction,this.active);if(this.active)this.follow();
      }catch(e){if(!this.dead&&generation===this.generation)this.message('Apple Maps is unavailable',e.message||'Try connecting again.','retry');}
    }
    setLabel(label){this.label=label;this.$('.apple-label').textContent=label;if(this.remote)this.post();}
    setRoute(from,to){
      if(this.from?.code===from.code&&this.to?.code===to.code)return;
      this.from=from;this.to=to;this.route=FlightMath.path(from.coord,to.coord);
      this.points=Array.from({length:129},(_,i)=>this.route.at(i/128));
      this.lastFraction=undefined;this.fraction=0;this.link.href=linkFor(from.coord);this.link.textContent=from.code+' in Apple Maps ↗';this.$('.dest-link').textContent=to.code+' ↗';this.$('.dest-link').href=linkFor(to.coord);this.draw();
      if(this.remote)this.post();
    }
    fit(immediate=false){this.focusPlane=false;if(this.map&&this.points)this.map.setRegionAnimated(bounds(this.points),!immediate&&!this.reduced.matches);}
    follow(){
      if(!this.map||!this.active||!this.route)return;this.focusPlane=true;
      this.map.setCenterAnimated(coord(this.route.at(this.fraction)),false);
      this.map.setCameraDistanceAnimated(32000,!this.reduced.matches);
    }
    changeStyle(){if(!this.map)return;const m=mapkit.Map.MapTypes,isSat=this.map.mapType===m.Hybrid;this.map.mapType=isSat?m.Standard:m.Hybrid;this.$('.style').textContent=isSat?'Satellite':'Standard';}
    draw(){
      if(!this.map||!this.route)return;
      this.map.removeAnnotations(this.pins||[]);this.map.removeAnnotations(this.near||[]);this.near=[];
      this.map.removeOverlays(this.lines||[]);
      this.lines=segments(this.points).map(p=>new mapkit.PolylineOverlay(p.map(coord),{style:new mapkit.Style({lineWidth:3,strokeColor:'#96c4ff',strokeOpacity:.92})}));
      this.map.addOverlays(this.lines);
      this.pins=[this.from,this.to].map(a=>new mapkit.MarkerAnnotation(coord(a.coord),{title:a.code,subtitle:a.city,color:'#34393f',glyphText:'✈',data:{airport:a}}));
      this.map.addAnnotations(this.pins);if(this.plane){this.map.removeAnnotation(this.plane);this.plane=null;}
      this.extraPins();
    }
    extraPins(){
      if(!this.map||!this.from||this.dead)return;const region=this.map.region;
      if(!region?.span)return;
      const cells=new Set(), near=[];
      if(this.onPick&&!this.active)for(const a of this.airports){
        if(a===this.from||a===this.to)continue;
        const x=wrap(a.coord[1]-region.center.longitude)/Math.max(.01,region.span.longitudeDelta),y=(a.coord[0]-region.center.latitude)/Math.max(.01,region.span.latitudeDelta);
        if(Math.abs(x)>.52||Math.abs(y)>.52)continue;const cell=Math.floor((x+.53)*6)+':'+Math.floor((y+.53)*4);
        if(cells.has(cell))continue;cells.add(cell);near.push(a);
      }
      const signature=near.map(a=>a.code).join('/');if(signature===this.nearSignature&&this.near?.length===near.length)return;
      this.nearSignature=signature;this.map.removeAnnotations(this.near||[]);
      this.near=near.map(a=>new mapkit.Annotation(coord(a.coord),()=>{const e=document.createElement('span');e.className='airport-pin';e.textContent=a.code;return e;},{title:a.city+' ('+a.code+')',data:{airport:a},animates:false}));
      this.map.addAnnotations(this.near);
    }
    update(f,active,now=performance.now()){
      if(!this.route)return;
      const changed=this.active!==active;this.active=active;this.fraction=f;
      if(Number.isFinite(this.lastFraction)&&closeTo(f,this.lastFraction)&&!changed)return;
      this.lastFraction=f;const p=this.route.at(f);
      if(this.lastLink===undefined||now-this.lastLink>500||changed){this.link.href=linkFor(active?p:this.from.coord);this.link.textContent=active?'Aircraft in Apple Maps ↗':this.from.code+' in Apple Maps ↗';this.lastLink=now;}
      if(this.remote){this.post();return;}if(!this.map)return;
      if(changed){this.extraPins();if(active)this.follow();}
      this.$('.follow').hidden=!active;
      if(!active){if(this.plane){this.map.removeAnnotation(this.plane);this.plane=null;}return;}
      if(!this.plane){
        this.jet=document.createElement('span');this.jet.className='flight-jet';this.jet.textContent='✈';
        this.plane=new mapkit.Annotation(coord(p),()=>this.jet,{title:'Aircraft',animates:false,anchorOffset:new DOMPoint(0,-15),displayPriority:1000,enabled:false});
        this.map.addAnnotation(this.plane);
      }else this.plane.coordinate=coord(p);
      const q=this.route.at(FlightMath.clamp(f+(f>.99999?-.00001:.00001),0,1)),a=p[0]*Math.PI/180,b=q[0]*Math.PI/180,delta=wrap(q[1]-p[1])*Math.PI/180;
      let bearing=Math.atan2(Math.sin(delta)*Math.cos(b),Math.cos(a)*Math.sin(b)-Math.sin(a)*Math.cos(b)*Math.cos(delta))*180/Math.PI;
      this.jet.style.transform='rotate('+(bearing-90+(f>.99999?180:0)-this.map.rotation)+'deg)';
      if(this.focusPlane&&now-this.lastCamera>100){this.map.setCenterAnimated(coord(p),false);this.lastCamera=now;}
    }
    embed(){
      clearTimeout(this.bridgeTimer);this.frame?.remove();if(this.handler)window.removeEventListener('message',this.handler);
      this.bridgeReady=false;this.message('Loading Apple Maps','Connecting to the map for your selected route.','loading');
      const frame=this.frame=document.createElement('iframe'),u=new URL(config.page);u.hash='apple-map-only';
      frame.title='Interactive Apple flight map';frame.className='apple-frame';frame.referrerPolicy='no-referrer';
      frame.setAttribute('sandbox','allow-scripts allow-same-origin allow-popups allow-popups-to-escape-sandbox allow-forms');this.expectedOrigin=u.origin;
      this.handler=e=>{
        if(e.origin!==this.expectedOrigin||e.source!==frame.contentWindow||e.data?.channel!==channel)return;
        if(e.data.type==='ready'){this.bridgeReady=true;clearTimeout(this.bridgeTimer);this.post();this.notice.hidden=true;this.$('.map-top').hidden=true;}
        if(e.data.type==='pick'&&this.onPick&&!this.active){const a=this.airports.find(a=>a.code===e.data.code);if(a)this.onPick(a);}
      };
      window.addEventListener('message',this.handler);frame.src=u.href;this.$('.apple-canvas').append(frame);
      this.bridgeTimer=setTimeout(()=>{if(!this.dead&&!this.bridgeReady)this.message('Apple Maps is unavailable','The hosted Apple Maps view could not be reached. Check your connection. Your timer and log stay on this device.','retry');},6500);
    }
    post(){
      if(!this.bridgeReady||!this.from)return;
      this.frame.contentWindow.postMessage({channel,type:'view',from:this.from.code,to:this.to.code,f:this.fraction,active:this.active,label:this.label,selectable:!!this.onPick},this.expectedOrigin);
    }
    destroy(){this.dead=true;this.generation++;clearTimeout(this.bridgeTimer);if(this.handler)window.removeEventListener('message',this.handler);if(this.runtimeError)mapkit.removeEventListener('error',this.runtimeError);window.removeEventListener('offline',this.offline);window.removeEventListener('online',this.online);if(this.map)this.map.destroy();this.el.remove();}
    static receiveBridge(){
      if(window.parent===window || location.protocol!=='https:')return;
      document.body.className='map-only';const host=document.createElement('section');host.className='atlas';document.body.replaceChildren(host);
      // The parsed catalog must be retained before removing the top-level app markup.
      const airports=bridgeCatalog.map(([code,city,name,,lat,lon])=>({code,city,name,coord:[lat,lon]})),codes=new Map(airports.map(a=>[a.code,a]));
      const up=(type,data={})=>window.parent.postMessage({channel,type,...data},'*'); // file:// is an opaque origin.
      let selectable=false;
      const surface=new MapSurface(host,airports,a=>{if(selectable)up('pick',{code:a.code});},true);
      window.addEventListener('message',e=>{
        if(e.source!==window.parent||e.origin!=='null'||e.data?.channel!==channel||e.data.type!=='view')return;
        const {from,to,f,active,label}=e.data;if(!codes.has(from)||!codes.has(to)||from===to||!Number.isFinite(f)||f<0||f>1||typeof active!=='boolean')return;
        selectable=e.data.selectable===true;
        const changed=surface.from?.code!==from||surface.to?.code!==to;
        surface.setRoute(codes.get(from),codes.get(to));if(changed)surface.fit(true);
        if(['ROUTE PREVIEW','IN FLIGHT','FLIGHT PAUSED','ARRIVAL','SAVED ROUTE'].includes(label))surface.setLabel(label);
        surface.update(f,active);
      });
      up('ready');
    }
  }
  const bridgeCatalog = location.hash==='#apple-map-only'?JSON.parse(document.getElementById('catalog').textContent):null;
  return MapSurface;
})();
