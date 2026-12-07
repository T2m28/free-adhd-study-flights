'use strict';
const assert=require('node:assert/strict');
const {path,profile}=require('./engine.js');
const sum=p=>Math.abs(p[0])+Math.abs(p[1]);
for (const [a,b] of [[[51.47,-.45],[49.01,2.55]], [[45,179],[45,-179]], [[0,0],[0,180]], [[90,0],[-90,0]], [[0,0],[0,0]], [[-30,-150],[75,100]]]) {
  const r=path(a,b), p=profile(r.km);
  assert.deepEqual(r.at(0),a); assert.deepEqual(r.at(1),b); assert.ok(Number.isFinite(sum(r.at(.5))));
  assert.ok(Math.abs(path(a,r.at(.5)).km-r.km/2)<1e-5);
  assert.equal(p.at(p.duration+1).km,r.km); assert.equal(p.at(p.duration+1).stage,'Arrived');
  let last=0;
  for(let i=0;i<1000;i++){const pos=p.at(p.duration*i/999);assert.ok(pos.km+1e-7>=last);last=pos.km;assert.ok(pos.km<=r.km+1e-7);}
}
assert.ok(Math.abs(path([0,179],[0,-179]).km-222.39)<.1);
console.log('Passed great-circle, antimeridian, antipodal, polar, and flight-speed tests.');
