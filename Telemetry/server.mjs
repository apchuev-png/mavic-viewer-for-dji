import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import crypto from 'node:crypto';
import {spawn,execFileSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import mqtt from 'mqtt';
import {Telemetry} from './model.mjs';
const root=path.dirname(fileURLToPath(import.meta.url));
const home=process.env.MAVIC_STATE_DIR||path.join(os.homedir(),'Library/Application Support/MavicTelemetry');
fs.mkdirSync(home,{recursive:true,mode:0o700}); fs.chmodSync(home,0o700);
const write=(name,data)=>fs.writeFileSync(path.join(home,name),data,{mode:0o600});
const secret=()=>crypto.randomBytes(24).toString('hex');
const cfgFile=path.join(home,'config.json');
let cfg=fs.existsSync(cfgFile)?JSON.parse(fs.readFileSync(cfgFile,'utf8')):{workspace:crypto.randomUUID(),pilotPassword:secret(),backendPassword:secret(),token:secret()};
function save(){write('config.json',JSON.stringify(cfg,null,2));}
save();
const ip=process.env.MAVIC_LAN_IP||execFileSync('/usr/sbin/ipconfig',['getifaddr','en0'],{encoding:'utf8'}).trim();
if(!/^\d{1,3}(\.\d{1,3}){3}$/.test(ip))throw Error('Не удалось определить IPv4 Wi-Fi');
const lanPort=Number(process.env.MAVIC_HTTP_PORT||8765), adminPort=Number(process.env.MAVIC_ADMIN_PORT||8766), mqttPort=Number(process.env.MAVIC_MQTT_PORT||18883);
const base=`http://${ip}:${lanPort}`;
const pin=String(crypto.randomInt(100000,1000000)); const pinExpiry=Date.now()+30*60*1000;
let paired=false, attempts=0, brokerReady=false, stopping=false, pilotStage='Пульт еще не подключен';
write('passwords',`pilot:${cfg.pilotPassword}\nbackend:${cfg.backendPassword}\n`);
execFileSync('/opt/homebrew/bin/mosquitto_passwd',['-U',path.join(home,'passwords')]);
write('acl',`user backend\ntopic read #\ntopic write sys/product/+/status_reply\ntopic write thing/product/+/state_reply\ntopic write thing/product/+/events_reply\nuser pilot\ntopic write sys/product/+/status\ntopic write thing/product/+/osd\ntopic write thing/product/+/state\ntopic write thing/product/+/events\ntopic read sys/product/+/status_reply\ntopic read thing/product/+/state_reply\ntopic read thing/product/+/events_reply\n`);
write('mosquitto.conf',`listener ${mqttPort} ${ip}\nlistener ${mqttPort} 127.0.0.1\nallow_anonymous false\npassword_file ${path.join(home,'passwords')}\nacl_file ${path.join(home,'acl')}\npersistence false\nmax_packet_size 262144\nconnection_messages false\nlog_type error\nlog_type warning\n`);
const broker=spawn('/opt/homebrew/sbin/mosquitto',['-c',path.join(home,'mosquitto.conf')],{stdio:['ignore','ignore','pipe']});
broker.stderr.on('data',b=>console.error('MQTT:',b.toString().trim()));
broker.on('error',()=>shutdown(1)); broker.on('exit',()=>{if(!stopping){console.error('MQTT завершился');shutdown(1);}});
const model=new Telemetry();
const client=mqtt.connect(`mqtt://127.0.0.1:${mqttPort}`,{username:'backend',password:cfg.backendPassword,clientId:'mavic-backend',reconnectPeriod:1000,clean:true});
client.on('connect',()=>client.subscribe(['sys/product/+/status','thing/product/+/osd','thing/product/+/state','thing/product/+/events'],{qos:1},err=>{brokerReady=!err;}));
client.on('offline',()=>brokerReady=false);client.on('error',()=>brokerReady=false);
client.on('message',(topic,payload,packet)=>{if(packet.retain)return;const ack=model.ingest(topic,payload.toString());if(ack)client.publish(ack.topic,JSON.stringify(ack.body),{qos:1});});
function json(res,code,value){res.writeHead(code,{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Content-Type-Options':'nosniff'});res.end(JSON.stringify(value));}
async function body(req){let s=''; for await(const c of req){s+=c;if(s.length>32768)throw Error('Too large');} return JSON.parse(s);}
function page(res,name){res.writeHead(200,{'Content-Type':'text/html; charset=utf-8','Cache-Control':'no-store','X-Content-Type-Options':'nosniff','Content-Security-Policy':"default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; connect-src 'self'; img-src 'self' data:; frame-ancestors 'none'"});res.end(fs.readFileSync(path.join(root,'public',name)));}
function sameOrigin(req,expected){return !req.headers.origin||req.headers.origin===expected;}
const admin=http.createServer(async(req,res)=>{try{
  const origin=`http://127.0.0.1:${adminPort}`;
  if(req.headers.host!==`127.0.0.1:${adminPort}`||!sameOrigin(req,origin))return json(res,403,{error:'Forbidden'});
  if(req.method==='GET'&&req.url==='/')return page(res,'dashboard.html');
  if(req.method==='GET'&&req.url==='/setup')return page(res,'setup.html');
  if(req.method==='GET'&&req.url==='/api/status')return json(res,200,{...model.snapshot(),brokerReady,configured:!!cfg.appKey,pilotStage,base,pin:paired?null:pin,pinExpired:Date.now()>pinExpiry});
  if(req.method==='POST'&&req.url==='/api/setup'){
    if(req.headers.origin!==origin)return json(res,403,{error:'Origin required'});
    const b=await body(req);
    if(typeof b.appId!=='string'||!/^\d{1,20}$/.test(b.appId.trim())||typeof b.appKey!=='string'||b.appKey.length<10||typeof b.license!=='string'||b.license.length<40)return json(res,400,{error:'Проверьте поля приложения DJI'});
    cfg.appId=b.appId;cfg.appKey=b.appKey.trim();cfg.license=b.license.trim();save();return json(res,200,{ok:true});
  }
  json(res,404,{error:'Not found'});
}catch{json(res,400,{error:'Неверный запрос'});}});
const lan=http.createServer(async(req,res)=>{try{
  if(req.headers.host!==`${ip}:${lanPort}`||!sameOrigin(req,base))return json(res,403,{error:'Forbidden'});
  if(req.method==='GET'&&req.url==='/')return page(res,'pilot.html');
  if(req.method==='POST'&&req.url==='/pair'){
    const b=await body(req);
    const resume=typeof b.token==='string'&&b.token===cfg.token;
    if(!resume&&(paired||Date.now()>pinExpiry||attempts>=10||b.pin!==pin)){attempts++;return json(res,403,{error:'Код неверен, использован или истек. Перезапустите сервис для нового кода.'});}
    if(!cfg.appKey||!brokerReady)return json(res,503,{error:'Сервис еще настраивается'});
    paired=true;
    return json(res,200,{appId:cfg.appId,appKey:cfg.appKey,license:cfg.license,workspace:cfg.workspace,token:cfg.token,host:base,mqttHost:`tcp://${ip}:${mqttPort}`,username:'pilot',password:cfg.pilotPassword});
  }
  if(req.method==='POST'&&req.url==='/stage'){
    const b=await body(req);if(b.token!==cfg.token)return json(res,403,{error:'Forbidden'});
    const stages={license:'Лицензия DJI подтверждена',connecting:'Pilot 2 подключается к MQTT',connected:'Pilot 2 сообщил о подключении',disconnected:'Pilot 2 потерял подключение',error:'Pilot 2 сообщил об ошибке подключения'};
    if(stages[b.stage])pilotStage=stages[b.stage];return json(res,200,{ok:true});
  }
  json(res,404,{code:404,message:'Этот модуль не подключен'});
}catch{json(res,400,{error:'Неверный запрос'});}});
for(const srv of [admin,lan]){srv.requestTimeout=10000;srv.headersTimeout=10000;srv.on('error',e=>{console.error('HTTP:',e.code);shutdown(1);});}
admin.listen(adminPort,'127.0.0.1',()=>console.log(`Дашборд http://127.0.0.1:${adminPort}`));
lan.listen(lanPort,ip,()=>console.log(`DJI Pilot 2: ${base}`));
function shutdown(code=0){if(stopping)return;stopping=true;client.end(true);admin.close();lan.close();broker.kill('SIGTERM');setTimeout(()=>process.exit(code),300).unref();}
process.on('SIGINT',()=>shutdown());process.on('SIGTERM',()=>shutdown());
