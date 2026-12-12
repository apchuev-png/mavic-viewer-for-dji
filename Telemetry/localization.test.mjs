import {test} from 'node:test';import assert from 'node:assert/strict';import fs from 'node:fs';import vm from 'node:vm';
const html=fs.readFileSync(new URL('./public/dashboard.html',import.meta.url),'utf8');
const script=html.split('<script>')[1].split('</script>')[0];
function page(lang){
 const nodes=new Map();
 function element(){return {textContent:'',closest(){return this.card??= {hidden:false}},children:[],classList:{toggle(){},add(){}},append(...v){this.children.push(...v)},replaceChildren(){this.children=[]},add(v){this.children.push(v)},getBoundingClientRect:()=>({width:500,height:300}),getContext:()=>new Proxy({},{get:()=>()=>{}})};}
 const document={documentElement:{},getElementById:id=>{if(!nodes.has(id))nodes.set(id,element());return nodes.get(id);},createElement:element,createTreeWalker:()=>({nextNode:()=>null}),querySelectorAll:()=>[]};
 const ctx=vm.createContext({document,NodeFilter:{SHOW_TEXT:4},localStorage:{getItem:()=>lang},devicePixelRatio:1,Option:function(text,value){return {text,value}},fetch:()=>new Promise(()=>{}),setTimeout(){}});
 vm.runInContext(script,ctx);
 return {ctx,nodes,document};
}
test('dashboard uses English fields, units, connection state and stale status',()=>{
 const {ctx,nodes,document}=page('en');assert.equal(document.documentElement.lang,'en');assert.equal(vm.runInContext('fields[0][1]',ctx),'Height above takeoff');assert.equal(vm.runInContext('fields[0][2]',ctx),'m');
 vm.runInContext("state={brokerReady:true,configured:true,devices:[],pin:null,pilotStage:'Пульт еще не подключен',messages:0,base:'http://local'};render()",ctx);
 assert.match(nodes.get('health').textContent,/Service ready/);assert.equal(nodes.get('stage').textContent,'Controller not connected yet');
 vm.runInContext("state.devices=[{sn:'test',fields:{latitude:55,longitude:37},lastOsd:1,stale:true,age:9000,track:[]}];render()",ctx);
 assert.equal(nodes.get('health').textContent,'No fresh data · last packet 9 s ago');
 const key=vm.runInContext('fields[0][0]',ctx);assert.equal(nodes.get('v-'+key).closest().hidden,true);
 vm.runInContext(`state.devices[0].fields['${key}']=0;render()`,ctx);assert.equal(nodes.get('v-'+key).closest().hidden,false);assert.equal(nodes.get('v-'+key).textContent,'0');
});
test('Russian remains the default and can be restored',()=>{const {ctx,document}=page('ru');assert.equal(document.documentElement.lang,'ru');assert.equal(vm.runInContext('fields[0][1]',ctx),'Высота относительно взлета');assert.equal(vm.runInContext("T('Пульт еще не подключен')",ctx),'Пульт еще не подключен');});
