import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import {spawn} from 'node:child_process';
import {fileURLToPath} from 'node:url';
const root=path.dirname(fileURLToPath(import.meta.url));
const controlToken=process.env.AERO_CONTROL_TOKEN;
if(!controlToken||controlToken.length<24)throw Error('Control token required');
const ports={admin:+(process.env.AERO_ADMIN_PORT||8770),web:+(process.env.AERO_WEB_PORT||8771),rtmp:+(process.env.AERO_RTMP_PORT||19350),hls:+(process.env.AERO_HLS_PORT||18888)};
const mtxBinary=process.env.AERO_MEDIAMTX||path.join(root,'mediamtx');
const temp=fs.mkdtempSync(path.join(os.tmpdir(),'aero-video-'));fs.chmodSync(temp,0o700);
const secret=()=>crypto.randomBytes(24).toString('hex');
let receiver=null, receiverReady=false, receiverStarting=false, streamKey='',ip='',shareServer=null,shareMode='',shareKey='',frame=null,frameAt=0,frameNumber=0,recording=null,recordingPending=false,lastFile='',lastError='',closing=false;
const viewers=new Set(),connections=new Set();
function interfaces(){const result=[];for(const [name,list]of Object.entries(os.networkInterfaces()))for(const a of list||[])if(a.family==='IPv4'&&!a.internal&&!/^(utun|tun|lo)/.test(name)&&/^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(a.address))result.push({name,address:a.address});if(process.env.AERO_TEST==='1')result.push({name:'test',address:'127.0.0.1'});return result;}
function validIP(value){return interfaces().some(i=>i.address===value);}
function state(){return {interfaces:interfaces(),ip,receiverReady,receiverStarting,rtmpURL:receiverReady?`rtmp://${ip}:${ports.rtmp}/${streamKey}`:'',hlsURL:receiverReady?`http://127.0.0.1:${ports.hls}/${streamKey}/index.m3u8`:'',sharing:!!shareServer,shareMode,viewerURL:shareServer?`http://${ip}:${ports.web}/?key=${shareKey}`:'',frameAge:frameAt?Date.now()-frameAt:null,recording:!!recording,recordingPending,lastFile,error:lastError};}
function json(res,code,obj){res.writeHead(code,{'Content-Type':'application/json','Cache-Control':'no-store'});res.end(JSON.stringify(obj));}
async function body(req,max=16384){let size=0,chunks=[];for await(const b of req){size+=b.length;if(size>max)throw Error('Request too large');chunks.push(b);}return Buffer.concat(chunks);}
function stopShare(){for(const v of viewers)v.destroy();viewers.clear();for(const c of connections)c.destroy();connections.clear();shareServer?.close();shareServer=null;shareKey='';shareMode='';frame=null;frameAt=0;}
async function stopRecording(){if(!recording)return;const proc=recording;if(recordingPending)return new Promise(resolve=>proc.once('exit',resolve));recordingPending=true;await new Promise(resolve=>{const timeout=setTimeout(()=>proc.kill('SIGINT'),6000);const hard=setTimeout(()=>proc.kill('SIGTERM'),10000);proc.once('exit',()=>{clearTimeout(timeout);clearTimeout(hard);resolve();});proc.stdin.write('q\n',()=>{});});}
async function stopReceiver(){await stopRecording();if(shareMode==='rtmp')stopShare();const old=receiver;receiver=null;receiverReady=false;receiverStarting=false;streamKey='';if(old){await new Promise(resolve=>{old.once('exit',resolve);old.kill('SIGTERM');const t=setTimeout(()=>{old.kill('SIGKILL');resolve();},3000);t.unref();});}}
async function startReceiver(address){if(receiver) return;if(!validIP(address))throw Error('Selected local network is unavailable');if(shareServer&&ip!==address)throw Error('Stop sharing before changing network');ip=address;streamKey='live/'+secret();receiverStarting=true;lastError='';
 const config={logLevel:'error',authMethod:'internal',authInternalUsers:[{user:'any',ips:[],permissions:[{action:'publish',path:streamKey}]},{user:'any',ips:['127.0.0.1','::1'],permissions:[{action:'read',path:streamKey}]}],api:false,metrics:false,pprof:false,playback:false,rtsp:false,rtmp:true,rtmpAddress:`${ip}:${ports.rtmp}`,hls:true,hlsAddress:`127.0.0.1:${ports.hls}`,hlsVariant:'mpegts',hlsSegmentCount:4,hlsSegmentDuration:'1s',hlsSegmentMaxSize:'10M',hlsAlwaysRemux:true,webrtc:false,srt:false,paths:{[streamKey]:{source:'publisher',overridePublisher:false,record:false}}};
 const cfg=path.join(temp,'mediamtx.yml');fs.writeFileSync(cfg,JSON.stringify(config),{mode:0o600});
 const child=spawn(mtxBinary,[cfg],{stdio:['ignore','ignore','pipe']});receiver=child;child.stderr.on('data',()=>{});
 child.on('error',()=>{if(receiver===child){receiver=null;receiverReady=false;receiverStarting=false;lastError='RTMP receiver could not start';}});
 child.on('exit',()=>{if(receiver===child){receiver=null;receiverReady=false;receiverStarting=false;lastError='RTMP receiver stopped';if(shareMode==='rtmp')stopShare();}});
 // Verify the child survived startup and its HLS listener responds (404 is expected before publishing).
 for(let i=0;i<40;i++){await new Promise(r=>setTimeout(r,100));if(receiver!==child)throw Error(lastError);try{await fetch(`http://127.0.0.1:${ports.hls}/`,{signal:AbortSignal.timeout(200)});receiverReady=true;receiverStarting=false;return;}catch{}}
 await stopReceiver();throw Error('RTMP receiver startup timed out');
}
function authorized(req){const cookie=req.headers.cookie||'';return cookie.split(';').some(c=>c.trim()===`aero_view=${shareKey}`)&&!!shareKey;}
async function startShare(address,mode){if(!validIP(address))throw Error('Selected local network is unavailable');if(!['hdmi','rtmp'].includes(mode))throw Error('Unknown source');if(receiver&&ip!==address)throw Error('Stop receiver before changing network');if(mode==='rtmp'&&!receiverReady)throw Error('Start RTMP receiver first');stopShare();ip=address;shareMode=mode;shareKey=secret();
 const server=http.createServer(async(req,res)=>{try{
 res.setHeader('Cache-Control','no-store');res.setHeader('Referrer-Policy','no-referrer');res.setHeader('X-Content-Type-Options','nosniff');
 if(req.headers.host!==`${ip}:${ports.web}`)return json(res,403,{error:'Host rejected'});
 if(req.method!=='GET')return json(res,405,{error:'Method rejected'});
 const url=new URL(req.url,`http://${ip}:${ports.web}`);
 if(url.pathname==='/'&&url.searchParams.get('key')===shareKey){res.writeHead(303,{'Location':'/watch','Set-Cookie':`aero_view=${shareKey}; HttpOnly; SameSite=Strict; Path=/; Max-Age=86400`});return res.end();}
 if(!authorized(req))return json(res,403,{error:'Open the private viewing link from Mavic Viewer for DJI / Откройте ссылку из Mavic Viewer for DJI'});
 if(url.pathname==='/watch'){res.setHeader('Content-Type','text/html; charset=utf-8');res.setHeader('Content-Security-Policy',"default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; media-src 'self' blob:; img-src 'self'; worker-src blob:; connect-src 'self'; frame-ancestors 'none'");return res.end(fs.readFileSync(path.join(root,'watch.html'),'utf8').replace('__MODE__',shareMode));}
 if(url.pathname==='/hls.min.js'){res.setHeader('Content-Type','text/javascript');return res.end(fs.readFileSync(path.join(root,'hls.min.js')));}
 if(url.pathname==='/status')return json(res,200,{mode:shareMode,fresh:!!frameAt&&Date.now()-frameAt<3000,age:frameAt?Date.now()-frameAt:null,receiverReady});
 if(url.pathname==='/stream'&&shareMode==='hdmi'){
 if(viewers.size>=6)return json(res,429,{error:'Viewer limit reached'});
 res.writeHead(200,{'Content-Type':'multipart/x-mixed-replace; boundary=aeroframe','Connection':'close'});res.flushHeaders();res.lastFrame=0;res.sending=false;viewers.add(res);res.on('close',()=>viewers.delete(res));return;}
 if(url.pathname.startsWith('/hls/')&&shareMode==='rtmp'){
 const name=url.pathname.slice(5);if(!/^[a-zA-Z0-9_.-]+$/.test(name)||name.includes('..'))return json(res,400,{error:'Invalid path'});
 const upstream=await fetch(`http://127.0.0.1:${ports.hls}/${streamKey}/${name}${url.search}`,{signal:AbortSignal.timeout(8000)});
 res.statusCode=upstream.status;res.setHeader('Content-Type',upstream.headers.get('content-type')||'application/octet-stream');
 const data=Buffer.from(await upstream.arrayBuffer());if(data.length>12*1024*1024)return res.destroy();return res.end(data);}
 json(res,404,{error:'Not found'});
 }catch{if(!res.headersSent)json(res,503,{error:'Stream unavailable'});else res.destroy();}});
 server.requestTimeout=10000;server.headersTimeout=10000;server.maxConnections=40;server.on('connection',c=>{connections.add(c);c.on('close',()=>connections.delete(c));});
 await new Promise((resolve,reject)=>{server.once('error',reject);server.listen(ports.web,ip,resolve);});server.on('error',()=>{lastError='Sharing listener failed';stopShare();});shareServer=server;
}
const timer=setInterval(()=>{if(!frame||Date.now()-frameAt>3000)return;for(const v of viewers){if(v.sending||v.lastFrame===frameNumber)continue;v.lastFrame=frameNumber;v.sending=true;const data=Buffer.concat([Buffer.from(`--aeroframe\r\nContent-Type: image/jpeg\r\nContent-Length: ${frame.length}\r\n\r\n`),frame,Buffer.from('\r\n')]);v.write(data,()=>{v.sending=false;});}},100);
const admin=http.createServer(async(req,res)=>{try{
 if(req.headers.host!==`127.0.0.1:${ports.admin}`||req.headers.authorization!==`Bearer ${controlToken}`||req.headers.origin)return json(res,403,{error:'Unauthorized'});
 if(req.method==='GET'&&req.url==='/status')return json(res,200,state());
 if(req.method==='POST'&&req.url==='/frame'){if(!shareServer||shareMode!=='hdmi')return json(res,409,{error:'Sharing is off'});const data=await body(req,2*1024*1024);if(data.length<4||data[0]!==255||data[1]!==216)return json(res,400,{error:'JPEG required'});frame=data;frameAt=Date.now();frameNumber++;return json(res,200,{ok:true});}
 if(req.method!=='POST')return json(res,404,{error:'Not found'});
 const b=JSON.parse((await body(req)).toString()||'{}');
 if(req.url==='/receiver/start')await startReceiver(b.ip);
 else if(req.url==='/receiver/stop')await stopReceiver();
 else if(req.url==='/share/start')await startShare(b.ip,b.mode);
 else if(req.url==='/share/stop')stopShare();
 else if(req.url==='/record/start'){
 if(!receiverReady||recording)throw Error('Receiver not ready or recording already active');
 if(typeof b.folder!=='string'||!path.isAbsolute(b.folder))throw Error('Recording folder required');
 fs.mkdirSync(b.folder,{recursive:true});const dest=path.join(b.folder,'Aero_'+new Date().toISOString().replace(/[:.]/g,'-')+'_'+crypto.randomBytes(3).toString('hex')+'.mov');
 const child=spawn(process.env.AERO_FFMPEG||'/opt/homebrew/bin/ffmpeg',['-hide_banner','-loglevel','error','-rw_timeout','10000000','-i',`http://127.0.0.1:${ports.hls}/${streamKey}/index.m3u8`,'-map','0:v:0','-an','-c:v','copy','-movflags','+frag_keyframe+empty_moov','-n',dest],{stdio:['pipe','ignore','pipe']});
 recording=child;lastError='';lastFile='';child.stdin.on('error',()=>{});child.stderr.on('data',()=>{});child.on('error',()=>{recording=null;recordingPending=false;lastError='Recorder could not start'});child.on('exit',code=>{recording=null;recordingPending=false;if(code===0&&fs.existsSync(dest)&&fs.statSync(dest).size>1024)lastFile=dest;else lastError='Recording ended with an error; check the output file';});
 }else if(req.url==='/record/stop')await stopRecording();
 else if(req.url==='/shutdown'){await stopReceiver();stopShare();json(res,200,{ok:true});return shutdown();}
 else return json(res,404,{error:'Not found'});
 json(res,200,state());
 }catch(e){lastError=e.message;json(res,400,{error:e.message});}});
admin.requestTimeout=12000;admin.headersTimeout=10000;admin.on('error',()=>shutdown());admin.listen(ports.admin,'127.0.0.1');
async function shutdown(){if(closing)return;closing=true;clearInterval(timer);clearInterval(parentWatch);await stopReceiver();stopShare();admin.close();fs.rmSync(temp,{recursive:true,force:true});setTimeout(()=>process.exit(0),200).unref();}
const parentWatch=setInterval(()=>{if(process.env.AERO_PARENT_PID){try{process.kill(+process.env.AERO_PARENT_PID,0)}catch{shutdown();}}},3000);
process.on('SIGTERM',shutdown);process.on('SIGINT',shutdown);
