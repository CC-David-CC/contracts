"""Addressed lease PDF reviews over the existing signed WebOS gateway."""
import base64
import re
import uuid
from datetime import timezone

from webos_storage.policy import Denied, exact, integer, parts


def read_native_project(db, names, item, ordinal):
    """Read this authenticated owner's exact Contracts revision through Files."""
    return db.execute('SELECT webos_contracts.open_book(%s,%s,%s)', (names, item, ordinal)).fetchone()[0]


def _identifier(value):
    if not isinstance(value, str) or not re.fullmatch(r'[A-Za-z0-9_-]{1,64}', value):
        raise Denied('Invalid Contracts identifier')
    return value


def _uuid(value):
    try:
        if isinstance(value, str) and str(uuid.UUID(value)) == value:
            return value
    except ValueError:
        pass
    raise Denied('Invalid Contracts identifier')


def _digest(value):
    if not isinstance(value, str) or not re.fullmatch(r'[a-f0-9]{64}', value):
        raise Denied('Invalid PDF digest')
    return value


def _project_revision(value, project):
    if not isinstance(value,str) or not re.fullmatch(re.escape(project)+r'\.[1-9][0-9]{0,18}',value):
        raise Denied('Expected this project’s accepted revision')
    return value


def lease_offer(store, principal, operation, request):
    if operation == 'project-lease-offer':
        source = _uuid(request['project'])
        revision = _project_revision(request['revision'],source)
        statement = 'SELECT * FROM webos_contracts.offer_project_lease(%s,%s,%s,%s,%s,%s,%s)'
    else:
        source = list(parts(request['path']))
        revision = request['revision']
        statement = 'SELECT * FROM webos_contracts.offer_lease(%s,%s,%s,%s,%s,%s,%s)'
    recipient = request['recipient']
    if not isinstance(recipient, str) or not recipient.startswith('user:'):
        raise Denied('An immutable recipient account is required')
    _uuid(recipient[5:])
    arguments = (source,revision,_identifier(request['contract']),_identifier(request['document']),
                 recipient,integer(request['priorEdition'],0,2147483646),_digest(request['pdfSHA256']))
    with store.mutation(principal) as db:
        key, edition = db.execute(statement,arguments).fetchone()
    return {'agreement': str(key), 'edition': edition}


def dispatch(store, principal, request):
    operation = request.get('operation')
    if isinstance(operation,str) and operation in PROJECT_FIELDS:
        return project_request(store, principal, request)
    if isinstance(operation,str) and operation in TEAM_FIELDS:
        return team_request(store, principal, request)
    fields = {
        'lease-offer': ('path', 'revision', 'contract', 'document', 'recipient', 'priorEdition', 'pdfSHA256'),
        'project-lease-offer': ('project', 'revision', 'contract', 'document', 'recipient', 'priorEdition', 'pdfSHA256'),
        'lease-decide': ('agreement', 'edition', 'revision', 'pdfSHA256', 'intent'),
        'lease-list': ('after', 'afterEdition'),
        'lease-pdf': ('agreement', 'edition', 'pdfSHA256'),
    }
    if not isinstance(operation,str) or operation not in fields:
        raise Denied('Unknown lease review command')
    exact(request, ['resource', 'operation', *fields[operation]])
    if operation in ('lease-offer','project-lease-offer'):
        return lease_offer(store,principal,operation,request)
    # The existing gateway authenticated the signed request. The database locks and verifies its session again.
    with store.tree(principal) as db:
        if operation == 'lease-list':
            after = request['after']
            ordinal = integer(request['afterEdition'], 0, 2147483647)
            if (after is None) != (ordinal == 0):
                raise Denied('Invalid lease list position')
            rows = db.execute('SELECT * FROM webos_contracts.list_reviews(%s,%s)',
                              (None if after is None else _uuid(after), ordinal)).fetchall()
            return {'reviews': [{'agreement': str(key), 'edition': edition, 'landlord': owner, 'tenant': recipient,
                    'title': title, 'pdfSHA256': digest, 'revision': revision, 'issuedAt': issued.astimezone(timezone.utc).isoformat(),
                    'current': current, 'decisions': decisions, 'contract': contract}
                    for key, edition, owner, recipient, title, digest, revision, issued, current, decisions, contract in rows]}
        digest = _digest(request['pdfSHA256'])
        key = _uuid(request['agreement'])
        edition = integer(request['edition'], 1, 2147483647)
        if operation == 'lease-decide':
            db.execute('SELECT webos_contracts.decide_lease(%s,%s,%s,%s,%s)',
                       (key, edition, request['revision'], digest, request['intent']))
            return {'agreement': key, 'edition': edition, 'intent': request['intent']}
        payload, = db.execute('SELECT webos_contracts.review_pdf(%s,%s,%s)', (key, edition, digest)).fetchone()
        return {'data': base64.b64encode(payload).decode('ascii'), 'pdfSHA256': digest}

PROJECT_FIELDS = {
    'project-list': ('after',),
    'project-open': ('project','expectedRevision'),
    'project-save': ('project','title','expectedRevision','data'),
}


def _project_receipt(row):
    project, title, revision, digest, size = row[:5]
    return {'id':str(project), 'title':title, 'acceptedRevision':revision, 'sha256':digest, 'bytes':size}


def project_request(store, principal, request):
    op = request['operation']
    exact(request, ['resource','operation',*PROJECT_FIELDS[op]])
    if op == 'project-list':
        after = request['after']
        with store.tree(principal) as db:
            rows = db.execute('SELECT * FROM webos_contracts.list_projects(%s)',
                              (None if after is None else _uuid(after),)).fetchall()
        return {'projects':[_project_receipt(row) for row in rows[:64]],
                'next':str(rows[63][0]) if len(rows)>64 else None}
    project = _uuid(request['project'])
    expected = request['expectedRevision']
    if expected is not None:
        _project_revision(expected,project)
    if op == 'project-open':
        with store.tree(principal) as db:
            row = db.execute('SELECT * FROM webos_contracts.open_project(%s,%s)', (project,expected)).fetchone()
        return {**_project_receipt(row),'data':base64.b64encode(row[5]).decode('ascii')}
    title, encoded = request['title'], request['data']
    if not isinstance(title,str) or not 1<=len(title)<=120 or title!=title.strip():
        raise Denied('Expected a project title')
    if not isinstance(encoded,str) or not 0<len(encoded)<=4*((128*1024*1024+2)//3):
        raise Denied('Expected a bounded Contracts backup')
    try:
        payload = base64.b64decode(encoded,validate=True)
    except ValueError:
        raise Denied('Invalid Contracts backup encoding') from None
    with store.mutation(principal) as db:
        row = db.execute('SELECT * FROM webos_contracts.save_project(%s,%s,%s,%s)',
                         (project,title,expected,payload)).fetchone()
    return _project_receipt(row)


TEAM_FIELDS = {
    'team-list': (), 'team-create': ('business','name'), 'team-member': ('business','worker','active'),
    'team-grants': ('business','path'), 'team-share': ('business','path','revision','worker','permission'),
    'team-take': ('business','project','name','requestId'), 'team-copy': ('path',),
    'team-submit': ('business','project','path','revision','baseRevision'),
    'team-app-grants': ('business','book'), 'team-app-share': ('business','book','revision','worker','permission'),
    'team-app-take': ('business','project','title','requestId'), 'team-app-copy': ('book',),
    'team-app-submit': ('business','project','book','revision','baseRevision'),
}


def team_request(store, principal, request):
    op = request['operation']
    exact(request, ['resource','operation',*TEAM_FIELDS[op]])
    team = _uuid(request['business']) if 'business' in request else None
    project = _uuid(request['project']) if 'project' in request else None
    path = list(parts(request['path'])) if 'path' in request else None
    book = _uuid(request['book']) if 'book' in request else None
    source = book if book else path
    if book and 'revision' in request:
        _project_revision(request['revision'],book)
    if 'worker' in request:
        worker = request['worker']
        if not isinstance(worker,str) or not worker.startswith('user:'):
            raise Denied('Expected an immutable WebOS account ID')
        _uuid(worker[5:])
    reads = ('team-list','team-grants','team-copy','team-app-grants','team-app-copy')
    connect = store.tree if op in reads else store.mutation
    with connect(principal) as db:
        if op in ('team-list','team-create','team-member'):
            projects = db.execute('SELECT * FROM webos_contracts.team_book_sources()').fetchall()
            if op == 'team-create':
                name = request['name']
                if not isinstance(name,str) or name != name.strip() or not 1 <= len(name) <= 120:
                    raise Denied('Expected a business name')
                db.execute('SELECT webos_teams.create_business(%s,%s)',(team,name))
                return {'business':team}
            if op == 'team-member':
                if type(request['active']) is not bool:
                    raise Denied('Expected a membership state')
                db.execute('SELECT webos_teams.set_worker(%s,%s,%s)',(team,worker,request['active']))
                return {'active':request['active']}
            businesses = db.execute('SELECT * FROM webos_teams.my_businesses()').fetchall()
            return {'businesses':[{'id':str(k),'name':n,'role':r} for k,n,r in businesses],
                    'projects':[{'business':str(t),'project':str(p),'name':n,'permission':a,
                                 **({'catalog':True} if catalog else {})} for t,p,n,a,catalog in projects]}
        if op in ('team-grants','team-app-grants'):
            statement = ('SELECT * FROM webos_contracts.app_book_grants(%s,%s)' if book
                         else 'SELECT * FROM webos_contracts.team_grants(%s,%s)')
            rows = db.execute(statement,(team,source)).fetchall()
            return {'grants':[{'worker':w,'permission':p} for w,p in rows]}
        if op in ('team-share','team-app-share'):
            statement = ('SELECT webos_contracts.share_app_book(%s,%s,%s,%s,%s)' if book
                         else 'SELECT webos_contracts.share_book(%s,%s,%s,%s,%s)')
            value, = db.execute(statement,(team,source,request['revision'],worker,request['permission'])).fetchone()
            return {'project':str(value) if value else None}
        if op in ('team-take','team-app-take'):
            key = _uuid(request['requestId'])
            catalog = op == 'team-app-take'
            name = request['title' if catalog else 'name']
            if not isinstance(name,str):
                raise Denied('Expected a working copy name')
            statement = ('SELECT webos_contracts.take_app_book(%s,%s,%s,%s)' if catalog
                         else 'SELECT webos_contracts.take_book(%s,%s,%s,%s)')
            item, = db.execute(statement,(team,project,name,key)).fetchone()
            return {'item':str(item)}
        if op in ('team-copy','team-app-copy'):
            statement = ('SELECT * FROM webos_contracts.app_copy_state(%s)' if book
                         else 'SELECT * FROM webos_contracts.copy_state(%s)')
            row = db.execute(statement,(source,)).fetchone()
            return {'copy':{'business':str(row[0]),'project':str(row[1]),'baseRevision':row[2],
                            'permission':row[3],'name':row[4]} if row else None}
        statement = ('SELECT webos_contracts.submit_app_book(%s,%s,%s,%s,%s)' if book
                     else 'SELECT webos_contracts.submit_book(%s,%s,%s,%s,%s)')
        accepted, = db.execute(statement,
            (team,project,source,request['revision'],request['baseRevision'])).fetchone()
        return {'acceptedRevision':accepted}
