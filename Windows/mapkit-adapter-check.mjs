// Contract test for our MapKit adapter. The browser never sends the synthetic token
// to Apple. This test does not render or claim to verify live Apple map tiles.
import http from 'node:http';
import fs from 'node:fs/promises';
import assert from 'node:assert/strict';

export async function testAppleAdapter({file,command,evaluate,click,visible,until}) {
  const clean=(await fs.readFile(file,'utf8')).replace(/(<script type="application\/json" id="map-config">)([^<]*)(<\/script>)/,(_,a,data,b)=>a+JSON.stringify({...JSON.parse(data),token:''})+b);
  const server=http.createServer((req,res)=>{res.writeHead(200,{'Content-Type':'text/html; charset=utf-8'});res.end(clean);});
  await new Promise(ok=>server.listen(0,'127.0.0.1',ok));
  const origin='http://127.0.0.1:'+server.address().port;
  const fixture=`(() => {
    if(location.origin!==${JSON.stringify(origin)})return;
    const calls=window.contract={maps:[],loads:[],urls:[]};
    class Coordinate{constructor(latitude,longitude){this.latitude=latitude;this.longitude=longitude;}}
    class CoordinateRegion{constructor(center,span){this.center=center;this.span=span;}}
    class CoordinateSpan{constructor(latitudeDelta,longitudeDelta){this.latitudeDelta=latitudeDelta;this.longitudeDelta=longitudeDelta;}}
    class Annotation {constructor(coordinate,factory,options){Object.assign(this,options);this.coordinate=coordinate;this.element=factory();}}
    class MarkerAnnotation{constructor(coordinate,options){Object.assign(this,options);this.coordinate=coordinate;}}
    class MapView extends EventTarget{
      static MapTypes={Standard:'standard',Hybrid:'hybrid'};static ColorSchemes={Dark:'dark'};
      constructor(host,options){super();Object.assign(this,options);this.host=host;this.annotations=[];this.overlays=[];this.distance=0;this.rotation=0;calls.maps.push(this);}
      setRegionAnimated(region){this.region=region;this.dispatchEvent(new Event('region-change-end'));}
      setCenterAnimated(c){this.center=c;} setCameraDistanceAnimated(d){this.distance=d;}
      addOverlays(xs){this.overlays.push(...xs);}removeOverlays(xs){this.overlays=this.overlays.filter(x=>!xs.includes(x));}
      addAnnotations(xs){this.annotations.push(...xs);}addAnnotation(x){this.annotations.push(x);}
      removeAnnotations(xs){this.annotations=this.annotations.filter(x=>!xs.includes(x));}removeAnnotation(x){this.removeAnnotations([x]);}
      destroy(){this.destroyed=true;}
    }
    const sdk=Object.assign(new EventTarget(),{Map:MapView,Coordinate,CoordinateRegion,CoordinateSpan,MarkerAnnotation,Annotation,
      FeatureVisibility:{Visible:'visible'},Style:class{constructor(v){Object.assign(this,v);}},PolylineOverlay:class{constructor(points,o){this.points=points;Object.assign(this,o);}},
      load:async name=>{calls.loads.push(name);},init(options){options.authorizationCallback(v=>{calls.authorized=!!v;});queueMicrotask(()=>this.dispatchEvent(Object.assign(new Event('configuration-change'),{status:'Initialized'})));}});
    const orig=Element.prototype.append;
    Element.prototype.append=function(...items){const s=items[0];if(s?.tagName==='SCRIPT'&&s.src==='https://cdn.apple-mapkit.com/mk/6/mapkit.core.js'){
      calls.urls.push(s.src);window.mapkit=sdk;queueMicrotask(()=>s.onload());return;
    }return orig.apply(this,items);};
  })();`;
  let script;
  try {
    script=await command('Page.addScriptToEvaluateOnNewDocument',{source:fixture});
    // Only the local HTTP fixture may load; the SDK script is replaced above.
    await command('Network.setBlockedURLs',{urls:['https://*']});
    await command('Page.navigate',{url:origin+'/'});
    await until(()=>visible('.token-open'),'hosted map token prompt');
    assert.equal(await evaluate('window.contract.urls.length'),0);
    await click('.token-open');
    const fill=async v=>{await evaluate("document.querySelector('.token-input').value="+JSON.stringify(v));await click('.token-form button');};
    await fill('invalid');
    assert.equal(await evaluate('window.contract.urls.length'),0);
    const b=x=>Buffer.from(JSON.stringify(x)).toString('base64url');
    await fill(b({alg:'ES256',typ:'JWT'})+'.'+b({scope:'mapkit_js'})+'.fixture');
    await until(()=>evaluate("window.contract?.maps[0]?.overlays?.length>0 && document.querySelector('.apple-notice').hidden"),'SDK route overlay');
    assert.equal(await evaluate('contract.authorized'),true);
    assert.deepEqual(await evaluate('contract.loads'),['full-map']);
    assert.ok(await evaluate("contract.maps[0].annotations.some(a=>a.title==='CDG')"));
    await click('#start');
    await until(()=>evaluate("contract.maps[0].annotations.some(a=>a.title==='Aircraft')&&contract.maps[0].distance>0"),'aircraft and follow camera');
    await click('.fit'); await click('.follow'); await click('.style');
    assert.equal(await evaluate('contract.maps[0].mapType'),'hybrid');
    await click('#end');await click('#confirm-end');await click('#log-open');await click('#log-list button');
    await until(()=>evaluate('contract.maps[1]?.overlays.length>0'),'separate history map');
    await evaluate("document.querySelector('#log-dialog').close()");
    await until(()=>evaluate("contract.maps[1].destroyed===true"),'release log map');
    await evaluate("mapkit.dispatchEvent(Object.assign(new Event('error'),{status:'Too Many Requests'}))");
    await until(()=>visible('.map-retry'),'SDK error feedback');
    const key='locked-in-flight.mapkit-browser-token';await evaluate("localStorage.removeItem("+JSON.stringify(key)+")");
    console.log('Verified MapKit adapter calls for airport pins, route overlay, aircraft, camera, map style, history and SDK errors with an isolated contract fixture.');
  }finally{
    if(script)await command('Page.removeScriptToEvaluateOnNewDocument',{identifier:script.identifier});
    server.closeAllConnections();await new Promise(ok=>server.close(ok));
  }
}
