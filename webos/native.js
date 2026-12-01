import '../src/styles/index.css';
import {store} from '../src/lib/store.js';
import {initialize,projectFiles} from '../src/lib/workspace.js';
import {validateContractBook} from '../src/lib/project.js';
import {mountShell} from '../src/ui/shell.js';
import {applyTheme} from '../src/ui/theme.js';

function attachments(backup){
  return backup.contracts.flatMap(c=>c.documents.map(d=>{
    const prefix='contract-manager/docs/'+c.id+'/';
    if(typeof d.path!=='string'||!d.path.startsWith(prefix)||!d.path.slice(prefix.length)||/[\/\\]/.test(d.path.slice(prefix.length))||['.','..'].includes(d.path.slice(prefix.length)))throw Error('Invalid agreement attachment.');
    return {...d,type:d.mime};
  }));
}
window.prepareWebOSProject=async(doc,identity,codec)=>{
  if(doc)validateContractBook(doc.backup);
  // Keep the backup envelope stable across retries of the same edit.
  const exportedAt=doc?.backup.exportedAt ?? new Date().toISOString();
  initialize(identity,doc?.backup,doc?codec.unpack(attachments(doc.backup),doc.files):new Map());
  await store.init();
  return {activate(change){applyTheme(store.settings.theme);history.replaceState(null,'',location.pathname+'#/contracts');mountShell(document.querySelector('#app'));store.addEventListener('change',change);},
    async snapshot(){const backup=store.projectBackup();backup.exportedAt=exportedAt;return {backup,files:await codec.pack(attachments(backup),path=>projectFiles().read(path))};}};
};
