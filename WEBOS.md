# Contracts on WebOS

The silo imports src/contracts from HeyPuter/everything at 4942b165249ac1bec4109063cee242824877309e with the MIT license, dependency lock, and packaged notices. Run npm ci, npm test -- --maxWorkers=2 --testTimeout=30000 and npm run build.

A .contractbook holds the versioned contract-manager backup, including locations, trash, obligations, renewal terms, contacts and the bytes of referenced documents. The editor validates identifiers, location and contact links, attachment paths, term dates, renewal decisions and obligation schedules before opening a replacement. webos/index.mjs uses the WebOS mount contract, mountFramedJsonProject installs private Web Storage, and projectAttachments restores document bytes. Files handles workspace identity, guest lifetime and accepted revisions. PDF preview uses packaged local resources. Download calendar files and track obligations manually. Legal Case Management overlaps document handling.

## Physical phone replay

1. Open Office → Contracts and add Los Angeles and Tokyo under Reports. Add an agreement in each location using USD and JPY. Give each an end date and open the Los Angeles agreement to upload a test PDF and add a monthly obligation.
2. Complete one occurrence and record a renewal decision. Download the regional CSV in Reports. Save as Review.contractbook. Reopen from My files after a fresh sign-in and verify the renewal decision, next obligation date and PDF. Update the title and save.
3. Try saving a pending edit over a separate occupied file. Verify the pending edit and existing file before saving the original and reopening.
4. Under Anon add another agreement and reopen the temporary file in the same tab. Confirm the signed-in and previous guest files are absent from a new guest session.

## Addressed lease PDF reviews

On a WebOS server with PostgreSQL Files and lease reviews enabled, designated accounts can open **Lease reviews**. Copy the tenant's immutable account ID from their review window. In the landlord's Contracts book, attach the PDF to an agreement of type Lease, save the book, and choose **Prepare lease from saved book**. Select the document, verify the recipient and preview the pages before sending. The tenant can open Contracts with a blank project to see the addressed review. Both parties can open the exact PDF and separately approve or decline it. Each can save the same approved package, containing the PDF bytes and the recorded decisions, to My files. A changed saved book can supply an amended edition. Each edition retains its own decisions. A review accepts a saved book up to 32 MiB and an individual PDF up to 16 MiB.

The Contracts repository owns the gateway commands, migrations, viewer and tests for these decisions. Apply the two migrations in `server/migrations` after PostgreSQL identity, Files and gateway admission. The second migration requires the scoped `files_role`. The operator designates each participating immutable subject in `webos_contracts.review_access`. Enable `WEBOS_CONTRACT_REVIEWS=1` on the packaged gateway. The existing signed request and WebOS account session establish the actor.

| Relation | Keys and dependencies |
| --- | --- |
| Review access | An immutable subject identifies one grant to use this feature. |
| Source title and source document | Owner, file identity, accepted ordinal and contract ID determine the agreement title. Adding the attachment ID identifies one exact PDF digest. An offer never shares the rest of the book. The accepted ordinal references the Files revision and the digest references immutable bytes. |
| Agreement and offer | Owner, source file, contract and recipient identify one review thread. Its UUID is an alternate key. Within a thread, the edition identifies one issued document and its timestamp. Retrying delivery of that source revision and attachment returns the same edition. |
| Decision | Thread, edition and party determine one final intent and server timestamp. The party's immutable subject follows from the thread. Decisions vary independently between editions and between the two parties. A private contact record or typed name confers no signing authority. |

These reviews currently support one landlord and one addressed tenant per thread. Each approved package records the signed-in decisions and preserves the original PDF bytes. Team project membership, additional parties and structured property terms require their respective domain workflows.

## Editable contract books in PostgreSQL

Migrations 003 and 004 add relational storage for designated accounts on WebOS PostgreSQL Files. Apply them after the two lease review migrations and the Files accepted-revision migration. The operator enrolls an immutable owner with `webos_contracts.enable_books(subject)`. Enrollment imports that owner's current `.contractbook` files under the Files write lock. Earlier accepted file bytes keep their original revision identities. Each subsequent accepted save creates an immutable relational snapshot in the same transaction. A renamed snapshot follows its Files ID. Save As starts an independent history, even when the two books contain the same project ID.

| Fact | Candidate keys and dependencies |
| --- | --- |
| Book | Owner, Files item and accepted ordinal identify one snapshot. The internal book number is an alternate key. The client project ID can repeat across independent copies. A snapshot determines its own settings and header. |
| Contact, location, agreement | Each has an ID scoped to the book and a unique position in its own list. A location determines its time zone. Agreements reference the contact and location within the same book. The location supplies the zone when the agreement is reconstructed. An agreement determines its amount, currency, billing period and term dates. A rate belongs to one source currency in one snapshot. |
| Tags, documents, obligations | These three lists vary independently for an agreement. Each has its own relation. Tag positions preserve repeated labels. Documents and obligations also have agreement-scoped IDs. Each attachment path is unique within the snapshot and references exact content by digest. File length is derived from those bytes. |
| Renewal and term history | An agreement has one current renewal decision. A historical term is identified by its end date within that agreement. An amendment to the book creates a new snapshot. Addressed PDF decisions keep their separate signer and edition history. |
| Obligation schedule and completions | An obligation identifies one optional recurrence rule. Its ordered completions have keys consisting of the obligation and occurrence position. They vary independently of the agreement's attachments, tags and other obligations. |

Relations retain optional scalar metadata. Each stored scalar field belongs to the row identified by its key. The importer rejects unrecognized nested data. It checks the complete reconstructed value against the submitted project before acknowledging the revision. The Files reader supplies original JSON spelling, including numeric spelling and field order, and checks the resulting byte count and SHA-256 against the accepted revision. An identical PDF referenced by two documents shares content while retaining both document IDs. The runtime can call the scoped reader and existing Files operations. Operator enrollment and raw tables are restricted.

The SQL integration test in `server/tests/contract_books.py` runs against a disposable migrated database using the actual Files role. It exercises ordered collections, JPY and USD values, location references, month-end recurrences, malformed imports, stale revisions, draft recovery, rename, move, account isolation and revoked access.
