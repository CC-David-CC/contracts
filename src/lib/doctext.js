/** Classify and render local document attachments. */

export function isTextDoc(doc) {
  return /^text\//.test(doc?.mime || '') || /\.(txt|md|markdown|csv)$/i.test(doc?.name || '');
}

export function isPdfDoc(doc) {
  return doc?.mime === 'application/pdf' || /\.pdf$/i.test(doc?.name || '');
}

export function isImageDoc(doc) {
  return /^image\//.test(doc?.mime || '') || /\.(png|jpe?g|webp|gif|tiff?|heic)$/i.test(doc?.name || '');
}

/* ------------------------------------------------------------------ */
/* pdf.js, lazily                                                      */
/* ------------------------------------------------------------------ */

let pdfjsPromise = null;

/**
 * pdf.js is ~400 kB and most sessions never open a PDF, so it is loaded on
 * first use and never from the boot path.
 */
export function loadPdfjs() {
  pdfjsPromise ??= (async () => {
    const [pdfjs, workerUrl] = await Promise.all([
      import('pdfjs-dist'),
      import('pdfjs-dist/build/pdf.worker.min.mjs?url').then((m) => m.default),
    ]);
    pdfjs.GlobalWorkerOptions.workerSrc = workerUrl;
    return pdfjs;
  })().catch((err) => {
    // Let a later attempt retry rather than caching the failure forever.
    pdfjsPromise = null;
    throw err;
  });
  return pdfjsPromise;
}

/** An open pdf.js document, for text or for rendering pages. */
export async function openPdf(blob, baseURL = document.baseURI) {
  const pdfjs = await loadPdfjs();
  const data = new Uint8Array(await blob.arrayBuffer());
  const resources = import.meta.env?.PROD ? Object.fromEntries(
    Object.entries({cMapUrl:'cmaps',standardFontDataUrl:'standard_fonts',wasmUrl:'wasm',iccUrl:'iccs'})
      .map(([key,folder])=>[key,new URL('./pdfjs/'+folder+'/',baseURL).href])
  ) : {};
  return pdfjs.getDocument({ data, ...resources, isEvalSupported: false }).promise;
}

/**
 * Release a document opened with openPdf — its worker thread included.
 *
 * Every getDocument() starts a worker of its own, and the proxy it resolves to
 * has no destroy() to stop it: only the loading task behind the proxy tears the
 * worker down. So `pdf.destroy?.()` was a no-op, and cleanup() is not this
 * either — it drops caches and leaves the thread running. Without this, reading
 * or previewing five PDFs left five workers and five parsed documents alive for
 * the rest of the session.
 */
export async function closePdf(pdf) {
  if (!pdf) return;
  try {
    if (typeof pdf.destroy === 'function') await pdf.destroy();
    else await pdf.loadingTask?.destroy?.();
  } catch {
    // Already gone, or torn down mid-render: nothing left to release.
  }
}

/** Render a page on a canvas for the attachment preview. */
export async function renderPdfPage(pdf, pageNumber, { scale = 1.5, canvas = null } = {}) {
  const page = await pdf.getPage(pageNumber);
  const viewport = page.getViewport({ scale });
  const target = canvas || document.createElement('canvas');
  target.width = Math.floor(viewport.width);
  target.height = Math.floor(viewport.height);
  await page.render({ canvasContext: target.getContext('2d'), viewport }).promise;
  return target;
}
