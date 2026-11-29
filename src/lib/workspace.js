const values=new Map(), files=new Map();
let actor;
const settings={async get(key){return values.get(key);},async set(key,value){values.set(key,structuredClone(value));}};
const documents={
  async read(path){if(!files.has(path))throw Error('File not found');return files.get(path);},
  async write(path,value){files.set(path,value instanceof Blob?value:new Blob([value]));},
  async delete(path,options){files.delete(path);if(options?.recursive)for(const key of files.keys())if(key.startsWith(path+'/'))files.delete(key);}
};
export const projectFiles=()=>import.meta.env?.PROD?documents:globalThis.puter.fs;
export const projectSettings=()=>import.meta.env?.PROD?settings:globalThis.puter.kv;
export const projectUser=()=>import.meta.env?.PROD?Promise.resolve(actor):globalThis.puter.auth.getUser();
export function initialize(identity,backup,blobs){
  actor={username:identity.displayName,uuid:identity.owner};
  values.set('cm:settings:v1',{...backup?.settings,onboarded:true,sampleData:false,feed:null,ocrConsent:false});
  for(const group of ['contracts','contacts']) files.set('contract-manager/'+group+'.json',new Blob([JSON.stringify(backup?.[group]||[])]));
  for(const [path,blob] of blobs)files.set(path,blob);
}
