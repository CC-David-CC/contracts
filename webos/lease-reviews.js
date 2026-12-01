import {openPdf, closePdf, renderPdfPage} from '../src/lib/doctext.js';

const bytesFromBase64 = value => Uint8Array.from(atob(value), c => c.charCodeAt(0));
const sha256 = async data => Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',data)), b => b.toString(16).padStart(2,'0')).join('');
function node(tag, text) {
  const element = document.createElement(tag);
  if (text !== undefined) element.textContent = text;
  return element;
}
function button(label, click) {
  const element = node('button',label);
  element.type = 'button';
  element.addEventListener('click',click);
  return element;
}
function inputLabel(caption, control) {
  const label = node('label',caption);
  label.append(' ',control);
  return label;
}
function state(row) {
  if (row.decisions.some(d => d.intent === 'decline')) return 'Declined';
  return row.decisions.length === 2 ? 'Approved by both parties' : 'Awaiting decision';
}

export async function installLeaseReviews(studio, context, signal, openProject) {
  function check() {
    if (signal.aborted || !context.valid()) throw new DOMException('The account session ended.','AbortError');
  }
  async function request(operation, fields) {
    check();
    const value = await context.files.request(operation,{resource:'contracts',...fields});
    check();
    return value;
  }
  const firstPage = () => request('lease-list',{after:null,afterEdition:0});
  await firstPage(); // The server limits this feature to designated registered accounts.
  check();
  const launch = button('Lease reviews',open);
  studio.element.querySelector('.binary-studio-tools').append(launch);
  function open() {
    if (studio.element.querySelector('.lease-reviews')) return;
    const dialog = node('dialog');
    dialog.className = 'lease-reviews';
    const title = node('h2','Lease reviews');
    const identity = node('p','Your account ID: '+context.owner);
    const body = node('section'), message = node('p');
    message.setAttribute('role','status');
    const close = button('Close reviews',()=>dialog.close());
    dialog.append(title,identity,message,body,close);
    studio.element.append(dialog);
    dialog.showModal();
    const style = node('style', '.lease-reviews{box-sizing:border-box;width:min(48rem,96vw);max-height:90dvh;overflow:auto;padding:1rem;color:#182027;background:#fff}.lease-reviews p,.lease-reviews code,.lease-reviews label{overflow-wrap:anywhere}.lease-reviews label{display:block;margin:.6rem 0}.lease-reviews input,.lease-reviews select{box-sizing:border-box;max-width:100%}.lease-reviews button{min-height:38px;margin:.2rem}.lease-reviews canvas{display:block;max-width:100%;height:auto}.lease-reviews .lease-page{max-width:100%;overflow:auto}.lease-reviews pre{white-space:pre-wrap;overflow-wrap:anywhere;line-height:1.45;font:inherit}.lease-reviews li{margin:.45rem 0}');
    dialog.append(style);
    let pdf, busy=false, reviews=[];
    function active() {
      check();
      if (!dialog.open) throw new DOMException('Review closed.','AbortError');
    }
    const end = () => { if (dialog.open) dialog.close(); };
    signal.addEventListener('abort',end,{once:true});
    dialog.addEventListener('close',()=>{
      signal.removeEventListener('abort',end);
      void closePdf(pdf);
      dialog.remove();
      launch.focus();
    },{once:true});
    async function run(action) {
      if (busy) return;
      busy=true; body.inert=true; message.textContent='';
      try { active(); await action(); }
      catch(error) {
        if (dialog.open && error.name!=='AbortError') message.textContent=error.status===409 ?
          'This project or review edition changed. Reopen it before continuing.' : error.message;
      } finally { busy=false; body.inert=false; }
    }
    const actionButton = (label, action)=>button(label,()=>void run(action));
    async function reset() {
      await closePdf(pdf); pdf=null; active(); body.replaceChildren();
    }
    async function listing() {
      await reset();
      reviews=[];
      let page=await firstPage();
      while (true) {
        active(); reviews.push(...page.reviews);
        if (page.reviews.length<50) break;
        const last=page.reviews.at(-1);
        page=await request('lease-list',{after:last.agreement,afterEdition:last.edition});
      }
      const binding=studio.inspect();
      if (binding.acceptedRevision && !binding.dirty && (binding.project || binding.path)) {
        body.append(actionButton('Prepare lease from saved book',()=>prepare(binding)));
      }
      else body.append(node('p','Open a saved Contracts book to send a lease PDF.'));
      const items=node('ul');
      for (const row of reviews.toReversed()) {
        const li=node('li');
        li.append(actionButton(row.title+' · Edition '+row.edition+' · '+state(row)+(row.current?'':' · Earlier edition'),()=>inspect(row)));
        items.append(li);
      }
      if (!reviews.length) body.append(node('p','No addressed leases yet.'));
      body.append(items, actionButton('Refresh reviews',listing));
    }
    async function preview(bytes) {
      const loaded=await openPdf(new Blob([bytes],{type:'application/pdf'}),import.meta.url);
      if (!dialog.open || signal.aborted || !context.valid()) { await closePdf(loaded); active(); }
      pdf=loaded;
      let number=1;
      const canvas=node('canvas'), info=node('p'), viewport=node('div'), pageText=node('pre');
      viewport.className='lease-page'; viewport.append(canvas); pageText.hidden=true;
      let zoomed=false;
      const zoom=button('Enlarge page',()=>{
        zoomed=!zoomed; canvas.style.maxWidth=zoomed?'none':'100%';
        zoom.textContent=zoomed?'Fit page':'Enlarge page';
      });
      const readText=actionButton('Read page text',async()=>{
        if (pageText.hidden) {
          const page=await pdf.getPage(number);
          const content=await page.getTextContent();
          active();
          pageText.textContent=content.items.filter(item=>typeof item.str==='string')
            .map(item=>item.str+(item.hasEOL?'\n':' ')).join('').trim() || 'This page has no text layer. Enlarge the page to inspect the image.';
        }
        pageText.hidden=!pageText.hidden;
        readText.textContent=pageText.hidden?'Read page text':'Hide page text';
        if (!pageText.hidden) pageText.scrollIntoView({block:'nearest'});
      });
      const previous=actionButton('Previous page',async()=>{number--;await draw();});
      const next=actionButton('Next page',async()=>{number++;await draw();});
      async function draw() {
        pageText.hidden=true; pageText.textContent=''; readText.textContent='Read page text';
        const page=await pdf.getPage(number), bounds=page.getViewport({scale:1});
        const scale=Math.min(1.35,1300/Math.max(bounds.width,bounds.height));
        await renderPdfPage(pdf,number,{canvas,scale});
        active();
        info.textContent='Page '+number+' of '+pdf.numPages;
        previous.disabled=number===1; next.disabled=number===pdf.numPages;
      }
      body.append(info,zoom,readText,pageText,viewport,previous,next);
      await draw();
    }
    async function prepare(binding) {
      await reset();
      const {project,path,acceptedRevision}=binding;
      const file=project ? await openProject(context.files,project,acceptedRevision) : await context.files.read(path);
      active();
      if (file.acceptedRevision!==acceptedRevision) throw Error('The saved book changed. Open its current revision to prepare a lease.');
      const book=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(file.data));
      const choices=[];
      for (const contract of book.backup.contracts) {
        if (contract.type!=='lease' || contract.deletedAt) continue;
        for (const doc of contract.documents) {
          if (!doc.deletedAt && /\.pdf$/i.test(doc.path)) choices.push({contract,doc});
        }
      }
      body.append(actionButton('Back to reviews',listing));
      if (!choices.length) { body.append(node('p','Attach a PDF to a lease and save the book first.')); return; }
      const select=node('select');
      choices.forEach(({contract,doc},i)=>select.add(new Option(contract.title+' — '+doc.name,String(i))));
      const recipient=node('input');
      recipient.placeholder='user:…'; recipient.autocomplete='off';
      body.append(inputLabel('Lease PDF',select),inputLabel('Tenant WebOS account ID',recipient));
      body.append(actionButton('Preview addressed PDF',async()=>{
        const tenant=recipient.value.trim(), {contract,doc}=choices[Number(select.value)];
        if (!/^user:[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(tenant) || tenant===context.owner) throw Error('Enter the other person’s immutable WebOS account ID.');
        const bytes=bytesFromBase64(book.files[doc.path]), digest=await sha256(bytes);
        const latest=reviews.find(r=>r.current && r.tenant===tenant && r.landlord===context.owner &&
          r.contract===contract.id && r.revision.split('.')[0]===file.acceptedRevision.split('.')[0]);
        await reset(); body.append(actionButton('Back to reviews',listing),node('h3',contract.title),node('p','Recipient: '+tenant),
          node('p','Saved book revision: '+acceptedRevision),node('p','PDF SHA-256: '+digest));
        await preview(bytes);
        body.append(actionButton(latest?'Send amended edition':'Send for review',async()=>{
          const source=project ? {project} : {path};
          await request(project?'project-lease-offer':'lease-offer',{
            ...source,revision:acceptedRevision,contract:contract.id,document:doc.id,
            recipient:tenant,priorEdition:latest?.edition??0,pdfSHA256:digest,
          });
          await listing(); message.textContent='Delivered for review. Each party can now record a decision.';
        }));
      }));
    }
    async function inspect(row) {
      await reset();
      body.append(actionButton('Back to reviews',listing),node('h3',row.title),
        node('p','Edition '+row.edition+' · '+state(row)),node('p','Landlord: '+row.landlord),node('p','Tenant: '+row.tenant),
        node('p','Saved book revision: '+row.revision),node('p','PDF SHA-256: '+row.pdfSHA256));
      for (const d of row.decisions) body.append(node('p',d.party+' · '+d.intent+' · '+d.at));
      const identity={agreement:row.agreement,edition:row.edition,pdfSHA256:row.pdfSHA256};
      const result=await request('lease-pdf',identity), bytes=bytesFromBase64(result.data);
      if (await sha256(bytes)!==row.pdfSHA256) throw Error('The received PDF differs from this edition.');
      await preview(bytes);
      if (row.current && !row.decisions.some(d=>d.actor===context.owner||d.intent==='decline')) {
        for (const [caption,intent] of [['Approve this exact PDF','approve'],['Decline this edition','decline']]) {
          body.append(actionButton(caption,async()=>{
            await request('lease-decide',{...identity,revision:row.revision,intent});
            await listing(); message.textContent='Your decision was recorded.';
          }));
        }
      }
      if (state(row)==='Approved by both parties') {
        const name='Lease '+row.agreement+' edition '+row.edition+'.lease-receipt.json';
        const {current, ...receipt}=row;
        const packageBytes=()=>new TextEncoder().encode(JSON.stringify({
          app:'contracts',schema:'webos-approved-lease/1',receipt,pdfBase64:result.data,
        },null,2)+'\n');
        body.append(actionButton('Download approved package',()=>{
          const url=URL.createObjectURL(new Blob([packageBytes()],{type:'application/json'}));
          const link=node('a');
          link.href=url;
          link.download=name;
          link.hidden=true;
          dialog.append(link);
          link.click();
          link.remove();
          setTimeout(()=>URL.revokeObjectURL(url),60000);
          message.textContent='Downloaded '+name+'.';
        }));
        body.append(actionButton('Save approved package to My files',async()=>{
          const data=packageBytes();
          try { await context.files.write(name,data); }
          catch(error) {
            if (error.status!==409) throw error;
            if ((await context.files.read(name)).sha256!==await sha256(data)) throw Error('A different file occupies the receipt path in My files.');
          }
          active(); message.textContent='Saved '+name+' to My files.';
        }));
      }
    }
    void run(listing);
  }
}
