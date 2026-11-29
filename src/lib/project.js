import { DECISION_KINDS, isLocationTimeZone, isTermEnd, isValidISO } from './dates.js';
import { TERM_ENDINGS, repeatMonths } from './store.js';

function recordIds(rows, label) {
  if (!Array.isArray(rows)) throw Error(`Invalid ${label} list.`);
  const ids = new Set();
  for (const row of rows) {
    if (typeof row?.id !== 'string' || !/^[A-Za-z0-9_-]{1,64}$/.test(row.id) || ids.has(row.id)) {
      throw Error(`Invalid or duplicate ${label} identifier.`);
    }
    ids.add(row.id);
  }
  return ids;
}

const optionalDate = (value) => value == null || value === '' || isValidISO(value);

function assertAgreementDates(contract) {
  if (!optionalDate(contract.startDate) || !optionalDate(contract.endDate)
    || (contract.startDate && contract.endDate && contract.endDate < contract.startDate)) {
    throw Error('Invalid agreement term date. The end date must be on or after the start date.');
  }
}

function validateTerms(contract) {
  assertAgreementDates(contract);
  const decision = contract.decision;
  if (decision) {
    if (!DECISION_KINDS.includes(decision.kind) || !isValidISO(decision.date)
      || (decision.forTermEnd ? !isTermEnd(contract, decision.forTermEnd) : Boolean(contract.endDate))
      || (decision.kind === 'snoozed' && (!isValidISO(decision.until) || decision.until <= decision.date))) {
      throw Error('Invalid renewal decision or term date.');
    }
  }
  if (contract.termHistory === undefined) return;
  if (!Array.isArray(contract.termHistory)) throw Error('Invalid term history.');
  let previousEnd = '';
  for (const term of contract.termHistory) {
    if (!term || !isValidISO(term.end) || !optionalDate(term.start) || (term.start && term.start > term.end)
      || term.end <= previousEnd || !TERM_ENDINGS.includes(term.ended)) throw Error('Invalid term history dates or order.');
    previousEnd = term.end;
  }
}

function validateObligation(obligation) {
  if (!optionalDate(obligation.due)) throw Error('Invalid obligation due date.');
  if (obligation.repeat) {
    const { every, anchor, until, count, contractEnd } = obligation.repeat;
    if (!repeatMonths(every) || !isValidISO(anchor) || !optionalDate(until) || (until && until < anchor)
      || (count != null && (!Number.isInteger(count) || count < 1 || count > 240))
      || Number(Boolean(until)) + Number(count != null) + Number(Boolean(contractEnd)) > 1) {
      throw Error('Invalid recurring obligation schedule.');
    }
  }
  if (obligation.history !== undefined && (!Array.isArray(obligation.history)
    || obligation.history.some((row) => !row || !optionalDate(row.due) || !Number.isFinite(row.doneAt)))) {
    throw Error('Invalid obligation history date.');
  }
}

export function validateContractBook(backup) {
  if (backup?.app !== 'contract-manager' || backup.version !== 1 || !backup.settings
    || typeof backup.settings !== 'object' || Array.isArray(backup.settings)) throw Error('Invalid contract backup.');
  const contacts = recordIds(backup.contacts, 'contact');
  const locations = backup.settings.locations === undefined ? [] : backup.settings.locations;
  recordIds(locations, 'location');
  const zones = new Map();
  const names = new Set();
  for (const {id, name, timeZone} of locations) {
    if (typeof name !== 'string' || !name.trim() || name !== name.trim() || name.length > 80
      || names.has(name.toLowerCase()) || !isLocationTimeZone(timeZone)) throw Error('Invalid contract location or time zone.');
    names.add(name.toLowerCase());
    zones.set(id, timeZone);
  }
  recordIds(backup.contracts, 'agreement');
  for (const contract of backup.contracts) {
    if (typeof contract.title !== 'string' || !contract.title.trim()
      || (contract.contactId && !contacts.has(contract.contactId))) throw Error('Invalid agreement contact or title.');
    if (contract.locationId ? !zones.has(contract.locationId) || zones.get(contract.locationId) !== contract.timeZone
      : contract.timeZone != null) throw Error('Invalid agreement location or time zone.');
    recordIds(contract.documents, 'attachment');
    recordIds(contract.obligations, 'obligation');
    validateTerms(contract);
    for (const obligation of contract.obligations) validateObligation(obligation);
  }
}
