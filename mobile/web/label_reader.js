// Reads QR codes in camera frames, off the page's own thread. Used by label_camera_web.dart.
//
// Takes { bitmap, parts }: the [x, y, width, height] to look in, or null for everywhere, which is slow.
// Answers { codes: [{ text, corners }] }, in the frame's coordinates, or { error }.
importScripts('zxing/reader.js');

const ready = ZXingWASM.prepareZXingModule({
  overrides: { locateFile: (file) => new URL('zxing/' + file, self.location.href).href },
  fireImmediately: true,
});
// Handled where it is awaited.
ready.catch(() => {});

// Kept on the GPU, so that only the parts drawn here are ever copied from it.
const context = new OffscreenCanvas(1, 1).getContext('2d', { willReadFrequently: false });

function fit(width, height) {
  const canvas = context.canvas;
  if (canvas.width < width) canvas.width = width;
  if (canvas.height < height) canvas.height = height;
}

async function read(image, left, top, tryDownscale) {
  const found = await ZXingWASM.readBarcodes(image, {
    formats: ['QRCode'],
    tryHarder: true,
    tryRotate: true,
    tryInvert: false,
    tryDownscale,
    textMode: 'Plain',
    maxNumberOfSymbols: 255,
  });
  return found.filter((code) => code.isValid).map(({ text, position: p }) => ({
    text,
    corners: [p.topLeft, p.topRight, p.bottomRight, p.bottomLeft].flatMap(({ x, y }) => [x + left, y + top]),
  }));
}

async function readParts(bitmap, parts) {
  const width = Math.max(...parts.map((p) => p[2]));
  const height = parts.reduce((sum, p) => sum + p[3], 0);
  fit(width, height);
  let y = 0;
  for (const [left, top, w, h] of parts) {
    context.drawImage(bitmap, left, top, w, h, 0, y, w, h);
    y += h;
  }
  // All at once, as each copy from the GPU has to wait for it.
  const all = context.getImageData(0, 0, width, height).data;
  const codes = [];
  y = 0;
  for (const [left, top, w, h] of parts) {
    const part = new ImageData(w, h);
    for (let row = 0; row < h; row++) {
      const from = (y + row) * width * 4;
      part.data.set(all.subarray(from, from + w * 4), row * w * 4);
    }
    codes.push(...await read(part, left, top, false));
    y += h;
  }
  return codes;
}

onmessage = async ({ data: { bitmap, parts } }) => {
  try {
    await ready;
    let codes;
    if (parts) {
      codes = await readParts(bitmap, parts);
    } else {
      fit(bitmap.width, bitmap.height);
      context.drawImage(bitmap, 0, 0);
      codes = await read(context.getImageData(0, 0, bitmap.width, bitmap.height), 0, 0, true);
    }
    postMessage({ codes });
  } catch (e) {
    postMessage({ error: String(e?.message ?? e) });
  } finally {
    // Otherwise kept until garbage collection, which is too late for phones.
    bitmap.close();
  }
};
