import {test} from 'node:test';import assert from 'node:assert/strict';import fs from 'node:fs';import vm from 'node:vm';
const script=fs.readFileSync(new URL('./public/pilot.html',import.meta.url),'utf8').split('<script>')[1].split('</script>')[0];
test('repeated pairing uses saved session and does not reuse PIN',async()=>{
 const elements={status:{},form:{},pin:{value:'123456'}};const button={};const requests=[];let connected=false;const stored=new Map();
 const context=vm.createContext({document:{getElementById:id=>elements[id],querySelector:()=>button},localStorage:{getItem:k=>stored.get(k),setItem:(k,v)=>stored.set(k,v)},window:{djiBridge:new Proxy({}, {get:(_,name)=>()=>JSON.stringify({code:0,data:name==='thingGetConnectState'?connected:true})})},setTimeout:()=>{},fetch:async(url,opts)=>{const b=JSON.parse(opts.body);requests.push({url,b});return {ok:true,json:async()=>({token:'session',appId:'test'})};}});
 vm.runInContext(script,context);await vm.runInContext('connect()',context);connected=true;await vm.runInContext('connect()',context);
 const pairs=requests.filter(r=>r.url==='/pair');assert.deepEqual(pairs[0].b,{pin:'123456'});assert.deepEqual(pairs[1].b,{token:'session'});assert.equal(elements.form.hidden,true);assert.equal(button.disabled,false);assert.match(elements.status.textContent,/Подключено/);
});
