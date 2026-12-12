import {spawn} from 'node:child_process';import assert from 'node:assert/strict';import fs from 'node:fs';import {fileURLToPath} from 'node:url';
const root=fileURLToPath(new URL('..',import.meta.url));
const token='test-secret-abcdefghijklmnopqrstuvwxyz';const base='http://127.0.0.1:28770';
const svc=spawn('/opt/homebrew/bin/node',[root+'/Video/server.mjs'],{env:{...process.env,AERO_CONTROL_TOKEN:token,AERO_TEST:'1',AERO_ADMIN_PORT:'28770',AERO_WEB_PORT:'28771',AERO_RTMP_PORT:'29350',AERO_HLS_PORT:'28888',AERO_MEDIAMTX:'/opt/homebrew/bin/mediamtx'}});svc.stderr.pipe(process.stderr);
let pub;const sleep=ms=>new Promise(r=>setTimeout(r,ms));
async function api(route,data){const r=await fetch(base+route,{method:data?'POST':'GET',headers:{Authorization:'Bearer '+token},body:data?JSON.stringify(data):undefined});const b=await r.json();assert.equal(r.status,200,JSON.stringify(b));return b;}
async function cookie(url){const r=await fetch(url,{redirect:'manual'});assert.equal(r.status,303);return r.headers.get('set-cookie').split(';')[0];}
try{
await sleep(500);assert.equal((await fetch(base+'/status')).status,403);
let s=await api('/share/start',{ip:'127.0.0.1',mode:'hdmi'});let c=await cookie(s.viewerURL);
assert.equal((await fetch('http://127.0.0.1:28771/watch')).status,403);
assert.equal((await fetch('http://127.0.0.1:28771/watch',{headers:{Cookie:c}})).status,200);
let r=await fetch(base+'/frame',{method:'POST',headers:{Authorization:'Bearer '+token},body:Buffer.from([255,216,255,217])});assert.equal(r.status,200);
const ac=new AbortController();r=await fetch('http://127.0.0.1:28771/stream',{headers:{Cookie:c},signal:ac.signal});assert.match(new TextDecoder().decode((await r.body.getReader().read()).value),/Content-Type: image\/jpeg/);ac.abort();
await api('/share/stop',{});s=await api('/share/start',{ip:'127.0.0.1',mode:'hdmi'});assert.equal((await fetch('http://127.0.0.1:28771/watch',{headers:{Cookie:c}})).status,403);await api('/share/stop',{});console.log('PASS HDMI relay, private link, token rotation');
s=await api('/receiver/start',{ip:'127.0.0.1'});
pub=spawn('/opt/homebrew/bin/ffmpeg',['-hide_banner','-loglevel','error','-re','-f','lavfi','-i','testsrc2=size=640x360:rate=25','-c:v','libx264','-preset','ultrafast','-tune','zerolatency','-g','25','-f','flv',s.rtmpURL],{stdio:['ignore','ignore','pipe']});pub.stderr.pipe(process.stderr);
let playlist='';for(let i=0;i<25;i++){await sleep(1000);const r=await fetch(s.hlsURL);if(r.ok){playlist=await r.text();break;}}assert.match(playlist,/#EXTM3U/);
s=await api('/share/start',{ip:'127.0.0.1',mode:'rtmp'});c=await cookie(s.viewerURL);r=await fetch('http://127.0.0.1:28771/hls/index.m3u8',{headers:{Cookie:c}});assert.match(await r.text(),/#EXTM3U/);console.log('PASS RTMP ingest and authenticated HLS');
if(process.env.AERO_AVPLAYER_TEST)await new Promise((resolve,reject)=>{const p=spawn(process.env.AERO_AVPLAYER_TEST,[s.hlsURL],{stdio:'inherit'});p.on('error',reject);p.on('exit',code=>code===0?resolve():reject(Error('AVPlayer failed')));});
await api('/record/start',{folder:'/private/tmp/aero-test-recordings'});await sleep(7000);s=await api('/record/stop',{});assert.ok(s.lastFile,s.error);assert.ok(fs.statSync(s.lastFile).size>1024);console.log('PASS recording: '+s.lastFile);
await api('/receiver/stop',{});s=await api('/status');assert.equal(s.receiverReady,false);assert.equal(s.sharing,false);await api('/shutdown',{});console.log('PASS shutdown');
}finally{pub?.kill('SIGTERM');svc.kill('SIGTERM');}
