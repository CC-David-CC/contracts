"""Exercise real PostgreSQL Files operations under its runtime role in an isolated database."""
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


def verify(database, document):
    if not re.fullmatch(r'webos_qa_books_\d{8}_\d{2}', database):
        raise ValueError('Expected the isolated Contracts qualification database')
    checks = []
    db = psycopg.connect(dbname=database)
    execute = db.execute

    def register():
        subject = 'user:' + str(uuid.uuid4())
        sid = str(uuid.uuid4())
        keys = [secrets.token_urlsafe(32) for _ in range(2)]
        execute('INSERT INTO webos_identity.account(subject,username,password_hash,created) VALUES(%s,%s,%s,1)',
                (subject, 'qabook' + uuid.uuid4().hex[:12], 'unusable'))
        execute('INSERT INTO webos_identity.registered_session VALUES(%s,%s,%s,0,%s,%s,%s)',
                (secrets.token_urlsafe(32), sid, subject, int(time.time())+600, *keys))
        return (subject, sid, *keys)

    def sign_in(actor):
        execute('RESET ROLE')
        execute('SET LOCAL ROLE webos_live_files')
        assert execute('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone() == (False, False)
        for key, value in zip(('subject','session','key_x','key_y','tree_epoch','admission_epoch'), (*actor,*epochs), strict=True):
            execute('SELECT set_config(%s,%s,true)', ('webos_files.'+key, value))
        if execute('SELECT webos_files.open_home()').fetchone() == ('pending',):
            execute("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")

    def save(doc, path, previous=None, with_token=True):
        data = json.dumps(doc, ensure_ascii=True, indent=2).encode()
        return execute('SELECT * FROM webos_files.accept_file(%s,%s,%s,%s,%s)',
            (path, previous[2] if previous else None, data, hashlib.sha256(data).hexdigest(),
             token(previous) if previous and with_token else None)).fetchone()

    def token(row):
        return str(row[0])+'.'+str(row[1])

    def read(row, path):
        return execute('SELECT webos_contracts.open_book(%s,%s,%s)', (path, row[0], row[1])).fetchone()[0]

    def rejected(label, state, operation):
        try:
            with db.transaction():
                operation()
        except psycopg.Error as error:
            assert error.sqlstate == state, (label, error.sqlstate, state)
            checks.append(label)
        else:
            raise AssertionError(label)

    name = ['Regional.contractbook']
    try:
        owner, outsider = register(), register()
        epochs = execute('SELECT t.epoch::text,a.epoch::text FROM webos_files.tree_authority t CROSS JOIN webos_files.admission_authority a').fetchone()
        execute('SELECT webos_contracts.enable_books(%s)',(owner[0],))
        sign_in(owner)
        settings = document['backup']['settings']
        settings.update(reportingCurrency='USD',rates={'JPY':{'rate':0.00674,'at':'2027-03-01'}},
                        locations=[{'id':'tokyo','name':'Tokyo','timeZone':'Asia/Tokyo'}, {'id':'london','name':'London','timeZone':'Europe/London'}])
        contract = document['backup']['contracts'][0]
        contract.update(title='東京 · Lease',locationId='tokyo',timeZone='Asia/Tokyo',currency='JPY',value=987654321,
                        endDate='2027-07-31',tags=['first','second','first'],
                        decision={'kind':'snoozed','date':'2027-06-01','forTermEnd':'2027-08-31','until':'2027-06-15'},
                        termHistory=[{'end':'2026-07-31','start':'2026-05-01','ended':'renewed','value':12345.67,'currency':'USD'},
                                     {'end':'2027-01-31','start':'2026-08-01','ended':'renewed','value':987650000,'currency':'JPY'}],
                        obligations=[{'id':'rent','text':'Check rent','due':'2027-03-31','owner':'us','done':False,
                            'repeat':{'every':'monthly','anchor':'2027-01-31','count':12,'until':None,'contractEnd':False},
                            'history':[{'due':'2027-01-31','doneAt':1801396800000},{'due':'2027-02-28','doneAt':1803816000000}]},
                            {'id':'inspect','text':'Inspect entrance','due':None,'owner':'them','done':True}])
        attachment = copy.deepcopy(contract['documents'][0])
        original_path = attachment['path']
        attachment.update(id='second',path=original_path[:-4]+'-copy.pdf')
        contract['documents'].append(attachment)
        document['files'][attachment['path']] = document['files'][original_path]
        first = save(document,name)
        assert json.loads(read(first,name)) == document
        checks.append('exact multi-currency book, dates, repeated tags, optional fields, obligations and ordered attachments')
        rejected('runtime cannot read raw contract tables','42501',lambda: execute('TABLE webos_contracts.contract'))
        rejected('runtime cannot grant normalization access','42501',lambda: execute('SELECT webos_contracts.enable_books(%s)',(outsider[0],)))
        for label, mutate in (
            ('missing contact',lambda d,c: c.update(contactId='unknown')),
            ('wrong location timezone',lambda d,c: c.update(timeZone='Europe/London')),
            ('missing location timezone',lambda d,c: c.pop('timeZone')),
            ('duplicate local ID',lambda d,c: d['backup']['contracts'].append(c)),
            ('invalid date',lambda d,c: c.update(endDate='2027-02-30')),
            ('wrong project app',lambda d,c: d.update(app='records')),
            ('unsupported project version',lambda d,c: d.update(version=2)),
            ('unreferenced payload',lambda d,c: d['files'].update({'extra':'YQ=='})),
            ('wrong attachment length',lambda d,c: c['documents'][0].update(size=1)),
            ('missing attachment',lambda d,c: d['files'].pop(c['documents'][0]['path'])),
            ('wrong attachment path',lambda d,c: c['documents'][0].update(path='elsewhere.pdf')),
            ('invalid term decision',lambda d,c: c['decision'].update(forTermEnd='2027-08-20')),
            ('invalid term history order',lambda d,c: c['termHistory'].reverse()),
            ('invalid recurrence limits',lambda d,c: c['obligations'][0]['repeat'].update(contractEnd=True)),
            ('wrong amount type',lambda d,c: c.update(value='987654321')),
            ('unknown nested business facts',lambda d,c: c.update(extraPeople=[{'name':'X'}])),
        ):
            bad=copy.deepcopy(document)
            mutate(bad,bad['backup']['contracts'][0])
            rejected(label,'22023',lambda:save(bad,name,first))
        assert json.loads(read(first,name)) == document
        rejected('expected revision required','WF409',lambda:save(document,name,first,False))
        updated=copy.deepcopy(document)
        updated['backup']['contracts'][0]['value']=987654322
        second=save(updated,name,first)
        assert second[1]==2 and json.loads(read(second,name))==updated
        rejected('stale write rejected','WF409',lambda:save(document,name,first))
        draft=save(document,['Draft.contractbook'])
        assert draft[0]!=second[0] and draft[1]==1 and json.loads(read(draft,['Draft.contractbook']))==document
        dest=['Documents','Renamed book.bin']
        execute('SELECT webos_files.change_location(%s,%s,%s,%s)',(name,second[2],dest,token(second)))
        assert json.loads(read(second,dest))==updated
        checks.append('Save As, changed bytes, stable file identity across rename and move')
        sign_in(outsider)
        assert read(second,dest) is None
        checks.append('other immutable subject cannot read known file revision')
        sign_in(owner)
        execute('RESET ROLE')
        rows=execute("""SELECT c.amount,c.currency,l.zone,
            (SELECT count(*) FROM webos_contracts.tag t WHERE (t.book,t.contract)=(c.book,c.id)),
            (SELECT count(*) FROM webos_contracts.attachment a WHERE (a.book,a.contract)=(c.book,c.id)),
            (SELECT count(DISTINCT a.digest) FROM webos_contracts.attachment a WHERE (a.book,a.contract)=(c.book,c.id)),
            (SELECT count(*) FROM webos_contracts.completion h WHERE (h.book,h.contract)=(c.book,c.id))
            FROM webos_contracts.book b JOIN webos_contracts.contract c USING(book) JOIN webos_contracts.location l
            ON (l.book,l.id)=(c.book,c.location) WHERE (b.owner_subject,b.item,b.ordinal)=(%s,%s,2) AND c.id=%s""",
            (owner[0],second[0],contract['id'])).fetchone()
        assert rows==(987654322,'JPY','Asia/Tokyo',3,2,1,2)
        checks.append('independent SQL counts, identity, exact money and deduplicated attachment')
        execute('DELETE FROM webos_contracts.book_access WHERE subject=%s',(owner[0],))
        sign_in(owner)
        rejected('revoked actor cannot read tracked book','42501',lambda:read(second,dest))
        rejected('revoked actor cannot replace tracked book','42501',lambda:save(document,dest,second))
        return checks
    finally:
        db.rollback()
        db.close()


if __name__ == '__main__':
    doc=json.loads(base64.b64decode(os.environ['WEBOS_TEST_CONTRACT_BOOK']))
    results=verify(sys.argv[1],doc)
    print(json.dumps({'passed':len(results),'checks':results},indent=2))
