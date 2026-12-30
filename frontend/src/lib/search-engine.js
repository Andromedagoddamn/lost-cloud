// High-speed Pigeonhole Bigram-Bitset + 32-bit Myers bit-parallel Levenshtein
// search engine ported from NativeSearch.swift. Supports typos (threshold 0.34),
// Cyrillic <-> Latin transliteration, keyboard layout flips (йцукен <-> qwerty),
// diacritic folding, multi-word AND queries, CJK/symbol fallback, and exact boosts.

const ALPHABET = 69;
const BIGRAM_SLOTS = ALPHABET * ALPHABET; // 4,761 direct-indexed slots
const THRESHOLD = 0.34;
const WORD_CACHE_LIMIT = 48;
const SCORE_INF = 1e9;
const DIST_INF = 0x7fffffff;

// Map folded byte -> compact symbol 0..68 (0 = separator, 1..26 = a..z, 27..36 = 0..9, 37..68 = а..я)
const SYM = new Uint8Array(256);
for (let c = 97; c <= 122; c++) SYM[c] = c - 96;
for (let c = 48; c <= 57; c++) SYM[c] = 27 + (c - 48);
for (let c = 0x80; c <= 0x9f; c++) SYM[c] = 37 + (c - 0x80);

// 64-bit character-presence mask split into two 32-bit signed int tables
// (lossless lower bound for edit distance; bits 0..31 in LO, bits 32..63 in HI).
// LO: a..z = 0..25, 0..5 = 26..31.
// HI: 6..9 = 0..3, 28 Cyrillic buckets = 4..31.
const CHAR_BIT_LO = new Int32Array(256);
const CHAR_BIT_HI = new Int32Array(256);
for (let c = 97; c <= 122; c++) CHAR_BIT_LO[c] = 1 << (c - 97);
for (let c = 48; c <= 53; c++) CHAR_BIT_LO[c] = 1 << (26 + (c - 48));
for (let c = 54; c <= 57; c++) CHAR_BIT_HI[c] = 1 << (c - 54);
for (let idx = 0; idx < 32; idx++) {
  let bucket;
  if (idx === 9) bucket = 8;
  else if (idx === 26 || idx === 28) bucket = 27;
  else if (idx === 29) bucket = 5;
  else bucket = idx < 9 ? idx : idx < 26 ? idx - 1 : idx === 27 ? 25 : idx === 30 ? 26 : 27;
  CHAR_BIT_HI[0x80 + idx] = 1 << (4 + (bucket < 27 ? bucket : 27));
}

// Cyrillic (0x80..0x9F) -> Latin ASCII bytes matching original search.js translit map
const CYR_LAT_LEN = new Uint8Array([
  1, 1, 1, 1, 1, 1, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 4, 0, 1, 0, 1, 2, 2,
]);
const CYR_LAT_BYTES = new Uint8Array([
  97, 0, 0, 0, 98, 0, 0, 0, 118, 0, 0, 0, 103, 0, 0, 0, 100, 0, 0, 0, 101, 0, 0, 0, 122, 104, 0, 0,
  122, 0, 0, 0, 105, 0, 0, 0, 105, 0, 0, 0, 107, 0, 0, 0, 108, 0, 0, 0, 109, 0, 0, 0, 110, 0, 0, 0,
  111, 0, 0, 0, 112, 0, 0, 0, 114, 0, 0, 0, 115, 0, 0, 0, 116, 0, 0, 0, 117, 0, 0, 0, 102, 0, 0, 0,
  104, 0, 0, 0, 116, 115, 0, 0, 99, 104, 0, 0, 115, 104, 0, 0, 115, 104, 99, 104, 0, 0, 0, 0, 121,
  0, 0, 0, 0, 0, 0, 0, 101, 0, 0, 0, 121, 117, 0, 0, 121, 97, 0, 0,
]);

// Latin-1 Supplement (U+00C0..U+00FF) -> folded base ASCII letter (0 if non-letter)
const LATIN1_FOLD = new Uint8Array([
  97, 97, 97, 97, 97, 97, 97, 99, 101, 101, 101, 101, 105, 105, 105, 105, 100, 110, 111, 111, 111,
  111, 111, 0, 111, 117, 117, 117, 117, 121, 112, 115, 97, 97, 97, 97, 97, 97, 97, 99, 101, 101,
  101, 101, 105, 105, 105, 105, 100, 110, 111, 111, 111, 111, 111, 0, 111, 117, 117, 117, 117, 121,
  112, 121,
]);

// Keyboard layout flip LUTs (single-byte direct map, zero allocations)
const RU_KEYS = new Uint8Array([
  0x89, 0x96, 0x93, 0x8a, 0x85, 0x8d, 0x83, 0x98, 0x99, 0x87, 0x95, 0x9a, 0x94, 0x9b, 0x82, 0x80,
  0x8f, 0x90, 0x8e, 0x8b, 0x84, 0x86, 0x9d, 0x9f, 0x97, 0x91, 0x8c, 0x88, 0x92, 0x9c, 0x81, 0x9e,
]);
const EN_KEYS_STR = "qwertyuiop[]asdfghjkl;'zxcvbnm,.";
const RU_TO_EN = new Uint8Array(256);
const EN_TO_RU = new Uint8Array(256);
const IS_EN_KEY = new Uint8Array(256);
for (let i = 0; i < 256; i++) {
  RU_TO_EN[i] = i;
  EN_TO_RU[i] = i;
}
for (let i = 0; i < RU_KEYS.length; i++) {
  const enCode = EN_KEYS_STR.charCodeAt(i);
  RU_TO_EN[RU_KEYS[i]] = enCode;
  EN_TO_RU[enCode] = RU_KEYS[i];
  IS_EN_KEY[enCode] = 1;
}

const UNICODE_LETTER_OR_NUM = /[\p{L}\p{N}]/u;
const NON_WORD_SPLIT = /[^\p{L}\p{N}]+/gu;
const COMBINING_MARKS = /\p{M}/gu;

function popcount32(x) {
  x -= (x >>> 1) & 0x55555555;
  x = (x & 0x33333333) + ((x >>> 2) & 0x33333333);
  return Math.imul((x + (x >>> 4)) & 0x0f0f0f0f, 0x01010101) >>> 24;
}

function containsBytes(hay, hOff, hLen, needle, nOff, nLen) {
  if (nLen === 0) return true;
  if (nLen > hLen) return false;
  const first = needle[nOff];
  const lastIdx = nLen - 1;
  const last = needle[nOff + lastIdx];
  const limit = hOff + hLen - nLen;
  for (let i = hOff; i <= limit; i++) {
    if (hay[i] === first && hay[i + lastIdx] === last) {
      let k = 1;
      while (k < lastIdx && hay[i + k] === needle[nOff + k]) k++;
      if (k >= lastIdx) return true;
    }
  }
  return false;
}

// 32-bit Myers bit-parallel semi-global Levenshtein distance (1 <= m <= 32).
function myersDist32(text, tOff, tLen, peq, m, maxErr) {
  let pv = -1;
  let mv = 0;
  const highBit = 1 << (m - 1);
  let score = m;
  let best = m;
  const tEnd = tOff + tLen;
  for (let i = tOff; i < tEnd; i++) {
    const eq = peq[text[i]];
    const xv = eq | mv;
    const xh = (((eq & pv) + pv) ^ pv) | eq;
    let ph = mv | ~(xh | pv);
    let mh = pv & xh;
    if ((ph & highBit) !== 0) {
      score++;
    } else if ((mh & highBit) !== 0) {
      score--;
      if (score < best) {
        best = score;
        if (best === 0) return 0;
      }
    }
    ph <<= 1;
    mh <<= 1;
    pv = mh | ~(xv | ph);
    mv = ph & xv;
  }
  return best <= maxErr ? best : DIST_INF;
}

// Fallback semi-global Levenshtein DP for unusually long single words (m > 32).
function semiGlobalDistLong(text, tOff, tLen, word, wOff, m, maxErr, dpBuf) {
  for (let j = 0; j <= m; j++) dpBuf[j] = j;
  let best = m;
  const tEnd = tOff + tLen;
  for (let i = tOff; i < tEnd; i++) {
    const tc = text[i];
    let prev = 0;
    dpBuf[0] = 0;
    for (let j = 1; j <= m; j++) {
      const cur = dpBuf[j];
      if (word[wOff + j - 1] === tc) {
        dpBuf[j] = prev;
      } else {
        let mn = prev < cur ? prev : cur;
        const left = dpBuf[j - 1];
        if (left < mn) mn = left;
        dpBuf[j] = mn + 1;
      }
      prev = cur;
    }
    const endScore = dpBuf[m];
    if (endScore < best) {
      best = endScore;
      if (best === 0) return 0;
    }
  }
  return best <= maxErr ? best : DIST_INF;
}

function bytesEqual(a, b) {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

function bytesToKey(buf, off, len) {
  let key = '';
  const end = off + len;
  for (let i = off; i < end; i++) key += String.fromCharCode(buf[i]);
  return key;
}

function foldSpecialLatin(code) {
  if (code === 0x0141 || code === 0x0142) return 108; // Ł/ł -> l
  if (code === 0x0110 || code === 0x0111) return 100; // Đ/đ -> d
  return 0;
}

// Folds a query string into freshly sized raw/lat byte arrays + masks + metadata.
function foldQuery(str, flipMap) {
  const maxRaw = str.length * 2 + 4;
  const maxLat = str.length * 4 + 4;
  const rawBuf = new Uint8Array(maxRaw);
  const latBuf = new Uint8Array(maxLat);
  let rawLen = 0;
  let latLen = 0;
  let rawMaskLo = 0;
  let rawMaskHi = 0;
  let latMaskLo = 0;
  let latMaskHi = 0;
  let needSpace = false;
  let lastLat = 0;
  let hasRu = false;
  let hasEn = false;
  let hasOtherUnicode = false;

  const emitMapped = (rawByte) => {
    if (rawByte >= 0x80 && rawByte <= 0x9f) hasRu = true;
    else if (IS_EN_KEY[rawByte]) hasEn = true;
    const b = flipMap !== null ? flipMap[rawByte] : rawByte;
    const valid = (b >= 0x61 && b <= 0x7a) || (b >= 0x30 && b <= 0x39) || (b >= 0x80 && b <= 0x9f);
    if (!valid) {
      needSpace = true;
      return;
    }
    if (needSpace) {
      if (rawLen > 0) rawBuf[rawLen++] = 0x20;
      if (latLen > 0) {
        latBuf[latLen++] = 0x20;
        lastLat = 0x20;
      }
      needSpace = false;
    }
    rawBuf[rawLen++] = b;
    rawMaskLo |= CHAR_BIT_LO[b];
    rawMaskHi |= CHAR_BIT_HI[b];
    if (b >= 0x80) {
      const idx = b - 0x80;
      const cnt = CYR_LAT_LEN[idx];
      const base = idx << 2;
      for (let k = 0; k < cnt; k++) {
        let lb = CYR_LAT_BYTES[base + k];
        if (lb === 121 && (lastLat === 97 || lastLat === 101 || lastLat === 111)) lb = 105;
        latBuf[latLen++] = lb;
        latMaskLo |= CHAR_BIT_LO[lb];
        latMaskHi |= CHAR_BIT_HI[lb];
        lastLat = lb;
      }
    } else {
      let lb = b;
      if (lb === 121 && (lastLat === 97 || lastLat === 101 || lastLat === 111)) lb = 105;
      latBuf[latLen++] = lb;
      latMaskLo |= CHAR_BIT_LO[lb];
      latMaskHi |= CHAR_BIT_HI[lb];
      lastLat = lb;
    }
  };

  for (let i = 0; i < str.length; i++) {
    const c = str.charCodeAt(i);
    if (c < 0x80) {
      emitMapped(c >= 0x41 && c <= 0x5a ? c + 32 : c);
    } else if (c >= 0x0410 && c <= 0x044f) {
      emitMapped(0x80 + (c >= 0x0430 ? c - 0x0430 : c - 0x0410));
    } else if (c === 0x0401 || c === 0x0451) {
      emitMapped(0x85);
    } else if (c >= 0x00c0 && c <= 0x00ff) {
      const f = LATIN1_FOLD[c - 0x00c0];
      if (f !== 0) emitMapped(f);
      else needSpace = true;
    } else if (c >= 0x0300 && c <= 0x036f) {
      // Combining diacritical mark: ignore without breaking the current word.
    } else {
      const special = foldSpecialLatin(c);
      if (special !== 0) {
        emitMapped(special);
        continue;
      }
      let ch;
      if (c >= 0xd800 && c <= 0xdbff && i + 1 < str.length) {
        ch = str.slice(i, i + 2);
        i++;
      } else {
        ch = str[i];
      }
      const decomposed = ch.normalize('NFKD').toLowerCase().replace(COMBINING_MARKS, '');
      let emitted = false;
      for (let j = 0; j < decomposed.length; j++) {
        const dc = decomposed.charCodeAt(j);
        if ((dc >= 0x61 && dc <= 0x7a) || (dc >= 0x30 && dc <= 0x39)) {
          emitMapped(dc);
          emitted = true;
        } else if (dc >= 0x0430 && dc <= 0x044f) {
          emitMapped(0x80 + (dc - 0x0430));
          emitted = true;
        }
      }
      if (!emitted) {
        if (UNICODE_LETTER_OR_NUM.test(ch)) hasOtherUnicode = true;
        needSpace = true;
      }
    }
  }

  return {
    raw: rawBuf.subarray(0, rawLen),
    lat: latBuf.subarray(0, latLen),
    rawMaskLo,
    rawMaskHi,
    latMaskLo,
    latMaskHi,
    hasRu,
    hasEn,
    hasOtherUnicode,
  };
}

export class SearchEngine {
  constructor() {
    this.docCount = 0;
    this.bitWords = 0;

    // Source references for rare symbol/CJK fallback (no copy)
    this._tracks = null;
    this._titles = null;
    this._artists = null;

    // SoA document metadata
    this.rawOff = new Uint32Array(0);
    this.rawLen = new Uint16Array(0);
    this.latOff = new Uint32Array(0);
    this.latLen = new Uint16Array(0);
    this.rawMaskLo = new Int32Array(0);
    this.rawMaskHi = new Int32Array(0);
    this.latMaskLo = new Int32Array(0);
    this.latMaskHi = new Int32Array(0);

    // Flat byte arenas
    this.rawArena = new Uint8Array(0);
    this.latArena = new Uint8Array(0);

    // Inverted bitset indices
    this.bigramSlot = new Int32Array(BIGRAM_SLOTS);
    this.bitsetPool = new Int32Array(0);
    this.unigramBits = new Int32Array(0);

    // Reusable query scratch buffers
    this.peq = new Int32Array(256);
    this.candBits = new Int32Array(0);
    this.pieceBits = new Int32Array(0);
    this.bestScores = new Float64Array(0);
    this.touchedDocs = new Int32Array(0);
    this.wordScratch = new Float64Array(0);
    this.wordMarks = new Uint32Array(0);
    this.markGen = 1;
    this.activeBufA = new Int32Array(0);
    this.activeBufB = new Int32Array(0);
    this.hitIdScratch = new Int32Array(256);
    this.hitScoreScratch = new Float64Array(256);
    this.dpScratch = new Int32Array(128);

    // Cross-query 48-word LRU cache: wordKey -> { ids: Int32Array, scores: Float64Array, count: number }
    this.wordLRU = new Map();
  }

  buildFromTracks(tracks) {
    this._tracks = tracks;
    this._titles = null;
    this._artists = null;
    this._build(tracks.length);
  }

  buildFromColumns(titles, artists) {
    this._tracks = null;
    this._titles = titles;
    this._artists = artists;
    this._build(titles.length);
  }

  _docTextLower(i) {
    if (this._tracks !== null) {
      const t = this._tracks[i];
      return `${t.title || ''} ${t.artist || ''}`.toLocaleLowerCase();
    }
    return `${this._titles[i] || ''} ${this._artists[i] || ''}`.toLocaleLowerCase();
  }

  _build(n) {
    this.docCount = n;
    const bw = (n + 31) >>> 5;
    this.bitWords = bw;
    this.wordLRU.clear();

    this.rawOff = new Uint32Array(n);
    this.rawLen = new Uint16Array(n);
    this.latOff = new Uint32Array(n);
    this.latLen = new Uint16Array(n);
    this.rawMaskLo = new Int32Array(n);
    this.rawMaskHi = new Int32Array(n);
    this.latMaskLo = new Int32Array(n);
    this.latMaskHi = new Int32Array(n);

    this.bigramSlot.fill(-1);
    const uniSize = ALPHABET * (bw || 1);
    this.unigramBits = new Int32Array(uniSize);

    let poolCap = Math.min(1400, Math.max(64, n * 2)) * (bw || 1);
    let bitsetPool = new Int32Array(poolCap);
    let poolLen = 0;

    let rawArena = new Uint8Array(Math.max(256, n * 40));
    let rawPos = 0;
    let latArena = new Uint8Array(Math.max(256, n * 24));
    let latPos = 0;

    this.bestScores = new Float64Array(n);
    this.bestScores.fill(SCORE_INF);
    this.touchedDocs = new Int32Array(n);
    this.wordScratch = new Float64Array(n);
    this.wordMarks = new Uint32Array(n);
    this.markGen = 1;
    this.candBits = new Int32Array(bw || 1);
    this.pieceBits = new Int32Array(bw || 1);
    this.activeBufA = new Int32Array(n);
    this.activeBufB = new Int32Array(n);

    const tracks = this._tracks;
    const titles = this._titles;
    const artists = this._artists;
    const bigramSlot = this.bigramSlot;
    const unigramBits = this.unigramBits;
    const docRawOff = this.rawOff;
    const docRawLen = this.rawLen;
    const docLatOff = this.latOff;
    const docLatLen = this.latLen;
    const docRawMaskLo = this.rawMaskLo;
    const docRawMaskHi = this.rawMaskHi;
    const docLatMaskLo = this.latMaskLo;
    const docLatMaskHi = this.latMaskHi;

    const indexStream = (arena, start, end, docIdx) => {
      const wordIdx = docIdx >>> 5;
      const bit = 1 << (docIdx & 31);
      let prevSym = 0;
      for (let p = start; p < end; p++) {
        const s = SYM[arena[p]];
        if (s !== 0) {
          unigramBits[s * bw + wordIdx] |= bit;
          if (prevSym !== 0) {
            const key = prevSym * ALPHABET + s;
            let slot = bigramSlot[key];
            if (slot < 0) {
              slot = poolLen;
              poolLen += bw;
              if (poolLen > poolCap) {
                let nextCap = poolCap << 1;
                while (nextCap < poolLen) nextCap <<= 1;
                const grown = new Int32Array(nextCap);
                grown.set(bitsetPool);
                bitsetPool = grown;
                poolCap = nextCap;
              }
              bigramSlot[key] = slot;
            }
            bitsetPool[slot + wordIdx] |= bit;
          }
        }
        prevSym = s;
      }
    };

    for (let i = 0; i < n; i++) {
      let s1;
      let s2;
      if (tracks !== null) {
        const t = tracks[i];
        s1 = t.title ? String(t.title) : '';
        s2 = t.artist ? String(t.artist) : '';
      } else {
        s1 = titles[i] ? String(titles[i]) : '';
        s2 = artists[i] ? String(artists[i]) : '';
      }

      const maxChars = s1.length + s2.length + 4;
      if (rawPos + maxChars * 2 > rawArena.length) {
        let nextCap = rawArena.length << 1;
        while (nextCap < rawPos + maxChars * 2) nextCap <<= 1;
        const grown = new Uint8Array(nextCap);
        grown.set(rawArena.subarray(0, rawPos));
        rawArena = grown;
      }
      if (latPos + maxChars * 4 > latArena.length) {
        let nextCap = latArena.length << 1;
        while (nextCap < latPos + maxChars * 4) nextCap <<= 1;
        const grown = new Uint8Array(nextCap);
        grown.set(latArena.subarray(0, latPos));
        latArena = grown;
      }

      const rOff = rawPos;
      const lOff = latPos;
      let rMaskLo = 0;
      let rMaskHi = 0;
      let lMaskLo = 0;
      let lMaskHi = 0;
      let needSpace = false;
      let lastLat = 0;
      let latSameAsRaw = true;

      const emitByte = (b) => {
        const valid =
          (b >= 0x61 && b <= 0x7a) || (b >= 0x30 && b <= 0x39) || (b >= 0x80 && b <= 0x9f);
        if (!valid) {
          needSpace = true;
          return;
        }
        if (needSpace) {
          if (rawPos > rOff) rawArena[rawPos++] = 0x20;
          if (latPos > lOff) {
            latArena[latPos++] = 0x20;
            lastLat = 0x20;
          }
          needSpace = false;
        }
        rawArena[rawPos++] = b;
        rMaskLo |= CHAR_BIT_LO[b];
        rMaskHi |= CHAR_BIT_HI[b];
        if (b >= 0x80) {
          latSameAsRaw = false;
          const idx = b - 0x80;
          const cnt = CYR_LAT_LEN[idx];
          const base = idx << 2;
          for (let k = 0; k < cnt; k++) {
            let lb = CYR_LAT_BYTES[base + k];
            if (lb === 121 && (lastLat === 97 || lastLat === 101 || lastLat === 111)) lb = 105;
            latArena[latPos++] = lb;
            lMaskLo |= CHAR_BIT_LO[lb];
            lMaskHi |= CHAR_BIT_HI[lb];
            lastLat = lb;
          }
        } else {
          let lb = b;
          if (lb === 121 && (lastLat === 97 || lastLat === 101 || lastLat === 111)) {
            lb = 105;
            latSameAsRaw = false;
          }
          latArena[latPos++] = lb;
          lMaskLo |= CHAR_BIT_LO[lb];
          lMaskHi |= CHAR_BIT_HI[lb];
          lastLat = lb;
        }
      };

      const feed = (str) => {
        const len = str.length;
        for (let k = 0; k < len; k++) {
          const c = str.charCodeAt(k);
          if (c < 0x80) {
            emitByte(c >= 0x41 && c <= 0x5a ? c + 32 : c);
          } else if (c >= 0x0410 && c <= 0x044f) {
            emitByte(0x80 + (c >= 0x0430 ? c - 0x0430 : c - 0x0410));
          } else if (c === 0x0401 || c === 0x0451) {
            emitByte(0x85);
          } else if (c >= 0x00c0 && c <= 0x00ff) {
            const f = LATIN1_FOLD[c - 0x00c0];
            if (f !== 0) emitByte(f);
            else needSpace = true;
          } else if (c >= 0x0300 && c <= 0x036f) {
            // Combining mark: keep inside word
          } else {
            const special = foldSpecialLatin(c);
            if (special !== 0) {
              emitByte(special);
              continue;
            }
            let ch;
            if (c >= 0xd800 && c <= 0xdbff && k + 1 < len) {
              ch = str.slice(k, k + 2);
              k++;
            } else {
              ch = str[k];
            }
            const decomposed = ch.normalize('NFKD').toLowerCase().replace(COMBINING_MARKS, '');
            let emitted = false;
            for (let j = 0; j < decomposed.length; j++) {
              const dc = decomposed.charCodeAt(j);
              if ((dc >= 0x61 && dc <= 0x7a) || (dc >= 0x30 && dc <= 0x39)) {
                emitByte(dc);
                emitted = true;
              } else if (dc >= 0x0430 && dc <= 0x044f) {
                emitByte(0x80 + (dc - 0x0430));
                emitted = true;
              }
            }
            if (!emitted) needSpace = true;
          }
        }
      };

      if (s1.length > 0) feed(s1);
      if (s2.length > 0) {
        needSpace = true;
        feed(s2);
      }

      const rEnd = rawPos;
      const rLen = rEnd - rOff;
      docRawOff[i] = rOff;
      docRawLen[i] = rLen > 65535 ? 65535 : rLen;
      docRawMaskLo[i] = rMaskLo;
      docRawMaskHi[i] = rMaskHi;
      indexStream(rawArena, rOff, rEnd, i);

      if (latSameAsRaw) {
        latPos = lOff;
        docLatOff[i] = 0;
        docLatLen[i] = 0;
        docLatMaskLo[i] = rMaskLo;
        docLatMaskHi[i] = rMaskHi;
      } else {
        const lEnd = latPos;
        const lLen = lEnd - lOff;
        docLatOff[i] = lOff;
        docLatLen[i] = lLen > 65535 ? 65535 : lLen;
        docLatMaskLo[i] = lMaskLo;
        docLatMaskHi[i] = lMaskHi;
        indexStream(latArena, lOff, lEnd, i);
      }
    }

    this.rawArena = rawArena.subarray(0, rawPos);
    this.latArena = latArena.subarray(0, latPos);
    this.bitsetPool = bitsetPool.subarray(0, poolLen);
  }

  _buildCandidates(word, wOff, m, maxErr) {
    const bw = this.bitWords;
    const candBits = this.candBits;
    const pieceBits = this.pieceBits;
    const uniBits = this.unigramBits;
    const bgSlot = this.bigramSlot;
    const pool = this.bitsetPool;

    if (m === 3 && maxErr === 1) {
      const s0 = SYM[word[wOff]];
      const s1 = SYM[word[wOff + 1]];
      const s2 = SYM[word[wOff + 2]];
      if (s0 === 0 || s1 === 0 || s2 === 0) return false;
      const o0 = s0 * bw;
      const o1 = s1 * bw;
      const o2 = s2 * bw;
      let anyBit = 0;
      for (let w = 0; w < bw; w++) {
        const u0 = uniBits[o0 + w];
        const u1 = uniBits[o1 + w];
        const u2 = uniBits[o2 + w];
        const v = (u0 & u1) | (u1 & u2) | (u0 & u2);
        candBits[w] = v;
        anyBit |= v;
      }
      return anyBit !== 0;
    }

    const pieces = maxErr + 1;
    candBits.fill(0);
    let anyBit = 0;

    for (let p = 0; p < pieces; p++) {
      const pStart = ((p * m) / pieces) | 0;
      const pEnd = (((p + 1) * m) / pieces) | 0;
      const pLen = pEnd - pStart;
      if (pLen <= 0) continue;

      if (pLen === 1) {
        const s = SYM[word[wOff + pStart]];
        if (s === 0) continue;
        const uOff = s * bw;
        for (let w = 0; w < bw; w++) {
          const v = uniBits[uOff + w];
          candBits[w] |= v;
          anyBit |= v;
        }
      } else {
        const s0 = SYM[word[wOff + pStart]];
        const s1 = SYM[word[wOff + pStart + 1]];
        const slot0 = bgSlot[s0 * ALPHABET + s1];
        if (slot0 < 0) continue;

        if (pLen === 2) {
          for (let w = 0; w < bw; w++) {
            const v = pool[slot0 + w];
            candBits[w] |= v;
            anyBit |= v;
          }
          continue;
        }

        for (let w = 0; w < bw; w++) pieceBits[w] = pool[slot0 + w];
        let alive = true;
        for (let pos = pStart + 1; pos + 1 < pEnd; pos++) {
          const sa = SYM[word[wOff + pos]];
          const sb = SYM[word[wOff + pos + 1]];
          const slot = bgSlot[sa * ALPHABET + sb];
          if (slot < 0) {
            alive = false;
            break;
          }
          let nonZero = 0;
          for (let w = 0; w < bw; w++) {
            const v = pieceBits[w] & pool[slot + w];
            pieceBits[w] = v;
            nonZero |= v;
          }
          if (nonZero === 0) {
            alive = false;
            break;
          }
        }
        if (alive) {
          for (let w = 0; w < bw; w++) {
            const v = pieceBits[w];
            candBits[w] |= v;
            anyBit |= v;
          }
        }
      }
    }

    return anyBit !== 0;
  }

  _matchWord(word, wOff, wLen) {
    const cacheKey = bytesToKey(word, wOff, wLen);
    const cached = this.wordLRU.get(cacheKey);
    if (cached !== undefined) {
      this.wordLRU.delete(cacheKey);
      this.wordLRU.set(cacheKey, cached);
      return cached;
    }

    const n = this.docCount;
    const bw = this.bitWords;
    const m = wLen;
    const maxErr = m <= 2 ? 0 : (m * THRESHOLD) | 0;
    const invM = 1.0 / m;

    let hitIds = this.hitIdScratch;
    let hitScores = this.hitScoreScratch;
    let hitCap = hitIds.length;
    let hitCount = 0;

    const pushHit = (idx, score) => {
      if (hitCount === hitCap) {
        const nextCap = hitCap << 1;
        const nextIds = new Int32Array(nextCap);
        nextIds.set(hitIds);
        const nextScores = new Float64Array(nextCap);
        nextScores.set(hitScores);
        hitIds = this.hitIdScratch = nextIds;
        hitScores = this.hitScoreScratch = nextScores;
        hitCap = nextCap;
      }
      hitIds[hitCount] = idx;
      hitScores[hitCount] = score;
      hitCount++;
    };

    if (m === 1) {
      const s = SYM[word[wOff]];
      if (s !== 0) {
        const uOff = s * bw;
        const uniBits = this.unigramBits;
        for (let wordIdx = 0; wordIdx < bw; wordIdx++) {
          let bits = uniBits[uOff + wordIdx];
          const baseDoc = wordIdx << 5;
          while (bits !== 0) {
            const lsb = bits & -bits;
            const tz = 31 - Math.clz32(lsb);
            bits ^= lsb;
            const i = baseDoc + tz;
            if (i >= n) break;
            pushHit(i, 0.0);
          }
        }
      }
    } else if (this._buildCandidates(word, wOff, m, maxErr)) {
      const candBits = this.candBits;
      const rawArena = this.rawArena;
      const latArena = this.latArena;
      const rawOff = this.rawOff;
      const rawLen = this.rawLen;
      const latOff = this.latOff;
      const latLen = this.latLen;
      const rawMaskLo = this.rawMaskLo;
      const rawMaskHi = this.rawMaskHi;
      const latMaskLo = this.latMaskLo;
      const latMaskHi = this.latMaskHi;
      const peq = this.peq;

      let wMaskLo = 0;
      let wMaskHi = 0;
      const useMyers32 = maxErr > 0 && m <= 32;
      for (let k = 0; k < m; k++) {
        const b = word[wOff + k];
        wMaskLo |= CHAR_BIT_LO[b];
        wMaskHi |= CHAR_BIT_HI[b];
        if (useMyers32) peq[b] |= 1 << k;
      }
      const isPureASCII = wMaskHi >>> 4 === 0;

      if (maxErr === 0) {
        for (let wordIdx = 0; wordIdx < bw; wordIdx++) {
          let bits = candBits[wordIdx];
          const baseDoc = wordIdx << 5;
          while (bits !== 0) {
            const lsb = bits & -bits;
            const tz = 31 - Math.clz32(lsb);
            bits ^= lsb;
            const i = baseDoc + tz;
            if (i >= n) break;

            let matched = false;
            if ((wMaskLo & ~rawMaskLo[i]) === 0 && (wMaskHi & ~rawMaskHi[i]) === 0) {
              matched = containsBytes(rawArena, rawOff[i], rawLen[i], word, wOff, m);
            }
            if (
              !matched &&
              isPureASCII &&
              latLen[i] !== 0 &&
              (wMaskLo & ~latMaskLo[i]) === 0 &&
              (wMaskHi & ~latMaskHi[i]) === 0
            ) {
              matched = containsBytes(latArena, latOff[i], latLen[i], word, wOff, m);
            }
            if (matched) pushHit(i, 0.0);
          }
        }
      } else {
        if (!useMyers32 && this.dpScratch.length < m + 1) {
          this.dpScratch = new Int32Array(m + 1);
        }
        const dpScratch = this.dpScratch;

        for (let wordIdx = 0; wordIdx < bw; wordIdx++) {
          let bits = candBits[wordIdx];
          const baseDoc = wordIdx << 5;
          while (bits !== 0) {
            const lsb = bits & -bits;
            const tz = 31 - Math.clz32(lsb);
            bits ^= lsb;
            const i = baseDoc + tz;
            if (i >= n) break;

            let bestD = DIST_INF;
            const rMissLo = wMaskLo & ~rawMaskLo[i];
            const rMissHi = wMaskHi & ~rawMaskHi[i];
            if (
              (rMissLo === 0 && rMissHi === 0) ||
              popcount32(rMissLo) + popcount32(rMissHi) <= maxErr
            ) {
              const rOff = rawOff[i];
              const rLen = rawLen[i];
              if (
                rMissLo === 0 &&
                rMissHi === 0 &&
                containsBytes(rawArena, rOff, rLen, word, wOff, m)
              ) {
                bestD = 0;
              } else if (useMyers32) {
                bestD = myersDist32(rawArena, rOff, rLen, peq, m, maxErr);
              } else {
                bestD = semiGlobalDistLong(rawArena, rOff, rLen, word, wOff, m, maxErr, dpScratch);
              }
            }

            if (bestD > 0 && isPureASCII && latLen[i] !== 0) {
              const lMissLo = wMaskLo & ~latMaskLo[i];
              const lMissHi = wMaskHi & ~latMaskHi[i];
              if (
                (lMissLo === 0 && lMissHi === 0) ||
                popcount32(lMissLo) + popcount32(lMissHi) <= maxErr
              ) {
                const lOff = latOff[i];
                const lLen = latLen[i];
                if (
                  lMissLo === 0 &&
                  lMissHi === 0 &&
                  containsBytes(latArena, lOff, lLen, word, wOff, m)
                ) {
                  bestD = 0;
                } else {
                  const limit = bestD - 1 < maxErr ? bestD - 1 : maxErr;
                  const ld = useMyers32
                    ? myersDist32(latArena, lOff, lLen, peq, m, limit)
                    : semiGlobalDistLong(latArena, lOff, lLen, word, wOff, m, limit, dpScratch);
                  if (ld < bestD) bestD = ld;
                }
              }
            }

            if (bestD <= maxErr) pushHit(i, bestD * invM);
          }
        }

        if (useMyers32) {
          for (let k = 0; k < m; k++) peq[word[wOff + k]] = 0;
        }
      }
    }

    const result = {
      ids: hitCount > 0 ? hitIds.slice(0, hitCount) : new Int32Array(0),
      scores: hitCount > 0 ? hitScores.slice(0, hitCount) : new Float64Array(0),
      count: hitCount,
    };

    if (this.wordLRU.size >= WORD_CACHE_LIMIT) {
      this.wordLRU.delete(this.wordLRU.keys().next().value);
    }
    this.wordLRU.set(cacheKey, result);
    return result;
  }

  _fallbackIndices(trimmed, hasOtherUnicode) {
    const n = this.docCount;
    const needle = trimmed.toLocaleLowerCase();
    const matched = [];
    if (hasOtherUnicode) {
      const tokens = needle.split(NON_WORD_SPLIT).filter(Boolean);
      if (tokens.length > 0) {
        for (let i = 0; i < n; i++) {
          const text = this._docTextLower(i);
          let ok = true;
          for (let k = 0; k < tokens.length; k++) {
            if (!text.includes(tokens[k])) {
              ok = false;
              break;
            }
          }
          if (ok) matched.push(i);
        }
        return Int32Array.from(matched);
      }
    }
    for (let i = 0; i < n; i++) {
      if (this._docTextLower(i).includes(needle)) matched.push(i);
    }
    return Int32Array.from(matched);
  }

  // Returns null if query is empty/whitespace (meaning all docs unchanged),
  // otherwise returns an Int32Array of matched doc indices in ranked order.
  searchIndices(query) {
    const trimmed = String(query || '').trim();
    if (!trimmed) return null;
    const n = this.docCount;
    if (n === 0) return new Int32Array(0);

    const folded = foldQuery(trimmed, null);
    const normRaw = folded.raw;
    const normLat = folded.lat;
    const nrLen = normRaw.length;
    const nlLen = normLat.length;

    if (nrLen === 0) {
      return this._fallbackIndices(trimmed, folded.hasOtherUnicode);
    }

    const normRawMaskLo = folded.rawMaskLo;
    const normRawMaskHi = folded.rawMaskHi;
    const normLatMaskLo = folded.latMaskLo;
    const normLatMaskHi = folded.latMaskHi;
    const normLatDiffers = !bytesEqual(normRaw, normLat);
    const singleAsciiRaw = nrLen === 1 && normRaw[0] < 0x80;
    const singleAsciiLat = nlLen === 1 && normLat[0] < 0x80;

    const variantList = [normRaw];
    const addVariant = (v) => {
      if (v.length === 0) return;
      for (let i = 0; i < variantList.length; i++) {
        if (bytesEqual(variantList[i], v)) return;
      }
      variantList.push(v);
    };
    if (normLatDiffers) addVariant(normLat);
    if (folded.hasRu) {
      const flipped = foldQuery(trimmed, RU_TO_EN);
      addVariant(flipped.raw);
      addVariant(flipped.lat);
    }
    if (folded.hasEn) {
      const flipped = foldQuery(trimmed, EN_TO_RU);
      addVariant(flipped.raw);
      addVariant(flipped.lat);
    }

    const rawArena = this.rawArena;
    const latArena = this.latArena;
    const rawOff = this.rawOff;
    const rawLen = this.rawLen;
    const latOff = this.latOff;
    const latLen = this.latLen;
    const rawMaskLo = this.rawMaskLo;
    const rawMaskHi = this.rawMaskHi;
    const latMaskLo = this.latMaskLo;
    const latMaskHi = this.latMaskHi;
    const bestScores = this.bestScores;
    const touchedDocs = this.touchedDocs;
    let touchedCount = 0;
    let hasFuzzyScore = false;
    let touchedOrdered = true;
    let lastTouched = -1;

    const recordHit = (idx, score) => {
      if (score !== 0) hasFuzzyScore = true;
      let boost = 0.0;
      if (
        (normRawMaskLo & ~rawMaskLo[idx]) === 0 &&
        (normRawMaskHi & ~rawMaskHi[idx]) === 0 &&
        (singleAsciiRaw || containsBytes(rawArena, rawOff[idx], rawLen[idx], normRaw, 0, nrLen))
      ) {
        boost = -2.0;
      } else if (
        nlLen > 0 &&
        (normLatDiffers || latLen[idx] !== 0) &&
        (normLatMaskLo & ~latMaskLo[idx]) === 0 &&
        (normLatMaskHi & ~latMaskHi[idx]) === 0
      ) {
        if (latLen[idx] !== 0) {
          if (
            singleAsciiLat ||
            containsBytes(latArena, latOff[idx], latLen[idx], normLat, 0, nlLen)
          ) {
            boost = -1.0;
          }
        } else if (
          singleAsciiLat ||
          containsBytes(rawArena, rawOff[idx], rawLen[idx], normLat, 0, nlLen)
        ) {
          boost = -1.0;
        }
      }

      const val = boost + score;
      if (bestScores[idx] >= 1e8) {
        bestScores[idx] = val;
        if (idx < lastTouched) touchedOrdered = false;
        lastTouched = idx;
        touchedDocs[touchedCount++] = idx;
      } else if (val < bestScores[idx]) {
        bestScores[idx] = val;
      }
    };

    const wordMarks = this.wordMarks;
    const wordScratch = this.wordScratch;

    for (let vIdx = 0; vIdx < variantList.length; vIdx++) {
      const cand = variantList[vIdx];
      const cLen = cand.length;

      // Split candidate into space-delimited word slices [start, len]
      const wordStarts = [];
      const wordLens = [];
      let ws = 0;
      for (let i = 0; i <= cLen; i++) {
        if (i === cLen || cand[i] === 0x20) {
          if (i > ws) {
            wordStarts.push(ws);
            wordLens.push(i - ws);
          }
          ws = i + 1;
        }
      }
      const wCount = wordStarts.length;
      if (wCount === 0) continue;

      if (wCount === 1) {
        const res = this._matchWord(cand, wordStarts[0], wordLens[0]);
        const ids = res.ids;
        const scores = res.scores;
        const cnt = res.count;
        for (let k = 0; k < cnt; k++) recordHit(ids[k], scores[k]);
        continue;
      }

      const sets = new Array(wCount);
      let empty = false;
      for (let w = 0; w < wCount; w++) {
        const res = this._matchWord(cand, wordStarts[w], wordLens[w]);
        if (res.count === 0) {
          empty = true;
          break;
        }
        sets[w] = res;
      }
      if (empty) continue;

      sets.sort((a, b) => a.count - b.count);
      if (this.markGen >= 0xffffffff - wCount - 2) {
        wordMarks.fill(0);
        this.markGen = 1;
      } else {
        this.markGen++;
      }

      const g0 = this.markGen;
      const firstSet = sets[0];
      const firstIds = firstSet.ids;
      const firstScores = firstSet.scores;
      let active = this.activeBufA;
      let nextActive = this.activeBufB;
      let activeCount = firstSet.count;
      for (let k = 0; k < activeCount; k++) {
        const idx = firstIds[k];
        wordMarks[idx] = g0;
        wordScratch[idx] = firstScores[k];
        active[k] = idx;
      }

      for (let sIdx = 1; sIdx < wCount; sIdx++) {
        const prevG = this.markGen;
        const curG = ++this.markGen;
        const curSet = sets[sIdx];
        const curIds = curSet.ids;
        const curScores = curSet.scores;
        const curCnt = curSet.count;
        let nextCount = 0;
        for (let k = 0; k < curCnt; k++) {
          const idx = curIds[k];
          if (wordMarks[idx] === prevG) {
            wordMarks[idx] = curG;
            wordScratch[idx] += curScores[k];
            nextActive[nextCount++] = idx;
          }
        }
        const tmp = active;
        active = nextActive;
        nextActive = tmp;
        activeCount = nextCount;
        if (activeCount === 0) break;
      }

      const invWords = 1.0 / wCount;
      for (let k = 0; k < activeCount; k++) {
        const idx = active[k];
        recordHit(idx, wordScratch[idx] * invWords);
      }
    }

    if (touchedCount === 0) return new Int32Array(0);

    let out;
    if (touchedCount === 1) {
      out = new Int32Array(1);
      out[0] = touchedDocs[0];
    } else if (!hasFuzzyScore) {
      // Exact-only hits have scores strictly in {-2, -1, 0}; O(n) 3-bucket partition
      // avoids O(n log n) JS comparator overhead on broad 1-2 char queries.
      let c0 = 0;
      let c1 = 0;
      for (let k = 0; k < touchedCount; k++) {
        const s = bestScores[touchedDocs[k]];
        if (s === -2.0) c0++;
        else if (s === -1.0) c1++;
      }
      out = new Int32Array(touchedCount);
      let p0 = 0;
      let p1 = c0;
      let p2 = c0 + c1;
      for (let k = 0; k < touchedCount; k++) {
        const idx = touchedDocs[k];
        const s = bestScores[idx];
        if (s === -2.0) out[p0++] = idx;
        else if (s === -1.0) out[p1++] = idx;
        else out[p2++] = idx;
      }
      if (!touchedOrdered) {
        if (c0 > 1) out.subarray(0, c0).sort();
        if (c1 > 1) out.subarray(c0, c0 + c1).sort();
        if (touchedCount - c0 - c1 > 1) out.subarray(c0 + c1, touchedCount).sort();
      }
    } else {
      out = touchedDocs.slice(0, touchedCount);
      out.sort((a, b) => bestScores[a] - bestScores[b] || a - b);
    }
    for (let k = 0; k < touchedCount; k++) bestScores[out[k]] = SCORE_INF;

    // Mixed Unicode + ASCII/Cyrillic queries: ensure non-ASCII/non-Cyrillic tokens also match.
    if (folded.hasOtherUnicode) {
      const extraTokens = trimmed
        .toLocaleLowerCase()
        .split(NON_WORD_SPLIT)
        .filter((tok) => tok && foldQuery(tok, null).raw.length === 0);
      if (extraTokens.length > 0) {
        const filtered = [];
        for (let k = 0; k < out.length; k++) {
          const idx = out[k];
          const text = this._docTextLower(idx);
          let ok = true;
          for (let t = 0; t < extraTokens.length; t++) {
            if (!text.includes(extraTokens[t])) {
              ok = false;
              break;
            }
          }
          if (ok) filtered.push(idx);
        }
        return Int32Array.from(filtered);
      }
    }

    return out;
  }
}
