import {fileURLToPath} from 'node:url';import fs from 'node:fs';import os from 'node:os';import path from 'node:path';import {spawn}from'node:child_process';import {once}from'node:events';import assert from'node:assert/strict';import mqtt from'mqtt';
const dir=fs.mkdtempSync(path.join(os.tmpdir(),'mavic-integration-'));const ip=process.env.MAVIC_LAN_IP;const clients=[];const config={workspace:'test',pilotPassword:'test-pilot-password',backendPassword:'test-backend-password',token:'test-token',appId:'123456',appKey:'fake-test-key',license:'fake-test-license'};
if(!ip)throw Error('Set MAVIC_LAN_IP to a local IPv4 address for this integration test');
fs.writeFileSync(path.join(dir,'config.json'),JSON.stringify(config));
const child=spawn(process.execPath,[fileURLToPath(new URL('./server.mjs',import.meta.url))],{env:{...process.env,MAVIC_STATE_DIR:dir,MAVIC_LAN_IP:ip,MAVIC_HTTP_PORT:'18765',MAVIC_ADMIN_PORT:'18766',MAVIC_MQTT_PORT:'18884'},stdio:['ignore','ignore','pipe']});let stderr='';child.stderr.on('data',b=>stderr+=b);
const pause=ms=>new Promise(r=>setTimeout(r,ms));
async function status(){return(await fetch('http://127.0.0.1:18766/api/status')).json();}
async function connect(username,password){const c=mqtt.connect('mqtt://127.0.0.1:18884',{username,password,reconnectPeriod:0,connectTimeout:2000});clients.push(c);await once(c,'connect');return c;}
try{
let ready=false;for(let i=0;i<60;i++){try{if((await status()).brokerReady){ready=true;break;}}catch{}await pause(200);}assert.ok(ready,stderr);
const foreign=await fetch('http://127.0.0.1:18766/api/status',{headers:{Origin:'http://evil.invalid'}});assert.equal(foreign.status,403);
const anon=mqtt.connect('mqtt://127.0.0.1:18884',{reconnectPeriod:0,connectTimeout:2000});clients.push(anon);const [denied]=await once(anon,'error');assert.match(denied.message,/authoriz/i);
const c=await connect('pilot',config.pilotPassword);await c.subscribeAsync('sys/product/TEST_RC/status_reply');const got=once(c,'message');await c.publishAsync('sys/product/TEST_RC/status',JSON.stringify({tid:'test-tid',bid:'test-bid',method:'update_topo',data:{sub_devices:[{sn:'TEST_AIRCRAFT'}]}}),{qos:1});const [topic,payload]=await Promise.race([got,pause(4000).then(()=>{throw Error('No topology reply');})]);assert.equal(topic,'sys/product/TEST_RC/status_reply');assert.equal(JSON.parse(payload).data.result,0);
await c.publishAsync('thing/product/TEST_AIRCRAFT/osd',JSON.stringify({data:{latitude:55.5,longitude:37.5,elevation:25,battery:{capacity_percent:88}}}),{qos:1});await pause(200);const s=await status();assert.equal(s.devices.find(d=>d.sn==='TEST_AIRCRAFT').fields.battery,88);assert.equal(s.devices.find(d=>d.sn==='TEST_AIRCRAFT').stale,false);
await c.publishAsync('thing/product/TEST_AIRCRAFT/osd','broken',{qos:1});await pause(100);assert.equal((await status()).messages,2);
console.log('PASS: isolated broker, anonymous denied, origin protection, topology acknowledgement, OSD→dashboard, malformed packet ignored');
}finally{for(const c of clients)c.end(true);if(child.exitCode===null&&child.signalCode===null){const exited=once(child,'exit');child.kill('SIGTERM');await exited;}fs.rmSync(dir,{recursive:true,force:true});}
