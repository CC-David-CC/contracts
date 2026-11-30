"""Exercise delegated Contracts work through production-role functions in a disposable PostgreSQL clone."""
import base64
import copy
import hashlib
import json
import os
import re
import secrets
import sys
import time
import uuid
import psycopg


def verify(database, opening):
    assert re.fullmatch(r'webos_qa_contract_team_\d{2}', database)
    db=psycopg.connect(dbname=database)
    sql=db.execute
    checks=[]
    def actor():
        subject='user:'+str(uuid.uuid4())
        sid=str(uuid.uuid4())
        keys=[secrets.token_urlsafe(32) for _ in range(2)]
        sql('INSERT INTO webos_identity.account(subject,username,password_hash,created) VALUES(%s,%s,%s,1)',
            (subject,'qateam'+uuid.uuid4().hex[:12],'unusable'))
        sql('INSERT INTO webos_identity.registered_session VALUES(%s,%s,%s,0,%s,%s,%s)',
            (secrets.token_urlsafe(32),sid,subject,int(time.time())+600,*keys))
        sql('INSERT INTO webos_teams.enrolled VALUES(%s)',(subject,))
        sql("INSERT INTO webos_files.app_preview VALUES('contracts',%s)",(subject,))
        sql('SELECT webos_contracts.enable_books(%s)',(subject,))
        return (subject,sid,*keys)
    def signin(person):
        sql('RESET ROLE');sql('SET LOCAL ROLE webos_live_files')
        assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
        for name,v in zip(('subject','session','key_x','key_y','tree_epoch','admission_epoch'),(*person,*epochs),strict=True):
            sql('SELECT set_config(%s,%s,true)',('webos_files.'+name,v))
        if sql('SELECT webos_files.open_home()').fetchone()==('pending',):sql("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")
    def reject(label,code,func):
        try:
            with db.transaction():func()
        except psycopg.Error as e:assert e.sqlstate==code,(label,e.sqlstate,str(e))
        else:raise AssertionError(label)
        checks.append(label)
    def one(statement,*params):
        return sql(statement,params).fetchone()[0]
    def file_state(path):
        return sql('SELECT * FROM webos_files.file_info(%s)',([path],)).fetchone()
    def rev(row):return str(row[0])+'.'+str(row[1])
    def save(name,document,old=None):
        body=json.dumps(document,indent=2).encode()
        return sql('SELECT * FROM webos_files.accept_file(%s,%s,%s,%s,%s)',
            ([name],old[2] if old else None,body,hashlib.sha256(body).hexdigest(),rev(old) if old else None)).fetchone()
    def share(level,version=None,subject=None):
        return one('SELECT webos_contracts.share_book(%s,%s,%s,%s,%s)',team,[name],version or rev(file_state(name)),subject or worker[0],level)
    def take(project,filename,key):return one('SELECT webos_contracts.take_book(%s,%s,%s,%s)',team,project,filename,key)
    def submit(project,filename,local,base):return one('SELECT webos_contracts.submit_book(%s,%s,%s,%s,%s)',team,project,[filename],local,base)
    try:
        manager,worker,other=actor(),actor(),actor()
        epochs=sql('SELECT t.epoch::text,a.epoch::text FROM webos_files.tree_authority t CROSS JOIN webos_files.admission_authority a').fetchone()
        team=uuid.uuid4(); name='Vale.contractbook'; personal='Worker.contractbook'
        signin(manager)
        one('SELECT webos_teams.create_business(%s,%s)',team,'Vale Homes')
        home=save(name,opening)
        private=save('Private.contractbook',opening)
        reject('grant needs current membership','42501',lambda:share('read'))
        one('SELECT webos_teams.set_worker(%s,%s,true)',team,worker[0])
        target=share('read')
        assert share('read')==target
        assert one('SELECT count(*) FROM webos_contracts.team_grants(%s,%s)',team,[name])==1
        signin(other)
        assert sql('SELECT * FROM webos_contracts.team_books()').fetchall()==[]
        reject('separate subject cannot collect the shared project','42501',lambda:take(target,personal,uuid.uuid4()))
        signin(worker)
        assert sql('SELECT book_name,permission FROM webos_contracts.team_books()').fetchall()==[(name,'read')]
        reject('worker cannot inspect manager grants','42501',lambda:one('SELECT count(*) FROM webos_contracts.team_grants(%s,%s)',team,[name]))
        reject('ordinary runtime cannot read working-copy tables','42501',lambda:sql('TABLE webos_contracts.working_copy'))
        request=uuid.uuid4()
        item=take(target,personal,request)
        assert take(target,personal,request)==item
        reject('changed copy request refused','WF409',lambda:take(target,'Another.contractbook',request))
        reject('filename collision preserves working copy','WF409',lambda:take(target,personal,uuid.uuid4()))
        original=file_state(personal)
        assert original[0]==item and original[2]==home[2]
        assert json.loads(one('SELECT webos_contracts.open_book(%s,%s,%s)',[personal],item,1))==opening
        assert one('SELECT webos_contracts.open_book(%s,%s,%s)',['Private.contractbook'],private[0],1) is None
        edited=copy.deepcopy(opening);edited['backup']['contracts'][0]['title']='Worker amendment'
        change=save(personal,edited,original)
        reject('reader cannot submit their saved edit','42501',lambda:submit(target,personal,rev(change),rev(home)))
        signin(manager);share('edit')
        signin(worker)
        accepted=submit(target,personal,rev(change),rev(home))
        assert accepted==str(home[0])+'.2'
        assert submit(target,personal,rev(change),rev(home))==accepted
        own=save('Ordinary copy.contractbook',edited)
        reject('an unlinked personal copy cannot update the shared file','42501',lambda:submit(target,'Ordinary copy.contractbook',rev(own),accepted))
        signin(manager)
        after=file_state(name)
        assert rev(after)==accepted and after[2]==change[2]
        newer=copy.deepcopy(edited);newer['backup']['contracts'][0]['title']='Manager correction'
        now=save(name,newer,after)
        signin(worker)
        assert submit(target,personal,rev(change),rev(home))==accepted
        pending=copy.deepcopy(edited);pending['backup']['contracts'][0]['title']='Unsubmitted worker edit'
        draft=save(personal,pending,change)
        reject('concurrent manager change preserves draft','WF409',lambda:submit(target,personal,rev(draft),accepted))
        assert json.loads(one('SELECT webos_contracts.open_book(%s,%s,%s)',[personal],item,draft[1]))==pending
        recovered=take(target,'Latest.contractbook',uuid.uuid4())
        assert json.loads(one('SELECT webos_contracts.open_book(%s,%s,1)',['Latest.contractbook'],recovered))==newer
        checks.append('latest shared edition and separate unsent worker edit both recoverable')
        signin(manager);share('none');signin(worker)
        assert sql('SELECT * FROM webos_contracts.team_books()').fetchall()==[]
        reject('revocation stops new copies','42501',lambda:take(target,'Blocked.contractbook',uuid.uuid4()))
        reject('revocation stops updates and retries','42501',lambda:submit(target,personal,rev(draft),accepted))
        assert json.loads(one('SELECT webos_contracts.open_book(%s,%s,%s)',[personal],item,draft[1]))==pending
        signin(manager);share('edit')
        fresh=copy.deepcopy(newer);fresh['projectId']='another-project'
        replaced=save(name,fresh,now)
        signin(worker)
        assert not sql('SELECT * FROM webos_contracts.team_books()').fetchall()
        reject('different project identity cannot inherit a grant','42501',lambda:take(target,'Replaced.contractbook',uuid.uuid4()))
        signin(manager);save(name,newer,replaced)
        one('SELECT webos_teams.set_worker(%s,%s,false)',team,worker[0])
        one('SELECT webos_teams.set_worker(%s,%s,true)',team,worker[0])
        signin(worker);assert not sql('SELECT * FROM webos_contracts.team_books()').fetchall()
        checks.append('removing and readding a worker does not restore grants')
        sql('RESET ROLE')
        receipts=sql("""SELECT base.ordinal,accepted.ordinal,r.actor,submitted.ordinal,r.digest FROM webos_contracts.contribution c
            JOIN webos_contracts.book base ON c.base_book=base.book
            JOIN webos_contracts.book accepted ON c.accepted_book=accepted.book
            JOIN webos_contracts.book submitted ON c.submitted_book=submitted.book
            JOIN webos_files.revision r ON (r.subject,r.id,r.ordinal)=(accepted.owner_subject,accepted.item,accepted.ordinal)
            WHERE base.owner_subject=%s AND submitted.owner_subject=%s""",(manager[0],worker[0])).fetchall()
        assert receipts==[(1,2,worker[0],2,change[2])]
        checks.append('one contribution receipt and worker-attributed owner revision despite retries')
        return checks
    finally:
        db.rollback();db.close()

if __name__=='__main__':
    results=verify(sys.argv[1],json.loads(base64.b64decode(os.environ['WEBOS_TEAM_BOOK'])))
    print(json.dumps({'passed':len(results),'checks':results},indent=2))
