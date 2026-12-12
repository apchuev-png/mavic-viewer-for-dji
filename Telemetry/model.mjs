export class Telemetry {
  constructor(){ this.devices = new Map(); this.lastMessage = null; this.messages=0; }
  ingest(topic, raw, now=Date.now()) {
    const match=/^(thing|sys)\/product\/([A-Za-z0-9_-]{1,80})\/(osd|state|status|events)$/.exec(topic);
    if(!match || raw.length>262144) return null;
    let m; try {m=JSON.parse(raw);} catch {return null;}
    if(!m || typeof m.data!=='object' || !m.data || Array.isArray(m.data)) return null;
    const [,kind,sn,type]=match;
    this.messages++; this.lastMessage=now;
    let d=this.devices.get(sn);
    if(!d){ if(this.devices.size>=32) return null; d={sn,fields:{},track:[],lastOsd:null,lastSeen:now}; this.devices.set(sn,d); }
    d.lastSeen=now;
    if(type==='osd') {
      d.lastOsd=now;
      // Only the current OSD frame supplies displayed values. Missing fields are not silently retained.
      d.fields=selectFields(m.data);
      const {latitude:lat,longitude:lon}=d.fields;
      if(Number.isFinite(lat)&&Number.isFinite(lon)&&Math.abs(lat)<=90&&Math.abs(lon)<=180&&(lat!==0||lon!==0)){
        const p=d.track.at(-1); if(!p||p[0]!==lon||p[1]!==lat) d.track.push([lon,lat,now]);
        if(d.track.length>2000)d.track.shift();
      }
    }
    if(type==='status' && kind==='sys' && m.method==='update_topo'){
      d.gateway=true; d.subDevices=Array.isArray(m.data.sub_devices)?m.data.sub_devices.map(s=>s.sn).filter(s=>typeof s==='string'):[];
      return reply(topic,m,true);
    }
    if(type==='state') return reply(topic,m,false);
    if(type==='events' && m.need_reply===1) return reply(topic,m,true);
    return null;
  }
  snapshot(now=Date.now()) { return {lastMessage:this.lastMessage,messages:this.messages,devices:[...this.devices.values()].map(d=>({...d,stale:d.lastOsd===null||now-d.lastOsd>5000,age:d.lastOsd===null?null:Math.max(0,now-d.lastOsd)}))}; }
}
export function selectFields(data){
  const out={};
  for(const key of ['latitude','longitude','height','elevation','horizontal_speed','vertical_speed','home_distance','attitude_head','mode_code']) if(typeof data[key]==='number'&&Number.isFinite(data[key]))out[key]=data[key];
  if(typeof data.battery?.capacity_percent==='number'&&data.battery.capacity_percent>=0&&data.battery.capacity_percent<=100)out.battery=data.battery.capacity_percent;
  for(const key of ['gps_number','rtk_number','is_fixed','quality'])if(Number.isInteger(data.position_state?.[key]))out[key]=data.position_state[key];
  return out;
}
function reply(topic,m,method){
  if(typeof m.tid!=='string'||typeof m.bid!=='string')return null;
  return {topic:topic+'_reply',body:{tid:m.tid,bid:m.bid,timestamp:Date.now(),...(method?{method:m.method}:{}),data:{result:0}}};
}
