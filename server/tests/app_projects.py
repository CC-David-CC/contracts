"""Exercise scoped app projects against an isolated restored WebOS database."""

import base64
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from hashlib import sha256
import json
import re
import sys
import uuid

from cryptography.hazmat.primitives.asymmetric import ec
import psycopg

from webos_contracts_backend import dispatch
from webos_storage.policy import Denied


database = sys.argv[1]
assert re.fullmatch(r'webos_qa_contract_projects[0-9]{2}',database)


def fixture():
    def encode(value):
        return base64.urlsafe_b64encode(value).decode().rstrip('=')
    key = ec.generate_private_key(ec.SECP256R1()).public_key().public_numbers()
    x,y = (encode(n.to_bytes(32,'big')) for n in (key.x,key.y))
    sid = uuid.uuid4()
    subject = 'user:'+str(uuid.uuid4())
    with psycopg.connect(dbname=database) as db:
        db.execute("""
            INSERT INTO webos_identity.account(subject,username,password_hash,created)
            VALUES(%s,%s,'fixture-unusable',0)
        """, (subject,'qaproject'+sid.hex[:18]))
        db.execute("""
            INSERT INTO webos_identity.registered_session(token_digest,sid,subject,account_generation,deadline,key_x,key_y)
            VALUES(%s,%s,%s,0,extract(epoch FROM now())::bigint+600,%s,%s)
        """, (encode(sha256(sid.bytes).digest()),sid,subject,x,y))
        db.execute("INSERT INTO webos_files.app_preview VALUES('contracts',%s)",(subject,))
        db.execute('INSERT INTO webos_contracts.book_access VALUES(%s)',(subject,))
    return subject,str(sid),x,y


@contextmanager
def connection(actor):
    with psycopg.connect(dbname=database) as db:
        db.execute('SET LOCAL ROLE webos_live_files')
        db.execute("""
            SELECT set_config('webos_files.subject',%s,true),set_config('webos_files.session',%s,true),
                   set_config('webos_files.key_x',%s,true),set_config('webos_files.key_y',%s,true)
        """,actor)
        db.execute("SELECT set_config('webos_files.tree_epoch',epoch::text,true) FROM webos_files.tree_authority")
        db.execute("SELECT set_config('webos_files.admission_epoch',epoch::text,true) FROM webos_files.admission_authority")
        yield db


def query(actor, statement, args=()):
    with connection(actor) as db:
        return db.execute(statement,args).fetchall()


def refused(state, actor, statement, args=()):
    try:
        query(actor,statement,args)
    except psycopg.Error as error:
        assert error.sqlstate==state,(error.sqlstate,state)
    else:
        raise AssertionError('Expected ' + state)


def run(fixture_bytes):
    actor, other = fixture(),fixture()
    for who in (actor,other):
        with connection(who) as db:
            assert db.execute('SELECT webos_files.open_home()').fetchone()==('pending',)
            db.execute("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")
    identifier=uuid.uuid4()
    save='SELECT * FROM webos_contracts.save_project(%s,%s,%s,%s)'
    load='SELECT * FROM webos_contracts.open_project(%s,%s)'
    catalog='SELECT * FROM webos_contracts.list_projects(NULL)'
    file_list="SELECT name FROM webos_files.list_directory(ARRAY[]::text[])"
    assert query(actor,file_list)==[('Documents',)]
    title='Fictional leases'
    class SignedStore:
        tree = mutation = staticmethod(connection)

    store = SignedStore()
    response = dispatch(store,actor,dict(resource='contracts',operation='project-save',
        project=str(identifier),title=title,expectedRevision=None,data=base64.b64encode(fixture_bytes).decode()))
    created,=query(actor,catalog)
    assert response==dict(id=str(identifier),title=title,acceptedRevision=created[2],sha256=created[3],bytes=created[4])
    assert created[:3]==(identifier,title,f'{identifier}.1')
    assert query(actor,save,(identifier,title,None,fixture_bytes))==[created]
    assert query(actor,catalog)==[created] and query(actor,file_list)==[('Documents',)]
    assert query(other,catalog)==[]
    refused('WF404',other,load,(identifier,None))
    refused('42501',actor,'SELECT * FROM webos_files.app_project')
    refused('42501',actor,"SELECT * FROM webos_files.list_app_projects('contracts/1-json-1',NULL)")

    opened,=query(actor,load,(identifier,created[2]))
    assert opened[:5]==created and sha256(opened[5]).hexdigest()==created[3]
    export = dispatch(store,actor,dict(resource='contracts',operation='project-open',
        project=str(identifier),expectedRevision=created[2]))
    assert base64.b64decode(export['data'],validate=True)==opened[5]
    assert dispatch(store,actor,dict(resource='contracts',operation='project-list',after=None))==dict(projects=[response],next=None)
    try:
        dispatch(store,actor,dict(resource='contracts',operation='project-open',project='invalid',expectedRevision=None))
    except Denied:
        pass
    else:
        raise AssertionError('Invalid project ID accepted')
    original=json.loads(fixture_bytes)
    assert json.loads(opened[5])==original
    refused('22023',actor,save,(identifier,title,created[2],b'{"backup":1,"backup":2}'))

    def compete(title_suffix):
        body=json.loads(fixture_bytes)
        body['backup']['contracts'][0]['title']+=title_suffix
        try:
            return query(actor,save,(identifier,title,created[2],json.dumps(body).encode()))[0]
        except psycopg.Error as error:
            assert error.sqlstate=='WF409'
            return None

    with ThreadPoolExecutor(max_workers=2) as workers:
        winner,=[row for row in workers.map(compete,(' owner edit',' competing edit')) if row]
    assert winner[2]==f'{identifier}.2'
    refused('WF409',actor,load,(identifier,created[2]))
    changed,=query(actor,load,(identifier,None))
    assert changed[:5]==winner and json.loads(changed[5])['files']==original['files']

    # Both app projects and named files share the existing home capacity.
    with psycopg.connect(dbname=database) as operator:
        limit,=operator.execute('SELECT home_entries FROM webos_files.tree_config').fetchone()
        operator.execute('UPDATE webos_files.tree_config SET home_entries=2')
    try:
        text=b'quota fixture'
        refused('42501',actor,'SELECT * FROM webos_files.accept_file(%s,NULL,%s,%s)',
                (['Third entry.txt'],text,sha256(text).hexdigest()))
        refused('42501',actor,save,(uuid.uuid4(),'Third entry',None,fixture_bytes))
    finally:
        with psycopg.connect(dbname=database) as operator:
            operator.execute('UPDATE webos_files.tree_config SET home_entries=%s',(limit,))

    with psycopg.connect(dbname=database) as operator:
        assert operator.execute("""
            SELECT count(*),count(opaque_digest),
                (SELECT count(*) FROM webos_files.location WHERE subject=%s AND id=%s)
            FROM webos_files.revision WHERE subject=%s AND id=%s
        """,(actor[0],identifier,actor[0],identifier)).fetchone()==(2,0,0)
        operator.execute("DELETE FROM webos_contracts.book_access WHERE subject=%s",(actor[0],))
    refused('42501',actor,load,(identifier,None))
    refused('42501',actor,catalog)
    print(json.dumps(dict(createRetry=True,concurrentWinner=True,revision=2,appCatalogReopen=True,
                          exportBytesAndPDFsMatch=True,sharedQuota=True,crossAccountDenied=True,
                          revocationDenied=True,opaqueBookBlobs=0,filesLocations=0)))


if __name__=='__main__':
    run(sys.stdin.buffer.read())
