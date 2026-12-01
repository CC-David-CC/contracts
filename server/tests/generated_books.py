"""Exercise generated Contracts, legacy editions and signed reviews as the Files runtime role."""
from base64 import b64decode
from copy import deepcopy
from hashlib import sha256
import json
import secrets
import sys
import time
from uuid import uuid4

import psycopg


def verify(database, opening, wholesale):
    assert database.startswith('webos_qa_contracts_generated')
    with psycopg.connect(dbname=database) as db:
        sql=db.execute
        epochs=sql('SELECT t.epoch::text,a.epoch::text FROM webos_files.tree_authority t '
                   'CROSS JOIN webos_files.admission_authority a').fetchone()

        def one(statement,*params):
            return sql(statement,params).fetchone()[0]

        def actor(enrolled=True,review=False):
            subject,sid='user:'+str(uuid4()),str(uuid4())
            keys=[secrets.token_urlsafe(32) for _ in range(2)]
            sql('INSERT INTO webos_identity.account(subject,username,password_hash,created) VALUES(%s,%s,%s,1)',
                (subject,'qacontract'+uuid4().hex[:12],'unusable'))
            sql('INSERT INTO webos_identity.registered_session VALUES(%s,%s,%s,0,%s,%s,%s)',
                (secrets.token_urlsafe(32),sid,subject,int(time.time())+600,*keys))
            if enrolled:
                sql('INSERT INTO webos_teams.enrolled VALUES(%s)',(subject,))
                sql("INSERT INTO webos_files.app_preview VALUES('contracts',%s)",(subject,))
                sql('SELECT webos_contracts.enable_books(%s)',(subject,))
            if review:
                sql('INSERT INTO webos_contracts.review_access VALUES(%s)',(subject,))
            return subject,sid,*keys

        def signin(person):
            sql('RESET ROLE')
            sql('SET LOCAL ROLE webos_live_files')
            assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
            names=('subject','session','key_x','key_y','tree_epoch','admission_epoch')
            for key,value in zip(names,(*person,*epochs),strict=True):
                one('SELECT set_config(%s,%s,true)','webos_files.'+key,value)
            if one('SELECT webos_files.open_home()')=='pending':
                one("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")

        def refused(state,operation):
            try:
                with db.transaction():
                    operation()
            except psycopg.Error as error:
                assert error.sqlstate==state,str(error)
            else:
                raise AssertionError('An invalid Contracts operation was accepted')

        def rev(row):
            return f'{row[0]}.{row[1]}'

        def info(name):
            return sql('SELECT * FROM webos_files.file_info(%s)',([name],)).fetchone()

        def save(name,document,previous=None):
            body=json.dumps(document,indent=2).encode() if isinstance(document,dict) else document
            return sql('SELECT * FROM webos_files.accept_transfer(%s,%s,%s,%s,%s)',
                       ([name],previous[2] if previous else None,body,sha256(body).hexdigest(),
                        rev(previous) if previous else None)).fetchone()

        def read(name,row):
            return one('SELECT webos_files.open_generated(%s,%s,%s)',[name],*row[:2])

        def share(permission):
            return one('SELECT webos_contracts.share_book(%s,%s,%s,%s,%s)',
                       team,[name],rev(info(name)),worker[0],permission)

        def take(filename,key):
            return one('SELECT webos_contracts.take_book(%s,%s,%s,%s)',team,project,filename,key)

        def submit(filename,local,base):
            return one('SELECT webos_contracts.submit_book(%s,%s,%s,%s,%s)',team,project,[filename],rev(local),rev(base))

        landlord,tenant,worker,stranger=actor(review=True),actor(review=True),actor(),actor(False,review=True)
        team=uuid4()
        name, personal='Vale generated.contractbook','Worker legacy.contractbook'
        legacy_body=json.dumps(opening,indent=2).encode()
        # Seed genuine legacy Files editions and working copies, then enable the
        # same generated path that starts serving after the production migration.
        sql("DELETE FROM webos_files.project_extension WHERE extension='.contractbook'")
        signin(landlord)
        one('SELECT webos_teams.create_business(%s,%s)',team,'Fictional Vale Homes')
        one('SELECT webos_teams.set_worker(%s,%s,true)',team,worker[0])
        first=save(name,legacy_body)
        assert first[1:]==(1,sha256(legacy_body).hexdigest(),len(legacy_body),False,False)
        project=share('read')
        signin(worker)
        request=uuid4()
        assert take(personal,request)==take(personal,request)
        previous=info(personal)
        assert previous[2]==first[2]
        sql('RESET ROLE')
        sql("INSERT INTO webos_files.project_extension VALUES('.contractbook','contracts/1-json-1')")

        revised=deepcopy(opening)
        contract=revised['backup']['contracts'][0]
        contract['title']='Fictional Vale accepted renewal'
        contract['value']=1200.01
        cid=contract['id']
        pdf=contract['documents'][0]
        pdf_bytes=b64decode(revised['files'][pdf['path']])
        pdf_sha=sha256(pdf_bytes).hexdigest()
        signin(worker)
        edit=save(personal,revised,previous)
        assert edit[1]==2 and edit[-2:]==(True,True)
        worker_body=read(personal,edit)
        assert json.loads(worker_body)==revised
        refused('42501',lambda:submit(personal,edit,first))
        signin(landlord)
        share('edit')
        signin(worker)
        assert submit(personal,edit,first)==f'{first[0]}.2'
        assert submit(personal,edit,first)==f'{first[0]}.2'
        signin(landlord)
        second=info(name)
        assert second[1]==2 and second[2]==edit[2]
        assert read(name,second)==worker_body
        refused('WF409',lambda:save(name,revised,first))
        assert save(name,worker_body,second)[:4]==second
        wrong=deepcopy(revised)
        wrong['backup']['contracts'][0]['value']=1200.011
        refused('22023',lambda:save(name,wrong,second))
        wrong=deepcopy(revised)
        wrong['files'].pop(pdf['path'])
        refused('22023',lambda:save('Missing PDF.contractbook',wrong))
        refused('22023',lambda:save('Wrong app.contractbook',{'app':'records','version':1}))
        copied=save('New contractbook.contractbook',wholesale)
        assert copied[1]==1 and copied[-2:]==(True,False) and json.loads(read('New contractbook.contractbook',copied))==wholesale
        refused('22023',lambda:one('SELECT webos_contracts.offer_lease(%s,%s,%s,%s,%s,0,%s)',
                                   [name],rev(second),cid,pdf['id'],tenant[0],'0'*64))
        review,edition=sql('SELECT * FROM webos_contracts.offer_lease(%s,%s,%s,%s,%s,0,%s)',
                           ([name],rev(second),cid,pdf['id'],tenant[0],pdf_sha)).fetchone()
        assert edition==1
        def decide(digest=pdf_sha):
            return one('SELECT webos_contracts.decide_lease(%s,%s,%s,%s,%s)',review,edition,rev(second),digest,'approve')
        decide()
        signin(stranger)
        refused('42501',decide)
        refused('WF409',lambda:read(name,second))
        refused('42501',lambda:save('Not eligible.contractbook',opening))
        signin(tenant)
        assert one('SELECT webos_contracts.review_pdf(%s,%s,%s)',review,edition,pdf_sha)==pdf_bytes
        refused('WF409',lambda:decide('0'*64))
        decide(); decide()
        signin(landlord)
        share('none')
        signin(worker)
        refused('42501',lambda:take('Revoked.contractbook',uuid4()))
        refused('42501',lambda:submit(personal,edit,first))
        assert read(personal,edit)==worker_body

        sql('RESET ROLE')
        sql('DELETE FROM webos_contracts.book_access WHERE subject=%s',(landlord[0],))
        signin(landlord)
        refused('42501',lambda:read(name,second))
        refused('42501',lambda:one('SELECT webos_files.read_piece(%s,%s,2,0,1024)',[name],first[0]))
        refused('42501',lambda:save(name,dict(revised,projectId='changed'),second))
        sql('RESET ROLE')
        archived=sql('SELECT r.ordinal,r.codec,r.opaque_digest,r.actor,webos_files.revision_bytes(r.subject,r.id,r.ordinal) '
                     'FROM webos_files.revision r WHERE (r.subject,r.id)=(%s,%s) ORDER BY ordinal',
                     (landlord[0],first[0])).fetchall()
        assert archived==[(1,None,first[2],landlord[0],legacy_body),(2,'contracts/1-json-1',None,worker[0],worker_body)]
        assert one('SELECT count(*) FROM webos_files.content WHERE digest=%s',second[2])==0
        assert one('SELECT count(*) FROM webos_files.content WHERE digest=%s',pdf_sha)==1
        decisions=sql('SELECT party,intent FROM webos_contracts.decision WHERE (owner_subject,item,contract_key,recipient)=(%s,%s,%s,%s) ORDER BY party',
                      (landlord[0],first[0],cid,tenant[0])).fetchall()
        assert decisions==[('landlord','approve'),('tenant','approve')]
        assert one('SELECT count(*) FROM webos_contracts.contribution c JOIN webos_contracts.book b ON b.book=c.accepted_book '
                   'WHERE (b.owner_subject,b.item,b.ordinal)=(%s,%s,2)',landlord[0],first[0])==1
        assert one('SELECT amount FROM webos_contracts.contract c JOIN webos_contracts.book b USING(book) '
                   'WHERE (b.owner_subject,b.item,b.ordinal,c.id)=(%s,%s,2,%s)',landlord[0],first[0],cid)*100==120001
        sql('SET CONSTRAINTS ALL IMMEDIATE')
        db.rollback()
        return {'legacyAcceptedBytesPreserved':True,'newGeneratedEdition':2,'newSerializedBookBlobs':0,
                'oldWorkingCopyConverted':True,'teamActorPreserved':True,'contributionReceipts':1,
                'leaseDecisions':2,'pdfSha256':pdf_sha,'contractHundredths':120001,
                'staleWrongAppMissingPdfAndFractionalAmountRejected':True,'revocationCoversOpenChunksWritesAndTeam':True,
                'testDataRolledBack':True}


if __name__=='__main__':
    fixtures=json.load(sys.stdin)
    print(json.dumps(verify(sys.argv[1],fixtures['lease'],fixtures['wholesale']),indent=2))
