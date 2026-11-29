import '../src/styles/index.css';
import {store} from '../src/lib/store.js';
import {initialize,projectFiles} from '../src/lib/workspace.js';
import {isValidISO} from '../src/lib/dates.js';
import {mountShell} from '../src/ui/shell.js';
import {applyTheme} from '../src/ui/theme.js';

function validate(backup){
  if(backup?.app!=='contract-manager'||backup.version!==1||!backup.settings)throw Error('Invalid contract backup.');
  for(const list of [backup.contracts,backup.contacts]){
    if(!Array.isArray(list)||list.some(r=>typeof r?.id!=='string'||!/^[A-Za-z0-9_-]{1,64}$/.test(r.id))||new Set(list.map(r=>r.id)).size!==list.length)throw Error('Invalid contract book record.');
  }
  const contacts=new Set(backup.contacts.map(c=>c.id));
  for(const c of backup.contracts)if(typeof c.title!=='string'||!c.title.trim()||c.contactId&&!contacts.has(c.contactId)||c.endDate&&!isValidISO(c.endDate)||!Array.isArray(c.documents)||!Array.isArray(c.obligations))throw Error('Invalid agreement.');
}
function attachments(backup){
  return backup.contracts.flatMap(c=>c.documents.map(d=>{
    const prefix='contract-manager/docs/'+c.id+'/';
    if(typeof d.path!=='string'||!d.path.startsWith(prefix)||!d.path.slice(prefix.length)||/[\/\\]/.test(d.path.slice(prefix.length))||['.','..'].includes(d.path.slice(prefix.length)))throw Error('Invalid agreement attachment.');
    return {...d,type:d.mime};
  }));
}
window.prepareWebOSProject=async(doc,identity,codec)=>{
  if(doc)validate(doc.backup);
  initialize(identity,doc?.backup,doc?codec.unpack(attachments(doc.backup),doc.files):new Map());
  await store.init();
  return {activate(change){applyTheme(store.settings.theme);history.replaceState(null,'',location.pathname+'#/contracts');mountShell(document.querySelector('#app'));store.addEventListener('change',change);},
    async snapshot(){const backup=store.projectBackup();return {backup,files:await codec.pack(attachments(backup),path=>projectFiles().read(path))};}};
};
