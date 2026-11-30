"""Run on PostgreSQL 16 in a disposable, migrated qualification database. Every fixture rolls back."""
import base64
import hashlib
import json
import re
import secrets
import sys
import time
import uuid

import psycopg

name = sys.argv[1]
assert re.fullmatch(r'webos_qa_restore_[0-9]{8}_leasereview[0-9]+', name)
digest = lambda data: hashlib.sha256(data).hexdigest()
db = psycopg.connect(dbname=name)
execute = db.execute

def account():
    sid=uuid.uuid4()
    subject='user:'+str(uuid.uuid4())
    key=[secrets.token_urlsafe(32) for _ in range(2)]
    execute('INSERT INTO webos_identity.account(subject,username,password_hash,created) VALUES(%s,%s,%s,1)',
            (subject,'qa'+sid.hex[:20],'unusable'))
    execute('INSERT INTO webos_identity.registered_session VALUES(%s,%s,%s,0,%s,%s,%s)',
            (secrets.token_urlsafe(32),sid,subject,int(time.time())+300,*key))
    execute('INSERT INTO webos_contracts.review_access VALUES(%s)',(subject,))
    return subject,str(sid),*key

def session(actor):
    execute('RESET ROLE')
    execute('SET LOCAL ROLE webos_qa_files')
    for key,value in zip(('subject','session','key_x','key_y','tree_epoch','admission_epoch'),(*actor,tree,admission),strict=True):
        execute('SELECT set_config(%s,%s,true)',('webos_files.'+key,value))
    if execute('SELECT webos_files.open_home()').fetchone()[0]=='pending':
        execute("SELECT webos_files.finish_tree_home(ARRAY[]::text[])")

def denied(state,sql,args=()):
    try:
        with db.transaction(): execute(sql,args)
    except psycopg.Error as exc: assert exc.sqlstate==state,(exc.sqlstate,state,exc)
    else: raise AssertionError('Unexpectedly permitted operation')

def save(pdf,previous=None):
    attachment={'id':'document','path':'contract-manager/docs/L1/lease.pdf','size':len(pdf)}
    book={'app':'contracts','version':1,'backup':{'app':'contract-manager','version':1,
          'contracts':[{'id':'L1','title':'Synthetic house lease','type':'lease','documents':[attachment]}]},
          'files':{attachment['path']:base64.b64encode(pdf).decode()}}
    raw=json.dumps(book).encode()
    item,num,*_=execute('SELECT * FROM webos_files.accept_file(%s,%s,%s,%s)',(path,previous,raw,digest(raw))).fetchone()
    return str(item)+'.'+str(num),digest(raw)

offer='SELECT * FROM webos_contracts.offer_lease(%s,%s,%s,%s,%s,%s,%s)'
decide='SELECT webos_contracts.decide_lease(%s,%s,%s,%s,%s)'
read='SELECT webos_contracts.review_pdf(%s,%s,%s)'
listing='SELECT * FROM webos_contracts.list_reviews(NULL,0)'
path=['Test.contractbook']
try:
    landlord,tenant,outsider=(account() for _ in range(3))
    tree,admission=execute('SELECT t.epoch::text,a.epoch::text FROM webos_files.tree_authority t CROSS JOIN webos_files.admission_authority a').fetchone()
    session(landlord)
    denied('42501','SELECT * FROM webos_contracts.decision')
    first=b'%PDF-1.4\nSynthetic first document\n%%EOF'
    revision,old=save(first)
    def offer_args(rev,prior,pdf): return (path,rev,'L1','document',tenant[0],prior,digest(pdf))
    args=offer_args(revision,0,first)
    denied('22023',offer,(*args[:-1],'0'*64))
    thread,ed=execute(offer,args).fetchone()
    assert ed==1 and execute(offer,args).fetchone()==(thread,1)
    assert execute(listing).fetchone()[9]==[]
    session(outsider)
    assert execute(listing).fetchall()==[]
    denied('42501',read,(thread,1,digest(first)))
    denied('42501',decide,(thread,1,revision,digest(first),'approve'))
    for actor in (landlord,tenant):
        session(actor)
        assert execute(read,(thread,1,digest(first))).fetchone()[0]==first
        denied('WF409',decide,(thread,1,revision,'1'*64,'approve'))
        for _ in range(2): execute(decide,(thread,1,revision,digest(first),'approve'))
    assert len(execute(listing).fetchone()[9])==2
    denied('WF409',decide,(thread,1,revision,digest(first),'decline'))
    session(landlord)
    second=b'%PDF-1.4\nSynthetic amended document\n%%EOF'
    amended,_=save(second,old)
    denied('WF409',offer,args)
    assert execute(offer,offer_args(amended,1,second)).fetchone()==(thread,2)
    assert execute(read,(thread,1,digest(first))).fetchone()[0]==first
    session(tenant)
    assert [len(row[9]) for row in execute(listing).fetchall()]==[2,0]
    denied('WF409',decide,(thread,1,revision,digest(first),'approve'))
    execute(decide,(thread,2,amended,digest(second),'decline'))
    session(landlord)
    denied('WF409',decide,(thread,2,amended,digest(second),'approve'))
    execute('RESET ROLE')
    execute('DELETE FROM webos_contracts.review_access WHERE subject=%s',(tenant[0],))
    session(tenant)
    denied('42501',listing)
    execute('RESET ROLE')
    execute('DELETE FROM webos_identity.registered_session WHERE sid=%s',(landlord[1],))
    execute('SET LOCAL ROLE webos_qa_files')
    for k,v in zip(('subject','session','key_x','key_y'),landlord,strict=True):
        execute('SELECT set_config(%s,%s,true)',('webos_files.'+k,v))
    denied('42501',listing)
    print(json.dumps(dict(duplicateDelivery='one edition',approvals=2,approvedPayloadVerified=True,
         changedDigestRefused=True,outsiderDenied=True,oldBytesRetained=True,amendmentNeedsBothDecisions=True,
         declineFinal=True,staleApprovalRefused=True,canaryRemovalEffective=True,revocationEffective=True)))
finally:
    db.rollback()
    db.close()
