'use strict';
(() => {
  const $=id=>document.getElementById(id);
  if (location.hash === '#apple-map-only') { AppleFlightMap.receiveBridge(); return; }
  const norm=s=>s.normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase();
  const airports=JSON.parse($('catalog').textContent).map(([code,city,name,country,lat,lon,localCity])=>({code,city,name,country,coord:[lat,lon],vector:FlightMath.vec([lat,lon]),search:norm([code,city,name,country,localCity].join(' '))}));
  const codes=new Map(airports.map(a=>[a.code,a]));
  const key='locked-in-flight.portable.v1', defaults={from:'LHR',to:'CDG',volume:45,flight:null,log:[]};
  let saved={...defaults}, storageOK=true,clock=null,route=null,nearest=null,selecting='from',locationID=0,lastText='',lastPaint=0,landingTimer=0;
  function normalize(value){
    const s={...defaults};
    if(value&&typeof value==='object'){
      if(codes.has(value.from)&&codes.has(value.to)&&value.from!==value.to){s.from=value.from;s.to=value.to}
      if(Number.isFinite(value.volume))s.volume=FlightMath.clamp(Math.round(value.volume),0,100);
      if(Array.isArray(value.log))s.log=value.log.filter(r=>r&&typeof r.id==='string'&&codes.has(r.from)&&codes.has(r.to)&&Number.isFinite(r.seconds)&&Number.isFinite(r.km)&&Number.isFinite(r.date)&&r.date>=0&&r.date<=8640000000000000&&typeof r.completed==='boolean');
      const f=value.flight;
      if(f&&typeof f.id==='string'&&['flying','paused','arrived'].includes(f.phase)&&Number.isFinite(f.elapsed)&&f.elapsed>=0&&Number.isFinite(f.started)&&Number.isFinite(f.anchor))s.flight=f;
    }
    return s;
  }
  try{saved=normalize(JSON.parse(localStorage.getItem(key)))}catch(e){if(e.name!=='SyntaxError')storageOK=false}
  function persist(){try{localStorage.setItem(key,JSON.stringify(saved))}catch(e){storageOK=false}storageHint()}
  function storageHint(){if(!storageOK)$('local-note').textContent='Storage is unavailable. This session will last until you close this page.'}
  function live(text){$('status').textContent=text}
  function elapsed(now=Date.now()){const f=saved.flight;return f?Math.min(clock.duration,Math.max(0,f.elapsed+(f.phase==='flying'?(now-f.anchor)/1000:0))):0}
  const distText=km=>Math.round(km).toLocaleString('en-US')+' km';
  const durationText=sec=>{const m=Math.ceil(sec/60);return m>=60?Math.floor(m/60)+'h '+String(m%60).padStart(2,'0')+'m':m+' min'};
  const timerText=sec=>{const t=Math.max(0,Math.ceil(sec)),h=Math.floor(t/3600),m=Math.floor(t/60)%60,s=t%60;return (h?h+':':'')+(h?String(m).padStart(2,'0'):m)+':'+String(s).padStart(2,'0')};
  function show(dialog){if(!dialog.open)dialog.showModal()}
  document.querySelectorAll('[data-close]').forEach(x=>x.onclick=()=>x.closest('dialog').close());
  for(const d of document.querySelectorAll('dialog'))d.addEventListener('click',e=>{if(e.target===d){const r=d.getBoundingClientRect();if(e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom)d.close()}});

  const flightMap=new AppleFlightMap($('flight-atlas'),airports,picked=>{if(saved.flight)return;const side=picked.code===saved.from?'from':'to';openSearch(side,picked.code)});
  function loadRoute(immediate=false){const a=codes.get(saved.from),b=codes.get(saved.to);flightMap.setRoute(a,b);route=flightMap.route;clock=FlightMath.profile(route.km);flightMap.fit(immediate);refresh()}
  function refresh(){
    const a=codes.get(saved.from),b=codes.get(saved.to),f=saved.flight,arrived=f?.phase==='arrived',paused=f?.phase==='paused';
    const active=!!f&&!arrived;
    $('from-code').textContent=a.code;$('to-code').textContent=b.code;$('from-city').textContent=a.city||a.name;$('to-city').textContent=b.city||b.name;
    $('origin-open').disabled=$('dest-open').disabled=!!f;
    $('panel-title').textContent=arrived?'Touchdown':paused?'Flight paused':active?'In flight':'Flight deck';
    $('panel-label').textContent=arrived?'ARRIVAL BOARD':active?'FLIGHT MONITOR':'DEPARTURE BOARD';
    flightMap.setLabel(arrived?'ARRIVAL':active?(paused?'FLIGHT PAUSED':'IN FLIGHT'):'ROUTE PREVIEW');
    $('panel-intro').textContent=arrived?'Your focus session is in the flight log.':paused?'Your timer and cabin sound are paused.':active?'Your focus session is under way.':'Choose a route for your next focus session.';
    $('start').hidden=!!f;$('pause').hidden=$('end').hidden=!active;$('new').hidden=!arrived;$('pause').textContent=paused?'Resume flight':'Pause flight';$('flight-progress').hidden=!active;
    $('dist-label').textContent=active?'DISTANCE LEFT':'ROUTE DISTANCE';$('time-label').textContent=active?'TIME LEFT':'FLIGHT TIME';
    $('volume').value=saved.volume;$('volume-value').textContent=saved.volume+'%';
    lastText='';updateNumbers();storageHint();scheduleLanding();
  }
  function updateNumbers(){
    const f=saved.flight,sofar=elapsed(),position=clock.at(sofar),active=f&&f.phase!=='arrived';
    const time=active?timerText(clock.duration-sofar):durationText(clock.duration),dist=distText(active?Math.max(0,route.km-position.km):route.km);
    const phase=active?(f.phase==='paused'?'Paused':position.stage)+' · '+Math.round(f.phase==='paused'?0:position.speed)+' km/h':'';
    const text=time+'|'+dist+'|'+phase;if(text!==lastText){lastText=text;$('time-value').textContent=time;$('dist-value').textContent=dist;$('phase').textContent=phase;if(active)$('progress-value').style.width=(100*sofar/clock.duration)+'%'}
  }
  function scheduleLanding(){
    clearTimeout(landingTimer);if(saved.flight?.phase!=='flying')return;
    // Animation frames stop in minimized windows. Keep arrival independent of rendering.
    const ms=Math.ceil(Math.max(0,clock.duration-elapsed())*1000);
    landingTimer=setTimeout(()=>{if(saved.flight?.phase==='flying'&&elapsed()>=clock.duration)finish(true);else scheduleLanding()},Math.max(20,ms));
  }
  document.addEventListener('visibilitychange',()=>{if(!document.hidden&&saved.flight?.phase==='flying'&&elapsed()>=clock.duration)finish(true)});
  function finish(completed){
    const f=saved.flight;if(!f||f.phase==='arrived')return;const date=Date.now(),seconds=completed?clock.duration:elapsed(date);
    if(!saved.log.some(r=>r.id===f.id))saved.log.unshift({id:f.id,from:saved.from,to:saved.to,seconds,km:clock.at(seconds).km,completed,date:completed&&f.phase==='flying'?f.anchor+1000*Math.max(0,clock.duration-f.elapsed):date});
    saved.flight=completed?{...f,phase:'arrived',elapsed:seconds,anchor:date}:null;persist();silent();refresh();if($('log-dialog').open)renderLog();
    live(completed?'Flight complete. Your session has been saved.':'Flight ended and saved.');if(!completed)$('start').focus();
  }
  function tick(now){
    const f=saved.flight,calm=flightMap.reduced.matches,interval=calm?100:1000/30;
    if(now-lastPaint>=interval-.6){lastPaint=now;
      if(f?.phase==='flying'&&elapsed()>=clock.duration)finish(true);
      const time=elapsed(),position=clock.at(time);
      if(f)updateNumbers();flightMap.update(route.km?position.km/route.km:0,!!f,now);
    }
    requestAnimationFrame(tick);
  }
  let ctx=null,gain=null,filter=null;
  function sound(){
    if(!saved.volume||saved.flight?.phase!=='flying'){silent();return}
    try{
      if(!ctx){ctx=new AudioContext();gain=ctx.createGain();gain.gain.value=0;gain.connect(ctx.destination);
        const length=ctx.sampleRate*3,buffer=ctx.createBuffer(1,length,ctx.sampleRate),arr=buffer.getChannelData(0);let last=0;
        for(let i=0;i<length;i++){last=(last+.052*(Math.random()*2-1))/1.025;arr[i]=last*3.1}
        const noise=ctx.createBufferSource();noise.buffer=buffer;noise.loop=true;filter=ctx.createBiquadFilter();filter.type='lowpass';filter.frequency.value=880;
        noise.connect(filter);filter.connect(gain);noise.start();
        const hum=ctx.createOscillator(),soft=ctx.createGain();soft.gain.value=.028;hum.type='sine';hum.frequency.value=58;hum.connect(soft);soft.connect(gain);hum.start();
      }
      if(ctx.state==='suspended')ctx.resume().catch(()=>{});
      gain.gain.cancelScheduledValues(ctx.currentTime);
      gain.gain.setTargetAtTime(saved.volume/100*.56,ctx.currentTime,.12);
      gain.gain.setTargetAtTime(0,ctx.currentTime+Math.max(.15,clock.duration-elapsed()),.045);
    }catch{ /* Sound is optional if the browser lacks a playback device. */ }
  }
  function silent(){if(ctx&&gain){gain.gain.cancelScheduledValues(ctx.currentTime);gain.gain.setTargetAtTime(0,ctx.currentTime,.045)}}
  $('volume').oninput=e=>{saved.volume=+e.target.value;$('volume-value').textContent=saved.volume+'%';persist();sound()};
  $('start').onclick=()=>{if(saved.flight)return;const now=Date.now();saved.flight={id:globalThis.crypto?.randomUUID?.()||String(now)+'-'+Math.random().toString(36).slice(2),phase:'flying',started:now,anchor:now,elapsed:0};
    persist();sound();refresh();$('pause').focus();live('Flight started.')};
  $('pause').onclick=()=>{const f=saved.flight;if(!f||f.phase==='arrived')return;const now=Date.now();
    if(f.phase==='flying'&&elapsed(now)>=clock.duration){finish(true);return}
    if(f.phase==='flying'){f.elapsed=elapsed(now);f.phase='paused';silent()}else{f.anchor=now;f.phase='flying';sound()}
    persist();refresh();live(f.phase==='paused'?'Flight paused.':'Flight resumed.')};
  $('end').onclick=()=>show($('end-dialog'));$('confirm-end').onclick=()=>{$('end-dialog').close();finish(false)};
  $('new').onclick=()=>{saved.flight=null;persist();refresh();$('origin-open').focus()};
  let historyMap=null;
  function showLogMap(entry) {
    const host=$('log-map'); host.hidden=false;
    if(!historyMap)historyMap=new AppleFlightMap(host,airports,null);
    historyMap.setLabel('SAVED ROUTE');
    historyMap.setRoute(codes.get(entry.from),codes.get(entry.to));
    historyMap.fit(true); host.scrollIntoView({block:'nearest'});
  }
  $('log-dialog').addEventListener('close',()=>{ historyMap?.destroy(); historyMap=null; $('log-map').hidden=true; });
  function renderLog(){
    const list=$('log-list');list.replaceChildren();if(!saved.log.length){const p=document.createElement('p');p.className='empty';p.textContent='Your first session will appear here after you land or end a flight.';list.append(p);return}
    const date=new Intl.DateTimeFormat('en-US',{dateStyle:'medium',timeStyle:'short'});
    for(const r of saved.log){const line=document.createElement('button'),desc=document.createElement('span'),head=document.createElement('strong'),meta=document.createElement('small'),duration=document.createElement('small');
      line.className='log-row';line.type='button';line.setAttribute('aria-label','View route on Apple Maps: '+r.from+' to '+r.to);line.onclick=()=>showLogMap(r);head.textContent=r.from+' → '+r.to;meta.textContent=date.format(new Date(r.date))+' · '+(r.completed?'Arrived':'Ended early');duration.textContent=timerText(r.seconds)+' · '+distText(r.km);desc.append(head,meta);line.append(desc,duration);list.append(line)}
  }
  $('log-open').onclick=()=>{renderLog();show($('log-dialog'))};
  function openSearch(side,query=''){
    if(saved.flight)return;locationID++;selecting=side;nearest=null;$('airport-title').textContent=side==='from'?'Choose departure':'Choose arrival';$('airport-query').value=query;$('nearest').hidden=side!=='from';
    search();show($('airport-dialog'));$('airport-query').focus();$('airport-query').select();
  }
  function search(){
    const q=norm($('airport-query').value.trim()),invalid=selecting==='from'?saved.to:saved.from;
    const matches=(nearest&&!q?nearest:airports).filter(a=>a.code!==invalid&&(!q||a.search.includes(q)));
    if(q)matches.sort((a,b)=>(b.code.toLowerCase()===q)-(a.code.toLowerCase()===q)||(norm(b.city).startsWith(q))-(norm(a.city).startsWith(q)));
    $('airport-status').textContent=matches.length?(nearest&&!q?'Airports nearest to you':matches.length>45?'First 45 airports · refine your search':matches.length+' airport'+(matches.length===1?'':'s')):'No matching airports.';
    const box=$('airport-results');box.replaceChildren();box.scrollTop=0;
    for(const a of matches.slice(0,45)){
      const btn=document.createElement('button'),code=document.createElement('b'),details=document.createElement('span'),city=document.createElement('strong'),name=document.createElement('small');
      btn.type='button';btn.className='result';btn.dataset.airport=a.code;code.textContent=a.code;city.textContent=a.city||a.name;name.textContent=a.name+' · '+a.country;details.append(city,name);btn.append(code,details);
      btn.onclick=()=>{saved[selecting]=a.code;persist();$('airport-dialog').close();loadRoute();live('Route updated.')};box.append(btn)
    }
  }
  $('airport-dialog').addEventListener('close',()=>locationID++);
  $('origin-open').onclick=()=>openSearch('from');$('dest-open').onclick=()=>openSearch('to');
  $('airport-query').oninput=()=>{locationID++;nearest=null;search()};
  $('nearest').onclick=()=>{const status=$('airport-status'),id=++locationID;
    if(!navigator.geolocation){status.textContent='Location is unavailable. Search for a city or airport instead.';return}
    status.textContent='Looking for nearby airports…';navigator.geolocation.getCurrentPosition(pos=>{
      if(id!==locationID)return;const here=FlightMath.vec([pos.coords.latitude,pos.coords.longitude]);
      nearest=airports.map(a=>[a,FlightMath.dot(a.vector,here)]).sort((a,b)=>b[1]-a[1]).slice(0,18).map(x=>x[0]);$('airport-query').value='';search()
    },()=>{if(id===locationID)status.textContent='Location is unavailable. Search for a city or airport instead.'},{timeout:10000,maximumAge:300000})};
  // Resume persisted sound only after a gesture, as required by browser autoplay policies.
  document.addEventListener('pointerdown',()=>{if(saved.flight?.phase==='flying')sound()},{once:true});
  document.addEventListener('keydown',e=>{if(e.ctrlKey||e.altKey||e.metaKey||e.shiftKey||document.querySelector('dialog[open]')||e.target.matches('input,button,textarea,select'))return;
    if(e.code==='Space'&&saved.flight&&saved.flight.phase!=='arrived'){e.preventDefault();$('pause').click()}
    if(e.key.toLowerCase()==='l')$('log-open').click();
  });
  window.addEventListener('storage',e=>{if(e.key!==key)return;try{saved=normalize(JSON.parse(e.newValue));loadRoute();if(saved.flight?.phase!=='flying')silent();if($('log-dialog').open)renderLog()}catch{}});
  loadRoute(true);if(saved.flight?.phase==='flying'&&elapsed()>=clock.duration)finish(true);requestAnimationFrame(tick);
})();
