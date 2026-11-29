import { describe, it, expect } from 'vitest';
import {
  isTextDoc, isPdfDoc, isImageDoc,
} from '../src/lib/doctext.js';

const doc = (name, mime = '') => ({ id: 'd1', name, mime, path: `docs/${name}`, size: 10 });

describe('document kinds', () => {
  it('recognizes text by mime or extension', () => {
    expect(isTextDoc(doc('msa.txt', 'text/plain'))).toBe(true);
    expect(isTextDoc(doc('notes.md'))).toBe(true);
    expect(isTextDoc(doc('scan.pdf', 'application/pdf'))).toBe(false);
  });

  it('recognizes PDFs even when the mime is missing', () => {
    expect(isPdfDoc(doc('agreement.pdf'))).toBe(true);
    expect(isPdfDoc(doc('AGREEMENT.PDF'))).toBe(true);
    expect(isPdfDoc(doc('agreement.docx'))).toBe(false);
  });

  it('recognizes images, including phone photos of a signed page', () => {
    expect(isImageDoc(doc('page1.jpg'))).toBe(true);
    expect(isImageDoc(doc('shot.HEIC'))).toBe(true);
    expect(isImageDoc(doc('anything', 'image/webp'))).toBe(true);
    expect(isImageDoc(doc('msa.txt', 'text/plain'))).toBe(false);
  });


});

