"""Exercise registered Contracts with no preview, book, review or team enrollments."""

from base64 import b64encode
from hashlib import sha256
import json
from secrets import token_urlsafe
from time import time
from uuid import uuid4

import psycopg


def verify(database, opening, room_pdf, retirement=False, cleanup=False, migration=None):
    assert database.startswith('webos_qa_')
    if retirement and database not in ('webos_qa_retired_business01','webos_qa_retired_records_package01',
                                        'webos_qa_retired_contract_editions_package01'):
        raise ValueError('Use the isolated business-project restore')
    if (cleanup and not retirement) or (migration and not cleanup):
        raise ValueError('Contracts cleanup requires a retirement rehearsal')
    with psycopg.connect(dbname=database) as db:
        sql = db.execute
        if migration:
            sql('SET LOCAL ROLE webos_live_migrator')
            sql(migration)
            sql('RESET ROLE')
        epochs = sql('SELECT t.epoch::text,a.epoch::text FROM webos_files.tree_authority t '
                     'CROSS JOIN webos_files.admission_authority a').fetchone()

        def actor():
            subject, session = 'user:' + str(uuid4()), str(uuid4())
            x, y = token_urlsafe(32), token_urlsafe(32)
            sql('INSERT INTO webos_identity.account(subject,username,password_hash,created) VALUES(%s,%s,%s,1)',
                (subject, 'qacontract' + uuid4().hex[:12], 'unusable'))
            sql('INSERT INTO webos_identity.registered_session VALUES(%s,%s,%s,0,%s,%s,%s)',
                (token_urlsafe(32), session, subject, int(time()) + 600, x, y))
            return subject, session, x, y

        def signin(person, ready=True):
            sql('RESET ROLE')
            sql('SET LOCAL ROLE webos_live_files')
            assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone() == (False, False)
            keys = ('subject', 'session', 'key_x', 'key_y', 'tree_epoch', 'admission_epoch')
            for key, value in zip(keys, (*person, *epochs), strict=True):
                sql('SELECT set_config(%s,%s,true)', ('webos_files.' + key, value))
            if ready and sql('SELECT webos_files.open_home()').fetchone() == ('pending',):
                sql("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")

        def refused(state, statement, args=()):
            try:
                with db.transaction():
                    sql(statement, args)
            except psycopg.Error as error:
                assert error.sqlstate == state, str(error)
            else:
                raise AssertionError('Unexpectedly accepted ' + statement)

        owner, tenant, worker, stranger = [actor() for _ in range(4)]
        catalog = 'SELECT * FROM webos_contracts.list_projects(NULL)'
        reviews = 'SELECT * FROM webos_contracts.list_reviews(NULL,NULL)'
        open_catalog = 'SELECT * FROM webos_contracts.open_project(%s,%s)'
        shared_sources = 'SELECT * FROM webos_contracts.team_book_sources()'
        digest = sha256(room_pdf).hexdigest()
        team, item = uuid4(), uuid4()
        filename = 'Ordinary room.contractbook'

        if not sql("SELECT 1 FROM webos_files.released_app WHERE app='contracts'").fetchone():
            signin(owner)
            refused('42501', catalog)
            refused('42501', reviews)
            sql('RESET ROLE')
            # An app preview grant alone must still respect the canary book gate.
            sql("INSERT INTO webos_files.app_preview VALUES('contracts',%s)", (owner[0],))
            signin(owner)
            refused('42501', catalog)
            sql('RESET ROLE')
            sql('DELETE FROM webos_files.app_preview WHERE subject=%s', (owner[0],))
            sql("INSERT INTO webos_files.released_app VALUES ('contracts')")
        sql('INSERT INTO webos_teams.registered_access VALUES (true) ON CONFLICT DO NOTHING')

        def save(target, title, body, expected=None):
            return sql('SELECT * FROM webos_contracts.save_project(%s,%s,%s,%s)',
                       (target,title,expected,body)).fetchone()

        def book_with_pdf(payload):
            book=json.loads(opening)
            room=next(c for c in book['backup']['contracts'] if c['id']=='room')
            doc=next(d for d in room['documents'] if d['id']=='pdf')
            doc['size']=len(payload)
            book['files'][doc['path']]=b64encode(payload).decode()
            return json.dumps(book).encode()

        signin(owner)
        created = sql('SELECT * FROM webos_contracts.save_project(%s,%s,NULL,%s)',
                      (item, 'Ordinary leases', opening)).fetchone()
        assert created[:3] == (item, 'Ordinary leases', f'{item}.1')
        reopened = sql(open_catalog, (item, created[2])).fetchone()
        assert json.loads(reopened[5]) == json.loads(opening)

        named = sql('SELECT * FROM webos_files.accept_transfer(%s,NULL,%s,%s,NULL)',
                    ([filename], opening, sha256(opening).hexdigest())).fetchone()
        model, = sql('SELECT webos_contracts.open_book(%s,%s,%s)', ([filename], *named[:2])).fetchone()
        assert json.loads(model) == json.loads(opening)

        sql('SELECT webos_teams.create_business(%s,%s)', (team, 'Fictional rental team'))
        sql('SELECT webos_teams.set_worker(%s,%s,true)', (team, worker[0]))
        shared, = sql('SELECT webos_contracts.share_app_book(%s,%s,%s,%s,%s)',
                      (team, item, created[2], worker[0], 'edit' if retirement else 'read')).fetchone()
        offer = 'SELECT * FROM webos_contracts.offer_project_lease(%s,%s,%s,%s,%s,0,%s)'
        args = (item, created[2], 'room', 'pdf', tenant[0], digest)
        thread, edition = sql(offer, args).fetchone()
        assert sql(offer, args).fetchone() == (thread, edition)
        decide = 'SELECT webos_contracts.decide_lease(%s,%s,%s,%s,%s)'
        good = (thread, edition, created[2], digest, 'approve')
        sql(decide, good)

        signin(stranger)
        assert sql(reviews).fetchall() == []
        assert sql(shared_sources).fetchall() == []
        refused('WF404', open_catalog, (item, created[2]))
        refused('42501', decide, good)
        download = 'SELECT webos_contracts.review_pdf(%s,%s,%s)'
        refused('42501', download, (thread, edition, digest))

        signin(tenant)
        refused('WF409', decide, (thread, edition, created[2], '0' * 64, 'approve'))
        sql(decide, good)
        sql(decide, good)
        assert sql(download, (thread, edition, digest)).fetchone() == (room_pdf,)
        assert [(r['party'], r['actor'], r['intent']) for r in sql(reviews).fetchone()[9]] == [
            ('landlord', owner[0], 'approve'), ('tenant', tenant[0], 'approve'),
        ]

        signin(worker)
        assert sql(shared_sources).fetchall() == [(team, shared, 'Ordinary leases',
                                                   'edit' if retirement else 'read', True)]
        copy, = sql('SELECT webos_contracts.take_app_book(%s,%s,%s,%s)',
                    (team, shared, 'Accepted private copy', uuid4())).fetchone()
        assert sql(open_catalog, (copy, None)).fetchone()[5] == reopened[5]
        if retirement:
            if cleanup:
                suffix=uuid4().hex.encode()
                amendment=room_pdf+b'\n% Synthetic amendment '+suffix
                draft_pdf=room_pdf+b'\n% Unissued draft '+suffix
                amendment_digest,draft_digest=(sha256(p).hexdigest() for p in (amendment,draft_pdf))
                change=json.loads(opening)
                change['backup']['contracts'][0]['title']+=' — received inspection'
                proposal=save(copy,'Accepted private copy',json.dumps(change).encode(),f'{copy}.1')
                accepted_revision, = sql('SELECT webos_contracts.submit_app_book(%s,%s,%s,%s,%s)',
                                         (team,shared,copy,proposal[2],created[2])).fetchone()
                assert accepted_revision==f'{item}.2'
                signin(owner)
                amended=save(item,'Ordinary leases',book_with_pdf(amendment),accepted_revision)
                assert sql('SELECT * FROM webos_contracts.offer_project_lease(%s,%s,%s,%s,%s,1,%s)',
                           (item,amended[2],'room','pdf',tenant[0],amendment_digest)).fetchone()==(thread,2)
                second=(thread,2,amended[2],amendment_digest,'approve')
                sql(decide,second)
                signin(tenant)
                sql(decide,second)
                signin(owner)
                draft=save(item,'Ordinary leases',book_with_pdf(draft_pdf),amended[2])
                # A later explicitly shared edition remains readable to the team.
                change['backup']['contracts'][0]['title']+=' and recorded'
                latest=save(item,'Ordinary leases',json.dumps(change).encode(),draft[2])
                reopened=sql(open_catalog,(item,latest[2])).fetchone()
                private=save(uuid4(),'Private contract draft',book_with_pdf(draft_pdf))
                withdrawn=save(uuid4(),'Withdrawn share',book_with_pdf(draft_pdf))
                params=(team,withdrawn[0],withdrawn[2],worker[0])
                withdrawn_shared, = sql('SELECT webos_contracts.share_app_book(%s,%s,%s,%s,\'read\')',params).fetchone()
                assert sql('SELECT webos_contracts.share_app_book(%s,%s,%s,%s,\'none\')',params).fetchone()==(withdrawn_shared,)
                refused('42501','SELECT webos_contracts.purge_private_project(%s,%s)',(owner[0],private[0]))
            signin(owner)
            file_revision = f'{named[0]}.{named[1]}'
            named_shared, = sql('SELECT webos_contracts.share_book(%s,%s,%s,%s,%s)',
                                (team, [filename], file_revision, worker[0], 'read')).fetchone()
            if cleanup:
                # Emulate legacy opaque named Files while exercising the real
                # transfer/import route and the separate addressed review.
                sql('RESET ROLE')
                sql("DELETE FROM webos_files.project_extension WHERE extension='.contractbook'")
                signin(owner)
                old_name=['Private legacy draft.contractbook']
                old_body=book_with_pdf(draft_pdf)
                old=sql('SELECT * FROM webos_files.accept_transfer(%s,NULL,%s,%s,NULL)',
                        (old_name,old_body,sha256(old_body).hexdigest())).fetchone()
                legacy_name=['Earlier signed room.contractbook']
                legacy=sql('SELECT * FROM webos_files.accept_transfer(%s,NULL,%s,%s,NULL)',
                           (legacy_name,opening,sha256(opening).hexdigest())).fetchone()
                legacy_token=f'{legacy[0]}.{legacy[1]}'
                legacy_thread,legacy_edition=sql('SELECT * FROM webos_contracts.offer_lease(%s,%s,%s,%s,%s,0,%s)',
                          (legacy_name,legacy_token,'room','pdf',tenant[0],digest)).fetchone()
                legacy_approval=(legacy_thread,legacy_edition,legacy_token,digest,'approve')
                sql(decide,legacy_approval)
                signin(tenant)
                sql(decide,legacy_approval)
                sql('RESET ROLE')
                sql("INSERT INTO webos_files.project_extension VALUES('.contractbook','contracts/1-json-1')")
                assert sql('SELECT p.app,r.codec FROM webos_files.preview_item p JOIN webos_files.revision r USING(subject,id) '
                           'WHERE (p.subject,p.id)=(%s,%s)',(owner[0],old[0])).fetchone()==('contracts',None)
                expected={}
                for key in ((item,1),(item,2),(item,3),(item,5),named[:2],legacy[:2]):
                    expected[key], = sql('SELECT webos_files.revision_bytes(%s,%s,%s)',(owner[0],*key)).fetchone()
            else:
                private=save(uuid4(),'Private notes',opening)
            sql('RESET ROLE')
            def prepare_retirement(subject):
                charge=str(uuid4())
                sql('SELECT webos_credit.finish_signup(%s)',(subject,))
                sql("SELECT webos_ledger.reserve_charge(%s,%s,9801,'Synthetic prior service')",(charge,subject))
                sql("SELECT webos_ledger.finish_charge(%s,%s,'posted')",(charge,subject))
                due, = sql('UPDATE webos_credit.account_lifetime SET paid_through='
                           'floor(extract(epoch FROM clock_timestamp()))-60 WHERE subject=%s RETURNING paid_through',
                           (subject,)).fetchone()
                return (subject,due)

            def retire(person):
                sql('SET LOCAL ROLE webos_live_renewal')
                assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone() == (False, False)
                result, = sql('SELECT webos_credit.process_due(%s,%s)',person).fetchone()
                sql('RESET ROLE')
                return result

            def sweep(subject):
                sql('SET LOCAL ROLE webos_live_renewal')
                assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone() == (False,False)
                result, = sql('SELECT webos_credit.purge_retired_files(%s)',(subject,)).fetchone()
                sql('RESET ROLE')
                return result

            due=prepare_retirement(owner[0])
            with db.transaction(force_rollback=True):
                sql("DELETE FROM webos_files.released_app WHERE app='contracts'")
                sql("INSERT INTO webos_files.app_preview VALUES('contracts',%s)", (owner[0],))
                assert retire(due) == 'retiring'
                # A general app preview cannot restore a revoked Contracts book entitlement.
                assert sql('SELECT project FROM webos_teams.retired_project WHERE business=%s',
                           (team,)).fetchall() == [], 'Restricted Contracts books were archived'

            assert retire(due) == 'retiring' and retire(due) == 'skipped'
            assert set(sql('SELECT project FROM webos_teams.retired_project WHERE business=%s',
                           (team,)).fetchall()) == {(shared,), (named_shared,)}
            if cleanup:
                assert not sql('SELECT FROM webos_exchange.file_revision WHERE (owner_subject,item)=(%s,%s)',
                               (owner[0],withdrawn[0])).fetchone()
                result=sweep(owner[0])
                assert (result['removed'],result['preserved'],result['deferred'])==(3,3,0),result
                assert sweep(owner[0])['content']==0
                owner_editions=sql('SELECT item,ordinal FROM webos_contracts.book WHERE owner_subject=%s',
                                   (owner[0],)).fetchall()
                assert set(owner_editions)==expected.keys(),(owner_editions,draft)
                assert not sql('SELECT FROM webos_files.content WHERE digest=%s',(draft_digest,)).fetchone()
                assert not sql('SELECT FROM webos_files.app_project WHERE subject=%s',(owner[0],)).fetchone()
                for key,raw in expected.items():
                    assert sql('SELECT webos_files.revision_bytes(%s,%s,%s)',(owner[0],*key)).fetchone()==(raw,)
                assert sql('SELECT count(*) FROM webos_contracts.contribution c JOIN webos_contracts.book b '
                           'ON c.base_book=b.book WHERE b.owner_subject=%s',(owner[0],)).fetchone()==(1,)
            else:
                sql('DELETE FROM webos_files.app_project WHERE (subject,id) IN ((%s,%s),(%s,%s))',
                    (owner[0], item, owner[0], private[0]))
                sql('DELETE FROM webos_files.location WHERE (subject,id)=(%s,%s)', (owner[0], named[0]))
            assert sql('SELECT count(*) FROM webos_contracts.current_shared WHERE business=%s', (team,)).fetchone() == (2,)
            signin(owner, ready=False)
            refused('42501', open_catalog, (private[0], private[2]))
            signin(tenant)
            assert sql(download, (thread, edition, digest)).fetchone() == (room_pdf,)
            receipts={(row[0],row[1]):row for row in sql(reviews)}
            for row in receipts.values():
                assert [(r['party'],r['actor'],r['intent']) for r in row[9]]==[
                    ('landlord',owner[0],'approve'),('tenant',tenant[0],'approve')]
            if cleanup:
                assert set(receipts)=={(thread,1),(thread,2),(legacy_thread,1)}
                assert sql(download,(thread,2,amendment_digest)).fetchone()==(amendment,)
                assert sql(download,(legacy_thread,1,digest)).fetchone()==(room_pdf,)
                refused('42501',download,(thread,2,digest))
            assert sql(shared_sources).fetchall() == []
            signin(stranger)
            refused('42501', download, (thread, edition, digest))
            if cleanup:
                refused('42501',download,(legacy_thread,1,digest))
            refused('42501', 'SELECT webos_contracts.take_app_book(%s,%s,%s,%s)',
                    (team, shared, 'Guessed archive', uuid4()))
            signin(worker)
            assert set(sql(shared_sources).fetchall()) == {
                (team, shared, 'Ordinary leases', 'read', True),
                (team, named_shared, filename, 'read', False),
            }
            accepted, = sql('SELECT webos_contracts.take_app_book(%s,%s,%s,%s)',
                            (team, shared, 'Archived catalog copy', uuid4())).fetchone()
            assert sql(open_catalog, (accepted, None)).fetchone()[3:] == reopened[3:]
            named_copy, = sql('SELECT webos_contracts.take_book(%s,%s,%s,%s)',
                              (team, named_shared, 'Archived named.contractbook', uuid4())).fetchone()
            assert sql('SELECT webos_contracts.open_book(%s,%s,1)',
                       (['Archived named.contractbook'], named_copy)).fetchone() == (model,)
            refused('42501', 'SELECT webos_contracts.submit_app_book(%s,%s,%s,%s,%s)',
                    (team, shared, copy, f'{copy}.1', created[2]))
            sql('RESET ROLE')
            sql('DELETE FROM webos_teams.member WHERE (business,subject)=(%s,%s)', (team, worker[0]))
            signin(worker)
            assert sql(shared_sources).fetchall() == []
            assert sql(open_catalog, (accepted, None)).fetchone()[3:] == reopened[3:]
            refused('42501', 'SELECT webos_contracts.take_app_book(%s,%s,%s,%s)',
                    (team, shared, 'Revoked archive', uuid4()))
            if cleanup:
                worker_draft=room_pdf+b'\n% Unsubmitted worker draft '+suffix
                save(copy,'Accepted private copy',book_with_pdf(worker_draft),proposal[2])
            sql('RESET ROLE')
            if cleanup:
                proposed, = sql('SELECT webos_files.revision_bytes(%s,%s,2)',(worker[0],copy)).fetchone()
                worker_due=prepare_retirement(worker[0])
                assert retire(worker_due)=='retiring'
                worker_result=sweep(worker[0])
                assert (worker_result['removed'],worker_result['preserved'],worker_result['deferred'])==(2,1,0),worker_result
                assert sql('SELECT webos_files.revision_bytes(%s,%s,2)',(worker[0],copy)).fetchone()==(proposed,)
                assert sql('SELECT ordinal FROM webos_files.revision WHERE subject=%s',(worker[0],)).fetchall()==[(2,)]
                assert not sql('SELECT FROM webos_contracts.working_copy WHERE worker=%s',(worker[0],)).fetchone()
                assert not sql('SELECT FROM webos_files.content WHERE digest=%s',
                               (sha256(worker_draft).hexdigest(),)).fetchone()
            sql('SET CONSTRAINTS ALL IMMEDIATE')
            db.rollback()
            print('Contracts retirement: both exact working copies, denied pre-existing restriction and edits, counterparty PDF, outsider denial and revoked grants passed')
            return {'sweep':result,'workerSweep':worker_result,'protectedEditions':len(expected),'signedReviewEditions':len(receipts),
                    'withdrawnGrantPruned':True,'contributionReceipts':1} if cleanup else None

        signin(owner)
        sql('SELECT webos_teams.set_worker(%s,%s,false)', (team, worker[0]))
        signin(worker)
        assert sql(shared_sources).fetchall() == []
        assert sql(open_catalog, (copy, None)).fetchone()[5] == reopened[5]

        sql('RESET ROLE')
        sql("DELETE FROM webos_files.released_app WHERE app='contracts'")
        signin(owner)
        refused('42501', catalog)
        refused('42501', reviews)
        sql('RESET ROLE')
        assert sql('SELECT count(*) FROM webos_contracts.decision WHERE owner_subject=%s',
                   (owner[0],)).fetchone() == (2,)
        db.rollback()
    print('Contracts registered release: catalog, named Files, two addressed signatures, exact PDF, granted copy, isolation, withdrawal and rollback passed')
