import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';
import { InferenceSession, Tensor, env } from 'onnxruntime-node';

// The bundle carries only this binding, not the upstream multi-platform loader.
const { Tokenizer } = createRequire(import.meta.url)('./node_modules/tokenizers/tokenizers.darwin-arm64.node');

const MYDIR=path.dirname(fileURLToPath(import.meta.url));
const MAX_TOKENS=256, MAX_TEXT=4096, MAX_BATCH=16, MAX_LINE=425000;
const PAD=1, DIM=384, MODEL_ID='multilingual-e5-small@614241f622f53c4eeff9890bdc4f31cfecc418b3';
env.logLevel='fatal';
let tokenizer,session;
async function load() {
  tokenizer=Tokenizer.fromFile(path.join(MYDIR,'assets','tokenizer.json'));
  session=await InferenceSession.create(path.join(MYDIR,'assets','model.onnx'),
    {executionProviders:['cpu'],intraOpNumThreads:2,interOpNumThreads:1,executionMode:'sequential',graphOptimizationLevel:'all',logSeverityLevel:4});
  if (session.inputNames.slice().sort().join(',')!=='attention_mask,input_ids,token_type_ids' ||
      session.outputNames.join(',')!=='last_hidden_state') throw Error('signature');
}
export function tokenize(texts) {
  return texts.map(text=>tokenizer.encode('query: '+text,
    {addSpecialTokens:true,padding:false,truncation:{maxLength:MAX_TOKENS,direction:'right'}}));
}
async function encode(texts) {
  const enc=tokenize(texts);
  const w=Math.max(...enc.map(t=>t.ids.length));
  if(w<1||w>MAX_TOKENS) throw Error('width');
  const shape=[texts.length,w], ids=new BigInt64Array(texts.length*w).fill(BigInt(PAD)),
        mask=new BigInt64Array(texts.length*w), types=new BigInt64Array(texts.length*w);
  for(let b=0;b<enc.length;++b){
    const id=enc[b].ids,m=enc[b].attentionMask,ty=enc[b].typeIds;
    for(let j=0;j<id.length;++j){ const k=b*w+j;ids[k]=BigInt(id[j]);mask[k]=BigInt(m[j]);types[k]=BigInt(ty[j]); }
  }
  const o=await session.run({input_ids:new Tensor('int64',ids,shape),attention_mask:new Tensor('int64',mask,shape),token_type_ids:new Tensor('int64',types,shape)});
  const {dims,data}=o.last_hidden_state;
  if(dims.length!==3||dims[0]!==texts.length||dims[1]!==w||dims[2]!==DIM) throw Error('output');
  const vectors=[];
  for(let b=0;b<enc.length;++b){
    const v=new Float64Array(DIM);let count=0;
    for(let j=0;j<w;++j){
      if(!mask[b*w+j]) continue;
      const k=(b*w+j)*DIM; ++count;
      for(let d=0;d<DIM;++d)v[d]+=data[k+d];
    }
    if(!count) throw Error('mask');
    let norm=0;
    for(let d=0;d<DIM;++d){v[d]/=count;norm+=v[d]*v[d];}
    const scale=Math.sqrt(norm);
    if(!(Number.isFinite(scale)&&scale>0))throw Error('norm');
    vectors.push(Array.from(v,x=>Math.fround(x/scale)));
  }
  return vectors;
}
function send(obj) {return new Promise((ok,fail)=>process.stdout.write(JSON.stringify(obj)+'\n',e=>e?fail(e):ok()));}
async function handle(line) {
  let x;
  try {x=JSON.parse(line);} catch {return send({id:null,error:'invalid_json'});}
  const id=typeof x?.id==='string'&&x.id.length<=128?x.id:null;
  if(id===null)return send({id:null,error:'invalid_id'});
  if(x.op==='ping')return send({id,ready:true,protocol:1,model:MODEL_ID,dimension:DIM,maxTokens:MAX_TOKENS});
  if(!Array.isArray(x.texts)||x.texts.length<1||x.texts.length>MAX_BATCH||
       x.texts.some(t=>typeof t!=='string'||t.length>MAX_TEXT)) return send({id,error:'invalid_texts'});
  try{return await send({id,vectors:await encode(x.texts)});}
  catch{return send({id,error:'inference_failed'});}
}
async function run(){
  try{await load();} catch {await send({id:null,error:'assets_unavailable'});process.exitCode=1;return;}
  const chunks=[];let length=0,overflow=false;
  for await(const chunk of process.stdin) {
    let begin=0;
    while(begin<chunk.length){
      const nl=chunk.indexOf(10,begin), end=nl<0?chunk.length:nl;
      if(!overflow&&end>begin){
        length+=end-begin;
        if(length>MAX_LINE){overflow=true;chunks.length=0;}
        else chunks.push(chunk.subarray(begin,end));
      }
      if(nl<0)break;
      if(overflow)await send({id:null,error:'line_too_long'});
      else if(length)await handle(Buffer.concat(chunks,length).toString('utf8').trim());
      chunks.length=0;length=0;overflow=false;begin=nl+1;
    }
  }
  if(overflow) await send({id:null,error:'line_too_long'});
  else if(length) await handle(Buffer.concat(chunks,length).toString('utf8').trim());
}
if(process.argv[1]&&path.resolve(process.argv[1])===fileURLToPath(import.meta.url)){
  await run().catch(()=>{ process.exitCode=2; });
}
export {load,encode};
