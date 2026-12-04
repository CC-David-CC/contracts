# Contracts for WebOS

Keep agreements, attachments, contacts, obligations, and renewal dates together. Launch **Management → Client Services → Contracts**, add an agreement, attach a document, and enter its renewal date. PDFs can be previewed in the browser. Download deadlines as an `.ics` file for your calendar.

Set up named locations and IANA time zones under **Reports**, then choose a location when adding or editing an agreement. Each agreement keeps its own currency. Reports show recurring values by currency, local dates, and overdue obligations. Download a CSV for all locations or the selected location.

Save an editable `.contractbook` project in **My files** and reopen it from Files. Signed-in projects belong to the WebOS workspace. Anon projects are temporary within the guest session.

With Node 24.22.3, run `npm ci`, `npm test -- --maxWorkers=2`, and `npm run build`. Build output is under `dist/`. The JavaScript editor uses locally packaged PDF.js assets and mounts in the WebOS Desktop document host. [Integration and review notes](WEBOS.md)

[Original HeyPuter source revision](https://github.com/HeyPuter/everything/tree/4942b165249ac1bec4109063cee242824877309e/src/contracts) · [MIT license](LICENSE) · [Third-party notices](public/legal)
