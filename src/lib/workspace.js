const values=new Map(), files=new Map();
let actor;
const settings={async get(key){return values.get(key);},async set(key,value){values.set(key,structuredClone(value));}};
const documents={
  async read(path){if(!files.has(path))throw Error('File not found');return files.get(path);},
  async write(path,value){files.set(path,value instanceof Blob?value:new Blob([value]));},
  async delete(path,options){files.delete(path);if(options?.recursive)for(const key of files.keys())if(key.startsWith(path+'/'))files.delete(key);}
};
export const projectFiles=()=>documents;
export const projectSettings=()=>settings;
export const projectUser=()=>Promise.resolve(actor);
export function initialize(identity,backup,blobs){
  actor={username:identity.displayName,uuid:identity.owner};
  values.set('cm:settings:v1',{...backup?.settings,onboarded:true,sampleData:false});
  for(const group of ['contracts','contacts']) files.set('contract-manager/'+group+'.json',new Blob([JSON.stringify(backup?.[group]||[])]));
  for(const [path,blob] of blobs)files.set(path,blob);
}
