import { toast } from './toast.js';
import { downloadBlob } from '../lib/util.js';
import { bookCalendar, calendarFilename } from '../lib/calendar.js';

/** Download every deadline in the book as one .ics file. */
export function downloadBookCalendar() {
  const { text, count } = bookCalendar();
  if (!count) {
    toast('No dated deadlines to export yet', { icon: 'info' });
    return;
  }
  downloadBlob(new Blob([text], { type: 'text/calendar;charset=utf-8' }), calendarFilename('contract-deadlines'));
  toast(`${count} deadline${count === 1 ? '' : 's'} exported`, { icon: 'calendar' });
}

