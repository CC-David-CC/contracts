function element(tag, text) {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  return node;
}
function field(label, input) {
  const node = element('label', label+' ');
  node.append(input);
  return node;
}

export async function installTeamBooks(studio, context, signal) {
  function current() {
    if (signal.aborted || !context.valid()) throw new DOMException('The account session ended.','AbortError');
  }
  async function request(operation, fields={}) {
    current();
    const result = await context.files.request(operation,{resource:'contracts',...fields});
    current();
    return result;
  }
  await request('team-list');
  const launch=element('button','Team books');
  launch.type='button';
  studio.element.querySelector('.binary-studio-tools').append(launch);
  launch.addEventListener('click',open,{signal});
  function open() {
    if (studio.element.querySelector('.contract-team')) return;
    const dialog=element('dialog'), body=element('section'), status=element('p'), close=element('button','Close');
    dialog.className='contract-team';
    dialog.setAttribute('aria-label','Team books');
    dialog.style.cssText='width:min(36rem,90vw);max-height:85dvh;overflow:auto;overflow-wrap:anywhere';
    status.setAttribute('role','status');
    dialog.append(element('h2','Team books'),element('p','Your WebOS account ID is '+context.owner),body,status,close);
    studio.element.append(dialog);dialog.showModal();
    let busy=false, selectedBusiness;
    function end() {dialog.close();}
    close.onclick=end;
    signal.addEventListener('abort',end,{once:true});
    dialog.addEventListener('close',()=>{signal.removeEventListener('abort',end);dialog.remove();launch.focus();},{once:true});
    async function run(work) {
      if (busy || !dialog.open) return;
      busy=true;body.inert=true;status.textContent='';
      try {current();await work();}
      catch(error) {
        if (dialog.open && error.name!=='AbortError') status.textContent=error.status===409
          ? 'A revision changed or that name is taken. Your saved copy is still available. Take a new copy to compare changes.'
          : error.status===403 ? 'Access refused. Refresh to see your current permissions.' : error.message;
      } finally {busy=false;body.inert=false;}
    }
    function button(label,work) {
      const node=element('button',label);node.type='button';node.onclick=()=>void run(work);return node;
    }
    function sameBinding(expected) {
      const actual=studio.inspect();
      if (actual.dirty || actual.path!==expected.path || actual.project!==expected.project ||
          actual.acceptedRevision!==expected.acceptedRevision)
        throw Error('Save or reopen your book before continuing.');
    }
    async function show() {
      const {businesses,projects}=await request('team-list');
      const binding=studio.inspect();
      const clean=(binding.project || binding.path) && !binding.dirty && binding.acceptedRevision;
      const source=binding.project ? {book:binding.project} : {path:binding.path};
      const command=action=>(binding.project ? 'team-app-' : 'team-')+action;
      const working=clean ? (await request(command('copy'),source)).copy : null;
      body.replaceChildren();
      if (working) {
        body.append(element('h3',working.name),element('p','This working copy is based on shared revision '+working.baseRevision+'.'));
        if (working.permission==='edit') body.append(button('Submit saved changes',async()=>{
          sameBinding(binding);
          const result=await request(command('submit'),{business:working.business,project:working.project,...source,
            revision:binding.acceptedRevision,baseRevision:working.baseRevision});
          await show();status.textContent='Shared book accepted revision '+result.acceptedRevision+'.';
        }));
        else body.append(element('p','You have read access. Your edits stay in your personal copy.'));
      }
      if (projects.length) {
        body.append(element('h3','Books shared with you'));
        for (const p of projects) {
          const entry=element('div'), name=element('input'), key=crypto.randomUUID();
          name.value=p.catalog ? [...p.name].slice(0,100).join('')+' working copy'
            : p.name.replace(/\.contractbook$/i,'')+' working copy.contractbook';
          const business=businesses.find(b=>b.id===p.business)?.name;
          entry.append(element('p',[business,p.name,p.permission==='edit'?'Can edit':'Can read'].filter(Boolean).join(' · ')),
            field(p.catalog?'Working copy name':'Working copy filename',name),button('Save working copy',async()=>{
              const filename=name.value.trim();
              if (p.catalog) {
                await request('team-app-take',{business:p.business,project:p.project,title:filename,requestId:key});
                status.textContent='Saved '+filename+' in Contracts. Use Open to continue.';
                return;
              }
              const result=await request('team-take',{business:p.business,project:p.project,name:filename,requestId:key});
              const version=await context.files.version(filename);
              if (!version.acceptedRevision?.startsWith(result.item+'.')) throw Error('Open My files to locate the previously saved working copy.');
              status.textContent='Saved '+filename+' to My files. Open it there to work on the book.';
            }));
          body.append(entry);
        }
      }
      const managed=businesses.filter(b=>b.role==='manager');
      if (managed.length) {
        if (!managed.some(b=>b.id===selectedBusiness)) selectedBusiness=managed[0].id;
        const select=element('select'), worker=element('input');
        select.append(...managed.map(b=>new Option(b.name,b.id)));select.value=selectedBusiness;
        select.onchange=()=>void run(async()=>{selectedBusiness=select.value;await show();});
        worker.autocomplete='off';
        body.append(element('h3','Manage access'),field('Business',select),field('Worker account ID',worker));
        body.append(button('Add worker to business',async()=>{
          const membership=await request('team-member',{business:selectedBusiness,worker:worker.value.trim(),active:true});
          status.textContent=membership.invited?'Invitation sent. The worker can accept in My businesses.':'Worker membership confirmed.';
        }),button('Remove worker from business',async()=>{
          const member=worker.value.trim();
          body.replaceChildren(element('p','Remove '+member+' and their project permissions from this business?'),
            button('Cancel',show),button('Confirm removal',async()=>{
              await request('team-member',{business:selectedBusiness,worker:member,active:false});await show();status.textContent='Business membership removed.';
            }));
        }));
        if (clean && !working) {
          const choices=element('select');
          choices.append(new Option('Read and keep a copy','read'),new Option('Edit and submit changes','edit'));
          body.append(element('p','Sharing '+(binding.title ?? binding.path)+' gives this worker the whole book, including its contacts and attachments.'),
            field('Permission',choices),button('Share saved book',async()=>{
              sameBinding(binding);
              await request(command('share'),{business:selectedBusiness,...source,revision:binding.acceptedRevision,
                worker:worker.value.trim(),permission:choices.value});
              await show();status.textContent='Book permission saved.';
            }));
          const {grants}=await request(command('grants'),{business:selectedBusiness,...source});
          for (const g of grants) {
            const line=element('p',g.worker+' · '+g.permission+' ');
            line.append(button('Revoke book access',async()=>{
              sameBinding(binding);
              await request(command('share'),{business:selectedBusiness,...source,revision:binding.acceptedRevision,worker:g.worker,permission:'none'});
              await show();status.textContent='Book access revoked. Copies already delivered stay in the worker’s workspace.';
            }));body.append(line);
          }
        } else if (!working) body.append(element('p','Open a saved book to share it.'));
      }
      const businessName=element('input'), newBusiness=crypto.randomUUID();businessName.maxLength=120;
      body.append(element('h3','Create a business'),field('Business name',businessName),button('Create business',async()=>{
        await request('team-create',{business:newBusiness,name:businessName.value.trim()});selectedBusiness=newBusiness;
        await show();status.textContent='Business created.';
      }),button('Refresh team books',show));
    }
    void run(show);
  }
}
