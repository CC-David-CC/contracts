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
    if not isinstance(value, str) or str(uuid.UUID(value)) != value:
        raise Denied('Invalid agreement identifier')
    return value


def _digest(value):
    if not isinstance(value, str) or not re.fullmatch(r'[a-f0-9]{64}', value):
        raise Denied('Invalid PDF digest')
    return value


def dispatch(store, principal, request):
    operation = request.get('operation')
    fields = {
        'lease-offer': ('path', 'revision', 'contract', 'document', 'recipient', 'priorEdition', 'pdfSHA256'),
        'lease-decide': ('agreement', 'edition', 'revision', 'pdfSHA256', 'intent'),
        'lease-list': ('after', 'afterEdition'),
        'lease-pdf': ('agreement', 'edition', 'pdfSHA256'),
    }
    if operation not in fields:
        raise Denied('Unknown lease review command')
    exact(request, ['resource', 'operation', *fields[operation]])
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
        if operation == 'lease-offer':
            recipient = request['recipient']
            if not isinstance(recipient, str) or not recipient.startswith('user:'):
                raise Denied('An immutable recipient account is required')
            _uuid(recipient[5:])
            key, edition = db.execute('SELECT * FROM webos_contracts.offer_lease(%s,%s,%s,%s,%s,%s,%s)',
                (list(parts(request['path'])), request['revision'], _identifier(request['contract']), _identifier(request['document']),
                 recipient, integer(request['priorEdition'], 0, 2147483646), digest)).fetchone()
            return {'agreement': str(key), 'edition': edition}
        key = _uuid(request['agreement'])
        edition = integer(request['edition'], 1, 2147483647)
        if operation == 'lease-decide':
            db.execute('SELECT webos_contracts.decide_lease(%s,%s,%s,%s,%s)',
                       (key, edition, request['revision'], digest, request['intent']))
            return {'agreement': key, 'edition': edition, 'intent': request['intent']}
        payload, = db.execute('SELECT webos_contracts.review_pdf(%s,%s,%s)', (key, edition, digest)).fetchone()
        return {'data': base64.b64encode(payload).decode('ascii'), 'pdfSHA256': digest}
