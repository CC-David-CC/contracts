import { el, clear, append, preservingFocus } from '../ui/dom.js';
import { icon } from '../ui/icons.js';
import {
  store, typeInfo, BILLING_PERIODS, liveDocuments, TRASH_DAYS, TERM_ENDING_LABELS, endedOn,
} from '../lib/store.js';
import { renewalInfo, formatDate, relativeDays, todayISO, needsAttention } from '../lib/dates.js';
import { openDecisionSheet, decisionSummary } from '../ui/decision.js';
import { hasCalendarEvents } from '../lib/ical.js';
import { isPdfDoc, isImageDoc } from '../lib/doctext.js';
import { openDocumentPreview } from '../ui/doc-preview.js';
import { singleContractCalendar, calendarFilename, appBaseUrl } from '../lib/calendar.js';
import { formatMoney, formatBytes, downloadBlob, DOT, joinDot } from '../lib/util.js';
import { confirmDialog } from '../ui/modal.js';
import { toast } from '../ui/toast.js';
import {
  phaseBadge, renewalLine, typeGlyph, avatar, emptyState, obligationRow,
} from '../ui/bits.js';
import { openContractForm } from '../ui/contract-form.js';
import { openObligationForm } from '../ui/obligation-form.js';

export function contractDetailView({ param }) {
  const root = el('div.view');
  const body = el('div');

  // The whole body re-renders on store changes; give keyboard focus back to
  // the same control (e.g. the obligation checkbox just toggled), or to the
  // one that replaced it when the action removed it from the list.
  function render() {
    preservingFocus(body, draw, { fallback: '.ob-check' });
  }

  function draw() {
    clear(body);
    const contract = store.contractById(param);
    if (!contract) {
      body.append(emptyState({
        icon: 'file-text',
        title: 'Contract not found',
        sub: 'It may have been deleted.',
        action: el('a.btn.btn-primary', { href: '#/contracts' }, 'Back to contracts'),
      }));
      return;
    }
    const info = renewalInfo(contract);
    const contact = store.contactById(contract.contactId);

    /* Header */
    body.append(el('div.detail-head', {},
      typeGlyph(contract, 24),
      el('div.grow.min0', {},
        el('h1.detail-title', {}, contract.title),
        // The type and the tags are one run of text rather than two boxes
        // beside each other: as separate items they wrapped whole, and a
        // phone-width header ended its first line on the separator between
        // them with the tags stranded on the next.
        el('div.detail-meta', {},
          phaseBadge(contract, info),
          el('span', {}, joinDot([typeInfo(contract.type).label, contract.tags.join(', ')]))
        )
      ),
      el('div.row', {},
        // Only offered when there is something dated to put in a calendar.
        hasCalendarEvents(contract, { baseUrl: appBaseUrl() }) && el('button.icon-btn', {
          html: icon('calendar', 18, 2),
          'aria-label': 'Add these deadlines to a calendar',
          title: 'Download calendar file (.ics)',
          onclick: () => {
            const { text, count } = singleContractCalendar(contract);
            downloadBlob(new Blob([text], { type: 'text/calendar;charset=utf-8' }),
              calendarFilename(contract.title));
            toast(`${count} deadline${count === 1 ? '' : 's'} exported`, { icon: 'calendar' });
          },
        }),
        el('button.btn.btn-ghost', {
          html: icon('pencil', 15, 2),
          onclick: () => openContractForm({ contract }),
        }, ' Edit'),
        el('button.icon-btn.danger', {
          html: icon('trash', 18, 2), 'aria-label': 'Delete contract',
          title: 'Delete contract',
          onclick: async () => {
            const docCount = liveDocuments(contract).length;
            const ok = await confirmDialog({
              title: 'Delete this contract?',
              message: docCount
                ? `"${contract.title}" and its ${docCount} attached document${docCount === 1 ? '' : 's'} move to the trash. You can restore them there for ${TRASH_DAYS} days.`
                : `"${contract.title}" moves to the trash. You can restore it there for ${TRASH_DAYS} days.`,
              confirmLabel: 'Delete',
            });
            if (!ok) return;
            try {
              await store.deleteContract(contract.id);
              location.hash = '#/contracts';
              toast('Contract deleted', {
                icon: 'trash',
                action: {
                  label: 'Undo',
                  onClick: () => {
                    store.restoreContract(contract.id)
                      .then(() => { location.hash = `#/contracts/${contract.id}`; })
                      .catch(() => toast('Could not restore. Check your connection', { icon: 'wifiOff' }));
                  },
                },
              });
            } catch (err) {
              console.error(err);
              toast('Could not delete. Check your connection', { icon: 'wifiOff' });
            }
          },
        })
      )
    ));

    /* Renewal callout, with the decision that answers it */
    if (info.date && contract.status === 'active') {
      const attention = needsAttention(contract, info);
      const tone = attention ? 'danger'
        : info.handled ? 'ok'
          : info.phase === 'soon' ? 'warn' : 'ok';
      const decidable = attention || info.phase === 'soon' || info.handled;
      body.append(el(`div.callout.callout-${tone}`, {},
        el('span', {
          html: icon(info.handled ? 'done'
            : info.phase === 'expired' ? 'warning'
              : contract.autoRenew ? 'renew' : 'calendar', 18, 2),
        }),
        el('div.grow.min0', {},
          el('strong', {}, info.handled ? decisionSummary(info) : renewalLine(contract, info)),
          info.handled && info.decision.note
            ? el('div.callout-sub', {}, info.decision.note)
            : null,
          !info.handled && info.noticeDate && info.phase !== 'expired' && el('div.callout-sub', {},
            info.noticeDaysLeft >= 0
              ? `Cancellation notice must be given by ${formatDate(info.noticeDate)} (${relativeDays(info.noticeDaysLeft)}).`
              : `The notice deadline passed ${formatDate(info.noticeDate)}; the term ${contract.autoRenew ? 'will renew' : 'ends'} as scheduled.`),
          !info.handled && info.phase === 'expired' && el('div.callout-sub', {},
            'Record what happened, or update the end date.'),
          decidable && el('div.row.wrap', { style: { marginTop: '10px' } },
            el('button.btn.btn-compact', {
              className: `btn btn-compact ${info.handled ? 'btn-ghost' : 'btn-primary'}`,
              onclick: () => openDecisionSheet(contract, info),
            }, info.handled ? 'Change decision' : 'Record a decision')
          )
        )
      ));
    }

    /* Facts */
    // An auto-renewing contract keeps the end date of its *first* term — that
    // is the anchor every later term is measured from. Printing it plainly as
    // "End date" put a date a year in the past next to a callout saying the
    // contract renews next year, and read as an agreement that had lapsed.
    const rolled = info.date && contract.endDate && info.date !== contract.endDate
      ? info.date : null;
    // A closed-out contract has no clock to show, only the day it stopped —
    // which on an auto-renewing one is the last term recorded, not the first
    // term's end that `endDate` still holds.
    const ended = contract.status === 'terminated' ? endedOn(contract) : null;
    const location = store.settings.locations.find(({id}) => id === contract.locationId);
    const facts = el('div.facts', {},
      fact('Counterparty', contact
        ? el('a.fact-link', { href: `#/contacts/${contact.id}` },
          avatar(contact.name), `${contact.name}${contact.company ? `, ${contact.company}` : ''}`)
        : el('span.muted', {}, 'None')),
      fact('Value', contract.value !== null
        ? `${formatMoney(contract.value, contract.currency)} ${billingLabel(contract.billing)}`
        : el('span.muted', {}, 'Not set')),
      fact('Start date', contract.startDate ? formatDate(contract.startDate) : el('span.muted', {}, 'Not set')),
      fact('Location', location ? `${location.name} (${location.timeZone})` : 'Browser calendar'),
      contract.status === 'terminated'
        ? fact('Ended', ended ? formatDate(ended) : el('span.muted', {}, 'Date not recorded'))
        : fact(rolled ? 'Current term ends' : 'End date',
          rolled ? formatDate(rolled)
            : contract.endDate ? formatDate(contract.endDate) : el('span.muted', {}, 'None (evergreen)')),
      fact('Renewal', contract.autoRenew ? `Auto-renews every ${contract.termMonths} months` : 'Fixed term'),
      fact('Notice period', contract.noticeDays ? `${contract.noticeDays} days` : el('span.muted', {}, 'None'))
    );
    body.append(el('section.card', {}, facts));

    body.append(renderObligations(contract));
    body.append(renderDocuments(contract));
    const history = renderTermHistory(contract);
    if (history) body.append(history);

    if (contract.notes.trim()) {
      body.append(el('section.card', {},
        el('div.card-head', {}, el('h2.card-title', {}, 'Notes')),
        el('p.notes-text', {}, contract.notes)
      ));
    }
  }

  function fact(label, value) {
    return el('div.fact', {},
      el('div.fact-label', {}, label),
      el('div.fact-value', {}, value)
    );
  }

  function billingLabel(billing) {
    if (billing === 'one-time') return 'one-time';
    return { monthly: 'per month', quarterly: 'per quarter', annual: 'per year' }[billing]
      || BILLING_PERIODS.find((b) => b.value === billing)?.label || '';
  }

  /* --- term history --- */

  /**
   * Every term this contract has been through, newest first. Answers "how
   * long have we been with this vendor, and what did we pay each term?" —
   * which updatedAt alone never could.
   */
  function renderTermHistory(contract) {
    const terms = contract.termHistory || [];
    if (!terms.length) return null;
    return el('section.card', {},
      el('div.card-head', {},
        el('div', {},
          el('h2.card-title', {}, 'Term history'),
          el('p.card-sub', {}, `${terms.length} completed term${terms.length === 1 ? '' : 's'}`)
        )
      ),
      el('div.list', {}, [...terms].reverse().map((term) =>
        el('div.term-row', {},
          el('span.term-mark', {
            html: icon(term.ended === 'renewed' ? 'renew' : term.ended === 'notice-given' ? 'mail' : 'calendar', 15, 2),
          }),
          el('div.grow.min0', {},
            el('div.row-title', {},
              `${term.start ? `${formatDate(term.start)} – ` : 'Until '}${formatDate(term.end)}`),
            term.note ? el('div.row-sub.wrap', {}, term.note) : null
          ),
          term.value !== null
            ? el('span.term-value', {}, `${formatMoney(term.value, term.currency)} ${billingLabel(term.billing)}`.trim())
            : null,
          el('span.badge.badge-muted', {}, TERM_ENDING_LABELS[term.ended] || term.ended)
        )))
    );
  }

  /* --- obligations --- */

  function renderObligations(contract) {
    const open = (contract.obligations || []).filter((o) => !o.done);
    const done = (contract.obligations || []).filter((o) => o.done);

    const section = el('section.card', {},
      el('div.card-head', {},
        el('h2.card-title', {}, `Obligations${open.length ? ` (${open.length} open)` : ''}`),
        el('div.row', {},
          el('button.btn.btn-ghost.btn-compact', {
            html: icon('plus', 14, 2.2),
            onclick: () => openObligationForm({ contract }),
          }, ' Add')
        )
      )
    );

    if (!open.length && !done.length) {
      section.append(el('p.quiet-note', {},
        'Track what each side owes: payments, deliverables, notices. Add them by hand or let AI read the contract text.'));
      return section;
    }

    const item = (ob) => obligationRow(contract, ob, {
      onToggle: (done) => {
        store.setObligation(contract.id, ob.id, { done })
          .catch(() => toast('Could not save. Check your connection', { icon: 'wifiOff' }));
      },
      onEdit: () => openObligationForm({ contract, obligation: ob }),
      onDelete: async () => {
        // One tap deletes, so the way back has to be just as easy: an
        // extraction the user spent time reviewing is not disposable.
        let removed;
        try {
          removed = await store.deleteObligation(contract.id, ob.id);
        } catch {
          toast('Could not delete. Check your connection', { icon: 'wifiOff' });
          return;
        }
        if (!removed) return;
        toast('Obligation deleted', {
          icon: 'trash',
          action: {
            label: 'Undo',
            onClick: () => {
              store.restoreObligation(contract.id, removed.obligation, removed.index)
                .catch(() => toast('Could not restore. Check your connection', { icon: 'wifiOff' }));
            },
          },
        });
      },
    });

    section.append(el('div.list', {}, open.map(item)));
    if (done.length) {
      section.append(
        el('div.list-sep', {}, `Completed (${done.length})`),
        el('div.list', {}, done.map(item))
      );
    }
    return section;
  }

  /* --- documents --- */

  function renderDocuments(contract) {
    const docs = liveDocuments(contract);
    const fileInput = el('input', {
      type: 'file', style: { display: 'none' },
      onchange: async () => {
        const file = fileInput.files[0];
        // Clear right away so picking the same file again re-fires change
        // (a rejected or failed file would otherwise be silently ignored).
        fileInput.value = '';
        if (!file) return;
        if (file.size > 25 * 1024 * 1024) {
          toast('Files up to 25 MB only', { icon: 'info' });
          return;
        }
        const t = toast('Uploading…', { icon: 'upload', duration: 60000 });
        try {
          await store.attachDocument(contract.id, file);
          t.dismiss();
          toast('Document attached', { icon: 'paperclip' });
        } catch (err) {
          console.error(err);
          t.dismiss();
          toast('Upload failed. Check your connection', { icon: 'wifiOff' });
        }
      },
    });

    const section = el('section.card', {},
      el('div.card-head', {},
        el('h2.card-title', {}, 'Documents'),
        el('button.btn.btn-ghost.btn-compact', {
          html: icon('fileUp', 14, 2),
          onclick: () => fileInput.click(),
        }, ' Upload')
      ),
      fileInput
    );

    if (!docs.length) {
      section.append(el('p.quiet-note', {},
        'Attach the signed agreement, amendments, and related files. They are saved with this contract book.'));
      return section;
    }

    section.append(el('div.list', {}, docs.map((doc) =>
      el('div.doc-row', {},
        // Tapping the row reads the document here instead of sending the user
        // out of the app to find it in their downloads.
        el('button.doc-open.grow.min0', {
          type: 'button',
          'aria-label': `Preview ${doc.name}`,
          onclick: () => openDocumentPreview(doc),
        },
          el('span.doc-ic', {
            html: icon(isPdfDoc(doc) ? 'file-text' : isImageDoc(doc) ? 'image' : 'paperclip', 17, 1.8),
          }),
          el('span.grow.min0', {},
            el('span.row-title', {}, doc.name),
            el('span.row-sub', {}, `${formatBytes(doc.size)}${DOT}added ${formatDate(todayISO(contract.timeZone, new Date(doc.addedAt)))}`)
          )
        ),
        el('button.icon-btn.subtle', {
          html: icon('download', 17, 2), 'aria-label': `Download ${doc.name}`,
          title: 'Download',
          onclick: async (e) => {
            const btn = e.currentTarget;
            btn.disabled = true;
            try {
              const blob = await store.readDocument(doc);
              downloadBlob(blob, doc.name);
            } catch {
              toast('Could not download. Check your connection', { icon: 'wifiOff' });
            }
            btn.disabled = false;
          },
        }),
        el('button.icon-btn.subtle', {
          html: icon('trash', 17, 2), 'aria-label': `Delete ${doc.name}`,
          title: 'Delete document',
          onclick: () => {
            // The delete icon sits next to Download, and on a phone those are
            // one thumb apart — so the file itself stays in your cloud until
            // the trash lets it go, and the way back is one tap.
            store.deleteDocument(contract.id, doc.id)
              .then(() => toast('Document moved to the trash', {
                icon: 'trash',
                action: {
                  label: 'Undo',
                  onClick: () => {
                    store.restoreDocument(contract.id, doc.id)
                      .catch(() => toast('Could not restore. Check your connection', { icon: 'wifiOff' }));
                  },
                },
              }))
              .catch(() => toast('Could not delete. Check your connection', { icon: 'wifiOff' }));
          },
        })
      ))));
    return section;
  }

  root.append(
    el('a.back-link', { href: '#/contracts', html: icon('chevL', 16, 2.2) }, 'Contracts'),
    body
  );

  render();
  store.addEventListener('change', render);
  root.destroy = () => store.removeEventListener('change', render);
  return root;
}
