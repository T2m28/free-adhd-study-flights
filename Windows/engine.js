'use strict';
// Coordinates are [latitude, longitude] in degrees. Flight time is in seconds.
const FlightMath = (() => {
  const rad = Math.PI / 180, radius = 6371.0088;
  const clamp = (x, a, b) => Math.min(b, Math.max(a, x));
  const wrap = lon => ((lon + 180) % 360 + 360) % 360 - 180;
  function vec([lat, lon]) {
    const y = lat * rad, x = lon * rad;
    return [Math.cos(y) * Math.cos(x), Math.cos(y) * Math.sin(x), Math.sin(y)];
  }
  const dot = (a, b) => a[0]*b[0]+a[1]*b[1]+a[2]*b[2];
  const cross = (a,b) => [a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0]];
  const unit = a => {const norm=Math.hypot(...a); return a.map(x=>x/norm);};
  function path(a,b) {
    const av = vec(a), bv = vec(b), axis = cross(av,bv);
    const length = Math.atan2(Math.hypot(...axis), dot(av,bv));
    const normal = Math.hypot(...axis)>1e-10 ? unit(axis) : unit(cross(av,Math.abs(av[2]) < 0.9 ? [0,0,1] : [1,0,0]));
    const direction = cross(normal,av);
    function at(f) {
      if(f<=0)return a.slice(); if(f>=1)return b.slice();
      const p=av.map((v,i)=>v*Math.cos(length*f)+direction[i]*Math.sin(length*f));
      return [Math.atan2(p[2],Math.hypot(p[0],p[1]))/rad,Math.atan2(p[1],p[0])/rad];
    }
    return {km: radius*length, at};
  }
  // Same speed schedule as the macOS edition, applied to the great-circle route.
  function profile(km) {
    const cruise=Math.min(865,440+0.27*km,155+8*km), rot=Math.min(225,cruise*.58), approach=Math.min(235,cruise*.60);
    const climb=Math.min(1140,435+km*.21), descent=Math.min(1320,536+km*.26);
    const ramp=(55*rot+climb*(rot+cruise)+descent*(cruise+approach)+70*approach)/7200;
    const s=Math.min(1,km*.9/ramp);
    const stages=[[55*s,0,rot,'Takeoff'],[climb*s,rot,cruise,'Climb'],[Math.max(0,km-ramp*s)/cruise*3600,cruise,cruise,'Cruise'],[descent*s,cruise,approach,'Descent'],[70*s,approach,0,'Landing']];
    const duration=stages.reduce((a,x)=>a+x[0],0);
    function at(seconds) {
      let distance=0,t=Math.max(0,seconds);
      for(const [len,from,to,stage] of stages){
        if(t<len) {const f=t/len, speed=from+(to-from)*f;
          return {km:distance+(from+speed)*t/7200,speed,stage};}
        distance+=(from+to)*len/7200;t-=len;
      }
      return {km,speed:0,stage:'Arrived'};
    }
    return {duration,at};
  }
  return {rad,clamp,wrap,vec,dot,path,profile};
})();
if(typeof module!=='undefined' && module.exports) module.exports=FlightMath;
