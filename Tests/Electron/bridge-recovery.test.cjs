const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');
const {EventEmitter}=require('node:events');
test('bridge exits while editor is hidden and restarts without a renderer request',()=>{
  const source=fs.readFileSync('electron/main.cjs','utf8');
  const code=source.slice(source.indexOf('function startBridge()'),source.indexOf('function makeWindow()'));
  const children=[],timers=[];
  const ctx={bridge:null,bridgeRestart:null,quitting:false,serial:0,pending:new Map(),helper:'helper',process:{argv:[]},spawn(){const c=new EventEmitter();c.stdin=new EventEmitter();c.stdout=new EventEmitter();c.kill=()=>{};children.push(c);return c;},createInterface:()=>new EventEmitter(),setTimeout(fn){timers.push(fn);return fn;},clearTimeout(){},showHud(){}};
  vm.createContext(ctx);vm.runInContext(code+'\nstartBridge();',ctx);
  children[0].emit('exit');
  assert.equal(timers.length,1);
  timers.shift()();
  assert.equal(children.length,2);
});
