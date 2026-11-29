# Contracts on WebOS

The silo imports src/contracts from HeyPuter/everything at 4942b165249ac1bec4109063cee242824877309e with the MIT license, dependency lock, and packaged notices. Run npm ci, npm test -- --maxWorkers=2 --testTimeout=30000 and npm run build.

A .contractbook holds the native versioned contract-manager backup, including trash, obligations, renewal terms, contacts and the bytes of referenced documents. The editor validates identifiers, attachment locations, end dates and contact references before opening a replacement. webos/index.mjs uses the WebOS mount contract. mountFramedJsonProject installs private Web Storage before the native editor runs and projectAttachments restores document bytes. Files handles workspace identity, guest lifetime and accepted revisions. Online OCR, AI interpretation, shared calendar feeds and signature collection are separate candidates. Local calendar downloads and manual obligation tracking remain available. Legal Case Management overlaps document handling.

## Physical phone replay

1. Open Office → Contracts and add an agreement. Enter a title, turn on auto-renewal and set an end date. Open the agreement and upload a test document.
2. Save as Review.contractbook. Reopen from My files after a fresh sign-in and verify the end date, renewal setting and attachment. Update the title and save.
3. Try saving a pending edit over a separate occupied file. Verify the pending edit and existing file before saving the original and reopening.
4. Under Anon add another agreement and reopen the temporary file in the same tab. Confirm the signed-in and previous guest files are absent from a new guest session.
