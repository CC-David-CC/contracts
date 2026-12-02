"""Exercise registered Contracts with no preview, book, review or team enrollments."""

from hashlib import sha256
import json
from secrets import token_urlsafe
from time import time
from uuid import uuid4

import psycopg


def verify(database, opening, room_pdf):
    assert database.startswith('webos_qa_')
    with psycopg.connect(dbname=database) as db:
        sql = db.execute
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

        def signin(person):
            sql('RESET ROLE')
            sql('SET LOCAL ROLE webos_live_files')
            assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone() == (False, False)
            keys = ('subject', 'session', 'key_x', 'key_y', 'tree_epoch', 'admission_epoch')
            for key, value in zip(keys, (*person, *epochs), strict=True):
                sql('SELECT set_config(%s,%s,true)', ('webos_files.' + key, value))
            if sql('SELECT webos_files.open_home()').fetchone() == ('pending',):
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
        sql('INSERT INTO webos_teams.registered_access VALUES (true)')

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
                      (team, item, created[2], worker[0], 'read')).fetchone()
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
        assert sql(shared_sources).fetchall() == [(team, shared, 'Ordinary leases', 'read', True)]
        copy, = sql('SELECT webos_contracts.take_app_book(%s,%s,%s,%s)',
                    (team, shared, 'Accepted private copy', uuid4())).fetchone()
        assert sql(open_catalog, (copy, None)).fetchone()[5] == reopened[5]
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
