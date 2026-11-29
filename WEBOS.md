# Contracts on WebOS

The silo imports src/contracts from HeyPuter/everything at 4942b165249ac1bec4109063cee242824877309e with the MIT license, dependency lock, and packaged notices. Run npm ci, npm test -- --maxWorkers=2 --testTimeout=30000 and npm run build.

A .contractbook holds the versioned contract-manager backup, including locations, trash, obligations, renewal terms, contacts and the bytes of referenced documents. The editor validates identifiers, location and contact links, attachment paths, term dates, renewal decisions and obligation schedules before opening a replacement. webos/index.mjs uses the WebOS mount contract, mountFramedJsonProject installs private Web Storage, and projectAttachments restores document bytes. Files handles workspace identity, guest lifetime and accepted revisions. PDF preview uses packaged local resources. Download calendar files and track obligations manually. Legal Case Management overlaps document handling.

## Physical phone replay

1. Open Office → Contracts and add Los Angeles and Tokyo under Reports. Add an agreement in each location using USD and JPY. Give each an end date and open the Los Angeles agreement to upload a test PDF and add a monthly obligation.
2. Complete one occurrence and record a renewal decision. Download the regional CSV in Reports. Save as Review.contractbook. Reopen from My files after a fresh sign-in and verify the renewal decision, next obligation date and PDF. Update the title and save.
3. Try saving a pending edit over a separate occupied file. Verify the pending edit and existing file before saving the original and reopening.
4. Under Anon add another agreement and reopen the temporary file in the same tab. Confirm the signed-in and previous guest files are absent from a new guest session.
